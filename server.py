#!/usr/bin/env python3
"""
LFGN Lab Monitor — Zero-dependency local macOS monitor for shared Linux servers.
Polls `ssh example` via ControlMaster every 60s with a single read-only command,
computes instantaneous CPU cores from /proc jiffy deltas, groups personal
Snakemake workflows by process tree + log tail, runs a low-priority ~/ disk
scan every 2 hours, and stores 7-day history in local SQLite.
"""

from __future__ import annotations

import argparse
import csv
import http.client
import signal
import json
import math
import mimetypes
import os
import random
import re
import sqlite3
import shlex
import sys
import subprocess
import threading
import time
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any
from urllib.parse import parse_qs, urlparse

BUNDLED = getattr(sys, "frozen", False)
BASE_DIR = (Path(sys.executable).resolve().parents[1] / "Resources"
            if BUNDLED else Path(__file__).resolve().parent)
STATIC_DIR = BASE_DIR / "static"
RETENTION_SECONDS = 7 * 24 * 3600
DISK_SCAN_INTERVAL_S = 2 * 3600
DISK_ALERT_FREE_GB = 500.0

REMOTE_PROBE_TEMPLATE = r"""
TARGET_USER=__TARGET_USER__
MOUNT_POINT=__MOUNT_POINT__
echo "===META==="
NOW_MS=$(date +%s%3N 2>/dev/null || echo "$(( $(date +%s) * 1000 ))")
echo "epoch_ms=$NOW_MS"
echo "hostname=$(hostname -s 2>/dev/null || hostname)"
echo "whoami=$(whoami)"
echo "nproc=$(getconf _NPROCESSORS_ONLN 2>/dev/null || nproc)"
echo "clk_tck=$(getconf CLK_TCK 2>/dev/null || echo 100)"
echo "uptime_s=$(awk '{print $1}' /proc/uptime 2>/dev/null || echo 0)"

echo "===LOADAVG==="
cat /proc/loadavg 2>/dev/null || echo "0 0 0 0/0 0"

echo "===MEMINFO==="
awk '/^(MemTotal|MemAvailable|MemFree|Buffers|Cached|SwapTotal|SwapFree):/ {print $1, $2}' /proc/meminfo 2>/dev/null

echo "===CPUSTAT==="
head -n 1 /proc/stat 2>/dev/null

echo "===DF==="
df -B1 -P "$MOUNT_POINT" 2>/dev/null | tail -n 1

echo "===GPU==="
if command -v nvidia-smi >/dev/null && command -v timeout >/dev/null; then
  if cards=$(LC_ALL=C timeout -k 1 2 nvidia-smi --query-gpu=index,uuid,name,utilization.gpu,memory.used,memory.total,temperature.gpu,power.draw,power.limit --format=csv,noheader,nounits 2>/dev/null); then
    echo "$cards"
    if apps=$(LC_ALL=C timeout -k 1 2 nvidia-smi --query-compute-apps=gpu_uuid,pid,used_memory --format=csv,noheader,nounits 2>/dev/null); then
      echo "===GPU_APPS==="
      echo "$apps"
    fi
  fi
fi

echo "===PS==="
ps -ww -eo pid=,ppid=,user:32=,pcpu=,rss=,etimes=,stat=,args= 2>/dev/null

echo "===PROC_TICKS==="
if command -v python3 >/dev/null 2>&1; then
  python3 -c '
import os
for name in os.listdir("/proc"):
    if not name.isdigit():
        continue
    try:
        with open(f"/proc/{name}/stat", "rb") as f:
            data = f.read().decode("latin1")
        r = data.rfind(")")
        if r == -1:
            continue
        parts = data[r + 2:].split()
        print(name, int(parts[11]) + int(parts[12]), parts[19])
    except Exception:
        pass
' 2>/dev/null
fi

echo "===SNAKEMAKE==="
ME="${TARGET_USER:-$(whoami)}"
for pid in $(ps -ww -u "$ME" -o pid=,args= | awk '$2 ~ /(^|\/)snakemake$/ || ($2 ~ /(^|\/)python[.0-9]*$/ && ($3 ~ /(^|\/)snakemake$/ || ($3 == "-m" && $4 == "snakemake"))) {print $1}'); do
  cwd=$(readlink -f "/proc/$pid/cwd" 2>/dev/null || true)
  log_file=""
  for fd in /proc/"$pid"/fd/*; do
    target=$(readlink "$fd" 2>/dev/null) || continue
    case "$target" in
      */.snakemake/log/*.snakemake.log)
        if [ -n "$log_file" ] && [ "$target" != "$log_file" ]; then log_file=""; break; fi
        log_file="$target";;
    esac
  done
  log_mtime=0
  if [ -n "$log_file" ]; then
    log_mtime=$(stat -c %Y "$log_file" 2>/dev/null || echo 0)
  fi
  echo "SM_HEADER|$pid|$cwd|$log_file|$log_mtime"
  if [ -n "$log_file" ] && [ -r "$log_file" ]; then
    echo "---SM_LOG_START---"
    head -n 80 "$log_file" 2>/dev/null
    echo "---SM_LOG_MID---"
    tail -n 100 "$log_file" 2>/dev/null
    echo "---SM_LOG_END---"
  fi
done
echo "===FINAL==="
__FINAL_LOGS__
echo "===END==="
"""

REMOTE_DISK_SCAN_TEMPLATE = r"""
set -o pipefail
HOME_DIR=__HOME_DIR__
if command -v ionice >/dev/null 2>&1; then
  nice -n 19 ionice -c 3 du -B1 --max-depth=1 "$HOME_DIR" 2>/dev/null | sort -rn | sed -n '1,15p'
else
  nice -n 19 du -B1 --max-depth=1 "$HOME_DIR" 2>/dev/null | sort -rn | sed -n '1,15p'
fi
"""


def _safe_float(val: str, default: float = 0.0) -> float:
    try:
        return float(val)
    except (TypeError, ValueError):
        return default


def _safe_int(val: str, default: int = 0) -> int:
    try:
        return int(float(val))
    except (TypeError, ValueError):
        return default


def _short_cmd(args: str) -> str:
    tokens = args.strip().split()
    if not tokens:
        return ""
    first = os.path.basename(tokens[0])
    if first in {"python", "python3", "bash", "sh", "zsh", "perl", "Rscript", "java"} and len(tokens) > 1:
        for tok in tokens[1:]:
            if not tok.startswith("-"):
                return f"{first} {os.path.basename(tok)}"
    return first


def parse_snakemake_log(log_text: str) -> dict[str, Any]:
    """Extract step progress (including Job stats at step 0), latest rule, and tail errors."""
    finished: int | None = None
    total: int | None = None
    percent: float | None = None
    stats_total: int | None = None
    latest_rule: str | None = None
    has_error = False

    step_re = re.compile(r"(\d+)\s+of\s+(\d+)\s+steps\s*\((\d+(?:\.\d+)?)%\)\s+done")
    rule_re = re.compile(r"^\s*(?:localrule|rule)\s+([A-Za-z0-9_.-]+)\s*:")
    stats_total_re = re.compile(r"^\s*total\s+(\d+)\s*$")
    err_re = re.compile(
        r"(Error in rule|Exiting because a job execution failed|WorkflowError|MissingInputException|CalledProcessError)",
        re.IGNORECASE,
    )

    active = {}
    pending = None
    terminal = None
    error_summary = None
    in_job_stats = False
    has_mid_marker = "---SM_LOG_MID---" in log_text
    in_tail = not has_mid_marker

    for line in log_text.splitlines():
        if line.strip() == "---SM_LOG_MID---":
            active.clear()
            pending = None
            in_tail = True
            in_job_stats = False
            continue
        if line.strip().startswith("Job stats:"):
            in_job_stats = True
            continue
        if in_job_stats:
            m_tot = stats_total_re.match(line)
            if m_tot:
                stats_total = int(m_tot.group(1))
                in_job_stats = False
                continue
            if not line.strip():
                in_job_stats = False
        m_step = step_re.search(line)
        if m_step:
            finished = int(m_step.group(1))
            total = int(m_step.group(2))
            percent = float(m_step.group(3))
        m_rule = rule_re.match(line)
        if m_rule:
            latest_rule = pending = m_rule.group(1)
        job = re.match(r"^\s*jobid:\s*(\d+)", line)
        if pending and job:
            active[job[1]] = pending
            pending = None
        done = re.search(r"Finished job(?:id:)?\s+(\d+)", line, re.I)
        if done:
            active.pop(done[1], None)
        if in_tail and re.search(r"Exiting because a job execution failed|^WorkflowError|^MissingInputException|At least one job did not complete successfully", line):
            terminal = "failed"
        if in_tail and (line.startswith("Nothing to be done") or (m_step and finished == total and total)):
            terminal = "completed"
        if in_tail and err_re.search(line):
            has_error = True
            error_summary = line.strip()[:180]

    if total is None and stats_total is not None and stats_total > 0:
        finished = 0
        total = stats_total
        percent = 0.0

    return {
        "finished_steps": finished,
        "total_steps": total,
        "progress_pct": percent,
        "latest_rule": latest_rule,
        "has_error": has_error,
        "rules": sorted(set(active.values())),
        "terminal": terminal,
        "error_summary": error_summary,
    }


def _derive_workflow_name(cwd: str, args: str) -> str:
    """Choose a concise workflow identifier from --directory/-d or cwd."""
    m = re.search(r"(?:--directory|-d)\s+([^\s]+)", args)
    path_str = m.group(1).rstrip("/") if m else cwd.rstrip("/")
    if not path_str:
        return "snakemake"
    parts = [p for p in path_str.split("/") if p]
    if len(parts) >= 2 and parts[-2] in {"workflows", "runs", "work"}:
        return f"{parts[-2]}/{parts[-1]}"
    return parts[-1] if parts else "snakemake"


def parse_gpus(sections, procs, me):
    """Keep driver totals separate from the memory attributed to compute PIDs."""
    def number(value):
        try:
            n = float(value)
            return n if math.isfinite(n) and n >= 0 else None
        except ValueError:
            return None

    cards = {}
    try:
        for row in csv.reader(sections.get("GPU", []), skipinitialspace=True):
            if len(row) != 9 or not row[0].isdigit():
                continue
            index, uuid, name, *values = row
            keys = ("util_pct", "used_mib", "total_mib", "temp_c", "watts", "limit_w")
            cards[uuid] = dict(zip(keys, map(number, values)), index=int(index), name=name,
                               processes=[] if "GPU_APPS" in sections else None)
        for row in csv.reader(sections.get("GPU_APPS", []), skipinitialspace=True):
            if not row:
                continue
            if len(row) != 3 or not row[1].isdigit() or row[0] not in cards:
                for card in cards.values():
                    card["processes"] = None
                break
            pid = int(row[1])
            proc = procs.get(pid, {})
            cards[row[0]]["processes"].append(dict(
                pid=pid, user=proc.get("user"), is_me=proc.get("user") == me,
                command=proc.get("short_cmd"), used_mib=number(row[2])))
    except (csv.Error, ValueError):
        return []
    return sorted(cards.values(), key=lambda card: card["index"])


def parse_probe_output(
    raw: str,
    target_user: str,
    prev_ticks: dict[int, tuple[int, float, str]],
    prev_total_cpu: tuple[int, int, int] | None,
) -> tuple[dict[str, Any], dict[int, tuple[int, float, str]], tuple[int, int, int] | None]:
    """Parse structured remote probe output into a normalized dashboard snapshot."""
    sections: dict[str, list[str]] = {}
    current: str | None = None
    for line in raw.splitlines():
        if line in ("===META===", "===LOADAVG===", "===MEMINFO===", "===CPUSTAT===", "===DF===", "===GPU===", "===GPU_APPS===", "===PS===", "===PROC_TICKS===", "===SNAKEMAKE===", "===FINAL===", "===END==="):
            current = line.strip("=")
            sections[current] = []
        elif current is not None:
            sections[current].append(line)

    meta: dict[str, str] = {}
    for line in sections.get("META", []):
        if "=" in line:
            k, v = line.split("=", 1)
            meta[k.strip()] = v.strip()

    now_s = _safe_float(meta.get("epoch_ms", "0")) / 1000.0
    if now_s <= 0:
        now_s = time.time()
    hostname = meta.get("hostname", "example")
    me = target_user or meta.get("whoami", "demo")
    total_cores = max(1, _safe_int(meta.get("nproc", "1"), 1))
    clk_tck = max(1, _safe_int(meta.get("clk_tck", "100"), 100))
    uptime_s = _safe_float(meta.get("uptime_s", "0"))

    load_parts = (" ".join(sections.get("LOADAVG", []))).split()
    load_avg = [
        _safe_float(load_parts[i]) if i < len(load_parts) else 0.0
        for i in range(3)
    ]

    mem_kib: dict[str, int] = {}
    for line in sections.get("MEMINFO", []):
        parts = line.split()
        if len(parts) >= 2:
            mem_kib[parts[0].rstrip(":")] = _safe_int(parts[1])
    mem_total_gb = mem_kib.get("MemTotal", 0) / (1024 * 1024)
    if "MemAvailable" in mem_kib:
        mem_avail_gb = mem_kib["MemAvailable"] / (1024 * 1024)
    else:
        mem_avail_gb = (
            mem_kib.get("MemFree", 0)
            + mem_kib.get("Buffers", 0)
            + mem_kib.get("Cached", 0)
        ) / (1024 * 1024)
    mem_used_system_gb = max(0.0, mem_total_gb - mem_avail_gb)

    if not mem_total_gb or not sections.get("PS") or not meta.get("nproc"):
        raise ValueError("Incomplete system sample")
    vals = [int(x) for x in sections["CPUSTAT"][0].split()[1:9]]
    total_ticks, idle_ticks, wait_ticks = sum(vals), vals[3], vals[4]
    new_total_cpu = (total_ticks, idle_ticks, wait_ticks)
    sys_busy_cores = wait_pct = None
    if prev_total_cpu:
        dt, idle, wait = (a - b for a, b in zip(new_total_cpu, prev_total_cpu))
        if dt > 0 and idle >= 0:
            wait_pct = round(100 * max(0, wait) / dt, 2)
            sys_busy_cores = total_cores * max(0, 1 - (idle + max(0, wait)) / dt)

    disk = {
        "mount": "/home",
        "total_gb": 0.0,
        "used_gb": 0.0,
        "free_gb": 0.0,
        "used_pct": 0.0,
        "free_pct": 0.0,
        "alert": False,
    }
    df_lines = [l for l in sections.get("DF", []) if l.strip()]
    if df_lines:
        parts = df_lines[-1].split()
        if len(parts) >= 6:
            total_b = _safe_int(parts[1])
            used_b = _safe_int(parts[2])
            avail_b = _safe_int(parts[3])
            mount = parts[5]
            gb = 1024 ** 3
            # Match Linux `df -h`: exclude root-only reserved blocks so Used + Free == 100%
            usable_b = used_b + avail_b if (used_b + avail_b) > 0 else total_b
            total_gb = usable_b / gb
            used_gb = used_b / gb
            free_gb = avail_b / gb
            used_pct = (used_b / usable_b * 100.0) if usable_b > 0 else 0.0
            free_pct = (avail_b / usable_b * 100.0) if usable_b > 0 else 0.0
            disk = {
                "mount": mount,
                "total_gb": round(total_gb, 1),
                "used_gb": round(used_gb, 1),
                "free_gb": round(free_gb, 1),
                "used_pct": round(used_pct, 2),
                "free_pct": round(free_pct, 2),
                "alert": free_gb < DISK_ALERT_FREE_GB,
            }

    if disk["total_gb"] <= 0:
        raise ValueError("Missing disk sample")
    curr_ticks: dict[int, tuple[int, float, str]] = {}
    for line in sections.get("PROC_TICKS", []):
        parts = line.split()
        if len(parts) in (2, 3):
            pid = _safe_int(parts[0], -1)
            ticks = _safe_int(parts[1], -1)
            if pid > 0 and ticks >= 0:
                curr_ticks[pid] = (ticks, now_s, parts[2] if len(parts) == 3 else "")

    procs: dict[int, dict[str, Any]] = {}
    for line in sections.get("PS", []):
        m = re.match(
            r"^\s*(\d+)\s+(\d+)\s+(\S+)\s+([\d.]+)\s+(\d+)\s+(\d+)\s+(\S+)\s+(.*)$",
            line,
        )
        if not m:
            continue
        pid = int(m.group(1))
        ppid = int(m.group(2))
        user = m.group(3)
        pcpu = _safe_float(m.group(4))
        rss_kb = int(m.group(5))
        etimes = int(m.group(6))
        stat = m.group(7)
        args = m.group(8).strip()

        cores = pcpu / 100.0
        if pid in curr_ticks and pid in prev_ticks:
            prev_t, prev_ts, start = prev_ticks[pid]
            dt = now_s - prev_ts
            d_ticks = curr_ticks[pid][0] - prev_t
            if start == curr_ticks[pid][2] and 0.5 <= dt <= 300.0 and d_ticks >= 0:
                calc_cores = d_ticks / (clk_tck * dt)
                if calc_cores <= total_cores * 1.1:
                    cores = calc_cores

        procs[pid] = {
            "pid": pid,
            "ppid": ppid,
            "user": user,
            "cores": round(cores, 2),
            "rss_gb": rss_kb / (1024 * 1024),
            "etimes": etimes,
            "stat": stat,
            "args": args,
            "short_cmd": _short_cmd(args),
        }

    if not procs:
        raise ValueError("Missing process table")

    sm_meta: dict[int, dict[str, Any]] = {}
    sm_lines = sections.get("SNAKEMAKE", [])
    i = 0
    while i < len(sm_lines):
        line = sm_lines[i]
        if line.startswith("SM_HEADER|"):
            parts = line.split("|", 4)
            if len(parts) == 5:
                sm_pid = _safe_int(parts[1], -1)
                cwd = parts[2]
                log_file = parts[3]
                log_mtime = _safe_int(parts[4], 0)
                log_buf: list[str] = []
                i += 1
                if i < len(sm_lines) and sm_lines[i] == "---SM_LOG_START---":
                    i += 1
                    while i < len(sm_lines) and sm_lines[i] != "---SM_LOG_END---":
                        log_buf.append(sm_lines[i])
                        i += 1
                parsed_log = parse_snakemake_log("\n".join(log_buf)) if log_buf else {
                    "finished_steps": None,
                    "total_steps": None,
                    "progress_pct": None,
                    "latest_rule": None,
                    "has_error": False,
                }
                sm_meta[sm_pid] = {
                    "pid": sm_pid,
                    "cwd": cwd,
                    "log_file": log_file,
                    "log_mtime": log_mtime,
                    **parsed_log,
                }
        i += 1

    # Preserve a live process even if its log or cwd cannot be read.
    for pid, proc in procs.items():
        if proc["user"] == me and re.match(r"^(?:\S*/)?(?:snakemake|python[.0-9]*\s+(?:-m\s+|\S*/)?snakemake)(?:\s|$)", proc["args"]):
            sm_meta.setdefault(pid, {})
    sm_pids = {pid for pid in sm_meta if pid in procs and procs[pid]["user"] == me}
    sm_roots: set[int] = set()
    for pid in sm_pids:
        curr = procs.get(pid, {}).get("ppid", 0)
        has_sm_ancestor = False
        visited = {pid}
        while curr and curr not in visited:
            visited.add(curr)
            if curr in sm_pids:
                has_sm_ancestor = True
                break
            curr = procs.get(curr, {}).get("ppid", 0)
        if not has_sm_ancestor:
            sm_roots.add(pid)

    sm_children: dict[int, list[dict[str, Any]]] = {r: [] for r in sm_roots}
    other_my_procs: list[dict[str, Any]] = []

    for pid, p in procs.items():
        if p["user"] != me:
            continue
        owner_root: int | None = None
        curr = pid
        visited: set[int] = set()
        while curr and curr not in visited:
            visited.add(curr)
            if curr in sm_roots:
                owner_root = curr
                break
            curr = procs.get(curr, {}).get("ppid", 0)

        if owner_root is not None:
            sm_children[owner_root].append(p)
        else:
            cmd_low = p["args"].lower()
            is_noise = any(
                k in cmd_low
                for k in ("sshd:", "ps -eo", "bash -s", "/proc/{name}/stat", "du -b1")
            )
            if not is_noise and (p["cores"] >= 0.05 or p["rss_gb"] >= 0.1):
                other_my_procs.append(p)

    workflows: list[dict[str, Any]] = []
    for root_pid in sorted(sm_roots):
        root_proc = procs.get(root_pid)
        meta_info = sm_meta.get(root_pid, {})
        members = sm_children.get(root_pid, [])
        wf_cores = sum(m["cores"] for m in members)
        wf_rss_gb = sum(m["rss_gb"] for m in members)
        elapsed_s = root_proc["etimes"] if root_proc else 0
        cwd = meta_info.get("cwd", "")
        args = root_proc["args"] if root_proc else ""
        log_mtime = meta_info.get("log_mtime", 0)
        log_age_s = max(0, int(now_s - log_mtime)) if log_mtime > 0 else None

        if meta_info.get("has_error"):
            status = "error"
        elif wf_cores < 0.05 and (log_age_s is not None and log_age_s > 900):
            status = "stalled"
        else:
            status = "running"

        child_rows = sorted(
            [
                {
                    "pid": m["pid"],
                    "cores": round(m["cores"], 2),
                    "rss_gb": round(m["rss_gb"], 2),
                    "etimes": m["etimes"],
                    "short_cmd": m["short_cmd"],
                    "args": m["args"][:2000],
                }
                for m in members
                if m["pid"] != root_pid and (m["cores"] >= 0.02 or m["rss_gb"] >= 0.05)
            ],
            key=lambda x: (x["cores"], x["rss_gb"]),
            reverse=True,
        )[:15]

        workflows.append(
            {
                "pid": root_pid,
                "start": curr_ticks.get(root_pid, (0, 0, ""))[2],
                "rules": meta_info.get("rules", []),
                "terminal": meta_info.get("terminal"),
                "error_summary": meta_info.get("error_summary"),
                "name": _derive_workflow_name(cwd, args),
                "cwd": cwd,
                "status": status,
                "cores": round(wf_cores, 2),
                "rss_gb": round(wf_rss_gb, 2),
                "elapsed_s": elapsed_s,
                "proc_count": len(members),
                "finished_steps": meta_info.get("finished_steps"),
                "total_steps": meta_info.get("total_steps"),
                "progress_pct": meta_info.get("progress_pct"),
                "latest_rule": meta_info.get("latest_rule"),
                "log_file": meta_info.get("log_file", ""),
                "log_age_s": log_age_s,
                "children": child_rows,
            }
        )

    workflows.sort(key=lambda w: (w["cores"], w["rss_gb"]), reverse=True)
    other_my_procs_out = sorted(
        [
            {
                "pid": p["pid"],
                "cores": round(p["cores"], 2),
                "rss_gb": round(p["rss_gb"], 2),
                "etimes": p["etimes"],
                "short_cmd": p["short_cmd"],
                "args": p["args"][:2000],
            }
            for p in other_my_procs
        ],
        key=lambda x: (x["cores"], x["rss_gb"]),
        reverse=True,
    )[:20]

    user_map: dict[str, dict[str, Any]] = {}
    for p in procs.values():
        u = p["user"]
        entry = user_map.setdefault(
            u,
            {
                "user": u,
                "is_me": u == me,
                "cores": 0.0,
                "rss_gb": 0.0,
                "active_procs": 0,
                "total_procs": 0,
                "top_cmd": "",
                "_top_score": -1.0,
            },
        )
        entry["cores"] += p["cores"]
        entry["rss_gb"] += p["rss_gb"]
        entry["total_procs"] += 1
        if p["cores"] >= 0.05 or p["rss_gb"] >= 0.1:
            entry["active_procs"] += 1
        score = p["cores"] * 10.0 + p["rss_gb"]
        if score > entry["_top_score"] and p["short_cmd"]:
            entry["_top_score"] = score
            entry["top_cmd"] = p["short_cmd"]

    users_list: list[dict[str, Any]] = []
    for entry in user_map.values():
        if entry["is_me"] or entry["cores"] >= 0.05 or entry["rss_gb"] >= 0.2:
            users_list.append(
                {
                    "user": entry["user"],
                    "is_me": entry["is_me"],
                    "cores": round(entry["cores"], 2),
                    "rss_gb": round(entry["rss_gb"], 2),
                    "active_procs": entry["active_procs"],
                    "total_procs": entry["total_procs"],
                    "top_cmd": entry["top_cmd"] or "—",
                }
            )
    users_list.sort(key=lambda u: (u["cores"], u["rss_gb"]), reverse=True)

    my_cores = sum(p["cores"] for p in procs.values() if p["user"] == me)
    proc_others = sum(p["cores"] for p in procs.values() if p["user"] != me)
    busy = sys_busy_cores if sys_busy_cores is not None else min(total_cores, my_cores + proc_others)
    attributed = my_cores * min(1, busy / max(my_cores + proc_others, 0.001))
    my_mem_gb = sum(p["rss_gb"] for p in procs.values() if p["user"] == me)
    swap = mem_kib.get("SwapTotal", 0)
    snapshot = {
        "timestamp": round(now_s, 3),
        "hostname": hostname,
        "user": me,
        "uptime_s": int(uptime_s),
        "load_avg": [round(x, 2) for x in load_avg],
        "cpu": {
            "total_cores": total_cores,
            "mine_cores": round(attributed, 2),
            "others_cores": round(busy - attributed, 2),
            "idle_cores": round(total_cores - busy, 2),
            "estimated": sys_busy_cores is None,
            "busy_pct": round(busy * 100 / total_cores, 1),
            "iowait_pct": wait_pct,
        },
        "memory": {
            "total_gb": round(mem_total_gb, 1),
            "mine_gb": round(my_mem_gb, 1),
            "free_gb": round(mem_avail_gb, 1),
            "used_gb": round(mem_used_system_gb, 1),
            "swap_total": round(swap / 1048576, 2),
            "swap_used": round((swap - mem_kib.get("SwapFree", 0)) / 1048576, 2),
        },
        "disk": disk,
        "gpus": parse_gpus(sections, procs, me),
        "workflows": workflows,
        "other_my_procs": other_my_procs_out,
        "users": users_list,
    }
    return snapshot, curr_ticks, new_total_cpu


class HistoryStore:
    """Local SQLite store with 7-day rolling retention + disk scan cache."""

    def __init__(self, db_path: Path) -> None:
        self.db_path = db_path
        self._lock = threading.Lock()
        self._init_db()

    def _connect(self) -> sqlite3.Connection:
        conn = sqlite3.connect(self.db_path, timeout=10)
        conn.execute("PRAGMA journal_mode=WAL;")
        return conn

    def _init_db(self) -> None:
        with self._lock:
            conn = self._connect()
            try:
                with conn:
                    conn.execute(
                        """
                        CREATE TABLE IF NOT EXISTS samples (
                            ts REAL PRIMARY KEY,
                            total_cores INTEGER NOT NULL,
                            mine_cores REAL NOT NULL,
                            others_cores REAL NOT NULL,
                            mem_total_gb REAL NOT NULL,
                            mem_mine_gb REAL NOT NULL,
                            mem_others_gb REAL NOT NULL,
                            disk_free_gb REAL NOT NULL,
                            load_1m REAL NOT NULL
                        )
                        """
                    )
                    conn.execute("CREATE INDEX IF NOT EXISTS idx_samples_ts ON samples(ts);")
                    conn.execute("""CREATE TABLE IF NOT EXISTS gpu_history (
                        ts REAL PRIMARY KEY, util0 REAL, util1 REAL, mib0 REAL, mib1 REAL
                    )""")
                    conn.execute(
                        """
                        CREATE TABLE IF NOT EXISTS kv_cache (
                            key TEXT PRIMARY KEY,
                            value TEXT NOT NULL
                        )
                        """
                    )
            finally:
                conn.close()

    def save(self, payload: dict, key="disk_scan") -> None:
        with self._lock:
            conn = self._connect()
            try:
                with conn:
                    conn.execute(
                        "INSERT OR REPLACE INTO kv_cache (key, value) VALUES (?, ?)",
                        (key, json.dumps(payload, ensure_ascii=False)),
                    )
            finally:
                conn.close()

    def load(self, key="disk_scan") -> dict[str, Any] | None:
        with self._lock:
            conn = self._connect()
            try:
                row = conn.execute(
                    "SELECT value FROM kv_cache WHERE key = ?", (key,)
                ).fetchone()
                return json.loads(row[0]) if row else None
            finally:
                conn.close()

    def insert(self, snap: dict[str, Any]) -> None:
        cutoff = snap["timestamp"] - RETENTION_SECONDS
        with self._lock:
            conn = self._connect()
            try:
                with conn:
                    conn.execute(
                        """
                        INSERT OR REPLACE INTO samples (
                            ts, total_cores, mine_cores, others_cores,
                            mem_total_gb, mem_mine_gb, mem_others_gb,
                            disk_free_gb, load_1m
                        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                        """,
                        (
                            snap["timestamp"],
                            snap["cpu"]["total_cores"],
                            snap["cpu"]["mine_cores"],
                            snap["cpu"]["others_cores"],
                            snap["memory"]["total_gb"],
                            snap["memory"]["mine_gb"],
                            round(snap["memory"]["used_gb"] - snap["memory"]["mine_gb"], 1) if "used_gb" in snap["memory"] else snap["memory"]["others_gb"],
                            snap["disk"]["free_gb"],
                            snap["load_avg"][0] if snap["load_avg"] else 0.0,
                        ),
                    )
                    cards = {g["index"]: g for g in snap.get("gpus", [])}
                    conn.execute(
                        "INSERT OR REPLACE INTO gpu_history VALUES (?, ?, ?, ?, ?)",
                        (snap["timestamp"], *(cards.get(i, {}).get(field)
                          for field in ("util_pct", "used_mib") for i in (0, 1))),
                    )
                    conn.execute("DELETE FROM gpu_history WHERE ts < ?", (cutoff,))
                    conn.execute("DELETE FROM samples WHERE ts < ?", (cutoff,))
            finally:
                conn.close()

    def query(self, hours: float) -> list[dict[str, Any]]:
        since = time.time() - hours * 3600.0
        with self._lock:
            conn = self._connect()
            try:
                rows = conn.execute(
                    """
                    SELECT ts, total_cores, mine_cores, others_cores,
                           mem_total_gb, mem_mine_gb, mem_others_gb,
                           disk_free_gb, load_1m, util0, util1, mib0, mib1
                    FROM samples LEFT JOIN gpu_history USING (ts)
                    WHERE ts >= ?
                    ORDER BY ts ASC
                    """,
                    (since,),
                ).fetchall()
            finally:
                conn.close()

        if not rows:
            return []

        return [
            {
                "ts": r[0],
                "total_cores": r[1],
                "mine_cores": round(r[2], 2),
                "others_cores": round(r[3], 2),
                "total_used_cores": round(r[2] + r[3], 2),
                "mem_total_gb": round(r[4], 1),
                "mem_mine_gb": round(r[5], 1),
                "mem_used_gb": round(r[5] + r[6], 1),
                "disk_free_gb": round(r[7], 1),
                "load_1m": round(r[8], 2),
                "gpu0_pct": r[9], "gpu1_pct": r[10],
                "gpu0_gib": r[11] / 1024 if r[11] is not None else None,
                "gpu1_gib": r[12] / 1024 if r[12] is not None else None,
            }
            for r in rows
        ]

    def trends(self, hours, interval):
        rows = self.query(hours)
        stats = {}
        keep = set()
        gpu_keys = ("gpu0_pct", "gpu1_pct", "gpu0_gib", "gpu1_gib")
        keys = ("total_used_cores", "mine_cores", "mem_used_gb", "mem_mine_gb", "disk_free_gb") + gpu_keys
        for k in keys:
            vals = [r[k] for r in rows if r[k] is not None]
            if vals:
                stats[k] = [min(vals), sum(vals) / len(vals), max(vals)]
        for i in range(1, len(rows)):
            if any((rows[i][k] is None) != (rows[i-1][k] is None) for k in gpu_keys):
                keep.update((i-1, i))
            if rows[i]["ts"] - rows[i-1]["ts"] > interval * 1.8 + 5:
                rows[i]["gap"] = True
                keep.update((i-1, i))
        width = max(1, math.ceil(len(rows)/240))
        for i in range(0, len(rows), width):
            group = range(i, min(i+width, len(rows)))
            keep.update((group[0], group[-1]))
            for k in keys:
                valid = [j for j in group if rows[j][k] is not None]
                if valid:
                    keep.update((min(valid, key=lambda j: rows[j][k]), max(valid, key=lambda j: rows[j][k])))
        return dict(hours=hours, stats=stats, points=[rows[j] for j in sorted(keep)])

    def changes(self, snap, interval):
        result = {}
        with self._lock:
            conn = self._connect()
            try:
                for hours in (1, 24):
                    target = snap["timestamp"] - hours * 3600
                    tolerance = min(300, interval * 1.5)
                    row = conn.execute("SELECT disk_free_gb FROM samples WHERE ts BETWEEN ? AND ? ORDER BY abs(ts-?) LIMIT 1",
                                       (target-tolerance, target+tolerance, target)).fetchone()
                    result[str(hours)] = round(snap["disk"]["free_gb"] - row[0], 1) if row else None
            finally:
                conn.close()
        return result

    def count(self) -> int:
        with self._lock:
            conn = self._connect()
            try:
                return int(conn.execute("SELECT COUNT(*) FROM samples").fetchone()[0])
            finally:
                conn.close()


def system_language() -> str:
    preferred = os.environ.get("LAB_MONITOR_LANGUAGE") if BUNDLED else None
    if not preferred and sys.platform == "darwin":
        try:
            languages = subprocess.check_output(
                ["/usr/bin/defaults", "read", "-g", "AppleLanguages"], text=True, timeout=2
            )
            preferred = languages.strip().lstrip("(").strip().split(",")[0].strip('") \n')
        except (OSError, subprocess.SubprocessError):
            pass
    return "zh" if re.match(r"^zh(?:[-_]|$)", preferred or "", re.I) else "en"


class LabMonitorService:
    """Manages 60s SSH polling, 2h background ~/ disk scan, demo telemetry, and SQLite."""

    def __init__(
        self,
        ssh_host: str,
        target_user: str,
        mount_point: str,
        home_dir: str,
        interval_s: int,
        db_path: Path,
        disk_scan_interval_s: int = DISK_SCAN_INTERVAL_S,
        demo: bool = False,
    ) -> None:
        self.ssh_host = ssh_host
        self.target_user = target_user
        self.mount_point = mount_point
        self.home_dir = home_dir
        self.interval_s = max(10, interval_s)
        self.disk_scan_interval_s = max(300, disk_scan_interval_s)
        self.demo = demo
        self.store = HistoryStore(db_path)

        self._lock = threading.Lock()
        self._poll_lock = threading.Lock()
        self._disk_lock = threading.Lock()
        self._prev_ticks: dict[int, tuple[int, float, str]] = {}
        self._prev_total_cpu: tuple[int, int, int] | None = None
        self._latest_snapshot: dict[str, Any] | None = None
        self._last_error: str | None = None
        self._last_probe_ms: int = 0
        self._last_disk_scan: dict[str, Any] | None = self.store.load()
        self._disk_scanning: bool = False
        self._stop_event = threading.Event()
        self._rng = random.Random(42)
        self._demo_step = 0
        self._scan_error = None
        self._received = 0
        self._runs_key = f"runs:{ssh_host}:{target_user}"
        runs = self.store.load(self._runs_key) or {}
        self._active = runs.get("active", {})
        self._recent = runs.get("recent", [])
        saved = self.store.load("options") or {}
        self.options = {"menu": True, "notify": True, "lang": system_language()}
        if saved != self.options:
            self.store.save(self.options, "options")
        self.menu = None
        self._last_alerts = {}
        self._failures = 0
        self._low = False
        self.port = 0

        if self.demo:
            self._seed_demo_history()

    def _ssh_base_cmd(self) -> list[str]:
        return [
            "ssh",
            "-o", "ControlMaster=auto",
            "-o", "ControlPersist=10m",
            "-o", "ControlPath=/tmp/lab-monitor-cm-%C",
            "-o", "BatchMode=yes",
            "-o", "ConnectTimeout=4",
            "-o", "ServerAliveInterval=15",
            "-o", "ServerAliveCountMax=2",
            self.ssh_host,
        ]

    def _seed_demo_history(self) -> None:
        if self.store.count() >= 48:
            return
        now = time.time()
        for i in range(144, 0, -1):
            ts = now - i * 600
            hour_wave = math.sin((i / 144.0) * math.pi * 2.0)
            mine = max(4.0, min(32.0, 18.0 + 9.0 * hour_wave + self._rng.uniform(-2.0, 2.0)))
            others = max(8.0, min(58.0, 32.0 - 11.0 * hour_wave + self._rng.uniform(-4.0, 4.0)))
            mem_mine = max(18.0, min(115.0, 62.0 + 24.0 * hour_wave + self._rng.uniform(-4.0, 4.0)))
            mem_others = max(45.0, min(260.0, 148.0 - 30.0 * hour_wave + self._rng.uniform(-8.0, 8.0)))
            self.store.insert(
                {
                    "timestamp": ts,
                    "gpus": [{"index": j, "util_pct": round(45+40*math.sin(i/6+j*2)),
                              "used_mib": 1024*(10+6*j+4*math.cos(i/8+j))} for j in (0,1)],
                    "cpu": {"total_cores": 96, "mine_cores": round(mine, 2), "others_cores": round(others, 2)},
                    "memory": {"total_gb": 512.0, "mine_gb": round(mem_mine, 1), "others_gb": round(mem_others, 1)},
                    "disk": {"free_gb": round(378.0 - (144 - i) * 0.06, 1)},
                    "load_avg": [round(mine + others + 1.4, 2)],
                }
            )

    def _make_demo_snapshot(self) -> dict[str, Any]:
        self._demo_step += 1
        now = time.time()
        jitter = self._rng.uniform(-1.5, 1.5)
        star_cores = round(max(8.0, 15.6 + jitter), 2)
        mini_cores = round(max(4.0, 7.8 + self._rng.uniform(-0.8, 0.8)), 2)
        wf1_cores = round(star_cores + mini_cores + 0.4, 2)
        wf2_cores = round(max(2.0, 4.2 + self._rng.uniform(-0.6, 0.6)), 2)
        other_my = round(max(0.2, 1.1 + self._rng.uniform(-0.2, 0.3)), 2)
        mine_cores = round(wf1_cores + wf2_cores + other_my, 2)
        u_lin = round(max(12.0, 24.4 + self._rng.uniform(-2.0, 2.0)), 2)
        u_chen = round(max(4.0, 11.2 + self._rng.uniform(-1.5, 1.5)), 2)
        u_wang = round(max(1.0, 3.6 + self._rng.uniform(-0.5, 0.5)), 2)
        others_cores = round(u_lin + u_chen + u_wang, 2)
        total_cores = 96
        idle_cores = round(max(0.0, total_cores - mine_cores - others_cores), 2)

        mine_mem = 94.6
        others_mem = 186.4
        total_mem = 512.0
        free_mem = round(total_mem - mine_mem - others_mem, 1)

        steps_done = min(48, 31 + (self._demo_step // 4))
        return {
            "timestamp": round(now, 3),
            "hostname": "demo-node",
            "gpus": parse_gpus({
                "GPU": ["0, GPU-a, NVIDIA RTX 5880 Ada Generation, 68, 12415, 49140, 62, 175, 285",
                        "1, GPU-b, NVIDIA RTX 5880 Ada Generation, 0, 15, 49140, 44, 29, 285"],
                "GPU_APPS": ["GPU-a, 17230, 12400"],
            }, {17230: {"user": self.target_user, "short_cmd": "python train.py"}}, self.target_user),
            "user": self.target_user or "demo",
            "uptime_s": 42 * 86400 + 7 * 3600 + 1840,
            "load_avg": [round(mine_cores + others_cores + 2.1, 2), 68.42, 64.15],
            "cpu": {
                "total_cores": total_cores,
                "mine_cores": mine_cores,
                "others_cores": others_cores,
                "idle_cores": idle_cores,
                "busy_pct": round(100 * (1-idle_cores/total_cores), 1), "iowait_pct": 1.2,
            },
            "memory": {
                "total_gb": total_mem,
                "mine_gb": mine_mem,
                "others_gb": others_mem,
                "free_gb": free_mem,
                "used_gb": total_mem - free_mem, "swap_total": 16, "swap_used": 1.2,
            },
            "disk": {
                "mount": "/home",
                "total_gb": 167936.0,
                "used_gb": 167566.0,
                "free_gb": 370.0,
                "used_pct": 99.78,
                "free_pct": 0.22,
                "alert": True,
            },
            "workflows": [
                {
                    "pid": 14820,
                    "name": "example-run",
                    "cwd": "/home/demo/projects/example/workflows/example-run",
                    "status": "running",
                    "cores": wf1_cores,
                    "rss_gb": 68.4,
                    "elapsed_s": 14820 + self._demo_step * 60,
                    "proc_count": 5,
                    "finished_steps": steps_done,
                    "total_steps": 48,
                    "progress_pct": round(steps_done / 48 * 100, 1),
                    "rules": ["star_align_sample_demo", "miniprot"], "latest_rule": "star_align_sample_demo",
                    "log_file": "2026-12-18T001204.snakemake.log",
                    "log_age_s": 14,
                    "children": [
                        {
                            "pid": 15211,
                            "cores": star_cores,
                            "rss_gb": 44.2,
                            "etimes": 3120,
                            "short_cmd": "STAR",
                            "args": "STAR --runThreadN 16 --genomeDir refs/SAMPLE_DEMO --readFilesIn read_1_R1.fq.gz",
                        },
                        {
                            "pid": 15488,
                            "cores": mini_cores,
                            "rss_gb": 19.6,
                            "etimes": 1840,
                            "short_cmd": "miniprot",
                            "args": "miniprot -t 8 --gff refs/SAMPLE_DEMO.fa mammals_proteins.faa",
                        },
                        {
                            "pid": 15602,
                            "cores": 0.4,
                            "rss_gb": 4.6,
                            "etimes": 920,
                            "short_cmd": "bcftools",
                            "args": "bcftools view -Oz -o variants/sample.vcf.gz",
                        },
                    ],
                },
                {
                    "pid": 22104,
                    "name": "workflows/sample-run",
                    "cwd": "/home/demo/projects/example/workflows/sample-run",
                    "status": "running",
                    "cores": wf2_cores,
                    "rss_gb": 21.8,
                    "elapsed_s": 4260 + self._demo_step * 60,
                    "proc_count": 2,
                    "finished_steps": 6,
                    "total_steps": 9,
                    "progress_pct": 66.7,
                    "latest_rule": "diamond_bidirectional_blast",
                    "log_file": "2026-12-18T005112.snakemake.log",
                    "log_age_s": 42,
                    "children": [
                        {
                            "pid": 22319,
                            "cores": wf2_cores,
                            "rss_gb": 21.2,
                            "etimes": 1650,
                            "short_cmd": "diamond",
                            "args": "diamond blastp --threads 4 --sensitive -d uniprot.dmnd -q sample_demo.faa",
                        }
                    ],
                },
            ],
            "other_my_procs": [
                {
                    "pid": 28114,
                    "cores": other_my,
                    "rss_gb": 4.4,
                    "etimes": 2910,
                    "short_cmd": "python3 audit_demo.py",
                    "args": "python3 audits/audit_demo.py --stage SAMPLE",
                }
            ],
            "users": [
                {"user": self.target_user or "demo", "is_me": True, "cores": mine_cores, "rss_gb": mine_mem, "active_procs": 8, "total_procs": 14, "top_cmd": "STAR"},
                {"user": "user2", "is_me": False, "cores": u_lin, "rss_gb": 118.2, "active_procs": 6, "total_procs": 11, "top_cmd": "cellranger"},
                {"user": "user3", "is_me": False, "cores": u_chen, "rss_gb": 52.8, "active_procs": 4, "total_procs": 9, "top_cmd": "bwa-mem2"},
                {"user": "user4", "is_me": False, "cores": u_wang, "rss_gb": 15.4, "active_procs": 2, "total_procs": 5, "top_cmd": "Rscript"},
            ],
        }

    def _final_checks(self):
        commands = []
        for pid, old in self._active.items():
            log = old.get("log_file", "")
            if pid.isdigit() and log.startswith("/") and log.endswith(".snakemake.log"):
                commands.append(f'if [ ! -d /proc/{pid} ]; then echo "FINAL|{pid}"; tail -n 120 -- {shlex.quote(log)} 2>/dev/null; fi')
        return "\n".join(commands)

    def _record(self, snap, raw=""):
        now = snap["timestamp"]
        current = {}
        final = dict(re.findall(r"^FINAL\|(\d+)\n(.*?)(?=^FINAL\||^===END===|\Z)", raw.partition("===FINAL===\n")[2], re.M | re.S))
        for wf in snap["workflows"]:
            pid = str(wf["pid"])
            old = self._active.get(pid, {})
            if (old.get("start") != wf.get("start")
                    or (not wf.get("start") and not self.demo and abs(now - wf["elapsed_s"] - old.get("started", now)) > 3)) :
                old = {}
            steps = wf["finished_steps"]
            changed = old.get("finished_steps") is not None and steps is not None and steps > old["finished_steps"]
            wf["progress_at"] = now if changed else old.get("progress_at")
            record = {k: v for k, v in wf.items() if k not in ("children", "rules")}
            for key in ("log_file", "terminal", "error_summary", "finished_steps", "total_steps"):
                if record.get(key) in (None, ""):
                    record[key] = old.get(key)
            record["log_file"] = record.get("log_file") or ""
            record["started"] = old.get("started", now - wf["elapsed_s"])
            for key in ("cores", "rss_gb"):
                record["peak_"+key] = max(old.get("peak_"+key, 0), wf[key])
            current[pid] = record
        recent = [r for r in self._recent if now - r["ended"] < RETENTION_SECONDS]
        for pid, old in self._active.items():
            if pid in current and current[pid]["started"] == old["started"]:
                continue
            tail = parse_snakemake_log(final.get(pid, ""))
            result = tail["terminal"] or old.get("terminal") or "unknown"
            row = dict(old, ended=now, status=result, error_summary=tail["error_summary"] or old.get("error_summary"))
            if tail["total_steps"] and "steps" in final.get(pid, ""):
                row.update({k: tail[k] for k in ("finished_steps", "total_steps", "progress_pct")})
            recent.insert(0, row)
            if result != "unknown":
                self._notify(f"{pid}-{old['started']}", f"{old['name']} · {result}",
                             old["name"] + (" · 已完成" if result == "completed" else " · 失败"))
        self.store.save(dict(active=current, recent=recent[:100]), self._runs_key)
        self._active, self._recent = current, recent[:100]
        snap["disk"]["changes"] = self.store.changes(snap, self.interval_s)
        self.store.insert(snap)

    def _notify(self, key, en, zh):
        if not self.options["notify"] or sys.platform != "darwin" or self.demo:
            return
        now = time.monotonic()
        if now - self._last_alerts.get(key, -1000) < 600:
            return
        self._last_alerts = {k:v for k,v in self._last_alerts.items() if now-v < 600}
        self._last_alerts[key] = now
        message = zh if self.options["lang"] == "zh" else en
        if BUNDLED:
            # The native app owns Notification Center permissions and its icon.
            print(json.dumps({"notification": message}), flush=True)
            return
        def deliver():
            subprocess.run(["/usr/bin/osascript", "-e", 'on run argv', "-e",
                            'display notification (item 1 of argv) with title "Lab Monitor"',
                            "-e", "end run", "--", message], timeout=10)
        threading.Thread(target=deliver, daemon=True).start()

    def poll_once(self) -> dict[str, Any]:
        with self._poll_lock:
            t0 = time.monotonic()
            if self.demo:
                snap = self._make_demo_snapshot()
                probe_ms = int((time.monotonic() - t0) * 1000) + 18
                self._record(snap)
                with self._lock:
                    self._received = time.time()
                    self._latest_snapshot = snap
                    self._last_error = None
                    self._last_probe_ms = probe_ms
                return self.get_state()

            script = (
                REMOTE_PROBE_TEMPLATE
                .replace("__TARGET_USER__", shlex.quote(self.target_user))
                .replace("__MOUNT_POINT__", shlex.quote(self.mount_point))
                .replace("__FINAL_LOGS__", self._final_checks())
            )
            try:
                res = subprocess.run(
                    self._ssh_base_cmd() + ["bash", "-s"],
                    input=script,
                    text=True,
                    capture_output=True,
                    timeout=15,
                )
                probe_ms = int((time.monotonic() - t0) * 1000)
                if res.returncode != 0:
                    err = (res.stderr or f"SSH exited with code {res.returncode}").strip()
                    raise RuntimeError(err)
                if not res.stdout.rstrip().endswith("===END==="):
                    raise ValueError("Incomplete SSH probe")
                snap, new_ticks, new_cpu = parse_probe_output(
                    res.stdout,
                    self.target_user,
                    self._prev_ticks,
                    self._prev_total_cpu if time.time() - self._received <= 2*self.interval_s+15 else None,
                )
                self._record(snap, res.stdout)
                self._prev_ticks = new_ticks
                self._prev_total_cpu = new_cpu
                with self._lock:
                    self._received = time.time()
                    self._latest_snapshot = snap
                    self._last_error = None
                    self._last_probe_ms = probe_ms
            except subprocess.TimeoutExpired:
                probe_ms = int((time.monotonic() - t0) * 1000)
                with self._lock:
                    self._last_error = "SSH probe timed out (15s)"
                    self._last_probe_ms = probe_ms
            except Exception as exc:
                probe_ms = int((time.monotonic() - t0) * 1000)
                with self._lock:
                    self._last_error = str(exc)
                    self._last_probe_ms = probe_ms
            if self._last_error:
                self._failures += 1
                if self._failures == 2:
                    self._notify("offline", "Connection interrupted", "连接中断")
            else:
                if self._failures >= 2:
                    self._notify("online", "Reconnected", "连接已恢复")
                self._failures = 0
                if snap["disk"]["alert"] and not self._low:
                    self._notify("disk", "Low disk space", "磁盘空间不足")
                self._low = snap["disk"]["alert"]
            return self.get_state()

    def scan_home_disk(self) -> dict[str, Any]:
        if not self._disk_lock.acquire(blocking=False):
            return {"ok": False, "error": "Scan in progress"}
        try:
            with self._lock:
                self._disk_scanning = True
                self._scan_error = None
            try:
                if self.demo:
                    data = {
                        "ok": True,
                        "scanned_at": round(time.time(), 3),
                        "path": self.home_dir,
                        "entries": [
                            {"name": "projects/example", "gb": 1482.4},
                            {"name": "projects/sample", "gb": 612.8},
                            {"name": "refs", "gb": 284.1},
                            {"name": "mambaforge", "gb": 48.6},
                            {"name": "tmp", "gb": 19.2},
                        ],
                    }
                    self.store.save(data)
                    with self._lock:
                        self._last_disk_scan = data
                    return data

                script = REMOTE_DISK_SCAN_TEMPLATE.replace("__HOME_DIR__", shlex.quote(self.home_dir))
                res = subprocess.run(
                    self._ssh_base_cmd() + ["bash", "-s"],
                    input=script,
                    text=True,
                    capture_output=True,
                    timeout=300,
                )
                if res.returncode != 0:
                    err = (res.stderr or f"SSH exited with code {res.returncode}").strip()
                    raise RuntimeError(err)
                entries = []
                home_norm = self.home_dir.rstrip("/")
                for line in res.stdout.splitlines():
                    parts = line.split("\t", 1)
                    if len(parts) != 2:
                        continue
                    size_b = _safe_int(parts[0])
                    p = parts[1].rstrip("/")
                    if p == home_norm:
                        name = "~ (total)"
                    elif p.startswith(home_norm + "/"):
                        name = p[len(home_norm) + 1:]
                    else:
                        name = p
                    entries.append({"name": name, "gb": round(size_b / (1024 ** 3), 2)})
                if not entries:
                    raise ValueError("No disk scan results")
                data = {
                    "ok": True,
                    "scanned_at": round(time.time(), 3),
                    "path": self.home_dir,
                    "entries": entries,
                }
                self.store.save(data)
                with self._lock:
                    self._last_disk_scan = data
                return data
            except subprocess.TimeoutExpired:
                self._scan_error = "Timed out after 5 min"
            except Exception as exc:
                self._scan_error = str(exc)
            finally:
                with self._lock:
                    self._disk_scanning = False
            return {"ok": False, "error": self._scan_error}
        finally:
            self._disk_lock.release()

    def get_state(self) -> dict[str, Any]:
        with self._lock:
            stale = bool(self._latest_snapshot and (self._last_error or time.time()-self._received > 2*self.interval_s+15))
            return {
                "ok": bool(self._latest_snapshot and not stale),
                "platform": sys.platform,
                "stale": stale,
                "received": self._received,
                "home": self.home_dir,
                "recent": self._recent,
                "options": self.options,
                "menu_failed": bool(self.options["menu"] and self.menu and self.menu.poll() is not None),
                "disk_error": self._scan_error,
                "error": self._last_error,
                "demo": self.demo,
                "ssh_host": self.ssh_host,
                "interval_s": self.interval_s,
                "probe_ms": self._last_probe_ms,
                "snapshot": self._latest_snapshot,
                "disk_scan": self._last_disk_scan,
                "disk_scanning": self._disk_scanning,
            }

    def start_background_loop(self) -> None:
        def _poll_loop() -> None:
            while not self._stop_event.is_set():
                start = time.monotonic()
                self.poll_once()
                self._stop_event.wait(max(1, self.interval_s - (time.monotonic() - start)))

        def _disk_loop() -> None:
            while not self._stop_event.is_set():
                cached = self._last_disk_scan
                if cached:
                    remaining = self.disk_scan_interval_s - (time.time() - cached["scanned_at"])
                    if remaining > 0:
                        self._stop_event.wait(remaining)
                        continue
                self.scan_home_disk()
                self._stop_event.wait(self.disk_scan_interval_s)

        threading.Thread(target=_poll_loop, daemon=True, name="lab-monitor-poller").start()
        threading.Thread(target=_disk_loop, daemon=True, name="lab-monitor-disk-scan").start()

    def stop(self) -> None:
        self._stop_event.set()
        if self.menu and self.menu.poll() is None:
            self.menu.terminate()


def make_handler(service: LabMonitorService) -> type[BaseHTTPRequestHandler]:
    class Handler(BaseHTTPRequestHandler):
        def log_message(self, fmt: str, *args: Any) -> None:
            pass

        def _send_json(self, payload: dict[str, Any], status: int = HTTPStatus.OK) -> None:
            raw = json.dumps(payload, ensure_ascii=False).encode("utf-8")
            self.send_response(status)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Cache-Control", "no-store")
            self.send_header("Content-Length", str(len(raw)))
            self.end_headers()
            self.wfile.write(raw)

        def _send_file(self, path: Path) -> None:
            if not path.is_file():
                self.send_error(HTTPStatus.NOT_FOUND)
                return
            ctype, _ = mimetypes.guess_type(str(path))
            if not ctype:
                ctype = "application/octet-stream"
            if ctype.startswith("text/") or ctype in ("application/javascript", "text/javascript"):
                ctype += "; charset=utf-8"
            raw = path.read_bytes()
            self.send_response(HTTPStatus.OK)
            self.send_header("Content-Type", ctype)
            self.send_header("Cache-Control", "no-cache")
            self.send_header("Content-Length", str(len(raw)))
            self.end_headers()
            self.wfile.write(raw)

        def parse_request(self):
            if not super().parse_request():
                return False
            port = self.server.server_port
            if self.headers.get("Host") not in (f"127.0.0.1:{port}", f"localhost:{port}"):
                self.send_error(403)
                return False
            return True

        def do_POST(self):
            if self.headers.get("X-Lab-Monitor") != "1":
                self.send_error(403)
                return
            if self.path == "/api/disk-scan":
                self._send_json(service.scan_home_disk())
            elif self.path == "/api/refresh":
                self._send_json(service.poll_once())
            else:
                self.send_error(404)

        def do_GET(self) -> None:
            parsed = urlparse(self.path)
            route = parsed.path

            if route in ("/", "/index.html"):
                self._send_file(BASE_DIR / "index.html")
                return

            if route.startswith("/static/"):
                rel = route[len("/static/"):]
                candidate = (STATIC_DIR / rel).resolve()
                if STATIC_DIR.resolve() not in candidate.parents:
                    self.send_error(HTTPStatus.FORBIDDEN)
                    return
                self._send_file(candidate)
                return

            if route == "/api/identity":
                self._send_json({"app": "lab-monitor", "pid": os.getpid(), "root": str(BASE_DIR), "demo": service.demo})
                return
            if route == "/api/snapshot":
                self._send_json(service.get_state())
                return

            if route == "/api/history":
                qs = parse_qs(parsed.query)
                hours = _safe_float(qs.get("hours", ["24"])[0], 24.0)
                hours = max(1.0, min(168.0, hours))
                self._send_json(service.store.trends(hours, 600 if service.demo else service.interval_s))
                return

            self.send_error(HTTPStatus.NOT_FOUND)

    return Handler


def main() -> None:
    parser = argparse.ArgumentParser(description="LFGN Lab Monitor — local macOS SSH dashboard")
    parser.add_argument("--host", default="127.0.0.1", help="Bind address (default: 127.0.0.1)")
    parser.add_argument("--port", type=int, default=8765, help="HTTP port (default: 8765)")
    parser.add_argument("--ssh-host", default="example", help="SSH host alias (default: example)")
    parser.add_argument("--user", default="demo", help="Your Lab username (default: demo)")
    parser.add_argument("--mount", default="/home", help="Monitored mount point (default: /home)")
    parser.add_argument("--home-dir", default="/home/demo", help="Personal home dir for 2h auto-scan")
    parser.add_argument("--interval", type=int, default=60, help="Poll interval in seconds (default: 60)")
    parser.add_argument("--disk-interval", type=int, default=DISK_SCAN_INTERVAL_S, help="Home du scan interval in seconds (default: 7200)")
    parser.add_argument("--db", default="", help="SQLite history DB path")
    parser.add_argument("--check", action="store_true")
    parser.add_argument("--stop", action="store_true")
    parser.add_argument("--demo", action="store_true", help="Run with realistic simulated telemetry")
    args = parser.parse_args()

    if args.host not in ("localhost", "127.0.0.1"):
        parser.error("Only loopback is supported")
    if args.check or args.stop:
        try:
            conn = http.client.HTTPConnection("127.0.0.1", args.port, timeout=1)
            conn.request("GET", "/api/identity")
            identity = json.loads(conn.getresponse().read(4096))
            pid = identity["pid"]
            if type(pid) != int or pid <= 1 or identity != dict(app="lab-monitor", root=str(BASE_DIR), pid=pid, demo=args.demo):
                raise ValueError
            if args.stop:
                command = subprocess.check_output(["ps", "-p", str(pid), "-o", "command="], text=True)
                listeners = subprocess.check_output(["/usr/sbin/lsof", "-nP", "-a", "-p", str(pid), f"-iTCP:{args.port}", "-sTCP:LISTEN", "-t"], text=True)
                if str(BASE_DIR / "server.py") not in command or str(pid) not in listeners.split():
                    raise ValueError
                os.kill(pid, signal.SIGTERM)
                print(f"Stopped Lab Monitor (PID {pid})")
        except (OSError, http.client.HTTPException, ValueError, KeyError, TypeError, subprocess.SubprocessError):
            raise SystemExit("No verified Lab Monitor on this port")
        return
    default_db = BASE_DIR / ("demo_monitor.db" if args.demo else "lab_monitor.db")
    db_path = Path(args.db) if args.db else default_db

    service = LabMonitorService(
        ssh_host=args.ssh_host,
        target_user=args.user,
        mount_point=args.mount,
        home_dir=args.home_dir,
        interval_s=args.interval,
        db_path=db_path,
        disk_scan_interval_s=args.disk_interval,
        demo=args.demo,
    )
    server = ThreadingHTTPServer(("127.0.0.1", args.port), make_handler(service))
    service.port = server.server_port
    if not BUNDLED and sys.platform == "darwin" and not args.demo:
        service.menu = subprocess.Popen(["/usr/bin/swift", str(BASE_DIR / "Menu.swift"),
                                         str(service.port), str(os.getpid())])
    signal.signal(signal.SIGTERM, signal.default_int_handler)
    service.start_background_loop()
    mode = "DEMO" if args.demo else f"ssh {args.ssh_host}"
    print(f"Lab Monitor running at http://{args.host}:{args.port} ({mode}, {service.interval_s}s poll, {service.disk_scan_interval_s}s disk scan)")
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        service.stop()
        server.server_close()


if __name__ == "__main__":
    main()

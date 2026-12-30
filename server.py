#!/usr/bin/env python3
"""Lab Monitor private, pipe-only Linux telemetry worker."""
from __future__ import annotations

import csv
import json
import math
import os
import random
import re
import select
import signal
import sqlite3
import shlex
import sys
import subprocess
import threading
import tempfile
import time
import uuid
from contextlib import closing
from pathlib import Path
from typing import Any

from history import HistoryStore, migrate, read_only, valid_start

DISK_SCAN_INTERVAL_S = 2 * 3600
DISK_ALERT_FREE_GB = 500.0

REMOTE_PROBE_TEMPLATE = r"""
export LC_ALL=C
TARGET_USER=__TARGET_USER__
MOUNT_POINT=__MOUNT_POINT__
HOME_DIR=__HOME_DIR__
ME="${TARGET_USER:-$(whoami)}"
if [ -z "$HOME_DIR" ]; then
  if [ "$ME" = "$(whoami)" ]; then HOME_DIR="$HOME"
  elif command -v getent >/dev/null; then HOME_DIR=$(getent passwd "$ME" | cut -d: -f6)
  fi
fi
if [ -z "$MOUNT_POINT" ]; then MOUNT_POINT="${HOME_DIR:-/}"; fi
echo "===META==="
echo "probe=$$"
echo "boot=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null)"
echo "home=$HOME_DIR"
echo "path=$MOUNT_POINT"
echo "os=$(uname -sr)"
echo "cpu_name=$(awk -F ': ' '/^model name/ {print $2; exit}' /proc/cpuinfo)"
echo "tools=$(for tool in timeout python3 du nvidia-smi; do command -v "$tool" >/dev/null && printf '%s ' "$tool"; done)"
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
if command -v timeout >/dev/null; then
  timeout -k 1 3 df -B1 -P -- "$MOUNT_POINT" 2>/dev/null | tail -n 1
fi
echo "===IDENTITY_END==="
echo "===GPU==="
gpu_status=absent
if command -v nvidia-smi >/dev/null; then
  if ! command -v timeout >/dev/null; then
    gpu_status=unsupported
  else
    cards=$(timeout -k 1 2 nvidia-smi --query-gpu=index,uuid,name,utilization.gpu,memory.used,memory.total,temperature.gpu,power.draw,power.limit --format=csv,noheader,nounits 2>/dev/null)
    case $? in
      0) gpu_status=ok; echo "$cards"
         if apps=$(timeout -k 1 2 nvidia-smi --query-compute-apps=gpu_uuid,pid,used_memory --format=csv,noheader,nounits 2>/dev/null); then
           echo "===GPU_APPS==="; echo "$apps"
         fi ;;
      124|137) gpu_status=timeout ;;
      *) gpu_status=driver ;;
    esac
  fi
elif [ -e /dev/nvidia0 ] || grep -qs '^0x10de$' /sys/class/drm/card*/device/vendor; then
  gpu_status=driver
fi
echo "===GPU_STATUS==="
echo "$gpu_status"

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
for pid in $(ps -ww -u "$ME" -o pid=,args= | awk '
  $2 ~ /(^|\/)snakemake$/ {print $1; next}
  $2 ~ /(^|\/)python[.0-9]*$/ {
    i=3
    while (i<=NF && $i ~ /^-[bBdEhiIOPqsSuvVx]+$/) i++
    if ($i ~ /(^|\/)snakemake$/ || ($i == "-m" && $(i+1) == "snakemake")) print $1
  }'); do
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
    head -n 80 "$log_file" 2>/dev/null | cut -c 1-240
    echo
    echo "---SM_LOG_MID---"
    # Keep recent job transitions even when a single traceback or list of
    # inputs fills hundreds of lines. Bound both the read and the SSH payload.
    tail -c 524288 -- "$log_file" 2>/dev/null | awk '
      {bytes+=length($0)+1}
      /^[[:space:]]*((local)?(rule|checkpoint) |jobid:|Finished job|Error in (rule|checkpoint) |Trying to restart job|Restarting job|[0-9]+ of [0-9]+ steps|Nothing to be done|Exiting because a job execution failed|At least one job did not complete successfully|WorkflowError|MissingInputException|CalledProcessError|Terminating processes on user request|Cancelled by user)/ {
        rows[n%1600]=substr($0,1,240); n++
      }
      END {
        if (bytes>0 && bytes<524288 && n<=1600) print "---SM_LOG_FULL---"
        for (i=(n>1600 ? n-1600 : 0);i<n;i++) print rows[i%1600]
      }'
    echo "---SM_LOG_END---"
  fi
done
echo "===FINAL==="
"""

REMOTE_DISK_SCAN_TEMPLATE = r"""
set -o pipefail
HOME_DIR=__HOME_DIR__
runner=(nice -n 19)
if command -v ionice >/dev/null 2>&1; then runner+=(ionice -c 3); fi
"${runner[@]}" du -B1 -0 --max-depth=1 -- "$HOME_DIR" 2>/dev/null | sort -zrn | sed -zn '1,15p'
codes=("${PIPESTATUS[@]}")
if (( codes[1] || codes[2] || codes[0]>1 )); then exit 1; fi
printf '===SCAN_END===%d\n' "${codes[0]}"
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
    """Resolve visible jobs by ID. A rule may have live and failed jobs at once."""
    finished = total = percent = stats_total = latest_rule = None
    terminal = generic_error = process_error = None
    active: dict[int, str] = {}
    failed: dict[int, str] = {}
    unassigned: set[str] = set()
    pending: str | None = None
    failing = False
    in_job_stats = False
    in_tail = "---SM_LOG_MID---" not in log_text
    complete = "---SM_LOG_FULL---" in log_text

    def close_block():
        # A truncated error block cannot identify which of several same-name
        # jobs failed. Omit uncertain IDs instead of guessing a count.
        nonlocal pending
        if pending and failing:
            unassigned.add(pending)
            for ident in [i for i, name in active.items() if name == pending]:
                del active[ident]
        pending = None

    for raw in log_text.splitlines():
        line = raw.strip()
        if line == "---SM_LOG_MID---":
            # The header supplies job statistics only. It can overlap the tail
            # or precede a gap, so never carry open jobs across this boundary.
            in_tail = True
            in_job_stats = False
            continue
        if line.startswith("Job stats:"):
            in_job_stats = True
            continue
        if in_job_stats:
            if match := re.fullmatch(r"total\s+(\d+)", line):
                stats_total = int(match[1])
                in_job_stats = False
                continue
            if not line:
                in_job_stats = False
        if not in_tail:
            continue
        rule = re.match(r"((?:local|Error in )?(?:rule|checkpoint))\s+([A-Za-z0-9_.-]+)\s*:", line, re.I)
        if rule and not rule[1].lower().startswith("error"):
            latest_rule = rule[2]
        step = re.match(r"(\d+)\s+of\s+(\d+)\s+steps\s*\((\d+(?:\.\d+)?)%\)\s+done", line)
        if step:
            finished, total, percent = int(step[1]), int(step[2]), float(step[3])
        if rule:
            close_block()
            failing = rule[1].lower().startswith("error")
            pending = rule[2]
            if failing:
                # Snakemake commonly prints CalledProcessError just before the
                # named failure. Treat these as one failure, including on retry.
                process_error = None
        elif pending and (job := re.match(r"jobid:\s*(\d+)\b", line, re.I)):
            ident = int(job[1])
            active.pop(ident, None)
            failed.pop(ident, None)
            if failing:
                failed[ident] = pending
            else:
                active[ident] = pending
            pending = None
        elif done := re.match(r"Finished job(?:id)?\s*:?\s*(\d+)\b", line, re.I):
            close_block()
            active.pop(int(done[1]), None)
            failed.pop(int(done[1]), None)
        elif retry := re.match(r"(?:Trying to restart|Restarting) job\s+(\d+)\b", line, re.I):
            close_block()
            # A retry request alone does not prove that the new attempt started.
            active.pop(int(retry[1]), None)
        elif line.startswith(("Terminating processes on user request", "Cancelled by user")):
            terminal = "interrupted"
        elif line.startswith(("Exiting because a job execution failed", "WorkflowError",
                              "MissingInputException", "At least one job did not complete successfully")):
            if terminal != "interrupted":
                terminal = "failed"
            generic_error = generic_error or line[:180]
        elif line.startswith("Nothing to be done") or (step and finished == total and total):
            terminal = "completed"
        elif line.startswith("CalledProcessError"):
            process_error = line[:180]
    close_block()

    inferred = total is None and bool(stats_total)
    if inferred:
        total = stats_total
        if complete:
            finished, percent = 0, 0.0
    if terminal:
        active.clear()
    if terminal == "completed":
        failed.clear()
        unassigned.clear()
        generic_error = process_error = None

    def group(jobs):
        names: dict[str, list[int]] = {}
        for ident, name in sorted(jobs.items()):
            names.setdefault(name, []).append(ident)
        return names

    failed_jobs = group(failed)
    for name in unassigned:
        failed_jobs[name] = []
    running_jobs = group(active)
    summary = generic_error or process_error
    if failed_jobs:
        summary = ("Error in rule " + ", ".join(sorted(failed_jobs)) + ":")[:180]
    return {
        "inferred_zero": inferred and complete,
        "finished_steps": finished,
        "total_steps": total,
        "progress_pct": percent,
        "latest_rule": latest_rule,
        "has_error": bool(summary),
        "rules": sorted(running_jobs),
        "running_jobs": running_jobs,
        "failed_jobs": failed_jobs,
        "terminal": terminal,
        "error_summary": summary,
    }


def _derive_workflow_name(cwd: str, args: str) -> str:
    """Choose a concise workflow identifier from --directory/-d or cwd."""
    m = re.search(r"(?:^|\s)(?:--directory|-d)(?:=|\s+)(\S+)", args)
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
            cards[uuid] = dict(zip(keys, map(number, values)), index=int(index), uuid=uuid, name=name,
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
                command=proc.get("short_cmd") if proc.get("user") == me else proc.get("executable"),
                used_mib=number(row[2])))
    except (csv.Error, ValueError):
        return []
    return sorted(cards.values(), key=lambda card: card["index"])


def process_age(seconds, ticks, hz, uptime, now):
    """Use the kernel boot clock when possible. ps can report a wrapped etimes."""
    if 0 < uptime < now:
        launched = _safe_float(ticks) / hz
        if 0 < launched <= uptime:
            return int(uptime - launched)
        if seconds > uptime:
            return None
    return seconds if 0 <= seconds < now else None


def parse_probe_output(
    raw: str,
    target_user: str,
    prev_ticks: dict[int, tuple[int, float, str]],
    prev_total_cpu: tuple[int, int, int] | None,
    interval_s: int = 60, threshold: float = DISK_ALERT_FREE_GB,
    *, inventory=None,
) -> tuple[dict[str, Any], dict[int, tuple[int, float, str]], tuple[int, int, int] | None]:
    """Parse structured remote probe output into a normalized dashboard snapshot."""
    sections: dict[str, list[str]] = {}
    current: str | None = None
    for line in raw.splitlines():
        if line in ("===META===", "===LOADAVG===", "===MEMINFO===", "===CPUSTAT===", "===DF===", "===IDENTITY_END===", "===GPU===", "===GPU_APPS===", "===GPU_STATUS===", "===PS===", "===PROC_TICKS===", "===SNAKEMAKE===", "===FINAL===", "===END==="):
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
    hostname = meta.get("hostname", "unknown")
    me = target_user or meta.get("whoami", "")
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
        "mount": meta.get("path", "/"),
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
            mount = " ".join(parts[5:])
            gb = 1024 ** 3
            # Match Linux `df -h`: exclude root-only reserved blocks so Used + Free == 100%
            usable_b = used_b + avail_b if (used_b + avail_b) > 0 else total_b
            total_gb = usable_b / gb
            used_gb = used_b / gb
            free_gb = avail_b / gb
            used_pct = (used_b / usable_b * 100.0) if usable_b > 0 else 0.0
            free_pct = (avail_b / usable_b * 100.0) if usable_b > 0 else 0.0
            if threshold == 0 and total_gb > 0:
                threshold = min(500, max(1, round(total_gb / 10)), total_gb / 2)
            disk = {
                "mount": mount,
                "total_gb": round(total_gb, 1),
                "used_gb": round(used_gb, 1),
                "free_gb": round(free_gb, 1),
                "used_pct": round(used_pct, 2),
                "free_pct": round(free_pct, 2),
                "alert": free_gb < threshold,
            }

    disk["available"] = disk["total_gb"] > 0
    if not disk["available"] and "tools" in meta and "timeout" not in meta["tools"].split():
        disk["issue"] = "missingTimeout"
    disk["threshold"] = threshold
    curr_ticks: dict[int, tuple[int, float, str]] = {}
    for line in sections.get("PROC_TICKS", []):
        parts = line.split()
        if len(parts) in (2, 3):
            pid = _safe_int(parts[0], -1)
            ticks = _safe_int(parts[1], -1)
            if pid > 0 and ticks >= 0:
                curr_ticks[pid] = (ticks, now_s, parts[2] if len(parts) == 3 else "")

    procs: dict[int, dict[str, Any]] = {}
    probe = _safe_int(meta.get("probe", "0"))
    for line in sections.get("PS", []):
        m = re.match(
            r"^\s*(\d+)\s+(\d+)\s+(\S+)\s+([\d.]+)\s+(\d+)\s+(-?\d+)\s+(\S+)\s+(.*)$",
            line,
        )
        if not m:
            continue
        pid = int(m.group(1))
        ppid = int(m.group(2))
        user = m.group(3)
        pcpu = _safe_float(m.group(4))
        rss_kb = int(m.group(5))
        etimes = process_age(int(m.group(6)), curr_ticks.get(pid, (0, 0, ""))[2],
                             clk_tck, uptime_s, now_s)
        stat = m.group(7)
        args = m.group(8).strip()
        if probe and (pid == probe or ppid == probe):
            continue

        cores = pcpu / 100.0
        if pid in curr_ticks and pid in prev_ticks:
            prev_t, prev_ts, start = prev_ticks[pid]
            dt = now_s - prev_ts
            d_ticks = curr_ticks[pid][0] - prev_t
            if start == curr_ticks[pid][2] and 0.5 <= dt <= max(300.0, interval_s * 2.5 + 30) and d_ticks >= 0:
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
            "start": curr_ticks.get(pid, (0, 0, ""))[2],
            "executable": os.path.basename(args.split(maxsplit=1)[0]) if args else "—",
            "args": args if user == me else "",
            "short_cmd": _short_cmd(args) if user == me else _short_cmd(args.split(maxsplit=1)[0] if args else ""),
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
                parsed_log = parse_snakemake_log("\n".join(log_buf))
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
        if proc["user"] == me and re.match(r"^(?:\S*/)?(?:snakemake|python[.0-9]*\s+(?:-[bBdEhiIOPqsSuvVx]+\s+)*(?:-m\s+|\S*/)?snakemake)(?:\s|$)", proc["args"]):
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
    cards = parse_gpus(sections, procs, me)
    gpu_by_pid = {}
    for card in cards:
        for item in card["processes"] or ():
            gpu_by_pid.setdefault(item["pid"], {})[card["uuid"]] = dict(
                index=card["index"], mib=item["used_mib"])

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
            p["root"] = owner_root

    workflows: list[dict[str, Any]] = []
    for root_pid in sorted(sm_roots):
        root_proc = procs.get(root_pid)
        meta_info = sm_meta.get(root_pid, {})
        members = sm_children.get(root_pid, [])
        wf_cores = sum(m["cores"] for m in members)
        wf_rss_gb = sum(m["rss_gb"] for m in members)
        elapsed_s = root_proc["etimes"] if root_proc else None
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

        child_rows = sorted((p for p in members if p["pid"] != root_pid),
                            key=lambda x: (x["cores"], x["rss_gb"]), reverse=True)[:5]
        devices = sorted({d["index"] for p in members for d in gpu_by_pid.get(p["pid"], {}).values()})

        workflows.append(
            {
                "pid": root_pid,
                "start": curr_ticks.get(root_pid, (0, 0, ""))[2],
                "boot": meta.get("boot", ""),
                "gpuSlots": devices,
                "rules": meta_info.get("rules", []),
                "running_jobs": meta_info.get("running_jobs", {}),
                "failed_jobs": meta_info.get("failed_jobs", {}),
                "terminal": meta_info.get("terminal"),
                "error_summary": meta_info.get("error_summary"),
                "name": _derive_workflow_name(cwd, args),
                "cwd": cwd,
                "status": status,
                "cores": round(wf_cores, 2),
                "rss_gb": wf_rss_gb,
                "elapsed_s": elapsed_s,
                "proc_count": len(members),
                "inferred_zero": meta_info.get("inferred_zero", False),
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
                "gpuSlots": set(),
                "gpuMiB": 0,
            },
        )
        entry["cores"] += p["cores"]
        entry["rss_gb"] += p["rss_gb"]
        entry["total_procs"] += 1
        for device in gpu_by_pid.get(p["pid"], {}).values():
            entry["gpuSlots"].add(device["index"])
            v = device["mib"]
            entry["gpuMiB"] = None if v is None or entry["gpuMiB"] is None else entry["gpuMiB"] + v
        if p["cores"] >= 0.05 or p["rss_gb"] >= 0.1 or p["pid"] in gpu_by_pid:
            entry["active_procs"] += 1

    users_list: list[dict[str, Any]] = []
    for entry in user_map.values():
        if entry["is_me"] or entry["cores"] >= 0.05 or entry["rss_gb"] >= 0.2 or entry["gpuSlots"]:
            users_list.append(
                {
                    "user": entry["user"],
                    "is_me": entry["is_me"],
                    "cores": round(entry["cores"], 2),
                    "rss_gb": round(entry["rss_gb"], 2),
                    "active_procs": entry["active_procs"],
                    "total_procs": entry["total_procs"],
                    "gpuSlots": sorted(entry["gpuSlots"]),
                    "gpuMiB": entry["gpuMiB"] if entry["gpuSlots"] else None,
                }
            )
    users_list.sort(key=lambda u: (u["cores"], u["rss_gb"]), reverse=True)

    my_cores = sum(p["cores"] for p in procs.values() if p["user"] == me)
    proc_others = sum(p["cores"] for p in procs.values() if p["user"] != me)
    busy = sys_busy_cores if sys_busy_cores is not None else min(total_cores, my_cores + proc_others)
    attributed = my_cores * min(1, busy / max(my_cores + proc_others, 0.001))
    my_mem_gb = sum(p["rss_gb"] for p in procs.values() if p["user"] == me)
    swap = mem_kib.get("SwapTotal", 0)
    if inventory is not None:
        # Keep the full list in worker memory, separate from the dashboard pipe
        # and the persisted workflow cache. Never guess an owner for a GPU-only PID.
        for pid in gpu_by_pid.keys() - procs.keys():
            procs[pid] = dict(pid=pid, user=None, cores=None, rss_gb=None, short_cmd="—", args="")
        for pid, p in procs.items():
            start = p.get("start")
            p["stamp"] = meta.get("boot", "") + ":" + start if start else str(now_s)
            p["devices"] = gpu_by_pid.get(pid, {})
            inventory.append(p)
    gpu_status = next(iter(sections.get("GPU_STATUS", [])), "ok" if cards else "absent")
    snapshot = {
        "login": meta.get("whoami", ""),
        "home": meta.get("home", ""),
        "os": meta.get("os", ""),
        "cpuName": meta.get("cpu_name", ""),
        "tools": meta.get("tools", "").strip(),
        "gpuStatus": "driver" if gpu_status == "ok" and not cards else gpu_status,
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
        "gpus": cards,
        "workflows": workflows,
        "users": users_list,
    }
    return snapshot, curr_ticks, new_total_cpu


def ssh_command(profile, socket=None):
    host = profile["host"]
    if not re.fullmatch(r"[A-Za-z0-9_:][A-Za-z0-9_.:-]*", host):
        raise ValueError("Invalid SSH host or alias")
    for key in ("login", "user"):
        if profile.get(key) and not re.fullmatch(r"[a-zA-Z0-9_][a-zA-Z0-9_.@-]*", profile[key]):
            raise ValueError("Invalid username")
    if profile.get("home") and (".." in Path(profile["home"]).parts or not os.path.normpath(profile["home"]).strip("/")):
        raise ValueError("Choose a personal directory")
    for key in ("home", "mount", "key"):
        path = profile.get(key, "")
        if path and (not path.startswith("/") or any(ord(c) < 32 for c in path)):
            raise ValueError("Expected an absolute path")
    args = ["/usr/bin/ssh", "-oBatchMode=yes", "-oStrictHostKeyChecking=yes",
            "-oClearAllForwardings=yes", "-oForwardAgent=no", "-oPermitLocalCommand=no",
            "-oConnectTimeout=8", "-oServerAliveInterval=10", "-oServerAliveCountMax=2"]
    if socket:
        args += ["-oControlMaster=auto", "-oControlPersist=10m", "-S", str(socket)]
    else:
        args += ["-oControlMaster=no", "-S", "none"]
    if profile.get("port"):
        if not 1 <= int(profile["port"]) <= 65535:
            raise ValueError("Invalid port")
        args += ["-p", str(int(profile["port"]))]
    if profile.get("login"):
        args += ["-l", profile["login"]]
    if profile.get("key"):
        if not Path(profile["key"]).is_file():
            raise ValueError("Private key file unavailable")
        args += ["-oIdentitiesOnly=yes", "-i", profile["key"]]
    return args + ["--", host]


def failure(stderr, profile):
    error = stderr.lower()
    if "identification has changed" in error or "host key for" in error and "has changed" in error:
        return "changed"
    if "revoked" in error:
        return "changed"
    if "host key verification failed" in error:
        return "unknownHost"
    if "unprotected private key file" in error or "bad permissions" in error or "are too open" in error:
        return "keyPermissions"
    if "permission denied" in error or "authentication failed" in error or "load key" in error:
        return "key" if profile.get("key") else "auth"
    if "timed out" in error:
        return "timeout"
    if "could not resolve hostname" in error:
        return "dns"
    if "connection refused" in error:
        return "refused"
    return "network"


def close_master(socket, host):
    if socket and socket.exists():
        try:
            subprocess.run(["/usr/bin/ssh", "-F", "/dev/null", "-S", str(socket),
                            "-O", "exit", "--", host],
                           capture_output=True, stdin=subprocess.DEVNULL, timeout=0.75)
        except (OSError, subprocess.TimeoutExpired):
            pass


class LabMonitorService:
    """A single connection profile and its independent sampling state."""

    def __init__(
        self,
        ssh_host: str,
        target_user: str,
        mount_point: str,
        home_dir: str,
        interval_s: int,
        db_path: Path,
        disk_scan_interval_s: int = DISK_SCAN_INTERVAL_S,
        demo: bool = False, *, profile=None, socket=None, days=7, emit=None, testing=False,
    ) -> None:
        self.ssh_host = ssh_host
        self.target_user = target_user
        self.mount_point = mount_point
        self.home_dir = home_dir
        self.interval_s = max(10, interval_s)
        self.disk_scan_interval_s = max(300, disk_scan_interval_s) if disk_scan_interval_s else 0
        self.profile = profile or {"host": ssh_host, "threshold": 500}
        self.socket = socket
        self.emit = emit or (lambda **event: None)
        self.testing = testing
        self.error_kind = None
        self.paused = False
        self.retry = None
        self._children = set()
        self._wake = threading.Event()
        self._scan = threading.Event()
        self._manual = False
        self.demo = demo
        archive = self.profile.get("archive") or {}
        self.store = HistoryStore(db_path, 600 if demo else self.interval_s, archive.get("days", days),
                                  archive.get("mode", "original"))

        self._lock = threading.Lock()
        self._poll_lock = threading.Lock()
        self._disk_lock = threading.Lock()
        self._prev_ticks: dict[int, tuple[int, float, str]] = {}
        self._prev_total_cpu: tuple[int, int, int] | None = None
        self._latest_snapshot: dict[str, Any] | None = None
        self._inventory = None
        self._page_snapshot = None
        self._pending_results = []
        self._storage_error = None
        self._saved_at = None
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
        self._failures = 0
        self._renew_master = False
        self._low = self.store.load("low") or False
        self.threshold = self.profile.get("threshold", 0)
        self.identity = self.store.load("identity") or {}
        if self.demo:
            self._seed_demo_history()

    def _publish(self, snap, rows, probe_ms):
        runs = {w["pid"]: w["runID"] for w in snap["workflows"] if "runID" in w}
        for row in rows:
            row["workflow"] = runs.get(row.get("root"))
        # The dashboard only needs counts. Names, commands and GPU ownership
        # are available through the bounded, on-demand process query.
        for card in snap["gpus"]:
            apps = card.pop("processes", None)
            card["processCount"] = len({p["pid"] for p in apps}) if apps is not None else None
        snap["owners"] = sorted({p["user"] for p in rows if p.get("user")})
        with self._lock:
            self._inventory = (uuid.uuid4().hex, snap["timestamp"], rows)
            self._latest_snapshot = snap
            self._received = time.time()
            self._last_probe_ms = probe_ms
            self._last_error = None

    def processes(self, request):
        """Filter the whole visible sample first. Navigation pins a single snapshot."""
        token = request.get("token")
        if token and (not self._page_snapshot or token != self._page_snapshot[0]):
            raise ValueError("Process snapshot expired")
        if not token:
            with self._lock:
                self._page_snapshot = self._inventory
        if not self._page_snapshot:
            return dict(page=0, limit=100, total=0, rows=[])
        token, at, rows = self._page_snapshot
        owner, gpu = request.get("owner"), request.get("gpu")
        workflow = request.get("workflow")
        query = request.get("query", "").strip().casefold()
        sort = request.get("sort", "cores")
        if sort not in ("cores", "rss_gb", "vram", "pid", "etimes", "user", "short_cmd"):
            raise ValueError("Invalid sort column")
        def matches(p):
            return ((owner is None or p["user"] == owner)
                    and (not workflow or p.get("workflow") == workflow)
                    and (not gpu or (p["devices"] if gpu == "*" else gpu in p["devices"]))
                    and (not query or query in f"{p['pid']} {p['user'] or ''} {p['short_cmd']}".casefold()))
        def key(p):
            if sort == "vram":
                values = [d["mib"] for uid,d in p["devices"].items() if gpu in (None, "*", uid)]
                return sum(values) if values and None not in values else None
            value = p.get(sort)
            return value.casefold() if isinstance(value, str) else value
        known, missing = [], []
        for p in rows:
            if matches(p):
                value = key(p)
                if value is None:
                    missing.append(p)
                else:
                    known.append((value, p))
        known.sort(key=lambda item: item[1]["pid"])
        known.sort(key=lambda item: item[0], reverse=request.get("descending", True))
        items = [p for _,p in known] + sorted(missing, key=lambda p: p["pid"])
        limit = 100
        page = max(0, min(request.get("page", 0), (len(items)-1)//limit))
        return dict(page=page, limit=limit, total=len(items), token=token, timestamp=at,
                    rows=items[page*limit:(page+1)*limit])

    def _ssh_base_cmd(self) -> list[str]:
        # A fresh connection after repeated transport failures leaves a running
        # scan's private master intact. Never touch a user's external master.
        return ssh_command(self.profile, None if self._renew_master else self.socket)

    def _exchange(self, child, script, timeout, scan):
        # Keep previous log paths out of the initial request. Bash can continue
        # collecting GPU and process data while we check this channel's header.
        suffix = 'echo "===END==="\n'
        if not scan and (not self._active or not self.identity):
            return child.communicate(script + suffix, timeout=timeout)
        deadline = time.monotonic() + timeout
        prelude = ('echo "===META==="\necho "hostname=$(hostname -s 2>/dev/null || hostname)"\n'
                   'echo "whoami=$(whoami)"\necho "===IDENTITY_END==="\n') if scan else script
        streams = {child.stdout: bytearray(), child.stderr: bytearray()}
        header, errors = streams.values()
        try:
            child.stdin.write(prelude)
            child.stdin.flush()
        except BrokenPipeError:
            return child.communicate(timeout=timeout)
        while child.stdout in streams and b"\n===IDENTITY_END===\n" not in header:
            ready = select.select(list(streams), [], [], max(0, deadline - time.monotonic()))[0]
            if not ready:
                raise subprocess.TimeoutExpired("ssh", timeout)
            for stream in ready:
                chunk = os.read(stream.fileno(), 8192)
                if chunk:
                    streams[stream].extend(chunk)
                else:
                    del streams[stream]
        first = header.decode(errors="replace")
        meta = first.partition("===META===\n")[2].split("===", 1)[0]
        fields = dict(line.split("=", 1) for line in meta.splitlines() if "=" in line)
        expected = self.identity
        matches = ("\n===IDENTITY_END===\n" in first and bool(expected.get("hostname") and expected.get("login"))
                   and fields.get("hostname") == expected["hostname"]
                   and fields.get("whoami") == expected["login"]
                   and (self.target_user or fields.get("whoami")) == expected.get("user"))
        if not scan and "mount" in expected:
            df = first.partition("===DF===\n")[2].partition("===IDENTITY_END===\n")[0].split()
            matches = matches and " ".join(df[5:]) == expected["mount"]
        if scan:
            rest = script if matches else 'echo "Server identity not verified" >&2; exit 1\n'
        else:
            rest = (self._final_checks() + "\n" if matches else "") + suffix
        out, err = child.communicate(rest, timeout=max(0, deadline - time.monotonic()))
        return ("" if scan else first) + out, errors.decode(errors="replace") + err

    def _run_ssh(self, script, timeout, *, scan=False):
        # Keep handles to local clients so a server switch cancels an in-flight scan.
        try:
            command = self._ssh_base_cmd() + ["bash", "-s"]
        except ValueError:
            if not scan:
                self.error_kind = "configuration"
            raise
        with self._lock:
            if self._stop_event.is_set():
                raise InterruptedError("Closed session")
            child = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                     stderr=subprocess.PIPE, text=True, errors="replace",
                                     env=dict(os.environ, LC_ALL="C"))
            self._children.add(child)
        try:
            stdout, stderr = self._exchange(child, script, timeout, scan)
            return subprocess.CompletedProcess(command, child.returncode, stdout, stderr)
        except Exception:
            child.kill()
            with child:
                child.wait()
            raise
        finally:
            with self._lock:
                self._children.discard(child)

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
                    "gpus": [{"index": j, "uuid": "GPU-" + chr(97+j), "util_pct": round(45+40*math.sin(i/6+j*2)),
                              "used_mib": 1024*(10+6*j+4*math.cos(i/8+j)),
                              "temp_c": 55+12*math.sin(i/6+j*2), "watts": 160+60*math.sin(i/6+j*2)} for j in (0,1)],
                    "cpu": {"total_cores": 96, "mine_cores": round(mine, 2), "others_cores": round(others, 2)},
                    "memory": {"total_gb": 512.0, "mine_gb": round(mem_mine, 1), "used_gb": round(mem_mine + mem_others, 1)},
                    "disk": {"free_gb": round(378.0 - (144 - i) * 0.06, 1)},
                    "load_avg": [round(mine + others + 1.4, 2)],
                }, finished=[dict(ended=ts, last_seen=ts-60, pid=18000+i, started=ts-3600,
                                  name=f"work/batch-{i:02}", status="failed" if i==4 else "completed",
                                  finished_steps=12 if i==4 else 40, total_steps=40,
                                  peak_cores=18, peak_rss_gb=36, error_summary="Error in rule count:" if i==4 else None)]
                if i in (2,4,12) else []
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
        user2_cores = round(max(12.0, 24.4 + self._rng.uniform(-2.0, 2.0)), 2)
        user3_cores = round(max(4.0, 11.2 + self._rng.uniform(-1.5, 1.5)), 2)
        user4_cores = round(max(1.0, 3.6 + self._rng.uniform(-0.5, 0.5)), 2)
        others_cores = round(user2_cores + user3_cores + user4_cores, 2)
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
                        "1, GPU-b, NVIDIA RTX 5880 Ada Generation, 82, 8210, 49140, 58, 169, 285"],
                "GPU_APPS": ["GPU-a, 17230, 12400", "GPU-b, 17230, 2048", "GPU-b, 17231, 6144"],
            }, {17230: {"user": "user2", "executable": "python3"},
                17231: {"user": "user3", "executable": "worker"}}, self.target_user),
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
                "threshold": 500,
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
                    "proc_count": 4,
                    "finished_steps": steps_done,
                    "total_steps": 48,
                    "progress_pct": round(steps_done / 48 * 100, 1),
                    "rules": ["star_align_sample_demo", "miniprot"], "latest_rule": "star_align_sample_demo",
                    "log_file": "/home/demo/projects/example/.snakemake/log/example.snakemake.log",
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
                    "status": "error",
                    "failed_jobs": {"count":[4,8]},
                    "running_jobs": {"diamond_bidirectional_blast":[12]},
                    "cores": wf2_cores,
                    "rss_gb": 21.8,
                    "elapsed_s": 4260 + self._demo_step * 60,
                    "proc_count": 2,
                    "finished_steps": 6,
                    "total_steps": 9,
                    "progress_pct": 66.7,
                    "rules": ["diamond_bidirectional_blast"],
                    "latest_rule": "diamond_bidirectional_blast",
                    "log_file": "/home/demo/projects/example/.snakemake/log/sample.snakemake.log",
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
                {"user": self.target_user or "demo", "is_me": True, "cores": mine_cores, "rss_gb": mine_mem},
                {"user": "user2", "is_me": False, "cores": user2_cores, "rss_gb": 118.2},
                {"user": "user3", "is_me": False, "cores": user3_cores, "rss_gb": 52.8},
                {"user": "user4", "is_me": False, "cores": user4_cores, "rss_gb": 15.4},
            ],
        }

    def _demo_processes(self, snap):
        me = snap["user"]
        rows = snap.pop("other_my_procs")
        for wf in snap["workflows"]:
            children = wf["children"]
            for child in children:
                child["root"] = wf["pid"]
            rows.extend(children)
            rows.append(dict(pid=wf["pid"],root=wf["pid"],short_cmd="snakemake", args="snakemake --cores 24",
                             cores=round(wf["cores"]-sum(p["cores"] for p in children),2),
                             rss_gb=max(0, wf["rss_gb"]-sum(p["rss_gb"] for p in children)),etimes=wf["elapsed_s"]))
        for i,u in enumerate(snap["users"]):
            u["active_procs"] = u["total_procs"] = 1 if i else len(rows)
            if i:
                rows.append(dict(pid=17229+i, user=u["user"], cores=u["cores"],rss_gb=u["rss_gb"],
                                 short_cmd=["", "python3","worker","Rscript"][i],args="",etimes=4100-i*117))
        for p in rows:
            p.setdefault("user", me)
            p.update(stamp="demo",stat="R",devices={})
            for g in snap["gpus"]:
                for item in g["processes"]:
                    if item["pid"] == p["pid"]:
                        p["devices"][g["uuid"]] = dict(index=g["index"],mib=item["used_mib"])
            if p["devices"]:
                owner = next(u for u in snap["users"] if u["user"]==p["user"])
                owner.update(gpuSlots=[v["index"] for v in p["devices"].values()],
                             gpuMiB=sum(v["mib"] for v in p["devices"].values()))
        return rows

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
        continuing = set()
        warnings = []
        final = dict(re.findall(r"^FINAL\|(\d+)\n(.*?)(?=^FINAL\||^===END===|\Z)", raw.partition("===FINAL===\n")[2], re.M | re.S))
        for wf in snap["workflows"]:
            pid = str(wf["pid"])
            old = self._active.get(pid, {})
            age = wf.get("elapsed_s")
            uptime = snap.get("uptime_s") or 0
            if age is not None and (age < 0 or age >= now or 0 < uptime < age):
                wf["elapsed_s"] = age = None
            started = now - age if age is not None else None
            previous = valid_start(old.get("started"), now)
            if previous and uptime and now - previous > uptime + 3:
                previous = None
            # A missing duration must not turn a continuing job into a new run
            # on every poll. A changed kernel start tick still signals PID reuse.
            if ((old.get("boot") and wf.get("boot") and old["boot"] != wf["boot"])
                    or (old.get("start") and wf.get("start") and old["start"] != wf["start"])
                    or (not (old.get("start") and wf.get("start")) and not self.demo
                        and previous and started and abs(started - previous) > 3)):
                old = {}
                previous = None
            if old:
                continuing.add(pid)
            wf["runID"] = old.get("runID") or uuid.uuid4().hex
            steps = wf["finished_steps"]
            if (steps is None or wf.get("inferred_zero")) and old.get("finished_steps") is not None:
                wf.update(finished_steps=old["finished_steps"], total_steps=old.get("total_steps"),
                          progress_pct=old.get("progress_pct"), previousProgress=True)
            changed = old.get("finished_steps") is not None and steps is not None and steps > old["finished_steps"]
            wf["progress_at"] = now if changed else old.get("progress_at")
            record = {k: v for k, v in wf.items() if k not in ("children", "rules", "running_jobs", "failed_jobs")}
            for key in ("log_file", "terminal", "finished_steps", "total_steps"):
                if record.get(key) in (None, ""):
                    record[key] = old.get(key)
            record["log_file"] = record.get("log_file") or ""
            record["started"] = previous or started
            record["start"] = wf.get("start") or old.get("start")
            record["last_seen"] = now
            # Warn once per run. A retry or another failing rule does not
            # represent a new workflow, and its terminal result stays separate.
            record["warned"] = old.get("warned", False)
            if wf.get("status") == "error" and not record["warned"] and not wf.get("terminal"):
                record["warned"] = True
                warnings.append(wf)
            for key in ("cores", "rss_gb"):
                record["peak_"+key] = max(old.get("peak_"+key, 0), wf[key])
            current[pid] = record
        finished = []
        for pid, old in self._active.items():
            if pid in continuing:
                continue
            tail = parse_snakemake_log(final.get(pid, ""))
            result = tail["terminal"] or old.get("terminal") or "unknown"
            # A final tail can contain only the generic exit message. Keep
            # the more specific rule failure when the job has actually failed.
            summary = tail["error_summary"] or old.get("error_summary")
            if result == "failed" and not tail["failed_jobs"] and (old.get("error_summary") or "").startswith("Error in rule "):
                summary = old["error_summary"]
            row = dict(old, ended=now, status=result, error_summary=None if result == "completed" else summary)
            if tail["finished_steps"] is not None and tail["total_steps"]:
                row.update({k: tail[k] for k in ("finished_steps", "total_steps", "progress_pct")})
            finished.append(row)
        disk = snap["disk"]
        available = disk.get("available", True)
        if available:
            try:
                disk["changes"], disk["changeAges"] = self.store.changes(snap, self.interval_s)
            except (sqlite3.Error, OSError):
                disk["changes"], disk["changeAges"] = {}, {}
        metadata = {"identity": self.identity, "low": disk["alert"] if available else self._low}
        self._active = current
        # Retain only the fields that can be saved to the outcome table.
        self._pending_results.extend({k: row.get(k) for k in
            ("ended","pid","started","name","status","finished_steps","total_steps",
             "peak_cores","peak_rss_gb","error_summary","last_seen","runID")} for row in finished)
        try:
            conflict = self.store.insert(snap, runs_key=self._runs_key, active=current,
                                         finished=self._pending_results, metadata=metadata)
        except (sqlite3.Error, OSError):
            self._storage_error = "database"
        else:
            self._pending_results.clear()
            self._storage_error = "clockConflict" if conflict else None
            if not conflict:
                self._saved_at = now
        if warnings:
            self._notify("ruleError", warnings[0]["name"] if len(warnings)==1 else "",
                         warnings[0]["runID"], runs=[w["runID"] for w in warnings])
        for row in finished:
            if row["status"] != "unknown":
                self._notify(row["status"], row["name"], row.get("runID") or f"{row['pid']}-{row['started']}",
                             outcome=dict(pid=row["pid"], time=now))

    def _notify(self, kind, detail="", key="", **destination):
        if not self.demo and not self.testing:
            self.emit(event=kind, detail=detail, key=kind + ":" + key, **destination)

    def _accept(self, snap):
        ident = {k: snap[k] for k in ("hostname", "login", "user")}
        previous = self.identity
        if snap["disk"]["available"]:
            ident["mount"] = snap["disk"]["mount"]
        if not ident["login"] or not ident["hostname"] or any(k in previous and previous[k] != v for k, v in ident.items()):
            self.error_kind = "identity"
            raise ValueError("Host, login or volume changed. Save as a new profile.")
        if not self.testing:
            self.identity = {**previous, **ident}
        self.home_dir = snap.get("home") or self.profile.get("home", "")
        if not self.home_dir:
            self._scan_error = "Home directory unavailable"

    def poll_once(self) -> dict[str, Any]:
        with self._poll_lock:
            t0 = time.monotonic()
            if self.demo:
                snap = self._make_demo_snapshot()
                rows = self._demo_processes(snap)
                probe_ms = int((time.monotonic() - t0) * 1000) + 18
                self._record(snap)
                self._publish(snap, rows, probe_ms)
                return self.get_state()

            variables = {"TARGET_USER": self.target_user, "MOUNT_POINT": self.mount_point,
                         "HOME_DIR": self.profile.get("home", self.home_dir)}
            script = re.sub(r"__(TARGET_USER|MOUNT_POINT|HOME_DIR)__",
                            lambda m: shlex.quote(variables[m[1]]),
                            REMOTE_PROBE_TEMPLATE)
            self.error_kind = None
            try:
                if self._failures >= 2 and not self.paused:
                    self._renew_master = True
                res = self._run_ssh(script, 24)
                probe_ms = int((time.monotonic() - t0) * 1000)
                if res.returncode != 0:
                    err = (res.stderr or f"SSH exited with code {res.returncode}").strip()
                    self.error_kind = failure(err, self.profile)
                    raise RuntimeError(err)
                if not res.stdout.rstrip().endswith("===END==="):
                    raise ValueError("Incomplete SSH probe")
                rows = []
                snap, new_ticks, new_cpu = parse_probe_output(
                    res.stdout,
                    self.target_user,
                    self._prev_ticks,
                    self._prev_total_cpu if time.time() - self._received <= 2*self.interval_s+15 else None,
                    self.interval_s, self.threshold, inventory=rows if not self.testing else None,
                )
                if self._stop_event.is_set():
                    return self.get_state()
                self._accept(snap)
                # Retire only our own master, after the independent probe has
                # passed identity checks and no directory scan is using it.
                if self._renew_master and self._disk_lock.acquire(blocking=False):
                    try:
                        close_master(self.socket, self.ssh_host)
                        self._renew_master = False
                    finally:
                        self._disk_lock.release()
                if not self.testing:
                    self._record(snap, res.stdout)
                self._prev_ticks = new_ticks
                self._prev_total_cpu = new_cpu
                self._publish(snap, rows, probe_ms)
            except subprocess.TimeoutExpired:
                probe_ms = int((time.monotonic() - t0) * 1000)
                with self._lock:
                    self.error_kind = "timeout"
                    self._last_error = "SSH probe timed out"
                    self._last_probe_ms = probe_ms
            except Exception as exc:
                probe_ms = int((time.monotonic() - t0) * 1000)
                with self._lock:
                    if isinstance(exc, sqlite3.Error):
                        self.error_kind = "database"
                    self._last_error = str(exc)
                    self._last_probe_ms = probe_ms
            if self._last_error:
                self._failures += 1
                self.paused = self.error_kind in ("changed", "unknownHost", "auth", "key", "keyPermissions", "identity", "configuration")
                self.retry = None if self.paused else max(self.interval_s, (0, 0, 120, 300, 900)[min(self._failures, 4)])
                if self._failures == 2 or self.paused and self._failures == 1:
                    self._notify("offline")
            else:
                if self._failures >= 2 or self.paused:
                    self._notify("online")
                self._failures = 0
                self.paused = False
                self.retry = None
                if snap["disk"]["available"]:
                    if snap["disk"]["alert"] and not self._low:
                        self._notify("disk", str(snap["disk"]["free_gb"]))
                    self._low = snap["disk"]["alert"]
            return self.get_state()

    def scan_home_disk(self) -> dict[str, Any]:
        if not self.demo and (not self._latest_snapshot or not self.home_dir.startswith("/")
                              or ".." in Path(self.home_dir).parts or not os.path.normpath(self.home_dir).strip("/")
                              or self.paused):
            self._scan_error = "Personal directory unavailable"
            return {"ok": False, "error": self._scan_error}
        if not self._disk_lock.acquire(blocking=False):
            return {"ok": False, "error": "Scan in progress"}
        try:
            with self._lock:
                self._disk_scanning = True
                self._scan_error = None
            self.emit(state=self.get_state())
            try:
                if self.demo:
                    data = {
                        "ok": True,
                        "scanned_at": round(time.time(), 3),
                        "path": self.home_dir,
                        "entries": [
                            {"name": "~ (total)", "gb": 2500},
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
                res = self._run_ssh(script, 300, scan=True)
                if res.returncode != 0:
                    err = (res.stderr or f"SSH exited with code {res.returncode}").strip()
                    raise RuntimeError(err)
                # Only the remote wrapper may mark a partial du result. A broken
                # transport or a failed sort must never replace a complete scan.
                parts = res.stdout.rstrip("\n").split("\0")
                marker = parts.pop()
                if marker not in ("===SCAN_END===0", "===SCAN_END===1"):
                    raise ValueError("Incomplete directory scan")
                partial = marker.endswith("1")
                entries = []
                home_norm = self.home_dir.rstrip("/")
                for line in parts:
                    size, _, path = line.partition("\t")
                    if not size.isdecimal():
                        raise ValueError("Invalid directory scan")
                    size_b = int(size)
                    p = path.rstrip("/")
                    if p == home_norm:
                        name = "~ (total)"
                    else:
                        if not p.startswith(home_norm + "/") or "/" in p[len(home_norm) + 1:]:
                            raise ValueError("Invalid directory result")
                        name = p[len(home_norm) + 1:]
                        if name == "~ (total)":
                            name = "./" + name
                    entries.append({"name": name, "gb": size_b / (1024 ** 3)})
                if not any(e["name"] == "~ (total)" for e in entries):
                    raise ValueError("No disk scan results")
                if partial:
                    entries = [e for e in entries if e["name"] != "~ (total)"]
                    if not entries:
                        raise ValueError("No usable partial results")
                data = {
                    "ok": True,
                    "scanned_at": round(time.time(), 3),
                    "path": self.home_dir,
                    "entries": entries,
                    "partial": partial,
                }
                if self._stop_event.is_set():
                    return {"ok": False}
                if partial:
                    previous = self.store.load()
                    if previous:
                        data["lastComplete"] = previous.get("scanned_at")
                else:
                    self.store.save(data)
                with self._lock:
                    self._last_disk_scan = data
                return data
            except subprocess.TimeoutExpired:
                self._scan_error = "Timed out after 5 min"
                return {"ok": False, "error": self._scan_error, "diagnostic": "scanTimeout"}
            except Exception as exc:
                self._scan_error = str(exc)
                if isinstance(exc, sqlite3.Error):
                    return {"ok": False, "error": self._scan_error, "diagnostic": "database"}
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
                "errorKind": self.error_kind, "retry": self.retry, "paused": self.paused,
                "storageError": self._storage_error, "savedAt": self._saved_at,
                "revision": self.store.revision,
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


    def run(self, requests):
        """One worker per selection. EOF from the parent ends the session."""
        changed = threading.Event()
        latest = None

        def history():
            # A single reader coalesces rapid range changes and never blocks sampling.
            while not self._stop_event.is_set():
                changed.wait()
                changed.clear()
                request = latest
                if self._stop_event.is_set():
                    return
                if not request:
                    continue
                def cancelled():
                    return request is not latest or self._stop_event.is_set()
                try:
                    if request["kind"] == "tasks":
                        result = dict(workflows=self.store.workflows(
                            request["status"], request["page"], query=request.get("query",""),
                            start=request.get("start"), end=request.get("end"), targets=request.get("targets"),
                            runs=request.get("runs")))
                    else:
                        hrs = request["hours"]
                        if hrs not in (0,6,24,72,168,720,2160) or (not hrs and
                                (request.get("start") is None or request.get("end") is None)):
                            raise ValueError("Invalid history range")
                        result = dict(history=self.store.trends(
                            hrs, self.store.interval, start=request.get("start"), end=request.get("end"),
                            pixels=request["pixels"], cancel=cancelled))
                    if not cancelled():
                        self.emit(requestID=request["id"], **result)
                except Exception as exc:
                    if not cancelled():
                        self.emit(requestID=request.get("id"), historyError=str(exc),
                                  diagnostic="database" if isinstance(exc, sqlite3.Error) else "historyFailed")

        def poll():
            while not self._stop_event.is_set():
                self._wake.clear()
                start = time.monotonic()
                state = self.poll_once()
                # A refresh received during this probe is satisfied by its reply.
                self._wake.clear()
                if self._stop_event.is_set():
                    return
                if self.testing:
                    self.emit(state=state)
                    return
                self.emit(state=state, sampled=True)
                if state["ok"]:
                    self._scan.set()
                    try:
                        self.emit(sparkline=self.store.sparkline())
                    except sqlite3.Error:
                        self.emit(sparkline=[], diagnostic="database")
                delay = self.retry or self.interval_s
                self._wake.wait(None if self.paused else max(1, delay - (time.monotonic() - start)))
                if self._wake.is_set():
                    self._stop_event.wait(max(0, start + 1 - time.monotonic()))

        def scan():
            due = (self._last_disk_scan or {}).get("scanned_at", 0) + self.disk_scan_interval_s
            while not self._stop_event.is_set():
                self._scan.wait()
                self._scan.clear()
                manual, self._manual = self._manual, False
                if self._stop_event.is_set():
                    return
                if manual or (self.disk_scan_interval_s and time.time() >= due):
                    result = self.scan_home_disk()
                    due = time.time() + self.disk_scan_interval_s
                    if not self._stop_event.is_set():
                        self.emit(state=self.get_state(), scanned=True, diagnostic=result.get("diagnostic"))

        def supervise(task):
            try:
                task()
            except Exception as exc:
                # The parent closes stdin on fatal. A dead polling thread must
                # not leave a responsive pipe impersonating a healthy worker.
                if not self._stop_event.is_set():
                    self.emit(fatal="Monitoring service stopped",
                              diagnostic="database" if isinstance(exc, sqlite3.Error) else "workerFault")

        tasks = (poll,) if self.testing else (poll, scan, history)
        threads = [threading.Thread(target=supervise, args=(task,), daemon=True) for task in tasks]
        try:
            for thread in threads:
                thread.start()
            if self.testing:
                # A test expects no more commands. EOF cancels its in-flight SSH.
                while threads[0].is_alive() and not select.select([requests], [], [], 0.05)[0]:
                    pass
                return
            for line in requests:
                command = json.loads(line)
                if command == "refresh" or (command == "resume" and not self.paused):
                    self._wake.set()
                elif command == "scan":
                    self._manual = True
                    self._scan.set()
                elif command == "pruned":
                    latest = None
                    self.store.invalidate()
                    try:
                        self.emit(sparkline=self.store.sparkline())
                    except sqlite3.Error:
                        self.emit(sparkline=[], diagnostic="database")
                elif command == "release":
                    self._page_snapshot = None
                elif isinstance(command, dict) and command.get("kind") == "processes":
                    try:
                        self.emit(requestID=command["id"], processes=self.processes(command))
                    except (KeyError, ValueError, TypeError):
                        self.emit(requestID=command.get("id"), processError=True)
                elif isinstance(command, dict) and command.get("kind") in ("trends", "tasks", "cancel"):
                    latest = None if command["kind"] == "cancel" else command
                    changed.set()
        finally:
            self._stop_event.set()
            changed.set()
            self._wake.set()
            self._scan.set()
            with self._lock:
                children = list(self._children)
            for child in children:
                child.terminate()
            for child in children:
                try:
                    child.wait(timeout=0.2)
                except subprocess.TimeoutExpired:
                    child.kill()
            for thread in threads:
                if thread.is_alive():
                    thread.join(timeout=0.3)


def legacy_profile(source):
    with closing(read_only(source)) as db:
        keys = db.execute("SELECT key FROM kv_cache WHERE key LIKE 'runs:%'").fetchall()
        if len(keys) != 1:
            raise ValueError("Legacy history has no unique connection. Original data retained.")
        host, user = keys[0][0][5:].rsplit(":", 1)
        scan = db.execute("SELECT value FROM kv_cache WHERE key='disk_scan'").fetchone()
        home = json.loads(scan[0]).get("path", "") if scan else ""
    return dict(id=str(uuid.uuid4()), name=host, host=host, user=user, login="", port="",
                home=home, mount="/home", key="", threshold=500, legacy=True)


def session_directory():
    # Leave room for OpenSSH's temporary socket suffix inside macOS sun_path.
    base = tempfile.gettempdir()
    if len(os.fsencode(os.path.join(base, "lm-12345678/m.XXXXXXXXXXXX"))) >= 104:
        base = "/tmp"
    return tempfile.TemporaryDirectory(prefix="lm-", dir=base)


def terminate(signum, frame):
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
    raise SystemExit(0)


def main():
    os.umask(0o077)
    request = json.loads(sys.stdin.readline())
    writer = threading.Lock()

    def emit(**message):
        with writer:
            try:
                print(json.dumps(message, allow_nan=False), flush=True)
            except BrokenPipeError:
                pass

    try:
        mode = request["mode"]
        if mode == "inspect":
            emit(legacy=legacy_profile(Path(request["source"])))
            return
        profile = request["profile"]
        demo, testing = mode == "demo", mode == "test"
        settings = request["settings"]
        if settings["days"] not in (1, 3, 7) or settings["interval"] not in (15, 30, 60, 120, 300):
            raise ValueError("Invalid retention or sampling interval")
        if settings["scan"] not in (0, 3600, 7200, 21600, 43200, 86400):
            raise ValueError("Invalid storage interval")
        key = str(uuid.UUID(profile["id"]))
        if mode == "archive":
            # Local-only operations work even for inactive or unreachable servers.
            op = request["operation"]
            path = Path("history") / (key + ".db")
            if not path.is_file():
                if op["kind"] != "info":
                    raise ValueError("No saved history")
                emit(archive=dict(samples=0, bins=0, tasks=0, size=0))
                return
            store = HistoryStore(path)
            exported = None
            if op["kind"] == "purge":
                store.purge(op["end"])
            elif op["kind"] == "reclaim":
                store.reclaim()
            elif op["kind"] == "export":
                exported = store.export(Path(op["path"]), op["dataset"], op["start"], op["end"])
            elif op["kind"] != "info":
                raise ValueError("Invalid archive operation")
            emit(archive=store.archive_info(), exported=exported)
            return
        if mode not in ("test", "demo", "run"):
            raise ValueError("Unknown worker mode")
        # Run mode validates before each SSH invocation, keeping local history
        # accessible even if a previously configured private key has moved.
        if testing:
            ssh_command(profile)
        with session_directory() as folder:
            socket = None if testing or demo else Path(folder) / "m"
            root = Path(folder) if testing or demo else Path("history")
            root.mkdir(mode=0o700, exist_ok=True)
            path = root / (key + ".db")
            importing = profile.get("legacy") and not testing and not demo
            if importing:
                migrate(Path(request["source"]), path)
            service = LabMonitorService(profile["host"], profile["user"], profile["mount"],
                                        profile["home"], settings["interval"], path,
                                        settings["scan"], demo, profile=profile, socket=socket,
                                        days=settings["days"], emit=emit, testing=testing)
            if importing:
                emit(migrated=key)
            if testing:
                saved = Path("history") / path.name
                if saved.is_file():
                    with closing(read_only(saved)) as db:
                        row = db.execute("SELECT value FROM kv_cache WHERE key='identity'").fetchone()
                        if row:
                            service.identity = json.loads(row[0])
            try:
                service.run(sys.stdin)
            finally:
                close_master(socket, profile["host"])
    except (ValueError, OSError, sqlite3.Error, KeyError, TypeError) as exc:
        emit(fatal=str(exc), diagnostic="database" if isinstance(exc, sqlite3.Error) else "workerFault")


if __name__ == "__main__":
    signal.signal(signal.SIGTERM, terminate)
    main()

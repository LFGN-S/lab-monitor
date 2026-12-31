#!/usr/bin/env python3
"""Unit and integration tests for LFGN Lab Monitor."""

from __future__ import annotations

import sqlite3
import subprocess
import sys
import json
import csv
import os
import select
import threading
import tempfile
import unittest
import time
from unittest.mock import patch
from pathlib import Path

import server
import history


SAMPLE_PROBE_T1 = """===META===
epoch_ms=1700000000000
hostname=demo-node
whoami=demo
nproc=96
clk_tck=100
uptime_s=360000.5
===LOADAVG===
42.50 38.10 35.00 8/612 29110
===MEMINFO===
MemTotal: 536870912 kB
MemAvailable: 268435456 kB
===CPUSTAT===
cpu  100000 0 20000 880000 0 0 0 0 0 0
===DF===
/dev/md0 180320000000000 179922710000000 397290000000 100% /home
===PS===
  1000     1 demo  1.0  524288 7200 S  snakemake --cores 24 -d /home/demo/projects/example/workflows/example-run
  1001  1000 demo 400.0 20971520 3600 R  STAR --runThreadN 16 --genomeDir refs/SAMPLE
  1002  1000 demo 200.0 10485760 1800 R  miniprot -t 8 refs/SAMPLE.fa proteins.faa
  1050     1 demo 100.0  2097152  900 R  python3 audits/audit_demo.py
  2000     1 user2 800.0 62914560 5400 R  cellranger count --id=sampleA
===PROC_TICKS===
1000 500
1001 10000
1002 4000
1050 2000
2000 20000
===SNAKEMAKE===
SM_HEADER|1000|/home/demo/projects/example/workflows/example-run|/home/demo/projects/example/workflows/example-run/.snakemake/log/run.snakemake.log|1699999980
---SM_LOG_START---
[Thu Dec 18 01:50:00 2026]
rule star_align_sample:
    input: read_1.fq.gz
12 of 40 steps (30%) done
---SM_LOG_END---
"""

SAMPLE_PROBE_T2 = """===META===
epoch_ms=1700000010000
hostname=demo-node
whoami=demo
nproc=96
clk_tck=100
uptime_s=360010.5
===LOADAVG===
44.00 39.00 35.50 10/615 29150
===MEMINFO===
MemTotal: 536870912 kB
MemAvailable: 268435456 kB
===CPUSTAT===
cpu  130000 0 25000 1005000 0 0 0 0 0 0
===DF===
/dev/md0 180320000000000 179922710000000 397290000000 100% /home
===PS===
  1000     1 demo  1.0  524288 7210 S  snakemake --cores 24 -d /home/demo/projects/example/workflows/example-run
  1001  1000 demo 400.0 20971520 3610 R  STAR --runThreadN 16 --genomeDir refs/SAMPLE
  1002  1000 demo 200.0 10485760 1810 R  miniprot -t 8 refs/SAMPLE.fa proteins.faa
  1050     1 demo 100.0  2097152  910 R  python3 audits/audit_demo.py
  2000     1 user2 800.0 62914560 5410 R  cellranger count --id=sampleA
===PROC_TICKS===
1000 520
1001 26000
1002 12000
1050 3000
2000 44000
===SNAKEMAKE===
SM_HEADER|1000|/home/demo/projects/example/workflows/example-run|/home/demo/projects/example/workflows/example-run/.snakemake/log/run.snakemake.log|1699999995
---SM_LOG_START---
[Thu Dec 18 01:51:00 2026]
rule miniprot_align:
14 of 40 steps (35%) done
---SM_LOG_END---
"""


class TestLabMonitor(unittest.TestCase):
    def test_jiffy_delta_and_snakemake_grouping(self) -> None:
        snap1, ticks1, cpu1 = server.parse_probe_output(SAMPLE_PROBE_T1, "demo", {}, None)
        self.assertEqual(snap1["hostname"], "demo-node")
        self.assertTrue(snap1["disk"]["alert"])
        self.assertAlmostEqual(snap1["disk"]["free_gb"], 370.0, delta=0.5)

        # Second sample: 10s elapsed, clk_tck=100 -> 1000 ticks == 1.0 core
        # PID 1001: +16000 ticks -> 16.0 cores; PID 1002: +8000 -> 8.0 cores; PID 1000: +20 -> 0.02 cores
        # PID 1050: +1000 -> 1.0 core; PID 2000 (user2): +24000 -> 24.0 cores
        inventory = []
        snap2, _, _ = server.parse_probe_output(SAMPLE_PROBE_T2, "demo", ticks1, cpu1, inventory=inventory)
        self.assertEqual(snap2["cpu"]["busy_pct"], 21.9)
        self.assertEqual(snap2["cpu"]["mine_cores"] + snap2["cpu"]["others_cores"], 21)
        # Account, workflow and process CPU all use the same attribution budget.
        scale = 21 / 49.02
        self.assertEqual([u["cores"] for u in snap2["users"]], [round(n * scale, 2) for n in (25.02, 24.0)])
        self.assertEqual(snap2["cpu"]["mine_cores"], snap2["users"][0]["cores"])
        self.assertAlmostEqual(sum(p["cores"] for p in inventory), 21)

        # Snakemake workflow grouping
        self.assertEqual(len(snap2["workflows"]), 1)
        wf = snap2["workflows"][0]
        self.assertEqual(wf["name"], "workflows/example-run")
        self.assertEqual(wf["finished_steps"], 14)
        self.assertEqual(wf["total_steps"], 40)
        self.assertNotIn("latest_rule", wf)
        self.assertEqual(wf["cores"], round(24.02 * scale, 2))
        self.assertEqual(wf["cores"], round(sum(p["cores"] for p in inventory if p.get("root") == wf["pid"]), 2))
        self.assertEqual(sum(row.get("root") == wf["pid"] for row in inventory), 3)

        self.assertEqual([p["pid"] for p in inventory if p["user"]=="demo" and not p.get("root")], [1050])
        self.assertNotIn("other_my_procs",snap2)
        self.assertEqual(next(p for p in inventory if p["pid"]==2000)["args"],"")

    def test_disk_alert_uses_only_free_space(self):
        for gib in (499.9, 500, 524.5):
            sample = SAMPLE_PROBE_T1.replace("397290000000", str(int(gib * 1024**3)))
            disk = server.parse_probe_output(sample, "demo", {}, None)[0]["disk"]
            self.assertGreater(disk["used_pct"], 98)
            self.assertEqual(disk["alert"], gib < 500)

    def test_home_volume_requires_matching_probe_path_or_device(self):
        meta = dict(home="/home/demo", path="/home")
        self.assertFalse(server.parse_disk({}, meta, 0)["homeVolume"])
        self.assertTrue(server.parse_disk({}, dict(meta, path="/home/demo"), 0)["homeVolume"])
        self.assertTrue(server.parse_disk({}, dict(meta, home_volume="1"), 0)["homeVolume"])
        self.assertFalse(server.parse_disk({}, {}, 0)["homeVolume"])

    def test_gpu_readings_and_missing_process_data(self):
        raw = SAMPLE_PROBE_T1 + """===GPU===
0, GPU-A, RTX 5880, 0, 15, 49140, 45, 25.4, 285
1, GPU-B, RTX 5880, 95, 8192, 49140, 60, [N/A], 285
"""
        def cards(sample):
            return server.parse_probe_output(sample, "demo", {}, None)[0]["gpus"]
        self.assertEqual(cards(SAMPLE_PROBE_T1), [])
        self.assertIsNone(cards(raw)[0]["processes"])
        self.assertIsNone(cards(raw)[0]["mine_mib"])
        mine, other = cards(raw + "===GPU_APPS===\nGPU-A, 1001, 3\nGPU-A, 1001, 3\nGPU-B, 2000, 1024\n")
        self.assertEqual((mine["mine_mib"], other["mine_mib"]), (3, 0))
        self.assertIsNone(cards(raw + "===GPU_APPS===\nGPU-A, 1001, [N/A]\n")[0]["mine_mib"])
        idle, busy = cards(raw + "===GPU_APPS===\nGPU-B, 1001, 8000\nGPU-B, 3999, [N/A]\n")
        self.assertEqual(idle["processes"], [])
        self.assertEqual(idle["mine_mib"], 0)
        self.assertIsNone(busy["mine_mib"])
        self.assertEqual(idle["util_pct"], 0)
        self.assertIsNone(busy["watts"])
        self.assertEqual(busy["processes"][0]["user"], "demo")
        self.assertEqual(busy["processes"][0]["used_mib"], 8000)
        self.assertIsNone(busy["processes"][1]["user"])

    def test_job_stats_do_not_confirm_zero_steps(self) -> None:
        log = """Building DAG of jobs...
Job stats:
job                 count
----------------  -------
cellranger_count        3
package                 1
total                   4

[Fri Dec 18 08:00:00 2026]
rule cellranger_count:
    input: read_1.fq.gz
---SM_LOG_MID---
rule cellranger_count:
[Fri Dec 18 08:01:00 2026]
Waiting for job...
"""
        parsed = server.parse_snakemake_log(log)
        self.assertIsNone(parsed["finished_steps"])
        self.assertEqual(parsed["total_steps"], 4)
        self.assertNotIn("progress_pct", parsed)
        self.assertFalse(parsed["has_error"])
        explicit = server.parse_snakemake_log(log + "0 of 4 steps (0%) done\n")
        self.assertEqual(explicit["finished_steps"], 0)

    def test_cached_progress_and_changed_step_total(self):
        with tempfile.TemporaryDirectory() as tmp:
            db = Path(tmp) / "progress.db"
            svc = server.LabMonitorService("node", "demo", "/home", "", 60, db)
            snap = server.parse_probe_output(SAMPLE_PROBE_T1, "demo", {}, None)[0]
            wf, = snap["workflows"]
            wf.update(start="42", finished_steps=None)
            svc._record(snap)
            run = wf["runID"]
            svc = server.LabMonitorService("node", "demo", "/home", "", 60, db)
            for done, total, previous in [(None, 40, False), (0, 40, False), (None, 40, True), (None, 80, False)]:
                following = server.parse_probe_output(SAMPLE_PROBE_T1, "demo", {}, None)[0]
                snap["timestamp"] += 60
                following["timestamp"] = snap["timestamp"]
                item, = following["workflows"]
                item.update(start="42", finished_steps=done, total_steps=total)
                svc._record(following)
                self.assertEqual(item["runID"], run)
                self.assertEqual(item.get("previousProgress", False), previous)
                self.assertEqual((item["finished_steps"], item["total_steps"]), (0 if previous else done, total))

    def test_parallel_rules_track_only_unresolved_job_ids(self):
        log = """localrule render:
    jobid: 10
localrule compute:
    jobid: 11
localrule compute:
    jobid: 12
localrule compute:
    jobid: 13
CalledProcessError in file "example"
[Sun Dec 27 20:15:12 2026]
Error in rule compute:
    message: None
    jobid: 11
Finished jobid: 13 (Rule: compute)
9 of 17 steps (53%) done
"""
        parse = server.parse_snakemake_log
        mixed = parse(log)
        self.assertEqual(mixed["running_jobs"], {"render": [10], "compute": [12]})
        self.assertEqual(mixed["failed_jobs"], {"compute": [11]})
        self.assertIsNone(mixed["terminal"])
        self.assertTrue(mixed["has_error"])
        self.assertEqual(mixed["finished_steps"], 9)
        repeated = log + "Error in rule compute:\n    jobid: 11\nFinished job 12.\n"
        self.assertEqual(parse(repeated)["rules"], ["render"])
        self.assertEqual(parse(repeated)["failed_jobs"], {"compute": [11]})
        closed = parse(repeated + "Finished jobid: 10 (Rule: render)\n10 of 17 steps (59%) done\n"
                       "Exiting because a job execution failed.\nWorkflowError:\n")
        self.assertEqual(closed["terminal"], "failed")
        self.assertEqual(closed["error_summary"], "Error in rule compute:")
        self.assertEqual(closed["rules"], [])
        retry = repeated + "Trying to restart job 11.\nlocalrule compute:\n    jobid: 11\n"
        self.assertFalse(parse(retry)["has_error"])
        self.assertEqual(parse(retry)["running_jobs"], {"render": [10], "compute": [11]})
        self.assertFalse(parse(retry + "Finished job 11.\n17 of 17 steps (100%) done")["failed_jobs"])

    def test_partial_log_does_not_resurrect_jobs_or_invent_ids(self):
        parse = server.parse_snakemake_log
        stale = "localrule old:\n jobid: 10\nError in rule old:\n jobid: 10\n---SM_LOG_MID---\n"
        self.assertFalse(parse(stale + "Waiting for job...")["has_error"])
        self.assertEqual(parse(stale + "jobid: 22")["rules"], [])
        incomplete = parse("rule compute:\n    jobid: 4\nError in rule compute:\n    message: None")
        self.assertEqual(incomplete["failed_jobs"], {"compute": []})
        self.assertEqual(incomplete["rules"], [])
        self.assertTrue(incomplete["has_error"])
        self.assertIsNone(incomplete["terminal"])
        self.assertFalse(parse("    shell: echo 'Error in rule demo:'")["has_error"])
        self.assertTrue(parse("CalledProcessError in file script")["has_error"])
        self.assertFalse(parse("Error in rule draw:\n jobid: 5\nFinished jobid: 5")["has_error"])

    def test_workflow_probe_and_recovered_history(self):
        command = "/opt/tools/runner " + "/long/path/to/input " * 110 + "--end"
        probe = SAMPLE_PROBE_T1.replace("20971520 3600 R  STAR --runThreadN 16 --genomeDir refs/SAMPLE",
                                       "256 3600 R  " + command)
        failed = probe.replace("    input: read_1.fq.gz", "    jobid: 2")
        failed = failed.replace("---SM_LOG_END---", "Error in rule star_align_sample:\n"
                               "    jobid: 2\nrule render:\n    jobid: 3\n---SM_LOG_END---")
        inventory = []
        first = server.parse_probe_output(failed, "demo", {}, None, inventory=inventory)[0]
        wf = first["workflows"][0]
        self.assertEqual(wf["status"], "error")
        self.assertEqual(wf["rules"], ["render"])
        self.assertEqual(wf["failed_jobs"], {"star_align_sample": [2]})
        child = next(row for row in inventory if row["pid"] == 1001)
        self.assertEqual(child["root"], wf["pid"])
        self.assertEqual(child["rss_gb"], 256 / 1024**2)
        self.assertEqual(child["args"], command)
        with tempfile.TemporaryDirectory() as tmp:
            svc = server.LabMonitorService("example","demo","/home","/home/demo",60,Path(tmp)/"a.db")
            first["timestamp"] = time.time() - 30
            svc._record(first)
            self.assertEqual(svc.store.workflows()["total"], 0)
            first["workflows"] = []
            first["timestamp"] += 15
            svc._record(first, "===FINAL===\nFINAL|1000\n40 of 40 steps (100%) done\n===END===\n")
            row = svc.store.workflows()["rows"][0]
            self.assertEqual(row["status"], "completed")
            self.assertIsNone(row["error_summary"])
            first["timestamp"] += 5
            first["workflows"] = [wf]
            svc._record(first)
            first["workflows"] = []
            first["timestamp"] += 5
            svc._record(first, "===FINAL===\nFINAL|1000\nWorkflowError:\n===END===\n")
            row = svc.store.workflows()["rows"][0]
            self.assertEqual(row["status"], "failed")
            self.assertEqual(row["error_summary"], "Error in rule star_align_sample:")

    def test_gpu_history_preserves_gaps_and_peaks(self):
        with tempfile.TemporaryDirectory() as tmp:
            store = server.HistoryStore(Path(tmp) / "gpu.db")
            snap = server.parse_probe_output(SAMPLE_PROBE_T1, "demo", {}, None)[0]
            now = time.time()
            for i in range(500):
                snap["timestamp"] = now - (500-i)*10
                snap["gpus"] = [] if i == 7 else [
                    dict(index=1, uuid="card1", util_pct=0, used_mib=15),
                    dict(index=0, uuid="card0", util_pct=99 if i == 4 else 10, used_mib=2048)]
                store.insert(snap)
            hist = store.trends(6, 10)
            self.assertEqual(hist["stats"]["card0_pct"], [10, 10+89/499, 99])
            self.assertEqual(hist["stats"]["card1_pct"], [0, 0, 0])
            self.assertEqual(hist["stats"]["card1_gib"][0], 15/1024)
            self.assertEqual(hist["stats"]["card0_gib"][0], 2)
            self.assertIn(None, [p["devices"].get("card0", {}).get("pct") for p in hist["points"]])
            self.assertIn(99, [p["devices"].get("card0", {}).get("pct") for p in hist["points"]])

    def test_personal_vram_across_gaps_compaction_and_export(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            store = history.HistoryStore(root/"gpu.db", 60, 1, "compact5")
            snap = server.parse_probe_output(SAMPLE_PROBE_T1, "demo", {}, None)[0]
            start = int(time.time() // 3600) * 3600 - 48 * 3600
            for i, mine in enumerate([None, 0, 2048, None, 1024]):
                snap.update(timestamp=start+60*i, gpus=[dict(index=0, uuid="A", used_mib=4096, mine_mib=mine)])
                store.insert(snap)
            store.export(root/"raw.csv", "resources", start, start+300)
            with (root/"raw.csv").open() as f:
                self.assertEqual([r["gpu_0_mine_gib"] for r in csv.DictReader(f)], ["", "0.0", "2.0", "", "1.0"])
            snap.update(timestamp=time.time(), gpus=[dict(index=0, uuid="B", used_mib=4096, mine_mib=512)])
            store.insert(snap)
            result = store.trends(72, 60)
            self.assertEqual(result["stats"]["A_mine_gib"], [0,1,2])
            self.assertEqual(result["stats"]["B_mine_gib"], [0.5]*3)
            self.assertEqual(result["stats"]["A_gib"], [4]*3)
            points = [p for p in result["points"] if "A" in p["devices"]]
            self.assertEqual([p["devices"]["A"]["mine_gib"] for p in points], [None,1,None,1])
            self.assertEqual(points[1]["bands"]["A_mine_gib"], [0,2])
            store.export(root/"bins.csv", "resources", start, start+300)
            with (root/"bins.csv").open() as f:
                rows = list(csv.DictReader(f))
            self.assertEqual([r["gpu_0_mine_gib_valid"] for r in rows], ["","2","","1"])
            self.assertEqual(rows[1]["gpu_0_mine_gib_max"], "2.0")

    def test_history_and_workflow_outcomes(self):
        with tempfile.TemporaryDirectory() as tmp:
            svc = server.LabMonitorService("example","demo","/home","/home/demo",60,Path(tmp)/"a.db")
            first, ticks, cpu = server.parse_probe_output(SAMPLE_PROBE_T1, "demo", {}, None)
            second, _, _ = server.parse_probe_output(SAMPLE_PROBE_T2, "demo", ticks, cpu)
            now = time.time()
            first["timestamp"] = now-3600
            second["workflows"][0]["elapsed_s"] = first["workflows"][0]["elapsed_s"] + 3600
            second["timestamp"] = now
            svc._record(first)
            second["disk"]["free_gb"] -= 3
            svc._record(second)
            self.assertEqual(second["disk"]["changes"], {"1":-3.0,"24":None})
            self.assertEqual(second["workflows"][0]["progress_at"], now)
            self.assertTrue(svc.store.trends(6,60)["points"][1]["gap"])
            self.assertIsNone(svc.store.last_completed())
            second["workflows"] = []
            svc._record(second, "===FINAL===\nFINAL|1000\n40 of 40 steps (100%) done\n===END===\n")
            self.assertEqual(svc.store.workflows()["rows"][0]["status"], "completed")
            svc._record(first)
            second["timestamp"] += 10
            svc._record(second)
            self.assertEqual(svc.store.workflows()["rows"][0]["status"], "unknown")
            self.assertEqual(svc.store.workflows()["total"], 2)
            completed = svc.store.last_completed()
            self.assertEqual(set(completed), {"status", "name", "ended", "last_seen"})
            self.assertEqual((completed["status"], completed["ended"]), ("completed", now))
            self.assertEqual(server.parse_snakemake_log("WorkflowError: failed")["terminal"], "failed")

    def test_probe_stale_and_system_totals(self):
        with tempfile.TemporaryDirectory() as tmp:
            svc = server.LabMonitorService("example","demo","/home","/home/demo",60,Path(tmp)/"a.db")
            with patch.object(server.LabMonitorService, "_run_ssh") as run:
                run.return_value.returncode = 0
                run.return_value.stdout = SAMPLE_PROBE_T1 + "===END===\n"
                self.assertTrue(svc.poll_once()["snapshot"]["cpu"]["estimated"])
                run.return_value.stdout = SAMPLE_PROBE_T2.replace("130000 0 25000 1005000 0", "190000 0 20000 885000 5000") + "===END===\n"
                snap = svc.poll_once()["snapshot"]
                self.assertEqual(snap["cpu"]["busy_pct"],90)
                self.assertEqual(snap["cpu"]["iowait_pct"],5)
                self.assertEqual(snap["cpu"]["total_cores"],96)
                self.assertEqual(snap["cpu"]["mine_cores"], 25.02)  # no inflation for unattributed time
                run.return_value.stdout = ""
                stale = svc.poll_once()
                self.assertTrue(stale["stale"])
                self.assertEqual(stale["snapshot"], snap)

    def test_elapsed_clock_validation_and_missing_times(self):
        raw = SAMPLE_PROBE_T1.replace("7200 S  snakemake", "4294967295 S  snakemake")
        def parse(text):
            return server.parse_probe_output(text, "demo", {}, None)[0]
        recovered = parse(raw.replace("1000 500\n", "1000 500 35999800\n"))
        self.assertEqual(recovered["workflows"][0]["elapsed_s"], 2)
        self.assertIsNone(parse(raw)["workflows"][0]["elapsed_s"])
        self.assertEqual(server.process_age(0, "", 100, 90, 1000), 0)
        self.assertIsNone(server.process_age(91, "", 100, 90, 1000))
        with tempfile.TemporaryDirectory() as tmp:
            svc = server.LabMonitorService("example","demo","/home","/home/demo",60,Path(tmp)/"app.db")
            snap = parse(raw)
            svc._record(snap)
            snap["timestamp"] += 60
            svc._record(snap)
            self.assertEqual(svc.store.workflows()["total"], 0)
            snap["timestamp"] += 60
            snap["workflows"] = []
            svc._record(snap, "===FINAL===\nFINAL|1000\n40 of 40 steps (100%) done\n===END===\n")
            row = svc.store.workflows()["rows"][0]
            self.assertIsNone(row["started"])
            self.assertEqual((row["status"], row["finished_steps"]), ("completed", 40))
            out = Path(tmp)/"tasks.csv"
            svc.store.export(out, "workflows", 0, snap["timestamp"]+1)
            with out.open() as file:
                self.assertEqual(next(csv.DictReader(file))["started_utc"], "")

    def test_independent_memory_and_export(self):
        with tempfile.TemporaryDirectory() as tmp:
            db = Path(tmp)/"test.db"
            now = int(time.time()) - 120
            store = server.HistoryStore(db)
            with sqlite3.connect(db) as conn:
                conn.execute("INSERT INTO samples VALUES (?,8,1,2,512,45.5,42,100,1,60,1)", (now,))
            conn.close()
            store = server.HistoryStore(db)
            self.assertEqual(store.trends(6,60)["stats"]["mem_used_gb"], [42,42,42])
            snap = server.parse_probe_output(SAMPLE_PROBE_T1, "demo", {}, None)[0]
            snap["timestamp"] = now + 60
            snap["memory"].update(mine_gb=340, used_gb=125)
            store.insert(snap)
            self.assertEqual(store.trends(6, 60)["stats"]["mem_used_gb"], [42, 83.5, 125])
            out = Path(tmp)/"readings.csv"
            store.export(out, "resources", now, now+120)
            with out.open() as file:
                rows = list(csv.DictReader(file))
            self.assertEqual([(float(r["mem_mine_gib"]), float(r["mem_used_gib"])) for r in rows],
                             [(45.5, 42), (340, 125)])

    def test_database_error_and_recovery(self):
        events=[]
        with tempfile.TemporaryDirectory() as tmp:
            svc = server.LabMonitorService("example","demo","/home","/home/demo",60,Path(tmp)/"app.db",
                                           emit=lambda **msg: events.append(msg["event"]))
            with patch.object(svc, "_run_ssh", return_value=subprocess.CompletedProcess([],0,SAMPLE_PROBE_T1+"===END===\n")):
                with patch.object(svc.store, "insert", side_effect=sqlite3.OperationalError("unavailable")):
                    for _ in range(4):
                        state=svc.poll_once()
                        self.assertTrue(state["ok"])
                        self.assertEqual(state["storageError"], "database")
                        self.assertIsNone(state["retry"])
                        self.assertIsNone(state["errorKind"])
                recovered = svc.poll_once()
                self.assertTrue(recovered["ok"])
                self.assertIsNone(recovered["storageError"])
                self.assertEqual(events,["disk"])
                self.assertEqual(svc.store.load("identity")["hostname"], "demo-node")
                self.assertTrue(svc.store.load("low"))
                self.assertIsNone(recovered["errorKind"])

    def test_sqlite_history_and_scan(self) -> None:
        with tempfile.TemporaryDirectory() as tmpdir:
            db_path = Path(tmpdir) / "test.db"
            svc = server.LabMonitorService(
                ssh_host="example",
                target_user="demo",
                mount_point="/home",
                home_dir="/home/demo",
                interval_s=10,
                db_path=db_path,
                demo=True,
            )
            state = svc.poll_once()
            self.assertTrue(state["ok"])
            self.assertTrue(state["demo"])
            self.assertTrue(state["snapshot"]["disk"]["alert"])
            self.assertGreaterEqual(len(svc.store.trends(24, 600)["points"]), 50)

            scan_direct = svc.scan_home_disk()
            self.assertTrue(scan_direct["ok"])
            self.assertGreater(len(scan_direct["entries"]), 0)


    def test_directory_scan_preserves_small_sizes(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(server.LabMonitorService, "_run_ssh") as run:
            svc = server.LabMonitorService(ssh_host="example", target_user="demo", home_dir="/home/demo",
                                           mount_point="/home", interval_s=60, db_path=Path(tmp) / "test.db")
            svc._latest_snapshot = {"timestamp": time.time()}
            output = "4096\t/home/demo\0" + "4096\t/home/demo/cache\0"
            run.return_value = subprocess.CompletedProcess([], 0, output+"===SCAN_END===0\n")
            data = svc.scan_home_disk()
            self.assertEqual(data["entries"][1], {"name": "cache", "gb": 4096 / 1024**3})
            run.return_value.stdout=output+"===SCAN_END===1\n"
            partial=svc.scan_home_disk()
            self.assertTrue(partial["partial"])
            self.assertEqual(partial["lastComplete"],data["scanned_at"])
            self.assertEqual(partial["entries"],data["entries"][1:])
            self.assertEqual(svc.store.load(),data)
            run.return_value.stdout=output
            self.assertFalse(svc.scan_home_disk()["ok"])
            run.return_value.stdout=output+"===SCAN_END===0\n"
            run.return_value.returncode=255
            self.assertFalse(svc.scan_home_disk()["ok"])

    def test_personal_tasks_and_shared_summaries(self):
        raw=SAMPLE_PROBE_T1.replace("hostname=demo-node","hostname=demo-node\nprobe=555")
        raw=raw.replace("===PS===", """===GPU===
0, GPU-x, Test, 99, 12400, 48000, 88, 230, 280
1, GPU-y, Test, 96, 7800, 48000, 85, 220, 280
===GPU_APPS===
GPU-x, 4100, 2000
GPU-x, 1001, 3200
GPU-x, 1002, 1024
GPU-y, 1001, 800
GPU-y, 1001, 800
GPU-y, 4100, 4200
GPU-y, 7042, [N/A]
GPU-y, 4100, 4200
===PS===
  556 555 demo 50.0 2048 0 R ps -ww -eo pid=
  4100 1 user3 0.0 1024 1800 S python /private/job.py --key private
  4101 1 user3 5.0 1024 1800 S python /private/job2.py
  4102 1 user3 0.0 1024 1800 S python /private/job3.py
"""+ "".join(f" {n+5000} {1000 if n < 10 else 1} demo 0.0 1024 90 S bash task{n}.sh\n" for n in range(220)))
        rows=[]
        snap=server.parse_probe_output(raw,"demo",{},None,inventory=rows)[0]
        self.assertNotIn(556,[p["pid"] for p in rows])
        self.assertIn(5219,[p["pid"] for p in rows])
        self.assertEqual(snap["workflows"][0]["gpuSlots"],[0, 1])
        self.assertEqual(snap["workflows"][0]["gpuMiB"], 5024)
        self.assertEqual(next(u for u in snap["users"] if u["user"]=="user3")["gpuMiB"],6200)
        with tempfile.TemporaryDirectory() as tmp:
            svc=server.LabMonitorService("node","demo","/home","",60,Path(tmp)/"sample.db")
            svc._record(snap)
            svc._publish(snap,rows,1)
            first, second = snap["gpus"]
            with sqlite3.connect(svc.store.db_path) as db:
                self.assertEqual(db.execute("SELECT mine_mib FROM devices ORDER BY card").fetchall(), [(4224,), (None,)])
            db.close()
            self.assertEqual(first["owners"], [dict(user="demo", mib=4224), dict(user="user3", mib=2000)])
            self.assertEqual(second["owners"], [dict(user="demo", mib=800), dict(user="user3", mib=4200), dict(user=None, mib=None)])
            self.assertNotIn("processes", first)
            self.assertNotIn("private", json.dumps(snap))
            self.assertNotIn("task219.sh", json.dumps(snap))
            user = next(u for u in snap["users"] if u["user"] == "user3")
            self.assertEqual((user["active_procs"], user["total_procs"]), (2, 3))
            group, = user["programs"]
            self.assertEqual((group["name"], group["count"], group["gpuSlots"], group["gpuMiB"]),
                             ("python", 2, [0, 1], 6200))
            key = snap["sampleID"]
            mine = svc.processes(key)
            self.assertFalse({p["pid"] for p in mine} & {2000, 4100, 4101, 4102, 7042})
            self.assertTrue(all(p.keys().isdisjoint({"user", "ppid", "start", "executable", "root"}) for p in mine))
            run, = svc._active.values()
            self.assertTrue(run.keys().isdisjoint({"cwd", "cores", "rss_gb", "gpuSlots", "gpuMiB"}))
            self.assertEqual(len(mine), len({p["pid"] for p in mine}))
            self.assertEqual(sum(p["workflow"] == snap["workflows"][0]["runID"] for p in mine), 13)
            self.assertFalse(next(p for p in mine if p["pid"] == 5219)["active"])
            self.assertEqual(snap["otherCount"], 1)
            self.assertEqual([(p["pid"], p["etimes"]) for p in snap["otherPreview"]], [(1050, 900)])
            self.assertNotIn("args", snap["otherPreview"][0])
            next_snap = dict(user="demo", gpus=[], workflows=[], timestamp=snap["timestamp"])
            svc._publish(next_snap, [p for p in rows if not p.get("root")], 1)
            self.assertEqual([p["pid"] for p in next_snap["otherPreview"]], [1050])
            self.assertNotIn("args", next_snap["otherPreview"][0])
            with self.assertRaises(ValueError):
                svc.processes(key)

    def test_mixed_preview_and_unknown_workflow_vram(self):
        raw = SAMPLE_PROBE_T1.replace("===PS===", """===GPU===
0, GPU-a, Test, 75, 12400, 48000, 88, 230, 280
===GPU_APPS===
GPU-a, 1001, 1400
GPU-a, 1002, [N/A]
GPU-a, 3020, 6000
===PS===
  3020 1 demo 0.0 1024 12 S python train.py --secret value
  3021 1 demo 500.0 1024 34 R worker
  3022 1 demo 300.0 1024 50 R worker
""")
        rows = []
        snap = server.parse_probe_output(raw, "demo", {}, None, inventory=rows)[0]
        wf, = snap["workflows"]
        self.assertIsNone(wf["gpuMiB"])
        self.assertEqual(wf["gpuSlots"], [0])
        with tempfile.TemporaryDirectory() as tmp:
            svc = server.LabMonitorService("node", "demo", "/home", "", 60, Path(tmp)/"a.db")
            svc._record(snap)
            svc._publish(snap, rows, 1)
            self.assertEqual(snap["otherCount"], 4)
            self.assertEqual([p["pid"] for p in snap["otherPreview"]], [3020, 3021, 3022])
            self.assertNotIn("--secret", json.dumps(snap))

    def test_unavailable_compute_and_unknown_memory(self):
        self.assertIsNone(server.gpu_owners(None, "demo"))
        self.assertEqual(server.gpu_owners([], "demo"), [])
        apps = [dict(pid=1, user="demo", used_mib=0), dict(pid=2, user="alice", used_mib=1024),
                dict(pid=3, user="alice", used_mib=None)]
        self.assertEqual(server.gpu_owners(apps, "demo"), [dict(user="demo", mib=0), dict(user="alice", mib=None)])

    def test_progress_warning_identity_and_history_bounds(self):
        for command in ("python3 -u -m snakemake","python3 -u /opt/bin/snakemake"):
            raw=SAMPLE_PROBE_T1.split("===SNAKEMAKE===")[0].replace("snakemake --cores 24 -d ",command+" --directory=")
            self.assertEqual(server.parse_probe_output(raw,"demo",{},None)[0]["workflows"][0]["name"],
                             "workflows/example-run")
        self.assertEqual(server.parse_snakemake_log("localcheckpoint render:\n jobid: 8")["running_jobs"],{"render":[8]})
        self.assertIsNone(server.parse_snakemake_log("KeyboardInterrupt")["terminal"])
        self.assertEqual(server.parse_snakemake_log("Terminating processes on user request.")["terminal"],"interrupted")
        with tempfile.TemporaryDirectory() as tmp:
            notices=[]
            svc=server.LabMonitorService("node","demo","/home","",60,Path(tmp)/"sample.db",
                                         emit=lambda **msg:notices.append(msg))
            first=server.parse_probe_output(SAMPLE_PROBE_T1,"demo",{},None)[0]
            first["workflows"][0].update(status="error",start="123")
            svc._record(first)
            run=first["workflows"][0]["runID"]
            tail=SAMPLE_PROBE_T1.split("---SM_LOG_START---")[0]+"---SM_LOG_START---\nJob stats:\ntotal 40\n---SM_LOG_MID---\n---SM_LOG_END---\n"
            following=server.parse_probe_output(tail,"demo",{},None)[0]
            following["timestamp"]+=60
            wf=following["workflows"][0]
            wf.update(status="error",start="123")
            svc._record(following)
            self.assertEqual(wf["runID"],run)
            self.assertTrue(wf["previousProgress"])
            self.assertEqual(wf["finished_steps"],12)
            last=following["timestamp"]
            following["workflows"]=[]
            following["timestamp"]+=28800
            with patch.object(svc.store,"insert",side_effect=sqlite3.OperationalError("busy")):
                svc._record(following,"===FINAL===\nFINAL|1000\nWorkflowError:\n===END===\n")
            following["timestamp"]+=60
            svc._record(following)
            self.assertEqual([n["event"] for n in notices],["ruleError","failed"])
            self.assertEqual(notices[0]["runs"],[run])
            match=svc.store.workflows("failed",query="EXAMPLE-RUN",start=last,end=last+29000,
                                      targets=[notices[-1]["outcome"]])
            self.assertEqual(match["total"],1)
            self.assertEqual(svc.store.workflows(runs=[run])["total"],1)
            self.assertEqual(svc.store.workflows(runs=["stale"])["total"],0)
            row=match["rows"][0]
            self.assertEqual((row["last_seen"],row["ended"],row["finished_steps"]),(last,last+28800,12))
            self.assertEqual(svc.store.workflows(query="%")["total"],0)
            self.assertEqual(svc.store.workflows(start=last,end=last+28800)["total"],0)
            self.assertEqual(svc.store.workflows(targets=[{"pid":1001,"time":row["ended"]}])["total"],0)
            dest=Path(tmp)/"tasks.csv"
            svc.store.export(dest,"workflows",last,last+29000)
            with dest.open() as f:
                entry=next(csv.DictReader(f))
                self.assertEqual(entry["last_seen_utc"],history.iso(last))
                self.assertEqual(entry["observed_end_utc"],history.iso(last+28800))

    def test_compacted_clock_conflicts_do_not_replace_or_double_count(self):
        for mode in ("compact5","compact15"):
            with tempfile.TemporaryDirectory() as tmp:
                path=Path(tmp)/"compact.db"
                s=server.HistoryStore(path,60,1,mode)
                now=int(time.time()//3600)*3600
                old=now-3*86400
                snap=server.parse_probe_output(SAMPLE_PROBE_T1,"demo",{},None)[0]
                for ts in (old,old+60,old+120,now):
                    snap["timestamp"]=ts
                    self.assertFalse(s.insert(snap))
                for ts in (old,old+15):
                    snap["timestamp"]=ts
                    self.assertTrue(s.insert(snap))
                for ts in (now+60,now+120):
                    snap["timestamp"]=ts
                    self.assertFalse(s.insert(snap))
                s=server.HistoryStore(path,60,1,mode)
                info=s.archive_info()
                self.assertEqual((info["samples"],info["bins"],info["conflicts"]),(3,1,2))
                data=s.trends(0,60,start=old,end=old+3600)
                self.assertEqual([p["count"] for p in data["points"]],[3])
                self.assertEqual(data["stats"]["load_1m"],[42.5]*3)
                s.purge(old+180)
                s.reclaim()
                self.assertEqual(s.archive_info()["conflicts"],0)
                self.assertEqual(s.count(),3)

    def test_fresh_probe_waits_for_scans_and_honors_paused_identity(self):
        with tempfile.TemporaryDirectory() as tmp, patch("server.close_master") as close:
            svc=server.LabMonitorService("sample","demo","/home","",60,Path(tmp)/"a.db",socket=Path(tmp)/"sock")
            ok=subprocess.CompletedProcess([],0,SAMPLE_PROBE_T1+"===END===\n","")
            error=subprocess.CompletedProcess([],255,"","Connection timed out")
            alternate=subprocess.CompletedProcess([],0,ok.stdout.replace("demo-node","different"),"")
            channels=[]
            replies=iter((ok,error,error,alternate,ok,ok))
            def run(*args):
                command=svc._ssh_base_cmd()
                channels.append(command[command.index("-S")+1])
                return next(replies)
            with patch.object(svc,"_run_ssh",side_effect=run):
                self.assertTrue(svc.poll_once()["ok"])
                self.assertEqual(svc.poll_once()["retry"],60)
                self.assertEqual(svc.poll_once()["retry"],120)
                self.assertTrue(svc.poll_once()["paused"])
                close.assert_not_called()
                with svc._disk_lock:
                    self.assertTrue(svc.poll_once()["ok"])
                    close.assert_not_called()
                self.assertTrue(svc.poll_once()["ok"])
                close.assert_called_once_with(svc.socket,"sample")
                self.assertEqual(channels,[str(svc.socket)]*3+["none"]*3)
                self.assertIn(str(svc.socket),svc._ssh_base_cmd())

    def test_private_pipe(self):
        msg = dict(mode="demo", profile=dict(id=str(server.uuid.uuid4()), host="sample",
                   user="demo", home="/home/demo", mount="/home"), settings=dict(interval=60, scan=0))
        with subprocess.Popen([sys.executable, "-B", "server.py"], text=True,
                              stdin=subprocess.PIPE,stdout=subprocess.PIPE) as worker:
            def send(payload):
                worker.stdin.write(json.dumps(payload)+"\n")
                worker.stdin.flush()
            send(msg)
            send(dict(kind="trends",hours=24,pixels=550,id="requested"))
            for _ in range(5):
                reply=json.loads(worker.stdout.readline())
                if reply.get("requestID") == "requested":
                    break
            self.assertAlmostEqual(reply["history"]["hours"], 24, places=5)
            send(dict(kind="tasks",page=0,status="all",id="page"))
            for _ in range(5):
                reply=json.loads(worker.stdout.readline())
                if reply.get("requestID") == "page":
                    break
            self.assertEqual(reply["workflows"]["page"],0)
            self.assertEqual(reply["workflows"]["limit"],20)
            worker.stdin.close()
            self.assertEqual(worker.wait(timeout=5), 0)

    def test_credentials_and_host_policy(self):
        with self.assertRaises(ValueError):
            server.ssh_command(dict(host="-invalid"))
        argv = server.ssh_command(dict(host="sample", login="reader", port="2022"))
        self.assertIn("-oStrictHostKeyChecking=yes", argv)
        self.assertIn("-oBatchMode=yes", argv)
        self.assertEqual(argv[-2:], ["--", "sample"])
        self.assertEqual(server.failure("REMOTE HOST IDENTIFICATION HAS CHANGED", {}), "changed")
        self.assertEqual(server.failure("Host key verification failed", {}), "unknownHost")
        self.assertEqual(server.failure("Permission denied", {"key":"path"}), "key")
        self.assertEqual(server.failure("UNPROTECTED PRIVATE KEY FILE! Permission denied", {"key":"path"}), "keyPermissions")
        self.assertEqual(server.failure("Load key: bad permissions", {}), "keyPermissions")
        self.assertEqual(server.failure("Connection refused", {}), "refused")
        self.assertEqual(server.failure("Could not resolve hostname", {}), "dns")

    def test_missing_disk_does_not_drop_cpu(self):
        raw = SAMPLE_PROBE_T1.replace("===DF===", "===GPU===") + "===GPU_STATUS===\ntimeout\n"
        snap = server.parse_probe_output(raw, "demo", {}, None)[0]
        self.assertFalse(snap["disk"]["available"])
        self.assertFalse(snap["disk"]["alert"])
        self.assertEqual(snap["gpuStatus"], "timeout")
        self.assertEqual(snap["cpu"]["total_cores"], 96)
        raw = raw.replace("nproc=", "tools=python3 du\nnproc=")
        self.assertEqual(server.parse_probe_output(raw, "demo", {}, None)[0]["disk"]["issue"], "missingTimeout")

    def test_isolation_backoff_and_hold(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(server.LabMonitorService, "_run_ssh") as run:
            a,b = [server.LabMonitorService(name, "demo", "/", "", 60, Path(tmp)/(name+".db"))
                   for name in ("a","b")]
            run.return_value.returncode = 1
            run.return_value.stderr = "Connection timed out"
            self.assertEqual(a.poll_once()["retry"],60)
            self.assertEqual(a.poll_once()["retry"],120)
            run.return_value.stderr = "Permission denied"
            self.assertTrue(a.poll_once()["paused"])
            self.assertFalse(b.paused)
            run.return_value.returncode = 0
            run.return_value.stdout = SAMPLE_PROBE_T1 + "===END===\n"
            self.assertTrue(a.poll_once()["ok"])
            self.assertEqual(b.store.count(),0)
            self.assertEqual(a.store.count(),1)

    def test_intervals_and_device_identity(self):
        with tempfile.TemporaryDirectory() as tmp:
            store = server.HistoryStore(Path(tmp)/"test.db", 300)
            snap = server.parse_probe_output(SAMPLE_PROBE_T1, "demo", {}, None)[0]
            snap.update(timestamp=time.time()-301, gpus=[dict(index=i, uuid=f"card{i}",util_pct=i, used_mib=512) for i in range(8)])
            store.insert(snap)
            snap["timestamp"] += 301
            snap["gpus"][7]["index"]=0
            snap["gpus"][0]["index"]=7
            store.interval=15
            store.insert(snap)
            data=store.trends(6,15)
            self.assertEqual(len(data["cards"]),8)
            self.assertNotIn("gap", data["points"][1])
            self.assertEqual(data["stats"]["card7_pct"], [7,7,7])

    def test_slow_sampling_ticks(self):
        _,ticks,cpu = server.parse_probe_output(SAMPLE_PROBE_T1, "demo", {}, None)
        raw = SAMPLE_PROBE_T2.replace("1700000010000","1700000301000")
        snap = server.parse_probe_output(raw,"demo",ticks,cpu,300)[0]
        self.assertAlmostEqual(snap["workflows"][0]["cores"],0.8,delta=0.02)

    def test_auto_threshold_small_volume(self):
        raw = SAMPLE_PROBE_T1.replace("180320000000000 179922710000000 397290000000",
                                       "17179869184 8589934592 8589934592")
        disk = server.parse_probe_output(raw,"demo",{},None,threshold=0)[0]["disk"]
        self.assertFalse(disk["alert"])
        self.assertEqual(disk["threshold"],2)

    def test_disk_change_shows_measured_duration_only_for_nearby_data(self):
        with tempfile.TemporaryDirectory() as tmp:
            s=server.HistoryStore(Path(tmp)/"test.db")
            now=time.time()
            snap=server.parse_probe_output(SAMPLE_PROBE_T1,"demo",{},None)[0]
            current={"timestamp":now,"disk":{"free_gb":400.0}}
            def add(age, free, valid=True):
                snap["timestamp"]=now-age
                snap["disk"].update(free_gb=free,available=valid)
                s.insert(snap)
            add(4400,600)
            add(3600,0,False)
            add(86400+1900,800)
            self.assertEqual(s.changes(current,60),({"1":None,"24":None},{}))
            add(3300,450.5)
            add(4050,560)
            add(86400+900,390)
            self.assertEqual(s.changes(current,60),({"1":-50.5,"24":10.0},{"1":3300,"24":87300}))
            add(3600-20,403)
            add(86400,400)
            self.assertEqual(s.changes(current,60),({"1":-3.0,"24":0.0},{}))

    def test_automatic_threshold_tracks_capacity(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(server.LabMonitorService, "_run_ssh") as run:
            db = Path(tmp)/"test.db"
            server.HistoryStore(db).save(7, "threshold")
            run.return_value.returncode = 0
            for configured, expected in [(30, [30, 30]), (0, [10, 50])]:
                svc = server.LabMonitorService("example", "demo", "/", "", 60, db,
                                               profile=dict(host="example", threshold=configured))
                for size, limit in zip([100, 500], expected):
                    run.return_value.stdout = SAMPLE_PROBE_T1.replace(
                        "180320000000000 179922710000000 397290000000",
                        f"{size<<30} {(size-20)<<30} {20<<30}") + "===END===\n"
                    disk = svc.poll_once()["snapshot"]["disk"]
                    self.assertEqual(disk["threshold"], limit)
                    self.assertEqual(disk["alert"], limit > 20)

    def test_paths_sent_only_after_current_channel_identity(self):
        with tempfile.TemporaryDirectory() as tmp:
            svc = server.LabMonitorService("example", "demo", "/", "", 60, Path(tmp)/"test.db")
            svc._active = {"42": {"log_file": "/private/example.snakemake.log"}}
            for host, login, mount, allowed in [("old", "reader", "/", False), ("new", "reader", "/", False),
                                                 ("old", "other", "/", False), ("old", "reader", "/other", False),
                                                 ("old", "reader", "/", True)]:
                # Echo the bytes received after the public header, never execute them.
                header = (f"echo '===META===\nhostname={host}\nwhoami={login}\n===DF===\n"
                          f"/dev/vol 100 50 50 50% {mount}\n===IDENTITY_END==='\nexec cat\n")
                with patch.object(svc, "_ssh_base_cmd", return_value=[]):
                    result = svc._run_ssh(header, 3)
                self.assertEqual("example.snakemake.log" in result.stdout, allowed)
                svc.identity = dict(hostname="old", login="reader", user="demo", mount="/")

    def test_saved_test_matches_monitor_without_writing_history(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "history"
            root.mkdir()
            key = str(server.uuid.uuid4())
            db = server.HistoryStore(root / (key+".db"))
            db.save({"hostname":"old-node"}, "identity")
            msg = dict(mode="test", profile=dict(id=key, host="example", user="demo", mount="/", home=""),
                       settings=dict(interval=60, scan=0))
            program = """import sys,server,subprocess
server.LabMonitorService._run_ssh = lambda *args: subprocess.CompletedProcess([],0,sys.argv[1])
server.main()"""
            with subprocess.Popen([sys.executable, "-B", "-c", program, SAMPLE_PROBE_T1+"===END===\n"],
                                  cwd=tmp, env=dict(os.environ, PYTHONPATH=str(Path(server.__file__).parent)),
                                  stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as worker:
                # Resolve the worker's relative history path in the isolated directory.
                worker.stdin.write(json.dumps(msg)+"\n")
                worker.stdin.flush()
                self.assertTrue(select.select([worker.stdout], [], [], 5)[0])
                state = json.loads(worker.stdout.readline())["state"]
                self.assertEqual(state["errorKind"], "identity")
                self.assertTrue(state["paused"])
                worker.wait(timeout=2)
            self.assertEqual(db.load("identity"), {"hostname":"old-node"})
            self.assertEqual(db.count(), 0)

    def test_cancel_inflight_ssh(self):
        program = """import signal,sys,server
signal.signal(signal.SIGTERM, server.terminate)
server.LabMonitorService._ssh_base_cmd = lambda self: [sys.executable, "-c",
    "import os,time,pathlib;pathlib.Path('child').write_text(str(os.getpid()));time.sleep(20)"]
server.main()"""
        with tempfile.TemporaryDirectory() as tmp:
            pidfile = Path(tmp)/"child"
            for mode, sigterm in [("test", False), ("run", False), ("run", True)]:
                pidfile.unlink(missing_ok=True)
                msg = dict(mode=mode, profile=dict(id=str(server.uuid.uuid4()), host="example", user="demo", mount="/", home=""),
                           settings=dict(interval=60, scan=0))
                with subprocess.Popen([sys.executable, "-B", "-c", program], cwd=tmp,
                                      env=dict(os.environ, PYTHONPATH=str(Path(server.__file__).parent)),
                                      stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as worker:
                    worker.stdin.write(json.dumps(msg)+"\n")
                    worker.stdin.flush()
                    for _ in range(200):
                        if pidfile.exists() and pidfile.stat().st_size:
                            break
                        time.sleep(0.01)
                    pid = int(pidfile.read_text())
                    if sigterm:
                        worker.terminate()
                    else:
                        worker.stdin.close()
                    self.assertEqual(worker.wait(timeout=2), 0)
                    with self.assertRaises(ProcessLookupError):
                        os.kill(pid, 0)

    def test_refresh_during_sample_is_coalesced(self):
        with tempfile.TemporaryDirectory() as tmp:
            entered, finish, emitted = threading.Event(), threading.Event(), threading.Event()
            svc = server.LabMonitorService("example", "demo", "/", "", 60, Path(tmp)/"test.db",
                                           emit=lambda **kw: emitted.set())
            def sample():
                entered.set()
                finish.wait(2)
                return {"ok": False}
            def requests():
                self.assertTrue(entered.wait(2))
                yield '"refresh"'
                finish.set()
                self.assertTrue(emitted.wait(2))
                self.assertFalse(svc._wake.is_set())
            with patch.object(svc, "poll_once", side_effect=sample) as poll:
                svc.run(requests())
                self.assertEqual(poll.call_count, 1)

    def test_identity_change_stops_writes(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(server.LabMonitorService,"_run_ssh") as run:
            service = server.LabMonitorService("example","demo","/home","",60,Path(tmp)/"test.db")
            run.return_value.returncode = 0
            run.return_value.stdout = SAMPLE_PROBE_T1 + "===END===\n"
            self.assertTrue(service.poll_once()["ok"])
            run.return_value.stdout = SAMPLE_PROBE_T2.replace("demo-node","other-node") + "===END===\n"
            state=service.poll_once()
            self.assertEqual(state["errorKind"],"identity")
            self.assertTrue(state["paused"])
            self.assertEqual(service.store.count(),1)

    def test_missing_data_and_retention(self):
        with tempfile.TemporaryDirectory() as tmp:
            store=server.HistoryStore(Path(tmp)/"test.db",15,1,policy="rolling")
            snap=server.parse_probe_output(SAMPLE_PROBE_T1,"demo",{},None)[0]
            store.insert(snap)
            snap["timestamp"]=time.time()
            snap["disk"]["available"]=False
            store.insert(snap)
            self.assertEqual(store.count(),1)
            data=store.trends(24,15)
            self.assertIsNone(data["points"][0]["disk_free_gb"])
            self.assertNotIn("disk_free_gb", data["stats"])

    def test_fresh_schema_and_reject_foreign_database(self):
        with tempfile.TemporaryDirectory() as tmp:
            db = Path(tmp)/"fresh.db"
            self.assertEqual(server.HistoryStore(db).count(), 0)
            with sqlite3.connect(db) as conn:
                self.assertEqual(conn.execute("pragma user_version").fetchone(), (5,))
                conn.execute("PRAGMA user_version=6")
            conn.close()
            with self.assertRaises(sqlite3.DatabaseError):
                server.HistoryStore(db)
            with sqlite3.connect(db) as conn:
                self.assertEqual(conn.execute("pragma user_version").fetchone(), (6,))
            conn.close()

    def test_nested_workflows_and_cycle(self):
        procs = {pid: dict(pid=pid, ppid=parent, user="demo") for pid, parent in
                 [(4, 3), (2, 1), (1, 0), (3, 2), (5, 3), (6, 7), (7, 6), (8, 9), (9, 1)]}
        procs[9]["user"] = "other"
        groups = server.workflow_groups(procs, "demo", {1, 3})
        self.assertEqual(set(groups), {1})
        self.assertEqual({p["pid"] for p in groups[1]}, {1, 2, 3, 4, 5, 8})
        self.assertNotIn("root", procs[6])

    def test_storage_projection_keeps_gaps_and_full_trends(self):
        with tempfile.TemporaryDirectory() as tmp:
            store = server.HistoryStore(Path(tmp)/"test.db")
            snap = server.parse_probe_output(SAMPLE_PROBE_T1, "demo", {}, None)[0]
            end = int(time.time() // 3600) * 3600
            for i in [0,1,2,4,5,60,61]:
                snap["timestamp"] = end - 7200 + 60*i
                snap["disk"].update(available=i != 4,free_gb=90+i)
                snap["gpus"] = [dict(index=0,uuid="test",util_pct=10+i,used_mib=2)]
                store.insert(snap)
            full = store.trends(168,60,end=end)
            disk = store.trends(168,60,end=end,disk_only=True)
            self.assertEqual(store.trends(168,60,end=end),full)
            self.assertTrue(full["cards"])
            self.assertFalse(disk["cards"])
            self.assertEqual(disk["stats"], {"disk_free_gb":full["stats"]["disk_free_gb"]})
            self.assertTrue(any(p.get("gap") for p in disk["points"]))
            for a,b in zip(full["points"], disk["points"], strict=True):
                self.assertNotIn("devices",b)
                self.assertNotIn("mine_cores",b)
                for k in ("ts","first","last","count","interval","gap","disk_free_gb"):
                    self.assertEqual(a.get(k),b.get(k))
                self.assertEqual(a.get("bands",{}).get("disk_free_gb"),b.get("bands",{}).get("disk_free_gb"))

    def test_original_is_default_and_long_ranges_use_complete_data(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp)/"old.db"
            s = server.HistoryStore(path,60,1)
            now = int(time.time()//3600)*3600
            snap = server.parse_probe_output(SAMPLE_PROBE_T1,"demo",{},None)[0]
            snap["gpus"] = [dict(index=0,uuid="test_a",util_pct=0,used_mib=15)]
            for day in (89,29,0):
                for i in range(8):
                    snap["timestamp"] = now-day*86400+i*60
                    snap["gpus"][0]["util_pct"] = 87 if i == 1 else 0
                    s.insert(snap)
            self.assertEqual(s.count(),24)
            data=s.trends(2160,60,end=now+600)
            self.assertEqual(data["stats"]["test_a_pct"], [0,87/8,87])
            self.assertEqual(sum(bool(p.get("gap")) for p in data["points"]),2)
            self.assertEqual(max(pt.get("bands",{}).get("test_a_pct",[0,0])[1] for pt in data["points"]),87)
            custom=s.trends(0,60,start=now-89*86400,end=now-89*86400+120)
            self.assertEqual(len(custom["points"]),2)
            self.assertEqual(custom["stats"]["test_a_pct"],[0,43.5,87])
            self.assertEqual(server.HistoryStore(path,60,1).count(),24)
            with self.assertRaises(ValueError):
                s.trends(0,60,start=now,end=now)
            with self.assertRaises(ValueError):
                server.HistoryStore(path,policy="invalid")

    def test_compaction_preserves_weighted_stats_and_gpu_gaps(self):
        for mode in ("compact5","compact15"):
            with self.subTest(mode=mode), tempfile.TemporaryDirectory() as tmp:
                s=server.HistoryStore(Path(tmp)/"compact.db",60,1,policy=mode)
                now = int(time.time()//3600)*3600
                old = now-5*86400
                snap=server.parse_probe_output(SAMPLE_PROBE_T1,"demo",{},None)[0]
                for i in range(23):
                    snap["timestamp"]=old+i*60
                    snap["gpus"]=[] if i==6 else [dict(index=1,uuid="device",util_pct=99 if i==2 else 0,used_mib=None)]
                    s.insert(snap)
                snap["timestamp"]=now
                snap["gpus"]=[]
                s.insert(snap)
                info=s.archive_info()
                self.assertEqual(info["samples"],1)
                self.assertLess(info["bins"],23)
                self.assertGreater(info["bins"],0)
                data=s.trends(0,60,start=old,end=old+3600)
                self.assertEqual(data["stats"]["device_pct"],[0,4.5,99])
                self.assertEqual(sum(pt.get("count",1) for pt in data["points"]),23)
                self.assertNotIn("device_gib",data["stats"])
                self.assertTrue(any(not pt["devices"] for pt in data["points"]))
                self.assertEqual(s.trends(2160,60,end=now+1)["stats"]["device_pct"],[0,4.5,99])
                self.assertEqual(s.archive_info()["first"],old)
                output=Path(tmp)/"summary.csv"
                self.assertEqual(s.export(output,"resources",old,old+3600), info["bins"])
                with output.open() as f:
                    bins=list(csv.DictReader(f))
                self.assertIn("mem_used_gib_mean", bins[0])
                self.assertNotIn("mem_others_gib_mean", bins[0])
                self.assertEqual(sum(int(row["samples"]) for row in bins),23)
                self.assertEqual(max(float(row["gpu_1_util_pct_max"] or 0) for row in bins),99)
                s.purge(old+3600)
                self.assertEqual(s.archive_info()["bins"],0)
                self.assertEqual(s.archive_info()["samples"],1)
                self.assertNotIn("device_pct",s.trends(2160,60,end=now+1)["stats"])

    def test_incremental_results_match_fresh_database_and_cleanup(self):
        with tempfile.TemporaryDirectory() as tmp:
            path=Path(tmp)/"test.db"
            s=server.HistoryStore(path)
            end=int(time.time()//3600)*3600
            snap=server.parse_probe_output(SAMPLE_PROBE_T1,"demo",{},None)[0]
            for i in range(80):
                snap["timestamp"]=end-4800+i*60
                snap["disk"]["free_gb"]=i
                s.insert(snap)
            for span in (6,168,2160):
                s.trends(span,60,end=end)
                end+=60
                snap["timestamp"]=end-1
                snap["disk"]["free_gb"]=100
                s.insert(snap)
                cached=s.trends(span,60,end=end)
                fresh=server.HistoryStore(path).trends(span,60,end=end)
                self.assertEqual(cached,fresh)
            # A calendar selection ending tonight must also pick up the next sample.
            dates = dict(start=end-86400, end=end+36000)
            s.trends(0,60,**dates)
            snap["timestamp"] = end+59
            snap["disk"]["free_gb"] = 123
            s.insert(snap)
            self.assertEqual(s.trends(0,60,**dates),server.HistoryStore(path).trends(0,60,**dates))
            cutoff=s.archive_info()["first"]+11*60
            s.purge(cutoff)
            self.assertEqual(s.archive_info()["first"],cutoff)
            self.assertEqual(s.trends(2160,60,end=end)["stats"]["disk_free_gb"][0],11)
            with self.assertRaises(ValueError):
                s.purge(time.time()+86400)

    def test_paginated_results_export_and_private_fields(self):
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp)
            now=time.time()-100
            store=server.HistoryStore(root/"test.db")
            cache=[dict(ended=now-i,started=now-i-5,pid=i,name="=demo",cwd="/private/path",args="do not export",
                        log_file="hidden.log",status="failed" if i%2 else "completed",error_summary="sensitive")
                   for i in range(147)]
            snap = server.parse_probe_output(SAMPLE_PROBE_T1, "demo", {}, None)[0]
            store.insert(snap, finished=cache)
            store=server.HistoryStore(root/"test.db")
            self.assertEqual(store.workflows()["total"],147)
            self.assertEqual(len(store.workflows("failed",3)["rows"]),13)
            self.assertNotIn("args",store.workflows()["rows"][0])
            self.assertEqual(store.export(root/"tasks.csv","workflows",now-1,now+1),2)
            content=(root/"tasks.csv").read_text()
            self.assertIn("'=demo",content)
            self.assertNotIn("sensitive",content)
            self.assertNotIn("/private",content)
            self.assertEqual((root/"tasks.csv").stat().st_mode & 0o777,0o600)
            store.purge(now-1)
            self.assertEqual(store.workflows()["total"],2)
            self.assertEqual(server.HistoryStore(root/"test.db").workflows()["total"],2)

    def test_archive_worker_uses_only_requested_local_profile(self):
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp)
            (root/"history").mkdir()
            profile=str(server.uuid.uuid4())
            other=server.HistoryStore(root/"history"/(str(server.uuid.uuid4())+".db"))
            db=server.HistoryStore(root/"history"/(profile+".db"))
            snap=server.parse_probe_output(SAMPLE_PROBE_T1,"demo",{},None)[0]
            snap["gpus"]=[dict(index=0,uuid="sample",util_pct=0,used_mib=1024)]
            db.insert(snap)
            other.insert(snap)
            def send(op):
                msg=dict(mode="archive",profile=dict(id=profile,host="-invalid"),
                         settings=dict(interval=60,scan=0),operation=op)
                result=subprocess.run([sys.executable,"-B",str(Path(server.__file__))],cwd=tmp,
                                      input=json.dumps(msg)+"\n",capture_output=True,text=True,check=True,timeout=10)
                return json.loads(result.stdout)
            self.assertEqual(send(dict(kind="info"))["archive"]["samples"],1)
            request=dict(kind="export",dataset="resources",start=snap["timestamp"],end=time.time())
            self.assertIn("fatal",send(dict(request,path=str(root/"history"/"not.db"))))
            reply=send(dict(request,path=str(root/"test.csv")))
            self.assertGreater(reply["exported"],0)
            with (root/"test.csv").open() as f:
                rows=list(csv.DictReader(f))
            self.assertEqual(len(rows), 1)
            self.assertEqual(float(rows[0]["gpu_0_used_gib"]), 1)
            self.assertEqual(rows[0]["gpu_0_uuid"], "sample")
            self.assertEqual(send(dict(kind="purge",end=time.time()-1))["archive"]["samples"],0)
            self.assertEqual(other.count(),1)

    def test_compaction_rollback_and_irreversible_delete_boundary(self):
        with tempfile.TemporaryDirectory() as tmp:
            path=Path(tmp)/"test.db"
            s=server.HistoryStore(path,60,1,policy="compact5")
            now=int(time.time()//3600)*3600
            start=now-2*86400
            snap=server.parse_probe_output(SAMPLE_PROBE_T1,"demo",{},None)[0]
            for j in range(3):
                snap["timestamp"]=start+60*j
                s.insert(snap)
            snap["timestamp"]=now
            with patch("history.write_blocks",side_effect=sqlite3.OperationalError("storage full")):
                with self.assertRaises(sqlite3.OperationalError):
                    s.insert(snap)
            self.assertEqual(s.count(),3)
            self.assertEqual(s.archive_info()["bins"],0)
            s.insert(snap)
            s.purge(start+30)
            self.assertEqual(s.archive_info()["bins"],1)  # preserve a bin crossing the cutoff
            s.purge(start+121)
            self.assertEqual(s.archive_info()["bins"],0)
            self.assertEqual(s.count(),1)

    def test_backdated_sample_invalidates_both_indexes(self):
        with tempfile.TemporaryDirectory() as tmp:
            path=Path(tmp)/"index.db"
            now=int(time.time()//3600)*3600
            s=server.HistoryStore(path,60)
            snap=server.parse_probe_output(SAMPLE_PROBE_T1,"demo",{},None)[0]
            for j in (0,60,3600):
                snap["timestamp"]=now-3600+j
                s.insert(snap)
            for span in (72,720):
                s.trends(span,60,end=now+1)
                snap["timestamp"]=now-3540
                snap["disk"]["free_gb"]=span+1000
                s.insert(snap)
                data=s.trends(span,60,end=now+1)
                self.assertEqual(sum(pt.get("count",1) for pt in data["points"]),3)
                self.assertEqual(data["stats"]["disk_free_gb"][2],span+1000)
            self.assertEqual(s.count(),3)

    def test_archive_offline_profile_and_cancelled_range(self):
        with tempfile.TemporaryDirectory() as tmp:
            s=server.HistoryStore(Path(tmp)/"demo.db")
            with self.assertRaises(InterruptedError):
                s.trends(24,60,cancel=lambda:True)
            snap=server.parse_probe_output(SAMPLE_PROBE_T1,"demo",{},None)[0]
            snap["timestamp"]=time.time()-86400*400
            s.insert(snap)
            self.assertEqual(s.trends(24,60)["points"],[])
            full=s.trends(0,60,start=snap["timestamp"],end=time.time())
            self.assertEqual(len(full["points"]),1)
            self.assertEqual(full["capacities"]["total_cores"],96)
            self.assertEqual(s.count(),1)

if __name__ == "__main__":
    unittest.main()

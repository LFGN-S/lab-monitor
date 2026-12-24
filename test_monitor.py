#!/usr/bin/env python3
"""Unit and integration tests for LFGN Lab Monitor."""

from __future__ import annotations

import http.client
import json
import tempfile
import threading
import unittest
import time
from unittest.mock import patch
from http.server import ThreadingHTTPServer
from pathlib import Path

import server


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
        snap2, _, _ = server.parse_probe_output(SAMPLE_PROBE_T2, "demo", ticks1, cpu1)
        self.assertEqual(snap2["cpu"]["idle_cores"], 75)
        self.assertEqual(snap2["cpu"]["mine_cores"] + snap2["cpu"]["others_cores"], 21)
        self.assertEqual([u["cores"] for u in snap2["users"]], [25.02, 24.0])

        # Snakemake workflow grouping
        self.assertEqual(len(snap2["workflows"]), 1)
        wf = snap2["workflows"][0]
        self.assertEqual(wf["name"], "workflows/example-run")
        self.assertEqual(wf["finished_steps"], 14)
        self.assertEqual(wf["total_steps"], 40)
        self.assertEqual(wf["latest_rule"], "miniprot_align")
        self.assertAlmostEqual(wf["cores"], 24.02, delta=0.05)
        self.assertEqual(len(wf["children"]), 2)

        # Non-Snakemake personal process preserved separately
        self.assertEqual(len(snap2["other_my_procs"]), 1)
        self.assertEqual(snap2["other_my_procs"][0]["pid"], 1050)

    def test_disk_alert_uses_only_free_space(self):
        for gib in (499.9, 500, 524.5):
            sample = SAMPLE_PROBE_T1.replace("397290000000", str(int(gib * 1024**3)))
            disk = server.parse_probe_output(sample, "demo", {}, None)[0]["disk"]
            self.assertLess(disk["free_pct"], 2)
            self.assertEqual(disk["alert"], gib < 500)

    def test_mac_defaults_follow_first_language(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(server.sys, "platform", "darwin"):
            path = Path(tmp) / "prefs.db"
            store = server.HistoryStore(path)
            store.save({"menu": False, "notify": False, "lang": "zh"}, "options")
            for first, expected in [("fr-FR", "en"), ("zh-Hans-CN", "zh"), ("en-US", "en")]:
                with patch.object(server.subprocess, "check_output", return_value=f'("{first}", "zh-Hans")'):
                    svc = server.LabMonitorService("example", "test", "/home", "/home/test", 60, path)
                    self.assertEqual(svc.options, {"menu": True, "notify": True, "lang": expected})
                    self.assertEqual(store.load("options"), svc.options)

    def test_gpu_readings_and_missing_process_data(self):
        raw = SAMPLE_PROBE_T1 + """===GPU===
0, GPU-A, RTX 5880, 0, 15, 49140, 45, 25.4, 285
1, GPU-B, RTX 5880, 95, 8192, 49140, 60, [N/A], 285
"""
        def cards(sample):
            return server.parse_probe_output(sample, "demo", {}, None)[0]["gpus"]
        self.assertEqual(cards(SAMPLE_PROBE_T1), [])
        self.assertIsNone(cards(raw)[0]["processes"])
        idle, busy = cards(raw + "===GPU_APPS===\nGPU-B, 1001, 8000\nGPU-B, 3999, [N/A]\n")
        self.assertEqual(idle["processes"], [])
        self.assertEqual(idle["util_pct"], 0)
        self.assertIsNone(busy["watts"])
        self.assertTrue(busy["processes"][0]["is_me"])
        self.assertEqual(busy["processes"][0]["used_mib"], 8000)
        self.assertIsNone(busy["processes"][1]["user"])

    def test_step_zero_job_stats_and_rule(self) -> None:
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
[Fri Dec 18 08:01:00 2026]
Waiting for job...
"""
        parsed = server.parse_snakemake_log(log)
        self.assertEqual(parsed["finished_steps"], 0)
        self.assertEqual(parsed["total_steps"], 4)
        self.assertEqual(parsed["progress_pct"], 0.0)
        self.assertEqual(parsed["latest_rule"], "cellranger_count")
        self.assertFalse(parsed["has_error"])

    def test_gpu_history_preserves_gaps_and_peaks(self):
        with tempfile.TemporaryDirectory() as tmp:
            store = server.HistoryStore(Path(tmp) / "gpu.db")
            snap = server.parse_probe_output(SAMPLE_PROBE_T1, "demo", {}, None)[0]
            now = time.time()
            for i in range(500):
                snap["timestamp"] = now - (500-i)*10
                snap["gpus"] = [] if i == 7 else [
                    dict(index=1, util_pct=0, used_mib=15),
                    dict(index=0, util_pct=99 if i == 4 else 10, used_mib=2048)]
                store.insert(snap)
            hist = store.trends(6, 10)
            self.assertEqual(hist["stats"]["gpu0_pct"], [10, 10+89/499, 99])
            self.assertEqual(hist["stats"]["gpu1_pct"], [0, 0, 0])
            self.assertEqual(hist["stats"]["gpu1_gib"][0], 15/1024)
            self.assertEqual(hist["stats"]["gpu0_gib"][0], 2)
            self.assertIn(None, [p["gpu0_pct"] for p in hist["points"]])
            self.assertIn(99, [p["gpu0_pct"] for p in hist["points"]])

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
            second["workflows"] = []
            svc._record(second, "===FINAL===\nFINAL|1000\n40 of 40 steps (100%) done\n===END===\n")
            self.assertEqual(svc.get_state()["recent"][0]["status"], "completed")
            svc._record(first)
            svc._record(second)
            self.assertEqual(svc.get_state()["recent"][0]["status"], "unknown")
            self.assertEqual(server.parse_snakemake_log("WorkflowError: failed")["terminal"], "failed")

    def test_probe_stale_and_system_totals(self):
        with tempfile.TemporaryDirectory() as tmp:
            svc = server.LabMonitorService("example","demo","/home","/home/demo",60,Path(tmp)/"a.db")
            with patch("server.subprocess.run") as run:
                run.return_value.returncode = 0
                run.return_value.stdout = SAMPLE_PROBE_T1 + "===END===\n"
                self.assertTrue(svc.poll_once()["snapshot"]["cpu"]["estimated"])
                run.return_value.stdout = SAMPLE_PROBE_T2.replace("130000 0 25000 1005000 0", "190000 0 20000 885000 5000") + "===END===\n"
                snap = svc.poll_once()["snapshot"]
                self.assertEqual(snap["cpu"]["busy_pct"],90)
                self.assertEqual(snap["cpu"]["iowait_pct"],5)
                self.assertEqual(snap["cpu"]["idle_cores"],9.6)
                run.return_value.stdout = ""
                stale = svc.poll_once()
                self.assertTrue(stale["stale"])
                self.assertEqual(stale["snapshot"], snap)

    def test_sqlite_history_and_http_api(self) -> None:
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
            self.assertGreaterEqual(len(svc.store.query(24)), 50)

            scan_direct = svc.scan_home_disk()
            self.assertTrue(scan_direct["ok"])
            self.assertGreater(len(scan_direct["entries"]), 0)

            try:
                httpd = ThreadingHTTPServer(("127.0.0.1", 0), server.make_handler(svc))
            except PermissionError:
                # Restricted offline sandbox disallows loopback socket bind
                self.skipTest("Loopback unavailable")

            port = httpd.server_address[1]
            t = threading.Thread(target=httpd.serve_forever, daemon=True)
            t.start()
            try:
                conn = http.client.HTTPConnection("127.0.0.1", port, timeout=5)

                conn.request("GET", "/api/snapshot")
                resp = conn.getresponse()
                self.assertEqual(resp.status, 200)
                data = json.loads(resp.read().decode("utf-8"))
                self.assertTrue(data["ok"])
                self.assertTrue(data["demo"])
                self.assertTrue(data["snapshot"]["disk"]["alert"])

                conn.request("GET", "/api/history?hours=24")
                resp = conn.getresponse()
                self.assertEqual(resp.status, 200)
                hist = json.loads(resp.read().decode("utf-8"))
                self.assertGreaterEqual(len(hist["points"]), 50)

                conn.request("POST", "/api/refresh")
                resp = conn.getresponse()
                self.assertEqual(resp.status, 403)
                resp.read()
                conn.request("POST", "/api/refresh", headers={"X-Lab-Monitor": "1"})
                self.assertTrue(json.loads(conn.getresponse().read())["ok"])
                conn.request("POST", "/api/disk-scan", headers={"X-Lab-Monitor": "1"})
                resp = conn.getresponse()
                self.assertEqual(resp.status, 200)
                scan = json.loads(resp.read().decode("utf-8"))
                self.assertTrue(scan["ok"])
                self.assertGreater(len(scan["entries"]), 0)

                conn.request("GET", "/")
                resp = conn.getresponse()
                self.assertEqual(resp.status, 200)
                html = resp.read().decode("utf-8")
                self.assertIn("LAB MONITOR", html)

                conn.close()
            finally:
                httpd.shutdown()
                httpd.server_close()


if __name__ == "__main__":
    unittest.main()

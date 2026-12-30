"""Private per-server SQLite telemetry, workflow outcomes and range queries."""
from __future__ import annotations

import csv
import heapq
import json
import math
import os
import shutil
import sqlite3
import tempfile
import threading
import time
import zlib
from contextlib import closing
from datetime import datetime, timezone
from pathlib import Path
from typing import Any


# Complete UTC hours accelerate long queries. Only user-selected 5/15 minute
# archives can replace raw records. Lossless mode never deletes original rows.
HOUR = 3600
# Negative resolutions are disposable indexes. Positive resolutions contain
# permanent summaries chosen by the user and are never counted a second time.
FINE = 300
FINE_WINDOW = 8 * 86400
INDEXES = (HOUR, FINE)
ARCHIVE_STEPS = {"compact5": 300, "compact15": 900}
BASE = ("total_cores", "mine_cores", "others_cores", "total_used_cores", "mem_total_gb",
        "mem_mine_gb", "mem_used_gb", "disk_free_gb", "load_1m")
GPU = ("pct", "gib", "capacity", "temp", "watts")
PLOT = ("mine_cores", "total_used_cores", "mem_mine_gb", "mem_used_gb", "disk_free_gb", "load_1m")


def discontinuous(previous, current):
    return current.start - previous.end > 1.8 * max(previous.last_interval, current.interval) + 5


class Block:
    """One sample or a mergeable time bin. Metrics have independent valid counts."""

    __slots__ = ("start", "end", "interval", "last_interval", "count", "metrics", "cards")

    def __init__(self, start, end, interval, last_interval, count, metrics, cards):
        self.start, self.end = start, end
        self.interval, self.last_interval = interval, last_interval
        self.count, self.metrics, self.cards = count, metrics, cards

    def encode(self):
        row = [self.start, self.end, self.interval, self.last_interval, self.count, self.metrics, self.cards]
        return zlib.compress(json.dumps(row, separators=(",", ":"), allow_nan=False).encode(), 1)

    @classmethod
    def decode(cls, payload):
        block = cls(*json.loads(zlib.decompress(payload)))
        # Older bins already have independently aggregated host memory.
        block.metrics.pop("mem_others_gb", None)
        return block

    def absorb(self, other):
        self.end = other.end
        self.last_interval = other.last_interval
        self.count += other.count
        self.cards.update(other.cards)
        for name, stats in other.metrics.items():
            if name not in self.metrics:
                self.metrics[name] = stats.copy()
                continue
            here = self.metrics[name]
            here[0] = min(here[0], stats[0])
            here[1] += stats[1]
            here[2] = max(here[2], stats[2])
            here[3] += stats[3]


def grouped(records, seconds):
    if not seconds:
        yield from records
        return
    group = None
    for row in records:
        # A missing measurement must not be interpolated, even inside a bin.
        if (group is None or row.start // seconds != group.start // seconds
                or discontinuous(group, row) or group.metrics.keys() != row.metrics.keys()
                or group.cards != row.cards):
            if group is not None:
                yield group
            group = row
        else:
            group.absorb(row)
    if group is not None:
        yield group


def raw_records(db, start, end):
    """Stream two ordered indexes without materializing the full date range."""
    samples = db.execute("""SELECT ts,interval_s,total_cores,mine_cores,others_cores,
        mem_total_gb,mem_mine_gb,mem_used_gb,disk_free_gb,load_1m,disk_valid
        FROM samples WHERE ts>=? AND ts<? ORDER BY ts""", (start, end))
    devices = iter(db.execute("""SELECT ts,uuid,card,util,mib,total,temp,watts
        FROM devices WHERE ts>=? AND ts<? ORDER BY ts,uuid""", (start, end)))
    device = next(devices, None)
    for ts, interval, cores, mine, others, mem, rss, used, disk, load, valid in samples:
        values = (cores, mine, others, round(mine + others, 2), mem, rss, used,
                  disk if valid else None, load)
        metrics = {k: [v, v, v, 1] for k, v in zip(BASE, values) if v is not None}
        cards = {}
        while device is not None and device[0] <= ts:
            if device[0] == ts:
                _, uid, index, util, mib, total, temp, watts = device
                cards[uid] = index
                for field, val in zip(GPU, (util, mib, total, temp, watts)):
                    if val is not None:
                        if field in ("gib", "capacity"):
                            val /= 1024
                        metrics[uid + "_" + field] = [val, val, val, 1]
            device = next(devices, None)
        yield Block(ts, ts, interval, interval, 1, metrics, cards)


def archived_records(db, start, end, resolution):
    for (payload,) in db.execute("""SELECT payload FROM history_blocks
            WHERE resolution=? AND ts>=? AND ts<? ORDER BY ts""", (resolution, start, end)):
        yield Block.decode(payload)


def records(db, start, end, step=0):
    """Use materialized bins only for complete intervals. Read raw edges."""
    def sample_stream():
        if step < FINE:
            yield from raw_records(db, start, end)
            return
        width = HOUR if step >= HOUR else FINE
        boundary = indexed_until(db, width)
        left = math.ceil(start / width) * width
        if width == FINE:
            left = max(left, boundary - FINE_WINDOW)
        right = min(math.floor(end / width) * width, boundary)
        if right <= left:
            yield from raw_records(db, start, end)
        else:
            yield from raw_records(db, start, left)
            yield from archived_records(db, left, right, -width)
            yield from raw_records(db, right, end)

    return heapq.merge(sample_stream(), *(archived_records(db, start, end, period)
                       for period in ARCHIVE_STEPS.values()), key=lambda b: b.start)


def indexed_until(db, width):
    row = db.execute("SELECT value FROM kv_cache WHERE key=?", ("indexed_" + str(width),)).fetchone()
    return int(row[0]) if row else 0


def index_samples(db, timestamp):
    for width in INDEXES:
        limit = int(timestamp // width) * width
        since = indexed_until(db, width)
        if timestamp < since:
            if width == HOUR or timestamp >= since - FINE_WINDOW:
                floor = int(timestamp // width) * width
                write_blocks(db, floor, floor + width, -width)
        elif limit > since:
            if width == FINE:
                since = max(since, limit - FINE_WINDOW)
                db.execute("DELETE FROM history_blocks WHERE resolution=? AND ts<?", (-width,limit-FINE_WINDOW))
            write_blocks(db, since, limit, -width)
            db.execute("INSERT OR REPLACE INTO kv_cache VALUES (?,?)", ("indexed_" + str(width),str(limit)))


def write_blocks(db, start, end, resolution):
    if resolution < 0:
        db.execute("DELETE FROM history_blocks WHERE resolution=? AND ts>=? AND ts<?", (resolution, start, end))
    # Do not aggregate across an existing permanent summary, even when a clock
    # correction leaves valid raw readings on both edges of the same time bin.
    def chunks():
        cursor = start
        if resolution > 0:
            for first, last in summary_intervals(db, start, end):
                if cursor < first:
                    yield from grouped(raw_records(db, cursor, first), resolution)
                cursor = max(cursor, math.nextafter(last, math.inf))
        if cursor < end:
            yield from grouped(raw_records(db, cursor, end), abs(resolution))
    db.executemany("INSERT INTO history_blocks VALUES (?,?,?,?)",
                   ((resolution, b.start, b.end, b.encode()) for b in chunks()))


def summary_intervals(db, start, end):
    # A summary cannot cross its own UTC bin. Bound the search on both indexes.
    return db.execute("""SELECT ts,through FROM history_blocks WHERE resolution IN (?,?)
        AND ts>=? AND ts<? AND through>=? ORDER BY ts""",
        (300, 900, start - max(ARCHIVE_STEPS.values()), end, start)).fetchall()


def isolate_overlaps(db, start, end):
    """Preserve ambiguous samples separately. Never replace a summary with a late reading."""
    moved = False
    for first, last in summary_intervals(db, start, end):
        blocks = list(raw_records(db, max(first, start), min(end, math.nextafter(last, math.inf))))
        for b in blocks:
            db.execute("INSERT INTO clock_conflicts VALUES (?,?)", (b.start, b.encode()))
            db.execute("DELETE FROM devices WHERE ts=?", (b.start,))
            db.execute("DELETE FROM samples WHERE ts=?", (b.start,))
            moved = True
    return moved


def workflow_name(value):
    # Keep the task label, not an absolute path or a command line.
    name = str(value or "").strip().replace("\n", " ")
    return (Path(name).name if name.startswith("/") else name)[:256]


def valid_start(started, ended):
    return started if started and 0 < started <= ended else None


def add_results(db, rows):
    db.executemany("""INSERT OR IGNORE INTO workflow_results
            (ended,pid,started,name,status,finished_steps,total_steps,peak_cores,peak_rss_gb,error_summary,last_seen,run_id)
            VALUES (?,?,?,?,?,?,?,?,?,?,?,?)""",
        ((row["ended"], row.get("pid") or 0, valid_start(row.get("started"), row["ended"]) or 0,
          workflow_name(row.get("name")), row.get("status") or "unknown", row.get("finished_steps"),
          row.get("total_steps"), row.get("peak_cores"), row.get("peak_rss_gb"), row.get("error_summary"),
          valid_start(row.get("last_seen"), row["ended"]),row.get("runID"))
         for row in rows if row.get("ended") is not None))


def migrate_results(db):
    for key, raw in db.execute("SELECT key,value FROM kv_cache WHERE key LIKE 'runs:%'").fetchall():
        runs = json.loads(raw)
        if "recent" in runs:
            add_results(db, runs.pop("recent"))
            db.execute("UPDATE kv_cache SET value=? WHERE key=?", (json.dumps(runs), key))


def delete_before(db, cutoff):
    # Rebuild the intersected hour so deleted samples can never reappear via its cache.
    db.execute("DELETE FROM devices WHERE ts<?", (cutoff,))
    db.execute("DELETE FROM samples WHERE ts<?", (cutoff,))
    db.execute("""DELETE FROM history_blocks WHERE ts<? AND (resolution<0 OR through<?)""", (cutoff,cutoff))
    db.execute("DELETE FROM workflow_results WHERE ended<?", (cutoff,))
    db.execute("DELETE FROM clock_conflicts WHERE ts<?", (cutoff,))
    for width in INDEXES:
        end = math.ceil(cutoff/width)*width
        if cutoff < end <= indexed_until(db, width):
            write_blocks(db, end-width, end, -width)


def plot_step(seconds, interval, pixels):
    # Raw cursor readings at short ranges, bounded bins at long ranges.
    target = max(720, min(2400, int(pixels) * 3))
    if seconds <= max(2160, target) * interval:
        return 0
    for step in (30, 60, 120, 300, 600, 900, 1800, 3600, 7200, 10800, 21600, 43200, 86400):
        if seconds <= step * target:
            if seconds >= 8*86400:
                return max(HOUR, step)
            if seconds >= 3*86400:
                return max(FINE, step)
            return step
    return math.ceil(seconds / (target * 86400)) * 86400


def chart_data(blocks, start, end, step):
    points, totals, cards, capacities = [], {}, {}, {}
    prior = None
    for b in blocks:
        cards.update(b.cards)
        pt = {"ts": (b.start + b.end) / 2, "interval": b.interval, "devices": {}}
        if prior is not None and discontinuous(prior, b):
            pt["gap"] = True
        if b.count > 1:
            pt.update(first=b.start, last=b.end, count=b.count)
        bands = {}
        for key, (mn, total, mx, n) in b.metrics.items():
            if key in ("total_cores", "mem_total_gb") or key.endswith("_capacity"):
                capacities[key] = max(mx, capacities.get(key, 0))
                continue
            if key not in PLOT and not key.endswith(("_pct", "_gib", "_temp", "_watts")):
                continue
            if key not in totals:
                totals[key] = [mn, total, mx, n]
            else:
                old = totals[key]
                old[0] = min(old[0], mn)
                old[1] += total
                old[2] = max(old[2], mx)
                old[3] += n
            if mn != mx:
                bands[key] = [mn, mx]
            if key in PLOT:
                pt[key] = total/n
        pt.setdefault("disk_free_gb", None)
        for uid, index in b.cards.items():
            metrics = {}
            for suffix in ("pct", "gib", "temp", "watts"):
                stats = b.metrics.get(uid + "_" + suffix)
                metrics[suffix] = stats[1]/stats[3] if stats else None
            pt["devices"][uid] = metrics
        if bands:
            pt["bands"] = bands
        points.append(pt)
        prior = b
    return dict(hours=(end-start)/3600, start=start, end=end, step=step, cards=cards, capacities=capacities,
                stats={k: [a,b/n,c] for k,(a,b,c,n) in totals.items()}, points=points)


class HistoryStore:
    """Per-profile samples and scan cache. Version 3 keeps UUID-indexed GPU data."""

    def __init__(self, db_path: Path, interval=60, days=7, policy="original") -> None:
        if policy not in ("original", "rolling", *ARCHIVE_STEPS) or days not in (1, 3, 7):
            raise ValueError("Invalid history policy")
        self.policy = policy
        self._last_query = None
        self._revision = 0
        self._cache_lock = threading.Lock()
        self.interval = interval
        self.retention = days * 86400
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
                    # DDL and conversion must commit together, even on a first open
                    # racing an archive request. The column name is the migration flag.
                    conn.execute("BEGIN IMMEDIATE")
                    conn.execute(
                        """
                        CREATE TABLE IF NOT EXISTS samples (
                            ts REAL PRIMARY KEY,
                            total_cores INTEGER NOT NULL,
                            mine_cores REAL NOT NULL,
                            others_cores REAL NOT NULL,
                            mem_total_gb REAL NOT NULL,
                            mem_mine_gb REAL NOT NULL,
                            mem_used_gb REAL NOT NULL,
                            disk_free_gb REAL,
                            load_1m REAL NOT NULL
                        )
                        """
                    )
                    conn.execute("DROP INDEX IF EXISTS idx_samples_ts")  # Already indexed by the primary key.
                    cols = {row[1]: row for row in conn.execute("PRAGMA table_info(samples)")}
                    if "mem_others_gb" in cols:
                        # Reconstruct the *old* total before retiring the signed residual.
                        # Clipping negative residuals would change the measured host usage.
                        conn.execute("ALTER TABLE samples RENAME COLUMN mem_others_gb TO mem_used_gb")
                        conn.execute("UPDATE samples SET mem_used_gb=round(mem_mine_gb + mem_used_gb,1)")
                    if "interval_s" not in cols:
                        conn.execute("ALTER TABLE samples ADD COLUMN interval_s INTEGER NOT NULL DEFAULT 60")
                    if "disk_valid" not in cols:
                        conn.execute("ALTER TABLE samples ADD COLUMN disk_valid INTEGER NOT NULL DEFAULT 1")
                    conn.execute("""CREATE TABLE IF NOT EXISTS devices (
                        ts REAL, uuid TEXT, card INTEGER, util REAL, mib REAL, total REAL, temp REAL, watts REAL,
                        PRIMARY KEY(ts, uuid))""")
                    if conn.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name='gpu_history'").fetchone():
                        # 2.x stored volatile slot numbers without device identities.
                        conn.execute("DROP TABLE gpu_history")
                    conn.execute(
                        """
                        CREATE TABLE IF NOT EXISTS kv_cache (
                            key TEXT PRIMARY KEY,
                            value TEXT NOT NULL
                        )
                        """
                    )
                    conn.execute("""CREATE TABLE IF NOT EXISTS history_blocks (
                         resolution INTEGER NOT NULL, ts REAL NOT NULL, through REAL NOT NULL,
                         payload BLOB NOT NULL, PRIMARY KEY(resolution,ts)) WITHOUT ROWID""")
                    conn.execute("""CREATE TABLE IF NOT EXISTS workflow_results (
                         ended REAL NOT NULL, pid INTEGER NOT NULL, started REAL NOT NULL,
                         name TEXT NOT NULL, status TEXT NOT NULL, finished_steps INTEGER,
                         total_steps INTEGER, peak_cores REAL, peak_rss_gb REAL, error_summary TEXT,
                         last_seen REAL, run_id TEXT,
                         PRIMARY KEY(ended,pid,started)) WITHOUT ROWID""")
                    columns = {r[1] for r in conn.execute("PRAGMA table_info(workflow_results)")}
                    if "last_seen" not in columns:
                        # 'ended' is the observation that found the process gone.
                        # Legacy results have no trustworthy lower bound.
                        conn.execute("ALTER TABLE workflow_results ADD COLUMN last_seen REAL")
                    if "run_id" not in columns:
                        conn.execute("ALTER TABLE workflow_results ADD COLUMN run_id TEXT")
                    conn.execute("CREATE TABLE IF NOT EXISTS clock_conflicts (ts REAL NOT NULL,payload BLOB NOT NULL)")
                    conn.execute("CREATE INDEX IF NOT EXISTS workflow_status ON workflow_results(status,ended)")
                    conn.execute("CREATE INDEX IF NOT EXISTS workflow_errors ON workflow_results(ended) WHERE error_summary IS NOT NULL")
                    if "mem_others_gb" in cols:
                        # Zero encodes unknown in this non-null key. Keep both rows on a collision.
                        conn.execute("UPDATE OR IGNORE workflow_results SET started=0 WHERE started<0 OR started>ended")
                    migrate_results(conn)
                    # A previous worker may have left a raw reading inside a summary
                    # after a failed compaction. Rebuild only the disposable indexes.
                    earliest = conn.execute("SELECT min(ts) FROM samples").fetchone()[0]
                    if earliest is not None and isolate_overlaps(conn, earliest, math.inf):
                        conn.execute("DELETE FROM history_blocks WHERE resolution < 0")
                        conn.execute("DELETE FROM kv_cache WHERE key IN ('indexed_300','indexed_3600')")
                    latest = conn.execute("SELECT MAX(ts) FROM samples").fetchone()[0]
                    self._latest_ts = latest or 0
                    if latest is not None:
                        index_samples(conn, latest)
            finally:
                conn.close()

    def save(self, payload: Any, key="disk_scan") -> None:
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

    def load(self, key="disk_scan") -> Any:
        with self._lock:
            conn = self._connect()
            try:
                row = conn.execute(
                    "SELECT value FROM kv_cache WHERE key = ?", (key,)
                ).fetchone()
                return json.loads(row[0]) if row else None
            finally:
                conn.close()

    def insert(self, snap: dict[str, Any], *, runs_key=None, active=None, finished=(), metadata=None) -> bool:
        cutoff = min(time.time(), snap["timestamp"]) - self.retention
        with self._lock:
            conn = self._connect()
            try:
                with conn:
                    conn.execute(
                        """
                        INSERT OR REPLACE INTO samples (
                            ts, total_cores, mine_cores, others_cores,
                            mem_total_gb, mem_mine_gb, mem_used_gb,
                            disk_free_gb, load_1m, interval_s, disk_valid
                        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                        """,
                        (
                            snap["timestamp"],
                            snap["cpu"]["total_cores"],
                            snap["cpu"]["mine_cores"],
                            snap["cpu"]["others_cores"],
                            snap["memory"]["total_gb"],
                            snap["memory"]["mine_gb"],
                            snap["memory"]["used_gb"],
                            snap["disk"]["free_gb"],
                            snap["load_avg"][0] if snap["load_avg"] else 0.0,
                            self.interval, int(snap["disk"].get("available", True)),
                        ),
                    )
                    conn.execute("DELETE FROM devices WHERE ts=?", (snap["timestamp"],))
                    for g in snap.get("gpus", []):
                        conn.execute("INSERT INTO devices VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
                            (snap["timestamp"], g["uuid"], g["index"],
                             g.get("util_pct"), g.get("used_mib"), g.get("total_mib"), g.get("temp_c"), g.get("watts")))
                    if finished:
                        add_results(conn, finished)
                    if runs_key:
                        conn.execute("INSERT OR REPLACE INTO kv_cache VALUES (?,?)",
                                     (runs_key, json.dumps({"active": active})))
                    if metadata:
                        conn.executemany("INSERT OR REPLACE INTO kv_cache VALUES (?,?)",
                                         ((k, json.dumps(v)) for k, v in metadata.items()))
                    ts = snap["timestamp"]
                    conflict = isolate_overlaps(conn, ts, math.nextafter(ts, math.inf))
                    index_samples(conn, ts)
                    # Keep only the recent error excerpt. It never enters CSV or long-term summaries.
                    conn.execute("UPDATE workflow_results SET error_summary=NULL WHERE error_summary IS NOT NULL AND ended<?",
                                 (cutoff,))
                    if self.policy == "rolling":
                        before = conn.total_changes
                        delete_before(conn, cutoff)
                        if conn.total_changes != before:
                            self._revision += 1
                    elif self.policy in ARCHIVE_STEPS:
                        # Finish whole hours so an archive interval is never split on a poll boundary.
                        stop = int(cutoff // HOUR) * HOUR
                        first = conn.execute("SELECT MIN(ts) FROM samples").fetchone()[0]
                        if first is not None and first < stop:
                            period = ARCHIVE_STEPS[self.policy]
                            write_blocks(conn, first, stop, period)
                            conn.execute("DELETE FROM history_blocks WHERE resolution<0 AND ts<?", (stop,))
                            conn.execute("DELETE FROM devices WHERE ts<?", (stop,))
                            conn.execute("DELETE FROM samples WHERE ts<?", (stop,))
                            self._revision += 1
                if ts <= self._latest_ts:
                    self._revision += 1
                self._latest_ts = max(self._latest_ts, ts)
                return conflict
            finally:
                conn.close()

    @property
    def revision(self):
        return self._revision

    def workflows(self, status="all", page=0, limit=20, *, query="", start=None, end=None, targets=None, runs=None):
        if status not in ("all", "completed", "failed", "interrupted", "unknown") or type(page) is not int or page < 0:
            raise ValueError("Invalid task filter")
        clauses, args = [], []
        if status != "all":
            clauses.append("status=?")
            args.append(status)
        if query.strip():
            clauses.append("instr(fold(name),?)>0")
            args.append(query.strip().casefold())
        if start is not None or end is not None:
            check_dates(start, end)
            clauses.append("ended>=? AND ended<?")
            args.extend((start, end))
        if targets:
            # A notification addresses the batch's observation times and PIDs,
            # never a name or command. Avoid a large variable-length IN list.
            clauses.append("EXISTS (SELECT 1 FROM selected WHERE t=ended AND p=pid)")
        if runs:
            clauses.append("run_id IN (SELECT id FROM notified)")
        where = (" WHERE " + " AND ".join(clauses)) if clauses else ""
        with closing(read_only(self.db_path)) as db:
            db.row_factory = sqlite3.Row
            db.create_function("fold", 1, str.casefold)
            db.execute("BEGIN")
            if targets:
                db.execute("CREATE TEMP TABLE selected(t REAL, p INTEGER, PRIMARY KEY(t,p))")
                db.executemany("INSERT OR IGNORE INTO selected VALUES (?,?)",
                               ((v["time"], v["pid"]) for v in targets))
            if runs:
                db.execute("CREATE TEMP TABLE notified(id TEXT PRIMARY KEY)")
                db.executemany("INSERT OR IGNORE INTO notified VALUES (?)", ((v,) for v in runs))
            count = db.execute("SELECT COUNT(*) FROM workflow_results"+where, args).fetchone()[0]
            page = min(page, max(0, (count-1)//limit))
            rows = db.execute("SELECT * FROM workflow_results" + where +
                              " ORDER BY ended DESC, pid DESC, started DESC LIMIT ? OFFSET ?",
                              (*args, limit, limit*page))
            return dict(status=status, page=page, limit=limit, total=count,
                        rows=[dict(row, started=valid_start(row["started"], row["ended"])) for row in rows])

    def trends(self, hours, interval, *, start=None, end=None, pixels=540, cancel=None):
        """Re-read rolling range edges, reuse completed bins and reject stale responses."""
        end = time.time() if end is None else end
        start = end - hours*3600 if start is None else start
        check_dates(start, end)
        if not isinstance(pixels, (float, int)) or not math.isfinite(pixels):
            raise ValueError("Invalid plot width")
        with self._cache_lock, closing(read_only(self.db_path)) as db:
            revision = self._revision
            db.execute("BEGIN")
            if cancel:
                db.set_progress_handler(lambda: int(cancel()), 2500)
            if end-start <= 7*86400:
                minimum = db.execute("SELECT MIN(interval_s) FROM samples WHERE ts>=? AND ts<?",
                                     (start, end)).fetchone()[0]
                interval = minimum or interval
            step = plot_step(end-start, interval, pixels)
            def fetch(a, b):
                return grouped(records(db, a, b, step), step)
            last = self._last_query
            cache_key = (step, round(end-start), self.policy, revision)
            # Only reuse whole display bins. Cover the partial bins at both ends.
            unit = step or max(1, interval)
            if (last and last[3] and cache_key == last[0] and last[1] <= start and last[2] <= end
                    and end-last[2] < (end-start)/2 and self.policy != "rolling"):
                left = math.ceil(start/unit)*unit
                # A calendar range can include hours that have not happened yet.
                # Never cache an empty stretch past the last observed sample.
                right = math.floor((last[3][-1].end-max(unit,interval*2))/unit)*unit
            else:
                left = right = 0
            if right > left:
                data = list(fetch(start, left))
                data.extend(b for b in last[3] if left <= b.start < right)
                data.extend(fetch(right, end))
            else:
                data = list(fetch(start, end))
            if cancel and cancel():
                raise InterruptedError("Superseded history query")
            self._last_query = (cache_key, start, end, data)
            return chart_data(data, start, end, step)

    def sparkline(self):
        # Overview needs three lines for six hours and no GPU/process data.
        end = time.time()
        with closing(read_only(self.db_path)) as db:
            rows = db.execute("""SELECT ts, interval_s, mine_cores + others_cores, mem_used_gb,
                                CASE WHEN disk_valid THEN disk_free_gb END FROM samples
                                WHERE ts>=? AND ts<? ORDER BY ts""", (end-21600,end))
            pts, last = [], None
            for ts, interval, cpu, mem, disk in rows:
                gap = last is not None and ts-last[0] > max(interval,last[1])*1.8+5
                pts.append(dict(ts=ts, total_used_cores=cpu, mem_used_gb=mem, disk_free_gb=disk, gap=gap))
                last = (ts, interval)
            return pts

    def invalidate(self):
        # A separate local archive worker may have committed a manual cleanup.
        self._revision += 1
        self._last_query = None

    def archive_info(self):
        with closing(read_only(self.db_path)) as db:
            db.execute("BEGIN")
            # Independent aggregates let SQLite seek each endpoint and use its fast count.
            first, last, n = db.execute("""SELECT (SELECT MIN(ts) FROM samples),
                (SELECT MAX(ts) FROM samples),(SELECT COUNT(*) FROM samples)""").fetchone()
            old, through, bins = db.execute("""SELECT MIN(ts),MAX(through),COUNT(*) FROM history_blocks
                                              WHERE resolution>0""").fetchone()
            start, finish, tasks = db.execute("""SELECT (SELECT MIN(ended) FROM workflow_results),
                (SELECT MAX(ended) FROM workflow_results),(SELECT COUNT(*) FROM workflow_results)""").fetchone()
            page_bytes = db.execute("PRAGMA page_size").fetchone()[0]
            reusable = db.execute("PRAGMA freelist_count").fetchone()[0] * page_bytes
            size = db.execute("PRAGMA page_count").fetchone()[0] * page_bytes - reusable
            conflicts = db.execute("SELECT COUNT(*) FROM clock_conflicts").fetchone()[0]
            # Previously overlapping permanent summaries cannot be disentangled
            # without their raw originals. Report them without touching either.
            overlaps = db.execute("""SELECT count(*) FROM (
                SELECT ts,max(through) OVER (ORDER BY ts ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING) AS prior
                FROM history_blocks WHERE resolution>0) WHERE ts<=prior""").fetchone()[0] if bins else 0
            return dict(first=min((x for x in (first,old,start) if x is not None), default=None),
                        last=max((x for x in (last,through,finish) if x is not None), default=None),
                        samples=n, bins=bins, tasks=tasks, size=size, conflicts=conflicts,
                        fileBytes=self.db_path.stat().st_size, reusable=reusable, overlaps=overlaps)

    def reclaim(self):
        with self._cache_lock, self._lock, closing(self._connect()) as db:
            if shutil.disk_usage(self.db_path.parent).free < self.db_path.stat().st_size * 2 + 64*1024**2:
                raise OSError("Insufficient temporary space for database maintenance")
            db.execute("VACUUM")
            db.execute("PRAGMA wal_checkpoint(PASSIVE)")

    def purge(self, cutoff):
        if not math.isfinite(cutoff) or not 0 < cutoff <= time.time():
            raise ValueError("Invalid cleanup date")
        with self._cache_lock, self._lock, closing(self._connect()) as db:
            with db:
                delete_before(db, cutoff)
            self._last_query = None
        # SQLite can reuse the freed pages on the next insert.

    def export(self, path, kind, start, end):
        check_dates(start, end)
        if kind not in ("resources","workflows") or not path.is_absolute() or path.suffix.lower() != ".csv":
            raise ValueError("Choose a CSV file")
        # Never leave a partial export at the user's destination.
        tmp = tempfile.NamedTemporaryFile(mode="w", newline="", encoding="utf-8", dir=path.parent, delete=False)
        count = 0
        try:
            with tmp, closing(read_only(self.db_path)) as db:
                db.execute("BEGIN")
                writer = csv.writer(tmp)
                if kind == "workflows":
                    writer.writerow(["observed_end_utc","pid","started_utc","task","result","finished_steps","total_steps",
                                     "peak_cpu_cores","peak_rss_gib","last_seen_utc"])
                    for ended,pid,started,name,status,*stats in db.execute("""SELECT ended,pid,started,name,status,
                        finished_steps,total_steps,peak_cores,peak_rss_gb,last_seen FROM workflow_results
                        WHERE ended>=? AND ended<? ORDER BY ended,pid,started""",(start,end)):
                        writer.writerow([iso(ended),pid,iso(started) if valid_start(started, ended) else "",
                                         csv_text(name),csv_text(status),*stats[:-1],iso(stats[-1]) if stats[-1] else ""])
                        count += 1
                else:
                    count = export_resources(db, writer, start, end)
                tmp.flush()
                os.fsync(tmp.fileno())
            os.replace(tmp.name, path)
        finally:
            Path(tmp.name).unlink(missing_ok=True)
        return count

    def changes(self, snap, interval):
        """Report the real comparison duration when the nominal sample is missing."""
        deltas, fallback = {}, {}
        with closing(read_only(self.db_path)) as db:
            for hours, margin in ((1, 600), (24, 1800)):
                target = snap["timestamp"] - hours*HOUR
                row = db.execute("""SELECT ts,disk_free_gb,interval_s FROM samples
                    WHERE disk_valid=1 AND disk_free_gb IS NOT NULL AND ts BETWEEN ? AND ?
                    ORDER BY abs(ts-?), ts DESC LIMIT 1""", (target-margin, target+margin, target)).fetchone()
                key = str(hours)
                deltas[key] = round(snap["disk"]["free_gb"] - row[1], 1) if row else None
                if row and abs(target-row[0]) > min(300, max(interval,row[2])*1.5):
                    fallback[key] = snap["timestamp"]-row[0]
        return deltas, fallback

    def count(self) -> int:
        with self._lock:
            conn = self._connect()
            try:
                return int(conn.execute("SELECT COUNT(*) FROM samples").fetchone()[0])
            finally:
                conn.close()


def export_resources(db, writer, start, end):
    """One CSV row per timestamp or summary, with stable slot names and device UUIDs."""
    slots = {r[0] for r in db.execute("SELECT DISTINCT card FROM devices WHERE ts>=? AND ts<?", (start, end))}
    summaries = False
    for period in ARCHIVE_STEPS.values():
        for block in archived_records(db, start, end, period):
            slots.update(block.cards.values())
            summaries = True
    slots = sorted(slots)
    header = ["first_utc", "last_utc", "samples", "interval_s"]
    suffixes = ("_mean", "_min", "_max", "_valid") if summaries else ("",)
    for key in BASE:
        header.extend(key.replace("_gb","_gib") + suffix for suffix in suffixes)
    for card in slots:
        header.append(f"gpu_{card}_uuid")
        for key in ("util_pct", "used_gib", "total_gib", "temp_c", "watts"):
            header.extend(f"gpu_{card}_{key}" + suffix for suffix in suffixes)
    writer.writerow(header)

    def values(stats):
        if not stats:
            return ("",) * len(suffixes)
        mn, total, mx, n = stats
        return (total/n, mn, mx, n) if summaries else (total/n,)

    count = 0
    for b in records(db, start, end):
        row = [iso(b.start), iso(b.end), b.count, b.interval if b.count == 1 else ""]
        for key in BASE:
            row.extend(values(b.metrics.get(key)))
        by_slot = {idx: uid for uid, idx in b.cards.items()}
        for slot in slots:
            uid = by_slot.get(slot, "")
            row.append(csv_text(uid))
            for key in GPU:
                row.extend(values(b.metrics.get(uid + "_" + key)))
        writer.writerow(row)
        count += 1
    return count


def check_dates(start, end):
    if (not math.isfinite(start) or not math.isfinite(end) or not 0 <= start < end < 253402300800):
        raise ValueError("Invalid history dates")


def iso(ts):
    return datetime.fromtimestamp(ts, timezone.utc).isoformat(timespec="milliseconds")


def csv_text(text):
    return "'"+text if str(text).lstrip().startswith(("=", "+", "-", "@")) else text


def migrate(source: Path, target: Path):
    """Copy a WAL-consistent snapshot, verify it, then publish it atomically."""
    if target.exists():
        return
    with tempfile.TemporaryDirectory(dir=target.parent, prefix=".migrating-") as staging:
        tmp = Path(staging) / target.name
        with closing(read_only(source)) as src, closing(sqlite3.connect(tmp)) as dst:
            src.backup(dst)
            before = dst.execute("SELECT count(*) FROM samples").fetchone()[0]
        if HistoryStore(tmp).count() != before:
            raise ValueError("History verification failed")
        with closing(sqlite3.connect(tmp)) as check:
            if (check.execute("PRAGMA journal_mode=DELETE").fetchone() != ("delete",)
                    or check.execute("PRAGMA integrity_check").fetchone() != ("ok",)):
                raise ValueError("Legacy database integrity check failed")
        # Atomic publication without replacing a database another worker already created.
        os.link(tmp, target)


def read_only(path):
    return sqlite3.connect(path.resolve().as_uri() + "?mode=ro", uri=True)

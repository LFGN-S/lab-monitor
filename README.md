# Lab Monitor 3.1.3

A read-only native macOS dashboard for Linux servers over the system OpenSSH client. The SwiftUI app owns a bundled Python worker. They exchange JSON over inherited private pipes. There is no web server, browser dashboard, local TCP port or separate background installation.

## Use

Open Lab Monitor.app. The sidebar gear and `⌘,` open the same Settings window. **Manage Servers** and connection setup open the Servers tab directly. Closing the dashboard keeps sampling active. Use the Dock or menu bar to reopen it and ⌘Q to stop.

Settings opens centered over the dashboard, adjusting at display edges to stay visible. If the dashboard is hidden or minimized, Settings uses the center of the active display's usable area. Bringing an open Settings window forward preserves its position.

- **Servers** activates the first profile. Saving another leaves monitoring on the current server. Switch with **Use Server** or the lower-left selector. Switching pauses sampling and alerts on the previous host. Remote work continues. A connection test uses a fresh session, checks any saved identity and skips directory scans. Closing settings or changing the draft cancels the test.
- **General** controls language, theme, detail zoom, landing page, launch at login and menu bar. System language selects Simplified Chinese for Chinese locales and English otherwise. Zoom shortcuts are ⌘+ or ⌘=, ⌘− and ⌘0. The Edit menu routes standard editing shortcuts to the focused field.
- **Launch at login** is optional. Enable it in General to start monitoring with just the menu bar icon after login. Choose **Open Dashboard** or open the app manually to bring up the window and Dock icon. If you usually hide the menu bar icon, it remains available until you open the dashboard. The switch reflects macOS login item status. If approval is needed, use the System Settings button. Demo mode cannot change login items.
- **Monitoring** offers 15, 30, 60, 120 or 300 second samples, manual or periodic directory scans, per-server history and notification preferences. Apply sampling changes explicitly. Notification delivery depends on macOS permission and Focus.
- **Overview** shows the last six hours, leaving gaps where readings are missing. Memory usage represents the whole host. Personal RSS is reported separately because processes can share pages. Each GPU has separate utilization and VRAM meters. Select a workflow to open its details in **Processes**. **View all** opens the full list. The sidebar badge counts active workflows.
- **Processes** keeps the workflow order stable while details are open. New samples update the figures and new jobs appear at the end. Expand a task to see its PID, directory, log timing and child processes. The default command preview shortens paths. **Full commands** shows the arguments reported by the host. Copy always uses that full text. RSS below 1 GiB is shown in MiB. Shared pages can count more than once.
- **Trends** covers 6 hours to 90 days, plus custom local calendar dates. The selected range controls what you see and has no effect on retention. Hover or drag to compare the plots at one time. The shared header shows the selected time and the sample count for averages. A refresh keeps the selected instant while it remains available. Missing data breaks the curve. GPU comparisons use device UUIDs to distinguish cards that reuse a slot.
- **GPU charts** show GPU 0 in solid blue and GPU 1 in dashed violet. Both colors match Overview. The black and gold pair compares personal and total CPU or memory.
- **Storage** reuses the local 24-hour trend. Red sections show free space below the current limit. Historical thresholds were never recorded. The personal directory table uses a separate scan time and reports each directory's share of the personal total. It lists the largest entries returned by the scan. Older cached sizes rounded to zero appear as <0.01 GiB.
- **Overview** and **Storage** compare free space with the nearest valid reading around one hour or one day ago. If the usual sampling tolerance is exceeded, the label shows the actual elapsed time. A dash means there was no usable comparison within 10 minutes of the hourly target or 30 minutes of the daily target.
- **Connection status** directs you to server settings for configuration problems or offers a retry for temporary failures. The menu bar labels the last known readings with their time and a stale indicator when the connection drops.

## Reading workflow status

The gray sidebar count includes all active workflows. An amber triangle flags workflows with errors or possible stalls. Hover over the count for a breakdown. Overview, Processes and the menu bar show how many workflows are affected. Click an amber count to open the matching workflow. Click it again in Processes to cycle through the others.

- **Running with errors** means a live workflow logged a job error. Independent jobs may still run. Parallel jobs of the same rule are distinguished by job ID. A new attempt supersedes the previous failure for that ID.
- **Possibly stalled** means the workflow is using less than 0.05 CPU cores and the log has been quiet for over 15 minutes. This can also happen while waiting for other work.
- **Workflow History** shows final outcomes separately, 20 per page. Red marks confirmed failures, green marks completion and gray indicates an unknown result. Older failures do not affect the sidebar.

The worker reads recent job events from the last 512 KiB of each live log, retaining up to 1,600 matching lines. Earlier events, short jobs between samples and processes hidden by host permissions can be missed. Incomplete log blocks may show a failed rule without a job ID.

## History and export

**Keep all samples** retains original resource samples, GPU readings and workflow outcomes indefinitely. This is the default for new profiles and existing profiles without an explicit policy. The app preserves prior choices. Short error excerpts expire separately. Local disk usage grows with sampling frequency and the number of devices.

Open **Settings → Monitoring → Manage History** to see the recorded dates, counts and estimated space in use. With multiple saved servers you can choose any profile without connecting to it. Under permanent retention, the summary count appears only if summaries exist. Cancel or press Esc to discard an unapplied change. History management is local and unavailable in demo mode.

- **Export CSV** writes resources or workflow outcomes for the inclusive dates you choose. Timestamps use UTC. Raw resource exports have one row per sample. Exports containing summaries include the observation counts, time bounds, means and extrema. Blank values indicate missing readings. Device UUIDs and workflow names can identify sensitive work. Keep exports private.
- **Summarize older data** keeps 1, 3 or 7 days of raw readings and replaces earlier complete UTC hours with permanent 5- or 15-minute summaries. Summaries split at sampling gaps or device and metric changes. Workflow outcomes are retained.
- **Auto-delete** keeps only the selected 1, 3 or 7 days of readings, summaries and outcomes. Both automatic policies require confirmation and run on subsequent successful samples for that profile. Inactive servers are untouched.
- **Delete records before** clears history before the start of the selected local day after confirmation. A summary that spans the cutoff is kept intact. SQLite can reuse freed pages without immediately shrinking its file. Changing back to permanent retention cannot restore deleted or compacted originals.

Long ranges use disposable indexes over complete intervals. The worker reads partial edges separately, combines valid counts and sums for weighted means, and preserves peaks and gaps. These indexes are excluded from archive counts and CSV output. Changing the displayed range cancels obsolete requests. Closing or minimizing the dashboard suspends chart queries while sampling continues.

## Connections

Enter a host or explicit SSH alias. The picker suggests simple literal Host entries in the user's main SSH configuration. Type other aliases directly. OpenSSH evaluates its configuration including included files and jump hosts. Use trusted configurations only. A blank port and login use SSH defaults. A private key stays in its original location. The app stores only its path. Unlock protected keys in the user's SSH agent. Password and interactive MFA prompts are not handled by the background worker.

Hosts require trusted keys. For a new host, copy the verification command from Settings, independently verify the fingerprint with the administrator in Terminal, then repeat Test Connection. A changed or revoked key stops automatic retries. Network failures back off up to 15 minutes. Manual refresh is available with ⌘R.

By default the monitored user is the SSH login. A different user is resolved via getent when available. Blank storage path uses the home volume. **Automatic** recalculates a free-space threshold from each valid volume sample, capped at 500 GiB. **Custom** keeps a fixed GiB value. Only free space triggers the alert. For large shared directories, manual scanning avoids periodic recursive du runs.

The remote host needs Bash, Linux procfs and compatible ps/coreutils. Python 3 enables per-process tick deltas. Disk probing uses timeout and df. NVIDIA GPU sampling uses timeout and nvidia-smi. GPU device visibility and driver failures can limit detection. A disk or GPU failure can leave the rest of a sample usable. No agent is installed on the remote host.

## Data and upgrades

The app stores `config.json` and `history/<profile UUID>.db` under `~/Library/Application Support/Lab Monitor`. Keep this directory private. Live monitoring can cache host details, paths and process arguments. The long-term workflow table stores task labels, times, status, progress and peak resource usage. It excludes command lines, working directories and log files. Error excerpts are excluded from exports and expire on successful sampling after the profile's short retention period (1, 3 or 7 days, default 7).

Editing connection scope saves a separate profile. Changing a credential path or display name preserves the profile. Changes in observed host, login, user or volume pause collection. Verify the destination, then choose **Save as New Server** to keep its records separate. A host key change still blocks connection.

Removing a profile lets you keep its database on disk or delete that profile's history. Kept databases are not automatically linked to new profiles. Removing the monitored profile stops sampling until you select another server.

On first launch, a single identifiable 2.x profile is imported from the original project or application support database. Migration uses SQLite backup and integrity checks and leaves the source intact. The prior desktop mount default and 500 GiB threshold are retained. CPU, memory, disk, scan cache and workflow history are copied. Legacy GPU indices have no UUID, so GPU history starts with the first new sample. A legacy database with ambiguous profile ownership is not merged automatically. Version 3.0.1 records completion when opening an already migrated 3.0.0 profile so later history removal will not trigger another import.

Version 3.1 migrates the existing 3.0 workflow cache once per database. It never silently merges other backups into a migrated profile. Before upgrading, quit the app and copy the private application support directory to a safe location. Use the matching backup if reverting to an earlier version. An older worker can still prune records it opens.

## Build and checks

Use a current macOS SDK with SwiftUI and Observation support, Xcode command line tools, librsvg, CPython 3.13 and PyInstaller 6.22.3. Build to a fresh destination, quit the old app and replace it after verifying the signature. The worker shares a signed runtime inside the app to avoid unpacking on every launch. Local builds are ad hoc signed for the build machine, with no Developer ID notarization.

```sh
python3 -m venv .venv
.venv/bin/python -m pip install pyinstaller==6.22.3
PYTHON="$PWD/.venv/bin/python" ./build.sh "$PWD/dist/Lab Monitor.app"
codesign --verify --strict --deep "dist/Lab Monitor.app"
open -n "dist/Lab Monitor.app" --args --demo
```

Demo mode uses simulated data, isolated temporary history and no SSH or notifications. The build runs the Python suite and a standalone Swift test executable in a temporary directory. Tests cover migration, saved identities, cancellation, malformed messages, EOF, profile changes, SSH alias parsing, retry timing, sampling, GPU identities, retention and workflow tracking.

### 3.1.3 verification

All 37 Python tests and the Swift checks passed. They cover concurrent jobs under a shared rule, retry and completion, truncated log blocks, warning counts, navigation order, sub-MiB readings and commands longer than 2,000 characters. Replaying two read-only log excerpts distinguished independent running and failed rules in one workflow and separate jobs of the same rule in another.

Native offscreen checks used synthetic data in English and Chinese, light and dark appearances, narrow and wide windows, and zero to 13 active workflows. They covered the healthy, mixed, stalled and all-warning states, repeated jumps, navigation from Overview, command previews and the full command layout. The installed app showed the active total separately from the affected count. Selecting the warning opened the correct workflow. Both the app and the extracted ZIP passed strict signature verification. The packaged worker returned simulated workflows, history and dual-GPU trends. After restart the existing settings, raw samples, GPU rows and workflow outcomes matched the pre-upgrade checks. SQLite integrity and fresh dual-GPU sampling were verified.

### 3.1.2 verification

All 34 Python tests and the native Swift checks passed. They cover small directory sizes, disk scale bounds, missing VRAM readings, policy round trips and the separate Storage and Trends time selections. Native previews used simulated data in English and Chinese, both appearances and multiple window widths. Checks included the busy scan button, a six-digit disk scale, a five-digit hover count, short sparklines, stale readings, small and large process tables, retention labels and reversed dates. An isolated AppKit menu matched cut, paste, undo, redo and both zoom-in shortcuts without accessing the user's clipboard.

The same optimized offscreen harness replayed 66 cursor moves after four warm-ups per run at 986 × 756 points. Each row reports the two run medians in milliseconds per version, rounded to one decimal. The order was 3.1.1, 3.1.2, 3.1.2, 3.1.1. No cursor move redrew the static curves.

| Synthetic series | 3.1.1 | 3.1.2 |
| --- | --- | --- |
| 24 hours, English, light | 2.9 / 3.9 | 3.1 / 3.2 |
| 24 hours, Chinese, dark | 3.5 / 3.2 | 3.2 / 3.3 |
| 7 days, English, light | 3.4 / 5.5 | 5.3 / 5.6 |
| 7 days, Chinese, dark | 7.3 / 5.9 | 6.1 / 5.0 |

The seven-day light runs were slower on average in 3.1.2. Run times varied in both versions. These measurements include layout, drawing and layer submission, excluding physical display latency.

The installed app and extracted ZIP passed strict signature checks. The packaged worker returned dual-GPU and disk history across range changes in demo mode. After relaunch, the live Storage page was online and Manage History still showed Keep all samples. The configuration matched byte for byte, the pre-upgrade sample and device rows matched, SQLite integrity checks passed and new readings arrived for both GPUs.

### 3.1.1 verification

All 33 Python tests and the Swift checks passed. Offscreen native window tests used English and Chinese, light and dark appearance and narrow and wide layouts. With 13 synthetic workflows, opening the ninth row showed its expanded details. Reversing the reported order and removing two earlier jobs left the selected card in place. Scrolling away and refreshing preserved the new reading position. Other checks covered PID reuse, zero-padded dates, archive controls and storage warnings.

In optimized 24-hour trend replays, the median cursor update took 1.7 ms in the English light view and 2.8 ms in the Chinese dark view. Each run timed 66 moves after four warm-ups at 986 × 756 points. Cursor movement caused no static curve redraws. A one-sample shift kept the selected timestamp, and a data gap cleared the readout. These are offscreen measurements using synthetic samples.

The installed app and extracted archive passed strict signature verification. After the local update the saved configuration matched byte for byte, the earliest sample remained intact, SQLite passed its integrity check and fresh resource and dual-GPU data arrived.

### 3.1.0 verification

All 33 Python tests and the native Swift checks passed. The signed worker was exercised offline with rapid range changes, date selection, filters, paging and CSV export. An interrupted compaction rolled back without losing raw data. An upgrade on a local installation preserved the configuration byte for byte. SQLite integrity checks and row comparisons against the available backups passed. Fresh CPU, disk and dual-GPU readings and workflow outcomes arrived after relaunch.

Two runs in opposite order replayed the same time windows in optimized native views at 986 × 776 points. The table reports the range of the two median update times. Each run timed 66 different cursor positions after four warm-ups, through layout, display and layer submission. These are offscreen interaction timings. Actual display latency depends on hardware and load.

| Range | 3.0.4 | 3.1.0 |
| --- | ---: | ---: |
| 24 hours | 201–314 ms | 1.7–2.7 ms |
| 7 days | 237–311 ms | 1.5–10.3 ms |

The five cursor overlays updated without redrawing the static curves. A synthetic dual-GPU test with 518,400 readings at 15-second intervals took about 67 ms for a 30-day query and 132 ms for a 90-day query including JSON encoding, with indexes built. Full-range averages and extrema agreed with direct SQL on this database and a separate year of one-minute samples.

Native visual checks covered English and Chinese, light and dark appearance, narrow layouts, two- and three-digit process badges, archive controls and disk comparisons during sampling gaps. The installed dashboard loaded both 24-hour and 30-day views. A simulated login event opened only the menu item, and a normal launch opened the dashboard. The extracted distribution passed strict signature verification.

### Earlier verification

For 3.0.1 all 24 Python tests and the Swift checks passed. The signed worker passed read-only connection and sampling checks on a dual-GPU Linux host. The upgrade preserved existing settings and history, cleared the migration flag and recorded fresh CPU and GPU samples. SQLite quick_check returned ok. Native visual checks used English and Chinese, light and dark settings, a simulated identity conflict and an eight-GPU overview and menu. Multi-host failure cases used fixtures.

For 3.0.2 native window measurements confirmed matching centers after moving and resizing the dashboard, on-screen placement near the display edge, and centered fallback with a hidden dashboard. The initial frame stayed stable after layout. Refocusing Settings preserved its manually adjusted position.

For 3.0.3 all 24 Python tests and native checks passed. Window captures reproduced the old focus ring and verified that mouse selection clears it while Tab navigation retains a visible focus cue. Light and dark views, English and Chinese settings, and wide and narrow workflow and trend layouts were inspected. Login item registration, removal and approval prompts were tested with a simulated service. No real login item was changed and no login cycle was performed.

For 3.0.4, a simulated macOS login launch event started the signed app with no dashboard or Dock icon. Live sampling continued with the existing configuration. Demo checks covered the menu icon, opening the dashboard, restoring a hidden menu preference, reopening the running app and a normal manual launch. No logout or restart of macOS was performed.

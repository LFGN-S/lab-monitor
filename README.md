# Lab Monitor 3.2.0

Lab Monitor is a read-only macOS app for following computational work on a shared Linux server. Check capacity, identify visible processes, follow your Snakemake workflows and investigate alerts from the same sample. The app monitors one selected server at a time and leaves remote jobs under the owner's control.

## Product scope and navigation

Five destinations share the same sample. Use ⌘1 through ⌘5 to switch pages while the dashboard is active. Device cards and user rows open a filtered view of the same process list.

| Page | Question | Responsibility |
| --- | --- | --- |
| Overview | Is there capacity, and what needs attention? | Host resources, device readings, freshness and clickable alert counts. Process names, PIDs, commands and individual workflow rows belong in Tasks. |
| Tasks | What is running, and what happened to my workflows? | Live processes for the monitored user or the visible host, grouped Snakemake runs and searchable local workflow history. |
| Trends | When did resource use change? | Synchronized time ranges, per-device comparisons, sample gaps and summary ranges. |
| Users | Who is using the server? | Per-user CPU, RSS, visible process counts and attributable GPU memory, with links to Tasks. |
| Storage | Which volume or directory needs attention? | Shared volume capacity, changes and alert threshold, plus a separately timed personal directory scan with coverage status. |

### Design goals and operating limits

1. Keep live readings useful during local history failures. Protect previous observations from truncated logs, time changes, overlapping summaries and stale date caches. Display the evidence for progress, outcomes and completion times.
2. Use one process inventory per successful sample. Search and sort before paging. Count a process once even when it uses several cards. Keep workflow counts separate from process counts. Show device utilization independently of the memory attributed to each visible compute process.
3. Route resource cards, workflow alerts and notifications to the relevant view. Offer optional early rule-error warnings, recovery after sleep or network changes, and on-demand detail for longer trends.

Visibility depends on the SSH account, operating system permissions and driver reporting. A process that starts and ends between samples can be missed. Lab Monitor does not install a continuous job recorder or infer outcomes for unseen jobs. Only the monitored user's Snakemake runs have workflow history. General process details are for live inspection.

## How the app works

The native SwiftUI dashboard runs a bundled Python worker over private pipes. No service listens on a local port. No installation is needed on the server.

| Component | Responsibility |
| --- | --- |
| `native/AppMain.swift` | Windows, keyboard shortcuts, menu bar, wake and network events, local notification delivery and routing. |
| `native/MonitorStore.swift` | Owns the selected profile, worker session, foreground queries, chart cache, freshness and diagnostics. A new session rejects messages from a retired worker. |
| `native/Models.swift` | Shared message types, display units, workflow identity, selection and notification batches. |
| `server.py` | Uses system OpenSSH to sample the host, validate identity, correlate process trees and GPU reports, classify workflows, and serve pages from memory. |
| `history.py` | Maintains each profile's SQLite database, migration, time-series indexes, local result queries, retention and CSV export. |
| `native/*View.swift` and `native/Components.swift` | Render the five destinations, settings and shared controls. A view change requests different local data without starting another SSH session. |

### Reading a sample

The worker collects host counters, volume readings, GPU devices and compute processes, a process table and recent workflow log events. Host CPU comes from changes in kernel counters. Per-process CPU uses tick deltas when identity and timing are consistent, falling back to the process average reported by `ps`. Host memory used and personal RSS are independent. Shared memory can appear in several RSS readings.

The worker associates each visible process with its user and, where possible, the monitored user's outermost Snakemake ancestor. A run identifier survives refreshes and restarts through the active-run cache. A changed boot ID or kernel start tick separates reused PIDs. An unavailable duration is shown as a dash. Driver-reported PIDs missing from the process table keep their GPU readings with unknown ownership. GPU UUIDs distinguish physical cards even when a slot is reused. Card utilization belongs to the device. User attribution is limited to memory reported for visible compute PIDs.

The current inventory stays in worker memory. Live process queries use their own request identifiers and can pin one additional sample for inspection. Chart and workflow history queries share a separate coalescing reader. Hiding or minimizing the dashboard releases process pages and suspends range queries while sampling continues. A completed custom date range is queried again after its upper boundary passes. Changes to archived history invalidate cached plots.

### Failure handling

The app distinguishes connection failures, missing metrics and a failure to save history. A failed SSH sample keeps the last known values with a stale timestamp. Missing disk or GPU data can leave the rest of a sample usable. A failed history write after identity verification keeps live readings and alerts available. The worker retries pending workflow outcomes in memory on the next sample. Resource gaps stay visible. Quitting or switching profiles before recovery can lose unsaved outcomes. If the worker cannot open the local database at startup, it pauses until the saved identity can be checked.

A successful write commits the resource sample, GPU rows, active workflow cache, pending results, observed server identity and disk alert state together. The worker stores an ambiguous reading that overlaps an existing permanent summary separately. Those readings are counted in Manage History and excluded from ordinary charts and CSV to avoid double counting or overwriting an existing summary. Time-based deletion also applies to these readings.

[Build the app](#build-and-checks) and launch with `--demo` to explore it without a server. To monitor your own machine, [set up a connection](#connections). Use simulated data when sharing screenshots or reporting issues. Keep server names, SSH settings, commands, logs and history exports private.

## Use

Open Lab Monitor.app. The sidebar gear and `⌘,` open the same Settings window. **Manage Servers** and connection setup open the Servers tab directly. Closing the dashboard keeps sampling active. Use the Dock or menu bar to reopen it and ⌘Q to stop.

Settings opens centered over the dashboard, adjusting at display edges to stay visible. If the dashboard is hidden or minimized, Settings uses the center of the active display's usable area. Bringing an open Settings window forward preserves its position.

- **Servers** activates the first profile. Saving another leaves monitoring on the current server. Switch with **Use Server** or the lower-left selector. The menu bar also offers server switching when multiple profiles exist. Editing a display name keeps the current session and plots. Switching pauses sampling and alerts on the previous host. Remote work continues. A connection test uses a fresh session, checks any saved identity and skips directory scans. Closing settings or changing the draft cancels the test.
- **General** controls language, theme, detail zoom, landing page, launch at login and menu bar. System language selects Simplified Chinese for Chinese locales and English otherwise. Zoom shortcuts are ⌘+ or ⌘=, ⌘− and ⌘0. The Edit menu routes standard editing shortcuts to the focused field. The menu bar can include the CPU percentage. The icon signals connection loss or outstanding alerts, with shortcuts to refresh and review issues.
- **Launch at login** is optional. Enable it in General to start monitoring with just the menu bar icon after login. Choose **Open Dashboard** or open the app manually to bring up the window and Dock icon. If you usually hide the menu bar icon, it remains available until you open the dashboard. The switch reflects macOS login item status. If approval is needed, use the System Settings button. Demo mode cannot change login items.
- **Monitoring** offers 15, 30, 60, 120 or 300 second samples, manual or periodic directory scans, per-server history and notification preferences. Apply sampling changes explicitly. Completions for the active server are grouped by the minute in which they arrive. One result keeps its task name. Several results share a count. Failures and other alerts are sent immediately. Delivery depends on macOS permission and Focus.
- **Overview** shows six-hour resource curves with gaps for missed readings. Each GPU has separate utilization and VRAM meters. Select the CPU or memory card to sort all visible processes by cores or RSS. Select a GPU to see its visible compute processes across users, or the volume to open Storage. Alert counts open the matching workflow or volume. The sidebar badge counts active workflows.
- **Tasks → Live processes** starts with the monitored user. Choose **All visible**, another user, a GPU or all GPUs. Search by PID, short process name or user. Results include waiting and low-CPU processes. A page holds up to 100 rows. Inspecting a row holds that snapshot while the details are open. Paging keeps the snapshot even if you return to the first page. Use **Resume live** to see the newest readings. Opening a GPU from Overview sorts by memory on that card. Expand a row to see additional devices. Only the monitored user's rows expose full arguments.
- **Back to Overview**, **Back to Users** and **Back to Snakemake** return from a linked process list. The app restores the previous process filters and remembers the user table's search and sort within the current server session. Leaving the list releases the held sample.
- **Tasks → Snakemake** keeps workflow order stable while details are open. Expand a workflow to copy its directory or log path, inspect up to five children and see the total child count. **Related processes** opens the full process group including the parent. Command previews shorten paths. Copy uses the full command. RSS below 1 GiB is shown in MiB.
- **Tasks → Workflow history** searches workflow names and filters by status and the local date the outcome was observed. Notification filters can be cleared to return to the full list.
- **Users** summarizes CPU, RSS, attributable VRAM and active versus visible process counts. A user with visible GPU activity remains in the summary even at low CPU and RSS. Select a user to see their processes. The live inventory also includes users below the summary thresholds.
- **Trends** covers 6 hours to 90 days, plus custom local calendar dates. The selected range controls what you see and has no effect on retention. Hover or drag to compare the plots at one time. The shared header shows the selected time or interval and sample count. A bracketed range beside a mean gives the minimum and maximum in that interval. Expand the sensor section for one-minute load, GPU temperature and power. A refresh keeps the selected instant while it remains available. Missing data breaks the curve. GPU comparisons use device UUIDs to distinguish cards that reuse a slot.
- **GPU charts** show GPU 0 in solid blue and GPU 1 in dashed violet. Both colors match Overview. With more than two devices, choose either comparison slot independently. The black and gold pair compares personal and total CPU or memory.
- **Storage** reuses the local 24-hour trend. Red sections show free space below the current limit. Historical thresholds were never recorded. The personal directory table uses a separate scan time and reports each directory's share of the personal total. It lists the largest entries returned by the scan. Older cached sizes rounded to zero appear as <0.01 GiB. A partial scan shows the available entries without a total or percentages. The last complete scan stays cached. Failed or truncated scans cannot replace it.
- **Overview** and **Storage** compare free space with the nearest valid reading around one hour or one day ago. If the usual sampling tolerance is exceeded, the label shows the actual elapsed time. A dash means there was no usable comparison within 10 minutes of the hourly target or 30 minutes of the daily target.
- **Connection status** directs you to server settings for configuration problems or offers a retry for temporary failures. Opening the menu shows the latest readings. The app keeps the menu in place while sampling, updates its tooltip, and labels stale readings with their time when the connection drops.

## Reading workflow status

The gray sidebar count includes all active workflows. An amber triangle flags workflows with errors or possible stalls. Hover over the count for a breakdown. Overview, Tasks and the menu bar show how many workflows are affected. Click an amber count to open the matching workflow. Click it again in Snakemake to cycle through the others.

- **Running with errors** means a live workflow logged a job error. Independent jobs may still run. Parallel jobs of the same rule are distinguished by job ID. A new attempt supersedes the previous failure for that ID.
- **Possibly stalled** means the workflow is using less than 0.05 CPU cores and the log has been quiet for over 15 minutes. This can also happen while waiting for other work. Linked GPUs are shown for context. An allocation alone cannot establish progress.
- **Workflow History** shows final outcomes separately, 20 per page. Red marks confirmed failures, green marks completion and gray indicates an unknown result. Explicit workflow-level interruption messages are labeled separately. Older failures do not affect the sidebar.

The worker uses process start ticks and server uptime to check elapsed time. When those ticks are unavailable, it accepts plausible process ages from ps. An unverifiable duration appears as a dash. Unknown start times are blank in the workflow CSV.

The worker reads recent job events from the last 512 KiB of each live log, retaining up to 1,600 matching lines. Earlier events, short jobs between samples and processes hidden by host permissions can be missed. Incomplete log blocks may show a failed rule without a job ID. If progress falls outside the visible log tail, the most recent confirmed observation is labeled **Last seen**. A known total with no confirmed progress displays an unknown numerator. Checkpoints and Python launch flags such as `-u` are recognized.

**Settings → Monitoring → First error while running** is optional. A workflow that reports an error but continues to run can alert once before its final outcome. Failures and explicit interruptions use the failure preference. Clicking a notice opens the relevant workflow, matching history results or volume. Completions received in the same minute open together. Notices from another profile identify their source and leave the selected server unchanged.

## History and export

**Keep all samples** retains original resource samples, GPU readings and workflow outcomes indefinitely. This is the default for new profiles and existing profiles without an explicit policy. The app preserves prior choices. Short error excerpts expire separately. Local disk usage grows with sampling frequency and the number of devices.

Open **Settings → Monitoring → Manage History** to see the recorded dates, counts and estimated space in use. With multiple saved servers you can choose any profile without connecting to it. Under permanent retention, the summary count appears only if summaries exist. Cancel or press Esc to discard an unapplied change. History management is local and unavailable in demo mode.

- **Export CSV** writes resources or workflow outcomes for the inclusive dates you choose. Timestamps use UTC. Raw resource exports have one row per sample. Exports containing summaries include the observation counts, time bounds, means and extrema. Blank values indicate missing readings. Device UUIDs and workflow names can identify sensitive work. Keep exports private. Workflow CSV uses `observed_end_utc` for the first sample that found a run absent, replacing the former `ended_utc` heading. The new `last_seen_utc` column records the last sample that saw the run alive. These bound the end time. Older rows and uncertain times leave the unavailable fields blank.
- **Summarize older data** keeps 1, 3 or 7 days of raw readings and replaces earlier complete UTC hours with permanent 5- or 15-minute summaries. Summaries split at sampling gaps or device and metric changes. Workflow outcomes are retained.
- **Auto-delete** keeps only the selected 1, 3 or 7 days of readings, summaries and outcomes. Both automatic policies require confirmation and run on subsequent successful samples for that profile. Inactive servers are untouched.
- **Delete records before** clears history before the start of the selected local day after confirmation. A summary that spans the cutoff is kept intact. SQLite can reuse freed pages without immediately shrinking its file. Changing back to permanent retention cannot restore deleted or compacted originals. **Reclaim Space** is optional when reusable pages exist. It rewrites the local database after confirmation and requires temporary free space. The main file, its reusable pages and the estimated space in use are reported separately.

Long ranges use disposable indexes over complete intervals. The worker reads partial edges separately, combines valid counts and sums for weighted means, and preserves peaks and gaps. These indexes are excluded from archive counts and CSV output. Changing the displayed range cancels obsolete requests. Closing or minimizing the dashboard suspends chart queries while sampling continues.

## Connections

Enter a host or explicit SSH alias. The picker suggests simple literal Host entries in the user's main SSH configuration. Type other aliases directly. OpenSSH evaluates its configuration including included files and jump hosts. Use trusted configurations only. A blank port and login use SSH defaults. A private key stays in its original location. The app stores only its path. Unlock protected keys in the user's SSH agent. Password and interactive MFA prompts are not handled by the background worker.

Hosts require trusted keys. For a new host, copy the verification command from Settings, independently verify the fingerprint with the administrator in Terminal, then repeat Test Connection. A changed or revoked key stops automatic retries. Network failures back off up to 15 minutes. Manual refresh is available with ⌘R. Wake and network recovery signals are coalesced and respect a paused identity or authentication check. After repeated transport failures a fresh connection is tried before the app retires its private master, once any scan using it has finished.

By default the monitored user is the SSH login. A different user is resolved via getent when available. Blank storage path uses the home volume. **Automatic** recalculates a free-space threshold from each valid volume sample, capped at 500 GiB. **Custom** keeps a fixed GiB value. Only free space triggers the alert. For large shared directories, manual scanning avoids periodic recursive du runs.

The remote host needs Bash, Linux procfs and compatible ps/coreutils. Personal scans use GNU-compatible NUL-delimited du, sort and sed. Python 3 enables per-process tick deltas. Disk probing uses timeout and df. NVIDIA GPU sampling uses timeout and nvidia-smi. GPU device visibility and driver failures can limit detection. A disk or GPU failure can leave the rest of a sample usable. No agent is installed on the remote host.

## Data and upgrades

The app stores `config.json` and `history/<profile UUID>.db` under `~/Library/Application Support/Lab Monitor`. Keep this directory private. Live monitoring can cache host details, paths and process arguments. The long-term workflow table stores task labels, times, status, progress and peak resource usage. It excludes command lines, working directories and log files. Error excerpts are excluded from exports and expire on successful sampling after the profile's short retention period (1, 3 or 7 days, default 7).

Version 3.2 keeps existing profile IDs, sampling intervals and retention policies. The prior `workflows` navigation key still opens Tasks. The workflow table gains optional last-seen times and opaque run identifiers for notification lookup. Existing result timestamps retain their original observation meaning. The migration runs transactionally and can be reopened safely.

To roll back, quit Lab Monitor and keep the current support directory in a separate safe location. Restore the prior app together with its matching pre-upgrade configuration and history directory. Restoring a backup alone cannot bring back samples collected after that backup.

Version 3.1.4 stores host memory used and the sum of personal RSS independently. Resource exports retain `mem_used_gib` and `mem_mine_gib` and retire `mem_others_gib`, including its summary columns. Shared memory can make summed RSS exceed host usage. The first open of each earlier database reconstructs the original host readings from the signed differences in a single transaction. It keeps summaries, samples and task outcomes. Invalid historical start times become unknown. Restore a matching database backup if reverting to an older app.

Local diagnostic files under `Diagnostics/` in the application support folder contain UTC timestamps and predefined event codes. They cover sample failures and recovery, worker failures, scan errors and database errors. Normal samples, raw stderr, host names, paths, credentials and commands are excluded. The app rotates logs on worker startup and on activity across UTC days, retaining up to seven daily files of 256 KiB each.

Editing connection scope saves a separate profile. Changing a credential path or display name preserves the profile. Changes in observed host, login, user or volume pause collection. Verify the destination, then choose **Save as New Server** to keep its records separate. A host key change still blocks connection.

Removing a profile lets you keep its database on disk or delete that profile's history. Kept databases are not automatically linked to new profiles. Removing the monitored profile stops sampling until you select another server.

On first launch, a single identifiable 2.x profile is imported from the original project or application support database. Migration uses SQLite backup and integrity checks and leaves the source intact. The prior desktop mount default and 500 GiB threshold are retained. CPU, memory, disk, scan cache and workflow history are copied. Legacy GPU indices have no UUID, so GPU history starts with the first new sample. A legacy database with ambiguous profile ownership is not merged automatically. Version 3.0.1 records completion when opening an already migrated 3.0.0 profile so later history removal will not trigger another import.

Version 3.1 migrates the existing 3.0 workflow cache once per database. It never silently merges other backups into a migrated profile. Before upgrading, quit the app and copy the private application support directory to a safe location. Use the matching backup if reverting to an earlier version. An older worker can still prune records it opens.

## Build and checks

The Swift deployment target and bundle minimum are both macOS 14.0. Build on the intended architecture. Use a current macOS SDK with SwiftUI and Observation support, Xcode command line tools, librsvg, CPython 3.13 and PyInstaller 6.22.3. Build to a fresh destination, quit the old app and replace it after verifying the signature. The worker shares a signed runtime inside the app to avoid unpacking on every launch. Local builds are ad hoc signed for the build machine, with no Developer ID notarization.

```sh
python3 -m venv .venv
.venv/bin/python -m pip install pyinstaller==6.22.3
PYTHON="$PWD/.venv/bin/python" ./build.sh "$PWD/dist/Lab Monitor.app"
codesign --verify --strict --deep "dist/Lab Monitor.app"
open -n "dist/Lab Monitor.app" --args --demo
```

Demo mode uses simulated data, isolated temporary history and no SSH or notifications. The build runs the Python suite and a standalone Swift test executable in a temporary directory. Tests cover migration, saved identities, cancellation, malformed messages, EOF, profile changes, SSH alias parsing, retry timing, sampling, GPU identities, retention and workflow tracking.

### 3.2.0 verification

The release passed all 44 Python tests and the native Swift checks. Additional checks used disposable databases and simulated telemetry.

| Area | Checks and results |
| --- | --- |
| Data preservation | Reopened an upgraded 3.1.4 database copy twice. SQLite integrity checks passed. Configuration bytes and all original columns in samples, devices, workflow results, history blocks and cached values matched. Both CSV exports had the expected record counts. All six preset trend ranges agreed with direct SQL queries for sample counts, means and extrema. |
| Reliability | Simulated long logs, local write failures, a backward clock change and a custom date range that closed while hidden. Confirmed that earlier progress survived truncation, storage failures stayed separate from connectivity, archived data survived overlap and the closed range refreshed on reopening. |
| Navigation | Confirmed that moving forward and back through process pages while new samples arrived kept a single snapshot. Resuming switched to current data. Resource, user and related-process links restored the prior filters on return. |
| Interface | Inspected native SwiftUI views offscreen in Chinese and English, with light and dark appearances, narrow windows and zoom. Checked multiple GPUs, incomplete directory scans, stale readings, validation errors and chart readouts. Simulated notification grouping, deduplication and navigation without delivering system alerts. |
| Installed app | On Apple silicon running macOS 27.3.1, verified the extracted bundle's signature and minimum OS metadata. Read-only sampling confirmed that the paged inventory contained unique PIDs, per-GPU counts matched and other users' arguments stayed hidden. After replacement, the app preserved existing records and continued sampling on schedule. |

The deployment target is macOS 14.0. Startup on macOS 14, real sleep and network transitions, system notification delivery and energy savings were not measured. Earlier testing on macOS 27.3 found AppKit geometry warnings in the system sharing indicator during window sharing.

Earlier release measurements remain in the tagged READMEs. Use `git show v3.1.4:README.md` for the previous test history and trend benchmarks.

## License

Lab Monitor is available under the [MIT License](LICENSE).

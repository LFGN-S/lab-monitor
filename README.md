# Lab Monitor 3.4.0

Lab Monitor is a read-only macOS app for following computational work on a shared Linux server. Check available capacity, follow your own tasks and see how users share CPU, memory and GPUs. The app monitors one selected server at a time and leaves remote jobs under the owner's control.

## Product scope and navigation

Five destinations share the same sample. Use ⌘1 through ⌘5 to switch pages while the dashboard is active. Tasks follows the monitored account. Users groups shared resource use by account and program.

| Page | Question | Responsibility |
| --- | --- | --- |
| Overview | Is there capacity, and what needs attention? | CPU and memory in use, free volume space, your active work, GPU readings and owners. |
| Tasks | What am I running, and what happened to my workflows? | Snakemake runs with their processes, other personal processes and searchable local workflow history. |
| Trends | When did compute demand change? | CPU, memory, load and GPU charts with a synchronized cursor and per-device comparisons. |
| Users | Who is using the server? | Per-user CPU, RSS and attributable GPU memory. Expand a user to see active programs and process counts in place. |
| Storage | Which volume or directory needs attention? | Shared volume capacity, free space history, alert threshold and a separately timed personal directory scan. |

### Design goals and operating limits

1. Keep live readings useful during local history failures. Protect previous observations from truncated logs, time changes, overlapping summaries and stale date caches. Display the evidence for progress, outcomes and completion times.
2. Use one process inventory per successful sample. Group every known workflow member before choosing the short preview. Count a process once even when it uses several cards. Keep workflow counts separate from process counts. Show device utilization independently of the memory attributed to each visible compute process.
3. Open the relevant task, history result or storage page directly from an alert. Offer optional early rule-error warnings, recovery after sleep or network changes, and on-demand detail for longer trends.

Visibility depends on the SSH account, operating system permissions and driver reporting. A process that starts and ends between samples can be missed. Lab Monitor does not install a continuous job recorder or infer outcomes for unseen jobs. Only the monitored user's Snakemake runs have workflow history. General process details are for live inspection.

## How the app works

The native SwiftUI dashboard runs a bundled Python worker over private pipes. No service listens on a local port. No installation is needed on the server.

| Component | Responsibility |
| --- | --- |
| `native/AppMain.swift` | Windows, keyboard shortcuts, menu bar, wake and network events, local notification delivery and routing. |
| `native/MonitorStore.swift` | Owns the selected profile, worker session, foreground queries, chart cache, freshness and diagnostics. A new session rejects messages from a retired worker. |
| `native/Models.swift` | Shared message types, display units, workflow identity, selection and notification batches. |
| `server.py` | Uses system OpenSSH to sample the host, validate identity, correlate process trees and GPU reports, classify workflows, and serve personal process details from memory. |
| `history.py` | Maintains each profile's SQLite database, migration, time-series indexes, local result queries, retention and CSV export. |
| `native/*View.swift` and `native/Components.swift` | Render the five destinations, settings and shared controls. A view change requests different local data without starting another SSH session. |

### Reading a sample

The worker collects host counters, volume readings, GPU devices and compute processes, a process table and recent workflow log events. Host CPU comes from changes in kernel counters. Per-process CPU uses tick deltas when identity and timing are consistent, falling back to the process average reported by `ps`. When the visible process sum exceeds the busy core count, a single proportional factor reduces the CPU attributed to processes, workflows and users. The first host reading uses a process estimate capped at the host capacity. Unattributed busy time stays outside personal usage. The stall check uses process activity before this adjustment. Display rounding and hidden low-usage processes can account for small differences between sums. Host memory used and personal RSS are independent. Shared memory can appear in several RSS readings.

The worker associates each visible process with its user and, where possible, the monitored user's outermost Snakemake ancestor. A run identifier survives refreshes and restarts through the active-run cache. A changed boot ID or kernel start tick separates reused PIDs. An unavailable duration is shown as a dash. Driver-reported PIDs missing from the process table keep their GPU readings with unknown ownership. GPU UUIDs distinguish physical cards even when a slot is reused. Card utilization belongs to the device. User attribution is limited to memory reported for visible compute PIDs.

The worker builds GPU owners, program summaries and the personal preview from one inventory. It keeps the monitored account's process list in memory. Only the visible Current tab requests the list with full commands. Request and sample IDs tie replies to the correct sample. Hiding or minimizing the dashboard releases personal process details and suspends range queries while sampling continues. Chart and workflow history queries share a coalescing reader. A completed custom date range is queried again after its upper boundary passes. Changes to archived history invalidate cached plots.

### Failure handling

The app distinguishes connection failures, missing metrics and a failure to save history. A failed SSH sample keeps the last known values with a stale timestamp. Missing disk or GPU data can leave the rest of a sample usable. A failed history write after identity verification keeps live readings and alerts available. The worker retries pending workflow outcomes in memory on the next sample. Resource gaps stay visible. Quitting or switching profiles before recovery can lose unsaved outcomes. If the worker cannot open the local database at startup, it pauses until the saved identity can be checked.

A successful write commits the resource sample, GPU rows, active workflow cache, pending results, observed server identity and disk alert state together. The worker stores an ambiguous reading that overlaps an existing permanent summary separately. Those readings are counted in Manage History and excluded from ordinary charts and CSV to avoid double counting or overwriting an existing summary. Time-based deletion also applies to these readings.

[Build the app](#build-and-checks) and launch with `--demo` to explore it without a server. To monitor your own machine, [set up a connection](#connections). Use simulated data when sharing screenshots or reporting issues. Keep server names, SSH settings, commands, logs and history exports private.

## Use

Open Lab Monitor.app. A new dashboard starts at up to 1260 × 780 points and restores your saved window frame on subsequent launches. The sidebar defaults to 224 points. Drag the divider to resize it. The sidebar gear and `⌘,` open the same Settings window. **Manage Servers** and connection setup open the Servers tab directly. Closing the dashboard keeps sampling active. Use the Dock or menu bar to reopen it and ⌘Q to stop.

Settings opens centered over the dashboard, adjusting at display edges to stay visible. If the dashboard is hidden or minimized, Settings uses the center of the active display's usable area. Bringing an open Settings window forward preserves its position.

- **Servers** activates the first profile. Saving another leaves monitoring on the current server. Switch with **Use Server** or the lower-left selector. The menu bar also offers server switching when multiple profiles exist. Editing a display name keeps the current session and plots. Switching pauses sampling and alerts on the previous host. Remote work continues. A connection test uses a fresh session, checks any saved identity and skips directory scans. Closing settings or changing the draft cancels the test.
- **General** controls language, theme, detail zoom, landing page, launch at login and menu bar. System language selects Simplified Chinese for Chinese locales and English otherwise. Zoom shortcuts are ⌘+ or ⌘=, ⌘− and ⌘0. The Edit menu routes standard editing shortcuts to the focused field. The menu bar can include the CPU percentage. The icon signals connection loss or outstanding alerts, with shortcuts to refresh and review issues.
- **Launch at login** is optional. Enable it in General to start monitoring with just the menu bar icon after login. Choose **Open Dashboard** or open the app manually to bring up the window and Dock icon. If you usually hide the menu bar icon, it remains available until you open the dashboard. The switch reflects macOS login item status. If approval is needed, use the System Settings button. Demo mode cannot change login items.
- **Monitoring** offers 15, 30, 60, 120 or 300 second samples, manual or periodic directory scans, per-server history and notification preferences. Apply sampling changes explicitly. Completions for the active server are grouped by the minute in which they arrive. One result keeps its task name. Several results share a count. Failures and other alerts are sent immediately. Delivery depends on macOS permission and Focus.
- **Overview** shows CPU cores in use, used memory and free storage in large type. Each bar fills as usage rises. The percentage beside it shows how much is in use. A low-space warning gives the shortfall relative to the configured limit. Select the volume to open Storage. GPU cards use the same neutral tones for utilization and VRAM on every device. Each card lists visible compute memory owners with your account first. A missing process list, an unknown owner and a report with no visible compute processes are separate states. Device totals can differ from attributed memory.
- **My tasks** on Overview shows all active workflows, with errors and possible stalls first. It also shows up to three independent active processes, prioritizing GPU allocations, then CPU and RSS. When more are active the section shows the number displayed and the total. Workflow members never appear in both lists. When idle, the visible dashboard looks up the most recent successful workflow in local history. Its time is when completion was observed. Hover over the time for the observation interval if available. Workflow rows align status, elapsed time, CPU, RSS and progress, with process counts on wide windows. Workflows using GPUs show device slots and combined compute VRAM. A dash marks an incomplete VRAM reading. Process rows include PID and elapsed time. Narrow windows stack the readings. Select the heading or any part of the preview to open Tasks → Current. Select a workflow there to inspect it.
- **Tasks → Current** groups each Snakemake workflow with its descendants. Select a workflow to see running and failed rules, copy paths and inspect related processes. Select a process to see its state and copy its full command. Readings refresh while details are open. Recent workflows shows up to five outcomes, including failures, independently of history filters. Use View all for the full list.
- **Workflow details** open in the dashboard with focus on the content. The panel grows with the rules and process list, up to 82% of the dashboard content height or 720 points, whichever is smaller. The title and Done button stay visible while the body scrolls. Click the dimmed background or Done to close the panel. Escape closes the innermost view first. Tab and Shift-Tab move between controls.
- **Search** stays in the upper right of Tasks and Users. Press ⌘F to focus it and use Escape or the clear button to reset it. Current normally shows independent processes using at least 0.05 cores, 0.1 GiB RSS or a GPU compute allocation. Focusing the search field leaves the list unchanged. Entering a query also searches waiting and low-usage processes. Use **Show all** (or **All independent processes** when none are active) to browse those processes without a query and **Active only** to return. Search by workflow, rule, program or PID. Matching children appear with their workflow. Select a column heading to sort by cores, RSS, VRAM or elapsed time.
- **Tasks → Workflow history** searches workflow names and filters by outcome and the local date the result was observed. The right-aligned controls stay visible as you scroll. The calendar opens date controls. Notification filters can be cleared to return to the full list. Only Snakemake outcomes have history.
- **Users** shows CPU, RSS and attributable VRAM totals for the monitored account and other visible accounts using at least 0.05 cores, 0.2 GiB RSS or a GPU. Search by user or active program. Wider windows show the leading executable and its count. Sort by active process count or resource usage and expand a row to compare programs grouped by executable name. User totals include low-usage processes. Program rows share the user columns and include active processes only. Hover over a user to compare active and visible counts. A single process can use several devices. Other accounts' command arguments stay out of the dashboard.
- **Trends** puts one-minute load alongside CPU and memory. GPU usage, VRAM, temperature and power each have a smaller chart below when available. Chart height follows the available width, and narrow windows wrap the charts onto more rows. Use the upper-right selector for 6h, 24h, 3d, 7d, 30d, 90d or custom dates. Hover or drag to compare readings at one time. The header shows the selected time or interval and sample count. A bracketed range beside a mean gives the minimum and maximum in that interval. A refresh keeps the selected instant while it remains available. Missing data breaks the curve. GPU comparisons use device UUIDs to distinguish cards that reuse a slot.
- **Chart scales and lines** use a solid neutral line and a dashed gold line for GPU comparisons. With more than two devices, choose either comparison slot independently. CPU and memory use solid lines for personal and total usage. The memory axis starts at zero and fits the larger of the two peaks in the selected range, including peaks retained in summaries. CPU and GPU utilization retain their capacity scales.
- **Storage** shows the last seven days of free space in the shared volume card. The chart always spans 168 hours, independent of the range selected in Trends. This display window leaves history retention unchanged. Hover or drag to see the time and reading. Red sections show free space below the current limit. Historical thresholds were never recorded. The personal directory table uses a separate scan time and reports each directory's share of the personal total. It lists the largest entries returned by the scan. Older cached sizes rounded to zero appear as <0.01 GiB. A partial scan shows the available entries without a total or percentages. The last complete scan stays cached. Failed or truncated scans cannot replace it.
- **Overview** and **Storage** compare free space with the nearest valid reading around one hour or one day ago. If the usual sampling tolerance is exceeded, the label shows the actual elapsed time. A dash means there was no usable comparison within 10 minutes of the hourly target or 30 minutes of the daily target.
- **Connection status** directs you to server settings for configuration problems or offers a retry for temporary failures. Opening the menu shows the latest readings. The app keeps the menu in place while sampling, updates its tooltip, and labels stale readings with their time when the connection drops.

## Reading workflow status

The sidebar number counts active workflows. A neutral dot appears when only independent processes are active. The menu and sidebar tooltip report both counts separately. The menu shows memory in use, matching Overview. An amber triangle flags workflows with errors or possible stalls. Hover over the count for a breakdown. Overview puts affected workflows first. Select an amber count in Current to cycle through matching workflows.

- **Running with errors** means a live workflow logged a job error. Independent jobs may still run. Parallel jobs of the same rule are distinguished by job ID. A new attempt supersedes the previous failure for that ID.
- **Possibly stalled** means the workflow is using less than 0.05 CPU cores and the log has been quiet for over 15 minutes. This can also happen while waiting for other work. Linked GPUs are shown for context. An allocation alone cannot establish progress.
- **Workflow History** shows final outcomes separately, 20 per page. Red marks confirmed failures, green marks completion and gray indicates an unknown result. Explicit workflow-level interruption messages are labeled separately. Older failures do not affect the sidebar.

The worker uses process start ticks and server uptime to check elapsed time. When those ticks are unavailable, it accepts plausible process ages from ps. An unverifiable duration appears as a dash. Unknown start times are blank in the workflow CSV.

The worker reads recent job events from the last 512 KiB of each live log, retaining up to 1,600 matching lines. Earlier events, short jobs between samples and processes hidden by host permissions can be missed. Incomplete log blocks may show a failed rule without a job ID. If progress falls outside the visible log tail, the most recent confirmed observation is labeled **Last seen**. A known total with no confirmed progress displays a dash for the numerator and no progress bar. A zero requires an explicit progress event. The percentage follows the observed step counts. Checkpoints and Python launch flags such as `-u` are recognized.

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

Version 3.4 keeps the 3.3 configuration, history schema and retention settings. CPU attribution changes only for new readings. Historical records are preserved.

Version 3.3 uses the same configuration, profiles, history schema and retention policies as 3.2. Keep the native app and bundled worker together when upgrading. Quit the earlier instance before starting the new version against the same history.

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

### 3.4.0 verification

All 47 Python tests, native Swift checks and local signature verification passed on Apple silicon.

- Simulated mixed workloads, processes alone and an idle account in English and Chinese layouts. Checked wide and compact views, aligned program columns, the menu summary, multi-device VRAM, missing readings and the three-process preview. Tested recovery of verified step counts across log gaps and removal of inferred zeros from the previous active-run cache.
- On the installed client, two live workflows appeared in Overview and Tasks. The personal CPU reading matched Users and the workflow sum at the sampled precision. A newly started run went from an unknown numerator to its first confirmed step. Selecting the preview opened Current without opening details. Search focus kept the list intact. Showing all, returning to active processes, searching a quiet PID and clearing the search all worked. Recent results and workflow history remained accessible.
- Verified the prior bundle against an extracted backup, including framework symlinks. Configuration, server identity and prior readings and outcomes survived the upgrade. The database passed its integrity check.

### 3.3.8 verification

On a connected Mac, Overview listed all four active workflows, matching the sidebar and header counts. Python and native checks passed. The upgrade preserved configuration and history.


### 3.3.7 verification

Workflow progress tracks and percentages stayed aligned across different resource readings in simulated 760, 930 and 1260 point windows. Python and native checks passed. After the Mac upgrade, Tasks displayed four live workflows and the existing history remained intact.


### 3.3.6 verification

The Python and native checks passed. On a connected Mac, the overview displayed used CPU and memory alongside free storage. Selecting the three-workflow preview opened Tasks → Current without an inspector. The upgrade preserved configuration and recorded history, and new samples arrived.


### 3.3.4 verification

All 45 Python tests, the native Swift checks and strict signature verification passed on Apple silicon.

- Reproduced the persistent Done ring from both Overview and Tasks. The old sheet gave keyboard focus to its first button and restored it after a command popover closed. The new workflow panel starts on the content and uses a small accent outline for keyboard navigation to Done.
- In the isolated demo, clicks inside the panel kept it open. Clicking the backdrop over the main area or sidebar dismissed it without activating the underlying controls. Repeated opens, Done, keyboard navigation, sorting and search worked. An early test that cleared the popover responder closed both levels on Escape. Retesting with focus inside the popover confirmed that each Escape closed only one level.
- Simulated 2-, 7- and 154-process runs in English and Chinese. The short panels fit their contents. With 870 points of available height, three lines of active jobs and 154 processes, 13 rows fit before scrolling. A compact 760 × 468 point content area kept the panel and its controls inside the window.
- On the installed build, the same live run opened from both Tasks and Overview without highlighting Done. With 142 processes, the first 13 rows were fully visible. Scrolling retained the header, clicks outside closed the panel and the command popover closed separately. The history retention sheet also opened without focusing Done. The upgraded client resumed sampling, passed SQLite integrity checks and retained the configuration, server identity and all prior samples, device readings and workflow results.

### 3.3.3 verification

All 45 Python tests, native Swift checks and strict signature checks passed on Apple silicon.

- English and Chinese previews covered light and dark appearances, a 440-point content area, date filters, multiple pages and a dashboard with the 224-point sidebar. The narrow layout now accounts for the scroll bar and separates the two time labels across midnight.
- At a content width of 1200 points, increasing the preview height from 870 to 1090 points left both chart rows at the same measured positions and sizes. The default dashboard showed three host charts above four GPU charts. Narrow windows reflowed into two or one column.
- On the installed app, history controls stayed visible while scrolling. Changing pages returned to the top. Status filtering, history search, clearing, the calendar popover and the 24-hour charts worked with live data. Storage retained its seven-day window. The active workflow remained visible and sampling resumed on schedule. Configuration, server identity and database integrity checks passed. No samples, device readings or workflow outcomes were missing from the pre-upgrade backup comparison.

### 3.3.2 verification

All 45 Python tests, the native Swift checks and strict signature verification passed on Apple silicon.

- The bundled demo worker returned a 168-hour window for Storage with Trends set to 24 hours and again at 90 days. Recent outcomes included failures and stayed independent of filtered history. Simulated active workflows exercised the detail sheet and member rows. English and Chinese previews covered light and dark appearances and narrow layouts.
- The installed app reconnected to the configured server after the local upgrade. Storage showed seven days without a selector. Switching pages preserved the selected Trends range and all seven compute charts. Current showed five recent results while idle. A PID search found a low-usage process and opened its command popover. History and Users searches filtered and reset with the compact controls.
- New readings arrived at the configured interval. The configuration and server identity matched the private backup. SQLite integrity passed and comparison with the backup found no missing samples, device readings or workflow outcomes.

### 3.3.1 verification

All 45 Python tests, the native Swift checks and strict signature verification passed on Apple silicon running macOS 27.3.1. The following checks used disposable data and a local upgrade.

- Measured the rendered fills at 0%, 0.07% and 99.93% usage. Only zero had no fill. A missing disk reading showed an unavailable message. The idle preview showed the latest successful workflow without altering the history filter and cleared on history pruning.
- Checked English and Chinese layouts in light and dark appearances. All seven compute charts fit in a 1240 × 615 point preview. The cursor aligned with both GPU curves at plot heights of 108 and 210 points. The storage chart showed the selected time and reading. The demo worker handled presets and custom dates independently of the compute range.
- After a private backup and local upgrade, the installed app reconnected to the configured server. Overview showed the low-space shortfall and usage percentage. The three-day compute charts fit on one screen, and switching Storage between three days and 24 hours preserved the compute range. New samples arrived on schedule. The configuration and server identity matched the backup. SQLite integrity passed and all earlier samples, device readings and workflow outcomes remained present.

### 3.3.0 verification

All 45 Python tests and the native Swift checks passed on Apple silicon running macOS 27.3.1. The build verified the ad hoc signature. Additional checks used simulated telemetry and disposable history.

| Area | Checks and results |
| --- | --- |
| Personal scope | In a sample with 1,508 visible processes, the personal list held five rows. Four were active, one was folded and Overview showed three. A separate case grouped all 13 members of a workflow and retained more than 200 independent rows. A replaced sample identifier was rejected. |
| Shared resources | Repeated GPU reports for one PID counted once per device. Tests distinguished zero memory from unknown memory, unknown owners, an empty compute list and an unavailable list. Other users' script paths and arguments stayed out of the summaries. |
| Refresh and navigation | The bundled demo worker and native store kept workflow IDs stable across a refresh while CPU readings changed. Hiding released personal details and restoring reloaded them. Workflow detail and history navigation, search matching, sorting and notification routes were checked. |
| Layout | Inspected offscreen SwiftUI renders in English and Chinese with light and dark appearances, including 480, 760 and 990 point detail areas. A narrow history row clipped the end interval during review. It now wraps the time onto its own line when needed. |
| Installed upgrade | Replaced 3.2.0 after making a private backup. The installed app reconnected over SSH, refreshed manually and sampled on the configured schedule. SQLite integrity passed. The original configuration, server identity, raw readings, device rows, permanent summaries and workflow outcomes were preserved. |
| Live dashboard | Checked GPU owners, a single low-space warning, grouped user programs, personal process folding, RSS sorting and history pagination. Fixed initial search focus and confirmed that ⌘F followed by typing found a folded process in Current. |

The deployment target is macOS 14.0. The live check used independent processes. Active Snakemake groups and notification routes were tested with simulated data. These checks did not exercise macOS 14 or system notification delivery. Earlier verification results are in the tagged READMEs.

## License

Lab Monitor is available under the [MIT License](LICENSE).

# Lab Monitor 4.1.5

Lab Monitor is a read-only macOS dashboard for researchers who share a Linux server. Check whether your work is progressing, see how much capacity is left and investigate a change without leaving the dashboard. The menu bar keeps the latest status in view between checks.

[Product scope](#product-scope-and-navigation) · [Interaction design](#interaction-design) · [User guide](#use) · [History and export](#history-and-export) · [Connections](#connections)

[Build the app](#build-and-checks), then try `--demo` or [connect to a server](#connections). Share screenshots from demo mode. Keep real server names, SSH settings, commands, logs and history exports private.

## Product scope and navigation

**Before a run**, check CPU, memory, GPU memory and disk capacity. **During a run**, follow progress and warnings. If progress slows, compare the same time interval across resources and inspect the relevant processes. **After a run**, check the observed outcome and its timing.

The app follows one selected server and one monitored account at a time. It samples through SSH and keeps history on the Mac. Users submit, modify and stop jobs through their existing tools. Switching profiles leaves remote work running.

Put a reading on Overview when it changes a decision about capacity or progress. Keep commands, long lists and historical comparisons on their detail pages. Give each card one destination and avoid repeating the same action in the section heading.

| Page | Question | What to show first | Where a click leads |
| --- | --- | --- | --- |
| Overview | Do I have room to work? | Resource totals and personal shares, GPU readings, then My tasks. | CPU, Memory, Load and GPU open the matching trend. Storage opens volume details. The whole My tasks card opens Tasks → Current, including when idle. |
| Tasks | Is my work progressing? | Live workflows, independent processes and recent outcomes. | Open a workflow to inspect its members, a process to read its command, or Workflow history to search outcomes. |
| Trends | When did demand change? | CPU, memory and load above the GPU cards. | Inspect a shared instant, compare devices, expand a sensor or open range statistics. |
| Users | Who is using the server? | Account totals and the leading programs visible to this login. | Expand an account in place to compare its active programs. |
| Storage | Is space running low? | Shared free space and its limit alongside a separately timed personal scan. | Inspect the seven-day plot or request a scan. Directory rows report sizes and shares. |

Use ⌘1 through ⌘5 in the order above. The dashboard lets the user choose a run in Tasks. A notification can take the user directly to the affected run, filtered results or volume.

### Design goals and operating limits

- Build live summaries from one process inventory per sample. Count each process once, keep workflows separate from independent processes and distinguish personal use from host totals.
- Keep the last successful sample available through a failed refresh. Show its age and distinguish a connection failure from a local history write failure. Preserve gaps, unknown values and last-seen progress. Reserve zero for a measured zero.
- Visibility depends on the SSH account, host permissions and GPU driver. A short process can fall between samples. Only observed Snakemake workflows have outcome history. Other process details are live only.

## Interaction design

These requirements apply to the dashboard, settings, inspectors and popovers in both languages and appearances. **Fix shared components first.** Avoid page-specific workarounds for common interaction problems.

### Keep controls in place

**A second click at the same point must still reach the same control.** With window size, sidebar width, zoom and language held constant, the target displacement for a persistent control is **0 pt**. Keep its label anchored and its hit area the same size through hover, press, selection, loading, refresh and completion. Animations may change color or opacity while the target stays still.

- Anchor common controls first. Keep the Tasks tabs and search field at the right. Put optional actions such as Processes to their left. Reserve room for the widest label, count, sort arrow or spinner. Keep calendar buttons a fixed size and show dates separately. Size pagination for the widest page number.
- Let details change inside the available space. Keep the GPU sensor row and scroll position fixed when opening, switching or closing Temperature and Power. Use room below the controls when available. In short windows, share the existing plot area.
- Keep useful content visible during navigation and refresh. When a preview and its destination share data, show the matching rows immediately. Never flash a blank list or show results from a different filter or account.
- Resizing the window or changing zoom may rearrange controls. Opening details may move the content below the trigger. A new query may return to the first row. A background refresh must preserve the user's place.

### Reserve room for scroll bars

Measure the **outer container** before the scroll bar takes space. Keep content edges fixed whether the list is empty, short or overflowing. A visible scroll bar belongs in the right margin, clear of text, hit areas and plot labels. Keep the system's scrolling behavior and visibility preference.

The standard inset is 26 pt on each side, including the scroll bar allowance. The server list uses 22 pt. Keep the inset even when scrolling is unnecessary. Apply it once per scroll area so the right edge stays balanced with the left. Align headers with their columns. In an inspector, keep the title and dismissal action visible while the body scrolls.

### Make actions recognizable

An enabled action should be recognizable before the first click. Use the smallest cue that distinguishes it from nearby information. Match the pointer to the action across the full hit area. Clear transient feedback on exit, dismissal or disablement.

| Element | At rest | On interaction |
| --- | --- | --- |
| Clickable card | A bounded surface with one clear destination. Use a small chevron where the destination needs a cue. | Show a hand and a light tint or inset stroke. Deepen the tint briefly on press without moving or scaling the card. |
| Text link, icon, sortable heading or expandable row | Use a concise action label, accent, recognizable symbol or disclosure mark. Keep sorting indicators in a reserved slot. | Show a hand. Change the text or symbol subtly. Keep the text background clear. |
| Button, tab, filter or switch | Use a native control shape or a restrained outline. Keep the selected state distinct from hover. | Show a hand over enabled actions and give immediate press feedback. Reflect the new state in place. |
| Search and selectable text | Give the search field a steady outline and a clear input area. | Use an I-beam over text and a hand over search and clear buttons. Keep the field width when the clear button appears. |
| Interactive plot | Keep the graph readable at rest. | Use a crosshair for inspection. Synchronize the time guide and readings without moving the axes. Restore the last reading on exit. |
| Read-only or disabled item | Keep ordinary readings neutral. Dim unavailable actions and retain their labels. | No pointing hand, hover fill or press response. Allow text selection where offered. |

Only clickable cards get a hover background. Selection persists after the pointer leaves. A genuine warning needs an icon or label as well as color. A large directory share alone needs no warning color.

### Preserve focus and context

- Keep hover, selection, keyboard focus and editing distinct. Show one keyboard cue per control. A pointer click or Escape clears the toolbar cue. Preserve text selection, date editing and input composition when focus changes. Opening the workflow inspector puts focus on the reading area. Give icon buttons a name and expose selected or expanded states to assistive technologies.
- Escape closes the innermost presentation. A click on the dimmed workflow backdrop closes the inspector without activating the row underneath.
- Use the shared popover for range statistics, process commands and date selection. Open it immediately on an opaque surface anchored to its control. Dismiss it on an outside click or when the trigger scrolls out of its original bounds. Scrolling a long command keeps it open. Keep dates and actions in place during validation.
- A destination outline fades within about half a second. Use a tooltip for secondary detail and keep routine instructions off the dashboard.

## Use

Open Lab Monitor.app. A new dashboard starts at up to 1260 × 780 points and restores your saved window frame on subsequent launches. The sidebar defaults to 224 points. Drag the divider to resize it. The sidebar gear and `⌘,` open the same Settings window. **Manage Servers** and connection setup open the Servers tab directly. Closing the dashboard keeps sampling active. Use the Dock or menu bar to reopen it and ⌘Q to stop.

**Connection status** directs you to server settings for configuration problems or offers a retry for temporary failures. Opening the menu shows the latest readings. The app keeps the menu in place while sampling, updates its tooltip, and labels stale readings with their time when the connection drops.

### Settings

Settings opens centered over the dashboard, adjusting at display edges to stay visible. If the dashboard is hidden or minimized, Settings uses the center of the active display's usable area. Bringing an open Settings window forward preserves its position.

- **Servers** activates the first profile. Saving another leaves monitoring on the current server. Switch with **Use Server** or the lower-left selector. The menu bar also offers server switching when multiple profiles exist. Editing a display name keeps the current session and plots. Switching pauses sampling and alerts on the previous host. Remote work continues. A connection test uses a fresh session, checks any saved identity and skips directory scans. Closing settings or changing the draft cancels the test.
- **General** controls language, theme, detail zoom, landing page, launch at login and menu bar. System language selects Simplified Chinese for Chinese locales and English otherwise. Zoom shortcuts are ⌘+ or ⌘=, ⌘− and ⌘0. The Edit menu routes standard editing shortcuts to the focused field. The menu bar can include the CPU percentage. The icon signals connection loss or outstanding alerts, with shortcuts to refresh and review issues.
- **Launch at login** is optional. Enable it in General to start monitoring with just the menu bar icon after login. Choose **Open Dashboard** or open the app manually to bring up the window and Dock icon. If you usually hide the menu bar icon, it remains available until you open the dashboard. The switch reflects macOS login item status. If approval is needed, use the System Settings button. Demo mode cannot change login items.
- **Monitoring** offers 15, 30, 60, 120 or 300 second samples, manual or periodic directory scans, per-server history and notification preferences. Apply sampling changes explicitly. Completions for the active server are grouped by the minute in which they arrive. One result keeps its task name. Several results share a count. Failures and other alerts are sent immediately. Delivery depends on macOS permission and Focus.

### Overview and My tasks

**Overview** shows CPU cores in use, used memory and free disk space. Capacity bars show personal use, other use and free capacity from left to right. Personal use has the strongest contrast. Hover for percentages. The percentage beside each host resource bar is total use.

- **Personal share** uses attributed CPU cores, an RSS estimate for memory and the last complete home scan on the monitored volume for disk. When attribution is missing or inconsistent, the bar shows used and free capacity. The low-space warning reports the shortfall relative to the configured limit.
- **GPU cards** show whole-device utilization. VRAM uses the same three shades. Its middle segment includes device memory outside your measured share. With one or two devices, each card lists visible compute memory owners with your account first. The display distinguishes missing process reports, unknown owners and no visible compute processes. Larger systems use a compact device overview. Opening a GPU temporarily includes it in Trends without changing the saved pair.
- **My tasks** sits at the bottom of Overview. It lists every active workflow, prioritizing errors and possible stalls. Rows align elapsed time, CPU, RSS and progress, with process counts on wide windows. Workflows using GPUs show device slots and combined compute VRAM. A dash marks an incomplete reading. Narrow windows stack the values.
- **Independent processes** show up to three active entries, prioritizing GPU allocations, then CPU and RSS. Rows include PID and elapsed time. When more are active, the header shows the displayed and total counts. Workflow members stay with their workflow.
- **When idle**, the visible dashboard looks up the last successful workflow in local history. Its time is when completion was observed. Hover for the observation interval when available.

### Tasks and Users

- **Tasks → Current** groups each Snakemake workflow with its descendants. Active workflow cards show a chevron and highlight on hover. Click anywhere on a card to open its details. Select a process to see its state and copy its full command. Readings refresh while details are open. Recent workflows shows up to five outcomes, including failures, independently of history filters. Use View all for the full list.
- **Workflow details** open in the dashboard with focus on the content. The panel grows with the rules and process list, up to 82% of the dashboard content height or 720 points, whichever is smaller. The title, progress and Done button stay visible while the body scrolls. Expand a rule group to inspect longer lists of job IDs. Directory and log buttons copy full paths even when the displayed log path is relative. Process headers stay visible while scrolling through the table. The GPU column appears when a listed process has a GPU allocation. Click the dimmed background or Done to close the panel. Escape closes the innermost view first. Tab and Shift-Tab move between controls.
- **Search** stays in the upper right of Tasks and Users. Press ⌘F to focus it and use Escape or the clear button to reset it. Current normally shows independent processes using at least 0.05 cores, 0.1 GiB RSS or a GPU compute allocation. Focusing the search field leaves the list unchanged. Entering a query also searches waiting and low-usage processes. When some independent processes are hidden, the **Processes** button to the left of the task tabs shows the total. Select it to include them, then select it again to return to active processes. Search by workflow, rule, program or PID. Matching children appear with their workflow. Select a column heading to sort by cores, RSS, VRAM or elapsed time.
- **Tasks → Workflow history** searches workflow names and filters by outcome and the local date the result was observed. The right-aligned controls stay visible as you scroll. Filtering keeps the previous table in place until the new results arrive. The calendar opens date controls. Notification filters can be cleared to return to the full list. Only Snakemake outcomes have history.
- **Users** shows CPU, RSS and attributable VRAM totals for the monitored account and other visible accounts using at least 0.05 cores, 0.2 GiB RSS or a GPU. Search by user or active program. Wider windows show the leading executable and its count. Sort by active process count or resource usage and expand a row to compare programs grouped by executable name. User totals include low-usage processes. Program rows share the user columns and include active processes only. Hover over a user to compare active and visible counts. A single process can use several devices. Other accounts' command arguments stay out of the dashboard.

### Trends and GPU comparison

- **Trends** shows CPU, memory and one-minute load above the GPU cards. Use the upper-right selector for 6h, 24h, 3d, 7d, 30d, 90d or custom dates. Readings start at the last sample of the selected period. Hover or drag to inspect a shared instant. The header shows the time or interval and sample count. Brackets show the low and high values of a grouped reading when space allows. Each card's chart icon opens the period minimum, mean and maximum. A refresh keeps the selected instant while it remains available. Missing data breaks the curve.
- **GPU comparison** shows utilization and VRAM on the same timeline. Select Temperature or Power to expand the same trend on both devices. Select it again to close it. The active icon and label use the accent color. The last plot carries the time labels. A single device places its two main charts side by side when space allows. For three or more devices, the compact overview stays in slot order. The initial pair favors cards with personal allocations, then active devices. Click a device to compare it with the first card, or choose either card from its title menu. Manual selections are saved by device UUID for each server profile.
- **Chart scales and lines** use the foreground color for personal CPU, RSS and VRAM and gold for the corresponding totals. Utilization, temperature and power use neutral lines for the whole device. Devices share the scale for each metric. The VRAM axis fits the largest personal or total peak across the displayed devices, with a minimum upper bound of 256 MiB. The card header shows physical capacity. Values below 1 GiB use MiB. Each grouped range uses the same unit as its mean. When personal VRAM has gaps, the statistics popover shows its valid sample count alongside the full count. The memory axis starts at zero and fits the larger of the two peaks in the selected range, including peaks retained in summaries. CPU and GPU utilization retain their capacity scales.

### Storage

- **Storage** shows the last seven days of free space in the shared volume card. The chart always spans 168 hours, independent of the range selected in Trends. Storage requests only the disk series and caches it separately from Trends. This display window leaves history retention unchanged. Hover or drag to see the time and reading. Red sections show free space below the current limit. Historical thresholds were never recorded. The personal directory table uses a separate scan time and reports each directory's share of the personal total. It lists the largest entries by size, with the same styling for every directory. A partial scan shows the available entries without a total or percentages. The last complete scan stays cached. Failed or truncated scans cannot replace it.
- **Overview** and **Storage** compare free space with the nearest valid reading around one hour or one day ago. If the usual sampling tolerance is exceeded, the label shows the actual elapsed time. A dash means there was no usable comparison within 10 minutes of the hourly target or 30 minutes of the daily target.

## Reading workflow status

The sidebar number counts active workflows. A neutral dot appears when only independent processes are active. The menu and sidebar tooltip report both counts separately. The menu shows memory in use, matching Overview. An amber triangle flags workflows with errors or possible stalls. Hover over the count for a breakdown. Overview puts affected workflows first. Select an amber count in Current to cycle through matching workflows.

- **Running with errors** means a live workflow logged a job error. Independent jobs may still run. Parallel jobs of the same rule are distinguished by job ID. A new attempt supersedes the previous failure for that ID.
- **Possibly stalled** means the workflow is using less than 0.05 CPU cores and the log has been quiet for over 15 minutes. This can also happen while waiting for other work. Linked GPUs are shown for context. An allocation alone cannot establish progress.
- **Workflow History** shows final outcomes separately, 20 per page. Red marks confirmed failures, green marks completion and gray indicates an unknown result. Explicit workflow-level interruption messages are labeled separately. Older failures do not affect the sidebar.

The worker uses process start ticks and server uptime to check elapsed time. When those ticks are unavailable, it accepts plausible process ages from ps. An unverifiable duration appears as a dash. Unknown start times are blank in the workflow CSV.

The worker reads recent job events from the last 512 KiB of each live log, retaining up to 1,600 matching lines. Earlier events, short jobs between samples and processes hidden by host permissions can be missed. Incomplete log blocks may show a failed rule without a job ID. If progress falls outside the visible log tail, the most recent confirmed observation is labeled **Last seen**. A known total with no confirmed progress displays a dash for the numerator and no progress bar. A zero requires an explicit progress event. The percentage follows the observed step counts. Checkpoints and Python launch flags such as `-u` are recognized.

**Settings → Monitoring → First error while running** is optional. A workflow that reports an error but continues to run can alert once before its final outcome. Failures and explicit interruptions use the failure preference. Clicking a notice opens the relevant workflow, matching history results or volume. Completions received in the same minute open together. Notices from another profile identify their source and leave the selected server unchanged.

## History and export

**Keep all samples** retains original resource samples, GPU readings and workflow outcomes indefinitely. This is the default for new profiles. Short error excerpts expire separately. Local disk usage grows with sampling frequency and the number of devices.

Open **Settings → Monitoring → Manage History** to see the recorded dates, counts and estimated space in use. With multiple saved servers you can choose any profile without connecting to it. Under permanent retention, the summary count appears only if summaries exist. Cancel or press Esc to discard an unapplied change. History management is local and unavailable in demo mode.

- **Export CSV** writes resources or workflow outcomes for the inclusive dates you choose. Timestamps use UTC. Raw resource exports have one row per sample. Each device has a `gpu_<slot>_mine_gib` column for personal compute memory. Exports containing summaries include the observation counts, time bounds, means and extrema. Blank values indicate missing readings. Device UUIDs and workflow names can identify sensitive work. Keep exports private. Workflow CSV uses `last_seen_utc` for the last live sample and `observed_end_utc` for the first sample that found the run absent. These bound the end time. Unknown times remain blank.
- **Summarize older data** keeps 1, 3 or 7 days of raw readings and replaces earlier complete UTC hours with permanent 5- or 15-minute summaries. Summaries split at sampling gaps or device and metric changes. Workflow outcomes are retained.
- **Auto-delete** keeps only the selected 1, 3 or 7 days of readings, summaries and outcomes. Both automatic policies require confirmation and run on subsequent successful samples for that profile. Inactive servers are untouched.
- **Delete records before** clears history before the start of the selected local day after confirmation. A summary that spans the cutoff is kept intact. SQLite can reuse freed pages without immediately shrinking its file. Changing back to permanent retention cannot restore deleted or compacted originals. **Reclaim Space** is optional when reusable pages exist. It rewrites the local database after confirmation and requires temporary free space. The main file, its reusable pages and the estimated space in use are reported separately.

Long ranges use disposable indexes over complete intervals. The worker reads partial edges separately, combines valid counts and sums for weighted means, and preserves peaks and gaps. These indexes are excluded from archive counts and CSV output. Changing the displayed range cancels obsolete requests. Closing or minimizing the dashboard suspends chart queries while sampling continues.

## Connections

Enter a host or explicit SSH alias. The picker suggests simple literal Host entries in the user's main SSH configuration. Type other aliases directly. OpenSSH evaluates its configuration including included files and jump hosts. Use trusted configurations only. A blank port and login use SSH defaults. A private key stays in its original location. The app stores only its path. Unlock protected keys in the user's SSH agent. Password and interactive MFA prompts are not handled by the background worker.

Hosts require trusted keys. For a new host, copy the verification command from Settings, independently verify the fingerprint with the administrator in Terminal, then repeat Test Connection. A changed or revoked key stops automatic retries. Network failures back off up to 15 minutes. Manual refresh is available with ⌘R. Wake and network recovery signals are coalesced and respect a paused identity or authentication check. After repeated transport failures a fresh connection is tried before the app retires its private master, once any scan using it has finished.

By default the monitored user is the SSH login. A different user is resolved via getent when available. Blank storage path uses the home volume. **Automatic** recalculates a free-space threshold from each valid volume sample, capped at 500 GiB. **Custom** keeps a fixed GiB value. Only free space triggers the alert. For large shared directories, manual scanning avoids periodic recursive du runs.

The remote host needs Bash, Linux procfs and compatible ps/coreutils. Personal scans stay on the home filesystem and use GNU-compatible NUL-delimited du, sort and sed. When the monitored path differs from the home path, the worker compares their filesystem device IDs using stat before attributing home usage. Python 3 enables per-process tick deltas. Disk probing uses timeout and df. NVIDIA GPU sampling uses timeout and nvidia-smi. GPU device visibility and driver failures can limit detection. A disk or GPU failure can leave the rest of a sample usable. No agent is installed on the remote host.

## How the app works

The native SwiftUI dashboard runs a bundled Python worker over private pipes. No service listens on a local port. No installation is needed on the server.

| Component | Responsibility |
| --- | --- |
| `native/AppMain.swift` | Windows, keyboard shortcuts, menu bar, wake and network events, local notification delivery and routing. |
| `native/MonitorStore.swift` | Owns the selected profile, worker session, foreground queries, chart cache, freshness and diagnostics. A new session rejects messages from a retired worker. |
| `native/Models.swift` | Shared message types, display units, workflow identity, selection and notification batches. |
| `server.py` | Uses system OpenSSH to sample the host, validate identity, correlate process trees and GPU reports, classify workflows, and serve personal process details from memory. |
| `history.py` | Maintains each profile's SQLite database, time-series indexes, local result queries, retention and CSV export. |
| `native/*View.swift` and `native/Components.swift` | Render the five destinations, settings and shared controls. A view change requests different local data without starting another SSH session. |
| [`tests/`](tests/) | Python and Swift tests run by `build.sh`. |

### Reading a sample

The worker collects host counters, volume readings, GPU devices and compute processes, a process table and recent workflow log events. Host CPU comes from changes in kernel counters. Per-process CPU uses tick deltas when identity and timing are consistent, falling back to the process average reported by `ps`. When the visible process sum exceeds the busy core count, a single proportional factor reduces the CPU attributed to processes, workflows and users. The first host reading uses a process estimate capped at the host capacity. Unattributed busy time stays outside personal usage. The stall check uses process activity before this adjustment. Display rounding and hidden low-usage processes can account for small differences between sums. Host memory used and personal RSS are independent. Shared memory can appear in several RSS readings.

The worker associates each visible process with its user and, where possible, the monitored user's outermost Snakemake ancestor. A run identifier survives refreshes and restarts through the active-run cache. A changed boot ID or kernel start tick separates reused PIDs. An unavailable duration is shown as a dash. Driver-reported PIDs missing from the process table keep their GPU readings with unknown ownership. GPU UUIDs distinguish physical cards even when a slot is reused. Card utilization belongs to the device. Personal VRAM is the sum of compute memory reported for the monitored account on that device. The worker records zero when the report confirms no personal allocation. If a compute PID cannot be assigned to an account, a personal reading is incomplete or the process report is unavailable, the value stays blank. Earlier samples without this measurement also stay blank.

The worker builds GPU owners, program summaries and the personal preview from one inventory. It keeps the monitored account's process list in memory. Only the visible Current tab requests the list with full commands. Request and sample IDs tie replies to the correct sample. Hiding or minimizing the dashboard releases personal process details and suspends range queries while sampling continues. Chart and workflow history queries share a coalescing reader. A completed custom date range is queried again after its upper boundary passes. Changes to archived history invalidate cached plots.

### Failure handling

The app distinguishes connection failures, missing metrics and a failure to save history. A failed SSH sample keeps the last known values with a stale timestamp. Missing disk or GPU data can leave the rest of a sample usable. A failed history write after identity verification keeps live readings and alerts available. The worker retries pending workflow outcomes in memory on the next sample. Resource gaps stay visible. Quitting or switching profiles before recovery can lose unsaved outcomes. If the worker cannot open the local database at startup, it pauses until the saved identity can be checked.

A successful write commits the resource sample, GPU rows, active workflow cache, pending results, observed server identity and disk alert state together. The worker stores an ambiguous reading that overlaps an existing permanent summary separately. Those readings are counted in Manage History and excluded from ordinary charts and CSV to avoid double counting or overwriting an existing summary. Time-based deletion also applies to these readings.

## Local data

The app stores `config.json` and `history/<profile UUID>.db` under `~/Library/Application Support/Lab Monitor/V4`. Keep this directory private. Live monitoring keeps personal process arguments in memory. The private database stores server identity, directory scan results and the active run state needed to resume tracking. The long-term workflow table stores task labels, times, status, progress and peak resource usage. It excludes command lines, working directories and log files. Error excerpts are excluded from exports and expire on successful sampling after the profile's short retention period (1, 3 or 7 days, default 7).

The app starts with server setup when there is no V4 configuration. Each profile creates its own schema version 5 database. All 4.1 versions use the same schema. Earlier databases require a separately converted copy. The app contains no upgrade routines. The app leaves earlier directories alone and refuses unrecognized databases. Before replacing the app, quit it and back up the matching application and data directory together. A restore only recovers readings up to the backup time.

Local diagnostic files under `Diagnostics/` in the application support folder contain UTC timestamps and predefined event codes. They cover sample failures and recovery, worker failures, scan errors and database errors. Normal samples, raw stderr, host names, paths, credentials and commands are excluded. The app rotates logs on worker startup and on activity across UTC days, retaining up to seven daily files of 256 KiB each.

Editing connection scope saves a separate profile. Changing a credential path or display name preserves the profile. Changes in observed host, login, user or volume pause collection. Verify the destination, then choose **Save as New Server** to keep its records separate. A host key change still blocks connection.

Removing a profile lets you keep its database on disk or delete that profile's history. Kept databases are not automatically linked to new profiles. Removing the monitored profile stops sampling until you select another server.

## Build and checks

The Swift deployment target and bundle minimum are both macOS 14.0. Build on the intended architecture. Use a current macOS SDK with SwiftUI and Observation support, Xcode command line tools, librsvg, CPython 3.13 and PyInstaller 6.22.3. Build to a fresh destination, quit the old app and replace it after verifying the signature. The worker shares a signed runtime inside the app to avoid unpacking on every launch. Local builds are ad hoc signed for the build machine, with no Developer ID notarization.

```sh
python3 -m venv .venv
.venv/bin/python -m pip install pyinstaller==6.22.3
PYTHON="$PWD/.venv/bin/python" ./build.sh "$PWD/dist/Lab Monitor.app"
codesign --verify --strict --deep "dist/Lab Monitor.app"
open -n "dist/Lab Monitor.app" --args --demo
```

Demo mode uses simulated data, isolated temporary history and no SSH or notifications. The build runs the Python suite and a standalone Swift test executable in a temporary directory. Tests cover toolbar focus, editing, date validation layout, fresh setup, schema validation, saved identities, cancellation, malformed messages, EOF, profile changes, SSH alias parsing, retry timing, sampling, GPU identities, retention and workflow tracking.

## License

Lab Monitor is available under the [MIT License](LICENSE).

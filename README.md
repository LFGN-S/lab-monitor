# Lab Monitor

Lab Monitor is a read-only macOS app for following computational work on a shared Linux server. Check capacity, identify visible processes, follow your Snakemake workflows and investigate alerts from the same sample. The app monitors one selected server at a time and leaves remote jobs under the owner's control.

## Product scope and navigation

The 3.2 design keeps five destinations. Each answers a different question. Device and user links open a filtered view of the same process list.

| Page | Question | Responsibility |
| --- | --- | --- |
| Overview | Is there capacity, and what needs attention? | Host resources, device readings, freshness and clickable alert counts. Process names, PIDs, commands and individual workflow rows belong in Tasks. |
| Tasks | What is running, and what happened to my workflows? | Live processes for the monitored user or the visible host, grouped Snakemake runs and searchable local workflow history. |
| Trends | When did resource use change? | Synchronized time ranges, per-device comparisons, sample gaps and summary ranges. |
| Users | Who is using the server? | Per-user CPU, RSS, visible process counts and attributable GPU memory, with links to Tasks. |
| Storage | Which volume or directory needs attention? | Shared volume capacity, changes and alert threshold, plus a separately timed personal directory scan with coverage status. |

### Feature plan and operating limits

1. Keep live readings useful during local history failures. Protect previous observations from truncated logs, time changes, overlapping summaries and stale date caches. Display the evidence for progress, outcomes and completion times.
2. Use one process inventory per successful sample. Search and sort before paging. Count a process once even when it uses several cards. Keep workflow counts separate from process counts. Show device utilization independently of the memory attributed to each visible compute process.
3. Route resource cards, workflow alerts and notifications to the relevant view. Offer optional early rule-error warnings, recovery after sleep or network changes, and on-demand detail for longer trends.

Visibility depends on the SSH account, operating system permissions and driver reporting. A process that starts and ends between samples can be missed. Lab Monitor does not install a continuous job recorder or infer outcomes for unseen jobs. Only the monitored user's Snakemake runs have workflow history. General process details are for live inspection.

The SwiftUI app talks to a bundled Python worker over private pipes. The worker collects readings through the system OpenSSH client and keeps history in a local SQLite database. No server-side installation is needed.

[Build the app](#build-and-checks) and launch with `--demo` to explore it without a server. To monitor your own machine, [set up a connection](#connections). Use simulated data when sharing screenshots or reporting issues. Keep server names, SSH settings, commands, logs and history exports private.

## Use

Open Lab Monitor.app. The sidebar gear and `⌘,` open the same Settings window. **Manage Servers** and connection setup open the Servers tab directly. Closing the dashboard keeps sampling active. Use the Dock or menu bar to reopen it and ⌘Q to stop.

Settings opens centered over the dashboard, adjusting at display edges to stay visible. If the dashboard is hidden or minimized, Settings uses the center of the active display's usable area. Bringing an open Settings window forward preserves its position.

- **Servers** activates the first profile. Saving another leaves monitoring on the current server. Switch with **Use Server** or the lower-left selector. Switching pauses sampling and alerts on the previous host. Remote work continues. A connection test uses a fresh session, checks any saved identity and skips directory scans. Closing settings or changing the draft cancels the test.
- **General** controls language, theme, detail zoom, landing page, launch at login and menu bar. System language selects Simplified Chinese for Chinese locales and English otherwise. Zoom shortcuts are ⌘+ or ⌘=, ⌘− and ⌘0. The Edit menu routes standard editing shortcuts to the focused field.
- **Launch at login** is optional. Enable it in General to start monitoring with just the menu bar icon after login. Choose **Open Dashboard** or open the app manually to bring up the window and Dock icon. If you usually hide the menu bar icon, it remains available until you open the dashboard. The switch reflects macOS login item status. If approval is needed, use the System Settings button. Demo mode cannot change login items.
- **Monitoring** offers 15, 30, 60, 120 or 300 second samples, manual or periodic directory scans, per-server history and notification preferences. Apply sampling changes explicitly. Completions for the active server are grouped by the minute in which they arrive. One result keeps its task name. Several results share a count. Failures and other alerts are sent immediately. Delivery depends on macOS permission and Focus.
- **Overview** shows the last six hours, leaving gaps where readings are missing. Memory usage represents the whole host. Personal RSS is reported separately because processes can share pages. Each GPU has separate utilization and VRAM meters. Select a workflow to open its details in **Processes**. **View all** opens the full list. The sidebar badge counts active workflows.
- **Processes** keeps the workflow order stable while details are open. New samples update the figures and new jobs appear at the end. Expand a task to see its PID, directory, log timing and child processes. The default command preview shortens paths. **Full commands** shows the arguments reported by the host. Copy always uses that full text. RSS below 1 GiB is shown in MiB. Shared pages can count more than once.
- **Trends** covers 6 hours to 90 days, plus custom local calendar dates. The selected range controls what you see and has no effect on retention. Hover or drag to compare the plots at one time. The shared header shows the selected time and the sample count for averages. A refresh keeps the selected instant while it remains available. Missing data breaks the curve. GPU comparisons use device UUIDs to distinguish cards that reuse a slot.
- **GPU charts** show GPU 0 in solid blue and GPU 1 in dashed violet. Both colors match Overview. The black and gold pair compares personal and total CPU or memory.
- **Storage** reuses the local 24-hour trend. Red sections show free space below the current limit. Historical thresholds were never recorded. The personal directory table uses a separate scan time and reports each directory's share of the personal total. It lists the largest entries returned by the scan. Older cached sizes rounded to zero appear as <0.01 GiB.
- **Overview** and **Storage** compare free space with the nearest valid reading around one hour or one day ago. If the usual sampling tolerance is exceeded, the label shows the actual elapsed time. A dash means there was no usable comparison within 10 minutes of the hourly target or 30 minutes of the daily target.
- **Connection status** directs you to server settings for configuration problems or offers a retry for temporary failures. Opening the menu shows the latest readings. The app keeps the menu in place while sampling, updates its tooltip, and labels stale readings with their time when the connection drops.

## Reading workflow status

The gray sidebar count includes all active workflows. An amber triangle flags workflows with errors or possible stalls. Hover over the count for a breakdown. Overview, Processes and the menu bar show how many workflows are affected. Click an amber count to open the matching workflow. Click it again in Processes to cycle through the others.

- **Running with errors** means a live workflow logged a job error. Independent jobs may still run. Parallel jobs of the same rule are distinguished by job ID. A new attempt supersedes the previous failure for that ID.
- **Possibly stalled** means the workflow is using less than 0.05 CPU cores and the log has been quiet for over 15 minutes. This can also happen while waiting for other work.
- **Workflow History** shows final outcomes separately, 20 per page. Red marks confirmed failures, green marks completion and gray indicates an unknown result. Older failures do not affect the sidebar.

The worker uses process start ticks and server uptime to check elapsed time. When those ticks are unavailable, it accepts plausible process ages from ps. An unverifiable duration appears as a dash. Unknown start times are blank in the workflow CSV.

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

Version 3.1.4 stores host memory used and the sum of personal RSS independently. Resource exports retain `mem_used_gib` and `mem_mine_gib` and retire `mem_others_gib`, including its summary columns. Shared memory can make summed RSS exceed host usage. The first open of each earlier database reconstructs the original host readings from the signed differences in a single transaction. It keeps summaries, samples and task outcomes. Invalid historical start times become unknown. Restore a matching database backup if reverting to an older app.

Local diagnostic files under `Diagnostics/` in the application support folder contain UTC timestamps and predefined event codes. They cover sample failures and recovery, worker failures, scan errors and database errors. Normal samples, raw stderr, host names, paths, credentials and commands are excluded. The app rotates logs on worker startup and on activity across UTC days, retaining up to seven daily files of 256 KiB each.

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

### 3.1.4 verification

All 40 Python tests and the native Swift checks passed. Tests cover wrapped process ages, missing timestamps, migration rollback and repeat opens, CSV fields, database recovery, log redaction and rotation, and grouping by server and minute. The signed bundle and extracted ZIP passed strict verification. The extracted worker served demo data and exported both datasets from an isolated copy. After installation the existing configuration matched byte for byte. Prior resource measurements, GPU samples and workflow outcomes matched the backup. The indexes agreed with the raw data and fresh samples arrived.

Native previews covered both languages, light and dark appearances, narrow windows and unavailable durations. A simulated run of 1,000 state updates kept the same menu and deferred rebuilding its summary. Notification checks used a simulated destination. A live dashboard check confirmed online status, the saved time range and both GPU histories.

On macOS 27.3, sharing a window can still produce AppKit geometry warnings. All observed stacks for this warning included the system title bar's sharing indicator layout. The app bounds its own view sizes and leaves the system sharing indicator intact.

Earlier release measurements remain in the tagged READMEs. Use `git show v3.1.3:README.md` for the previous test history and trend benchmarks.

## License

Lab Monitor is available under the [MIT License](LICENSE).

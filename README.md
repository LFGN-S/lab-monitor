# Lab Monitor 3.0.4

A read-only native macOS dashboard for Linux servers over the system OpenSSH client. The SwiftUI app owns a bundled Python worker. They exchange JSON over inherited private pipes. There is no web server, browser dashboard, local TCP port or separate background installation.

## Use

Open Lab Monitor.app. Choose **Settings** with ⌘, or the sidebar gear. Closing the dashboard keeps sampling active. Use the Dock or menu bar to reopen it and ⌘Q to stop.

Settings opens centered over the dashboard, adjusting at display edges to stay visible. If the dashboard is hidden or minimized, Settings uses the center of the active display's usable area. Bringing an open Settings window forward preserves its position.

- **Servers** activates the first profile. Saving another leaves monitoring on the current server. Switch with **Use Server** or the lower-left selector. Switching pauses sampling and alerts on the previous host. Remote work continues. A connection test uses a fresh session, checks any saved identity and skips directory scans. Closing settings or changing the draft cancels the test.
- **General** controls language, theme, detail zoom, landing page, launch at login and menu bar. System language selects Simplified Chinese for Chinese locales and English otherwise. Zoom shortcuts are ⌘+, ⌘− and ⌘0.
- **Launch at login** is optional. Enable it in General to start monitoring with just the menu bar icon after login. Choose **Open Dashboard** or open the app manually to bring up the window and Dock icon. If you usually hide the menu bar icon, it remains available until you open the dashboard. The switch reflects macOS login item status. If approval is needed, use the System Settings button. Demo mode cannot change login items.
- **Monitoring** offers 15, 30, 60, 120 or 300 second samples, manual or periodic directory scans, 1/3/7 days of history and notification preferences. Apply sampling changes explicitly. Shortening retention prunes older samples during subsequent collection. Inactive profiles are not sampled or pruned. Notification delivery depends on macOS permission and Focus.
- **Processes** shows active personal processes, Snakemake progress, expandable process details, commands and up to 100 recent workflow outcomes. Sampling can miss short jobs. Restricted process visibility limits attribution. RSS can count shared pages more than once.
- **Trends** uses recorded sampling intervals to identify gaps. Statistics use full samples before reducing plotted points. Compare GPU pairs by device UUID. A missing reading is distinct from idle. Above four GPUs the menu summarizes usage and VRAM. Overview keeps per-device readings and process details.

## Connections

Enter a host or explicit SSH alias. The picker suggests simple literal Host entries in the user's main SSH configuration. Type other aliases directly. OpenSSH evaluates its configuration including included files and jump hosts. Use trusted configurations only. A blank port and login use SSH defaults. A private key stays in its original location. The app stores only its path. Unlock protected keys in the user's SSH agent. Password and interactive MFA prompts are not handled by the background worker.

Hosts require trusted keys. For a new host, copy the verification command from Settings, independently verify the fingerprint with the administrator in Terminal, then repeat Test Connection. A changed or revoked key stops automatic retries. Network failures back off up to 15 minutes. Manual refresh is available with ⌘R.

By default the monitored user is the SSH login. A different user is resolved via getent when available. Blank storage path uses the home volume. **Automatic** recalculates a free-space threshold from each valid volume sample, capped at 500 GiB. **Custom** keeps a fixed GiB value. Only free space triggers the alert. For large shared directories, manual scanning avoids periodic recursive du runs.

The remote host needs Bash, Linux procfs and compatible ps/coreutils. Python 3 enables per-process tick deltas. Disk probing uses timeout and df. NVIDIA GPU sampling uses timeout and nvidia-smi. GPU device visibility and driver failures can limit detection. A disk or GPU failure can leave the rest of a sample usable. No agent is installed on the remote host.

## Data and upgrades

The app keeps private config.json and history/<profile UUID>.db under the user's Library/Application Support/Lab Monitor folder. Keep this directory private. Data may include host details, process arguments, paths and workflow error excerpts. Editing connection scope saves a separate profile. Changing a credential path or display name preserves the profile. Changes in observed host, login, user or volume pause collection. Verify the destination, then choose **Save as New Server** to keep its records separate. A host key change still blocks connection.

Removing a profile lets you keep its database on disk or delete that profile's history. Kept databases are not automatically linked to new profiles. Removing the monitored profile stops sampling until you select another server.

On first launch, a single identifiable 2.x profile is imported from the original project or application support database. Migration uses SQLite backup and integrity checks and leaves the source intact. The prior desktop mount default and 500 GiB threshold are retained. CPU, memory, disk, scan cache and workflow history are copied. Legacy GPU indices have no UUID, so GPU history starts with the first new sample. A legacy database with ambiguous profile ownership is not merged automatically. Version 3.0.1 records completion when opening an already migrated 3.0.0 profile so later history removal will not trigger another import.

## Build and checks

Use a current macOS SDK with SwiftUI, Charts and Observation support, Xcode command line tools, librsvg, CPython 3.13 and PyInstaller 6.22.3. Build to a fresh destination, quit the old app and replace it after verifying the signature. Local builds are ad hoc signed for the build machine, with no Developer ID notarization.

```sh
python3 -m venv .venv
.venv/bin/python -m pip install pyinstaller==6.22.3
PYTHON="$PWD/.venv/bin/python" ./build.sh "$PWD/dist/Lab Monitor.app"
codesign --verify --strict --deep "dist/Lab Monitor.app"
open -n "dist/Lab Monitor.app" --args --demo
```

Demo mode uses simulated data, isolated temporary history and no SSH or notifications. The build runs the Python suite and a standalone Swift test executable in a temporary directory. Tests cover migration, saved identities, cancellation, malformed messages, EOF, profile changes, SSH alias parsing, retry timing, sampling, GPU identities, retention and workflow tracking.

For 3.0.1 all 24 Python tests and the Swift checks passed. The signed worker passed read-only connection and sampling checks on a dual-GPU Linux host. The upgrade preserved existing settings and history, cleared the migration flag and recorded fresh CPU and GPU samples. SQLite quick_check returned ok. Native visual checks used English and Chinese, light and dark settings, a simulated identity conflict and an eight-GPU overview and menu. Multi-host failure cases used fixtures.

For 3.0.2 native window measurements confirmed matching centers after moving and resizing the dashboard, on-screen placement near the display edge, and centered fallback with a hidden dashboard. The initial frame stayed stable after layout. Refocusing Settings preserved its manually adjusted position.

For 3.0.3 all 24 Python tests and native checks passed. Window captures reproduced the old focus ring and verified that mouse selection clears it while Tab navigation retains a visible focus cue. Light and dark views, English and Chinese settings, and wide and narrow workflow and trend layouts were inspected. Login item registration, removal and approval prompts were tested with a simulated service. No real login item was changed and no login cycle was performed.

For 3.0.4, a simulated macOS login launch event started the signed app with no dashboard or Dock icon. Live sampling continued with the existing configuration. Demo checks covered the menu icon, opening the dashboard, restoring a hidden menu preference, reopening the running app and a normal manual launch. No logout or restart of macOS was performed.

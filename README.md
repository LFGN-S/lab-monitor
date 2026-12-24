# Lab Monitor 3.0

A read-only native macOS dashboard for Linux servers over the system OpenSSH client. The SwiftUI app owns a bundled Python worker. They exchange JSON over inherited private pipes. There is no web server, browser dashboard, local TCP port or separate background installation.

## Use

Open Lab Monitor.app. Choose **Settings** with ⌘, or the sidebar gear. Closing the dashboard keeps sampling active. Use the Dock or menu bar to reopen it and ⌘Q to stop.

- **Servers** saves multiple profiles. Use the lower-left selector to monitor one at a time. Switching pauses sampling and alerts on the previous host. Remote work continues. A test uses a fresh connection and a disposable database without running a directory scan.
- **General** controls language, theme, detail zoom, landing page and menu bar. System language selects Simplified Chinese for Chinese locales and English otherwise. Zoom shortcuts are ⌘+, ⌘− and ⌘0.
- **Monitoring** offers 15, 30, 60, 120 or 300 second samples, manual or periodic directory scans, 1/3/7 days of history and notification preferences. Apply sampling changes explicitly. Shortening retention prunes older samples during subsequent collection. Inactive profiles are not sampled or pruned. Notification delivery depends on macOS permission and Focus.
- **Processes** shows active personal processes, Snakemake progress, expandable process details, commands and up to 100 recent workflow outcomes. Sampling can miss short jobs. Restricted process visibility limits attribution. RSS can count shared pages more than once.
- **Trends** uses recorded sampling intervals to identify gaps. Statistics use full samples before reducing plotted points. Compare GPU pairs by device UUID. A missing reading is distinct from idle.

## Connections

Enter a host or explicit SSH alias. The picker suggests simple literal Host entries in the user's main SSH configuration. Type other aliases directly. OpenSSH evaluates its configuration including included files and jump hosts. Use trusted configurations only. A blank port and login use SSH defaults. A private key stays in its original location. The app stores only its path. Unlock protected keys in the user's SSH agent. Password and interactive MFA prompts are not handled by the background worker.

Hosts require trusted keys. For a new host, copy the verification command from Settings, independently verify the fingerprint with the administrator in Terminal, then repeat Test Connection. A changed or revoked key stops automatic retries. Network failures back off up to 15 minutes. Manual refresh is available with ⌘R.

By default the monitored user is the SSH login. A different user is resolved via getent when available. Blank storage path uses the home volume. A zero alert setting generates an initial absolute GiB threshold from the measured usable capacity, capped at 500 GiB. Subsequent alerts compare free space in GiB. For large shared directories, manual scanning avoids periodic recursive du runs.

The remote host needs Bash, Linux procfs and compatible ps/coreutils. Python 3 enables per-process tick deltas. Disk probing uses timeout and df. NVIDIA GPU sampling uses timeout and nvidia-smi. GPU device visibility and driver failures can limit detection. A disk or GPU failure can leave the rest of a sample usable. No agent is installed on the remote host.

## Data and upgrades

The app keeps private config.json and history/<profile UUID>.db under the user's Library/Application Support/Lab Monitor folder. Keep this directory private. Data may include host details, process arguments, paths and workflow error excerpts. Editing connection scope saves a separate profile. Removing a profile keeps its database on disk. Changing a credential path or display name preserves the profile. Changes in observed host, login, user or volume pause collection to avoid mixed data.

On first launch, a single identifiable 2.x profile is imported from the original project or application support database. Migration uses SQLite backup and integrity checks and leaves the source intact. The prior desktop mount default and 500 GiB threshold are retained. CPU, memory, disk, scan cache and workflow history are copied. Legacy GPU indices have no UUID, so GPU history starts with the first new sample. A legacy database with ambiguous profile ownership is not merged automatically.

## Build and checks

Use a current macOS SDK with SwiftUI, Charts and Observation support, Xcode command line tools, librsvg, CPython 3.13 and PyInstaller 6.22.3. Build to a fresh destination, quit the old app and replace it after verifying the signature. Local builds are ad hoc signed for the build machine, with no Developer ID notarization.

```sh
python3 -m venv .venv
.venv/bin/python -m pip install pyinstaller==6.22.3
.venv/bin/python -B test_monitor.py
PYTHON="$PWD/.venv/bin/python" ./build.sh "$PWD/dist/Lab Monitor.app"
codesign --verify --strict --deep "dist/Lab Monitor.app"
open -n "dist/Lab Monitor.app" --args --demo
```

Demo mode uses simulated data, isolated temporary history and no SSH or notifications. The offline suite covers migration, identity isolation, authentication errors, retry timing, sampling, GPU identities, retention, workflow tracking and private worker communication.

Release verification included an offline migration comparison against the original SQLite records, a live read-only connection test and native visual checks in English and Chinese with light and dark appearances. Eight-card history and failures were simulated. Live verification used one dual-GPU Linux host.

# NAS Cockpit – technical notes

Native iOS/iPadOS app (iOS 26+, Swift 6, SwiftUI) for managing several Synology NAS (DSM 7.2+) at once.
The architecture is described in [Architekturplan.md](Architekturplan.md) (German);
what is still planned is in [ROADMAP.md](../ROADMAP.md).

## Structure

```
NASCockpit.xcodeproj    App target (iPhone + iPad, Mac disabled), shared scheme
Widgets/                Widget extension (reads only the app-group status cache)
App/                    Entry point, ConnectionManager, navigation, onboarding, add-server flow, prompts
Config/Info.plist       ATS exception for HTTP in the local network / VPN (merged with the generated plist)
Packages/Core/          Local Swift package
  Domain/               Platform-neutral models, ServerBackend + CredentialProvider protocols,
                        OperationCenter (write queue: sequential per NAS, parallel across NAS)
  Networking/           PinnedTransport (ephemeral URLSession per NAS), SPKI pinning, address selection
  SecurityKit/          Keychain (foreground + background copy), app lock, Face ID gate
  Persistence/          SwiftData profiles, app-group status cache
  SynologyBackend/      DSM client: catalog, login/OTP/device token, re-login, endpoints, mapping
  ProxmoxBackend/       Proxmox VE client: ticket/TOTP, API token, OpenID Connect, tasks, mapping
    BackupServer/       Proxmox Backup Server on the same connection layer
  DemoBackend/          MockBackend for demo mode, previews and screenshots
  DesignSystem/         Tiles, usage bars, formatting, operation status and activity sheet
  DashboardFeature/ PackagesFeature/ UpdatesFeature/ ContainersFeature/ LogsFeature/
  ControlPanelFeature/ FilesFeature/ BackupFeature/ SnapshotsFeature/ InboxFeature/ SecurityAdvisorFeature/
  VirtualMachinesFeature/   VMs and containers (Proxmox) / Virtual Machine Manager (DSM)
```

`SecurityKit` is named that way because a module called `Security` would shadow Apple's framework.

## Build & test

Open `NASCockpit.xcodeproj` in Xcode and run the `NASCockpit` scheme, or from the command line:

```bash
xcodebuild -project NASCockpit.xcodeproj -scheme NASCockpit -destination 'platform=iOS Simulator,name=iPhone 18 Pro' build
```

```bash
cd Packages/Core && xcodebuild test -scheme Core-Package -destination 'platform=iOS Simulator,name=iPhone 18 Pro'
```

In the simulator, saved passwords need Face ID enrolled (Features → Face ID → Enrolled), because the
Keychain items require user presence.

## Certificates

- `PinningDelegate`: a certificate iOS trusts is always accepted. Otherwise the pinned SPKI must match (TOFU),
  or the certificate is publicly trusted for the name the user trusted (`trustedCertificateName`). That name is
  stored when the confirmed certificate validates against the system roots for its own subject
  (`CertificateFingerprint.publicName`), e.g. a Let's Encrypt certificate reached by IP address. DSM renews
  those with a new key every few months; matching the name avoids a "certificate changed" prompt each time.
- The name is stored inside the existing `pinnedSPKI` field as `spki|name` (`PinStorage`), so the CloudKit
  schema needs no new field. Builds before this read such a value as a changed key and ask once.
- Edit Server (context menu or the server's ⋯ menu): name, colour, addresses, account/password (password
  accounts only), and "Forget Certificate". Changed connection details reconnect the server.

## Status

Phase 1 "Fundament": multi-address selection, TLS with SPKI pinning (TOFU), Keychain, login with OTP and
device token, single shared re-login on 106/119, stop on 407, overview, dashboard with live charts,
packages, aggregated updates, logs with filter/search/export, demo mode, optional app lock.

Phase 2 "Schreiben":
- Packages: update, start, stop (confirmation names the action and the NAS).
- Bulk updates: multi-select in Updates, one sheet grouped by NAS, one Face ID; sequential per NAS,
  parallel across NAS. DSM updates are never part of a bulk selection.
- DSM update: single item only, Face ID, restart warning. The connection goes to `rebooting`, polls with a
  growing interval (10 s → 60 s, 45 min deadline) and signs in again by itself; the tile shows "Restarting…".
- Container Manager: containers and Compose projects; start/stop/restart containers, logs (search, export);
  projects start/stop/rebuild only.
- Writes are never retried. A 105 hides the action for that NAS without a re-login. Destructive actions
  always ask for Face ID, independent of the app lock. An Activity sheet lists running and finished
  operations; the app asks iOS for background time while operations run.

After phase 2:
- HTTP per address, only for hosts in the home network or a VPN (private IPv4, Tailscale 100.64/10 and
  `*.ts.net`, link-local, IPv6 ULA, `.local`, names without a dot). Public hosts are refused for HTTP in the
  add-server form, the request builder and the transport. Existing profiles stay HTTPS.
- Control Panel: DSM automatic update policy, users (disable with Face ID / enable; never the account the
  app signs in with), who is signed in now, SSH on/off, restart and shut down (Face ID).
- File Station (pulled forward from phase 3): browse shared folders, copy or move single files and folders
  with a folder picker, create folders. Existing items in the destination are skipped, never replaced.
- Hyper Backup: tasks with destination, last result, last and next run and live progress; "Back Up Now"
  and "Cancel Backup" with confirmation. The app only starts or cancels; the backup runs on the NAS.
  Each destination is checked (cached for a minute) and shown as "Destination offline". A start is refused
  while the destination is offline, and a run that ends right after the start is reported as an error
  (alert plus a note on the task page).
- Snapshot Replication: snapshots per shared folder (newest first, locked / immutable / scheduled), "Take
  Snapshot Now" with an optional description; replication plans with direction, last and next sync and live
  progress, "Sync Now" on the sending NAS. Shares without snapshot support are left out.
- UI pass: coloured icon badges, gauge rings on tiles and a hero card per NAS, overview summary pills,
  user detail page with an explicit "Disable/Enable Account" button (plus swipe and context menu).
- Logs: System, Connections and Hyper Backup as separate sources. Without `logtype` DSM returned only one
  category (seen: certificate entries); the app now sends `logtype=system|connection` as plain strings
  (like open-source clients) and steps down to JSON values, `logtype` only and finally paging only when DSM
  answers with an API error (seen: 5017). Level and date are filtered on the device.
- Hyper Backup log (`SYNO.SDS.Backup.Client.Common.Log`): all tasks, or one task from its detail page
  (matched by the "[Local][Task]" / "[Network][Task]" prefix).

Known limitation: signing in again after a DSM restart reads the password from the Keychain, which needs
user presence. If the app was in the background for the whole restart, the user may have to tap
"Try again" once the NAS is back.

### Wake-on-LAN

- "Wake Up" appears when a server is not reachable and has a MAC address. The app sends the magic packet
  (UDP ports 9 and 7, three times) to the known subnet broadcast, `x.y.z.255` of each LAN address,
  255.255.255.255 and the LAN address itself, then reconnects every 10 s for up to five minutes.
- Synology fills in the MAC address and broadcast on connect (`SYNO.Core.System` `info`, `type=network`, UNVERIFIED);
  for Proxmox it is entered by hand. VPN addresses are skipped: a sleeping server is not in the VPN.
- iOS only sends broadcasts with the `com.apple.developer.networking.multicast` entitlement, which has to be
  requested from Apple. Without it only the direct packet leaves, and the app says so.

### iCloud sync

- The SwiftData profile store syncs through the private CloudKit database `iCloud.com.nascockpit.app`
  (Settings → iCloud Sync, on by default, applies after a restart).
- Synced, end-to-end encrypted (`allowsCloudEncryption`): name, addresses, user name, pinned certificate, MAC address.
  Synced in the clear: colour, icon, order, notification choices.
- Never synced: passwords, API tokens, the 2FA device token (Keychain, `ThisDeviceOnly`), and the per-device
  choices "save password" and background refresh (`DeviceProfileSettings` in UserDefaults).
  A profile from another device asks for the password once ("Sign In").
- The same NAS added on two devices (same backend, user and one shared address) merges into the profile with the
  smaller UUID on every device; the other's addresses are added and its Keychain items renamed.
- Conflicts: the last change wins (CloudKit default). Debug builds use the CloudKit development environment;
  before a TestFlight or App Store build, deploy the schema to production in the CloudKit console.

### Must be verified against a real DSM

Marked `UNVERIFIED` / `TODO(verify)` in `DSMEndpoints.swift`, `DSMWriteEndpoints.swift` and
`DSMConnection.swift`:
- Read: login `session` name, `SYNO.Core.Package.Server` for available updates, `SYNO.Core.Upgrade.Server`,
  `SYNO.Core.SyslogClient.Log` parameters.
- Packages: `SYNO.Core.Package.Control` start/stop (`id`), `SYNO.Core.Package.Installation` upgrade
  (`name`, `blqinst`) and `status` (`task_id`).
- DSM update: calls as DSM 7's Admin Center sends them. `SYNO.Core.Upgrade` `basic_status` (v1; "ready_upgrade"
  means DSM already downloaded the update, then the download is skipped), `SYNO.Core.Upgrade.Server.Download`
  `start` (`target="update"`, `need_auto_smallupdate=true`) and `progress` (`need_download_target=true`),
  `SYNO.Core.Upgrade` `start` (v1, `force=true`, `type="server"`; the old `updateType` got error 101). Still
  open: the shape of the download progress and how DSM behaves during the installation phase before the restart.
- Container Manager: `SYNO.Docker.Container` list/start/stop/restart (JSON-encoded `name`),
  `SYNO.Docker.Container.Resource`, `SYNO.Docker.Container.Log`, `SYNO.Docker.Project` list/start/stop/build
  (JSON-encoded `id`).

- Control Panel: `SYNO.Core.Upgrade.Setting` get/set (`autoupdate_enable`, `autoupdate_type`, `schedule`),
  `SYNO.Core.User` list/set (`expired`), `SYNO.Core.Terminal` get/set (`enable_ssh`, `ssh_port`),
  `SYNO.Core.CurrentConnection` list, `SYNO.Core.System` reboot/shutdown.
- Hyper Backup: `SYNO.Backup.Task` list (`additional`, `task_list`, status and result words), `backup`
  (`task_id`), `cancel` (`task_id_list`). Mapping is lenient; unknown words show as "Unknown".
  Destination check: `status` with `task_id` and `blOnline=true`; the app looks for an `…online…` flag or
  words like "offline" / "unavailable" in the state fields. Field names are guessed: if a real DSM answers
  differently, the status simply stays unknown and nothing is blocked.
- Snapshot Replication: `SYNO.Core.Share.Snapshot` list (v2, plain `name`, `limit=-1`) / create (`snapinfo`
  JSON), `SYNO.DR.Plan` list (`additional`) / sync (`plan_id`, `nowait`, `is_send_encrypted`), shapes from
  the open-source synology-api library.
- Logs: which `SYNO.Core.SyslogClient.Log` parameters DSM 7.2 accepts (`logtype` values, plain vs. JSON).
- Hyper Backup log: `SYNO.SDS.Backup.Client.Common.Log` list (`offset`, `limit`, `filter_keyword`,
  `filter_date_from/to`; `log_list` with `event`, `level`, `time`, `user`).
- File Station follows the official API guide (List v2, CopyMove v3, CreateFolder v2, Rename, Search, Download and
  Upload v2) but is not yet tested against a real NAS either.
- UPS, certificates, Auto Block, Task Scheduler, storage pool progress, container details, images and networks:
  see "Administration (DSM)" below.

The JSON fixtures in `Tests/SynologyBackendTests/Fixtures` are synthetic and should be replaced with
anonymized real responses.

Next (phase 3 "Hintergrund & Dateien"): opt-in background refresh, local notifications, widgets, File Station
uploads/downloads with background transfers. Localization (German) is still open; all UI strings are English source strings.

Phase 3 "Hintergrund" (first part):
- Background refresh, opt-in per NAS (Settings → Background Refresh & Notifications). A `BGAppRefreshTask`
  signs in with the background Keychain copy, reads status, updates and containers, writes the status
  cache, reloads the widgets and signs out. Read-only. A sign-in or certificate failure pauses the refresh
  for that NAS until the user signs in in the app (never a second attempt, so Auto Block is not triggered).
- Local notifications from `HealthEventDetector` (Domain): storage problems, new package updates, DSM
  update, container exited with a code ≠ 0, Hyper Backup run failed or finished with skipped files. Each
  reports once; the five types can be switched per NAS. "NAS offline" is never reported.
- Notification options (app-wide): volume warning level (80–95 %, default 90 %) and quiet hours, during
  which notifications arrive silently (`.passive`) instead of being held back.
- Tapping a notification opens its NAS; the widgets open their NAS or the updates list
  (`nascockpit://server/<uuid>`, `nascockpit://updates`).
- Widgets: small "NAS Status" (pick the NAS by editing the widget) and medium "Open Updates" across all
  NAS. Without background refresh they show what the app saw last.
- App and widget share the app group `group.com.nascockpit.shared` (entitlements in `Config/`). On a real
  device the group has to exist for the development team; Xcode's automatic signing registers it.

- Notification inbox (sidebar → Notifications): DSM's own notification list (`SYNO.Core.DSMNotify`,
  `action=load`, read-only) of all connected NAS in one list, grouped by day, with a "problems only"
  filter and a detail sheet. DSM sends an event tag plus template variables, not text; the app has its
  own titles for the tags seen so far (`DSMNotifyEndpoints.swift`) and shows unknown tags in a readable
  form. Built against a response captured from a real DSM 7; add titles as new tags turn up.

Notification diagnostics (Settings → Background Refresh & Notifications → NAS): permission state,
Background App Refresh state, Low Power Mode, "Send Test Notification" (arrives after 5 s) and "Check Now",
which runs the same detection as the background refresh over the open connection. iOS runs the background
task only every few hours at best, not at all in Low Power Mode, and only after it learned the usage pattern
of a freshly installed build. The background run keeps a 15 s budget per NAS so iOS does not end it early.

File Station: delete files and folders (recursive, `SYNO.FileStation.Delete` start/status, Face ID, confirmation).
File names are shown in full.

File Station transfers:
- A tap loads the file and shows it in Quick Look (question first above 100 MB); "Share…" opens the share sheet,
  a folder arrives as ZIP. Temporary copies live in `tmp/FileStation`, which is emptied once per launch.
- Uploads come from the photo picker (original format, no access to the photo library) or the Files app. The
  multipart body is written to disk first and streamed from there, so a file needs its size in free space.
  They run in the operation queue and can be cancelled. When a name is taken, the app asks: keep both, or replace
  (Face ID). Without permission to replace, `overwrite` is left out so that DSM rejects an existing file;
  `overwrite=false` would skip it and report success.
- Transfers use a second `URLSession` with the same pinning delegate and no 5-minute limit. It is not a background
  session: long transfers need the app to stay open.
- "Properties" (context menu) reads `SYNO.FileStation.List` getinfo. A missing item comes back as "success" with a
  `code` in its entry. Folder size (`SYNO.FileStation.DirSize`) and MD5 (`SYNO.FileStation.MD5`) are tasks on the NAS
  without a time limit; closing the sheet stops them. Permissions are shown, not changed.
- The search runs on the NAS (`SYNO.FileStation.Search`), returns at most 500 matches and stops after 60 s.

### Work that goes on in the background

Uploads, downloads and package updates go on while another app is in front (`ContinuedWork`, kinds with
`OperationCenter.Kind.continuesInBackground`). One `BGContinuedProcessingTask` covers everything that is running; iOS
shows it as a Live Activity with progress and a stop button.

- Why not a background `URLSession`: the transfers keep their connection rules (certificate pin, one new sign-in, the
  queue per NAS), and no request with a session ID is stored outside the app. The price: closing the app in the app
  switcher ends the transfers.
- iOS accepts the request only while the app is on screen. It is sent two seconds after an operation has started, so small
  files never show up there. If iOS refuses, the app has about 30 seconds (`beginBackgroundTask`), as for every other action.
- iOS ends a task without progress. Where the NAS reports none (a folder is zipped while it is sent), elapsed time stands in.
- "Stop" in the Live Activity cancels transfers. A package update that is already running on the NAS goes on.
- While the task runs, the app reads the status of the NAS every five minutes, so DSM does not end the idle session in the
  middle of a queue. Signing in again would need Face ID.

### Proxmox VE

A second adapter (`ProxmoxBackend`) behind the same `ServerBackend` protocol. Add a server of type
"Proxmox VE" (port 8006, HTTPS only, self-signed certificates pinned by SPKI like DSM).

- Sign-in: password (+ TOTP at every sign-in, PVE has no "remember device"), API token
  (`user@realm!name` + secret, created under Datacenter → Permissions → API Tokens, privilege separation
  off or with its own permissions) or OpenID Connect. OpenID runs in an `ASWebAuthenticationSession`
  (passkeys work); the app passes `nascockpit://oidc` as redirect URL, so this URI has to be allowed for the
  Proxmox client in the identity provider. After the browser sign-in the app offers to create an API token
  for the account (`POST /access/users/{user}/token/{name}`, privsep 0), stored in the Keychain, so later
  sign-ins and background refresh need no browser. Tickets are renewed after an hour; a 401 triggers exactly
  one re-login.
- Virtual Machines: all guests of the cluster (`/cluster/resources?type=vm`), grouped by node; start,
  shut down (ACPI), stop, reboot with confirmation; each action waits for its task (`/tasks/{upid}/status`).
  Templates and locked guests are read-only. A 403 hides the action for that host.
- Dashboard: node status, storages (plus the root file system) as volumes, disks with SMART summary,
  network throughput from `rrddata`.
- Backups: vzdump jobs (`/cluster/backup`) with schedule, next run and the last result taken from the
  vzdump task history of the node(s); "Back Up Now" replays the job's settings through `/nodes/{node}/vzdump`,
  "Cancel" stops the running task of this job only. Proxmox does not say which job a task belongs to, so the app reads the
  command from the first lines of each task's log and compares guests, storage and settings (`VzdumpCommand`). A task
  that fits no job, such as a backup of a single guest, only shows up in the task list. A job without a fixed node starts on every online node, because each node only
  backs up its own guests. `job-id` is left out: Proxmox accepts it from `root@pam` only. The backup log is the vzdump
  task list.
- Backups of one guest: the content of every storage that accepts backups (`/nodes/{node}/storage/{storage}/content`
  with `vmid`), asked at the same time; storages that do not answer are named. "Back Up Now" sends what the web
  interface sends (`vmid`, `storage`, `mode`, `compress=zstd`, `notes-template`, `protected`) and always `remove`: it is on
  by default and would delete older backups by the rules of the storage. Turning it on needs Face ID. The app only waits
  until the task has started. Restore, delete and protect stay in the web interface.
- Tasks: `/nodes/{node}/tasks?source=all` of all online nodes, merged by start time, for the host or for one guest
  (`vmid`). The log (`…/tasks/{upid}/log`) opens at its end, follows a running task, and can stop it. Proxmox VE counts
  the `start` of a log from 0, the Backup Server from 1. A task that ends with `WARNINGS` counts as done.
- Notifications about guests and nodes: the background refresh remembers which guests ran. If one is stopped now, it
  looks for a task that explains it (stop, shutdown, reboot, suspend, rollback, migrate …, `explainedStops`); only
  without one it reports the guest. Locked guests and guests on an offline node wait for the next look. Without
  `Sys.Audit` the task list only has the account's own tasks. Nodes come from `/nodes`.
- Host updates: `GET /nodes/{node}/apt/update` in the aggregated Updates list, "Check for Updates" runs
  `apt update` on the host. The Proxmox API has no call that installs updates, so they are listed only
  (notified by the background refresh like package updates) and installed in the host shell.
- Restart after a kernel update: Proxmox has no "restart required" flag. `GET /nodes/{node}/apt/versions`
  (`Sys.Audit`) lists the running kernel and all installed ones; if the newest installed kernel is newer than the
  running one, the dashboard and the Updates list say "Restart needed" and offer the restart (Face ID). Read every
  five minutes at most. "Ignore Until the Next Kernel" is stored per server on the device (`IgnoredKernel`), for
  hosts pinned to an older kernel (`proxmox-boot-tool kernel pin`), which the API does not show. The background
  refresh notifies once per kernel. Not covered: other reasons for a restart (CPU microcode), self-built kernels
  and other nodes of the cluster.
- Host: restart and shut down (`/nodes/{node}/status`), the app waits for the host to come back.
- Logs: journal (`/nodes/{node}/syslog`), sign-ins (`service=pvedaemon`) and tasks.
- Open Shell: the host page and every running guest offer "Open Shell", which hands `ssh://user@host:port`
  to an external terminal app (WebSSH, Termius, Blink, Prompt …). Settings → Terminal App sets user, port
  and the link template for apps with their own scheme. Guest addresses come from the QEMU guest agent
  (VMs) or the container's interfaces.
- Console (containers, "Open in NAS Cockpit"): `POST …/lxc/{vmid}/termproxy` returns a ticket and a port, `…/vncwebsocket` with both opens the
  WebSocket. First message `user:ticket\n`, answer `OK`; then `0:<bytes>:<data>` for input, `1:<columns>:<rows>:` for the
  size and `2` every 30 s, raw terminal output comes back (`PVEConsole`, protocol read from the sources of `pve-xtermjs`
  and `pve-container` 6.1, UNVERIFIED on a real host). Proxmox runs the session in `dtach`: it goes on without the app and
  is shared with the web interface. The app disconnects when it goes to the background and asks for Face ID to connect
  again. Needs `VM.Console`; API tokens need an up-to-date Proxmox VE 9. The page is pushed, not a full-screen cover, so the app's lock
  screen lies above it. The terminal itself is SwiftTerm, used only in `ConsoleTerminal.swift`.
- Update… (containers): `GET …/lxc/{vmid}/config` tells the system (`ostype`) and the notes. Helper-Scripts are recognized
  by their tag or the link in the notes and get `update`; other systems get their package manager, unknown ones no button
  (`GuestUpdateMethod`). Takes a snapshot if wanted, opens the console and offers the command, which "Run" sends. Not sent
  by itself: the console may ask for a login or still show another program, and only the user can see that.
- Open via Host (containers, under "Open in Terminal App"): copies `pct enter <id>` to the clipboard and opens the Proxmox host in the
  terminal app; the user pastes the command after the login. No SSH server or password is needed in the
  container. On another cluster node the command becomes `ssh -t <node> pct enter <id>`, for a non-root
  SSH user it starts with `sudo`. The first tap explains this; "How does this work?" explains it in full.
  An ssh:// link cannot carry a command, so the paste step stays.
- Snapshots (VMs and containers): list, take (name, description, RAM state for running VMs), roll back
  and delete via `…/{qemu|lxc}/{vmid}/snapshot`; each waits for the task. Roll back and delete need Face ID
  or the passcode. Names follow Proxmox' rules (letter first, `[A-Za-z0-9_-]`, 2–40 characters).
- Updates: "Install via Shell" in the update list copies `apt update && apt full-upgrade` (with `sudo` for a
  non-root SSH user) and opens the host in the terminal app; the API itself cannot install packages.
- Backup jobs: `cluster/backup` returns `prune-backups`, `performance` and `fleecing` as objects; they are
  turned back into property strings for "Back Up Now" (`vzdump`).

Must be verified against a real host: the exact `NeedTFA` / `tfa-challenge` login shape, `next-run` in
`/cluster/backup`, `/lxc/{vmid}/interfaces`, and which vzdump job settings a given PVE release accepts in
`/nodes/{node}/vzdump`. The fixtures in `Tests/ProxmoxBackendTests/Fixtures` are synthetic.

### Proxmox Backup Server

Server type "Proxmox Backup Server" (`ProxmoxBackupBackend`, port 8007, HTTPS only). It shares the connection layer
with Proxmox VE; `PVEProduct` holds the differences (cookie `PBSAuthCookie`, header `PBSAPIToken=user@realm!name:secret`,
TOTP challenge). The node is always `localhost`.

- Sign-in: password (+ TOTP), API token or OpenID Connect. Tokens of the Backup Server have no rights of their own:
  the token the app creates after a browser sign-in gets the role `Admin` on `/` (`PUT /access/acl`), limited by the
  user's own rights. If that fails, the app deletes the token again.
- Signing in as root (both Proxmox products) shows how to create a dedicated user with a token. Each step links to its
  page in the web interface (`ProxmoxWebPage`): `#pbsAccessControlPanel:users`, on Proxmox VE the state in the fragment
  plus `?mobile=0`. The page IDs come from the web interfaces' source; an unknown one opens the start page.
- Dashboard: host status, datastores and root file system as volumes, disks. The disk list reads SMART values, so it
  is fetched once an hour at most.
- Datastores: usage, deduplication, estimated date when full, maintenance mode, namespaces, backup groups and their
  backups with size, protection, encryption and verification state. "Verify" checks one backup or a whole group
  (`POST /admin/datastore/{store}/verify`; a group skips backups verified in the last 30 days). The app only waits
  until the server has accepted the task.
- One backup: protect it (`PUT …/protected`), edit its comment (`GET`/`PUT …/notes`; the list only has the first line, so
  the whole text is read before editing) and delete it (`DELETE …/snapshots`, confirmation and Face ID, never while it is
  protected). A 403 is shown but does not hide the action, because rights differ between datastores and owners.
- Jobs: verify, prune, sync and garbage collection with last result and next run; run now and cancel. Starting a prune
  job deletes backups, so it needs Face ID.
- Left out on purpose: deleting whole groups, creating or changing jobs, datastores, namespaces, users and remotes, tape
  backup, and browsing files inside a backup. That stays in the web interface.
- Task logs (`GET /nodes/localhost/tasks/{upid}/log`): opened from a job or from the task list. The app loads the last 500
  lines, earlier ones on request, and follows a running task every three seconds.
- Logs: journal, sign-ins and the task list. Host updates and "Restart needed" work as on Proxmox VE.
- Notifications: failed jobs use the "Failed Jobs" switch (the same setting as failed backups).

Read from the 3.2 source, not yet tested against a real server: everything above, and in particular the OpenID sign-in,
push sync jobs and unplugged removable datastores (both since 3.3). The fixtures are synthetic.

### Security Advisor (DSM)

Detected through `SYNO.Core.SecurityScan.Status`; the server page gets a "Security Advisor" section.

- Overview: overall result (safe, info, out of date, warning, risk, danger), last scan, "x of y checks passed"
  and one row per category (malware, system, security settings, accounts, network, updates) with its failed
  checks per level. "Info" counts as a note, not as an issue.
- Findings: the failed checks from `rule_get` (`items=ALL`), most severe first. DSM names rules with UI string
  keys, so the app shows them in a readable form unless DSM sends real text. Without a usable rule list the
  page shows the counts per category and points to DSM.
- "Scan Now" (removed from the app, it does not work on DSM 7.4; the backend call is still there):
  `SYNO.Core.SecurityScan.Operation` `start` (POST, never retried); when DSM says the method does
  not exist, `specific_start` with `items=ALL`. The scan runs on the NAS; the page polls every 3 s while it
  runs (and for 20 s after the start, until DSM reports it) and shows the progress per category.
  A 105 hides the button for that NAS. The app does not change any Security Advisor settings.
- Status shape (`sysStatus`, `sysProgress`, `lastScanTime`, `startTime`, `items.<category>` with `total`,
  `fail.<level>`, `failSeverity`, `progress`, `runningItem`, `waitNum`) follows the py-synologydsm-api test data
  (DSM 6, used by Home Assistant). `rule_get` and the start call come from the synology-api library without an
  example answer. All three are UNVERIFIED against DSM 7.2.

### Administration (DSM)

All undocumented; parameters and answers come from open-source clients and their recorded DSM 7 responses.

- UPS: `SYNO.Core.ExternalDevice.UPS` `get`. Shown on the dashboard, read every 30 s. Only
  `usb_ups_status_online` is known from a recording; anything with "onbatt" or "lowbatt" counts as a power failure.
- Storage pools: `storagePools` of `load_info` with `progress.step`. The step names are not documented, so the
  app looks for words such as "repair", "expand" or "scrub" and shows "Working" for others.
- Certificates: `SYNO.Core.Certificate.CRT` `list`, read-only.
- Auto Block: `SYNO.Core.Security.AutoBlock.Rules` `list` / `delete` with `type="deny"`. A device whose own address
  is blocked cannot reach DSM, so it can only unblock itself from another address (for example through a VPN).
- Task Scheduler: `SYNO.Core.TaskScheduler` `list` (v3), `run` (exactly v2; v1 reports success without running),
  `get_history_status_list`. DSM confirms only the start of a task.
- Container Manager: `SYNO.Docker.Container` `get`, `SYNO.Docker.Image` `list` / `pull_start` / `pull_status` /
  `delete`, `SYNO.Docker.Network` `list`. Environment values are hidden until tapped and never logged or cached.
  Only images that no container uses can be deleted. A new image is used after the project is rebuilt.
- Notifications: pool activity belongs to "Storage Problems". UPS and certificates (in use, less than 14 days left)
  are app-wide switches in `UserDefaults`, so no CloudKit field is needed.

### Synology Virtual Machine Manager

Detected through `SYNO.Virtualization.API.Guest`; the same Virtual Machines screen lists the VMs with vCPUs
and RAM. Start = `poweron`, stop = `poweroff`, shut down = `shutdown`, reboot = shutdown, wait until the VM
is off, `poweron` (`SYNO.Virtualization.API.Guest.Action`). VMM reports no guest addresses, so there is no
"Open Shell" for these VMs. Unverified against a real NAS.

To trigger a background run while debugging on a device, pause in the debugger and run
`e -l objc -- (void)[[BGTaskScheduler sharedScheduler] _simulateLaunchForTaskWithIdentifier:@"com.nascockpit.app.refresh"]`.

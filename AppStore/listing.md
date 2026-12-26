# App Store listing – NAS Cockpit

Everything to paste into App Store Connect. Generated from `AppStore/metadata` by `AppStore/Tools/make-listing.py` – edit the .txt files there, then run the script again. Character counts in brackets (used/limit). Price, App Privacy and age rating: `AppStore/README.md`.

## Shared

- **Primary category:** Utilities / Dienstprogramme
- **Secondary category:** Developer Tools / Entwickler-Tools
- **Copyright:** 2026 RainerZufall00
- **Languages in this file:** de-DE, en-US

## Deutsch (de-DE)

### Name (11/30)

```text
NAS Cockpit
```

### Untertitel (28/30)

```text
Dein Homelab auf einen Blick
```

### Werbetext (162/170)

```text
Neu: Proxmox Backup Server. Status, Updates, Container, VMs und Backups deiner Synology-NAS und Proxmox-Hosts in einer App. Ohne Konto, ohne Tracking, ohne Relay.
```

### Beschreibung (3933/4000)

```text
NAS Cockpit bringt alle deine Synology-NAS und Proxmox-Hosts in eine native App für iPhone und iPad. Statt dich bei jeder Weboberfläche einzeln anzumelden und auf dem Touchscreen herumzuzoomen, siehst du auf einen Blick, was läuft, was ein Update braucht und welches Backup fehlgeschlagen ist.

ALLE SERVER AUF EINEM BILDSCHIRM
• CPU, RAM und Speicher jedes Servers, Warnungen sofort sichtbar.
• Alle Updates in einer Liste: Pakete, DSM und Proxmox-Host-Updates. Mehrere auswählen und in einem Rutsch installieren – nacheinander pro Server, parallel über alle Server.
• Mitteilungen auf Wunsch: Speicherprobleme, neue Updates, abgestürzte Container, fehlgeschlagene Backups, Stromausfall und ablaufende Zertifikate. Dazu die Mitteilungen von DSM selbst, für alle Server in einer Liste.
• Widgets für den Home-Bildschirm: Serverstatus und offene Updates.
• Wake-on-LAN: einen schlafenden Server aufwecken, die App verbindet sich danach von selbst.
• iCloud-Sync: Deine Server erscheinen auf all deinen Geräten, Ende-zu-Ende-verschlüsselt in deiner eigenen iCloud. Passwörter verlassen das Gerät nie.

SYNOLOGY DSM 7.2 UND NEUER
• Live-Dashboard: Auslastung, Netzwerk, Temperatur, Volumes, Speicherpools, Laufwerke und USV.
• Paket-Zentrum: aktualisieren, starten, stoppen. DSM-Updates mit Neustart-Überwachung.
• Container Manager: Container und Compose-Projekte mit Logs, dazu Images und Netzwerke.
• File Station: ansehen, teilen, hochladen, suchen, umbenennen, kopieren, verschieben und löschen, mit Eigenschaften und Ordnergröße.
• Hyper Backup: Aufgaben, Zielstatus und „Jetzt sichern“. Dazu Snapshot Replication.
• Virtual Machine Manager, Systemsteuerung (Benutzer, SSH, Update-Richtlinie, Zertifikate, gesperrte IPs, Aufgabenplaner, Neustart und Herunterfahren) und Protokolle nach Quelle.

PROXMOX VE
• Anmeldung mit Passwort und TOTP, API-Token oder OpenID Connect – Passkeys funktionieren.
• VMs und Container im ganzen Cluster: starten, herunterfahren, stoppen, neu starten, Snapshots.
• Einzelne Gäste oder ganze Backup-Jobs sofort sichern, vorhandene Backups ansehen.
• Aufgaben mit vollständigem Protokoll, Host-Updates mit Hinweis auf einen nötigen Neustart, Journal.
• Konsole für Container direkt in der App, ohne SSH. Host und VMs öffnen sich in deiner Terminal-App.

PROXMOX BACKUP SERVER
• Datastores mit Belegung, vorhandene Backups und ihr Prüfstatus.
• Prune-, Verify-, Sync- und Garbage-Collection-Jobs mit vollständigem Aufgabenprotokoll.
• Einzelne Backups prüfen, schützen, kommentieren und löschen.

SICHERHEIT ZUERST
Admin-Zugänge zu deinem NAS sind so sensibel wie kaum etwas anderes. Deshalb:
• Zertifikat-Pinning: Selbst signierte Zertifikate funktionieren, ohne die TLS-Prüfung abzuschalten.
• Passwörter, API-Tokens und Zwei-Faktor-Gerätetokens liegen nur im Schlüsselbund dieses Geräts.
• Face ID vor kritischen Aktionen wie Neustart, Herunterfahren oder Löschen – unabhängig von der optionalen App-Sperre.
• HTTP nur im eigenen Netz. Unterwegs empfiehlt sich ein VPN wie WireGuard oder Tailscale.
• Kein QuickConnect, kein Relay, keine Analyse: Die App spricht nur mit deinen eigenen Servern.
• Schreibende Aktionen werden nie automatisch wiederholt. Eine wackelige Verbindung führt also nichts doppelt aus.

KOSTENLOS UND OFFEN
Kein Konto, keine Werbung, kein Tracking, keine In-App-Käufe. Der Quellcode liegt offen auf GitHub. Ohne eigenen Server kannst du alles in der Demo ausprobieren.

GUT ZU WISSEN
• Die App ist auf Englisch.
• Du brauchst ein Synology-NAS mit DSM 7.2 oder neuer, einen Proxmox-VE-Server oder einen Proxmox Backup Server.
• Erreichbar sein muss der Server vom iPhone oder iPad aus, im Heimnetz oder über VPN.

NAS Cockpit ist eine unabhängige App. Sie ist nicht mit Synology Inc. oder der Proxmox Server Solutions GmbH verbunden und wird von ihnen nicht unterstützt. Synology und DSM sind Marken der Synology Inc., Proxmox ist eine Marke der Proxmox Server Solutions GmbH.
```

### Schlüsselwörter (95/100)

```text
NAS,Homelab,Server,DSM,PVE,Docker,Container,VM,Backup,Updates,Monitoring,Selfhosted,Wake-on-LAN
```

### Support-URL

```text
https://rainerzufall00.github.io/NASCockpit/support#deutsch
```

### Marketing-URL

```text
https://github.com/RainerZufall00/NASCockpit
```

### Datenschutzrichtlinien-URL

```text
https://rainerzufall00.github.io/NASCockpit/privacy#deutsch
```

### Neuerungen in dieser Version (2139/4000) – erst ab dem zweiten Update

```text
NEU: PROXMOX BACKUP SERVER
• Dritter Servertyp neben Synology und Proxmox VE: Datastores mit Belegung, vorhandene Backups und ihr Prüfstatus.
• Prune-, Verify-, Sync- und Garbage-Collection-Jobs starten und abbrechen, mit vollständigem Aufgabenprotokoll.
• Einzelne Backups prüfen, schützen, kommentieren und löschen.

SYNOLOGY
• File Station: Dateien ansehen, teilen und umbenennen, aus Fotos oder der Dateien-App hochladen, in Unterordnern suchen. Eigenschaften mit Ordnergröße, Rechten und MD5-Prüfsumme.
• Dashboard: USV und Speicherpools, mit Fortschritt einer Reparatur oder Erweiterung.
• Systemsteuerung: Ablaufdatum der Zertifikate, gesperrte IP-Adressen entsperren, Aufgaben aus dem Aufgabenplaner starten.
• Container Manager: Ports, Ordner und Variablen je Container, Netzwerke, Images laden und aufräumen.

PROXMOX VE
• Konsole für Container direkt in der App, ohne SSH und ohne Terminal-App.
• Container aktualisieren, über die Helper-Scripts oder den Paketmanager, auf Wunsch mit Snapshot davor.
• Einzelne VMs und Container sofort sichern, Speicher und Modus wählbar, und ihre vorhandenen Backups ansehen.
• Alle Aufgaben des Clusters mit vollständigem Protokoll; laufende Aufgaben abbrechen.
• Snapshots, Backups und Aufgaben direkt aus der Liste öffnen: Gast gedrückt halten.
• „Jetzt sichern“ für Backup-Jobs klappt auch mit API-Token und startet im Cluster auf allen Knoten.
• Jeder Backup-Job zeigt nur noch seinen eigenen letzten Lauf, und „Abbrechen“ stoppt nur diesen Job.
• Hinweis, wenn der Host nach einem Kernel-Update neu starten muss.
• Anleitung mit direkten Links, um statt root einen eigenen Benutzer mit API-Token zu verwenden.

FÜR ALLE SERVER
• Übertragungen und Paket-Updates laufen weiter, während du eine andere App nutzt, mit Fortschritt als Live-Aktivität.
• Server nachträglich bearbeiten: Name, Adressen, Konto und Zertifikat.
• Erneuerte Zertifikate öffentlicher Zertifizierungsstellen werden ohne Rückfrage akzeptiert.
• Neue Mitteilungen: Stromausfall, ablaufende Zertifikate, RAID-Arbeiten, ausstehender Neustart, unerwartet gestoppte VMs und Container sowie Cluster-Knoten, die offline sind.
```

## English (U.S.) (en-US)

### Name (11/30)

```text
NAS Cockpit
```

### Subtitle (24/30)

```text
Your homelab at a glance
```

### Promotional Text (158/170)

```text
New: Proxmox Backup Server. Status, updates, containers, VMs and backups of your Synology NAS and Proxmox hosts in one app. No account, no tracking, no relay.
```

### Description (3533/4000)

```text
NAS Cockpit brings every Synology NAS and Proxmox host you run into one native app for iPhone and iPad. Instead of signing in to each web interface and pinching and zooming on a touch screen, you see at a glance what's running, what needs an update and which backup failed.

EVERY SERVER ON ONE SCREEN
• CPU, RAM and storage of every server, with warnings right where you see them.
• All updates in one list: packages, DSM and Proxmox host updates. Select several and install them in one go – one after another per server, in parallel across servers.
• Optional notifications for storage problems, new updates, crashed containers, failed backups, power failures and expiring certificates. Plus DSM's own notifications, for all servers in one list.
• Home Screen widgets for server status and open updates.
• Wake-on-LAN: wake a sleeping server, and the app reconnects on its own.
• iCloud sync: your servers show up on all your devices, end-to-end encrypted in your own iCloud. Passwords never leave the device.

SYNOLOGY DSM 7.2 AND LATER
• Live dashboard: load, network, temperature, volumes, storage pools, drives and UPS.
• Package Center: update, start, stop. DSM updates with restart monitoring.
• Container Manager: containers and Compose projects with logs, plus images and networks.
• File Station: view, share, upload, search, rename, copy, move and delete, with properties and folder size.
• Hyper Backup: tasks, destination status and Back Up Now. Plus Snapshot Replication.
• Virtual Machine Manager, Control Panel (users, SSH, update policy, certificates, blocked IPs, Task Scheduler, restart and shut down) and logs by source.

PROXMOX VE
• Sign in with password and TOTP, an API token or OpenID Connect – passkeys work.
• VMs and containers across the cluster: start, shut down, stop, reboot, snapshots.
• Back up single guests or run whole backup jobs now, see existing backups.
• Tasks with their full log, host updates with a hint when a restart is needed, journal.
• A console for containers right in the app, without SSH. Host and VMs open in your terminal app.

PROXMOX BACKUP SERVER
• Datastores with their usage, existing backups and their verification state.
• Prune, verify, sync and garbage collection jobs with the full task log.
• Verify, protect, comment on and delete single backups.

SECURITY FIRST
Admin credentials for your NAS are about as sensitive as it gets. So:
• Certificate pinning: self-signed certificates work without turning off TLS checks.
• Passwords, API tokens and two-factor device tokens are kept only in this device's keychain.
• Face ID before critical actions such as restart, shut down or delete – independent of the optional app lock.
• Plain HTTP only inside your own network. On the go, use a VPN such as WireGuard or Tailscale.
• No QuickConnect, no relay, no analytics: the app only talks to your own servers.
• Writes are never retried automatically, so a flaky connection can't run an action twice.

FREE AND OPEN
No account, no ads, no tracking, no in-app purchases. The source code is on GitHub. No server at hand? Try everything in the demo.

GOOD TO KNOW
• You need a Synology NAS with DSM 7.2 or later, a Proxmox VE server or a Proxmox Backup Server.
• The server has to be reachable from your iPhone or iPad, at home or through a VPN.

NAS Cockpit is an independent app. It is not affiliated with or endorsed by Synology Inc. or Proxmox Server Solutions GmbH. Synology and DSM are trademarks of Synology Inc. Proxmox is a trademark of Proxmox Server Solutions GmbH.
```

### Keywords (98/100)

```text
nas,homelab,server,dsm,pve,docker,container,vm,backup,updates,monitor,selfhosted,wake on lan,admin
```

### Support URL

```text
https://rainerzufall00.github.io/NASCockpit/support
```

### Marketing URL

```text
https://github.com/RainerZufall00/NASCockpit
```

### Privacy Policy URL

```text
https://rainerzufall00.github.io/NASCockpit/privacy
```

### What's New in This Version (1991/4000) – only from the second version on

```text
NEW: PROXMOX BACKUP SERVER
• A third server type next to Synology and Proxmox VE: datastores with their usage, existing backups and their verification state.
• Start and stop prune, verify, sync and garbage collection jobs, with the full task log.
• Verify, protect, comment on and delete single backups.

SYNOLOGY
• File Station: view, share and rename files, upload from Photos or the Files app, search subfolders. Properties with folder size, permissions and MD5 checksum.
• Dashboard: UPS and storage pools, with the progress of a repair or expansion.
• Control Panel: certificate expiry dates, unblock IP addresses, run tasks from Task Scheduler.
• Container Manager: ports, folders and variables of each container, networks, pull and clean up images.

PROXMOX VE
• A console for containers right in the app, without SSH or a terminal app.
• Update containers through the Helper-Scripts or their package manager, with a snapshot first if you like.
• Back up single VMs and containers right away, with a choice of storage and mode, and see their existing backups.
• All tasks of the cluster with their full log; stop running tasks.
• Open snapshots, backups and tasks straight from the list: touch and hold a guest.
• Back Up Now for backup jobs also works with an API token, and starts on every node of a cluster.
• Every backup job shows only its own last run, and Cancel stops only that job.
• A hint when the host needs a restart after a kernel update.
• A guide with direct links for using a dedicated user with an API token instead of root.

FOR EVERY SERVER
• Transfers and package updates go on while you use another app, with their progress as a Live Activity.
• Edit a server later: name, addresses, account and certificate.
• Renewed certificates from public authorities are accepted without asking again.
• New notifications: power failure, expiring certificates, RAID work, a pending restart, VMs and containers that stopped unexpectedly, and cluster nodes that are offline.
```

## App Review Information

### Notes (3619/4000)

```text
No account, no login to any service of ours, no user-generated content, no In-App Purchases. The app is a client for servers the user runs at home (Synology NAS, Proxmox VE, Proxmox Backup Server). Because reviewers have no such server, the app has a built-in demo with fictional servers.

PURPOSE AND AUDIENCE
Free companion app for people who run a Synology NAS or a Proxmox VE server at home or in a small office. It shows status, updates, containers, backups and logs of all their servers on one screen and lets them run the usual admin tasks (install updates, start/stop containers and VMs, start a backup). The developer runs no servers; the app only connects to the user's own servers.

HOW TO TEST (no credentials needed)
1. Launch the app and tap "Try the Demo".
2. The overview "All NAS" shows five fictional servers: three Synology NAS (one of them unreachable on purpose), one Proxmox host and one Proxmox Backup Server.
3. Tap "Updates" in the sidebar to see all updates across servers; select some and tap "Update" (simulated).
4. Tap "Home NAS" for its sections: Dashboard, Packages, Containers, File Station, Hyper Backup, Logs and Control Panel.
5. Tap "Proxmox Lab" and "VMs & Containers" to start or stop a guest (simulated). Open the running container "pihole" and tap "Open in NAS Cockpit" for a terminal with a simulated shell; type "help".
6. Tap "Backup Server" to see datastores, backups and jobs of a Proxmox Backup Server.
7. Destructive actions (restart, shut down, delete) ask for Face ID first; in the simulator use Features → Face ID → Matching Face.
8. "Exit Demo" (top right) returns to the welcome screen.
All demo data is generated on the device; nothing is sent anywhere.

PERMISSIONS
- Local Network: to reach the NAS in the user's home network.
- Photos (add only): asked when the user saves a picture or video from the NAS to Photos. Uploads use the system photo picker, which needs no permission.
- Face ID: to unlock saved credentials and to confirm critical actions.
- Notifications (only if the user turns on background refresh in Settings): local notifications about storage problems, new updates, crashed containers, failed backups, power failures, expiring certificates, and stopped VMs or offline nodes of a Proxmox cluster.

EXTERNAL SERVICES
- The user's own Synology DSM, Proxmox VE and Proxmox Backup Server systems, over HTTPS (HTTP is only allowed for private network addresses).
- Apple CloudKit, optional: the user's private database for syncing server profiles (end-to-end encrypted fields). Passwords and tokens are never synced.
- Background App Refresh to check the servers and post local notifications.
- Continued processing (BGContinuedProcessingTask): file transfers and package updates the user has started go on while another app is in front, shown as a Live Activity.
- "Open Shell" opens a third-party terminal app chosen by the user via its URL scheme.
- "Open in NAS Cockpit" (in a container) shows a terminal session of a container on the user's own Proxmox VE server. All commands run on that server; the app downloads and runs no code. It uses the open-source terminal view SwiftTerm (MIT license), which has no network access of its own.
No analytics, ads, tracking or third-party SDKs that collect data.

THIRD-PARTY TRADEMARKS
NAS Cockpit is an independent app and says so on the welcome screen and in the description. It is not affiliated with Synology Inc. or Proxmox Server Solutions GmbH. It uses the public web APIs of DSM, Proxmox VE and Proxmox Backup Server that these products offer to clients. Screenshots show fictional demo servers.
```

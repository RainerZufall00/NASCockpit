# Roadmap

Was für eine vollständige Companion-App für Synology DSM und Proxmox noch fehlt. Stand: 25. Dezember 2026.
Erledigt: Proxmox-Snapshots und Proxmox-Updates über die Shell (nicht mehr in dieser Liste).
Noch an echter Hardware zu prüfen: Snapshots auf Speicher ohne Snapshot-Unterstützung und mit eingeschränkten Rechten.

## Zuerst: an echten Geräten prüfen

Diese Schnittstellen sind aus Fremdquellen abgeleitet und noch nicht an echter Hardware getestet.
Erst prüfen, dann weitere Funktionen darauf aufbauen.

- [ ] Hyper Backup: Zielstatus (`SYNO.Backup.Task` `status` mit `blOnline=true`) gegen DSM 7.2.
- [ ] Hyper Backup: Erkennung, dass ein gestarteter Lauf sofort wieder endet.
- [ ] Synology Virtual Machine Manager: Liste, Start, Herunterfahren, Neustart.
- [ ] Proxmox: Anmeldung mit OpenID Connect (Redirect `nascockpit://oidc` beim Identity Provider erlauben).
- [ ] Proxmox: Anmeldung mit Zwei-Faktor-Code (`NeedTFA` / `tfa-challenge`).
- [ ] Proxmox: Backup-Liste und "Back Up Now" mit echten Jobs, auch mit einem API-Token.
- [ ] Proxmox: einen Gast sofort sichern, Backups je Gast, Aufgaben mit Protokoll, laufende Aufgabe abbrechen.
- [ ] Proxmox: Mitteilung, wenn ein Gast ohne Aufgabe stoppt (z. B. `kill` des QEMU-Prozesses) oder ein Knoten ausfällt.
- [ ] Proxmox: Konsole eines Containers, mit Passwort und mit API-Token, auch auf einem anderen Cluster-Knoten; Menüs der
  Helper-Scripts bei "Update…", `apt` bei anderen Containern; Verhalten nach dem Wechsel in eine andere App.
- [ ] Mitteilungen im Hintergrund auf dem iPhone (iOS entscheidet über den Zeitpunkt).
- [ ] Sicherheitsberater: Status (`SYNO.Core.SecurityScan.Status` `system_get`) gegen DSM 7.2, auch während
  eines laufenden Scans (`sysProgress`, `startTime`, `runningItem`).
- [ ] Sicherheitsberater: Liste der Prüfungen (`rule_get` mit `items=ALL`): Form der Antwort und lesbare Titel.
- [x] Sicherheitsberater: Scan starten. Geht auf DSM 7.4 nicht, der Knopf ist deshalb wieder entfernt.
- [ ] File Station: Hoch- und Herunterladen mit großen Dateien, auch über VPN.
- [ ] Hintergrund: große Übertragung und mehrere Paket-Updates laufen weiter, auch mit gesperrtem iPhone;
  Live-Aktivität mit Fortschritt, „Stopp“ bricht ab. Warteschlange über 15 Minuten (Sitzung von DSM).
- [ ] File Station: Eigenschaften einer Datei, eines Ordners und eines gemeinsamen Ordners, Ordnergröße, MD5.
- [ ] USV (`SYNO.Core.ExternalDevice.UPS`): Statuswort bei Stromausfall. Bekannt ist nur `usb_ups_status_online`.
- [ ] Speicherpool: Wörter in `progress.step` während Reparatur, Erweiterung und Datenbereinigung.
- [ ] Zertifikate, Auto Block und Aufgabenplaner: Listen, Entsperren und "Run Now".
- [ ] Container Manager: Details, Images laden und löschen, Netzwerke.
- [ ] Proxmox: "Restart needed" nach einem echten Kernel-Update, auch mit einem Token, das nur Leserechte hat.
- [ ] Proxmox Backup Server: Anmeldung (Passwort mit TOTP, API-Token, OpenID Connect), Datastores, "Verify", Jobs
  starten und abbrechen, Protokolle, einzelne Backups schützen, kommentieren und löschen. Bisher nur gegen
  nachgebaute Antworten getestet.

## Hoher Nutzen

- [x] **Wake-on-LAN** für Synology und Proxmox: "Wake Up" bei nicht erreichbaren Servern, MAC-Adresse im Profil
  (Synology füllt sie beim Verbinden selbst aus), danach verbindet sich die App bis zu 5 Minuten lang neu.
  - [ ] Am iPhone prüfen. iOS lässt Broadcasts nur mit dem Entitlement `com.apple.developer.networking.multicast`
    zu (bei Apple beantragen). Ohne geht das Paket nur direkt an die IP-Adresse des Servers; die App weist darauf hin.
  - [ ] DSM: `SYNO.Core.System` `info` mit `type=network` (Felder `nif`, `mac`, `mask`) ist UNVERIFIED.
- [ ] **Mehr Mitteilungen**
  - [x] Proxmox: Gast unerwartet gestoppt.
  - [x] Proxmox: Knoten offline.
  - [ ] Synology und Proxmox: Speicher fast voll mit eigener Schwelle je Speicher (eine gemeinsame gibt es).
  - [ ] Hyper Backup: Ziel länger als eine einstellbare Zeit offline.

## Synology

- [x] **File Station**: hochladen (Dateien-App und Fotos), herunterladen, teilen, Vorschau, umbenennen, Suche in
  Unterordnern, Eigenschaften mit Ordnergröße und Prüfsumme.
  - [x] Übertragung fortsetzen, wenn die App in den Hintergrund geht.
- [ ] **Speicher-Manager**
  - [ ] SMART-Schnelltest und erweiterten Test starten, Ergebnis anzeigen.
  - [ ] Datenbereinigung (Scrubbing) starten und Fortschritt zeigen.
  - [x] Stand einer RAID-Reparatur oder -Erweiterung anzeigen, mit Mitteilung.
- [x] **Auto Block**: gesperrte IP-Adressen anzeigen und entsperren.
- [x] **USV**: Zustand, Akkustand und Restlaufzeit, mit Mitteilung.
- [x] **Zertifikate**: Ablaufdatum und Verwendung, mit Mitteilung 14 Tage vorher.
- [x] **Aufgabenplaner**: Aufgaben und letzte Ergebnisse anzeigen, Aufgabe sofort ausführen.
- [x] **Container Manager**: Konfiguration eines Containers, Images laden, aktualisieren und löschen, Netzwerke.

## Proxmox VE

- [x] **Neustart nach Kernel-Update**: Hinweis auf dem Dashboard und unter Updates, mit Mitteilung.
- [x] **Backup pro Gast**: einen einzelnen Gast sofort sichern (`vzdump` mit `vmid`), Ziel-Speicher wählbar.
- [x] **Vorhandene Backups** je Gast auflisten (Speicherinhalt `content=backup`), mit Größe und Notiz.
- [x] **Konsole** für Container in der App, mit "Update…" über die Helper-Scripts oder den Paketmanager.
- [ ] **Speicher**: Zustand der ZFS-Pools, SMART-Werte der Laufwerke, Belegung je Speicher.
- [x] **Aufgaben**: laufende und letzte Aufgaben mit Protokoll, wie unten in der Proxmox-Weboberfläche.
- [ ] **Diagramme pro Gast**: Verlauf von CPU, RAM und Netzwerk (`rrddata` je Gast).
- [x] **Proxmox Backup Server** als eigener Servertyp: Datastores, Belegung, vorhandene Backups, Jobs.

- [x] **Sicherheitsberater** (Synology): Ergebnis des letzten Scans je Kategorie und nicht bestandene Prüfungen.
  - [ ] Mitteilung, wenn ein Scan neue Risiken findet (Hintergrundaktualisierung).
  - [ ] Sicherheitsstatus aller NAS in der Übersicht.

## Für beide Plattformen

- [ ] **Kurzbefehle und Siri** (App Intents): zum Beispiel "Starte VM homeassistant", "Prüfe Updates",
  "Starte Backup". Schreibende Aktionen nur nach Bestätigung.
- [x] **Live-Aktivität** für Übertragungen und Paket-Updates (`BGContinuedProcessingTask`).
  - [ ] Auch für DSM-Updates und Backups.
- [x] **iCloud-Sync** der Serverprofile zwischen iPhone und iPad, Ende-zu-Ende-verschlüsselt. Zugangsdaten
  bleiben im Schlüsselbund des Geräts und werden nicht synchronisiert.
  - [ ] Zwischen iPhone und iPad prüfen: neues Profil, Änderung, Löschen, dieselbe NAS auf beiden Geräten.
  - [ ] Vor TestFlight: CloudKit-Schema in der CloudKit-Konsole nach Production übernehmen.

## Bewusst nicht geplant

Das gehört an den Rechner und würde die App nur größer und angreifbarer machen.

- VM- und Container-Konfiguration ändern (CPU, RAM, Laufwerke, Netzwerk).
- Cluster-Migration, HA-Regeln und Ceph.
- Benutzer-, Gruppen- und Rechteverwaltung.
- Freigabelinks der File Station. Die App ist ein Werkzeug für Admins, nicht für Nutzer.
- Eine Konsole für Proxmox-Host, VMs und Synology. Diese Shells öffnen sich in der Terminal-App der Wahl.
- Deutsche Übersetzung der Oberfläche: vorerst nicht.

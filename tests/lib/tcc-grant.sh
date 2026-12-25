#!/bin/sh
# platform: macOS-only -- grants osascript and System Events assistive access on a disposable 10.9 guest, for the jobs that drive a
#           GUI through System Events (on-mavericks.yml: the Erase job's Disk Utility clicks, the smoke part's Finder rename)
#   usage: tcc-grant.sh WARNING
#          Run as a user who can sudo without a password. When sqlite3 fails, prints
#          "::warning::LINUXFS-TCC-GRANT-FAILED: sqlite3 could not grant assistive access in <TCC.db>; WARNING" and goes on.
#          Exits 0.
# platform: 10.9 grants assistive access per client in the system TCC.db (no .AccessibilityAPIEnabled); run 50494595041
#           failed with "UI elements enabled is false". Schema and admin version 7 MEASURED on a local 10.9.5 Mac.
#           Which client 10.9 checks for osascript under launchctl bsexec is UNVERIFIED, so both are allowed.
set -u
tcc="/Library/Application Support/com.apple.TCC"
sudo mkdir -p "$tcc"
sudo sqlite3 "$tcc/TCC.db" "CREATE TABLE IF NOT EXISTS admin (key TEXT PRIMARY KEY NOT NULL, value INTEGER NOT NULL);
  CREATE TABLE IF NOT EXISTS access (service TEXT NOT NULL, client TEXT NOT NULL, client_type INTEGER NOT NULL, allowed INTEGER NOT NULL, prompt_count INTEGER NOT NULL, csreq BLOB, CONSTRAINT key PRIMARY KEY (service, client, client_type));
  CREATE TABLE IF NOT EXISTS access_times (service TEXT NOT NULL, client TEXT NOT NULL, client_type INTEGER NOT NULL, last_used_time INTEGER NOT NULL, CONSTRAINT key PRIMARY KEY (service, client, client_type));
  CREATE TABLE IF NOT EXISTS access_overrides (service TEXT PRIMARY KEY NOT NULL);
  INSERT OR IGNORE INTO admin VALUES ('version', 7);
  INSERT OR REPLACE INTO access VALUES ('kTCCServiceAccessibility', '/usr/bin/osascript', 1, 1, 1, NULL);
  INSERT OR REPLACE INTO access VALUES ('kTCCServiceAccessibility', 'com.apple.systemevents', 0, 1, 1, NULL);" \
  || echo "::warning::LINUXFS-TCC-GRANT-FAILED: sqlite3 could not grant assistive access in $tcc/TCC.db; $1"
# platform: tccd caches decisions; drop it and System Events so the new rows are read (UNVERIFIED on 10.9)
sudo killall tccd "System Events" 2> /dev/null || true
exit 0

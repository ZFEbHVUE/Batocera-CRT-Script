#!/bin/bash
# Back up your CRT settings and nothing else, also on a v43 CRT install. The system is only read.
# Needs v44/01_tui_helpers.sh, v44/25_restore.sh and v44/26_backup.sh next to it. Run Restore from Backup on v44 afterwards.
here=$(cd "$(dirname "$0")" && pwd)
CRT_ROOT=""; CRT_TTY=""
CRTD=/userdata/system/Batocera-CRT-Script
BASE_DIR=/userdata/Batocera-CRT-Script-Backup
BACKUP_ROOT="$BASE_DIR/BACKUP"; CHECK_FILE="$BASE_DIR/backup.file"
LOG_FILE=/userdata/system/logs/CRT_Backup.log; CRT_LOG="$LOG_FILE"
mkdir -p /userdata/system/logs
# The v44 run log is not here, so events go into the backup log.
log_event() {
  local line="level=$1 module=$2 event=$3"; shift 3
  while [ $# -ge 2 ]; do line="$line $1=$2"; shift 2; done
  printf '%s %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$line" >> "$LOG_FILE"
}
source "$here/v44/01_tui_helpers.sh" && source "$here/v44/25_restore.sh" && source "$here/v44/26_backup.sh" || { echo "Backup files are missing."; exit 1; }
if ! crt_backup_possible; then
  box_center "No finished CRT install was found to back up."; exit 1
fi
crt_backup_menu

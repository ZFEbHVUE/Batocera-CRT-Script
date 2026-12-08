#!/bin/bash
# TEMPORARY beta bootstrap. Change REPO and BRANCH after feat/v44-install-review merges to main.
# Backs up the CRT settings of a v43 install before upgrading. Only the backup code is downloaded,
# into /tmp, and removed afterwards. The installed CRT Script is not touched.
set -euo pipefail

REPO="net-terminal-gene/Batocera-CRT-Script"
BRANCH="feat/v44-install-review"
BASE="https://raw.githubusercontent.com/${REPO}/${BRANCH}/userdata/system/Batocera-CRT-Script/Batocera_ALLINONE"

tmp=$(mktemp -d /tmp/crt-backup.XXXXXX)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/v44"

echo "Downloading the CRT backup tool..."
for f in crt_backup_only.sh v44/01_tui_helpers.sh v44/25_restore.sh v44/26_backup.sh; do
  if ! curl --fail --silent --show-error --location "${BASE}/${f}" | sed 's/\r$//' > "$tmp/$f" || [ ! -s "$tmp/$f" ]; then
    echo "Download failed. Nothing was changed. Check the network and run the command again." >&2
    exit 1
  fi
done

bash "$tmp/crt_backup_only.sh"

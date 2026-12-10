#!/bin/bash
# Backs up the CRT settings of a v43 install before moving to v44:
#
#   bash <(curl -Ls https://raw.githubusercontent.com/ZFEbHVUE/Batocera-CRT-Script/main/scripts/backup-v43.sh)
#
# Options (or environment variables), to test a branch:
#   --repo OWNER/NAME   (CRT_REPO)    default ZFEbHVUE/Batocera-CRT-Script
#   --branch NAME       (CRT_BRANCH)  default main
# Only the backup code is downloaded, into /tmp, and removed afterwards.
# The installed CRT Script is not touched.
set -euo pipefail

REPO="${CRT_REPO:-ZFEbHVUE/Batocera-CRT-Script}"
BRANCH="${CRT_BRANCH:-main}"
while [ $# -gt 0 ]; do
  case "$1" in
    --repo)   REPO="${2:?--repo needs OWNER/NAME}"; shift 2 ;;
    --branch) BRANCH="${2:?--branch needs a branch name}"; shift 2 ;;
    *) echo "Unknown option: $1 (use --repo OWNER/NAME or --branch NAME)" >&2; exit 2 ;;
  esac
done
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

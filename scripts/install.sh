#!/bin/bash
# Batocera-CRT-Script bootstrap: downloads the script folder from GitHub and starts the
# installer that matches this Batocera version.
#
#   bash <(curl -Ls https://bit.ly/batocera-crt-script)
#   bash <(curl -Ls https://bit.ly/batocera-crt-script) --branch some-branch   # test a branch
#
# Options (or environment variables):
#   --repo OWNER/NAME   (CRT_REPO)    default ZFEbHVUE/Batocera-CRT-Script
#   --branch NAME       (CRT_BRANCH)  default main
# NO_TELEMETRY=1 skips the anonymous install counter.
#
# Batocera 43 -> Batocera-CRT-Script-v43.sh, 44 -> Batocera-CRT-Script-v44.sh.
# Newer versions also get the v44 installer: it refuses them, but still offers to remove a CRT install.
# Kept across a refresh: batocera-save-crt-overlay, .install_phase, extra/.scaling_tool_backup.
# The old folder is replaced only once the new one is downloaded and checked.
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

SYSTEM_DIR=/userdata/system
DEST="${SYSTEM_DIR}/Batocera-CRT-Script"
ZIP_URL="https://github.com/${REPO}/archive/refs/heads/${BRANCH}.zip"

# ---- Batocera version -> installer
version_batocera="$(batocera-es-swissknife --version 2>/dev/null || echo unknown)"
major="${version_batocera%%[!0-9]*}"
case "$major" in
  43) TARGET=v43 ;;
  44) TARGET=v44 ;;
  *)
    if [ -n "$major" ] && [ "$major" -gt 44 ]; then
      TARGET=v44
    else
      echo "This Batocera version is not supported by the CRT Script: ${version_batocera}" >&2
      echo "Supported versions: 43 and 44." >&2
      exit 1
    fi ;;
esac
INSTALLER_NAME="Batocera-CRT-Script-${TARGET}.sh"

# ---- Anonymous install counter (CounterAPI.dev V2), increased after a successful install
COUNTERAPI_BASE="https://api.counterapi.dev/v2/Batocera_CRT_Script/batocera-crt-script-${TARGET}"
counter_up() {
  if [ -n "${NO_TELEMETRY:-}" ]; then return 0; fi
  if [ -n "${COUNTERAPI_KEY:-}" ]; then
    curl -m 3 -fsSL "${COUNTERAPI_BASE}/up" -H "Authorization: Bearer ${COUNTERAPI_KEY}" >/dev/null 2>&1 || true
  else
    curl -m 3 -fsSL "${COUNTERAPI_BASE}/up" >/dev/null 2>&1 || true
  fi
}

command -v unzip >/dev/null 2>&1 || { echo "unzip is required but not installed." >&2; exit 1; }

# ---- Download and unpack next to the destination (same disk, so the final move is a rename)
work="$(mktemp -d "${SYSTEM_DIR}/.crt-download.XXXXXX")"
trap 'rm -rf "$work"' EXIT

echo
echo "Downloading Batocera-CRT-Script (${REPO}, ${BRANCH}) for Batocera ${TARGET#v}..."
echo
if ! curl --fail --location --progress-bar \
     --connect-timeout 15 --retry 3 --retry-delay 2 \
     --output "${work}/script.zip" "$ZIP_URL"; then
  echo "Download failed. Nothing was changed. Check the network, the branch name, and run the command again." >&2
  exit 1
fi
echo
echo "Download complete."
echo

if ! unzip -qq "${work}/script.zip" '*/userdata/system/Batocera-CRT-Script/*' -d "${work}/x"; then
  echo "The downloaded archive could not be unpacked. Nothing was changed." >&2
  exit 1
fi
src="$(find "${work}/x" -mindepth 4 -maxdepth 4 -type d -path '*/userdata/system/Batocera-CRT-Script' | head -n1)"
if [ -z "$src" ] || [ ! -f "${src}/Batocera_ALLINONE/${INSTALLER_NAME}" ]; then
  echo "${INSTALLER_NAME} not found in ${REPO} (${BRANCH}). Nothing was changed." >&2
  exit 1
fi

# ---- Keep the files a refresh must not lose
keep="${work}/keep"
mkdir -p "$keep"
for f in batocera-save-crt-overlay .install_phase; do
  if [ -f "${DEST}/${f}" ] && [ ! -L "${DEST}/${f}" ]; then
    cp -a "${DEST}/${f}" "${keep}/${f}"
  fi
done
scaling="${DEST}/extra/.scaling_tool_backup"
if [ -e "$scaling" ] || [ -L "$scaling" ]; then
  if [ ! -d "$scaling" ] || [ -L "$scaling" ]; then
    echo "Scaling tool backup path is not a regular directory; update stopped. Nothing was changed." >&2
    exit 1
  fi
  cp -a "$scaling" "${keep}/scaling_tool_backup"
fi

# ---- Replace the folder
case "$PWD/" in "${DEST}/"*) cd "$SYSTEM_DIR" ;; esac
rm -rf "$DEST"
mv "$src" "$DEST"
if [ -f "${keep}/batocera-save-crt-overlay" ]; then
  cp -a "${keep}/batocera-save-crt-overlay" "${DEST}/batocera-save-crt-overlay"
  chmod 755 "${DEST}/batocera-save-crt-overlay"
fi
if [ -f "${keep}/.install_phase" ]; then
  cp -a "${keep}/.install_phase" "${DEST}/.install_phase"
fi
if [ -d "${keep}/scaling_tool_backup" ]; then
  mkdir -p "${DEST}/extra/.scaling_tool_backup"
  cp -a "${keep}/scaling_tool_backup/." "${DEST}/extra/.scaling_tool_backup/"
fi
find "${DEST}/Batocera_ALLINONE" -name '*.sh' -exec chmod 755 {} +
rm -rf "$work"
trap - EXIT

# ---- Run the installer
INSTALLER="${DEST}/Batocera_ALLINONE/${INSTALLER_NAME}"
echo "Starting ${INSTALLER_NAME}..."
echo
rc=0
"$INSTALLER" || rc=$?
if [ "$rc" -eq 0 ]; then counter_up; fi
exit "$rc"

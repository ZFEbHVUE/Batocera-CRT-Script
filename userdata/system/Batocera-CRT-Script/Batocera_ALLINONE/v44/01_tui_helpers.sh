# Batocera-CRT-Script v44 - step 01: tui helpers
# Terminal UI: colours, framed boxes, centred text and ENTER prompts.
# Every boxed row is exactly BOX_W columns wide. Box text must be plain ASCII:
# padding is computed from character count, so multi-byte characters break the right border.
# Menu input: ask/pick VAR MAX [e|b|d] reads a number 1..MAX until valid (e, b, d: ENTER accepted);
# num VAR MAX MSG reads an integer >= 0 (and <= MAX when MAX is not empty).
RED=${RED:-$'\033[31m'}; GREEN=${GREEN:-$'\033[32m'}; YELLOW=${YELLOW:-$'\033[33m'}; BLUE=${BLUE:-$'\033[1;34m'}
CYAN=${CYAN:-$'\033[36m'}; MAGENTA=${MAGENTA:-$'\033[35m'}; BOLD=${BOLD:-$'\033[1m'}; NOCOLOR=${NOCOLOR:-$'\033[0m'}
BOX_W=80
BOX_IN=74
BOXW=$BOX_W
say_press_enter() { box_center "Press ${BLUE}ENTER${NOCOLOR} to continue..."; }
say_press_key() { box_center "Press ${BLUE}$1${NOCOLOR} to continue..."; }
ok_box() { box_hash; box_center "${GREEN}[OK] $*${NOCOLOR}"; box_hash; }
warn_box() { box_hash; box_center "${YELLOW}[WARNING] $*${NOCOLOR}"; box_hash; }
err_box() { box_hash; box_center "${RED}[ERROR] $*${NOCOLOR}"; box_hash; }
LOG_FILE="${LOG_FILE:-/dev/null}"
type _log_tee >/dev/null 2>&1 || _log_tee() { tee -a "$LOG_FILE"; }
border=$(printf '%*s' "$BOX_W" '' | tr ' ' '#')
_box_plain() {  # strip ANSI colour codes with bash only (busybox sed on the device does not handle \x1B)
  local s="$1" out=""
  while [[ "$s" == *$'\033'* ]]; do
    out+="${s%%$'\033'*}"; s="${s#*$'\033'}"; s="${s#*[A-Za-z]}"
  done
  printf '%s' "$out$s"
}
# Prints boxed rows to stdout only: $1 text (colour codes allowed), $2 align c|l.
# Text longer than BOX_IN is wrapped at spaces onto more rows, never cut; wrapped rows drop colour.
_box_row_one() {
  local s="$1" align="${2:-c}" plain len left right
  plain="$(_box_plain "$s")"; len=${#plain}
  left=0; [ "$align" = c ] && left=$(( (BOX_IN - len) / 2 ))
  right=$(( BOX_IN - len - left ))
  printf '## %*s%b%*s ##\n' "$left" '' "$s" "$right" ''
}
_box_row() {
  local s="$1" align="${2:-c}" plain rest cut
  plain="$(_box_plain "$s")"
  if [ "${#plain}" -le "$BOX_IN" ]; then _box_row_one "$s" "$align"; return; fi
  rest="$plain"
  while [ "${#rest}" -gt "$BOX_IN" ]; do
    cut="${rest:0:$((BOX_IN+1))}"
    if [[ "$cut" == *" "* ]]; then cut="${cut% *}"; else cut="${rest:0:$BOX_IN}"; fi
    _box_row_one "$cut" "$align"
    rest="${rest:${#cut}}"; rest="${rest# }"
  done
  _box_row_one "$rest" "$align"
}
empty_line() { printf '## %*s ##\n' "$BOX_IN" ''; }
center() { _box_row "$*" c; }
center_plain() {
  local s="$*" line
  if [ ${#s} -gt $BOX_W ]; then
    printf '%s\n' "$s" | fold -s -w "$BOX_W" | while IFS= read -r line; do center_plain "$line"; done
    return
  fi
  local left=$(( (BOX_W - ${#s}) / 2 ))
  printf "%*s%s\n" "$left" "" "$s"
}
box_hash() { printf '%s\n' "$border" | _log_tee; }
box_empty() { empty_line | _log_tee; }
box_center() { _box_row "$*" c | _log_tee; }
box_left() { _box_row "$*" l | _log_tee; }
b71() { printf '%s\n' "$border"; }
e71() { empty_line; }
hbox() { box_hash; box_center "$*"; box_hash; }
ask() { local _a; center_plain_log "Select option 1 to $2:"; printf '%39s' ''; read _a
  while [[ ! ${_a} =~ ^[1-$2]$ ]] && [[ -z ${3:-} || "$_a" != "" ]]; do center_plain_log "Select option 1 to $2:"; printf '%39s' ''; read _a; done
  printf -v "$1" '%s' "$_a"; }
pick() { local _a _m=":"
  case ${3:-} in b) _m=" or ENTER to bypass this configuration:" ;; d) _m=" or press ENTER for default: " ;; esac
  printf '%39s' ''; read _a
  while [[ ! ${_a} =~ ^[1-$2]$ ]] && [[ -z ${3:-} || "$_a" != "" ]]; do echo -n "Select option 1 to $2$_m"; read _a; done
  printf -v "$1" '%s' "$_a"; }
num() { local _a; printf '%39s' ''; read _a
  while [[ ! $_a =~ ^[0-9]+$ || "$_a" -lt 0 || ( -n $2 && "$_a" -gt $2 ) ]]; do echo -n "$3"; read _a; done
  printf -v "$1" '%s' "$_a"; }
center_plain_log() { center_plain "$*" | _log_tee; }
# Centre plain or colour-coded text on the 80-column screen (no frame). Text must fit on one line.
center_text() { local s="$*" plain pad; plain="$(_box_plain "$s")"; pad=$(( (BOX_W - ${#plain}) / 2 )); [ "$pad" -lt 0 ] && pad=0; printf '%*s%b\n' "$pad" '' "$s"; }
# Centre an option list as one block: every line gets the same left pad, so the numbers line up.
center_list() { local s w=0 pad; for s in "$@"; do [ ${#s} -gt "$w" ] && w=${#s}; done
  pad=$(( (BOX_W - w) / 2 )); [ "$pad" -lt 0 ] && pad=0; for s in "$@"; do printf '%*s%s\n' "$pad" '' "$s"; done; }
# Centred ENTER prompt; waits for Enter.
press_enter_centered() { local msg="PRESS ${BLUE}ENTER${NOCOLOR} TO CONTINUE" plain pad; plain="$(_box_plain "$msg")"; pad=$(( (BOX_W - ${#plain}) / 2 )); printf '%*s%b ' "$pad" '' "$msg"; read -r; }
prompt_centered_tty() {
  box_center "$*"
  if [ -e /dev/tty ]; then
    read -r </dev/tty || true
  else
    for s in 5 4 3 2 1; do
      box_center "Continuing in $s..."; sleep 1
    done
  fi
}
prompt_centered() {
  box_center "$*"; read -r
}
box_title() {
  box_hash; box_empty; box_center "$*"; box_empty; box_hash
}
type center_both >/dev/null 2>&1 || center_both() { center "$*" | _log_tee; }
# NTFS and exFAT cannot keep Linux file permissions, which some CRT Tools check. A warning only.
crt_drive_warning() {  # $1 = mounts file
  local fs
  fs=$(awk '$2=="/userdata" { t=$3 } END { print t }' "${1:-/proc/mounts}" 2>/dev/null)
  case "$fs" in fuseblk|exfat|ntfs|ntfs3|vfat) ;; *) return 0 ;; esac
  if declare -F log_event >/dev/null 2>&1; then log_event WARN installer userdata_format component "$fs" || :; fi
  box_hash; box_center "${RED}YOUR DRIVE IS FORMATTED NTFS OR EXFAT${NOCOLOR}"; box_empty
  box_center "These CRT Tools will NOT work on it:"
  box_center "Geometry, and Overlays and Scaling for portable systems."
  box_center "They need /userdata formatted ext4 or btrfs."; box_hash
}

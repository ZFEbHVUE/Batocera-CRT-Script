# Batocera-CRT-Script v44 - step 25: restore stock Batocera (PARTIAL and ALL)
# Loaded before routing; it only runs when restore_all or crt_restore_gate is called.
# Backup is step 26 and Restore from Backup is step 27. The helpers at the top here are shared with them.
# Safety rules:
#   - every boot menu we write has a default entry whose kernel and initrd exist
#   - replacements are built and checked before anything changes; files are never deleted then copied
#   - your own files are moved to a hidden work folder while it runs and put back at the end
#   - every step can be repeated, so an interrupted restore is finished by running it again
# CRT_ROOT is empty on a device. It can be pointed at a copy of the filesystem to try a restore safely.
CRT_ROOT="${CRT_ROOT:-}"
RST_WORK_BASE="${CRT_ROOT}/userdata/system/.crt-restore-work"   # deleted when a restore succeeds
RST_PENDING="${RST_WORK_BASE}/restore-pending"
RST_DONE="${CRT_ROOT}/tmp/crt-restore-done"                # /tmp is emptied by the reboot
RST_LEFT="${CRTD}/.restored"                               # after a partial restore, so Restore All is still offered
RST_WORK_DIR=""; RST_KIND=""; RST_TOUCHED=""; RST_SCOPE=partial; RST_MENUS=()

# ---- logging -------------------------------------------------------------------
# Events go into the run's log (log/events.sh), which takes short plain words only, never paths or
# settings values. Logging never stops a restore.
# How the install log says this run ended. The v43 backup command has no session log.
crt_done() { if declare -F session_action_done >/dev/null 2>&1; then session_action_done; fi; }
crt_cancelled() { if declare -F session_note_cancel >/dev/null 2>&1; then session_note_cancel; fi; box_center "Cancelled. Nothing was changed."; }
crt_log() {  # level module event [key value]...
  declare -F log_event >/dev/null 2>&1 || return 0
  local args=("$1" "$2" "$3") v; shift 3
  while [ $# -ge 2 ]; do
    if [ "$1" = range ]; then v=$(printf '%s' "$2" | tr -cd '0-9.,-')
    else v=$(printf '%s' "$2" | tr -c 'A-Za-z0-9_.-' '_' | cut -c1-64); fi
    args+=("$1" "${v:-unknown}"); shift 2
  done
  log_event "${args[@]}" || :
}
# An error or warning shown to the user, logged under the step file that raised it.
crt_err() { local m="${BASH_SOURCE[1]##*/}"; crt_log ERROR "${m%.sh}" failed reason "$1"; err_box "$2"; }
crt_warn() { local m="${BASH_SOURCE[1]##*/}"; crt_log WARN "${m%.sh}" warning reason "$1"; warn_box "$2"; }
CRT_LAST_STEP=none
# Records each finished restore step.
crt_step() { CRT_LAST_STEP="$1"; crt_log INFO 25_restore step_done stage "$1"; }
crt_rpath() { printf '%s' "${1#"$CRT_ROOT"}"; }
crt_read() {  # read one answer into $1; a lost terminal or EOF returns 1, never a default
  local __ans="" __src="${CRT_TTY:-/dev/tty}"
  printf '%39s' ''
  IFS= read -r __ans 2>/dev/null <"$__src" || return 1
  printf -v "$1" '%s' "$__ans"
}

# ---- what is on this device -------------------------------------------------
crt_menu_list() {
  local f
  for f in boot/syslinux.cfg boot/syslinux/syslinux.cfg EFI/syslinux.cfg EFI/batocera/syslinux.cfg EFI/BOOT/syslinux.cfg EFI/BOOT/grub.cfg; do
    if [ -f "${CRT_ROOT}/boot/$f" ]; then printf '%s\n' "${CRT_ROOT}/boot/$f"; fi
  done
}
crt_menu_has_crt() {
  grep -Eq 'drm\.edid_firmware=|^LABEL crt|(LINUX|linux|INITRD|initrd)[[:space:]]+/crt/|amdgpu\.dc=0|cik_support=|menuentry "Batocera CRT' "$1" 2>/dev/null
}
crt_any_menu() {  # $1 = grep -E pattern
  local f
  while IFS= read -r f; do grep -Eq "$1" "$f" 2>/dev/null && return 0; done < <(crt_menu_list)
  return 1
}
crt_conf_has_block() { grep -q '^## CRT Script Settings Start' "$1" 2>/dev/null; }
crt_tools_present() {
  [ -f "${CRT_ROOT}/userdata/roms/crt/mode_switcher.sh" ] || [ -f "${CRT_ROOT}/userdata/.roms_base/crt/mode_switcher.sh" ]
}
crt_restore_kind() {
  if [ -d "${CRT_ROOT}/boot/crt" ] || [ -f "${CRTD}/.install_phase" ] || crt_any_menu '^LABEL crt|menuentry "Batocera CRT'; then
    echo dual
  else echo single; fi
}
# Did the installer get far enough to change userdata or the HD system? Phase 1 alone does not.
crt_userdata_touched() {
  crt_conf_has_block "${CRT_ROOT}/userdata/system/batocera.conf" && return 0
  [ -f "${CRT_ROOT}/userdata/system/videomodes.conf" ] && return 0
  [ -f "${CRT_ROOT}/userdata/system/batocera.conf.bak" ] && return 0
  crt_tools_present && return 0
  [ "$(crt_restore_kind)" = single ] && crt_any_menu 'drm\.edid_firmware=' && return 0
  return 1
}
crt_restore_available() {
  local f
  [ "$(crt_restore_kind)" = dual ] && return 0
  crt_userdata_touched && return 0
  while IFS= read -r f; do crt_menu_has_crt "$f" && return 0; done < <(crt_menu_list)
  return 1
}
# Which system is running on a dual-boot: hd, crt or unknown.
crt_booted_side() {
  local cmdline
  cmdline=" $(cat "${CRT_ROOT}/proc/cmdline" 2>/dev/null) "
  case "$cmdline" in
    *" BOOT_IMAGE=/crt/"*) echo crt; return ;;
    *" BOOT_IMAGE=/boot/"*) echo hd; return ;;
  esac
  if [ -n "$(ls "${CRT_ROOT}"/var/run/wayland-* "${CRT_ROOT}"/run/user/*/wayland-* 2>/dev/null)" ] || pgrep -x labwc >/dev/null 2>&1; then
    echo hd
  else echo unknown; fi
}

# ---- boot menu checks and edits ----------------------------------------------
# Every default entry of the menu must name a kernel and initrd that exist on the boot partition.
# $1 = menu text, $2 = folder the menu lives in.
crt_menu_valid() {
  local menu="$1" dir="$2" list path
  [ -s "$menu" ] || return 1
  if grep -q '^[[:space:]]*menuentry' "$menu"; then
    list=$(awk '
      { sub(/\r$/, "") }
      /^[[:space:]]*set default=/ { d=$0; gsub(/[^0-9]/, "", d) }
      /^[[:space:]]*menuentry/ { n++ }
      $1=="linux" && n { k[n-1]=$2 }
      $1=="initrd" && n { i[n-1]=$2 }
      END { d+=0; if (!n || k[d]=="" || i[d]=="") exit 1; print k[d]; print i[d] }
    ' "$menu") || return 1
  else
    list=$(awk '
      function show(x,   m, p, part) { if (k[x]=="" || ini[x]=="") bad=1; else { print k[x]; m=split(ini[x], part, ","); for (p=1; p<=m; p++) print part[p] } }
      { sub(/\r$/, ""); key=toupper($1) }
      key=="DEFAULT" { def=$2 }
      key=="LABEL" { n++; name[n]=$2 }
      key=="MENU" && toupper($2)=="DEFAULT" { chosen=n }
      (key=="LINUX" || key=="KERNEL") && n { k[n]=$2 }
      key=="INITRD" && n { ini[n]=$2 }
      key=="APPEND" && n { for (f=2; f<=NF; f++) if ($f ~ /^initrd=/) ini[n]=substr($f, 8) }
      END {
        if (!n) exit 1
        if (def!="") { hit=0; for (x=1; x<=n; x++) if (name[x]==def) hit=x; if (!hit) exit 1; show(hit) }
        if (chosen) show(chosen)
        if (def=="" && !chosen) show(1)
        exit bad
      }
    ' "$menu") || return 1
  fi
  while IFS= read -r path; do
    [ -n "$path" ] || continue
    case "$path" in
      /*) path="${CRT_ROOT}/boot${path}" ;;
      *) path="${dir}/${path}" ;;
    esac
    [ -s "$path" ] || return 1
  done <<< "$list"
}
# Remove the CRT entry and CRT kernel settings from a syslinux menu. $2 = single|dual.
crt_syslinux_strip() {
  awk -v kind="$2" '
    function drop(t) {
      if (t ~ /^drm\.edid_firmware=/ || t=="amdgpu.dc=0" || t ~ /^(amdgpu|radeon)\.cik_support=/) return 1
      return kind=="single" && (t ~ /^video=/ || t=="mitigations=off" || t ~ /^usbhid\.jspoll=/ || t ~ /^xpad\.cpoll=/)
    }
    /^LABEL crt[ \t\r]*$/ { skip=1; next }
    skip && /^LABEL / { skip=0 }
    skip { next }
    /^DEFAULT crt[ \t\r]*$/ { sub(/crt/, "batocera") }
    { sub(/Batocera HD - Wayland \(\^normal\)/, "Batocera.linux (^normal)"); sub(/Batocera HD - Wayland \(\^verbose\)/, "Batocera.linux (^verbose)") }
    toupper($1)=="APPEND" {
      match($0, /^[ \t]*/); out=substr($0, 1, RLENGTH) $1
      for (f=2; f<=NF; f++) if (!drop($f)) out=out " " $f
      $0=out
    }
    toupper($1)=="MENU" && toupper($2)=="DEFAULT" { chosen=1 }
    { line[++n]=$0 }
    END { for (x=1; x<=n; x++) { print line[x]; if (!chosen && line[x] ~ /^LABEL batocera[ \t\r]*$/) print "\tMENU DEFAULT" } }
  ' "$1"
}
crt_grub_strip() {
  awk '
    /^menuentry "Batocera CRT \(X11\)"/ { skip=1; next }
    skip { if ($0 ~ /^}/) skip=0; next }
    { sub(/menuentry "Batocera HD \(Wayland\)"/, "menuentry \"Batocera.linux (normal)\""); sub(/menuentry "Batocera HD \(verbose\)"/, "menuentry \"Batocera.linux (verbose)\"")
      sub(/set default="1"/, "set default=\"0\""); sub(/set timeout="3"/, "set timeout=\"1\""); print }
  ' "$1"
}
# Make the HD entry the default and keep the CRT entry.
crt_syslinux_hd_default() {
  awk '
    toupper($1)=="MENU" && toupper($2)=="DEFAULT" { next }
    /^DEFAULT / { print "DEFAULT batocera"; next }
    { print }
    /^LABEL batocera[ \t\r]*$/ { print "\tMENU DEFAULT" }
  ' "$1"
}
# Write the stock replacement of one boot menu to $3. Returns 1 if no safe replacement exists.
crt_build_menu() {
  local live="$1" kind="$2" out="$3" dir base
  dir="$(dirname "$live")"; base="${BACKUP_ROOT}$(crt_rpath "$live")"
  if [ -s "$live" ] && ! crt_menu_has_crt "$live"; then cat "$live" > "$out"; return; fi
  # The dual-boot baseline was taken after Phase 1 and already holds the CRT entry, so it is never used there.
  if [ "$kind" = single ] && [ -s "$base" ] && ! crt_menu_has_crt "$base" && crt_menu_valid "$base" "$dir"; then
    cat "$base" > "$out" || return 1
  else
    case "$live" in
      */grub.cfg) crt_grub_strip "$live" > "$out" || return 1 ;;
      *) crt_syslinux_strip "$live" "$kind" > "$out" || return 1 ;;
    esac
  fi
  ! crt_menu_has_crt "$out" && crt_menu_valid "$out" "$dir"
}
# ---- which HD screen ----------------------------------------------------------
# A saved output name can be stale (new screen, other port), so it is used only if a screen is on it now.
crt_connected() {
  local name="$1" alt="$1" st
  case "$name" in HDMI-[0-9]*) alt="HDMI-A-${name#HDMI-}" ;; esac   # X11 and kernel names differ for HDMI
  for st in "${CRT_ROOT}"/sys/class/drm/card*-"$name"/status "${CRT_ROOT}"/sys/class/drm/card*-"$alt"/status; do
    [ "$(cat "$st" 2>/dev/null)" = connected ] && return 0
  done
  return 1
}
crt_baseline_output() {
  awk -F= '$1=="global.videooutput" { print $2; exit }' "${BACKUP_ROOT}/userdata/system/batocera.conf" 2>/dev/null | tr -d ' \r'
}
# The HD output last chosen in the Mode Switcher, else the pre-install one. Empty: let Batocera choose.
crt_hd_output() {
  local pick
  for pick in "$(head -n 1 "${BASE_DIR}/mode_backups/hd_mode/video_settings/video_output.txt" 2>/dev/null | sed 's/^global\.videooutput=//' | tr -d ' \r')" \
              "$(crt_baseline_output)"; do
    if [ -n "$pick" ] && [ "$pick" != none ] && crt_connected "$pick"; then printf '%s' "$pick"; return 0; fi
  done
}
# True when the pre-install video settings belong to a screen that is no longer the one in use.
crt_screen_changed() {
  local old
  old=$(crt_baseline_output)
  [ -n "$old" ] && [ "$old" != "$(crt_hd_output)" ]
}
# batocera.conf: drop the CRT block, put the keys the installer replaced back, keep everything else (WiFi, hostname).
crt_build_batocera_conf() {
  local rc=0
  crt_conf_without_block "$1.raw" && crt_conf_drop_traces "$1.raw" > "$1" || rc=1
  rm -f "$1.raw"; return "$rc"
}
# What the block does not cover: a setting that names a CRT video mode (their ids end in five digits and
# stock has no such mode), and headings left by the Mode Switcher or by Restore from Backup.
crt_conf_drop_traces() {
  awk '
    { line[++n]=$0 }
    END {
      head="^##[ \t]+CRT SYSTEM SETTINGS[ \t\r]*$"
      for (x=1; x<=n; x++) {
        if (line[x] ~ head || line[x] == "## Restored from backup") continue
        if (line[x] ~ /^#+[ \t\r]*$/ && (line[x+1] ~ head || line[x-1] ~ head)) continue
        if (line[x] !~ /^#/ && line[x] ~ /\.videomode=[0-9]+x[0-9]+\.[0-9][0-9]\.[0-9][0-9][0-9][0-9][0-9][ \t\r]*$/) continue
        print line[x]
      }
    }
  ' "$1"
}
crt_conf_without_block() {
  local live="${CRT_ROOT}/userdata/system/batocera.conf" out="$1" base
  local keys='^(global\.videomode|global\.videooutput|es\.resolution|bcc\.disabled)='
  base="${BACKUP_ROOT}/userdata/system/batocera.conf"
  if [ ! -s "$base" ] || crt_conf_has_block "$base"; then base=/dev/null; fi
  if [ ! -s "$live" ]; then
    [ "$base" != /dev/null ] || return 1
    grep -v '^CRT[.]' "$base" > "$out"; return 0
  fi
  # CRT.* belongs to the CRT Tools menu. The Mode Switcher leaves these lines in the HD file too.
  if ! crt_conf_has_block "$live"; then grep -v '^CRT[.]' "$live" > "$out"; return 0; fi
  awk '
    { line[++n]=$0 }
    END {
      for (x=1; x<=n; x++) {
        if (line[x] ~ /^#crt-hd# / || line[x] ~ /^## crt-hd-(begin|end)/) continue
        if (!skip && (line[x] ~ /^## CRT Script Settings Start/ || (line[x] ~ /^#+[ \t]*$/ && line[x+1] ~ /^## CRT Script Settings Start/))) {
          if (line[x] ~ /^#+[ \t]*$/) x++
          skip=1; continue
        }
        if (skip) {
          if (line[x] ~ /^## CRT Script Settings End/) { if (line[x+1] ~ /^#+[ \t]*$/) x++; skip=0 }
          continue
        }
        if (line[x] ~ /^(global\.videomode|global\.videooutput|es\.resolution|bcc\.disabled)=/ || line[x] ~ /^CRT\./) continue
        print line[x]
      }
    }
  ' "$live" > "$out" || return 1
  if [ "$base" != /dev/null ] && crt_screen_changed; then
    # Do not force the old screen's output or mode onto the new one.
    grep -E '^bcc\.disabled=' "$base" >> "$out" || :
    keys=$(crt_hd_output)
    if [ -n "$keys" ]; then echo "global.videooutput=$keys" >> "$out"; fi
  else grep -E "$keys" "$base" >> "$out" || :; fi
}
# /boot/batocera-boot.conf: revert only the four lines the installer edits.
crt_build_boot_conf() {
  local live="${CRT_ROOT}/boot/batocera-boot.conf" out="$1" base
  base="${BACKUP_ROOT}/boot/batocera-boot.conf"
  if [ ! -s "$live" ]; then
    [ -s "$base" ] || return 1
    cat "$base" > "$out"; return
  fi
  if [ -s "$base" ]; then
    awk '
      function key(s) { if (match(s, /^[# \t]*(nvidia-driver|amdgpu|es\.resolution|splash\.screen\.enabled)=/)) { s=substr(s, 1, RLENGTH-1); sub(/^[# \t]+/, "", s); return s } return "" }
      NR==FNR { k=key($0); if (k!="" && !(k in old)) old[k]=$0; next }
      { k=key($0); if (k!="" && (k in old)) print old[k]; else print }
    ' "$base" "$live" > "$out" || return 1
    if crt_screen_changed; then
      awk '/^es\.resolution=/ { print "#" $0; next } { print }' "$out" > "$out.new" && mv -f "$out.new" "$out"
    fi
  else
    awk '/^es\.resolution=/ || /^splash\.screen\.enabled=/ { print "#" $0; next } { print }' "$live" > "$out"
  fi
}

# Does the saved system overlay hold the CRT install? In HD Mode it can be your own HD system changes.
# If it cannot be opened, fall back to which mode the settings are in.
crt_overlay_is_crt() {
  local img="$1" mnt found=1
  [ -f "$img" ] || return 1
  mnt=$(mktemp -d) || return 1
  if crt_ub_mount_overlay "$img" "$mnt"; then
    # Any one of these is enough: only the CRT Script puts them in an overlay.
    for img in "$mnt"/lib/firmware/edid/*.bin "$mnt"/usr/lib/firmware/edid/*.bin "$mnt"/etc/X11/xorg.conf.d/10-monitor.conf*; do
      if [ -e "$img" ]; then found=0; fi
    done
    umount "$mnt" 2>/dev/null
  elif [ "$RST_KIND" = single ] && crt_conf_has_block "${CRT_ROOT}/userdata/system/batocera.conf"; then found=0
  else crt_warn overlay_unreadable "The system overlay could not be read. It was left in place."; fi
  rmdir "$mnt" 2>/dev/null
  return "$found"
}
# ---- safe file operations ----------------------------------------------------
# Write beside the target, check it, then rename over it.
crt_publish() {
  local src="$1" dst="$2" tmp="$2.crtnew"
  [ -f "$dst" ] && cmp -s "$src" "$dst" && return 0
  mkdir -p "$(dirname "$dst")" || return 1
  if [ -f "$dst" ]; then cp -p "$dst" "$tmp" || return 1; fi
  if cat "$src" > "$tmp" && sync && cmp -s "$src" "$tmp" && mv -f "$tmp" "$dst" && sync && cmp -s "$src" "$dst"; then return 0; fi
  rm -f "$tmp"; return 1
}
crt_work_copy() {  # keep the first copy: a repeated run must not replace it with a changed file
  local src="$1" dst
  [ -f "$src" ] || return 0
  dst="${RST_WORK_DIR}/original$(crt_rpath "$src")"
  [ -f "$dst" ] && return 0
  mkdir -p "$(dirname "$dst")" && cp "$src" "$dst.part" && sync && cmp -s "$src" "$dst.part" && mv -f "$dst.part" "$dst"
}
crt_work_move() {
  local src="$1" dst n=1
  [ -e "$src" ] || [ -L "$src" ] || return 0
  dst="${RST_WORK_DIR}/moved$(crt_rpath "$src")"
  while [ -e "$dst" ] || [ -L "$dst" ]; do n=$((n+1)); dst="${RST_WORK_DIR}/moved$(crt_rpath "$src").$n"; done
  mkdir -p "$(dirname "$dst")" && mv "$src" "$dst" || return 1
  msg "   Removed: $(crt_rpath "$src")"
}
crt_boot_rw() {
  mount -o remount,rw "${CRT_ROOT}/boot" 2>/dev/null
  { : > "${CRT_ROOT}/boot/.crt-write-test"; } 2>/dev/null || return 1
  rm -f "${CRT_ROOT}/boot/.crt-write-test"
}
crt_boot_ro() { sync; mount -o remount,ro "${CRT_ROOT}/boot" 2>/dev/null; }
crt_boot_is_ro() {
  awk -v m="${CRT_ROOT}/boot" '$2==m { opts=$4 } END { exit !(opts ~ /(^|,)ro(,|$)/) }' "${CRT_ROOT}/proc/mounts" 2>/dev/null
}

# ---- X11 boot removal (dual-boot) --------------------------------------------
wayland_boot_fingerprint() {
  local b="${CRT_ROOT}/boot"
  md5sum "$b/boot/linux" "$b/boot/initrd.gz" || return 1
  stat -c '%s %n' "$b/boot/batocera" || return 1
  if [ -f "$b/boot/rufomaculata" ]; then stat -c '%s %n' "$b/boot/rufomaculata" || return 1; fi
  if [ -f "$b/batocera-boot.conf" ]; then md5sum "$b/batocera-boot.conf" || return 1; fi
  if [ -f "$b/EFI/BOOT/BOOTX64.EFI" ]; then md5sum "$b/EFI/BOOT/BOOTX64.EFI" || return 1; fi
}
boot_avail_kb() { df -Pk "${CRT_ROOT}/boot" | awk 'NR==2 {print $4}'; }
# Remove /boot/crt, which no boot menu names any more. If FAT keeps the clusters, recover the orphan
# chains and delete only the new FSCK*.REC files. Returns 1 only if an HD boot file is damaged.
crt_remove_x11_boot() {
  local b="${CRT_ROOT}/boot" snap now rec_before rec_after dev fstype fsck rc before after crt_kb rec
  [ -d "$b/crt" ] || return 0
  snap=$(mktemp); now=$(mktemp); rec_before=$(mktemp); rec_after=$(mktemp)
  if ! wayland_boot_fingerprint > "$snap"; then
    crt_err hd_boot_files_unreadable "Could not read the HD boot files. X11 boot was left in place."; return 1
  fi
  crt_kb=$(du -sk "$b/crt" | awk '{print $1}'); before=$(boot_avail_kb)
  rm -rf "$b/crt"; sync
  box_center "/boot/crt/ removed"
  after=$(boot_avail_kb)
  if [ -n "$before" ] && [ -n "$after" ] && [ $((after - before)) -lt $((crt_kb * 9 / 10)) ]; then
    dev=$(findmnt -n -o SOURCE "$b" 2>/dev/null); fstype=$(findmnt -n -o FSTYPE "$b" 2>/dev/null)
    fsck=$(command -v dosfsck || command -v fsck.fat || command -v fsck.vfat || true)
    if [ "$fstype" != vfat ] || [ -z "$fsck" ] || [ -z "$dev" ]; then
      crt_warn boot_space_not_reclaimed "Boot space was not reclaimed."
    elif ! crt_boot_ro || ! crt_boot_is_ro; then
      # Never check a filesystem that is still mounted read-write.
      crt_warn boot_busy "Boot space not reclaimed: /boot is busy."; crt_boot_rw
    else
      find "$b" -maxdepth 1 -name 'FSCK[0-9][0-9][0-9][0-9].REC' | sort > "$rec_before"
      box_center "Reclaiming orphaned X11 clusters on ${dev}."
      "$fsck" -a -w "$dev" >> "$LOG_FILE" 2>&1; rc=$?
      [ "$rc" -le 1 ] || crt_warn fsck_failed "Boot space not reclaimed: fsck exited ${rc}."
      if ! crt_boot_rw; then crt_err boot_remount_failed "/boot did not remount for writing."; return 1; fi
      find "$b" -maxdepth 1 -name 'FSCK[0-9][0-9][0-9][0-9].REC' | sort > "$rec_after"
      while IFS= read -r rec; do
        if [ -n "$rec" ] && ! grep -Fxq "$rec" "$rec_before"; then rm -f "$rec"; fi
      done < "$rec_after"
    fi
  fi
  rc=0
  if ! wayland_boot_fingerprint > "$now" || ! cmp -s "$snap" "$now"; then
    crt_err hd_boot_file_changed "An HD boot file changed. Do NOT reboot. Ask for help."; rc=1
  fi
  rm -f "$snap" "$now" "$rec_before" "$rec_after"
  return "$rc"
}

# ---- HD display while a dual-boot restore waits for the HD boot ---------------
# /userdata and /boot/batocera-boot.conf are shared by both systems. Left alone, the CRT values send the HD
# picture to the CRT connector at CRT size. Park only those values; the CRT ones are kept for undo.
# batocera.conf: CRT lines are commented out in place. Only a connected HD output is named; resolution
# is left to Batocera, so a different HD screen than at install time still gets a picture.
crt_conf_hd_view() {
  local live="$1" out
  if grep -q '^## crt-hd-begin' "$live"; then cat "$live"; return; fi
  awk '/^(global\.videomode|global\.videooutput|es\.resolution|es\.customsargs|display\.rotate)=/ { print "#crt-hd# " $0; next } { print }' "$live" || return 1
  out=$(crt_hd_output)
  echo "## crt-hd-begin"
  if [ -n "$out" ]; then echo "global.videooutput=$out"; fi
  echo "## crt-hd-end"
}
# batocera-boot.conf: take the es.resolution and splash lines from $1, everything else from $2.
crt_boot_conf_view() {
  awk '
    function key(s) { if (match(s, /^[# \t]*(es\.resolution|splash\.screen\.enabled)=/)) { s=substr(s, 1, RLENGTH-1); sub(/^[# \t]+/, "", s); return s } return "" }
    FILENAME==ARGV[1] { k=key($0); if (k!="" && !(k in other)) other[k]=$0; next }
    { k=key($0); if (k!="" && (k in other)) print other[k]; else print }
  ' "$1" "$2"
}
# Safe to repeat.
crt_park_display() {
  local conf="${CRT_ROOT}/userdata/system/batocera.conf" bconf="${CRT_ROOT}/boot/batocera-boot.conf" tmp rc=0
  tmp=$(mktemp -d) || return 1
  { echo '#es.resolution=640x480'
    grep -E '^[#[:space:]]*splash\.screen\.enabled=' "${BACKUP_ROOT}/boot/batocera-boot.conf" 2>/dev/null || echo '#splash.screen.enabled=0'
  } > "$tmp/hdlines"
  crt_conf_hd_view "$conf" > "$tmp/conf" && crt_boot_conf_view "$tmp/hdlines" "$bconf" > "$tmp/boot" \
    && [ -s "$tmp/conf" ] && [ -s "$tmp/boot" ] && crt_publish "$tmp/conf" "$conf" && crt_publish "$tmp/boot" "$bconf" || rc=1
  rm -rf "$tmp"; return "$rc"
}
# Rewrite every dual-boot menu so HD is the default. All menus are checked before any is written.
crt_set_hd_default() {
  local f out i files=()
  out=$(mktemp -d) || return 1
  while IFS= read -r f; do
    grep -Eq '^LABEL crt|menuentry "Batocera CRT' "$f" || continue
    files+=("$f"); i=${#files[@]}
    case "$f" in
      */grub.cfg) awk '/^set default=/ { print "set default=\"0\""; next } { print }' "$f" > "$out/$i" ;;
      *) crt_syslinux_hd_default "$f" > "$out/$i" ;;
    esac
    if ! crt_menu_valid "$out/$i" "$(dirname "$f")"; then
      crt_err unsafe_boot_menu "Could not make a safe boot menu from $(crt_rpath "$f")."; rm -rf "$out"; return 1
    fi
  done < <(crt_menu_list)
  if [ "${#files[@]}" -eq 0 ]; then crt_err no_crt_entry "No CRT boot entry found."; rm -rf "$out"; return 1; fi
  trap '' INT TERM HUP QUIT PIPE
  for ((i=0; i<${#files[@]}; i++)); do
    if ! crt_publish "$out/$((i+1))" "${files[$i]}"; then crt_err menu_write_failed "Could not write $(crt_rpath "${files[$i]}")."; rm -rf "$out"; return 1; fi
  done
  rm -rf "$out"
}

# ---- dual-boot restore chosen from the CRT side -------------------------------
crt_offer_boot_hd() {
  local ans
  box_hash; box_center "${BOLD}Restore must run from HD Mode (Wayland)${NOCOLOR}"; box_empty
  box_center "You are booted into the CRT system, which restore removes."; box_empty
  box_center "This sets HD as the next boot, switches the picture to your"
  box_center "HD screen and shuts down. Nothing is removed yet. Turn off the"
  box_center "CRT, press the power button, SSH in again and run this command."
  box_center "There you choose Restore, then PARTIAL or ALL."; box_hash; echo ""
  printf '%s\n' "cd /userdata/system/Batocera-CRT-Script/Batocera_ALLINONE && ./Batocera-CRT-Script-v44.sh"
  echo ""; box_center "Type HD to continue. Anything else cancels."; echo ""
  if ! crt_read ans || [ "$ans" != HD ]; then crt_log INFO 25_restore boot_hd_first choice cancelled; crt_cancelled; return 1; fi
  crt_log INFO 25_restore boot_hd_first choice accepted
  if ! crt_boot_rw; then crt_err boot_not_writable "/boot is not writable. Nothing was changed."; return 1; fi
  # Boot default first: if power is lost after it, the HD boot still works, only with an odd picture.
  if ! crt_set_hd_default; then box_center "Nothing was changed."; crt_boot_ro; return 1; fi
  if crt_userdata_touched; then
    crt_park_display || crt_warn hd_picture_not_applied "HD picture settings not applied. HD may look wrong until restore."
  fi
  crt_boot_ro
  crt_log INFO 25_restore boot_hd_first outcome ready; crt_done
  ok_box "HD is the next boot. Shutting down."
  sync; echo o > "${CRT_ROOT}/proc/sysrq-trigger"
}

# ---- Restore All: what a partial restore leaves behind -------------------------
crt_x11_images() {
  local f
  for f in "${CRT_ROOT}"/userdata/batocera-x86_64*.img "${CRT_ROOT}"/userdata/batocera-x86_64*.img.gz "${CRT_ROOT}"/userdata/batocera-x86_64*.img*.md5; do
    if [ -f "$f" ]; then printf '%s\n' "$f"; fi
  done
}
crt_remove_extras() {
  local u="${CRT_ROOT}/userdata" f tmp
  # Kodi.sh is a common name: remove it only if it is the one the script installed.
  if [ -f "$u/roms/ports/Kodi.sh" ] && cmp -s "$u/roms/ports/Kodi.sh" "$CRTD/extra/Kodi/Kodi.sh"; then rm -f "$u/roms/ports/Kodi.sh"; fi
  crt_remove_shipped || return 1
  rm -f "$u/system/services/crt_mode_switch_watcher" "$u/themes/es-theme-carbon/art/consoles/CRT.png" "$u/themes/es-theme-carbon/art/logos/CRT.svg"
  if grep -q '^system\.services=.*crt_mode_switch_watcher' "$u/system/batocera.conf" 2>/dev/null; then
    tmp=$(mktemp) && awk '/^system\.services=/ { gsub(/[ \t]*crt_mode_switch_watcher/, ""); sub(/=[ \t]+/, "=") } { print }' "$u/system/batocera.conf" > "$tmp" \
      && crt_publish "$tmp" "$u/system/batocera.conf" || return 1
    rm -f "$tmp"
  fi
  for f in "$u/system/pcmanfm-filemanagerlauncher.original" "$u/system/pcmanfm-filemanagerlauncher.original.lock" \
           "$u/system/pcmanfm.geometry.json" "$u/system/pcmanfm.geometry.json.lock" "$u/system/.config/pcmanfm" "$u/system/.config/libfm" "$u/system/99-nvidia.conf.bak" "$u/system/custom.bin" "${CRTD}/extra/.scaling_tool_backup" \
           "$u"/system/logs/TYPE_OF_CARD_DRIVERS.info "$u"/system/logs/BootRes.log* "$u"/system/logs/CRT_Install_*.log \
           "$u"/system/logs/CRT_Installation_Verification*.log "$u"/system/logs/BUILD_15KHz_Batocera.log \
           "$u"/system/logs/game_START_and_STOP.log "$u"/system/logs/geometry-ui.log "$u"/system/logs/grid-tool.log \
           "$u"/system/logs/overlays-overrides.log "$u"/system/logs/es_tool.log "$u"/system/logs/pcmanfm_tool.log \
           "$u"/system/logs/crt-mode-switch-watcher.log "$u"/system/logs/crt-script-mode-switch.log \
           "$u"/system/logs/Switchres_game.ini "$u"/system/logs/CRT_Backup.log "$u"/system/logs/info_game "$u/system/configs/emulationstation/recovery/CRT"; do
    crt_work_move "$f" || return 1
  done
  # Restore logs, including this run's: move them and keep writing to the moved copy.
  for f in "$u"/system/logs/CRT_Restore_*.log; do
    [ -f "$f" ] || continue
    crt_work_move "$f" || return 1
    if [ "$f" = "${LOG_FILE:-}" ]; then LOG_FILE="${RST_WORK_DIR}/moved$(crt_rpath "$f")"; fi
  done
  rm -f "$u"/system/.serverauth.[0-9]*   # left by the CRT system's X server
  rmdir "$u/system/mame" "$u/system/configs/mame/ini" "$u/system/configs/mame" 2>/dev/null || :
  # Made by EmulationStation for the CRT system. The saves folder goes only if it is empty.
  rmdir "$u/saves/CRT" "$u/system/configs/emulationstation/recovery" 2>/dev/null || :
  # Only a dual-boot install downloads an image. On X11-only, an image in /userdata is yours.
  if [ "$RST_KIND" = dual ] || grep -qx dual "$RST_LEFT" 2>/dev/null; then
    while IFS= read -r f; do rm -f "$f"; done < <(crt_x11_images)
  fi
  rmdir "$u/themes/es-theme-carbon/art/consoles" "$u/themes/es-theme-carbon/art/logos" "$u/themes/es-theme-carbon/art" "$u/themes/es-theme-carbon" 2>/dev/null || :
  f="$u/system/configs/emulationstation/es_settings.cfg"
  if grep -q '<bool name="HideWindow"' "$f" 2>/dev/null; then
    tmp=$(mktemp) && grep -v '<bool name="HideWindow"' "$f" > "$tmp" && crt_publish "$tmp" "$f" || return 1
    rm -f "$tmp"
  fi
  rmdir "$BASE_DIR" 2>/dev/null || crt_work_move "$BASE_DIR"
}
# True for a handheld override or border the CRT Script ships, still unchanged. Needs $CRTD/extra.
crt_is_shipped() {  # $1 file, $2 its path inside configs/retroarch
  case "$2" in config/*|overlays/*) cmp -s "$1" "$CRTD/extra/$2" ;; *) return 1 ;; esac
}
crt_remove_shipped() {
  local r="${CRT_ROOT}/userdata/system/configs/retroarch" f d
  [ -d "$r" ] || return 0
  while IFS= read -r f; do
    f="${f#./}"
    crt_is_shipped "$r/$f" "$f" || continue
    rm -f "$r/$f" || return 1
    d=$(dirname "$r/$f")
    while [ "$d" != "$r" ] && rmdir "$d" 2>/dev/null; do d=$(dirname "$d"); done
  done < <(cd "$r" && find . -type f)
}
# Copy one saved folder back. Nothing that exists now is replaced.
crt_return_tree() {  # $1 saved folder, $2 live folder under the root, $3 live | parked
  local f dst
  [ -d "$1" ] || return 0
  while IFS= read -r f; do
    f="${f#./}"; dst="${CRT_ROOT}/$2/$f"
    case "$2/$f" in userdata/system/scripts/first_script.sh|userdata/system/scripts/1_GunCon2.sh) continue ;; esac
    # The MAME files the installer writes; every other MAME file is yours.
    case "$2/$f" in userdata/system/configs/mame/mame.ini|userdata/system/configs/mame/mame.ini.bak|userdata/system/configs/mame/plugin.ini|\
      userdata/system/configs/mame/ui.ini|userdata/system/configs/mame/ini/vertical.ini|userdata/system/configs/mame/ini/horizont.ini) continue ;; esac
    # The Mode Switcher can leave a copy of a folder inside itself; the caller reads that one on its own.
    if [ "$3" = parked ]; then case "$f" in "${2##*/}"/*) continue ;; esac; fi
    # The script's own overrides never come out of storage, and Restore All keeps none at all.
    if [ "${2##*/}" = retroarch ] && { [ "$3" = parked ] || [ "$RST_SCOPE" = all ]; } && crt_is_shipped "$1/$f" "$f"; then continue; fi
    # CRT Mode's RetroArch settings file would switch video modes in HD. Batocera writes a new one.
    case "$2/$f" in userdata/system/configs/retroarch/retroarchcustom.cfg) grep -q '^crt_switch_resolution = "[1-9]' "$1/$f" && continue ;; esac
    [ -e "$dst" ] && continue
    mkdir -p "$(dirname "$dst")" && cp -p "$1/$f" "$dst" || return 1
  done < <(cd "$1" && find . -type f)
}
# What was in place when the restore started.
crt_return_live() {  # $1 work folder
  local rel src
  for rel in userdata/system/scripts userdata/system/configs/retroarch; do
    for src in "$1/moved/$rel" "$1/moved/$rel".[0-9]*; do
      crt_return_tree "$src" "$rel" live || return 1
    done
  done
}
# What the Mode Switcher was holding for the other mode.
crt_return_parked() {  # $1 work folder, $2 crt_mode | hd_mode
  local m p base
  base="$1/moved$(crt_rpath "$BASE_DIR")/mode_backups"
  for m in "$base" "$base".[0-9]*; do
    p="$m/$2"
    crt_return_tree "$p/emulator_configs/retroarch/retroarch" userdata/system/configs/retroarch parked || return 1
    crt_return_tree "$p/emulator_configs/retroarch" userdata/system/configs/retroarch parked || return 1
    crt_return_tree "$p/emulator_configs/mame/mame" userdata/system/configs/mame parked || return 1
    crt_return_tree "$p/emulator_configs/mame" userdata/system/configs/mame parked || return 1
    crt_return_tree "$p/userdata_configs/scripts/scripts" userdata/system/scripts parked || return 1
    crt_return_tree "$p/userdata_configs/scripts" userdata/system/scripts parked || return 1
  done
}
# Your own scripts, RetroArch and MAME configs go back where they were, from both modes. Where both modes have
# the same file, the HD one wins, because HD is what remains. Newest work folder first.
crt_return_user_files() {
  local d conf
  while IFS= read -r d; do
    conf="$d/original/userdata/system/batocera.conf"
    if crt_conf_has_block "$conf"; then
      crt_return_parked "$d" hd_mode && crt_return_live "$d" || return 1
    else
      crt_return_live "$d" || return 1
      if [ -f "$conf" ]; then crt_return_parked "$d" crt_mode || return 1; fi
    fi
  done < <(ls -d "$RST_WORK_BASE"/[0-9][0-9][0-9][0-9]_* 2>/dev/null | sort -r)
}
crt_remove_work() {
  LOG_FILE=/dev/null
  case "$RST_WORK_BASE" in */.crt-restore-work) rm -rf "$RST_WORK_BASE" ;; esac
}
# Last of all: the script itself. Its functions are already loaded, so it can remove its own folder.
crt_remove_script() {
  case "$CRTD" in */Batocera-CRT-Script) ;; *) return 1 ;; esac
  cd / || return 1
  rm -rf "$CRTD.removing"
  if [ -d "$CRTD" ]; then mv "$CRTD" "$CRTD.removing" && rm -rf "$CRTD.removing"; fi
  rm -f "$RST_LEFT"; sync
}

# ---- restore ------------------------------------------------------------------
# Build and check every replacement. Changes nothing outside the staging folder.
crt_restore_plan() {
  local stage="$1" f n=0
  RST_MENUS=()
  while IFS= read -r f; do
    n=$((n+1))
    if ! crt_build_menu "$f" "$RST_KIND" "$stage/menu.$n"; then
      crt_err no_safe_menu "No safe stock version of $(crt_rpath "$f")."; return 1
    fi
    RST_MENUS+=("$f")
  done < <(crt_menu_list)
  if [ "$n" -eq 0 ]; then crt_err no_boot_menu "No boot menu found on /boot."; return 1; fi
  if [ "$RST_TOUCHED" = yes ]; then
    if ! crt_build_boot_conf "$stage/boot.conf" || [ ! -s "$stage/boot.conf" ]; then crt_err boot_conf_build_failed "Cannot rebuild batocera-boot.conf."; return 1; fi
    if ! crt_build_batocera_conf "$stage/batocera.conf" || [ ! -s "$stage/batocera.conf" ]; then crt_err batocera_conf_build_failed "Cannot rebuild batocera.conf."; return 1; fi
  fi
}
crt_restore_space_ok() {
  local need=20480 avail f
  for f in "${CRT_ROOT}/boot/boot/overlay" "${CRT_ROOT}/boot/crt/overlay"; do
    if [ -f "$f" ]; then need=$((need + $(du -k "$f" | awk '{print $1}'))); fi
  done
  avail=$(df -Pk "${CRT_ROOT}/userdata" | awk 'NR==2 {print $4}')
  [ -n "$avail" ] && [ "$avail" -gt "$need" ]
}
crt_new_work() {
  local d n=0 last
  mkdir -p "$RST_WORK_BASE" || return 1
  for d in "$RST_WORK_BASE"/[0-9][0-9][0-9][0-9]_*; do
    [ -d "$d" ] || continue
    last="${d##*/}"; last="${last%%_*}"
    if [ $((10#$last)) -gt "$n" ]; then n=$((10#$last)); fi
  done
  RST_WORK_DIR="$RST_WORK_BASE/$(printf '%04d' $((n+1)))_$(date +%Y-%m-%d)"
  mkdir -p "$RST_WORK_DIR"
}
crt_restore_apply() {
  local stage="$1" i f d b="${CRT_ROOT}/boot" u="${CRT_ROOT}/userdata/system"
  # 1. Copies of everything that changes in place.
  for f in "${RST_MENUS[@]}" "$b/batocera-boot.conf" "$b/boot-custom.sh" "$b/boot/overlay" "$b/crt/overlay" "$u/batocera.conf"; do
    if ! crt_work_copy "$f"; then crt_err work_copy_failed "Could not make a work copy of $(crt_rpath "$f")."; return 1; fi
  done
  if ! { printf '%s\n' "$(crt_rpath "$RST_WORK_DIR")" "$RST_KIND" "$RST_TOUCHED" "$RST_SCOPE" > "$RST_PENDING.part" && sync && mv -f "$RST_PENDING.part" "$RST_PENDING"; }; then
    crt_err pending_record_failed "Could not record the restore. Nothing was changed."; return 1
  fi
  crt_step copied
  # 2. Boot menus first: after this nothing names a CRT kernel or EDID.
  for ((i=0; i<${#RST_MENUS[@]}; i++)); do
    if ! crt_publish "$stage/menu.$((i+1))" "${RST_MENUS[$i]}"; then crt_err menu_write_failed "Could not write $(crt_rpath "${RST_MENUS[$i]}")."; return 1; fi
    crt_step "menu$((i+1))"
  done
  if [ "$RST_TOUCHED" = yes ]; then
    # 3. Boot settings, then the saved system overlay.
    if ! crt_publish "$stage/boot.conf" "$b/batocera-boot.conf"; then crt_err boot_conf_write_failed "Could not write batocera-boot.conf."; return 1; fi
    rm -f "$b/boot-custom.sh"; crt_step boot_conf
    if crt_overlay_is_crt "$b/boot/overlay"; then rm -f "$b/boot/overlay"; sync; fi
    crt_step overlay
    # 4. userdata.
    if ! crt_publish "$stage/batocera.conf" "$u/batocera.conf"; then crt_err batocera_conf_write_failed "Could not write batocera.conf."; return 1; fi
    crt_step batocera_conf
    for f in 99-nvidia.conf batocera.conf.bak es.arg.override videomodes.conf videomodes.conf.bak configs/multimedia_keys.conf \
             configs/emulationstation/es_systems_crt.cfg configs/mame/mame.ini configs/mame/mame.ini.bak configs/mame/plugin.ini \
             configs/mame/ui.ini configs/mame/ini/vertical.ini configs/mame/ini/horizont.ini scripts configs/retroarch; do
      if ! crt_work_move "$u/$f"; then crt_err remove_failed "Could not remove ${f}."; return 1; fi
    done
    for d in "${CRT_ROOT}/userdata/roms/crt" "${CRT_ROOT}/userdata/.roms_base/crt"; do
      if ! crt_work_move "$d"; then crt_err remove_tools_failed "Could not remove the CRT tools."; return 1; fi
    done
    crt_step userdata
  fi
  # 5. The X11 system, only after no menu names it.
  if [ "$RST_KIND" = dual ]; then
    crt_remove_x11_boot || return 1
    rm -f "${CRTD}/batocera-save-crt-overlay" "${CRTD}/.install_phase"; crt_step x11_boot
  fi
  # 6. Leftovers.
  rm -f "${CRTD}/.sea_islands_radeon" "${CRTD}/Geometry_modeline/.mode_switcher_first_run"
  for d in boot boot/syslinux EFI EFI/batocera EFI/BOOT; do
    for f in "$b/$d/syslinux.cfg.bak" "$b/$d/syslinux.cfg.initial"; do crt_work_move "$f"; done
  done
  crt_work_move "$b/batocera-boot.conf.bak"
  rm -rf "$b/crt_theme_assets"
  crt_work_move "${BASE_DIR}/mode_backups"; crt_work_move "${BASE_DIR}/Geometry_Tool_Backup"
  crt_step leftovers
  # 7. Check the result, then retire the install baseline so a new install takes a fresh one.
  for f in "${RST_MENUS[@]}"; do
    if crt_menu_has_crt "$f" || ! crt_menu_valid "$f" "$(dirname "$f")"; then
      crt_err menu_verify_failed "$(crt_rpath "$f") did not verify. Do NOT reboot."; return 1
    fi
  done
  crt_work_move "$CHECK_FILE" && crt_work_move "$BACKUP_ROOT" || return 1
  crt_step baseline
  if [ "$RST_SCOPE" = all ]; then
    if ! crt_remove_extras; then crt_err remove_extras_failed "Could not remove the remaining CRT files."; return 1; fi
    crt_step extras
  elif [ -d "$CRTD" ]; then printf '%s\n' "$RST_KIND" > "$RST_LEFT"; fi
  if ! crt_return_user_files; then crt_err return_user_files_failed "Could not put your own files back."; return 1; fi
  crt_step returned
  mkdir -p "$(dirname "$RST_DONE")" && : > "$RST_DONE"; rm -f "$RST_PENDING"; sync
}
crt_restore_run() {
  local stage ans pcmanfm_patch="$CRTD/Geometry_modeline/pcmanfm_launcher_patch.py"
  LOG_FILE="${CRT_ROOT}/userdata/system/logs/CRT_Restore_$(date +%Y%m%d_%H%M%S).log"
  mkdir -p "$(dirname "$LOG_FILE")" 2>/dev/null || LOG_FILE=/dev/null
  stage=$(mktemp -d) || return 1
  if ! crt_boot_rw; then crt_err boot_not_writable "/boot is not writable. Nothing was changed."; rm -rf "$stage"; return 1; fi
  crt_log INFO 25_restore restore_started operation "$RST_SCOPE" route "$RST_KIND" component "touched_$RST_TOUCHED"
  if ! crt_restore_plan "$stage"; then
    crt_log ERROR 25_restore restore_finished outcome nothing_changed
    box_center "Nothing was changed."; crt_boot_ro; rm -rf "$stage"; return 1
  fi
  if [ -z "$RST_WORK_DIR" ]; then
    if ! crt_restore_space_ok || ! crt_new_work; then
      crt_err no_space "Not enough room on /userdata. Nothing was changed."; crt_boot_ro; rm -rf "$stage"; return 1
    fi
  fi
  # From here a dropped SSH session or Ctrl+C must not stop the restore halfway.
  trap '' INT TERM HUP QUIT PIPE
  box_center "Restoring. Do not power off."
  # Undo our F1 hook where that is possible. Removing the overlay reverts it too, so a failure is not fatal.
  if [ "$RST_TOUCHED" = yes ] && [ -f "$pcmanfm_patch" ] && [ ! -L "$pcmanfm_patch" ]; then
    python3 -B "$pcmanfm_patch" restore >> "$LOG_FILE" 2>&1 || crt_warn pcmanfm_hook_left "PCManFM F1 hook was left as it is."
  fi
  if ! crt_restore_apply "$stage"; then
    crt_log ERROR 25_restore restore_finished outcome stopped stage "$CRT_LAST_STEP"
    rm -rf "$stage"; sync
    box_center "Restore stopped. Run this script again to finish it."
    box_center "Log: $(crt_rpath "$LOG_FILE")"
    return 1
  fi
  rm -rf "$stage"
  crt_remove_work
  if [ "$RST_SCOPE" = all ]; then
    crt_remove_script || crt_warn script_folder_left "The CRT Script folder could not be removed."
  fi
  crt_boot_ro
  crt_log INFO 25_restore restore_finished outcome ok operation "$RST_SCOPE"; crt_done
  ok_box "Restore complete. A reboot is required."
  if [ "$RST_SCOPE" = all ]; then box_center "Every CRT Script file was removed."; box_empty; fi
  box_center "Press ENTER to reboot"
  if crt_read ans; then reboot; else box_center "Reboot when you are ready."; fi
}
# Nothing left to change on the system; only the script and its files remain.
crt_remove_leftovers_only() {
  local ans
  box_hash; box_center "Nothing to restore: Batocera is already stock."; box_empty
  box_center "Type ALL to remove the CRT Script and the files it left."
  box_center "Anything else cancels."; box_hash; echo ""
  if ! crt_read ans || [ "$ans" != ALL ]; then crt_log INFO 25_restore remove_leftovers choice cancelled; crt_cancelled; return 0; fi
  crt_log INFO 25_restore remove_leftovers choice all
  RST_SCOPE=all
  if ! crt_new_work; then crt_err no_space "Not enough room on /userdata. Nothing was changed."; return 1; fi
  trap '' INT TERM HUP QUIT PIPE
  crt_boot_rw
  if ! crt_remove_extras || ! crt_return_user_files; then crt_err remove_extras_failed "Could not remove the remaining CRT files."; crt_boot_ro; return 1; fi
  crt_remove_work
  crt_remove_script || { crt_warn script_folder_left "The CRT Script folder could not be removed."; crt_boot_ro; return 1; }
  crt_boot_ro
  crt_log INFO 25_restore remove_leftovers outcome ok; crt_done
  ok_box "The CRT Script was removed."
}
restore_all() {
  local ans
  RST_WORK_DIR=""; RST_SCOPE=partial; RST_KIND=""
  if ! crt_restore_available; then crt_remove_leftovers_only; return; fi
  RST_KIND=$(crt_restore_kind)
  if [ "$RST_KIND" = dual ] && [ "$(crt_booted_side)" != hd ]; then crt_offer_boot_hd; return; fi
  if crt_userdata_touched; then RST_TOUCHED=yes; else RST_TOUCHED=no; fi
  crt_log INFO 25_restore restore_offered route "$RST_KIND" phase "$(crt_booted_side)"
  box_hash; box_center "${BOLD}Restore to stock Batocera${NOCOLOR}"; box_empty
  if [ "$RST_KIND" = dual ]; then box_center "Dual-boot found: the CRT (X11) boot will be removed."
  else box_center "X11 install found: CRT boot settings will be removed."; fi
  if [ "$RST_TOUCHED" != yes ]; then box_center "CRT Mode was never configured: your settings are not touched."; fi
  box_empty; box_hash; box_empty
  box_center "${BOLD}PARTIAL${NOCOLOR}"
  box_center "Removes CRT Mode and puts stock Batocera back."
  box_center "Keeps the CRT Script folder, so you can install again."
  box_center "Your own scripts and RetroArch configs stay."
  box_empty
  box_center "${BOLD}ALL${NOCOLOR}"
  box_center "As if the CRT Script had never run. Deletes the script, logs,"
  box_center "any X11 image it downloaded and every other CRT file."
  box_center "Your own scripts and RetroArch configs stay, and so do backups."
  box_center "To install again you must download the script again."
  box_empty; box_center "Games, saves, BIOS and WiFi settings are ${GREEN}NOT${NOCOLOR} changed."; box_hash; box_empty
  box_center "Type PARTIAL or ALL. Anything else cancels."; echo ""
  if ! crt_read ans; then ans=""; fi
  case "$ans" in
    PARTIAL) crt_log INFO 25_restore restore_choice choice partial ;;
    ALL) RST_SCOPE=all; crt_log INFO 25_restore restore_choice choice all ;;
    *) crt_log INFO 25_restore restore_choice choice cancelled; crt_cancelled; return 0 ;;
  esac
  crt_offer_backup || return 0
  crt_restore_run
}
# Runs before anything else: finish an interrupted restore, or ask for the reboot a finished one needs.
crt_restore_gate() {
  local ans rel
  if [ -f "$RST_PENDING" ]; then
    { read -r rel; read -r RST_KIND; read -r RST_TOUCHED; read -r RST_SCOPE; } < "$RST_PENDING"
    RST_WORK_DIR="${CRT_ROOT}${rel}"
    crt_log WARN 25_restore unfinished_restore_found route "$RST_KIND" operation "$RST_SCOPE"
    box_hash; box_center "${BOLD}A restore did not finish${NOCOLOR}"; box_empty
    box_center "It must be finished before anything else can run."; box_hash; box_empty
    if [ "$RST_KIND" = dual ] && [ "$(crt_booted_side)" != hd ]; then crt_offer_boot_hd; exit 1; fi
    box_center "Type RESTORE to finish it. Anything else exits."; echo ""
    if ! crt_read ans || [ "$ans" != RESTORE ]; then exit 1; fi
    mkdir -p "$RST_WORK_DIR" || exit 1
    crt_restore_run; exit
  fi
  if [ -f "$RST_DONE" ]; then
    box_hash; box_center "Restore finished. Reboot before running the script again."; box_hash
    box_center "Press ENTER to reboot"
    if crt_read ans; then reboot; fi
    exit 0
  fi
}

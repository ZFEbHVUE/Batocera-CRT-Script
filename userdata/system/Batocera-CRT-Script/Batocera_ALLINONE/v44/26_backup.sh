# Batocera-CRT-Script v44 - step 26: backup of your CRT settings
# Makes a copy of your settings to keep (menu 3, and offered before a restore). Needs step 25.
# Also run on its own by crt_backup_only.sh, so a v43 install can be backed up before upgrading.
# Only reads the system. Written to a .partial folder, checked, then renamed, so a killed backup is
# never mistaken for a good one. Restore never deletes this folder, and nothing here is overwritten.
UB_BASE="${CRT_ROOT}/userdata/CRT-Settings-Backup"
UB_LAST=""; UB_EXTRA=no
# Where the CRT settings are now: live (in place), stored (the Mode Switcher is holding them), mismatch or none.
crt_backup_source() {
  local u="${CRT_ROOT}/userdata/system"
  if crt_conf_has_block "$u/batocera.conf" || [ -f "$u/videomodes.conf" ]; then echo live; return; fi
  if crt_conf_has_block "${BASE_DIR}/mode_backups/crt_mode/userdata_configs/batocera.conf"; then
    if [ "$(crt_restore_kind)" = dual ] && [ "$(crt_booted_side)" = crt ]; then echo mismatch; else echo stored; fi
    return
  fi
  echo none
}
crt_ub_add() {  # $1 file or folder, $2 name inside the backup
  [ -e "$1" ] || return 0
  mkdir -p "$(dirname "$UB_TMP/$2")" || return 1
  if [ -d "$1" ]; then mkdir -p "$UB_TMP/$2" && cp -a "$1/." "$UB_TMP/$2/" || return 1
  else cp -a "$1" "$UB_TMP/$2" && cmp -s "$1" "$UB_TMP/$2" || return 1; fi
}
# Geometry sits inside the saved system overlay, which only fits this Batocera version. Take the files out.
crt_ub_mount_overlay() { mount -o loop,ro,noload "$1" "$2" 2>/dev/null; }
crt_ub_from_overlay() {
  local img="$1" mnt f
  [ -f "$img" ] || return 0
  mnt=$(mktemp -d) || return 1
  if ! crt_ub_mount_overlay "$img" "$mnt"; then rmdir "$mnt"; crt_warn overlay_unreadable "Geometry files could not be read from the overlay."; return 0; fi
  for f in etc/switchres.ini lib/firmware/edid/custom.bin etc/udev/rules.d/99-guncon.rules; do
    if ! crt_ub_add "$mnt/$f" "root/$f"; then umount "$mnt" 2>/dev/null; rmdir "$mnt" 2>/dev/null; return 1; fi
  done
  umount "$mnt" 2>/dev/null; rmdir "$mnt" 2>/dev/null || :
}
crt_ub_copy_all() {
  local src="$1" u="${CRT_ROOT}/userdata" s="${CRT_ROOT}/userdata/system" b="${CRT_ROOT}/boot"
  local d="${BASE_DIR}/mode_backups/crt_mode" conf emu cfg f
  if [ "$src" = live ]; then conf="$s/batocera.conf"; emu="$s/configs"; cfg="$s"
  else conf="$d/userdata_configs/batocera.conf"; emu="$d/emulator_configs"; cfg="$d/userdata_configs"; fi
  mkdir -p "$UB_TMP/system" || return 1
  # Undo the parking of display lines if a restore is waiting in HD.
  awk '/^## crt-hd-begin/ { skip=1; next } skip { if ($0 ~ /^## crt-hd-end/) skip=0; next } { sub(/^#crt-hd# /, ""); print }' "$conf" > "$UB_TMP/system/batocera.conf" || return 1
  for f in videomodes.conf es.arg.override 99-nvidia.conf; do crt_ub_add "$cfg/$f" "system/$f" || return 1; done
  crt_ub_add "$emu/retroarch" system/configs/retroarch || return 1
  crt_ub_add "$emu/mame" system/configs/mame || return 1
  crt_ub_add "$emu/emulationstation/es_settings.cfg" system/configs/emulationstation/es_settings.cfg || return 1
  crt_ub_add "$s/scripts" system/scripts || return 1
  if [ "$src" = stored ]; then
    # The switcher takes the two CRT scripts out of the live folder. Its newest copy can sit one level down.
    crt_ub_add "$cfg/scripts" system/scripts || return 1
    crt_ub_add "$cfg/scripts/scripts" system/scripts || return 1
    rm -rf "$UB_TMP/system/scripts/scripts"
  fi
  for f in configs/evmapy configs/multimedia_keys.conf pcmanfm.geometry.json .config/pcmanfm .config/libfm custom.sh citra-resolution services; do
    crt_ub_add "$s/$f" "system/$f" || return 1
  done
  rm -f "$UB_TMP/system/services/crt_mode_switch_watcher"
  for f in "$u"/roms/steam/*.keys; do crt_ub_add "$f" "roms/steam/${f##*/}" || return 1; done
  crt_ub_add "${CRTD}/extra/.scaling_tool_backup" scaling_tool_state || return 1
  # A half-finished operation of that tool only means something on this install.
  rm -f "$UB_TMP/scaling_tool_state/pending.json" "$UB_TMP/scaling_tool_state/operation.lock"
  # Geometry lives in the CRT system's saved overlay; also take the live files when that system is running.
  if [ "$(crt_restore_kind)" = dual ]; then
    crt_ub_add "$b/crt/overlay" overlay/crt-overlay || return 1
  elif [ "$src" = stored ]; then crt_ub_add "$d/overlay" overlay || return 1
  else crt_ub_add "$b/boot/overlay" overlay/overlay || return 1; fi
  while IFS= read -r f; do crt_ub_from_overlay "$f" || return 1; done < <(find "$UB_TMP/overlay" -type f 2>/dev/null)
  if [ "$src" = live ] && { [ "$(crt_restore_kind)" = single ] || [ "$(crt_booted_side)" = crt ]; }; then
    for f in etc/switchres.ini lib/firmware/edid/custom.bin etc/udev/rules.d/99-guncon.rules; do
      crt_ub_add "${CRT_ROOT}/$f" "root/$f" || return 1
    done
  fi
  crt_ub_add "$b/batocera-boot.conf" boot-reference/batocera-boot.conf || return 1
  while IFS= read -r f; do crt_ub_add "$f" "boot-reference$(crt_rpath "$f")" || return 1; done < <(crt_menu_list)
  if [ "$UB_EXTRA" = yes ]; then
    crt_ub_add "$u/bios" bios && crt_ub_add "$u/saves" saves || return 1
  fi
}
crt_backup_run() {
  local src n=0 last d final need avail
  UB_LAST=""
  src=$(crt_backup_source)
  case "$src" in
    none) crt_log WARN 26_backup backup_refused reason no_settings; box_center "No CRT settings were found to back up."; return 1 ;;
    mismatch) crt_log WARN 26_backup backup_refused reason wrong_mode
              box_center "This CRT boot is holding HD settings. Use the Mode Switcher"
              box_center "to return to CRT Mode, then back up."; return 1 ;;
  esac
  if pgrep -f emulatorlauncher >/dev/null 2>&1; then crt_log WARN 26_backup backup_refused reason game_running; box_center "Close the running game, then back up."; return 1; fi
  need=$(( 51200 + $(du -sk "${CRT_ROOT}/boot/crt/overlay" "${CRT_ROOT}/boot/boot/overlay" "${CRT_ROOT}/userdata/system/configs" "${BASE_DIR}/mode_backups/crt_mode" 2>/dev/null | awk '{ t+=$1 } END { print t+0 }') ))
  if [ "$UB_EXTRA" = yes ]; then need=$(( need + $(du -sk "${CRT_ROOT}/userdata/bios" "${CRT_ROOT}/userdata/saves" 2>/dev/null | awk '{ t+=$1 } END { print t+0 }') )); fi
  avail=$(df -Pk "${CRT_ROOT}/userdata" | awk 'NR==2 {print $4}')
  if [ -z "$avail" ] || [ "$avail" -le "$need" ]; then crt_err no_space "Not enough room on /userdata for a backup."; return 1; fi
  mkdir -p "$UB_BASE" || return 1
  for d in "$UB_BASE"/[0-9][0-9][0-9][0-9]_*; do
    [ -d "$d" ] || continue
    last="${d##*/}"; last="${last%%_*}"
    if [ $((10#$last)) -gt "$n" ]; then n=$((10#$last)); fi
  done
  final="$UB_BASE/$(printf '%04d' $((n+1)))_$(date +%Y-%m-%d)"
  UB_TMP="$final.partial"
  crt_log INFO 26_backup backup_started route "$(crt_restore_kind)" component "settings_$src" choice "bios_saves_$UB_EXTRA"
  box_center "Backing up your CRT settings..."
  rm -rf "$UB_TMP"
  if ! mkdir -p "$UB_TMP" || ! crt_ub_copy_all "$src" \
     || ! (cd "$UB_TMP" && find . -type f ! -name checksums ! -name info | sort | while IFS= read -r d; do md5sum "$d" || exit 1; done > checksums) \
     || ! (cd "$UB_TMP" && md5sum -c checksums >/dev/null 2>&1); then
    rm -rf "$UB_TMP"; crt_err copy_or_verify_failed "Backup failed. Nothing was changed."; return 1
  fi
  {
    echo "date=$(date '+%Y-%m-%d %H:%M')"
    echo "batocera=$(batocera-es-swissknife --version 2>/dev/null | head -n 1)"
    echo "install=$(crt_restore_kind)"
    echo "settings_from=$src"
    echo "video_output=$(awk -F= '$1=="global.videooutput" { v=$2 } END { print v }' "$UB_TMP/system/batocera.conf")"
    echo "monitor=$(crt_monitor "$UB_TMP/system/configs/mame/mame.ini")"
    echo "files=$(wc -l < "$UB_TMP/checksums" | tr -d ' ')"
  } > "$UB_TMP/info" || { rm -rf "$UB_TMP"; crt_err info_write_failed "Backup failed."; return 1; }
  for d in monitor video_output; do
    last=$(crt_ub_info "$UB_TMP" "$d" | tr -cd 'A-Za-z0-9._-')
    final="${final}_${last:-unknown}"
  done
  sync && mv "$UB_TMP" "$final" && sync || { rm -rf "$UB_TMP"; crt_err rename_failed "Backup failed."; return 1; }
  UB_LAST="$final"
  crt_log INFO 26_backup backup_finished outcome ok count "$(crt_ub_info "$final" files)" component "$(crt_ub_info "$final" monitor)" operation "$(crt_ub_info "$final" video_output)"
  ok_box "Backup saved."
  box_center "$(crt_rpath "$final")"
  box_center "Reflashing erases it: copy it to your computer to keep it safe."
}

# ---- reading saved backups ----------------------------------------------------
crt_ub_list() {
  local d
  for d in "$UB_BASE"/[0-9][0-9][0-9][0-9]_*; do
    case "$d" in *.partial) continue ;; esac
    if [ -f "$d/info" ] && [ -f "$d/checksums" ]; then printf '%s\n' "$d"; fi
  done
}
crt_ub_info() { awk -F= -v k="$2" '$1==k { print substr($0, length(k)+2); exit }' "$1/info"; }
# The monitor named in mame.ini ($1). "custom" means kept geometry, so use the name the installer recorded.
crt_monitor() {
  local m
  m=$(awk '$1=="monitor" { print $2; exit }' "$1" 2>/dev/null)
  if [ "$m" = custom ] && [ -s "$BASE_DIR/monitor_profile" ]; then m=$(head -n 1 "$BASE_DIR/monitor_profile"); fi
  printf '%s\n' "$m"
}

# ---- what the menus call ------------------------------------------------------
# Menu choice 3: a backup made to keep, for example before flashing a newer Batocera.
crt_backup_menu() {
  local ans size
  size=$(du -sk "${CRT_ROOT}/userdata/bios" "${CRT_ROOT}/userdata/saves" 2>/dev/null | awk '{ t+=$1 } END { printf "%d", (t+1023)/1024 }')
  UB_EXTRA=no
  box_empty; box_center "Include your BIOS and save files (${size} MB)?"
  box_center "ENTER = yes. Type N to skip. ROMs are never included."; echo ""
  if ! crt_read ans; then box_center "Cancelled. Nothing was changed."; return 1; fi
  case "$ans" in ""|[Yy]|[Yy][Ee][Ss]) UB_EXTRA=yes ;; esac
  crt_backup_run; UB_EXTRA=no
}
# True when there is something to back up. Menus only list Back up then.
crt_backup_possible() {
  [ ! -f "${CRTD}/.install_phase" ] || return 1   # a half-finished install is not worth keeping
  case "$(crt_backup_source)" in live|stored) return 0 ;; esac
  return 1
}
# Offered before a restore. Returns 1 if the restore must not go on.
crt_offer_backup() {
  local ans src
  src=$(crt_backup_source)
  case "$src" in live|stored) ;; *) return 0 ;; esac
  box_empty; box_center "Back up your CRT settings first?"
  box_center "Without a backup, your CRT settings are gone for good."
  box_center "ENTER = yes. Type N to skip."; echo ""
  if ! crt_read ans; then box_center "Cancelled. Nothing was changed."; return 1; fi
  case "$ans" in
    ""|[Yy]|[Yy][Ee][Ss]) crt_log INFO 26_backup backup_before_restore choice yes; crt_backup_run || { box_center "Restore cancelled."; return 1; } ;;
    [Nn]|[Nn][Oo]) crt_log INFO 26_backup backup_before_restore choice no ;;
    *) box_center "Cancelled. Nothing was changed."; return 1 ;;
  esac
}

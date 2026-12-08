# Batocera-CRT-Script v44 - step 27: restore your settings from a backup (menu 4)
# Needs steps 25 and 26.
# Puts saved settings onto a finished CRT install, which may be a newer Batocera. Nothing on /boot is
# written, the old overlay is never applied, and batocera.conf is merged setting by setting.
RFB_BEFORE=""; RFB_COUNT=0   # where replaced files are kept, and how many were written
crt_rfb_ready() {
  local u="${CRT_ROOT}/userdata/system"
  [ ! -f "$RST_PENDING" ] && [ ! -f "${CRTD}/.install_phase" ] && crt_conf_has_block "$u/batocera.conf" && [ -f "$u/videomodes.conf" ] || return 1
  [ "$(crt_restore_kind)" = single ] || [ "$(crt_booted_side)" = crt ]
}

# ---- merging batocera.conf ---------------------------------------------------
# $1 live batocera.conf, $2 saved one, $3 videomodes.conf to be used, $4 yes = backup from an older
# Batocera, whose installer values for super resolution must not replace the new ones. Prints the merged file.
crt_merge_conf() {
  awk -v older="${4:-no}" -v systems=" global $(ls "${CRT_ROOT}/userdata/roms" 2>/dev/null | tr '\n' ' ') " -v modes="$3" '
    function key(s,   k) {
      if (s ~ /^[ \t]*#/ || index(s, "=")==0) return ""
      if (match(s, /^[^=]*"\]\.[^=]*=/)) k=substr(s, 1, RLENGTH-1); else k=substr(s, 1, index(s, "=")-1)
      gsub(/^[ \t]+|[ \t]+$/, "", k); return k
    }
    function wanted(k, v,   seg) {
      seg=k; sub(/[.\[].*/, "", seg)
      if (seg=="CRT" || index(systems, " " seg " ")==0) return 0
      if (k ~ /videooutput[0-9]*$/ || k ~ /rotation$/ || k=="global.videomode") return 0
      if (older=="yes" && (k ~ /^global\.retroarch\.crt_switch_resolution(_super)?$/ || k=="fbneo.video_allow_rotate")) return 0
      if (k ~ /videomode$/ && !(v in ids) && v !~ /^(default|auto|max-)/) return 0
      return 1
    }
    BEGIN { while ((getline line < modes) > 0) { sub(/:.*/, "", line); ids[line]=1 } }
    FNR==NR { k=key($0); if (k!="") { v=substr($0, length(k)+1); sub(/^[ \t]*=[ \t]*/, "", v); if (wanted(k, v)) { if (!(k in new)) order[++n]=k; new[k]=$0 } } next }
    { k=key($0); if (k!="" && (k in new)) { if (!(k in done)) print new[k]; done[k]=1; next } print }
    END { for (i=1; i<=n; i++) if (!(order[i] in done)) { if (!head) { print "## Restored from backup"; head=1 } print new[order[i]] } }
  ' "$2" "$1"
}

# ---- screen geometry ---------------------------------------------------------
# "monitor custom" in switchres.ini means the Geometry tool was used.
crt_geo_adjusted() { [ "$(awk '$1=="monitor" { print $2; exit }' "$1" 2>/dev/null)" = custom ]; }
crt_geo_lines() { awk '$1=="monitor" || $1 ~ /^crt_range[0-9]$/ { $1=$1; print }' "$1" 2>/dev/null; }
# Keep the new switchres.ini and take only the monitor and geometry lines from the saved one.
crt_merge_switchres() {
  awk '
    function key(s,   a) { if (s ~ /^[ \t]*#[ \t]*crt_script_geometry/) return "mark"; split(s, a, /[ \t]+/); if (a[1]=="") { return (a[2] ~ /^(monitor|crt_range[0-9])$/) ? a[2] : "" } return (a[1] ~ /^(monitor|crt_range[0-9])$/) ? a[1] : "" }
    FNR==NR { k=key($0); if (k=="mark") marks[++m]=$0; else if (k!="") new[k]=$0; next }
    { k=key($0); if (k=="mark") next; if (k!="" && (k in new)) { print new[k]; done[k]=1; next } print }
    END { for (k in new) if (!(k in done)) print new[k]; for (i=1; i<=m; i++) print marks[i] }
  ' "$2" "$1"
}
# v43 saved only the adjusted crt_range0, not the Geometry tool's H size, H shift and V shift. Work them
# out so v44 shows them: find the values that turn the monitor's standard range into the saved one, using
# the mode v44 calibrates in. $1 saved crt_range0, $2 ini, $3 H size, $4 H shift, $5 V shift, $6 work dir.
# Prints the six porches switchres gives for those values.
crt_geo_porches() {
  sed -e "s/^\([[:space:]]*h_size[[:space:]]\{1,\}\)[^[:space:]]*/\1$3/" -e "s/^\([[:space:]]*h_shift[[:space:]]\{1,\}\)[^[:space:]]*/\1$4/" \
      -e "s/^\([[:space:]]*v_shift[[:space:]]\{1,\}\)[^[:space:]]*/\1$5/" "$2" > "$6/try.ini" || return 1
  (cd "$6" && DISPLAY="${DISPLAY:-:0}" switchres 640 480 60 -v -i "$6/try.ini" -c 2>&1) | awk '
    /Modeline "/ {
      sub(/.*Modeline "[^"]*" */, ""); n=split($0, m, " "); if (n<9 || m[1]+0<=0) exit 1
      il = ($0 ~ /interlace/) ? 2 : 1; hf = m[1]*1000/m[5]
      printf "%.4f %.4f %.4f %.4f %.4f %.4f %d %.4f\n", (m[3]-m[2])/m[1], (m[4]-m[3])/m[1], (m[5]-m[4])/m[1], \
        int((m[7]-m[6])/il)/hf, int((m[8]-m[7])/il)/hf, int((m[9]-m[8])/il)/hf, m[3]-m[2], m[1]
      found=1; exit
    }
    END { if (!found) exit 1 }'
}
# $1 saved crt_range0, $2 six porches. True when they are the same to the three decimals switchres keeps.
crt_geo_same() {
  awk -v r="$1" -v p="$2" 'BEGIN { split(r, a, ","); split(p, b, " "); for (i=1; i<=6; i++) { d=a[i+2]-b[i]; if (d<0) d=-d; if (d>0.0015) exit 1 } }'
}
# $1 saved switchres.ini, $2 this install's switchres.ini, $3 monitor profile, $4 work dir.
# Prints the two lines v44 keeps next to the geometry, or fails if no values reproduce it exactly.
crt_geo_translate() {
  local range size shift v out px n near=() base="$4/base.ini"
  grep -q 'crt_script_geometry' "$1" && return 1
  crt_geo_adjusted "$1" || return 1
  case "$3" in ''|custom|*[!A-Za-z0-9_]*) return 1 ;; esac
  range=$(awk '$1=="crt_range0" { $1=""; gsub(/[ \t]/, ""); print; exit }' "$1")
  [[ "$range" =~ ^[0-9.,-]+$ ]] || return 1
  command -v switchres >/dev/null 2>&1 || return 1
  sed -e "s/^\([[:space:]]*monitor[[:space:]]\{1,\}\)[^[:space:]]*/\1$3/" -e "s/^\([[:space:]]*crt_range0[[:space:]]\{1,\}\).*/\1auto/" "$2" > "$base" || return 1
  # V shift first: only the values whose vertical timings come close are worth trying.
  for v in 0 1 -1 2 -2 3 -3 4 -4 5 -5 6 -6 7 -7 8 -8 9 -9 10 -10 11 -11 12 -12 13 -13 14 -14 15 -15 16 -16; do
    out=$(crt_geo_porches "$range" "$base" 1.0 0 "$v" "$4") || return 1
    awk -v r="$range" -v p="$out" 'BEGIN { split(r, a, ","); split(p, b, " "); for (i=4; i<=6; i++) { d=a[i+2]-b[i]; if (d<0) d=-d; if (d>0.01) exit 1 } }' && near+=("$v")
  done
  # Then sizes, nearest to 1.0 first. A large V shift also moves the horizontal timings, so each is tried with it.
  for ((n=0; n<=40; n++)); do
    size=$(awk -v n="$n" 'BEGIN { d=int((n+1)/2); if (n%2==1) d=-d; v=sprintf("%.2f", 1+d/100); sub(/0$/, "", v); print v }')
    for v in ${near[@]+"${near[@]}"}; do
      out=$(crt_geo_porches "$range" "$base" "$size" 0 "$v" "$4") || return 1
      # The sync width must already match; the shift is the difference in front porch pixels.
      read -r -a px <<< "$out"
      shift=$(awk -v r="$range" -v fp="${px[6]}" -v clk="${px[7]}" -v s="${px[1]}" 'BEGIN {
        split(r, a, ","); d=a[4]-s; if (d<0) d=-d; if (d>0.0015) exit 1
        x=fp-a[3]*clk; k=int(x<0 ? x-0.5 : x+0.5); if (k<-60 || k>60) exit 1; print k }') || continue
      out=$(crt_geo_porches "$range" "$base" "$size" "$shift" "$v" "$4") || return 1
      if crt_geo_same "$range" "$out"; then
        printf '# crt_script_geometry %s:%s:%s\n# crt_script_geometry_base %s auto\n' "$size" "$shift" "$v" "$3"
        return 0
      fi
    done
  done
  return 1
}
# Point every boot entry that loads an EDID at custom.bin. Only the file name changes.
crt_boot_use_custom_edid() {
  local f out rc=0
  out=$(mktemp) || return 1
  crt_boot_rw || { rm -f "$out"; return 1; }
  while IFS= read -r f; do
    grep -q 'drm\.edid_firmware=[^ ]*:edid/' "$f" || continue
    sed 's#\(drm\.edid_firmware=[^ :]*:edid/\)[^ ]*\.bin#\1custom.bin#g' "$f" > "$out" && crt_menu_valid "$out" "$(dirname "$f")" && crt_publish "$out" "$f" || { rc=1; break; }
  done < <(crt_menu_list)
  crt_boot_ro; rm -f "$out"; return "$rc"
}

# ---- copying files into place ------------------------------------------------
# Copy one saved file into place, keeping what it replaces in $RFB_BEFORE.
crt_rfb_put() {
  local src="$1" dst="$2" old
  [ -f "$dst" ] && cmp -s "$src" "$dst" && return 0
  if [ -f "$dst" ]; then
    old="$RFB_BEFORE$(crt_rpath "$dst")"
    [ -f "$old" ] || { mkdir -p "$(dirname "$old")" && cp -p "$dst" "$old" || return 1; }
  fi
  mkdir -p "$(dirname "$dst")" && cp -p "$src" "$dst.crtnew" && cmp -s "$src" "$dst.crtnew" && mv -f "$dst.crtnew" "$dst" || { rm -f "$dst.crtnew"; return 1; }
  RFB_COUNT=$((RFB_COUNT+1))
  # Copying a backup to a computer and back loses "runnable", so scripts get it again.
  case "$(crt_rpath "$dst")" in */system/scripts/*|*/system/services/*|*/system/custom.sh) chmod 755 "$dst" || return 1 ;; esac
}
# $1 saved folder, $2 live folder, $3 same monitor yes/no, $4 "keep" = never replace an existing file.
crt_rfb_tree() {
  local src="$1" dst="$2" f from tmp
  [ -d "$src" ] || return 0
  while IFS= read -r f; do
    f="${f#./}"
    case "$(crt_rpath "$dst")/$f" in
      # Written by the installer for this machine: keep the new ones.
      */configs/mame/mame.ini|*/configs/mame/mame.ini.bak|*/configs/mame/ui.ini|*/configs/mame/plugin.ini) continue ;;
      */configs/mame/ini/vertical.ini|*/configs/mame/ini/horizont.ini) continue ;;
      */system/scripts/first_script.sh|*/system/scripts/1_GunCon2.sh) continue ;;
      # Older backups can hold a half-finished record, which would block the tool on this install.
      */.scaling_tool_backup/pending.json|*/.scaling_tool_backup/operation.lock) continue ;;
    esac
    if [ "${4:-}" = keep ] && [ -e "$dst/$f" ]; then continue; fi
    from="$src/$f"; tmp=""
    # An override often starts as a full copy of switchres.ini. On another monitor profile, drop the lines
    # that describe the old monitor and keep the rest, such as the super resolution (dotclock_min).
    case "$f" in
      *switchres.ini)
        if [ "$3" != yes ] && grep -Eq '^[[:space:]]*(monitor|crt_range[0-9]|modeline|user_mode)[[:space:]]' "$from"; then
          tmp=$(mktemp) && chmod 644 "$tmp" || return 1
          grep -Ev '^[[:space:]]*(monitor|crt_range[0-9]|modeline|user_mode)[[:space:]]|crt_script_geometry' "$from" > "$tmp" || :
          from="$tmp"
        fi ;;
    esac
    crt_rfb_put "$from" "$dst/$f" || { rm -f "$tmp"; return 1; }
    if [ -n "$tmp" ]; then rm -f "$tmp"; fi
  done < <(cd "$src" && find . -type f)
}
crt_rfb_apply() {
  local b="$1" same="$2" geo="$3" stage="$4" u="${CRT_ROOT}/userdata" s="${CRT_ROOT}/userdata/system" f marks
  crt_rfb_put "$stage/videomodes.conf" "$s/videomodes.conf" || return 1
  crt_rfb_put "$stage/batocera.conf" "$s/batocera.conf" || return 1
  for f in configs/retroarch configs/mame configs/evmapy .config/pcmanfm .config/libfm scripts services; do
    crt_rfb_tree "$b/system/$f" "$s/$f" "$same" || return 1
  done
  for f in custom.sh citra-resolution pcmanfm.geometry.json; do
    if [ -f "$b/system/$f" ]; then crt_rfb_put "$b/system/$f" "$s/$f" || return 1; fi
  done
  crt_rfb_tree "$b/roms/steam" "$u/roms/steam" "$same" || return 1
  crt_rfb_tree "$b/scaling_tool_state" "${CRTD}/extra/.scaling_tool_backup" "$same" keep || return 1
  crt_rfb_tree "$b/bios" "$u/bios" "$same" keep || return 1
  crt_rfb_tree "$b/saves" "$u/saves" "$same" keep || return 1
  # geo: all = geometry, ES centering and GunCon; extras = the last two only; no = none.
  [ "$geo" != no ] || return 0
  if [ "$geo" = all ]; then
    f="${CRT_ROOT}/etc/switchres.ini"
    crt_merge_switchres "$f" "$b/root/etc/switchres.ini" > "$stage/switchres.ini" && [ -s "$stage/switchres.ini" ] || return 1
    # Only comment lines are added, so a backup without saved values never changes the picture.
    # The backup's own settings are what its values were made with; this install's are the fallback.
    if marks=$(crt_geo_translate "$b/root/etc/switchres.ini" "$b/root/etc/switchres.ini" "$(crt_ub_info "$b" monitor)" "$stage") \
        || marks=$(crt_geo_translate "$b/root/etc/switchres.ini" "$f" "$(crt_ub_info "$b" monitor)" "$stage"); then
      printf '%s\n' "$marks" >> "$stage/switchres.ini" || return 1
      box_center "Geometry controls recovered: $(printf '%s' "$marks" | awk 'NR==1 { print $3 }')"
      crt_log INFO 27_restore_from_backup geometry_values outcome recovered component "$(printf '%s' "$marks" | awk 'NR==1 { print $3 }')"
    elif grep -q crt_script_geometry "$stage/switchres.ini"; then crt_log INFO 27_restore_from_backup geometry_values outcome saved_in_backup
    else crt_log WARN 27_restore_from_backup geometry_values outcome not_recovered
    fi
    crt_log INFO 27_restore_from_backup geometry_range range "$(awk '$1=="crt_range0" { print $2; exit }' "$stage/switchres.ini")"
    crt_rfb_put "$stage/switchres.ini" "$f" || return 1
    f=lib/firmware/edid/custom.bin
    if [ -f "$b/root/$f" ]; then crt_rfb_put "$b/root/$f" "${CRT_ROOT}/$f" || return 1; fi
    if [ -f "$b/system/99-nvidia.conf" ]; then crt_rfb_put "$b/system/99-nvidia.conf" "$s/99-nvidia.conf" || return 1; fi
  fi
  f=etc/udev/rules.d/99-guncon.rules
  if [ -f "$b/root/$f" ]; then crt_rfb_put "$b/root/$f" "${CRT_ROOT}/$f" || return 1; fi
  if [ -f "$b/system/es.arg.override" ]; then crt_rfb_put "$b/system/es.arg.override" "$s/es.arg.override" || return 1; fi
  if [ "$(crt_restore_kind)" = dual ]; then "${CRTD}/batocera-save-crt-overlay" >> "$LOG_FILE" 2>&1 || return 1
  else batocera-save-overlay >> "$LOG_FILE" 2>&1 || return 1; fi
  # Only now that the EDID is saved may the boot menu name it, as the Geometry tool did before.
  # A single-boot backup made in HD Mode holds the HD boot menus, which name no EDID to go by.
  if [ "$geo" = all ] && [ -f "$b/root/lib/firmware/edid/custom.bin" ] && { grep -rq 'edid/custom\.bin' "$b/boot-reference" 2>/dev/null \
      || ! grep -rq 'drm\.edid_firmware=' "$b/boot-reference" 2>/dev/null; }; then
    crt_boot_use_custom_edid || return 1
    crt_log INFO 27_restore_from_backup boot_screen_file outcome switched_to_custom
  elif [ "$geo" = all ]; then crt_log INFO 27_restore_from_backup boot_screen_file outcome unchanged
  fi
}

# ---- choosing a backup -------------------------------------------------------
# v44's graphics driver can name a DVI socket differently than v43 did (DVI-D-2 became DVI-I-1), so
# between those two versions any DVI name is taken to be the same port.
crt_same_port() {  # $1 backup folder, $2 current port
  local out ver
  out=$(crt_ub_info "$1" video_output); [ "$out" != "$2" ] || return 0
  ver=$(crt_ub_info "$1" batocera); ver="${ver%%[!0-9]*}"
  [ -n "$ver" ] && [ "$ver" -lt 44 ] || return 1
  case "$out:$2" in DVI-*:DVI-*) return 0 ;; esac
  return 1
}
# A backup picked from the list that was made for another monitor or port. Says what will be left out.
# Returns 0 to continue, 2 to run the installer instead, 1 to go back to the list. Lost terminal: 3.
crt_rfb_warn() {  # $1 backup monitor, $2 backup port, $3 current monitor, $4 current port
  local ans pick="$1 and $2"
  # "custom" is saved geometry, not a profile the installer lists.
  if [ "$1" = custom ]; then pick="$2"; fi
  box_hash; box_center "${RED}This backup does not match your install${NOCOLOR}"; box_empty
  box_center "This backup:       ${1:-unknown} on ${2:-unknown}"
  box_center "Your install now:  ${3:-unknown} on ${4:-unknown}"; box_empty
  box_center "${BOLD}These will NOT be restored:${NOCOLOR}"
  if [ -z "$1" ] || [ "$1" != "$3" ]; then
    box_center "Video modes"
    box_center "Screen geometry, ES centering, GunCon calibration"
    box_center "Game settings that use a missing video mode"
  else
    box_center "Screen geometry, ES centering, GunCon calibration"
  fi
  box_empty; box_center "(1)  Continue anyway"
  box_center "(2)  Run the installer again and pick ${pick}"
  box_center "ENTER = go back, nothing changes"; box_hash; echo ""
  crt_read ans || return 3
  case "$ans" in 1) return 0 ;; 2) return 2 ;; esac
  return 1
}
# Returns 2 when the user chose to run the installer again; the caller then starts it.
crt_restore_from_backup() {
  local list=() d n ans b stage s="${CRT_ROOT}/userdata/system" same=no geo=no now_mon bk_mon now_out bk_out changed color red=no rc
  local offer="" keep=no older=no saved live="${CRT_ROOT}/etc/switchres.ini"
  if ! crt_rfb_ready; then crt_log WARN 27_restore_from_backup refused reason install_not_finished; box_center "Finish the CRT install first, then run this from CRT Mode."; return 1; fi
  while IFS= read -r d; do list+=("$d"); done < <(crt_ub_list)
  if [ "${#list[@]}" -eq 0 ]; then crt_log WARN 27_restore_from_backup refused reason no_backup; box_center "No backup found in $(crt_rpath "$UB_BASE")"; return 1; fi
  now_mon=$(crt_monitor "$s/configs/mame/mame.ini")
  now_out=$(awk -F= '$1=="global.videooutput" { v=$2 } END { print v }' "$s/batocera.conf")
  crt_log INFO 27_restore_from_backup install_now component "$now_mon" operation "$now_out" count "${#list[@]}"
  while :; do
    box_hash; box_center "${BOLD}Restore from Backup${NOCOLOR}"; box_empty
    box_center "Your install now:  ${now_mon:-unknown} on ${now_out:-unknown}"; box_empty
    red=no
    for ((n=0; n<${#list[@]}; n++)); do
      d="${list[$n]}"; bk_mon=$(crt_ub_info "$d" monitor); bk_out=$(crt_ub_info "$d" video_output); color=""
      if [ -z "$bk_mon" ] || [ "$bk_mon" != "$now_mon" ] || ! crt_same_port "$d" "$now_out"; then color="$RED"; red=yes; fi
      box_center "${color}($((n+1)))  $(crt_ub_info "$d" date)   ${bk_mon:-unknown}   ${bk_out:-unknown}${color:+$NOCOLOR}"
      box_center "${color}     Batocera $(crt_ub_info "$d" batocera)${color:+$NOCOLOR}"
    done
    if [ "$red" = yes ]; then
      box_empty; box_center "${RED}Red${NOCOLOR} = made with a different monitor or port."
      box_center "Some of its settings can't be restored on this setup."
    fi
    box_hash; box_empty; box_center "Which backup? Anything else cancels."; echo ""
    if ! crt_read ans || ! [[ "$ans" =~ ^[0-9]+$ ]] || [ "$ans" -lt 1 ] || [ "$ans" -gt "${#list[@]}" ]; then
      crt_log INFO 27_restore_from_backup cancelled stage backup_list; box_center "Cancelled. Nothing was changed."; return 0
    fi
    b="${list[$((ans-1))]}"; bk_mon=$(crt_ub_info "$b" monitor); bk_out=$(crt_ub_info "$b" video_output)
    crt_log INFO 27_restore_from_backup backup_selected component "$bk_mon" operation "$bk_out" stage "batocera_$(crt_ub_info "$b" batocera | cut -d' ' -f1)"
    if [ -n "$bk_mon" ] && [ "$bk_mon" = "$now_mon" ] && crt_same_port "$b" "$now_out"; then crt_log INFO 27_restore_from_backup hardware_check outcome match; break; fi
    rc=0; crt_rfb_warn "$bk_mon" "$bk_out" "$now_mon" "$now_out" || rc=$?
    crt_log INFO 27_restore_from_backup hardware_check outcome mismatch choice "$(case "$rc" in 0) echo continue ;; 2) echo installer ;; 1) echo back ;; *) echo none ;; esac)"
    case "$rc" in
      0) break ;;
      1) continue ;;
      2) box_empty; box_center "The installer will ask you to reboot once. Then run the script"
         box_center "again and pick 1. When it has finished, run it once more and pick 4."
         box_empty; box_center "Press ENTER to start the installer."; echo ""
         if ! crt_read ans; then box_center "Cancelled. Nothing was changed."; return 0; fi
         return 2 ;;
      *) box_center "Cancelled. Nothing was changed."; return 0 ;;
    esac
  done
  box_center "Checking the backup..."
  if ! (cd "$b" && md5sum -c checksums >/dev/null 2>&1); then crt_err backup_damaged "This backup is damaged. Nothing was changed."; return 1; fi
  if [ -n "$bk_mon" ] && [ "$bk_mon" = "$now_mon" ]; then same=yes; fi
  stage=$(mktemp -d) || return 1
  cat "$s/videomodes.conf" > "$stage/videomodes.conf" || return 1
  if [ "$same" = yes ] && [ -f "$b/system/videomodes.conf" ]; then
    awk -F: 'FNR==NR { have[$1]=1; print; next } !($1 in have)' "$s/videomodes.conf" "$b/system/videomodes.conf" > "$stage/videomodes.conf" || return 1
  fi
  older=no; rc=$(crt_ub_info "$b" batocera); rc="${rc%%[!0-9]*}"
  if [ -n "$rc" ] && [ "$rc" -lt 44 ]; then older=yes; fi
  crt_merge_conf "$s/batocera.conf" "$b/system/batocera.conf" "$stage/videomodes.conf" "$older" > "$stage/batocera.conf" && [ -s "$stage/batocera.conf" ] \
    || { crt_err merge_failed "Could not merge batocera.conf. Nothing was changed."; rm -rf "$stage"; return 1; }
  changed=$(diff "$s/batocera.conf" "$stage/batocera.conf" | grep -c '^> [^#]')
  box_hash; box_center "Settings that will change in batocera.conf: ${changed}"
  box_center "Also restored: RetroArch, MAME, your scripts and key files."
  box_hash
  if [ "$same" = yes ] && crt_same_port "$b" "$now_out"; then
    saved="$b/root/etc/switchres.ini"
    if crt_geo_adjusted "$saved"; then offer=all
    elif [ -f "$b/system/es.arg.override" ] || [ -f "$b/root/etc/udev/rules.d/99-guncon.rules" ]; then offer=extras; fi
    # Geometry adjusted here and not the same in the backup: keeping it is the safe default.
    if crt_geo_adjusted "$live"; then
      if [ "$offer" != all ]; then
        keep=yes; box_center "The backup has no geometry adjustment, so yours stays."
      elif [ "$(crt_geo_lines "$live")" != "$(crt_geo_lines "$saved")" ]; then
        keep=yes; box_center "Your geometry here is different from the backup's."
      fi
    fi
  fi
  crt_log INFO 27_restore_from_backup geometry_offer operation "${offer:-none}" component "keep_yours_$keep"
  if [ -n "$offer" ]; then
    if [ "$offer" = all ]; then box_center "Screen geometry, ES centering and GunCon calibration:"
    else box_center "ES centering and GunCon calibration:"; fi
    if [ "$keep" = yes ]; then box_center "ENTER = keep yours. Type Y to use the backup's."
    else box_center "Restore from the backup? ENTER = yes. Type N to skip."; fi
    echo ""
    if ! crt_read ans; then box_center "Cancelled. Nothing was changed."; rm -rf "$stage"; return 0; fi
    case "$keep:$ans" in
      no:[Nn]|no:[Nn][Oo]) ;;
      no:*|yes:[Yy]|yes:[Yy][Ee][Ss]) geo=$offer ;;
    esac
  fi
  crt_log INFO 27_restore_from_backup geometry_choice choice "$geo"
  box_center "Type RESTORE to apply. Anything else cancels."; echo ""
  if ! crt_read ans || [ "$ans" != RESTORE ]; then crt_log INFO 27_restore_from_backup cancelled stage confirm; box_center "Cancelled. Nothing was changed."; rm -rf "$stage"; return 0; fi
  trap '' INT TERM HUP QUIT PIPE
  RFB_BEFORE="$UB_BASE/before-restore_$(date +%Y%m%d_%H%M%S)"; RFB_COUNT=0
  if ! crt_rfb_apply "$b" "$same" "$geo" "$stage"; then
    crt_err apply_failed "Stopped. Run Restore from Backup again to finish it."; rm -rf "$stage"; return 1
  fi
  rm -rf "$stage"; sync
  crt_log INFO 27_restore_from_backup restore_finished outcome ok count "$RFB_COUNT"
  ok_box "Restored ${RFB_COUNT} files from your backup. A reboot is required."
  if [ -d "$RFB_BEFORE" ]; then box_center "What it replaced is in:"; box_center "$(crt_rpath "$RFB_BEFORE")"; fi
  box_center "Press ENTER to reboot"
  if crt_read ans; then reboot; else box_center "Reboot when you are ready."; fi
}

# Batocera-CRT-Script v44 - step 07: install routing
# Entry routing: Phase 2 flag, or an X11 rerun when the Wayland dual-boot is already
# installed. Wayland with no CRT kernel -> Phase 1 then power-off.
# Plain X11 -> standard install. Then the first-run backup or the "backup found" menu.
PHASE_FLAG="${CRTD}/.install_phase"; CRT_SCRIPT_DIR="${CRTD}"; IS_PHASE2=false; IS_DUALBOOT_INSTALL=false
detect_display_stack() {
  if [ -n "$(ls /run/user/*/wayland-* 2>/dev/null)" ] || pgrep -x labwc > /dev/null 2>&1; then
    DISPLAY_STACK="wayland"
  else DISPLAY_STACK="x11"; fi
}
# The boot partition is mounted at /boot. Syslinux's /boot/linux is /boot/boot/linux here.
# Phase 1 leaves the X11 CRT kernel at /boot/crt/linux.
crt_dualboot_installed() {
  [ -f /boot/crt/linux ] && [ -f /boot/boot/linux ]
}
begin_phase2() {
  IS_PHASE2=true; IS_DUALBOOT_INSTALL=true
  # Phase 2 is an install under way, even if a partial restore came before it.
  rm -f "${RST_LEFT:-}"
  if declare -F log_event >/dev/null 2>&1; then
    log_event INFO 07_install_routing selected_route route phase2 || :
  fi
  # Dual-boot Phase 2 (same as PR #466): stock batocera-save-overlay must persist to CRT overlay.
  if grep -q 'OVERLAYFILE="/boot/boot/overlay"' /usr/bin/batocera-save-overlay 2>/dev/null; then
    sed -i 's|OVERLAYFILE="/boot/boot/overlay"|OVERLAYFILE="/boot/crt/overlay"|' /usr/bin/batocera-save-overlay
  fi
  hbox "Resuming CRT Script - Phase 2 of 2"; box_empty; box_center "X11 detected. Dual-boot is already configured."
  box_center "Continuing with CRT display setup..."; box_empty; box_hash; echo ""; sleep 2
}
_dualboot_installer_poweroff() {
  # Final dedicated CRT save already succeeded in step 24. Do not save the HD
  # overlay again using the stock saver at poweroff.
  sync 2>/dev/null || true; sync 2>/dev/null || true
  echo o > /proc/sysrq-trigger
}
# Menu for a Wayland boot that already holds CRT work. $1 = title, $2 = text for choice 1.
wayland_restore_menu() {
  box_hash; box_center "${BOLD}$1${NOCOLOR}"; box_empty
  box_center "$2 (Press 1)"; box_center "Restore to stock Batocera (Press 2)"
  if crt_backup_possible; then box_center "Back up your CRT settings (Press 3)"; fi
  box_empty; box_center "Your games and save files will ${GREEN}NOT${NOCOLOR} be deleted."; box_hash
  while :; do
    box_empty; box_center "Your choice (ENTER = 1):"; box_empty
    printf '%39s' ''
    # A lost terminal must never be read as "proceed".
    if ! IFS= read -r wl_choice 2>/dev/null <"${CRT_TTY:-/dev/tty}"; then
      box_center "No answer. Nothing was changed."; exit 1
    fi
    case "${wl_choice:-1}" in
      1) rm -f "$RST_LEFT"; return 0 ;;
      2) if declare -F log_event >/dev/null 2>&1; then
           log_event INFO 07_install_routing restore_requested operation restore_all || :
         fi
         restore_all; exit ;;
      3) if crt_backup_possible; then crt_backup_menu; exit; fi
         box_center "There are no CRT settings to back up." ;;
      *) box_center "Please press one of the numbers listed above." ;;
    esac
  done
}
detect_display_stack
if [ -f "$PHASE_FLAG" ] && [ "$(cat "$PHASE_FLAG" 2>/dev/null)" = "2" ]; then
  if [ "$DISPLAY_STACK" = "wayland" ]; then
    # Phase 2 configures the CRT system. Running it here would configure the HD one.
    wayland_restore_menu "Phase 2 is waiting, but this is the HD (Wayland) boot" "Show how to finish Phase 2"
    box_hash; box_center "Reboot, pick Batocera CRT (X11) in the boot menu,"
    box_center "then run this script again."; box_hash; exit 0
  fi
  begin_phase2
elif [ "$DISPLAY_STACK" = "wayland" ]; then
  if [ -f "$CHECK_FILE" ] || [ -f "$RST_LEFT" ] || crt_restore_available; then
    wayland_restore_menu "A previous installation was detected (Wayland)" "Run the dual-boot installer again"
  fi
  box_hash; box_center "Wayland display stack detected."; box_center "X11 is required for CRT mode."; box_hash
  box_empty; box_center "A second X11 Batocera boot entry will be set up"
  box_center "alongside your existing Wayland install."; box_center "Your ROMs, saves, and BIOS files will be shared."
  box_empty; box_hash; echo ""; sleep 2; run_phase1; exit 0
elif crt_dualboot_installed; then
  begin_phase2
fi
backup_restore_main || exit 1

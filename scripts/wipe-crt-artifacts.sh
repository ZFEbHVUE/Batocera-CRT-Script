#!/bin/bash
# Run ON Batocera (root). Idempotent CRT install artifact cleanup.
# Used by skill bato-crt-wipe-artifacts via ~/bin/ssh-batocera.sh 'bash -s' < this-file
set -euo pipefail

KEEP_X11_IMAGE=1
REMOVE_SCRIPT_TREE=1
DRY_RUN=0

usage() {
  cat <<'EOF'
Usage: wipe-crt-artifacts.sh [options]

  --purge-x11-image    Delete /userdata/batocera-x86_64*.img.gz (+ .md5)
  --keep-script-tree   Keep /userdata/system/Batocera-CRT-Script (removed by default)
  --remove-script-tree Accepted for old commands; removal is already the default
  --dry-run            Print actions only
  -h, --help           This help

Default: remove install checkpoints, CRT stragglers and the script tree; keep games, saves, Phase 1 image.
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --purge-x11-image) KEEP_X11_IMAGE=0 ;;
    --remove-script-tree) REMOVE_SCRIPT_TREE=1 ;;
    --keep-script-tree) REMOVE_SCRIPT_TREE=0 ;;
    --dry-run) DRY_RUN=1 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

run() {
  if [ "$DRY_RUN" -eq 1 ]; then
    printf 'DRY: %s\n' "$*"
  else
  "$@"
  fi
}

rm_path() {
  local p="$1"
  if [ -e "$p" ] || [ -L "$p" ]; then
    if [ "$DRY_RUN" -eq 1 ]; then
      printf 'DRY: rm -rf %s\n' "$p"
    else
      rm -rf "$p"
      printf 'removed:%s\n' "$p"
    fi
  fi
}

echo '=== CRT artifact wipe ==='

# --- Install checkpoints (Wayland "previous installation" / step 04 "backup found") ---
rm_path /userdata/Batocera-CRT-Script-Backup
rm_path /userdata/system/Batocera-CRT-Script/backup.file
rm_path /userdata/system/Batocera-CRT-Script/.install_phase
rm_path /userdata/system/Batocera-CRT-Script/batocera-save-crt-overlay
rm_path /userdata/system/Batocera-CRT-Script/Geometry_modeline/.mode_switcher_first_run
rm_path /userdata/system/Batocera-CRT-Script/Geometry_modeline/__pycache__

# --- Userdata / ES CRT tools ---
rm_path /userdata/roms/crt
rm_path /userdata/.roms_base/crt
rm_path /userdata/system/configs/emulationstation/es_systems_crt.cfg
rm_path /userdata/system/services/crt_mode_switch_watcher
rm_path /userdata/roms/ports/Kodi.sh
rm_path /userdata/system/configs/multimedia_keys.conf

# --- PCManFM Centering & Scaling ---
# Put the stock F1 launcher back before deleting the only copy of the original.
LAUNCHER=/usr/bin/filemanagerlauncher
ORIGINAL=/userdata/system/pcmanfm-filemanagerlauncher.original
launcher_hooked() { grep -q 'pcmanfm_tool\.sh' "$LAUNCHER" 2>/dev/null; }
if launcher_hooked && [ -f "$ORIGINAL" ] && [ ! -L "$ORIGINAL" ] && [ -s "$ORIGINAL" ] \
   && ! grep -q 'pcmanfm_tool\.sh' "$ORIGINAL"; then
  if [ "$DRY_RUN" -eq 1 ]; then
    printf 'DRY: restore stock F1 launcher from %s\n' "$ORIGINAL"
  else
    cat "$ORIGINAL" > "$LAUNCHER"   # keeps the launcher's mode
    printf 'restored:%s\n' "$LAUNCHER"
  fi
fi
for p in /userdata/system/pcmanfm*; do
  # A still-hooked launcher means the original is the only way back (dry run excepted).
  if [ "$p" = "$ORIGINAL" ] && [ "$DRY_RUN" -eq 0 ] && launcher_hooked; then continue; fi
  rm_path "$p"
done
# File manager preferences created by F1 use (not shipped by stock Batocera).
rm_path /userdata/system/.config/pcmanfm
rm_path /userdata/system/.config/libfm

# --- CRT Script logs (Batocera's own logs are left alone). A leftover
# TYPE_OF_CARD_DRIVERS.info changes what step 11 writes on AMD. ---
for p in /userdata/system/logs/{TYPE_OF_CARD_DRIVERS.info,Switchres_game.ini,info_game} \
  /userdata/system/logs/BootRes.log* /userdata/system/logs/CRT_Install_*.log \
  /userdata/system/logs/CRT_Installation_Verification*.log \
  /userdata/system/logs/{BUILD_15KHz_Batocera,game_START_and_STOP,geometry-ui,grid-tool,overlays-overrides}.log \
  /userdata/system/logs/{es_tool,pcmanfm_tool,crt-mode-switch-watcher,crt-script-mode-switch}.log; do
  rm_path "$p"
done

# Step 22 creates this directory. Remove it only when empty.
if [ -d /userdata/system/mame ] && [ -z "$(ls -A /userdata/system/mame)" ]; then
  rm_path /userdata/system/mame
fi

# --- X11 / CRT configs (often in overlay; safe on Wayland) ---
rm_path /etc/X11/xorg.conf.d/10-monitor.conf
rm_path /etc/X11/xorg.conf.d/20-modesetting.conf
rm_path /lib/firmware/edid/custom.bin
rm_path /userdata/system/custom.bin
rm_path /userdata/system/videomodes.conf
rm_path /userdata/system/videomodes.conf.bak
rm_path /userdata/system/es.arg.override
rm_path /userdata/system/99-nvidia.conf

# --- /usr/bin CRT media keys (step 20) ---
for f in esrestart xrestart emukill crt-mode-switch-combo crt-mode-switch-watcher.py; do
  rm_path "/usr/bin/$f"
done

# --- CRT themes / gunlight / vnc (only paths the script installs) ---
rm_path /usr/share/emulationstation/themes/es-theme-carbon/art/consoles/CRT.png
rm_path /usr/share/emulationstation/themes/es-theme-carbon/art/logos/CRT.svg
rm_path /usr/bin/mame/plugins/gunlight
rm_path /usr/share/batocera/shaders/configs/lightgun-shader
rm_path /usr/share/batocera/shaders/misc/image-adjustment_lgun.slangp
rm_path /usr/share/batocera/shaders/misc/shaders/image-adjustment_lgun.slang
for f in vnc x11vnc vnc-scaled; do
  if [ -f "/usr/bin/$f" ] && [ -f /lib/libcrypt.so.1 ] 2>/dev/null; then
    # Heuristic: CRT bundle ships libcrypt alongside vnc; skip if only stock tools present
    rm_path "/usr/bin/$f"
  fi
done

# Guncon: only revert if installer left a .bak (CRT replaced stock)
if [ -f /etc/udev/rules.d/99-guncon.rules.bak ]; then
  run cp -a /etc/udev/rules.d/99-guncon.rules.bak /etc/udev/rules.d/99-guncon.rules
  rm_path /etc/udev/rules.d/99-guncon.rules.bak
fi
if [ -f /usr/bin/guncon2_calibrate.sh.bak ]; then
  run cp -a /usr/bin/guncon2_calibrate.sh.bak /usr/bin/guncon2_calibrate.sh
  rm_path /usr/bin/guncon2_calibrate.sh.bak
fi
if [ -f /usr/bin/calibrate.py.bak ]; then
  run cp -a /usr/bin/calibrate.py.bak /usr/bin/calibrate.py
  rm_path /usr/bin/calibrate.py.bak
fi

# --- Phase 1 loop mounts (do not leave these on full tmpfs) ---
for d in /tmp/crt-img-mount /userdata/system/.crt-phase1-img-mount; do
  umount "$d" 2>/dev/null || true
  rm -rf "$d" 2>/dev/null || true
done
rm -rf /userdata/system/.crt-initrd-work /tmp/initrd-crt-work /tmp/test-bato.img 2>/dev/null || true

# --- Boot: dual-boot X11 tree and overlays ---
if [ -d /boot/crt ]; then
  if [ "$DRY_RUN" -eq 1 ]; then
    printf 'DRY: rm -rf /boot/crt\n'
  else
    mount -o remount,rw /boot 2>/dev/null || true
    rm -rf /boot/crt
    sync
    printf 'removed:/boot/crt\n'
  fi
fi
for p in /boot/boot/overlay /boot/boot-custom.sh /boot/crt_theme_assets; do
  if [ -e "$p" ] && [ "$DRY_RUN" -eq 0 ]; then mount -o remount,rw /boot; fi
  rm_path "$p"
done

# Put the boot menus back to stock, the same edits as restore in v44/25_restore.sh.
# Each edit also runs when the CRT entry is already gone, to finish an earlier partial wipe.
boot_cfg_dirty() {
  grep -qE '^LABEL crt|^DEFAULT crt|Batocera HD - Wayland|Batocera CRT \(X11\)|Batocera HD \((Wayland|verbose)\)' "$1" 2>/dev/null
}
GRUB_CFG=/boot/EFI/BOOT/grub.cfg
SYSLINUX_CFGS="/boot/boot/syslinux.cfg /boot/boot/syslinux/syslinux.cfg /boot/EFI/batocera/syslinux.cfg"

for f in $SYSLINUX_CFGS; do
  boot_cfg_dirty "$f" || continue
  if [ "$DRY_RUN" -eq 1 ]; then printf 'DRY: restore stock boot menu in %s\n' "$f"; continue; fi
  mount -o remount,rw /boot 2>/dev/null || true
  sed -i '/^LABEL crt$/,/^$/d' "$f"
  sed -i '/^DEFAULT crt$/d' "$f"
  if ! grep -q 'MENU DEFAULT' "$f"; then sed -i '/^LABEL batocera$/a\	MENU DEFAULT' "$f"; fi
  sed -i 's/Batocera HD - Wayland (\^normal)/Batocera.linux (^normal)/' "$f"
  sed -i 's/Batocera HD - Wayland (\^verbose)/Batocera.linux (^verbose)/' "$f"
  printf 'restored:%s\n' "$f"
done
if boot_cfg_dirty "$GRUB_CFG"; then
  if [ "$DRY_RUN" -eq 1 ]; then
    printf 'DRY: restore stock boot menu in %s\n' "$GRUB_CFG"
  else
    mount -o remount,rw /boot 2>/dev/null || true
    sed -i '/menuentry "Batocera CRT (X11)"/,/^}/d' "$GRUB_CFG"
    sed -i 's/menuentry "Batocera HD (Wayland)"/menuentry "Batocera.linux (normal)"/' "$GRUB_CFG"
    sed -i 's/menuentry "Batocera HD (verbose)"/menuentry "Batocera.linux (verbose)"/' "$GRUB_CFG"
    sed -i 's/set default="1"/set default="0"/' "$GRUB_CFG"
    sed -i 's/set timeout="3"/set timeout="1"/' "$GRUB_CFG"
    printf 'restored:%s\n' "$GRUB_CFG"
  fi
fi

# Phase 2 may have repointed the stock overlay saver
if grep -q 'OVERLAYFILE="/boot/crt/overlay"' /usr/bin/batocera-save-overlay 2>/dev/null; then
  if [ "$DRY_RUN" -eq 1 ]; then
    printf 'DRY: reset batocera-save-overlay to /boot/boot/overlay\n'
  else
    sed -i 's|OVERLAYFILE="/boot/crt/overlay"|OVERLAYFILE="/boot/boot/overlay"|' /usr/bin/batocera-save-overlay
    printf 'fixed:batocera-save-overlay\n'
  fi
fi

if [ "$KEEP_X11_IMAGE" -eq 0 ]; then
  for img in /userdata/batocera-x86_64*.img.gz /userdata/batocera-x86_64*.img.gz.md5; do
    rm_path "$img"
  done
fi

if [ "$REMOVE_SCRIPT_TREE" -eq 1 ]; then
  rm_path /userdata/system/Batocera-CRT-Script
fi

mount -o remount,ro /boot 2>/dev/null || true

echo '=== post-check ==='
checks_ok=1

check() {
  local name="$1" path="$2"
  if [ -e "$path" ]; then
    printf 'WARN still present: %s (%s)\n' "$name" "$path"
    checks_ok=0
  else
    printf 'ok: no %s\n' "$name"
  fi
}

check backup_checkpoint /userdata/Batocera-CRT-Script-Backup/backup.file
check boot_crt /boot/crt
check roms_crt /userdata/roms/crt
check phase_flag /userdata/system/Batocera-CRT-Script/.install_phase
check es_crt_cfg /userdata/system/configs/emulationstation/es_systems_crt.cfg
check card_type_log /userdata/system/logs/TYPE_OF_CARD_DRIVERS.info
check pcmanfm_original "$ORIGINAL"
if [ "$REMOVE_SCRIPT_TREE" -eq 1 ]; then
  check script_tree /userdata/system/Batocera-CRT-Script
fi
for f in $SYSLINUX_CFGS "$GRUB_CFG"; do
  if boot_cfg_dirty "$f"; then
    printf 'WARN still present: crt_boot_menu (%s)\n' "$f"
    checks_ok=0
  fi
done
if launcher_hooked; then
  echo "WARN still present: pcmanfm_f1_hook ($LAUNCHER)"
  checks_ok=0
else
  echo 'ok: no pcmanfm_f1_hook'
fi

if command -v batocera-resolution >/dev/null 2>&1; then
  printf 'display_stack: %s\n' "$(batocera-resolution getDisplayMode 2>/dev/null || echo unknown)"
fi

if [ "$DRY_RUN" -eq 1 ]; then
  echo 'RESULT: dry run, nothing changed (WARN lines show what is there now).'
elif [ "$checks_ok" -eq 1 ]; then
  echo 'RESULT: clean for fresh CRT installer run (upload the script again if the tree was removed).'
else
  echo 'RESULT: some artifacts remain; inspect WARN lines.'
  exit 1
fi
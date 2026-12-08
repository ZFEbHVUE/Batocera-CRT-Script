#!/bin/bash
# crt_debug_collect.sh: one-command support bundle for CRT-Script bug reports.
# READ-ONLY: reads logs and system state, changes nothing on the device.
# Logins, passwords, tokens and API keys are blanked before the bundle is saved.
# (The only command that computes anything is `switchres -c`, which calculates and exits.)
#
# Usage on the Batocera box:
#   bash /userdata/system/Batocera-CRT-Script/Batocera_ALLINONE/crt_debug_collect.sh
#   bash /userdata/crt_debug_collect.sh              (copy placed by hand on an older install)
#
# Writes a timestamped bundle to /userdata and prints its path.
# Optional: pass a different output path as the first argument.
#
# For agents and maintainers: every section starts with "===== NAME =====".
# Grep for a section name to jump to it. The index below lists them all.
# Live display queries (xrandr, batocera-resolution) use the X server's auth file,
# found automatically. Known gap: CRT_LOG is /dev/null during install, so
# per-step engine detection is not here.

OUT="${1:-/userdata/crt_debug_$(date +%Y%m%d_%H%M%S).txt}"

collect() {
  sec() { printf '\n===== %s =====\n' "$1"; }
  # Print a whole file, or say it is missing, so absence is visible in the bundle.
  cat_file() { if [ -e "$1" ]; then echo "--- $1 ($(wc -c < "$1") bytes)"; cat "$1"; else echo "--- $1: MISSING"; fi; }
  tail_file() { if [ -e "$1" ]; then echo "--- $1 (last $2 lines)"; tail -n "$2" "$1"; else echo "--- $1: MISSING"; fi; }

  sec "INDEX"
  cat <<'IDX'
  COLLECTOR         what ran, and when
  DATE / BATOCERA   OS version and kernel
  KERNEL CMDLINE    video=, drm.edid_firmware=, amdgpu.dc=
  GPU PCI + DRIVER  which driver is bound to the GPU
  DRIVER MODULES    radeon/amdgpu/i915 loaded?
  TYPE_OF_CARD      card type the installer recorded
  INSTALL RUNS      summary of every CRT_Install_*.log run
  INSTALL LOG       full text of the largest run
  VERIFICATION LOG  installer's post-install checks
  LOG FILE LIST     every log, with sizes and times
  LOGS (tails)      display.log, BootRes.log, es_tool.log, batocera-launch.log, es_launch_stderr.log
  XORG LOG (full)   /var/log/Xorg.0.log, complete
  X11 CONFIG        every file in /etc/X11/xorg.conf.d/
  SWITCHRES.INI     full /etc/switchres.ini (and userdata copy if present)
  SWITCHRES CALC    what switchres computes for 640x480 and 641x480 (calc only)
  CRT-DETECT ENV    /tmp/crt-detect/*.env from the step 11 prescan
  BATOCERA.CONF     video / es / CRT keys
  VIDEOMODES.CONF   Boot_ lines
  BOOT CONFIG       full /boot/batocera-boot.conf and syslinux APPEND lines
  ES SETTINGS       full es_settings.cfg
  PICOM             is the v44 ES compositor running?
  X AUTH FILE       which .serverauth file was used for display queries
  CURRENT RESOLUTION  batocera-resolution currentResolution (live mode)
  XRANDR            live mode info, verbose
  DMESG             DRM / display-engine lines
  BOOT-CUSTOM       /boot/boot-custom.sh and /var/log/crt_boot.log
  CRT TOOLS STORAGE /userdata filesystem, recovery folder owners/modes, Geometry, Grid and Overlays logs
  PYTHON / PYGAME   can python3 import pygame? (Grid and Centering tools need it); CPU model and flags
  END
IDX

  sec "COLLECTOR";       echo "crt_debug_collect.sh (read-only)"
  sec "DATE";            date
  sec "BATOCERA";        cat /usr/share/batocera/batocera.version 2>&1; uname -a
  sec "KERNEL CMDLINE";  cat /proc/cmdline 2>&1
  sec "GPU PCI + DRIVER"
  lspci -nnk 2>/dev/null | grep -A3 -iE 'vga|display|3d'
  for d in /sys/class/drm/card[0-9]/device; do
    [ -e "$d" ] && echo "$d -> driver: $(basename "$(readlink -f "$d/driver" 2>/dev/null)" 2>/dev/null)"
  done
  sec "DRIVER MODULES LOADED"
  lsmod 2>/dev/null | grep -E '^(radeon|amdgpu|i915) ' || echo "none of radeon/amdgpu/i915 loaded"
  sec "TYPE_OF_CARD_DRIVERS.info"; cat /userdata/system/logs/TYPE_OF_CARD_DRIVERS.info 2>&1

  sec "INSTALL RUNS: summary of every run (not only the newest)"
  for f in /userdata/system/logs/CRT_Install_*.log; do
    [ -e "$f" ] || { echo "no CRT_Install_*.log found"; break; }
    echo "--- $(basename "$f")  ($(wc -c < "$f") bytes)"
    grep -E 'session_started|session_finished|level=(WARN|ERROR)|confirmed_|choice_recorded|installation_handoff|verification_summary' "$f" \
      | sed -E 's/^[^ ]+ run=[^ ]+ //'
  done

  sec "INSTALL LOG: largest run, full text"
  largest=$(ls -S /userdata/system/logs/CRT_Install_*.log 2>/dev/null | head -1)
  echo "file: ${largest:-none}"
  [ -n "$largest" ] && cat "$largest"

  sec "BACKUP AND RESTORE: events from every run"
  grep -hE 'module=(25_restore|26_backup|27_restore_from_backup) ' /userdata/system/logs/CRT_Install_*.log 2>/dev/null \
    | grep -v 'event=module_source' | sed -E 's/ run=[^ ]+//' | sort
  for f in /userdata/system/logs/CRT_Restore_*.log /userdata/system/logs/CRT_Backup.log; do
    [ -f "$f" ] && { echo "--- $(basename "$f")"; tail -n 60 "$f"; }
  done
  sec "SAVED BACKUPS"
  for f in /userdata/CRT-Settings-Backup/*/info; do
    [ -f "$f" ] && { echo "--- $(basename "$(dirname "$f")")"; cat "$f"; }
  done
  sec "GEOMETRY NOW"; grep -E '^[[:space:]]*(monitor|crt_range[0-9])[[:space:]]|crt_script_geometry' /etc/switchres.ini 2>&1

  sec "VERIFICATION LOG"; cat_file /userdata/system/logs/CRT_Installation_Verification.log

  sec "LOG FILE LIST"; ls -l /userdata/system/logs/ 2>&1
  sec "LOGS (tails)"
  tail_file /userdata/system/logs/display.log 200
  tail_file /userdata/system/logs/BootRes.log 50
  tail_file /userdata/system/logs/es_tool.log 100
  tail_file /userdata/system/logs/batocera-launch.log 200
  tail_file /userdata/system/logs/es_launch_stderr.log 200

  sec "XORG LOG (full)"; cat_file /var/log/Xorg.0.log

  sec "X11 CONFIG"
  ls -l /etc/X11/xorg.conf.d/ 2>&1
  for f in /etc/X11/xorg.conf.d/*.conf; do [ -e "$f" ] && cat_file "$f"; done
  ls -l /etc/X11/xorg.conf.d/10-monitor.conf.* 2>/dev/null && echo "(stale 10-monitor.conf backup present)"

  sec "SWITCHRES.INI"
  cat_file /etc/switchres.ini
  [ -e /userdata/system/switchres.ini ] && cat_file /userdata/system/switchres.ini

  sec "SWITCHRES CALC (calc only, no mode switch)"
  if command -v switchres >/dev/null 2>&1; then
    for m in "640 480 60" "641 480 60"; do
      echo "--- switchres $m -c -i /etc/switchres.ini"
      switchres $m -c -i /etc/switchres.ini 2>&1
    done
  else
    echo "switchres not installed"
  fi

  sec "CRT-DETECT ENV (step 11 prescan output)"
  if [ -d /tmp/crt-detect ]; then
    for f in /tmp/crt-detect/*.env; do [ -e "$f" ] && cat_file "$f"; done
  else
    echo "/tmp/crt-detect not present (prescan files are gone after reboot)"
  fi

  sec "BATOCERA.CONF (video / es / CRT keys)"
  grep -nE 'videomode|es\.|global\.|CRT\.' /userdata/system/batocera.conf 2>&1

  sec "VIDEOMODES.CONF (Boot_ lines)"
  grep -n 'Boot_' /userdata/system/videomodes.conf 2>&1

  sec "BOOT CONFIG"
  cat_file /boot/batocera-boot.conf
  # Same locations 17_boot_config.sh writes. There is no /boot/syslinux.cfg.
  for f in /boot/boot/syslinux.cfg /boot/boot/syslinux/syslinux.cfg /boot/EFI/batocera/syslinux.cfg; do
    echo "--- $f"; grep -n 'APPEND' "$f" 2>&1
  done

  sec "ES SETTINGS"; cat_file /userdata/system/configs/emulationstation/es_settings.cfg

  sec "PICOM (v44 ES compositor)"
  pgrep -a picom 2>/dev/null || echo "picom NOT running"

  # The X server runs with -auth /userdata/system/.serverauth.<pid> (root-only file).
  # Without XAUTHORITY pointing at it, every query over SSH fails with "Authorization required".
  # Old files can be left behind, so use the one the running X server was started with.
  XAUTH_FILE=$(ps -eo args 2>/dev/null | grep -m1 -oE '/[^ ]*\.serverauth\.[0-9]+')
  [ -f "$XAUTH_FILE" ] || XAUTH_FILE=$(ls -t /userdata/system/.serverauth.* 2>/dev/null | head -1)
  export XAUTHORITY="${XAUTH_FILE:-}"
  sec "X AUTH FILE"; echo "${XAUTH_FILE:-none found (display queries will likely fail)}"
  ls -lt /userdata/system/.serverauth.* 2>&1

  sec "CURRENT RESOLUTION (batocera-resolution currentResolution)"
  if command -v batocera-resolution >/dev/null 2>&1; then
    echo "--- DISPLAY=:0 batocera-resolution currentResolution"
    DISPLAY=:0 batocera-resolution currentResolution 2>&1
    echo "(exit $?)"
  else
    echo "batocera-resolution not installed"
  fi

  sec "XRANDR (live mode, verbose)"
  DISPLAY=:0 xrandr --verbose 2>&1 | head -150

  sec "DMESG (DRM / display engine, last 80)"
  dmesg 2>/dev/null | grep -iE 'drm|amdgpu|radeon|display core|DCE|DCN|flip' | tail -n 80

  # The filtered tail above cuts kernel traces short, so print each warning with its context.
  echo "--- kernel warnings (context, first 200 lines)"
  dmesg 2>/dev/null | grep -A45 -E 'drm_WARN|WARNING: .*drivers/gpu' | head -200

  sec "BOOT-CUSTOM / CRT BOOT LOG"
  ls -l /boot/boot-custom.sh /var/log/crt_boot.log 2>&1
  tail -n 50 /var/log/crt_boot.log 2>&1

  sec "CRT TOOLS STORAGE"
  echo "--- /userdata mount"; grep ' /userdata' /proc/mounts
  echo "--- recovery folders (owner and mode)"
  ls -ld /userdata /userdata/Batocera-CRT-Script-Backup /userdata/Batocera-CRT-Script-Backup/*/ 2>&1
  ls -la /userdata/Batocera-CRT-Script-Backup /userdata/system/Batocera-CRT-Script/extra/.scaling_tool_backup 2>&1
  tail_file /userdata/system/logs/overlays-overrides.log 50
  tail_file /userdata/system/logs/geometry-ui.log 50
  tail_file /userdata/system/logs/grid-tool.log 50

  # The Grid and Centering tools need pygame. -B stops Python writing cache files.
  sec "PYTHON / PYGAME"
  python3 -V 2>&1
  PYGAME_HIDE_SUPPORT_PROMPT=1 python3 -B -c 'import pygame; print("pygame", pygame.version.ver, pygame.__file__)' 2>&1
  echo "(exit $?)"
  # NumPy (used by pygame) needs SSE4.2 and POPCNT (X86_V2). Older CPUs such as Core 2 lack them.
  echo "--- CPU"; grep -m1 'model name' /proc/cpuinfo
  echo "flags present: $(grep -m1 '^flags' /proc/cpuinfo | tr ' ' '\n' | grep -xE 'ssse3|sse4_1|sse4_2|popcnt|avx|avx2' | sort | tr '\n' ' ')"

  sec "END"
}

# Bundles get posted in public channels, so blank logins, passwords, tokens and API keys.
redact() {
  sed -E \
    -e 's/(([Pp]assword|[Pp]asswd|[Tt]oken|[Aa]pi_?[Kk]ey|[Uu]sername|wifi[0-9]*\.(key|ssid))[A-Za-z0-9_.]*[[:space:]]*=[[:space:]]*"?)[^[:space:]&"]+/\1<redacted>/g' \
    -e 's/(name="[^"]*([Pp]ass|[Uu]ser|[Tt]oken|[Kk]ey|KEY)[^"]*"[[:space:]]+value=")[^"]+/\1<redacted>/g'
}

collect 2>&1 | redact > "$OUT"
echo "Saved debug bundle: $OUT ($(wc -c < "$OUT") bytes)"
echo "Attach that file to your bug report. Contents: grep '^===== ' \"$OUT\""

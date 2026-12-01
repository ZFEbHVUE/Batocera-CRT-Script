# PCManFM Centering and Scaling

PCManFM Centering & Scaling adjusts the size and position of Batocera's F1 file
manager window while showing the real window behind a green control panel.
It adds a Python interface with keyboard and gamepad controls to CRT Tools.
Saved settings apply when F1 next launches PCManFM through the installed hook;
ordinary calibration changes do not require a reboot.

This delivery targets net-terminal-gene's `feat/v44-install-review`, commit
`178faa3915704dbed69dc1df2a1df5fddcd5877f`, from the November 30, 2026 archive.
The existing ES, Geometry, Grid and Overlays tools are unchanged. The new upstream
`crt_debug_collect.sh` is retained unchanged as well.

## Using the tool

Close existing PCManFM/F1 windows, then open **CRT Tools -> PCManFM Centering &
Scaling**. Help - Button Mapping includes an Xbox 360 diagram and a separate
keyboard page. Start calibration opens a real PCManFM preview with sample folders
and a floating adjustment panel. The exposed desktop is black and the panel keeps
keyboard/gamepad focus while the window moves.

Select Horizontal Size or Vertical Size and shrink the window first. Then adjust
its position. Values are pixel offsets from fullscreen. Growing a size clamps the
position to keep the window inside the display, so both size rows can return to
zero. GTK/Openbox minimum sizes may prevent some combinations; a rejected move
returns to the last verified preview.

Press A/Enter to review. **Discard changes** is selected by default. Apply and
save verifies the actual preview rectangle before replacing the saved profile.
B/Escape discards an active preview. Hotkey+Start exits without a review or save.
After Save, the final menu defaults to Return to EmulationStation. Reboot now is
optional, explicit, and shows progress or a controller-friendly failure screen.

The temporary directory contains sample folders, but PCManFM is a real file
manager. It is not a filesystem sandbox and may write its normal GTK/libfm
preferences. Close the preview through the tool rather than using it for file work.

## Controls

| Physical Xbox-layout control | Keyboard | Action |
| --- | --- | --- |
| D-pad / left stick up or down | Up / Down | Select a field or menu choice |
| D-pad / left stick left or right | Left / Right | Adjust one pixel |
| LB / RB | Page Down / Page Up | Adjust minus / plus ten pixels |
| A, bottom face button | Enter | Review or confirm |
| B, right face button | Escape | Back or discard preview |
| X or Y | R | Reset preview to fullscreen |
| Back/Select held + Start | Ctrl+Q | Exit without saving unsaved changes |

Start and Select have no standalone confirm action, avoiding an Enter/cancel
collision when using the exit chord. Only adjustment/navigation keys repeat.
Reset changes the preview; it changes the saved profile only after confirmed Save.

The `.keys` file uses Batocera's logical button names: logical `b` maps to Enter
and logical `a` maps to Escape. These are intentional for the tested physical
Xbox A/B positions; do not swap them based only on their JSON names.

## Settings and backups

| File | Purpose |
| --- | --- |
| `/userdata/system/pcmanfm.geometry.json` | Small, per-output and per-mode calibration profiles |
| `/userdata/system/pcmanfm-filemanagerlauncher.original` | Original F1 launcher, kept once when installing the hook |
| `/userdata/system/logs/pcmanfm_tool.log` | Tool diagnostics |

Version 3 profiles store offsets as `[x, y, width_delta, height_delta]`, plus mode
identity metadata. For example, `[40,40,-80,-80]` on 769x576 produces a 689x496
client at 40,40. Version 2 remains usable for exact matching; an explicit Save adds
version 3 metadata for that mode. Prototype version 1 files are refused and kept.

Normal calibration writes only the small profile and lock file. It does not create
a whole-overlay backup, an installation snapshot, or a history of every adjustment.
The original launcher is retained independently. Keep that original when updating.
Profile writes use a writer lock, stale-read check, bounded regular-file reads,
schema validation, fsync, atomic replacement, directory fsync and readback.

Matching prefers the exact profile. The tested AMD setup reports slightly
different pixel clocks during calibration and normal F1 launch. A fallback match
therefore permits a clock difference of at most 10,000 Hz **and** 0.1%, while
requiring all other output/EDID/rectangle/timing/flag/rotation fields to match.
Ambiguous matches are refused. Without an EDID, identical CRTs/timings on the same
connector cannot be distinguished; recalibrate after changing the monitor.

## Requirements and window ownership

The editor uses Batocera's X11/Openbox environment, Pygame and native X11/RandR
libraries. It requires a supported CRT-listed mode, one active output/controller
covering the framebuffer, and a display of at least 256x192. Wayland editing is
unsupported. Other outputs, HD modes and hardware variants need separate testing.

A separate X11 worker owns the preview and shared CRT runtime lock. It rechecks
display identity and PID/class ownership during adjustment and Save, closes only
its verified preview, and restores its background/window state during cleanup.
Existing F1 windows block calibration. Native F1 falls back to the normal file
manager when adjustment is unsupported, without launching a duplicate PCManFM.
The tool does not change Switchres timings, EDID, Openbox workarea, ES geometry or
emulator settings.

The tool uses this fork's existing runtime recovery guard and, on older cumulative
installs, its operation-journal compatibility path. Illustrated help reuses
`geometry.draw_xbox360` lazily. These dependencies are already present in the
specified fork and are not modified or silently replaced by this change.

## Installer and restore integration

Six existing repository files change:

| File under the script root | Integration |
| --- | --- |
| `Geometry_modeline/crt/gamelist.xml` | PCManFM entry plus image/thumbnail/marquee paths |
| `Batocera_ALLINONE/v44/20_crt_tools.sh` | Install launchers/keymap; install the recognized F1 hook after final confirmation |
| `Batocera_ALLINONE/v44/25_restore.sh` | Restore the recognized F1 launcher before destructive stock-restore steps |
| `Batocera_ALLINONE/v44/verify/install.sh` | Read-only hook/original and tool-entry checks |
| `Batocera_ALLINONE/v44/verify/overlay.sh` | Include `/usr/bin/filemanagerlauncher` in optional saved-overlay inspection |
| `Batocera_ALLINONE/v44/verify/preflight.sh` | Require the PCManFM tool scripts before any install step runs |

Step 20 already selects `/userdata/.roms_base` when Storage Manager/MergerFS uses
that physical backing directory; otherwise it uses `/userdata/roms`. Its existing
CRT directory copy includes all three new images. The F1 hook is installed only
in the confirmed write phase, and step 20 does not save an overlay. Existing
step 24 owns final native or dedicated-CRT persistence.

The hook replaces only the recognized PCManFM command inside
`/usr/bin/filemanagerlauncher`; surrounding mouse/cache/backglass/F4 behavior stays
intact. Install is idempotent. Unknown launcher modifications or an inconsistent
original backup are refused. Stock restore removes the recognized hook before
boot cleanup/deletion and stops when it cannot verify that operation.

For maintainers updating an existing installation without the full installer,
the helper has explicit `check`, `install` and `restore` actions:

```sh
cd /userdata/system/Batocera-CRT-Script/Geometry_modeline
python3 -B pcmanfm_launcher_patch.py check
```

`check` does not prove overlay persistence. `install` and `restore` alter the
live launcher and report that the overlay has not been saved. Persist the intended
state through the matching native/CRT overlay workflow. The calibration UI never
saves a root overlay. Do not rerun the full installer just to update artwork or
small calibration values, or restore an old whole overlay for routine feature removal.

## EmulationStation artwork

The IBM 8513 appears in both the front-view main image and angled thumbnail, with
curved CRT glass and screen content based on the supplied actual tool screenshot.
A soft corner glass reflection was added to both (top left on the main image, top
right on the thumbnail). It only adds light over the original artwork.
The transparent wordmark uses the same block-letter style as the other CRT Tools.

| File under `Geometry_modeline/crt/images/` | Dimensions | Bytes |
| --- | --- | ---: |
| `pcmanfm_adjust_tool-image.png` | 640x480 RGB | 265624 |
| `pcmanfm_adjust_tool-thumb.png` | 640x480 RGB | 264071 |
| `pcmanfm_adjust_tool-logo.png` | 400x175 RGBA | 5485 |

The PNGs total 535180 bytes. Large generation masters, reference photos and the
user screenshot are excluded. Menu references use `image`, `thumbnail` and
`marquee`. The AMD file checks below predate the reflection and logo update.

Artwork was installed and file/hash/menu checks passed on the AMD
MergerFS installation, followed by native EmulationStation suspend/resume. The
user's visual check of the installed ES artwork remains separate from file checks.

## Validation and remaining hardware work

The same 67 tests pass with no skips on private Xvfb/Openbox displays at both
769x576 and 640x480 against this exact source tree. Tests cover profile validation,
clock matching, bounds, window ownership, black background/focus cleanup, help
navigation, hotkey exit, reboot failures and installer/restore entry fixtures.
All reboot commands and unrelated OS writes in those tests are mocked.

Completed with the user on real AMD Batocera v44 hardware: preview adjustments,
return to zero, clean exposed background, Save/Discard/reopen, Xbox-layout controls,
X/Y Reset, direct hotkey exit, illustrated help, F4 terminal, Return to
EmulationStation, explicit Reboot now and profile retention. The native F1 hook
was explicitly persisted, then verified after a reboot without reinstalling it;
F1 applied the retained calibration and Alt+F4 returned normally.

Still requiring hardware checks: full fresh installation and full stock restore
on this exact maintainer base; removal and persistence of the permanent F1 hook;
NVIDIA/Intel, HD/unsupported modes, changed output/EDID, multi-output and dual-boot
variants; interruption/power-loss paths and reset followed by Save. Installer and
restore fixtures stop before unrelated destructive work, so they do not qualify
those complete operations. No wider installer production-readiness claim is made.

Pygame's bundled AVX2 and `pkg_resources` warnings were audited separately on the
test machine; they did not stop its font/resource/render checks. Older fixed tool
errors and native GTK/GIO diagnostics can remain in a cumulative log. Investigate
new tool failures rather than treating every log line as harmless.

Linux test dependencies: Python 3, Pygame, python-xlib, Xvfb and Openbox. From the
repository root, run `bash tests/pcmanfm/run_xvfb.sh`; set `PCM_TEST_SIZE=769x576`
for the other tested layout. The runner creates its own display and authentication
file and does not use a real desktop or production calibration profile.

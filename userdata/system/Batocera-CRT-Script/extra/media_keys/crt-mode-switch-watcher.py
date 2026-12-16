#!/usr/bin/env python3
"""
Watch the Steam Deck gamepad evdev node for a 4-button chord, then run
crt-mode-switch-combo via bash (same intent as triggerhappy BTN_* rules).

Chord: SELECT + START + L1 + L2 (BTN_SELECT, BTN_START, BTN_TL, BTN_TL2).
If any code is missing from the device caps, verify with: evtest /dev/input/eventN

Each chord member is read from the EmulationStation mapping for this pad
(es_input.cfg: select, start, pageup = L1, l2), so a member can be a button or
an axis. On the Steam Deck, Batocera maps L2 to the analog trigger (ABS_Z), and
on kernel 7.2 (Batocera v44) a full pull may never send BTN_TL2. The BTN_* codes
below stay as the fallback when no mapping is found, and L2 also falls back to
the analog left trigger.

Batocera's triggerhappy watches /dev/input/event*; multi-button rules can fail
on Deck due to global key state. This watcher binds one gamepad node only.

Node selection: prefers the device named exactly 'Steam Deck', then other
Deck gamepad names (e.g. 'Valve Software Steam Deck Controller'), excluding
Motion Sensors, Steam Mouse, and Virtual devices. Only nodes that expose all
chord keys are considered.

Set CRT_MODE_SWITCH_WATCHER_DEBUG=1 for per-key log lines (or create empty file
/userdata/system/crt-mode-switch-watcher.debug and restart the service; the
service wrapper enables DEBUG when that file exists).

Writes the same lines to BOTH:
  - /userdata/system/logs/crt-script-mode-switch.log (CRT Script unified log)
  - /userdata/system/logs/crt-mode-switch-watcher.log (legacy path; tail either)

Truncating only one file leaves old lines in the other. To clear both:
  truncate -s0 /userdata/system/logs/crt-script-mode-switch.log
  truncate -s0 /userdata/system/logs/crt-mode-switch-watcher.log
"""
from __future__ import annotations

import glob
import os
import subprocess
import sys
import time
import xml.etree.ElementTree as ET

try:
    from evdev import InputDevice, ecodes
except ImportError:
    sys.exit(0)

CRT_SCRIPT_LOG = "/userdata/system/logs/crt-script-mode-switch.log"
LEGACY_WATCHER_LOG = "/userdata/system/logs/crt-mode-switch-watcher.log"
_WATCHER_REV = "prod-20261215-es-mapping"
_COMBO_UD = "/userdata/system/Batocera-CRT-Script/extra/media_keys/crt-mode-switch-combo"
_COMBO_SYS = "/usr/bin/crt-mode-switch-combo"
SELECT = ecodes.BTN_SELECT
START = ecodes.BTN_START
# L1 / L2 (SDL2 jstest on Deck: 7 = L1, 9 = L2)
L1 = ecodes.BTN_TL
L2 = ecodes.BTN_TL2
CHORD_KEYS = (SELECT, START, L1, L2)
# EmulationStation input name for each chord member (ES calls L1 "pageup").
CHORD_ES_NAMES = {SELECT: "select", START: "start", L1: "pageup", L2: "l2"}
# The user's mapping wins over the one Batocera ships.
ES_INPUT_CFGS = (
    "/userdata/system/configs/emulationstation/es_input.cfg",
    "/usr/share/emulationstation/es_input.cfg",
)
# Left trigger axis when there is no mapping: ABS_Z, or ABS_HAT2Y on older hid-steam.
L2_FALLBACK_AXES = (ecodes.ABS_Z, ecodes.ABS_HAT2Y)
AXIS_HELD_FRACTION = 0.5
_DEBUG = os.environ.get("CRT_MODE_SWITCH_WATCHER_DEBUG") == "1"


def _log(msg: str) -> None:
    line = f"[{time.strftime('%Y-%m-%d %H:%M:%S')}] crt-mode-switch-watcher: {msg}\n"
    for path in (CRT_SCRIPT_LOG, LEGACY_WATCHER_LOG):
        try:
            os.makedirs(os.path.dirname(path), exist_ok=True)
            with open(path, "a", encoding="utf-8", errors="replace") as f:
                f.write(line)
        except OSError:
            pass


def _deck_name_rank(name: str) -> int | None:
    """Lower rank = higher preference. None = not a Deck gamepad candidate."""
    n = (name or "").strip()
    if n == "Steam Deck":
        return 0
    if any(x in n for x in ("Motion", "Mouse", "Virtual")):
        return None
    if "Valve" in n and "Deck" in n:
        return 1
    if "Deck" in n:
        return 2
    return None


def find_steam_deck() -> InputDevice | None:
    """Open the best evdev node that exposes all CHORD_KEYS."""
    ranked: list[tuple[int, str]] = []
    for path in sorted(glob.glob("/dev/input/event*")):
        try:
            d = InputDevice(path)
        except OSError:
            continue
        rk = _deck_name_rank(d.name or "")
        if rk is None:
            try:
                d.close()
            except OSError:
                pass
            continue
        try:
            caps = set(d.capabilities().get(ecodes.EV_KEY, []))
        except (OSError, AttributeError):
            try:
                d.close()
            except OSError:
                pass
            continue
        if any(c not in caps for c in CHORD_KEYS):
            try:
                d.close()
            except OSError:
                pass
            continue
        try:
            d.close()
        except OSError:
            pass
        ranked.append((rk, path))
    if not ranked:
        return None
    ranked.sort(key=lambda x: (x[0], x[1]))
    try:
        return InputDevice(ranked[0][1])
    except OSError:
        return None


def _combo_path() -> str:
    if os.path.isfile(_COMBO_UD):
        return _COMBO_UD
    return _COMBO_SYS


def _spawn_combo() -> None:
    combo = _combo_path()
    if not os.path.isfile(combo):
        _log(f"combo script missing (checked {_COMBO_UD} and {_COMBO_SYS})")
        return
    try:
        subprocess.Popen(
            ["/bin/bash", combo],
            start_new_session=True,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
    except OSError as e:
        _log(f"spawn failed: {e}")


def _chord_labels() -> str:
    return "SELECT+START+L1+L2 (BTN_SELECT+BTN_START+BTN_TL+BTN_TL2)"


def _sdl_guid(dev: InputDevice) -> str:
    """SDL joystick GUID for an evdev node, as es_input.cfg stores it."""
    i = dev.info
    return "".join(
        f"{v & 0xFF:02x}{(v >> 8) & 0xFF:02x}0000"
        for v in (i.bustype, i.vendor, i.product, i.version)
    )


def _es_mapping(dev: InputDevice) -> tuple[dict[str, tuple[str, int, int]], str]:
    """ES inputs for this pad as {name: (type, evdev code, direction)}, and the file used."""
    guid = _sdl_guid(dev)
    for path in ES_INPUT_CFGS:
        try:
            root = ET.parse(path).getroot()
        except (OSError, ET.ParseError):
            continue
        configs = [c for c in root.iter("inputConfig") if c.get("type") == "joystick"]
        match = [c for c in configs if (c.get("deviceGUID") or "").lower() == guid]
        if not match:
            match = [c for c in configs if c.get("deviceName") == dev.name]
        if not match:
            continue
        out: dict[str, tuple[str, int, int]] = {}
        for inp in match[0].iter("input"):
            try:
                out[inp.get("name") or ""] = (
                    inp.get("type") or "",
                    int(inp.get("code")),
                    int(inp.get("value") or 1),
                )
            except (TypeError, ValueError):
                continue
        return out, path
    return {}, ""


def _es_cfg_stamp() -> tuple:
    """Changes when a mapping file is saved, so a remap in ES is picked up."""
    stamp = []
    for path in ES_INPUT_CFGS:
        try:
            stamp.append(os.stat(path).st_mtime_ns)
        except OSError:
            stamp.append(None)
    return tuple(stamp)


def _axis_source(abs_info: dict, code: int, direction: int) -> tuple | None:
    """('abs', code, sign, threshold): held once the axis is past half travel."""
    info = abs_info.get(code)
    if info is None or info.max <= info.min:
        return None
    sign = -1 if direction < 0 else 1
    rest = info.min if info.min >= 0 else (info.min + info.max) / 2
    end = info.min if sign < 0 else info.max
    return ("abs", code, sign, rest + (end - rest) * AXIS_HELD_FRACTION)


def _chord_sources(dev: InputDevice) -> tuple[dict[int, list[tuple]], str]:
    """For each chord member, the events that count as 'held', plus a log note."""
    caps = dev.capabilities()
    key_caps = set(caps.get(ecodes.EV_KEY, []))
    abs_info = dict(caps.get(ecodes.EV_ABS, []))
    mapping, cfg = _es_mapping(dev)
    sources: dict[int, list[tuple]] = {}
    for member in CHORD_KEYS:
        found: list[tuple] = []
        typ, code, direction = mapping.get(CHORD_ES_NAMES[member], ("", -1, 1))
        if typ == "button" and code in key_caps:
            found.append(("key", code))
        elif typ == "axis":
            src = _axis_source(abs_info, code, direction)
            if src:
                found.append(src)
        if member in key_caps and ("key", member) not in found:
            found.append(("key", member))
        if member == L2 and not any(s[0] == "abs" for s in found):
            for axis in L2_FALLBACK_AXES:
                src = _axis_source(abs_info, axis, 1)
                if src:
                    found.append(src)
        sources[member] = found
    return sources, (cfg or "no es_input.cfg entry, built-in codes")


def watch_device(dev: InputDevice) -> None:
    caps = set(dev.capabilities().get(ecodes.EV_KEY, []))
    missing = [c for c in CHORD_KEYS if c not in caps]
    if missing:
        _log(f"{dev.path} lacks required EV_KEY codes {missing}; closing")
        return

    _log(
        f"listening {dev.path} ({dev.name!r}) rev={_WATCHER_REV} chord={_chord_labels()}"
    )
    sources, mapping_note = _chord_sources(dev)
    _log(f"chord sources ({mapping_note}): " + ", ".join(
        f"{CHORD_ES_NAMES[m]}={sources[m]}" for m in CHORD_KEYS
    ))
    # (event type, code) -> [(member, source index, sign, threshold)]
    lookup: dict[tuple[int, int], list[tuple]] = {}
    held: dict[tuple[int, int], bool] = {}
    for member, found in sources.items():
        for idx, src in enumerate(found):
            held[(member, idx)] = False
            if src[0] == "key":
                lookup.setdefault((ecodes.EV_KEY, src[1]), []).append((member, idx, 0, 0))
            else:
                lookup.setdefault((ecodes.EV_ABS, src[1]), []).append((member, idx, src[2], src[3]))
    armed = True
    down = {c: False for c in CHORD_KEYS}
    cfg_stamp = _es_cfg_stamp()
    next_cfg_check = time.monotonic() + 5

    for ev in dev.read_loop():
        if time.monotonic() >= next_cfg_check:
            next_cfg_check = time.monotonic() + 5
            if _es_cfg_stamp() != cfg_stamp and not any(down.values()):
                _log("es_input.cfg changed; reloading the chord mapping")
                return
        targets = lookup.get((ev.type, ev.code))
        if not targets:
            continue
        changed = False
        for member, idx, sign, threshold in targets:
            if ev.type == ecodes.EV_KEY:
                now = ev.value in (1, 2)
            else:
                now = (ev.value - threshold) * sign >= 0
            if now != held[(member, idx)]:
                held[(member, idx)] = now
                changed = True
                if _DEBUG:
                    _log(
                        f"{CHORD_ES_NAMES[member]} {'down' if now else 'up'} "
                        f"type={ev.type} code={ev.code} value={ev.value}"
                    )
        if not changed:
            continue
        for member in CHORD_KEYS:
            down[member] = any(held[(member, i)] for i in range(len(sources[member])))

        if all(down[c] for c in CHORD_KEYS) and armed:
            armed = False
            _log(f"chord matched ({_chord_labels()}): spawning bash {_combo_path()}")
            _spawn_combo()

        if not any(down[c] for c in CHORD_KEYS):
            armed = True


def main() -> None:
    _log(
        f"watcher main start rev={_WATCHER_REV} pid={os.getpid()} "
        f"DEBUG={_DEBUG} chord_keys={CHORD_KEYS}"
    )
    while True:
        dev = find_steam_deck()
        if dev is None:
            _log("Deck gamepad evdev not found; sleep 30s and retry")
            time.sleep(30)
            continue
        try:
            watch_device(dev)
        except OSError as e:
            _log(f"read_loop ended: {e}")
        except Exception as e:
            _log(f"unexpected error: {e!r}")
        finally:
            try:
                dev.close()
            except OSError:
                pass
        _log("device closed; sleep 2s and reopen")
        time.sleep(2)


if __name__ == "__main__":
    main()

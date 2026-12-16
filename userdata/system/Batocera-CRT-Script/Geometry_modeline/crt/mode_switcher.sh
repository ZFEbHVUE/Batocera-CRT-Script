#!/bin/bash
#
# ES launcher shim for the HD/CRT Mode Switcher.
# Runs as a "game" from EmulationStation; opens an xterm with mode_switcher.sh.
#
# Wayland/HD mode: xterm -maximized lands on the wrong display when a CRT DAC
# is plugged in. Fix: inject a temporary labwc window rule that pins xterm to
# the primary video output, then clean up on exit.

# The rule matches on the window title. labwc 0.20.2 (Batocera v44) matches
# "identifier" against the WM_CLASS class ("XTerm"), which xterm -name does not
# change, so an identifier rule never matches there. Title works on old and new.

ADDED_RULE=0
RC="/userdata/system/.config/labwc/rc.xml"
RULE_ID="crt-mode-switcher"

# Delete our rule in both forms: title (current) and identifier (older installs).
remove_labwc_rule() {
    sed -i -e "/<windowRule title=\"${RULE_ID}\">/,/<\/windowRule>/d" \
           -e "/<windowRule identifier=\"${RULE_ID}\">/,/<\/windowRule>/d" "$RC" 2>/dev/null
}

cleanup_labwc_rule() {
    [ -f "$RC" ] || return 0
    grep -qE "<windowRule (title|identifier)=\"${RULE_ID}\">" "$RC" 2>/dev/null || return 0
    remove_labwc_rule
    local pid; pid=$(pgrep -x labwc | head -1)
    [ -n "$pid" ] && kill -HUP "$pid" 2>/dev/null
}
trap cleanup_labwc_rule EXIT

if pgrep -x labwc >/dev/null 2>&1 && [ -f "$RC" ]; then
    PRIMARY=$(grep -m1 '^global.videooutput=' /userdata/system/batocera.conf 2>/dev/null | cut -d= -f2)
    if [ -n "$PRIMARY" ]; then
        # Remove any stale rule from a prior crash or double-launch
        remove_labwc_rule
        sed -i 's|</windowRules>|    <windowRule title="'"${RULE_ID}"'">\n      <action name="MoveToOutput">\n        <output>'"$PRIMARY"'</output>\n      </action>\n      <action name="ToggleMaximize"/>\n    </windowRule>\n  </windowRules>|' "$RC"
        LABWC_PID=$(pgrep -x labwc | head -1)
        [ -n "$LABWC_PID" ] && kill -HUP "$LABWC_PID" 2>/dev/null
        sleep 0.3
        ADDED_RULE=1
    fi
fi

XTERM_NAME=""
[ "$ADDED_RULE" = "1" ] && XTERM_NAME="-T $RULE_ID"

DISPLAY=:0.0 xterm $XTERM_NAME -fs 15 -maximized \
    +sb -fg white -bg black -fa "DejaVuSansMono" -en UTF-8 \
    -cr black -ms black \
    -xrm 'XTerm*pointerColor: black' -xrm 'XTerm*pointerColorBackground: black' \
    -e /userdata/system/Batocera-CRT-Script/Geometry_modeline/mode_switcher.sh

# cleanup_labwc_rule runs automatically via EXIT trap

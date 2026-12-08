#!/bin/bash
# Quiet mode for testing on the real Steam Machine while someone else is watching the TV.
#   scripts/quiet-mode.sh on       HDMI-CEC off, the USB speakers (Teufel Concept 8) off, sound to the machine's HDMI output
#   scripts/quiet-mode.sh off      puts back what was there when it was turned on (CEC may wake the TV: nobody watching then)
#   scripts/quiet-mode.sh status
# Run on the machine as the session user (needs passwordless sudo). From another computer:
#   ssh steammachine bash -s -- on < scripts/quiet-mode.sh
# It does not stop the picture: a reboot or a gaming-session restart still interrupts the HDMI signal.
# Env: QUIET_SPEAKERS (card name pattern, default concept_8), QUIET_STATE, QUIET_BLACKLIST.
set -uo pipefail
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"

UNITS=(cecd.service cec-audio-control.socket cec-audio-control.service steamos-manager-configure-cecd.service)
MODULE=cros_ec_cec
SPEAKERS="${QUIET_SPEAKERS:-concept_8}"
STATE="${QUIET_STATE:-$HOME/.local/state/steamify-quiet-mode}"
BLACKLIST="${QUIET_BLACKLIST:-/etc/modprobe.d/99-steamify-quiet-mode.conf}"

die() { echo "quiet-mode: $*" >&2; exit 1; }
card() { pactl list cards short | awk -v p="$SPEAKERS" 'tolower($2) ~ tolower(p) { print $2; exit }'; }
profile_of() { pactl list cards | awk -v c="$1" '$1 == "Name:" { f = ($2 == c) } f && /Active Profile:/ { print $3; exit }'; }
mute_of() { pactl get-sink-mute "$1" 2>/dev/null | awk '{ print $2 }'; }
module_loaded() { lsmod | grep -q "^$MODULE "; }
hdmi_sink() { pactl list sinks short | awk '$2 ~ /^alsa_output\..*hdmi/ { print $2; exit }'; }

save() {
    local u c sink
    mkdir -p "$(dirname "$STATE")" || return 1
    {
        for u in "${UNITS[@]}"; do
            echo "unit $u $(systemctl --user is-enabled "$u" 2>/dev/null || true) $(systemctl --user is-active "$u" 2>/dev/null || true)"
        done
        echo "module $(module_loaded && echo loaded || echo absent)"
        c="$(card)"; [[ -n "$c" ]] && echo "card $c $(profile_of "$c")"
        echo "default $(pactl get-default-sink)"
        sink="$(hdmi_sink)"; [[ -n "$sink" ]] && echo "hdmimute $sink $(mute_of "$sink")"
    } > "$STATE.tmp" && mv "$STATE.tmp" "$STATE"
}

quiet_on() {
    local c sink i
    if [[ -f "$STATE" ]]; then
        echo "Already on: keeping the settings saved the first time."
    else
        save || die "couldn't save the current settings: nothing changed"
    fi
    systemctl --user stop "${UNITS[@]}" 2>/dev/null
    systemctl --user mask "${UNITS[@]}" >/dev/null 2>&1 || die "couldn't mask the CEC services"
    printf '# Steamify quiet mode: HDMI-CEC off. Removed by scripts/quiet-mode.sh off.\nblacklist %s\ninstall %s /bin/false\n' "$MODULE" "$MODULE" |
        sudo tee "$BLACKLIST" >/dev/null || die "couldn't write $BLACKLIST"
    if module_loaded; then sudo modprobe -r "$MODULE" || die "couldn't unload $MODULE"; fi
    c="$(card)"; [[ -n "$c" ]] && pactl set-card-profile "$c" off
    for i in 1 2 3 4 5; do sink="$(hdmi_sink)"; [[ -n "$sink" ]] && break; sleep 1; done
    if [[ -n "$sink" ]]; then pactl set-default-sink "$sink"; pactl set-sink-mute "$sink" 0; else echo "No HDMI sound output found." >&2; fi
    quiet_status
}

quiet_off() {
    [[ -f "$STATE" ]] || die "not on (no saved settings in $STATE)"
    local kind a b c
    local -a start=()
    sudo rm -f "$BLACKLIST" || die "couldn't remove $BLACKLIST"
    grep -qx 'module loaded' "$STATE" && { sudo modprobe "$MODULE" || echo "couldn't load $MODULE: reboot to get it back" >&2; }
    while read -r kind a b c; do
        case "$kind" in
            unit)
                [[ "$b" == masked* ]] || systemctl --user unmask "$a" >/dev/null 2>&1
                [[ "$c" == active ]] && start+=("$a") ;;
            card) pactl set-card-profile "$a" "$b" ;;
        esac
    done < "$STATE"
    systemctl --user daemon-reload
    [[ ${#start[@]} -gt 0 ]] && systemctl --user start "${start[@]}"
    sleep 2   # the speakers' sink appears a moment after their profile is back
    while read -r kind a b c; do
        case "$kind" in
            default) pactl set-default-sink "$a" ;;
            hdmimute) pactl set-sink-mute "$a" "$([[ "$b" == yes ]] && echo 1 || echo 0)" ;;
        esac
    done < "$STATE"
    rm -f "$STATE"
    quiet_status
}

quiet_status() {
    local u c
    [[ -f "$STATE" ]] && echo "quiet mode: on" || echo "quiet mode: off"
    echo "CEC driver: $(module_loaded && echo loaded || echo 'not loaded')"
    for u in "${UNITS[@]}"; do echo "  $u: $(systemctl --user is-enabled "$u" 2>/dev/null || true), $(systemctl --user is-active "$u" 2>/dev/null || true)"; done
    c="$(card)"; [[ -n "$c" ]] && echo "speakers: $(profile_of "$c")"
    echo "sound output: $(pactl get-default-sink)"
}

case "${1:-status}" in
    on) quiet_on ;;
    off) quiet_off ;;
    status) quiet_status ;;
    *) die "usage: $0 on|off|status" ;;
esac

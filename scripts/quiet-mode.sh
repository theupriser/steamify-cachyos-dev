#!/bin/bash
# Quiet mode for testing on the real Steam Machine while someone else is watching the TV.
#   scripts/quiet-mode.sh video    video quiet: HDMI-CEC off, so the machine can't wake or switch the TV; sound as normal
#   scripts/quiet-mode.sh all      video and sound quiet: also the USB speakers (Teufel Concept 8) off, sound to HDMI ("on" too)
#   scripts/quiet-mode.sh off      not quiet: what was there before (CEC may wake the TV: nobody watching then)
#   scripts/quiet-mode.sh status
# Run on the machine as the session user (needs passwordless sudo). From another computer:
#   ssh steammachine bash -s -- all < scripts/quiet-mode.sh
# It does not stop the picture: a reboot or a gaming-session restart still interrupts the HDMI signal.
# Env: QUIET_SPEAKERS (card name pattern, default concept_8), QUIET_STATE, QUIET_BLACKLIST.
set -uo pipefail
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"

UNITS=(cecd.service cec-audio-control.socket cec-audio-control.service steamos-manager-configure-cecd.service)
MODULE=cros_ec_cec
SPEAKERS="${QUIET_SPEAKERS:-concept_8}"
STATE="${QUIET_STATE:-$HOME/.config/quietmode/state}"
# settings saved by the first version, in its old place: move them along
OLD="$HOME/.local/state/steamify-quiet-mode"
if [[ -z "${QUIET_STATE:-}" && -f "$OLD" && ! -f "$STATE" ]]; then
    mkdir -p "$(dirname "$STATE")" && mv "$OLD" "$STATE"
    [[ -f "$OLD.mode" ]] && mv "$OLD.mode" "$STATE.mode"
fi
BLACKLIST="${QUIET_BLACKLIST:-/etc/modprobe.d/99-steamify-quiet-mode.conf}"

die() { echo "quiet-mode: $*" >&2; exit 1; }
card() { pactl list cards short | awk -v p="$SPEAKERS" 'tolower($2) ~ tolower(p) { print $2; exit }'; }
profile_of() { pactl list cards | awk -v c="$1" '$1 == "Name:" { f = ($2 == c) } f && /Active Profile:/ { print $3; exit }'; }
mute_of() { pactl get-sink-mute "$1" 2>/dev/null | awk '{ print $2 }'; }
# not `lsmod | grep -q`: with pipefail grep quitting early fails the pipe, and a loaded driver looks absent
module_loaded() { grep -q "^$MODULE " < <(lsmod); }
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

mode_now() {
    # not quiet: off. State without a mode file: made by the first version, which did everything.
    [[ -f "$STATE" ]] || { echo off; return; }
    cat "$STATE.mode" 2>/dev/null || echo all
}

cec_off() {
    systemctl --user stop "${UNITS[@]}" 2>/dev/null
    systemctl --user mask "${UNITS[@]}" >/dev/null 2>&1 || die "couldn't mask the CEC services"
    printf '# Steamify quiet mode: HDMI-CEC off. Removed by scripts/quiet-mode.sh off.\nblacklist %s\ninstall %s /bin/false\n' "$MODULE" "$MODULE" |
        sudo tee "$BLACKLIST" >/dev/null || die "couldn't write $BLACKLIST"
    if module_loaded; then sudo modprobe -r "$MODULE" || die "couldn't unload $MODULE"; fi
}

cec_restore() {
    local kind a b c
    local -a start=()
    sudo rm -f "$BLACKLIST" || die "couldn't remove $BLACKLIST"
    grep -qx 'module loaded' "$STATE" && { sudo modprobe "$MODULE" || echo "couldn't load $MODULE: reboot to get it back" >&2; }
    while read -r kind a b c; do
        [[ "$kind" == unit ]] || continue
        [[ "$b" == masked* ]] || systemctl --user unmask "$a" >/dev/null 2>&1
        [[ "$c" == active ]] && start+=("$a")
    done < "$STATE"
    systemctl --user daemon-reload
    [[ ${#start[@]} -gt 0 ]] && systemctl --user start "${start[@]}"
}

sound_off() {
    local c sink i
    c="$(card)"; [[ -n "$c" ]] && pactl set-card-profile "$c" off
    for i in 1 2 3 4 5; do sink="$(hdmi_sink)"; [[ -n "$sink" ]] && break; sleep 1; done
    if [[ -n "$sink" ]]; then pactl set-default-sink "$sink"; pactl set-sink-mute "$sink" 0; else echo "No HDMI sound output found." >&2; fi
}

sound_restore() {
    local kind a b c
    while read -r kind a b c; do
        [[ "$kind" == card ]] && pactl set-card-profile "$a" "$b"
    done < "$STATE"
    sleep 2   # the speakers' sink appears a moment after their profile is back
    while read -r kind a b c; do
        case "$kind" in
            default) pactl set-default-sink "$a" ;;
            hdmimute) pactl set-sink-mute "$a" "$([[ "$b" == yes ]] && echo 1 || echo 0)" ;;
        esac
    done < "$STATE"
}

quiet_on() {
    # quiet_on video|all
    local was; was="$(mode_now)"
    if [[ "$was" == off ]]; then
        save || die "couldn't save the current settings: nothing changed"
    fi
    echo "$1" > "$STATE.mode"
    cec_off
    if [[ "$1" == all ]]; then sound_off; elif [[ "$was" == all ]]; then sound_restore; fi
    quiet_status
}

quiet_off() {
    local was; was="$(mode_now)"
    [[ "$was" != off ]] || die "not on (no saved settings in $STATE)"
    cec_restore
    [[ "$was" == all ]] && sound_restore   # video mode never touched the sound: leave what was chosen meanwhile
    rm -f "$STATE" "$STATE.mode"
    quiet_status
}

quiet_status() {
    local u c
    case "$(mode_now)" in video) echo "quiet mode: video" ;; all) echo "quiet mode: video and sound" ;; *) echo "quiet mode: off" ;; esac
    echo "CEC driver: $(module_loaded && echo loaded || echo 'not loaded')"
    for u in "${UNITS[@]}"; do echo "  $u: $(systemctl --user is-enabled "$u" 2>/dev/null || true), $(systemctl --user is-active "$u" 2>/dev/null || true)"; done
    c="$(card)"; [[ -n "$c" ]] && echo "speakers: $(profile_of "$c")"
    echo "sound output: $(pactl get-default-sink)"
}

case "${1:-status}" in
    video) quiet_on video ;;
    all|on) quiet_on all ;;
    off) quiet_off ;;
    status) quiet_status ;;
    *) die "usage: $0 video|all|off|status" ;;
esac

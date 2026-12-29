#!/bin/bash
set -e
DIR=$(cd -- "$(dirname -- "$0")" && pwd)
if [[ $EUID != 0 ]]; then
    echo 'The RCD GUI needs root access to its test controller. Run this launcher with sudo.' >&2
    exit 1
fi

wait_for_desktop=false
if [[ ${1:-} == --wait-for-desktop ]]; then
    wait_for_desktop=true
    shift
fi

attach_desktop()
{
    local session properties property value user_id='' user_name='' session_type='' session_class=''
    local runtime desktop_env wayland='' display='' xauth='' socket
    local -a wayland_sockets=()

    session=$(loginctl show-seat seat0 -p ActiveSession --value 2>/dev/null) || return 1
    [[ -n "$session" ]] || return 1
    properties=$(loginctl show-session "$session" -p User -p Name -p Type -p Class 2>/dev/null) || return 1
    while IFS='=' read -r property value; do
        case "$property" in
            User) user_id=$value ;;
            Name) user_name=$value ;;
            Type) session_type=$value ;;
            Class) session_class=$value ;;
        esac
    done <<< "$properties"
    [[ "$session_class" == user && "$user_id" =~ ^[0-9]+$ && -n "$user_name" ]] || return 1
    [[ "$session_type" == wayland || "$session_type" == x11 ]] || return 1
    runtime=$(loginctl show-user "$user_id" -p RuntimePath --value 2>/dev/null) || return 1
    [[ -n "$runtime" && -d "$runtime" ]] || return 1

    # Read the desktop's display settings as its owner, without sourcing them.
    desktop_env=$(runuser -u "$user_name" -- env XDG_RUNTIME_DIR="$runtime" \
        systemctl --user show-environment 2>/dev/null) || desktop_env=''
    while IFS='=' read -r property value; do
        case "$property" in
            WAYLAND_DISPLAY) wayland=$value ;;
            DISPLAY) display=$value ;;
            XAUTHORITY) xauth=$value ;;
        esac
    done <<< "$desktop_env"

    if [[ "$session_type" == wayland ]]; then
        wayland=${wayland#"$runtime"/}
        if [[ -z "$wayland" || "$wayland" == */* || ! -S "$runtime/$wayland" ]]; then
            for socket in "$runtime"/wayland-*; do
                [[ -S "$socket" ]] && wayland_sockets+=("$socket")
            done
            (( ${#wayland_sockets[@]} == 1 )) || return 1
            wayland=${wayland_sockets[0]##*/}
        fi
        export XDG_RUNTIME_DIR="$runtime" WAYLAND_DISPLAY="$wayland" GDK_BACKEND=wayland
    else
        [[ -n "$display" ]] || display=$(loginctl show-session "$session" -p Display --value 2>/dev/null)
        [[ "$display" =~ ^:[0-9]+(\.[0-9]+)?$ ]] || return 1
        [[ -r "$xauth" ]] || xauth="$runtime/gdm/Xauthority"
        [[ -r "$xauth" ]] || return 1
        export DISPLAY="$display" XAUTHORITY="$xauth" GDK_BACKEND=x11
    fi
}

# Keep an explicitly supplied display. sudo may preserve a local DISPLAY
# without its Xauthority, so discover the desktop again in that case.
if [[ -z ${WAYLAND_DISPLAY:-} && ( -z ${DISPLAY:-} || ( "$DISPLAY" == :* && -z ${XAUTHORITY:-} ) ) ]]; then
    if [[ -n ${XDG_RUNTIME_DIR:-} && -S "$XDG_RUNTIME_DIR/wayland-0" ]]; then
        export WAYLAND_DISPLAY=wayland-0 GDK_BACKEND=wayland
    elif ! attach_desktop && [[ -z ${DISPLAY:-} ]]; then
        if "$wait_for_desktop"; then
            echo 'Waiting for the active desktop session.'
            until attach_desktop; do sleep 2; done
        else
            echo 'No active desktop display found. Log in on the board or supply its display environment.' >&2
            exit 1
        fi
    fi
fi

mkdir -p /run/lock
exec 9>/run/lock/rcd-gui.lock
flock -n 9 || exit 0
exec python3 "$DIR/powercycle-gui.py" "$@"

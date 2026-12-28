#!/usr/bin/env bash

# Volume Control Script with Dunst OSD Notification
NOTIF_ID=25633

get_volume() {
    wpctl get-volume @DEFAULT_AUDIO_SINK@ | awk '{print int($2 * 100)}'
}

is_muted() {
    wpctl get-volume @DEFAULT_AUDIO_SINK@ | grep -q "MUTED"
}

get_icon() {
    local vol="$1"
    if is_muted; then
        echo "󰝟"
    elif [ "$vol" -ge 65 ]; then
        echo "󰕾"
    elif [ "$vol" -ge 30 ]; then
        echo "󰖀"
    else
        echo "󰕿"
    fi
}

show_notification() {
    local val="$1"
    local icon
    icon=$(get_icon "$val")
    if is_muted; then
        dunstify -u low \
            -r "$NOTIF_ID" \
            -h string:x-dunst-stack-tag:volume \
            -h int:value:0 \
            -a "Volume" \
            "$icon  Volume" \
            "Muted" \
            -t 1200
    else
        dunstify -u low \
            -r "$NOTIF_ID" \
            -h string:x-dunst-stack-tag:volume \
            -h int:value:"$val" \
            -a "Volume" \
            "$icon  Volume" \
            "${val}%" \
            -t 1200
    fi
}

action="${1:-+}"
step="${2:-5}"

case "$action" in
    "+"|"up")
        wpctl set-volume -l 1.0 @DEFAULT_AUDIO_SINK@ "${step}%+"
        vol=$(get_volume)
        ;;
    "-"|"down")
        wpctl set-volume @DEFAULT_AUDIO_SINK@ "${step}%-"
        vol=$(get_volume)
        ;;
    "toggle"|"mute")
        wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle
        vol=$(get_volume)
        ;;
    *)
        if [[ "$action" =~ ^[0-9]+$ ]]; then
            vol="$action"
            if [ "$vol" -gt 100 ]; then vol=100; fi
            if [ "$vol" -lt 0 ]; then vol=0; fi
            wpctl set-volume -l 1.0 @DEFAULT_AUDIO_SINK@ "${vol}%"
        else
            vol=$(get_volume)
        fi
        ;;
esac

show_notification "$vol"

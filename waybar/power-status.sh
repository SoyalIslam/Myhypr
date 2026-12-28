#!/bin/bash

# Find first available battery cleanly
BAT=$(ls -d /sys/class/power_supply/BAT* 2>/dev/null | head -n1)

if [ -n "$BAT" ] && [ -f "$BAT/capacity" ]; then
    capacity=$(cat "$BAT/capacity" 2>/dev/null)
    status=$(cat "$BAT/status" 2>/dev/null)

    if [ "$status" = "Charging" ]; then
        text="🔌 $capacity%"
    else
        text="🔋 $capacity%"
    fi

    # Read remaining energy/charge and rate from sysfs
    now=""
    full=""
    rate=""
    if [ -f "$BAT/energy_now" ] && [ -f "$BAT/energy_full" ] && [ -f "$BAT/power_now" ]; then
        now=$(cat "$BAT/energy_now" 2>/dev/null)
        full=$(cat "$BAT/energy_full" 2>/dev/null)
        rate=$(cat "$BAT/power_now" 2>/dev/null)
    elif [ -f "$BAT/charge_now" ] && [ -f "$BAT/charge_full" ] && [ -f "$BAT/current_now" ]; then
        now=$(cat "$BAT/charge_now" 2>/dev/null)
        full=$(cat "$BAT/charge_full" 2>/dev/null)
        rate=$(cat "$BAT/current_now" 2>/dev/null)
    fi

    # Some drivers report negative current_now while discharging
    if [[ "$rate" =~ ^-?[0-9]+$ ]] && [ "$rate" -lt 0 ]; then
        rate=$(( -rate ))
    fi

    format_duration() {
        local mins=$1
        local h=$(( mins / 60 ))
        local m=$(( mins % 60 ))
        if [ "$h" -gt 0 ]; then
            printf '%dh %dm' "$h" "$m"
        else
            printf '%dm' "$m"
        fi
    }

    case "$status" in
        Discharging)
            if [[ "$now" =~ ^[0-9]+$ ]] && [[ "$rate" =~ ^[0-9]+$ ]] && [ "$rate" -gt 0 ]; then
                mins=$(( now * 60 / rate ))
                tooltip="Discharging: $(format_duration "$mins") left"
            else
                tooltip="Discharging: calculating..."
            fi
            ;;
        Charging)
            if [[ "$now" =~ ^[0-9]+$ ]] && [[ "$full" =~ ^[0-9]+$ ]] && [[ "$rate" =~ ^[0-9]+$ ]] && [ "$rate" -gt 0 ]; then
                rem=$(( full - now ))
                if [ "$rem" -le 0 ]; then
                    tooltip="Charging: almost full"
                else
                    mins=$(( rem * 60 / rate ))
                    tooltip="Charging: $(format_duration "$mins") to full"
                fi
            else
                tooltip="Charging: calculating..."
            fi
            ;;
        Full)
            tooltip="Fully charged"
            ;;
        "Not charging")
            tooltip="Not charging ($capacity%)"
            ;;
        *)
            tooltip="${status:-Unknown} ($capacity%)"
            ;;
    esac

    tooltip="${tooltip//\"/\\\"}"
    printf '{"text": "%s", "tooltip": "%s"}\n' "$text" "$tooltip"
else
    # Desktop/Plugged status
    printf '{"text": "󰚥 Plugged", "tooltip": "Plugged in (no battery)"}\n'
fi

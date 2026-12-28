#!/usr/bin/env bash
# Ensure cursor-clip-daemon is running, then toggle the clipboard history overlay.

if ! pgrep -f '[c]ursor-clip-daemon' >/dev/null 2>&1; then
    setsid -f cursor-clip-daemon </dev/null >/dev/null 2>&1
    sleep 0.3
fi

exec cursor-clip-toggle

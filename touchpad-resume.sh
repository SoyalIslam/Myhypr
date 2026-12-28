#!/bin/sh
case "$1" in
    post)
        sleep 1
        /usr/bin/modprobe -r i2c_hid_acpi
        /usr/bin/modprobe -r i2c_hid
        /usr/bin/modprobe i2c_hid
        /usr/bin/modprobe i2c_hid_acpi
        ;;
esac

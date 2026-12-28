#!/usr/bin/env bash
# Reset I2C HID touchpad drivers without rebooting

echo "Reloading touchpad kernel modules (i2c_hid_acpi)..."
sudo modprobe -r i2c_hid_acpi
sudo modprobe -r i2c_hid
sleep 0.5
sudo modprobe i2c_hid
sudo modprobe i2c_hid_acpi

echo "Touchpad driver reloaded! Multi-finger gestures should now work."

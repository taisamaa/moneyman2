#!/usr/bin/env bash
# Idempotent: starts the emulator only if not already running, then forwards port.
set -e

ANDROID_HOME="$HOME/Android/Sdk"
ADB="$ANDROID_HOME/platform-tools/adb"
EMU="$ANDROID_HOME/emulator/emulator"
AVD="Pixel_7_API35"

if ! "$ADB" devices 2>/dev/null | grep -q "emulator"; then
  echo "Starting $AVD emulator..."
  "$EMU" -avd "$AVD" -no-boot-anim -gpu swiftshader_indirect > /tmp/emulator.log 2>&1 &
  echo "Waiting for Android 15 to boot (this takes ~60s the first time)..."
  until "$ADB" shell getprop sys.boot_completed 2>/dev/null | grep -q "1"; do
    sleep 3
  done
  echo "Emulator ready."
else
  echo "Emulator already running."
fi

"$ADB" reverse tcp:8000 tcp:8000
echo "Port 8000 forwarded to host. Android ready."

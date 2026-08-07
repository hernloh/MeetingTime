#!/bin/zsh
# Build MeetingTime.app from main.swift. Re-run after editing main.swift.
set -e
cd "$(dirname "$0")"
swiftc -O -parse-as-library -o MeetingTime main.swift
rm -rf MeetingTime.app
mkdir -p MeetingTime.app/Contents/MacOS
cp Info.plist MeetingTime.app/Contents/Info.plist
mv MeetingTime MeetingTime.app/Contents/MacOS/MeetingTime
codesign --force --sign - MeetingTime.app
echo "Built $(pwd)/MeetingTime.app"

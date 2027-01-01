#!/bin/zsh
# The DJ orb outside the app.
#
#   scripts/dj-orb/run.sh bake             rewrite Assets.xcassets/DJOrb-*/orb.png
#   scripts/dj-orb/run.sh frames <dir>     capture the motion
#   scripts/dj-orb/run.sh gpu              GPU time per frame
#   scripts/dj-orb/run.sh run <mode>       Mac CPU: live|calm|paused|still|flipbook|none
#   scripts/dj-orb/run.sh sim <udid> <mode> [shots dir]    the same in a booted simulator
set -eu
cd "$(dirname "$0")/../.."
out=${TMPDIR:-/tmp}/bitchord-dj-orb
mkdir -p $out
renderer=AppleApp/Sources/UI/Library/DJOrbRenderer.swift
shader=AppleApp/Sources/UI/Library/DJOrb.metal

if [[ $1 == sim ]]; then
    udid=$2 mode=$3
    app=$out/DJOrb.app
    mkdir -p $app
    xcrun -sdk iphonesimulator metal $shader -o $app/default.metallib
    xcrun -sdk iphonesimulator swiftc -O -target arm64-apple-ios18.0-simulator \
        scripts/dj-orb/main.swift $renderer -o $app/DJOrb
    plutil -create xml1 $app/Info.plist
    for pair in CFBundleIdentifier=app.bitchord.djorbprobe CFBundleExecutable=DJOrb \
                CFBundlePackageType=APPL CFBundleName=DJOrb MinimumOSVersion=18.0; do
        plutil -insert ${pair%%=*} -string ${pair#*=} $app/Info.plist
    done
    plutil -insert UILaunchScreen -xml '<dict/>' $app/Info.plist
    codesign -s - -f $app
    xcrun simctl install $udid $app
    SIMCTL_CHILD_ORB_MODE=$mode xcrun simctl launch --console-pty --terminate-running-process \
        $udid app.bitchord.djorbprobe > $out/sim.log &
    launcher=$!
    if [[ -n ${4:-} ]]; then
        sleep 12
        for i in 1 2 3 4; do xcrun simctl io $udid screenshot $4/sim-$mode-$i.png >/dev/null 2>&1; sleep 1; done
    fi
    for i in {1..60}; do grep -q RESULT $out/sim.log && break; sleep 1; done
    grep RESULT $out/sim.log || { cat $out/sim.log; exit 1; }
    xcrun simctl terminate $udid app.bitchord.djorbprobe
    kill $launcher 2>/dev/null || true
    exit 0
fi

xcrun metal $shader -o $out/orb.metallib
swiftc -O scripts/dj-orb/main.swift $renderer -o $out/dj-orb
case $1 in
    bake) $out/dj-orb bake AppleApp/Assets.xcassets ;;
    frames) mkdir -p $2; $out/dj-orb frames $2 ;;
    run) $out/dj-orb $2 ;;
    *) $out/dj-orb $@ ;;
esac

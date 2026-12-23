#!/bin/bash
# SPDX-FileCopyrightText: 2021-2022 Nicola Tudino
# SPDX-FileCopyrightText: 2026 Peter Bolin
# SPDX-License-Identifier: GPL-3.0-only
# Based on SessionSaver. Modified since 2026 in this fork.

# Build as the current user, then install for all users.
# Only the last step uses sudo: a build run as root leaves files in build/
# that stop later builds.
set -euo pipefail
cd "$(dirname "$0")"

fail () { echo "$*" >&2; exit 1; }

[ "$(id -u)" -ne 0 ] || fail "Run this without sudo. It asks for your password when it installs."

local_copy="${XDG_DATA_HOME:-$HOME/.local/share}/xed/plugins/libsessionsaver.so"
[ ! -e "$local_copy" ] || fail "Move $local_copy aside first. It can hide the copy installed for all users."

# meson-logs is skipped because installing always writes a root-owned log there.
if [ -d build ] && [ -n "$(find build -path build/meson-logs -prune -o ! -user "$(id -u)" -print -quit)" ]; then
    fail "build/ holds files from another user, probably from an earlier build with sudo.
Fix it with: sudo chown -R \"\$USER\": \"$PWD/build\""
fi

[ -f build/build.ninja ] || meson setup build --prefix=/usr --buildtype=debugoptimized
meson compile -C build

if pgrep -x -u "$(id -u)" xed > /dev/null; then
    fail "Built. Save your work, close Xed and run this again to install."
fi
sudo meson install -C build --no-rebuild
echo "Installed. In Xed, turn on SessionSaver & Recovery under Edit > Preferences > Plugins."

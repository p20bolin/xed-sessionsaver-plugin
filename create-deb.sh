#!/bin/bash
# SPDX-FileCopyrightText: 2021-2022 Nicola Tudino
# SPDX-FileCopyrightText: 2026 Peter Bolin
# SPDX-License-Identifier: GPL-3.0-only
# Based on SessionSaver. Modified since 2026 in this fork.

# Build a .deb in the folder above this one. No sudo needed.
# Extra arguments go to dpkg-buildpackage: use -d where xed-dev is not a
# package, such as Ubuntu with Xed built from source.
set -euo pipefail
cd "$(dirname "$0")"

if [ "$(id -u)" -eq 0 ]; then
    echo "Run this without sudo." >&2
    exit 1
fi
dpkg-buildpackage -us -uc -b "$@"
echo "Install it with: sudo apt install $(realpath ..)/$(awk '$1 ~ /\.deb$/ {print $1; exit}' debian/files)"

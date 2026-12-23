#!/bin/bash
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
# Debian also names the debug symbol package .deb. Ubuntu names it .ddeb.
echo "Install it with: sudo apt install $(realpath ..)/$(awk '$1 ~ /\.deb$/ && $1 !~ /-dbgsym_/ {print $1; exit}' debian/files)"

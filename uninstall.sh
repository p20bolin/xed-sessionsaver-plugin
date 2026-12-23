#!/bin/bash
# SPDX-FileCopyrightText: 2021-2022 Nicola Tudino
# SPDX-FileCopyrightText: 2026 Peter Bolin
# SPDX-License-Identifier: GPL-3.0-only
# Based on SessionSaver. Modified since 2026 in this fork.

# Remove a copy installed by run.sh or "meson install". Recovered drafts stay.
set -euo pipefail
cd "$(dirname "$0")"

if [ ! -f build/meson-logs/install-log.txt ]; then
    echo "No install record in build/. Use the folder you installed from." >&2
    exit 1
fi
if pgrep -x -u "$(id -u)" xed > /dev/null; then
    echo "Save your work, turn the plugin off and close Xed first." >&2
    exit 1
fi
# Meson counts shared folders it leaves in place as failures.
sudo ninja -C build uninstall
sudo glib-compile-schemas /usr/share/glib-2.0/schemas
echo "Removed. Your recovery folder was not touched."

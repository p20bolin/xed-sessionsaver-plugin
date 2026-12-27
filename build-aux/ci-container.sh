#!/bin/sh
# SPDX-FileCopyrightText: 2026 Peter Bolin
# SPDX-License-Identifier: GPL-3.0-only
#
# Prepare a disposable Linux Mint, LMDE or Ubuntu container for CI. Run it as
# root from the checkout. It installs the packages the README and
# CONTRIBUTING.md list, then copies the checkout to a normal user's home
# folder, /home/tester/plugin.
#
# Ubuntu does not package Xed. For it, put packages built from Xed's source in
# /tmp/xed-packages first.
#
# Recovery is disabled for root, so the tests need that user. The copy matters
# too: CI mounts the checkout from the host, where recovery cannot tell which
# disk it is on. The container's own disk is covered by the ordinary rules.
set -eu

if [ ! -e /.dockerenv ] || [ "$(id -u)" -ne 0 ]; then
    echo "This changes the system it runs on. Use it only in a throwaway container." >&2
    exit 1
fi

if [ -d /tmp/xed-packages ]; then
    set -- /tmp/xed-packages/*.deb
else
    set -- xed xed-dev
fi

export DEBIAN_FRONTEND=noninteractive
# Mint's container images exclude gettext catalogs when unpacking packages.
# Override that rule for the test languages before installing Xed. GLib also
# needs the host's translation before it will translate the plugin. Include
# the directories themselves in case the image filters out entire locales.
printf '%s\n' \
    'path-include=/usr/share/locale/en' 'path-include=/usr/share/locale/en/*' \
    'path-include=/usr/share/locale/it' 'path-include=/usr/share/locale/it/*' \
    > /etc/dpkg/dpkg.cfg.d/zz-sessionsaver-locales

echo 'Acquire::Retries "3";' > /etc/apt/apt.conf.d/80-ci-retries
apt-get update -q
apt-get install -q -y --no-install-recommends \
    git build-essential meson ninja-build valac gettext pkg-config \
    libglib2.0-dev libgtk-3-dev libgtksourceview-4-dev libpeas-dev \
    libgee-0.8-dev libjson-glib-dev libxapp-dev \
    libmount-dev libgudev-1.0-dev libsodium-dev libsecret-1-dev \
    debhelper dpkg-dev fakeroot zstd \
    xvfb xauth x11-xkb-utils metacity dbus gnome-keyring gvfs-backends \
    python3-xlib python3-pil python3-dbus python3-gi python3-polib locales \
    "$@"

localedef -i it_IT -f UTF-8 it_IT.UTF-8

useradd --create-home tester
# A private home folder is what lets the checks accept the folders below it.
chmod 700 /home/tester
cp -R . /home/tester/plugin
chown -R tester: /home/tester
echo "Testing with Xed $(dpkg-query -W -f '${Version}' xed)"

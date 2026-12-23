#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2021-2022 Nicola Tudino
# SPDX-FileCopyrightText: 2026 Peter Bolin
# SPDX-License-Identifier: GPL-3.0-only
# Based on SessionSaver. Modified since 2026 in this fork.

"""Compile the installed settings schemas, unless staging for a package."""

import os
import subprocess

if not os.environ.get('DESTDIR'):
    schemadir = os.path.join(os.environ['MESON_INSTALL_PREFIX'], 'share/glib-2.0/schemas')
    print('Compiling the gsettings schemas ...')
    subprocess.check_call(['glib-compile-schemas', schemadir])

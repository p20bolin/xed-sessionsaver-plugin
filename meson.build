# SPDX-FileCopyrightText: 2021-2022 Nicola Tudino
# SPDX-FileCopyrightText: 2026 Peter Bolin
# SPDX-License-Identifier: GPL-3.0-only
# Based on SessionSaver. Modified since 2026 in this fork.

# project name and programming language
project('com.github.tudo75.xed-sessionsaver-plugin', ['vala', 'c'], version: '0.2.0')

assert('com.github.tudo75.xed-sessionsaver-plugin.gschema.xml'==meson.project_name() + '.gschema.xml', 'proj name and gschema file not the same')

i18n = import('i18n')
gnome = import('gnome')

add_global_arguments('-DGETTEXT_PACKAGE="@0@"'.format (meson.project_name()), language:'c')

prefix = get_option('prefix')
bindir = get_option('bindir')
datadir = get_option('datadir')
libdir = get_option('libdir')
includedir = get_option('includedir')
libexecdir = get_option('libexecdir')
desktopdir = join_paths(datadir, 'applications')
schema_dir = join_paths(datadir, 'glib-2.0', 'schemas')
include_dirs = include_directories('.', './missing-xed-headers')
vapidir = get_option('datadir') / 'vala' / 'vapi'

vapi_dir = meson.current_source_dir() / 'vapi'
add_project_arguments(['--vapidir', vapi_dir], language: 'vala')
add_project_arguments(['--enable-experimental'], language: 'vala')


mount_dependencies = [dependency('mount'), dependency('gudev-1.0')]
dependencies = mount_dependencies + [
	dependency('gtk+-3.0', version: '>= 3.20'),
	dependency('glib-2.0'),
	dependency('gio-2.0'),
	dependency('gio-unix-2.0'),
    dependency('gobject-2.0'),
	dependency('gee-0.8'),
	dependency('libpeas-1.0'),
	dependency('libpeas-gtk-1.0'),
    dependency('json-glib-1.0'),
	dependency('xed'),
]

pkgconfig = import('pkgconfig')

PKGCONFIG_DEPS = [
    'gtk+-3.0',
    'glib-2.0',
    'gio-2.0',
    'gio-unix-2.0',
    'gobject-2.0',
    'gee-0.8',
    'libpeas-1.0',
    'libpeas-gtk-1.0',
    'json-glib-1.0',
    'xed',
]

protection = static_library('recovery-protection', 'src/protection.c', pic: true,
    dependencies: [dependency('libsodium', version: '>=1.0.14'), dependency('libsecret-1')])

subdir('po')
subdir('src')
subdir('data')

store_tests = executable('store-tests',
    ['src/vault.vala', 'src/protection.vapi', 'tests/store.vala', 'tests/protection.vala',
     'tests/drafts.vala', 'tests/publication.vala', 'tests/mounts.vala', 'tests/network-share.vala', 'tests/vault-mount.vala', 'tests/remote.vala', 'tests/test-mounts.vala', 'tests/privacy.vala',
     'tests/layout.vala', 'src/layout.vala', 'tests/routing.vala', 'src/routing.vala', 'tests/manager.vala',
     'src/session.vala', 'src/storage.vala', 'src/exclusions.vala', 'src/source.vala', 'src/remote.vala', 'src/merge-export.vala', 'src/mounts.vala', 'src/network-share.vala', 'src/vault-mount.vala'],
    link_with: protection,
    dependencies: mount_dependencies + [dependency('gio-unix-2.0'), dependency('gee-0.8'), dependency('json-glib-1.0')],
    vala_args: ['--pkg=posix'])
# Keep the filesystem fixtures on the local GIO backend like the GUI lab.
# Desktop volume services can outlive the test and hold Meson's pipes open.
test('recovery store and decisions', store_tests, depends: test_schemas,
    env: ['G_DEBUG=fatal-warnings', 'GIO_USE_VFS=local', 'GSETTINGS_SCHEMA_DIR=' + (meson.current_build_dir() / 'data')])

meson.add_install_script('build-aux/post_install.py')

# Built explicitly for the isolated GUI lab. Never installed or packaged.
shared_module('mount-lab', sources, 'tests/test-mounts.vala',
    link_with: protection,
    dependencies: dependencies,
    vala_args: ['--abi-stability', '--pkg=posix', '--define=MOUNT_LAB'],
    include_directories: include_dirs,
    build_by_default: false,
    install: false)

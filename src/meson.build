conf = configuration_data()
conf.set('prefix', get_option('prefix'))
conf.set('libdir', get_option ('libdir'))
conf.set('PROJECT_NAME', 'com.github.tudo75.xed-sessionsaver-plugin')
conf.set('PROJECT_VERSION', meson.project_version())

pluginsdatadir = join_paths(datadir, 'xed', 'plugins')
pluginslibdir = join_paths(libdir, 'xed', 'plugins')

sources = files(
    'sessionsaver.vala',
    'session.vala',
    'layout.vala',
    'named-dialog.vala',
    'dialogs.vala',
    'storage.vala',
    'document.vala',
    'source.vala',
    'mounts.vala',
    'coordinator.vala',
)

libsessionsaver = library(
    'sessionsaver',
    sources,
    vala_header: 'sessionsaver.h',
    dependencies : dependencies,
    vala_args: [
        '--abi-stability', '--pkg=posix'
    ],
    install: true,
    include_directories: include_dirs,
    install_rpath: join_paths(prefix, libdir, 'xed'),
    install_dir: [
        pluginslibdir,
        true,
        vapidir,
    ]
)

# Group C exercises the new writer in the isolated GUI lab only. The normal
# build and both installers still use libsessionsaver until resume lands.
shared_module('sessionsaver-layout-tests', sources,
    build_by_default: false, install: false,
    dependencies: dependencies,
    vala_args: ['--abi-stability', '--pkg=posix', '--define=TEST_LAYOUTS'],
    include_directories: include_dirs)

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
    'status.vala',
    'preview.vala',
    'layout.vala',
    'routing.vala',
    'reopen.vala',
    'revert.vala',
    'named-dialog.vala',
    'dialogs.vala',
    'preview-pane.vala',
    'protection-dialog.vala',
    'storage.vala',
    'vault.vala', 'protection.vapi',
    'exclusions.vala',
    'privacy-dialog.vala',
    'document.vala',
    'source.vala', 'remote.vala',
    'merge-export.vala',
    'mounts.vala', 'network-share.vala',
    'vault-mount.vala',
    'coordinator.vala',
    'lifecycle.vala',
)

libsessionsaver = library(
    'sessionsaver',
    sources,
    vala_header: 'sessionsaver.h',
    link_with: protection,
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

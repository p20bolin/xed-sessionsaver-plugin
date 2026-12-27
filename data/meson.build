

i18n.merge_file(
    input: 'sessionsaver-plugin.desktop.in',
    output: 'sessionsaver.plugin',
    po_dir: join_paths(meson.source_root(), 'po'),
    type: 'desktop',
    # gettext 0.21 replaces the default desktop keywords when adding Description.
    args: ['--keyword=Name', '--keyword=Description', '--keyword=Comment'],
    install: true,
    install_dir: pluginslibdir,
)

install_data(
    meson.project_name() + '.gschema.xml',
    install_dir: join_paths(
        get_option('datadir'), 
        'glib-2.0', 
        'schemas'
    ),
    rename: meson.project_name() + '.gschema.xml',
)

# not install compile only for local testing
test_schemas = gnome.compile_schemas(
    build_by_default: true,
    depend_files: meson.project_name() + '.gschema.xml',
)

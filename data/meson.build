# i18n.merge_file only tracks the template on older Meson versions. A PO
# edit must also refresh the localized keys that libpeas reads before load.
po_dir = meson.source_root() / 'po'
catalogs = files('../po/LINGUAS')
foreach line : import('fs').read('../po/LINGUAS').split('\n')
    foreach language : line.split('#')[0].split()
        catalogs += files('../po/' + language + '.po')
    endforeach
endforeach

custom_target('sessionsaver-descriptor',
    input: 'sessionsaver-plugin.desktop.in',
    output: 'sessionsaver.plugin',
    depend_files: catalogs,
    # gettext 0.21 replaces the default desktop keywords when adding Description.
    command: [find_program('msgfmt'), '--desktop', '--keyword=Name',
              '--keyword=Description', '--keyword=Comment',
              '-d', po_dir, '--template', '@INPUT@', '-o', '@OUTPUT@'],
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

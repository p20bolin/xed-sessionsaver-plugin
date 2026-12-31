#!/usr/bin/python3
# SPDX-FileCopyrightText: 2026 Peter Bolin
# SPDX-License-Identifier: GPL-3.0-only
"""Check the source inventory, gettext catalogs and the built libpeas descriptor."""
import copy
import gettext
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

import polib

DOMAIN = 'com.github.tudo75.xed-sessionsaver-plugin'
ROOT = Path(__file__).resolve().parents[1]
os.chdir(ROOT)


def inventory():
    sources = set(Path('src').glob('*.vala')) | set(Path('src').glob('*.c'))
    listed = {Path(line) for line in Path('po/POTFILES').read_text().splitlines() if line and not line.startswith('#')}
    expected = sources | set(Path('data').glob('*.gschema.xml')) | {Path('data/sessionsaver-plugin.desktop.in')}
    assert listed == expected, listed ^ expected
    for source in sources:
        check_literals(source.read_text(), source)


def check_literals(text, source):
    # Check direct UI sinks even when someone regenerates both catalogs
    # after dropping a marker. Dynamic messages still need human review.
    widgets = r'new Gtk\.(?:Label|Button|CheckButton|ToggleButton|MenuItem|Dialog|FileChooserNative)(?:\.with_\w+)?'
    calls = rf'(?:{widgets}|add_button|set_label|set_title|new IOError\.\w+)\s*\('
    assignments = r'\.(?:label|title|tooltip_text|placeholder_text|secondary_text)\s*='
    indirect = r'(?:notice|confirm|ask|add_menu)\s*\([^,;]+,'
    for match in re.finditer(r'(?:' + calls + '|' + assignments + '|' + indirect + r')\s*"([^"]+)"', text):
        if re.search('[A-Za-z]', match[1]):
            raise AssertionError(f'{source} has an unmarked message: {match[1]}')


def key(entry):
    return entry.msgctxt, entry.msgid, entry.msgid_plural


def check_preference_mnemonics(catalog, language):
    # GTK cycles focus instead of activating a button when Alt keys collide.
    # Check both layouts with saved exclusions so the cleanup button is enabled.
    common = ['_Apply', '_Excluded directories, one absolute path or remote URI per line',
              'Remove Excluded _Recovery Files…']
    plaintext = ['_Private recovery directory (plaintext)', 'Encrypt Recovery (_Key Setup)…']
    encrypted = ['_Private recovery directory (encrypted)', 'Password and _Keyring…',
                 'Protected _Mounts…', 'Remote _Folders…', 'Removable _Drives…', '_Network Shares…']
    for mode in (plaintext, encrypted):
        used = {}
        for msgid in common + mode:
            entry = catalog.find(msgid)
            label = entry.msgstr if entry.translated() else msgid
            shortcut = label.split('_', 1)[1][0].casefold()
            assert shortcut not in used, (language, 'Recovery Preferences', shortcut, used[shortcut], label)
            used[shortcut] = label


def validate(template, catalog, language):
    active = {key(e): e for e in catalog if not e.obsolete}
    assert set(active) == set(template), (language, set(active) ^ set(template))
    assert catalog.metadata['Language'] == language
    assert 'charset=UTF-8' in catalog.metadata['Content-Type']
    for k, entry in active.items():
        original = template[k]
        if language in ('en', 'it'):
            assert entry.translated() and not entry.fuzzy, k
            if entry.msgid_plural:
                assert set(entry.msgstr_plural) == {0, 1}, k
        if language == 'en':
            if entry.msgid_plural:
                assert entry.msgstr_plural == {0: entry.msgid, 1: entry.msgid_plural}, k
            else:
                assert entry.msgstr == entry.msgid, k
        if 'c-format' in original.flags:
            assert 'c-format' in entry.flags, k
        for value in entry.msgstr_plural.values() or [entry.msgstr]:
            if not value:
                assert language not in ('en', 'it'), k
                continue
            assert value.strip(), k
            assert value.count('_') == entry.msgid.count('_') and not value.endswith('_'), k
            assert value.count('…') == entry.msgid.count('…'), k
            # UI strings are plain text. Any markup stays in the caller,
            # which must escape interpolated values.
            assert not re.search(r'</?[A-Za-z][^>]*>', value), k
    check_preference_mnemonics(catalog, language)


def reject_bad_examples(template, italian):
    for bad in ('missing', 'fuzzy', 'plural', 'mnemonic', 'duplicate', 'markup', 'literal'):
        catalog = copy.deepcopy(italian)
        if bad == 'missing':
            catalog.pop()
        if bad == 'fuzzy':
            catalog[0].flags.append('fuzzy')
        if bad == 'plural':
            catalog.find('%u tab').msgstr_plural[1] = ''
        if bad == 'mnemonic':
            catalog.find('_Open').msgstr = 'Apri'
        if bad == 'duplicate':
            catalog.find('Remove Excluded _Recovery Files…').msgstr = '_Rimuovi i file di recupero esclusi…'
            catalog.find('Remote _Folders…').msgstr = 'Cartelle _remote…'
        if bad == 'markup':
            catalog.find('Cancel').msgstr = '<b>Annulla'
        try:
            if bad == 'literal':
                check_literals('new Gtk.Label ("Unmarked")', 'fixture')
            validate(template, catalog, 'it')
        except AssertionError:
            continue
        raise AssertionError(f'Accepted invalid example: {bad}')


def check_install(descriptor, locale):
    with (locale / 'it/LC_MESSAGES' / (DOMAIN + '.mo')).open('rb') as stream:
        translation = gettext.GNUTranslations(stream)
    assert translation.gettext('Manage Sessions') == 'Gestisci sessioni'
    # These appear side by side after recovery. Only one discards work.
    assert translation.gettext('Restored %s.').startswith('Recuperati: ')
    assert translation.gettext('Restored %s and %s.').startswith('Recuperati: ')
    assert translation.gettext('Revert _Unsaved Files…').startswith('Scarta ')
    for count in (1, 2):
        assert translation.ngettext('Revert %d File', 'Revert %d Files', count).startswith('Scarta ')
    assert translation.pgettext('stored document', 'Damaged') == 'Danneggiato'
    assert translation.gettext('Damaged') == 'Danneggiata'
    assert 'Restore Tabs' in translation.gettext(
        'Recovery paused. Disable Restore Tabs before using SessionSaver & Recovery.')
    # The actual compiled English catalog must stop fallback to Italian.
    preferred = gettext.translation(DOMAIN, localedir=str(locale), languages=['en', 'it'])
    assert preferred.gettext('Manage Sessions') == 'Manage Sessions'
    assert preferred.pgettext('stored document', 'Damaged') == 'Damaged'
    assert preferred.ngettext('%u tab', '%u tabs', 2) == '%u tabs'
    # Check each key separately, even though Comment and Description
    # currently share one English string.
    from gi.repository import GLib
    data = GLib.KeyFile()
    data.load_from_file(str(descriptor), GLib.KeyFileFlags.KEEP_TRANSLATIONS)
    for field in ('Name', 'Comment', 'Description'):
        original = data.get_string('Plugin', field)
        assert data.get_string('Plugin', field + '[en]') == original, field
        translated = data.get_string('Plugin', field + '[it]')
        assert translated != original and translated == translation.gettext(original), field


def main():
    inventory()
    with tempfile.TemporaryDirectory() as folder:
        pot = Path(folder) / 'messages.pot'
        subprocess.run(['xgettext', '--from-code=UTF-8', '--keyword=_',
                        '--keyword=Name', '--keyword=Description', '--keyword=Comment',
                        '--keyword=C_:1c,2', '--keyword=dngettext:2,3', '--add-comments=Translators:',
                        '-f', 'po/POTFILES', '-o', pot], check=True)
        messages = polib.pofile(str(pot))
        for example in ['Manage Sessions…', 'Recovery Preferences', 'Save Session As', 'Loading…',
                        'Discard Stored Drafts?', 'Revert Unsaved Files', 'Unsaved Work', 'Unlock Recovery',
                        'Cannot encrypt recovery record.', 'Saved sessions', '%u tab', 'SessionSaver & Recovery']:
            assert messages.find(example), example
        template = {key(e): e for e in messages}
        # Exercise the maintainer target too. A regression in Meson's
        # extraction keywords must not be hidden by the independent scan.
        subprocess.run(['meson', 'compile', '-C', 'build', DOMAIN + '-pot'], check=True)
        generated = polib.pofile(str(Path('po') / (DOMAIN + '.pot')))
        assert {key(e) for e in generated} == set(template), 'Meson extracted a different message set'
        # gettext 0.21 and 0.23 disagree on desktop line numbers. Count
        # references so the shared Description and Comment still count twice.
        refs = [line for e in generated for name, line in e.occurrences
                if name == 'data/sessionsaver-plugin.desktop.in']
        assert len(refs) == 3, refs

        languages = [code for line in Path('po/LINGUAS').read_text().splitlines()
                     for code in line.partition('#')[0].split()]
        assert {'it', 'en'} <= set(languages)
        for language in languages:
            path = Path('po') / (language + '.po')
            subprocess.run(['msgfmt', '--check', '--check-format', '-o', os.devnull, path], check=True)
            catalog = polib.pofile(str(path))
            validate(template, catalog, language)
            if language == 'it':
                reject_bad_examples(template, catalog)
                catalog.find('%u tab').msgstr_plural[0] = '%s scheda'
                broken = Path(folder) / 'broken.po'
                catalog.save(str(broken))
                assert subprocess.run(['msgfmt', '--check-format', '-o', os.devnull, broken],
                                      stderr=subprocess.PIPE).returncode != 0
        print(f'Checked {len(template)} messages in {languages}')
    check_install(Path('build/data/sessionsaver.plugin'), Path('build/po'))


if __name__ == '__main__':
    if sys.argv[1:2] == ['--package']:
        check_install(Path(sys.argv[2]), Path('/usr/share/locale'))
    else:
        main()

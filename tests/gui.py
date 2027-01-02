# SPDX-FileCopyrightText: 2026 Peter Bolin
# SPDX-License-Identifier: GPL-3.0-only
"""Run the installed Xed with isolated data, settings, D-Bus and X server."""
from collections import Counter
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import resource
import signal
import shutil
import subprocess
import sys
import tempfile
import time
from urllib.parse import unquote
from uuid import uuid4

from Xlib import X, XK, display, error
from Xlib.ext import xtest
from Xlib.protocol import event

ROOT = Path(__file__).resolve().parents[1]
SCHEMA = 'com.github.tudo75.xed-sessionsaver-plugin'
lab = ROOT / 'build' / 'gui'


def launch():
    lab.mkdir(exist_ok=True)
    folder = Path(tempfile.mkdtemp(dir=lab))
    print(folder, flush=True)
    env = os.environ.copy()
    for key in ['SESSION_MANAGER', 'AT_SPI_BUS_ADDRESS', 'DBUS_SESSION_BUS_ADDRESS',
                'GSETTINGS_SCHEMA_DIR', 'GTK_MODULES', 'GNOME_KEYRING_CONTROL']:
        env.pop(key, None)
    for field in ['DATA_HOME', 'STATE_HOME', 'CONFIG_HOME', 'CACHE_HOME', 'RUNTIME_DIR']:
        path = folder / field
        path.mkdir(mode=0o700)
        env['XDG_' + field] = str(path)
    env.update(HOME=str(folder), GTK_USE_PORTAL="0", GSETTINGS_BACKEND='keyfile', NO_AT_BRIDGE='1', LANG='C.UTF-8',
               GIO_USE_VFS='local', XDG_CURRENT_DESKTOP='X-Cinnamon')
    for key in list(env):
        if key.startswith('LC_') or key == 'LANGUAGE':
            del env[key]
    if sys.argv[1:2] == ['--localization']:
        env.update(LANG='it_IT.UTF-8', LANGUAGE='it')
    probe = ROOT / 'build' / 'store-tests'
    if not probe.is_file():
        raise SystemExit('Build the plugin and store-tests before running the GUI suite.')
    if subprocess.run([str(probe), '--check-gui', str(folder)], env=env).returncode:
        raise SystemExit('Run the GUI suite from a private checkout on an eligible local disk.')
    subprocess.run([sys.executable, str(ROOT / 'build-aux/install-local.py')],
                   env=env, check=True, stdout=subprocess.DEVNULL)
    if sys.argv[1:2] in (['--mounts'], ['--vaults'], ['--removable'], ['--shares']):
        module = ROOT / 'build/libmount-lab.so'
        if not module.exists():
            raise SystemExit('Build the fixture module with meson compile -C build mount-lab')
        shutil.copyfile(module, folder / 'DATA_HOME/xed/plugins/libsessionsaver.so')
    if sys.argv[1:2] == ['--remote']:
        env.update(GIO_USE_VFS='gvfs', GVFS_DISABLE_FUSE='1', no_proxy='127.0.0.1', NO_PROXY='127.0.0.1')
    # The log says why if the display itself crashes.
    command = ['xvfb-run', '-a', '-e', 'xvfb.log', '-s', '-screen 0 1100x800x24 -nolisten tcp',
               'dbus-run-session', '--', sys.executable, str(Path(__file__).resolve()),
               'inside', *sys.argv[1:]]
    with (folder / 'bus.log').open('w') as err:
        return subprocess.call(command, env=env, cwd=folder, stderr=err)


def settings(value, key='active-plugins', schema='org.x.editor.plugins'):
    subprocess.run(['gsettings', 'set', schema, key, str(value)], check=True)


def keys(*specs):
    for spec in specs:
        send_key(spec)
        time.sleep(.13)


def send_key(spec):
    codes = [screen.keysym_to_keycode(XK.string_to_keysym(k)) for k in spec.split('+')]
    assert all(codes), spec
    for code in codes:
        xtest.fake_input(screen, X.KeyPress, code)
    for code in reversed(codes):
        xtest.fake_input(screen, X.KeyRelease, code)
    screen.sync()


def client_ids():
    prop = screen.screen().root.get_full_property(screen.intern_atom('_NET_CLIENT_LIST'),
                                                  X.AnyPropertyType)
    return [] if prop is None else prop.value


def windows():
    names = []
    for wid in client_ids():
        try:
            names.append(screen.create_resource_object('window', wid).get_wm_name() or '')
        except error.BadWindow:
            pass  # A dialog closed after the window manager listed it.
    return names


def shot(name):
    from PIL import Image
    root = screen.screen().root
    image = root.get_image(0, 0, 1100, 800, X.ZPixmap, 0xffffffff)
    Image.frombytes('RGB', (1100, 800), image.data, 'raw', 'BGRX').save(name + '.png')


def xed_clients():
    pid = screen.intern_atom('_NET_WM_PID')
    for wid in client_ids():
        window = screen.create_resource_object('window', wid)
        try:
            owner = window.get_full_property(pid, X.AnyPropertyType)
            if (owner is not None and owner.value and 'xed' in (window.get_wm_class() or ()) and
                    window.get_attributes().map_state == X.IsViewable):
                yield wid, owner.value[0], window.get_wm_name()
        except error.BadWindow:
            pass


def existing_xed():
    # X11 can recycle the same window ID immediately after a crash.
    return {(wid, pid) for wid, pid, _ in xed_clients()}


def wait_for_xed(previous):
    # A secondary CLI can hand the window to a running Xed and exit.
    # Watch the actual focused client, including a startup recovery dialog.
    root = screen.screen().root
    active = screen.intern_atom('_NET_ACTIVE_WINDOW')
    last = None
    since = time.monotonic()

    def ready():
        nonlocal last, since
        current = None
        prop = root.get_full_property(active, X.AnyPropertyType)
        if prop is not None and prop.value:
            for wid, pid, title in xed_clients():
                if wid == prop.value[0] and (wid, pid) not in previous:
                    current = wid, pid, title
                    break
        if current != last:
            last, since = current, time.monotonic()
        # Let asynchronous file loads and focus changes settle after mapping.
        return current is not None and time.monotonic() - since >= .45

    wait_for(ready, 'a new active Xed window', timeout=10)
    window_counts[last[1]] += 1


def resumable():
    # Whether a blank launch has something to resume, as in routing.vala.
    if any(subprocess.check_output(['gsettings', 'get', SCHEMA, key], text=True).strip() != 'true'
           for key in ('automatic', 'resume')):
        return False
    try:
        sessions = catalog()['sessions'].values()
    except (FileNotFoundError, ValueError):
        return False  # No store yet, or one this test cannot read.
    return any(s['type'] == 'automatic' and s['documents'] and not s.get('set_aside') and
               not s.get('tracking_stopped') for s in sessions)


def wait_for_resume():
    # A launch shows an empty window until its tabs are ready. Keys sent
    # before then belong to that window and correctly call off the resume.
    # If nothing appears, let the scenario's own checks report it.
    last = since = None
    deadline = time.monotonic() + 5
    while time.monotonic() < deadline:
        current = windows()
        if current != last:
            last, since = current, time.monotonic()
        if current != ['Unsaved Document 1'] and time.monotonic() - since >= .3:
            return
        time.sleep(.025)


def start(*files, output=None, env=None):
    previous = existing_xed()
    resuming = not files and not previous and resumable()
    stream = log if output is None else output
    proc = subprocess.Popen(['xed', *files], env=env, stdin=subprocess.DEVNULL, stdout=stream, stderr=stream)
    running.append(proc)
    wait_for_xed(previous)
    if resuming:
        wait_for_resume()
    return proc


store = Path('STATE_HOME/xed/session-recovery')


def catalog():
    return json.loads((store / 'catalog.json').read_text())


def latest():
    return max((s for s in catalog()['sessions'].values() if s['type'] == 'automatic'),
               key=lambda s: s['saved_at'])


def payload(doc, kind='draft'):
    return (store / 'objects' / doc[kind + '_object']).read_text()


def wait_for(predicate, description, timeout=5):
    deadline = time.monotonic() + timeout
    while not predicate():
        if time.monotonic() >= deadline:
            raise AssertionError(f'Timed out waiting for {description}')
        time.sleep(.025)


def holds_open(app, path):
    path = str(path.resolve())
    for fd in Path(f'/proc/{app.pid}/fd').iterdir():
        try:
            if os.readlink(fd) == path:
                return True
        except FileNotFoundError:
            pass  # Closed since the folder was listed.
    return False


def wait_for_focused_xed(count, title_matches, description):
    # A window can appear in _NET_CLIENT_LIST before it has focus.
    last = since = None

    def focused():
        nonlocal last, since
        clients = list(xed_clients())
        active = screen.screen().root.get_full_property(screen.intern_atom('_NET_ACTIVE_WINDOW'),
                                                        X.AnyPropertyType)
        current = None
        if len(clients) == count and active is not None and active.value:
            current = next((wid for wid, _, name in clients
                            if wid == active.value[0] and title_matches(name or '')), None)
        if current != last:
            last, since = current, time.monotonic()
        # Allow the focused window to paint before recording the evidence.
        return current is not None and time.monotonic() - since >= .15

    wait_for(focused, description)


def wait_for_dialog(title, count):
    wait_for_focused_xed(count, lambda name: name == title, f'focus on {title or "message dialog"}')


def save_layout(name, count=1):
    # Saving first reviews the tabs on the disk worker. Letters typed before
    # the dialog opens belong to the document and correctly call for a new
    # review.
    keys('Control_L+Alt_L+s')
    wait_for_dialog('Save Session As', count + 1)
    keys(*name, 'Return')
    wait_for(lambda: any(s['name'] == name for s in catalog()['sessions'].values()), f'saved layout {name}')


def quit_app(app, command='Control_L+q'):
    keys(command)
    assert app.wait(5) == 0
    time.sleep(.2)


# Xed 3.9.5 clears search highlighting before assigning the search bar's
# window. Check this exact diagnostic against a plugin-free control (#9).
SEARCHBAR = re.compile(
    r"\*\* \(xed:(\d+)\): CRITICAL \*\*: \d\d:\d\d:\d\d\.\d+: "
    r"xed_window_get_documents: assertion 'XED_IS_WINDOW \(window\)' failed")


def diagnostics(path):
    found = Counter()
    for line in path.read_text().splitlines():
        if 'CRITICAL' in line or 'Pango-WARNING' in line:
            match = SEARCHBAR.fullmatch(line)
            assert match, f'Unexpected diagnostic in {path}: {line}'
            found[int(match[1])] += 1
    return found


def check_events():
    found = diagnostics(Path('events.log'))
    if not found:
        return
    assert found == window_counts, f'Unexpected Xed assertions {found} for windows {window_counts}'
    settings([])
    control = Path('xed-control.log')
    with control.open('w') as output:
        app = start('--new-document', output=output)
        quit_app(app)
    assert diagnostics(control) == Counter({app.pid: 1}), 'Xed assertion absent or different without plugins'
    print(f'Confirmed Xed search bar assertion without plugins, once per window ({sum(found.values())} in events.log)',
          flush=True)


def localization():
    import gi
    gi.require_version('Peas', '1.0')
    from gi.repository import Peas
    import locale

    assert locale.setlocale(locale.LC_MESSAGES, '').startswith('it_IT')
    plugins = Path(os.environ['XDG_DATA_HOME']) / 'xed/plugins'
    engine = Peas.Engine()
    engine.add_search_path(str(plugins), str(plugins))
    info = engine.get_plugin_info('sessionsaver')
    assert info.get_name() == 'SessionSaver e recupero'
    assert info.get_description() == 'Salva le sessioni con nome e recupera le modifiche non salvate di ogni finestra'

    def observed(name):
        wait_for(lambda: f'translation-probe {name}\n' in Path('events.log').read_text(), name)

    def dismiss():
        keys('Escape')
        wait_for(lambda: len(windows()) == 1, 'back in editor')

    probe = str(ROOT / 'build/libtranslation-probe.so')
    app = start(env=dict(os.environ, GTK_MODULES=probe))
    observed('menu')
    observed('discard')
    keys('a', 'Control_L+Alt_L+p')
    wait_for_dialog('Preferenze di recupero', 2)
    observed('preferences')
    shot('italian-preferences')
    dismiss()
    keys('Control_L+Alt_L+m')
    wait_for_dialog('Gestisci sessioni', 2)
    observed('one')
    dismiss()
    keys('Control_L+n', 'b', 'Control_L+Alt_L+m')
    wait_for_dialog('Gestisci sessioni', 2)
    observed('two')
    show_preview()
    observed('preview')
    shot('italian-manager')
    dismiss()
    keys('Control_L+Alt_L+r')
    wait_for_dialog('Scarta modifiche non salvate', 2)
    observed('warning')
    shot('italian-revert')
    dismiss()
    quit_app(app)
    saved = latest()
    assert [payload(d) for d in saved['documents']] == ['a', 'b']

    # Keep a non-C locale so gettext actually consults LANGUAGE. English
    # must win even with a complete Italian catalog next in the list.
    app = start(env=dict(os.environ, GTK_MODULES=probe, LANGUAGE='en:it'))
    observed('fallback')
    keys('Control_L+Alt_L+m')
    wait_for_dialog('Manage Sessions', 2)
    dismiss()
    keys('c')
    quit_app(app)
    assert latest()['window_id'] == saved['window_id']
    assert [payload(d) for d in latest()['documents']] == ['a', 'bc']
    # An unsupported language should still use the original English UI.
    app = start(env=dict(os.environ, LANGUAGE='zz'))
    keys('Control_L+Alt_L+m')
    wait_for_dialog('Manage Sessions', 2)
    dismiss()
    quit_app(app)
    print('localization passed', flush=True)


def smoke():
    app = start()
    keys('a', 'Control_L+n', 'b')
    quit_app(app)
    first = latest()
    assert [payload(d) for d in first['documents']] == ['a', 'b']
    app = start()
    print(windows(), flush=True)
    keys('c')
    quit_app(app, 'Alt_L+F4')
    second = latest()
    assert [payload(d) for d in second['documents']] == ['a', 'bc']
    assert first['window_id'] == second['window_id']
    path = Path('example.conf')
    path.write_text('base')
    app = start(str(path))
    keys('Control_L+End','z')
    quit_app(app)
    doc = latest()['documents'][0]
    assert payload(doc, 'base') == 'base' and payload(doc) == 'basez'
    app = start()
    keys('Control_L+End','y')
    quit_app(app)
    assert payload(latest()['documents'][0]) == 'basezy'
    assert path.read_text() == 'base'
    print('smoke passed', flush=True)



def view_state():
    settings(1, 'idle-seconds', SCHEMA)
    path = Path('My notes', 'Å notes #1.txt')
    path.parent.mkdir()
    original = b'\xef\xbb\xbfbase\r\n'
    path.write_bytes(original)
    app = start(str(path))
    keys('Control_L+End', 'x', 'Control_L+n', 'a', 'Control_L+Shift_L+u', 'e', '9', 'Return',
         'Control_L+n', 'b', 'Control_L+Shift_L+u', '3', 'b', '2', 'Return')
    wait_for(lambda: any(s['type'] == 'automatic' and len(s['documents']) == 3
                         and payload(s['documents'][-1]) == 'bβ' for s in catalog()['sessions'].values()),
             'two Unicode scratchpads and a local edit')
    before = latest()
    tabs = before['documents']
    base = payload(tabs[0], 'base')
    assert base in ('base', '\ufeffbase') and not tabs[0]['uncertain']
    assert [payload(d) for d in tabs] == [base + 'x', 'aé', 'bβ']
    assert tabs[0]['bom'] and tabs[0]['newline'] == 'CRLF' and tabs[0]['implicit_newline']
    ids = [d['document_id'] for d in tabs]
    generation = catalog()['generation']
    keys('Control_L+Alt_L+Page_Up', 'Home', 'Shift_L+Right')
    time.sleep(1.4)
    assert catalog()['generation'] == generation
    keys('Control_L+Alt_L+Page_Down', 'z')
    wait_for(lambda: catalog()['generation'] > generation, 'content checkpoint')
    middle = latest()['documents'][1]
    assert (middle['cursor_offset'], middle['selection_bound']) == (1, 0)
    keys('Control_L+Alt_L+Page_Up', 'End', 'Shift_L+Left')
    quit_app(app)
    after = latest()
    assert after['active_document_id'] == ids[1]
    mid = after['documents'][1]
    assert (mid['cursor_offset'], mid['selection_bound']) == (1, 2)
    assert after['documents'][2]['previous_draft']['draft_object'] == tabs[2]['draft_object']
    app = start()
    keys('k')
    quit_app(app)
    tabs = latest()['documents']
    assert [d['document_id'] for d in tabs] == ids
    assert [payload(d) for d in tabs] == [base + 'x', 'ak', 'bβz']
    # The draft alone would also survive if its source could not be found.
    assert tabs[0]['source_uri'] == path.resolve().as_uri() and not tabs[0].get('detached')
    assert path.read_bytes() == original
    print('view_state passed', flush=True)


def revert_history():
    settings(3, 'idle-seconds', SCHEMA)
    path = Path('revert.txt')
    path.write_text('base')
    app = start(str(path))
    keys('Control_L+End', 'a')
    wait_for(lambda: any(d.get('source_uri') == path.resolve().as_uri() and d.get('modified')
                         for s in catalog()['sessions'].values() for d in s['documents']),
             'checkpoint before Revert')
    before = latest()
    old = before['documents'][0]
    assert payload(old) == 'basea'
    # Xed 3.4.3 has no shortcut for File → Revert.
    keys('Alt_L+f', 'Home', 'Down', 'Down', 'Down', 'Down', 'Return')
    wait_for(lambda: len(windows()) == 2, 'Revert confirmation')
    keys('Alt_L+r')
    wait_for(lambda: len(windows()) == 1 and not windows()[0].startswith('*'), 'successful revert')
    keys('Control_L+End', 'c')
    assert latest()['generation'] == before['generation']
    quit_app(app)
    doc = latest()['documents'][0]
    assert doc['document_id'] == old['document_id']
    assert payload(doc) == 'basec' and payload(doc, 'base') == 'base'
    assert 'previous_draft' not in doc
    assert doc.get('draft_epoch') != old.get('draft_epoch')
    # A normal recovery load must continue the new series.
    app = start()
    keys('Control_L+End', 'd')
    quit_app(app)
    resumed = latest()['documents'][0]
    assert payload(resumed) == 'basecd' and payload(resumed['previous_draft']) == 'basec'
    assert path.read_text() == 'base'
    print('revert_history passed', flush=True)


def fallback():
    settings(1, 'idle-seconds', SCHEMA)
    app = start('--new-document')
    keys('a', 'Control_L+n', 'b')
    time.sleep(1.4)
    keys('c', 'Control_L+Alt_L+Page_Up', 'd')
    quit_app(app)
    first = latest()
    doc = first['documents'][0]
    assert payload(doc) == 'ad' and payload(doc['previous_draft']) == 'a'
    (store / 'objects' / doc['draft_object']).write_text('damaged')
    app = start()
    shot('fallback')
    keys('Return')
    time.sleep(.5)
    quit_app(app)
    assert latest()['session_id'] != first['session_id']
    assert [payload(d) for d in latest()['documents']] == ['a', 'bc']
    assert catalog()['sessions'][first['session_id']] == first
    print('fallback passed', flush=True)


def maintenance():
    fresh_store('privacy-maintenance')
    app = start('--new-document')
    keys('x')
    quit_app(app)
    assert (store / 'catalog.previous.json').exists()
    draft = latest()['documents'][0]
    assert payload(draft) == 'x'

    # Simulate unpublished files left by an earlier process. Age only the
    # disposable fixtures, including any daily marker from the first launch.
    old, recent = [store / 'objects' / str(uuid4()) for _ in range(2)]
    for item in (old, recent):
        item.write_bytes(b'unpublished')
        item.chmod(0o600)
    stamp = store / 'locks/maintenance'
    past = time.time() - 8 * 86400
    for item in (old, store / 'objects' / draft['draft_object'], stamp):
        if item.exists():
            os.utime(item, (past, past))
    app = start('--new-document')
    # If the worker is still busy at startup, the coordinator defers the
    # pass by a minute. Allow that tick without restarting the scenario.
    wait_for(lambda: not old.exists(), 'automatic cleanup after restart', timeout=75)
    assert recent.is_file() and payload(draft) == 'x'
    assert stamp.read_bytes() == b'' and stamp.stat().st_mode & 0o777 == 0o600
    quit_app(app)
    print('maintenance passed', flush=True)


def recovery():
    path = Path('résumé file.conf')
    path.write_text('abc')
    before = path.stat()
    app = start(str(path))
    keys('Control_L+End', 'd')
    path.write_text('xyz')
    os.utime(path, ns=(before.st_atime_ns, before.st_mtime_ns))
    quit_app(app)
    doc = latest()['documents'][0]
    assert payload(doc, 'base') == 'abc' and payload(doc) == 'abcd'
    app = start()
    shot('conflict')
    assert len(windows()) == 1 and 'Conflict' in windows()[0], windows()
    quit_app(app)
    assert path.read_text() == 'xyz'
    assert latest()['documents'][0]['source_status'] == 'conflict'
    path.rename('away')
    app = start()
    shot('missing')
    keys('Control_L+End', 'e')
    quit_app(app)
    missing = latest()['documents'][0]
    assert missing['source_status'] == 'missing' and missing['detached']
    assert missing['origin'] == 'local' and missing['source_uri'] == path.resolve().as_uri()
    assert payload(missing) == 'abcde' and payload(missing, 'base') == 'abc'
    app = start()
    keys('Control_L+End', 'f')
    path.write_text('third')
    keys('Control_L+s')
    time.sleep(.55)
    shot('returned')
    keys('Return')
    quit_app(app)
    assert path.read_text() == 'third'
    assert payload(latest()['documents'][0]) == 'abcdef'
    print('recovery passed', flush=True)


def named():
    app = start('--new-document')
    keys('a')
    save_layout('one')
    shot('named')
    keys('b')
    save_layout('two')
    keys('Control_L+Alt_L+m')
    time.sleep(.5)
    shot('manager')
    keys('Escape')
    quit_app(app)
    history = catalog()['named_save_history']
    assert [catalog()['sessions'][e['session_id']]['name'] for e in history[-2:]] == ['one','two']
    assert latest()['window_id'] == history[-1]['window_id']
    assert payload(catalog()['sessions'][history[-2]['session_id']]['documents'][0]) == 'a'
    print('named passed', flush=True)


def layouts():
    settings(120, 'idle-seconds', SCHEMA)
    settings(300, 'max-seconds', SCHEMA)
    source = Path('project.txt').resolve()
    source.write_text('base\n')
    app = start(str(source))
    keys('End', 'x', 'Control_L+n', 'n', 'Control_L+Alt_L+s')
    wait_for(lambda: 'Save Session As' in windows(), 'layout prompt')
    shot('layout')
    before = catalog()
    keys('Escape')
    assert catalog() == before
    keys('Control_L+Alt_L+s')
    wait_for(lambda: 'Save Session As' in windows(), 'reopened layout prompt')
    keys('a', 'Alt_L+y')
    wait_for(lambda: len(catalog()['named_save_history']) == 1, 'save layout without files')
    app.kill()
    app.wait(timeout=5)
    c = catalog()
    assert c['version'] == 2 and len(c['sessions']) == 2
    named = c['sessions'][c['named_save_history'][0]['session_id']]
    working = latest()
    assert named['generation'] == c['generation'] == working['generation']
    assert working['current_session_id'] == named['session_id']
    assert source.read_text() == 'base\n'
    file, note = named['documents']
    assert file['source_uri'] == source.as_uri() and 'draft_object' not in file
    assert payload(note) == 'n'
    assert payload(working['documents'][0]) == 'basex'
    assert payload(working['documents'][0], 'base') == 'base'
    assert payload(working['documents'][1]) == 'n'
    app = start()
    keys('End', 'w')
    quit_app(app)
    resumed = latest()
    assert resumed['session_id'] == working['session_id']
    assert resumed['current_session_id'] == named['session_id']
    assert [payload(d) for d in resumed['documents']] == ['basex', 'nw']
    assert source.read_text() == 'base\n'
    assert catalog()['sessions'][named['session_id']] == named
    print('layouts passed', flush=True)


def layout_off():
    settings('false', 'automatic', SCHEMA)
    source = Path('offline.txt').resolve()
    source.write_text('file\n')
    app = start(str(source))
    keys('End', 'z', 'Control_L+n', 'u', 'Control_L+Alt_L+s')
    wait_for(lambda: 'Save Session As' in windows(), 'save with recovery disabled')
    keys('b', 'Alt_L+y')
    shot('off')
    assert 'Save Session As' in windows()
    before = catalog()
    keys('Alt_L+f')
    wait_for(lambda: len(catalog()['named_save_history']) > len(before['named_save_history']),
             'native file save and named layout')
    after = catalog()
    assert source.read_text() == 'filez\n'
    assert [s for s in before['sessions'].values() if s['type'] == 'automatic'] == [
        s for s in after['sessions'].values() if s['type'] == 'automatic']
    saved = after['sessions'][after['named_save_history'][-1]['session_id']]
    assert payload(saved['documents'][1]) == 'u'
    app.kill()
    app.wait(timeout=5)
    settings('true', 'automatic', SCHEMA)
    print('layout_off passed', flush=True)


def layout_references():
    settings(120, 'idle-seconds', SCHEMA)
    settings(300, 'max-seconds', SCHEMA)
    with tempfile.TemporaryDirectory(dir='/dev/shm') as tmp:
        # A private file on tmpfs exercises reference-only coverage without
        # plugging in a real removable disk or mounting a network share.
        path = Path(tmp) / 'reference.txt'
        path.write_text('reference-marker\n')
        app = start(str(path))
        keys('End', 'z', 'Control_L+n', 'u', 'Control_L+Alt_L+s')
        wait_for_dialog('Save Session As', 2)
        shot('references')
        keys('c', 'Alt_L+y')
        wait_for(lambda: any(s['name'] == 'c' for s in catalog()['sessions'].values()), 'named reference')
        saved = catalog()['sessions'][catalog()['named_save_history'][-1]['session_id']]
        ref, note = saved['documents']
        assert ref['source_uri'] == path.as_uri() and ref['reference_only']
        assert set(ref) == {'document_id', 'source_uri', 'reference_only'}
        assert len(latest()['documents']) == 1 and payload(note) == 'u'
        assert all(b'reference-marker' not in f.read_bytes() for f in (store / 'objects').iterdir())
        assert path.read_text() == 'reference-marker\n'
        time.sleep(.3)  # Allow the GTK continuation to finish publishing.
        keys('Control_L+Alt_L+s')
        wait_for_dialog('Save Session As', 2)
        keys('d', 'Alt_L+x')
        wait_for_dialog('Recovery Preferences', 2)
        keys('slash', 'd', 'e', 'v', 'slash', 's', 'h', 'm', 'Alt_L+a')
        wait_for_dialog('', 3)
        keys('Alt_L+t')
        wait_for_dialog('Save Session As', 2)
        shot('omitted')
        keys('Alt_L+y')
        wait_for(lambda: any(s['name'] == 'd' for s in catalog()['sessions'].values()), 'save after exclusion')
        saved = catalog()['sessions'][catalog()['named_save_history'][-1]['session_id']]
        assert saved['name'] == 'd' and len(saved['documents']) == 1
        assert 'reference.txt' not in json.dumps([saved, latest()])
        assert path.read_text() == 'reference-marker\n'
        app.kill()
        app.wait(timeout=5)
    settings([], 'exclude', SCHEMA)
    print('layout_references passed', flush=True)


def layout_empty_checkpoint():
    settings(1, 'idle-seconds', SCHEMA)
    with tempfile.TemporaryDirectory(dir='/dev/shm') as tmp:
        path = Path(tmp) / 'only-reference.txt'
        path.write_text('unchanged\n')
        app = start(str(path))
        before = len(catalog()['named_save_history'])
        keys('Control_L+Alt_L+s')
        wait_for_dialog('Save Session As', 2)
        keys('r', 'Alt_L+y')
        wait_for(lambda: len(catalog()['named_save_history']) == before + 1, 'reference-only layout')
        empty = latest()
        assert not empty['documents'] and empty['current_session_id'] == catalog()['named_save_history'][-1]['session_id']
        # An edit outside coverage triggers a timer, but the automatic record
        # is unchanged. Observe that checkpoint even though it writes nothing.
        writer = (store / 'locks/writer').resolve()
        def checking():
            return holds_open(app, writer)
        with writer.open('r') as handle:
            fcntl.flock(handle, fcntl.LOCK_EX)
            keys('End', 'x')
            wait_for(checking, 'empty checkpoint to reach the writer lock')
        wait_for(lambda: not checking(), 'empty checkpoint to finish')
        assert latest() == empty
        keys('Control_L+n', 'z')
        wait_for(lambda: latest()['documents'], 'first covered draft after empty checkpoint')
        assert latest()['session_id'] == empty['session_id']
        assert payload(latest()['documents'][0]) == 'z'
        keys('Control_L+Alt_L+s')
        wait_for_dialog('Save Session As', 2)
        keys('s', 'Alt_L+y')
        wait_for(lambda: len(catalog()['named_save_history']) == before + 2, 'second named save')
        assert latest()['current_session_id'] == catalog()['named_save_history'][-1]['session_id']
        assert path.read_text() == 'unchanged\n'
        app.kill()
        app.wait(timeout=5)
    print('layout_empty_checkpoint passed', flush=True)


def layout_timers():
    # Block an already confirmed save on the real catalog lock, long enough
    # for each timer to fire. A scheduling retry must not invalidate the save.
    for timer, name in [('idle-seconds', 'i'), ('max-seconds', 'm')]:
        settings(1 if timer == 'idle-seconds' else 120, 'idle-seconds', SCHEMA)
        settings(1 if timer == 'max-seconds' else 300, 'max-seconds', SCHEMA)
        app = start('--new-document')
        time.sleep(.6)  # Let the initial empty-window timer expire.
        before = len(catalog()['named_save_history'])
        keys('x', 'Control_L+Alt_L+s')
        wait_for_dialog('Save Session As', 2)
        writer = (store / 'locks/writer').resolve()
        with writer.open('r') as handle:
            fcntl.flock(handle, fcntl.LOCK_EX)
            keys(name, 'Return')
            wait_for(lambda: 'Save Session As' not in windows(), 'confirmed layout')
            wait_for(lambda: holds_open(app, writer), 'named save at writer lock')
            if name == 'i':
                keys('Control_L+Alt_L+s', 'Control_L+Alt_L+s')
            time.sleep(1.2)
        wait_for(lambda: len(catalog()['named_save_history']) == before + 1, timer + ' during save')
        if name == 'i':
            wait_for_dialog('Save Session As', 2)
            keys('Escape')
            wait_for_focused_xed(1, lambda title: title.startswith('*'), 'only one queued Save As')
        saved = catalog()['sessions'][catalog()['named_save_history'][-1]['session_id']]
        assert saved['name'] == name and latest()['generation'] == saved['generation']
        assert payload(saved['documents'][0]) == 'x'
        quit_app(app)
    subprocess.run(['gsettings', 'reset', SCHEMA, 'max-seconds'], check=True)
    print('layout_timers passed', flush=True)


def layout_duplicate_name():
    app = start('--new-document')
    before = len(catalog()['named_save_history'])
    keys('x', 'Control_L+Alt_L+s')
    wait_for_dialog('Save Session As', 2)
    keys('j', 'Return')
    wait_for(lambda: len(catalog()['named_save_history']) == before + 1, 'first layout')
    first = catalog()['named_save_history'][-1]['session_id']
    keys('y', 'Control_L+Alt_L+s')
    wait_for_dialog('Save Session As', 2)
    keys('j', 'Return')
    wait_for(lambda: 'Choose Another Session Name' in windows(), 'duplicate name retry')
    assert len(catalog()['named_save_history']) == before + 1
    keys('End', 'k', 'Return')
    wait_for(lambda: len(catalog()['named_save_history']) == before + 2, 'edited layout name')
    second = catalog()['named_save_history'][-1]['session_id']
    assert catalog()['sessions'][second]['name'] == 'jk'
    assert payload(catalog()['sessions'][first]['documents'][0]) == 'x'
    assert payload(catalog()['sessions'][second]['documents'][0]) == 'xy'
    quit_app(app)
    print('layout_duplicate_name passed', flush=True)


def layout_update():
    settings(120, 'idle-seconds', SCHEMA)
    settings(300, 'max-seconds', SCHEMA)
    app = start('--new-document')
    before = len(catalog()['named_save_history'])
    keys('x', 'Control_L+Alt_L+s')
    wait_for_dialog('Save Session As', 2)
    keys('p', 'Return')
    wait_for(lambda: len(catalog()['named_save_history']) > before, 'first save')
    first = latest()
    target = first['current_session_id']
    time.sleep(.3)
    keys('y', 'Control_L+Alt_L+m', 'Tab', 'space')
    wait_for(lambda: 'Update Named Session' in windows(), 'confirm current name')
    shot('update')
    keys('Alt_L+y')
    wait_for(lambda: len(catalog()['named_save_history']) == before + 2, 'confirmed update')
    updated = catalog()['sessions'][target]
    note = updated['documents'][0]
    assert payload(note) == 'xy' and payload(note['previous_draft']) == 'x'
    assert latest()['generation'] == updated['generation']
    last_checkpoint = latest()['saved_at']
    time.sleep(.3)
    keys('Escape')
    quit_app(app)
    assert latest()['current_session_id'] == target and latest()['closed_at']
    assert latest()['saved_at'] == last_checkpoint
    print('layout_update passed', flush=True)


def layout_trial():
    trial = Path('trial').resolve()
    trial.mkdir(mode=0o700)
    for suffix in ['json', 'previous.json']:
        p = trial / ('catalog.' + suffix)
        p.write_text(json.dumps(dict(version=1, sessions={}, generation=1, named_save_history=[])))
        p.chmod(0o600)
    initial = {p: p.read_bytes() for p in trial.iterdir()}
    settings(str(trial), 'directory', SCHEMA)
    app = start('--new-document')
    shot('trial-cancel')
    keys('Escape')
    quit_app(app)
    assert all(p.read_bytes() == contents for p, contents in initial.items())
    app = start('--new-document')
    keys('Shift_L+Tab', 'Return')
    wait_for(lambda: 'Recovery Preferences' in windows(), 'separate store preference')
    keys('End', '2', 'Alt_L+a')
    wait_for(lambda: len(windows()) == 3, 'confirm the fresh store')
    time.sleep(.2)
    keys('Shift_L+Tab', 'Return')
    destination = Path(str(trial) + '2') / 'catalog.json'
    wait_for(destination.exists, 'fresh version 2 trial')
    assert json.loads(destination.read_text())['version'] == 2
    assert all(p.read_bytes() == contents for p, contents in initial.items())
    keys('Return')
    quit_app(app)
    settings("''", 'directory', SCHEMA)
    print('layout_trial passed', flush=True)


def crash():
    settings(1,'idle-seconds',SCHEMA)
    app = start('--new-document')
    keys('x','y')
    time.sleep(1.5)
    saved = latest()
    app.kill()
    app.wait()
    time.sleep(.2)
    app = start()
    keys('z')
    quit_app(app)
    assert latest()['window_id'] == saved['window_id']
    assert payload(latest()['documents'][0]) == 'xyz'
    print('crash passed', flush=True)


def failure():
    settings(1,'idle-seconds',SCHEMA)
    app = start('--new-document')
    keys('a')
    time.sleep(1.5)
    before = catalog()
    (store/'objects').chmod(0o500)
    keys('r','Control_L+q')
    time.sleep(.5)
    shot('failed-write')
    assert app.poll() is None
    assert catalog() == before
    keys('Escape')
    assert app.poll() is None
    keys('Control_L+q')
    wait_for(lambda: len(windows()) >= 2, 'second write failure')
    assert catalog() == before
    (store/'objects').chmod(0o700)
    keys('Left', 'Left', 'Return')  # Retry
    assert app.wait(5) == 0
    time.sleep(.2)
    assert payload(latest()['documents'][0]) == 'ar'
    print('failure passed', flush=True)


def explicit():
    settings(1,'idle-seconds',SCHEMA)
    path = Path('first.txt')
    path.write_bytes(b'one\r\ntwo\r\n')
    app = start(str(path))
    keys('Control_L+End', 'e')
    time.sleep(1.3)
    keys('Control_L+s')
    time.sleep(.55)
    assert b'twoe' in path.read_bytes()
    saved = path.read_bytes()
    keys('Control_L+n','z','Control_L+w','Escape')
    time.sleep(1.3)
    assert payload(latest()['documents'][1]) == 'z'
    keys('Control_L+w')
    shot('discard')
    keys('Alt_L+w')
    wait_for(lambda: len(latest()['documents']) == 1, 'discarded tab left out of recovery')
    keys('Control_L+End', 'f')
    quit_app(app)
    doc = latest()['documents'][0]
    assert doc['newline'] == 'CRLF'
    assert payload(doc).endswith('twoef')
    app = start()
    keys('Control_L+s')
    time.sleep(.6)
    assert b'twoef' in path.read_bytes() and b'\r\n' in path.read_bytes()
    assert path.read_bytes() != saved
    quit_app(app)
    assert not latest()['documents'][0]['modified']
    print('explicit passed', flush=True)


def named_busy():
    settings(1, 'idle-seconds', SCHEMA)
    app = start('--new-document')
    before = len(catalog()['named_save_history'])
    writer = (store / 'locks/writer').resolve()
    # Hold the real interprocess writer lock until the idle checkpoint has
    # opened it. Confirm the name while that checkpoint is still blocked.
    with writer.open('r') as handle:
        fcntl.flock(handle, fcntl.LOCK_EX)
        keys('x', 'Control_L+Alt_L+s')
        wait_for_dialog('Save Session As', 2)
        keys('r', 'a', 'c', 'e')
        wait_for(lambda: holds_open(app, writer), 'checkpoint to reach the writer lock')
        assert 'Save Session As' in windows()
        keys('Return')
        wait_for_focused_xed(1, lambda t: t.startswith('*'), 'name dialog closed')
        # The confirmed layout is waiting for the earlier checkpoint.
        # Publication cannot start until we release the writer.
        keys('Control_L+Alt_L+s', 'Control_L+Alt_L+s')
    def saved():
        return any(s['name'] == 'race' and payload(s['documents'][0]) == 'x'
                   for s in catalog()['sessions'].values() if s['type'] == 'named')
    wait_for(saved, 'confirmed named save after a busy checkpoint')
    wait_for_dialog('Save Session As', 2)
    keys('Escape')
    wait_for_focused_xed(1, lambda t: t.startswith('*'), 'one queued review before publication')
    quit_app(app)
    history = catalog()['named_save_history']
    assert len(history) == before + 1 and history[-1]['session_id'] == latest()['current_session_id']
    print('named_busy passed', flush=True)


def multi():
    settings(5, 'idle-seconds', SCHEMA)
    app = start('--new-document')
    keys('x')
    save_layout('first')
    new = start('--new-window')
    keys('y')
    save_layout('last', 2)
    assert len(windows()) == 2
    keys('Control_L+q')
    wait_for(lambda: len(windows()) == 1, 'second window to close')
    quit_app(app,'Alt_L+F4')
    names = {s['name']:s for s in catalog()['sessions'].values() if s['type'] == 'named'}
    assert names['first']['window_id'] != names['last']['window_id']
    ids = {s['window_id']:payload(s['documents'][0]) for s in catalog()['sessions'].values()
           if s['type'] == 'automatic' and s['documents'] and s['documents'][0]['modified']}
    assert ids[names['first']['window_id']] == 'x' and ids[names['last']['window_id']] == 'y'
    print('multi passed', flush=True)


def reattach():
    path = Path('detached.txt')
    path.write_text('base')
    app = start(str(path))
    keys('Control_L+End','z')
    quit_app(app)
    path.rename('hidden')
    app = start()
    keys('Control_L+s')
    wait_for_dialog('', 2)
    keys('Escape')
    assert not path.exists()
    Path('hidden').rename(path)
    time.sleep(.8)
    shot('reattach')
    assert len(windows()) == 1 and 'Source returned' in windows()[0], windows()
    keys('Control_L+s')
    wait_for_dialog('', 2)
    keys('Left', 'Return')
    wait_for_focused_xed(1, lambda title: title.startswith('*' + path.name) and '[' not in title, 'reattached draft')
    quit_app(app)
    doc = latest()['documents'][0]
    assert not doc.get('detached') and doc['modified']
    assert payload(doc) == 'basez' and path.read_text() == 'base'
    path.unlink()
    app = start()
    keys('Control_L+s')
    wait_for_dialog('', 2)
    keys('Home', 'Left', 'Left', 'Return')
    time.sleep(.25)
    shot('recreate')
    keys('Left','Return')
    wait_for(lambda: path.exists() and path.read_text().rstrip() == 'basez', 'recreated file')
    wait_for_focused_xed(1, lambda title: title.startswith(path.name), 'saved tab')
    quit_app(app)
    assert not latest()['documents'][0]['modified']
    print('reattach passed', flush=True)


def save_as():
    path = Path('source.txt')
    path.write_text('source')
    app = start(str(path))
    keys('Control_L+End', 'x')
    quit_app(app)
    path.unlink()
    app = start()
    keys('Control_L+Shift_L+s')
    time.sleep(.55)
    keys('Escape')
    time.sleep(.2)
    quit_app(app)
    assert latest()['documents'][0]['source_status'] == 'missing'
    app = start()
    keys('Control_L+Shift_L+s')
    time.sleep(.55)
    keys('Control_L+a', 's', 'a', 'v', 'e', 'd', 'Return')
    time.sleep(.9)
    shot('save-as')
    quit_app(app)
    doc = latest()['documents'][0]
    assert doc['source_status'] == 'available' and not doc['modified']
    assert doc['source_uri'].endswith('/saved') and not path.exists()
    # An approved overwrite of another, accessible file should need just
    # Xed's usual overwrite confirmation, even with the mount guard active.
    other = Path('second')
    other.write_text('replace me')
    app = start()
    keys('Control_L+End', 'z', 'Control_L+Shift_L+s')
    time.sleep(.55)
    keys('Control_L+a', 's', 'e', 'c', 'o', 'n', 'd', 'Return')
    time.sleep(.45)
    shot('overwrite-prompt')
    keys('Return')
    time.sleep(.7)
    shot('overwrite-done')
    assert other.read_text().rstrip() == 'sourcexz'
    quit_app(app)
    print('save_as passed', flush=True)


def mount_loss():
    # Simulate a saved mount that is now absent, without touching system mounts.
    path = Path('ghost')
    path.write_text('base')
    app = start(str(path))
    keys('Control_L+End', 'x')
    quit_app(app)
    doc = latest()['documents'][0]
    assert doc['source_mount'] and doc['source_relative_path'].endswith('ghost')
    original = {k: doc[k] for k in ('source_mount', 'source_relative_path')}
    session_id = latest()['session_id']

    def change_source(values):
        data = catalog()
        data['sessions'][session_id]['documents'][0].update(values)
        write_fixture(data)

    change_source(dict(source_mount=str(Path.cwd()), source_relative_path='ghost'))
    path.unlink()
    app = start()
    keys('Control_L+End', 'y', 'Control_L+s')
    time.sleep(.3)
    shot('unavailable-save')
    keys('Escape', 'Control_L+Shift_L+s')
    time.sleep(.65)
    keys('Control_L+a', 'g', 'h', 'o', 's', 't', 'Return')
    # The location check runs on the worker. Keys sent before its notice
    # appears are lost and would leave Save As open.
    wait_for_dialog('', 3)
    shot('unavailable-save-as')
    assert not path.exists()
    keys('Return')
    wait_for_dialog('', 2)
    keys('Escape')
    quit_app(app)
    doc = latest()['documents'][0]
    assert doc['source_status'] == 'unavailable' and doc['detached']
    assert payload(doc, 'base') == 'base' and payload(doc) == 'basexy'
    assert doc['source_mount'] == str(Path.cwd()) and not path.exists()

    path.write_text('unrelated')
    app = start()
    keys('Control_L+End', 'z')
    quit_app(app)
    doc = latest()['documents'][0]
    assert doc['source_status'] == 'unavailable' and payload(doc) == 'basexyz'
    assert path.read_text() == 'unrelated'

    # Returning to the correct mount must still compare against the first base.
    change_source(original)
    app = start()
    assert len(windows()) == 1 and 'Conflict' in windows()[0]
    quit_app(app)
    doc = latest()['documents'][0]
    assert doc['source_status'] == 'conflict' and payload(doc, 'base') == 'base'
    assert path.read_text() == 'unrelated'
    print('mount_loss passed', flush=True)


def toggle():
    settings(1, 'idle-seconds', SCHEMA)
    app = start('--new-document')
    keys('b')
    time.sleep(1.4)
    initial = latest()
    settings(['sort'])
    time.sleep(.65)
    settings(['sessionsaver'])
    time.sleep(.85)
    keys('c')
    quit_app(app,'Alt_L+F4')
    assert payload(latest()['documents'][0]) == 'bc'
    assert initial['window_id'] == latest()['window_id']
    print('toggle passed', flush=True)


def exclude():
    private = Path('private')
    private.mkdir()
    path = private / 'plain.txt'
    path.write_text('private text')
    settings([str(private.resolve())], 'exclude', SCHEMA)
    app = start(str(path))
    keys('Control_L+End', 'z', 'Control_L+q')
    time.sleep(.4)
    shot('excluded')
    assert app.poll() is None
    keys('Escape','Control_L+n','x')
    time.sleep(1.6)
    assert all(b'private text' not in f.read_bytes() for f in (store/'objects').iterdir())
    assert str(private.resolve()) not in (store/'catalog.json').read_text()
    app.kill()
    app.wait()
    time.sleep(.25)
    print('exclude passed', flush=True)


def select_first(kind=1, index=0):
    settings(kind, 'filter', SCHEMA)
    settings('false', 'group', SCHEMA)
    keys('Control_L+Alt_L+m')
    wait_for(lambda: 'Manage Sessions' in windows(), 'session manager')
    for _ in range(6):
        keys('Tab')
    keys('Home', *(['Down'] * index))
    shot('selected')


def open_first(kind=1, index=0):
    select_first(kind, index)
    keys('Return')
    wait_for(lambda: 'Manage Sessions' not in windows(), 'manager selection')


def manager():
    app = start('--new-document')
    keys('m','Control_L+Alt_L+s')
    wait_for(lambda: 'Save Session As' in windows(), 'manager test name dialog')
    before = len(catalog()['named_save_history'])
    keys('a', 'Return')
    wait_for(lambda: len(catalog()['named_save_history']) == before + 1, 'manager test named save')
    first = latest()
    keys('n')
    open_first()
    # Reopening the current name stays in its live owner, even with edits.
    assert len(windows()) == 1
    quit_app(app)
    assert payload(latest()['documents'][0]) == 'mn'
    stored = catalog()
    app = start('--new-document')
    open_first()
    wait_for(lambda: 'Unsaved Work' in windows(), 'offer to resume')
    shot('pending')
    keys('Escape')
    assert catalog() == stored
    open_first()
    wait_for(lambda: 'Unsaved Work' in windows(), 'repeat after cancel')
    keys('Alt_L+r')
    wait_for(lambda: latest()['closed_at'] is None, 'committed resume')
    # The commit precedes the tabs. Typing in between would correctly keep
    # this window and open the draft in another one.
    wait_for(lambda: len(windows()) == 1 and windows()[0].startswith('*'), 'resumed draft in this window')
    assert latest()['saved_at'] == stored['sessions'][first['session_id']]['saved_at']
    keys('End', 'z')
    quit_app(app)
    opened = latest()
    assert payload(opened['documents'][0]) == 'mnz'
    assert opened['window_id'] == first['window_id'] and opened['session_id'] == first['session_id']
    assert opened['current_session_id'] == stored['named_save_history'][-1]['session_id']
    assert catalog()['named_save_history'] == stored['named_save_history']
    settings(0, 'filter', SCHEMA)
    settings('true', 'group', SCHEMA)
    print('manager passed', flush=True)


def fresh_store(folder, imports=None):
    global store
    store = Path(folder).resolve()
    settings(str(store), 'directory', SCHEMA)
    settings(imports or [], 'sessions', SCHEMA)
    settings(120, 'idle-seconds', SCHEMA)
    settings('false', 'group', SCHEMA)
    settings(1, 'filter', SCHEMA)


def open_while_typing():
    path = Path('request.txt').resolve()
    path.write_text('requested\n')
    for initial in ['m', '']:
        fresh_store('typing-' + initial, [['Q', path.as_uri()]])
        app = start('--new-document')
        if initial:
            keys(initial)
        caller = existing_xed()
        select_first()
        with (store / 'locks/writer').open('r') as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            keys('Return')
            wait_for(lambda: 'Manage Sessions' not in windows(), 'Open requested')
            keys('x')
            assert len(windows()) == 1 and windows()[0].startswith('*')
        wait_for_xed(caller)
        wait_for(lambda: len(windows()) == 2 and any(path.name in w for w in windows()),
                 'requested session in new window')
        keys('Control_L+q')
        wait_for(lambda: len(windows()) == 1, 'return to edited caller')
        quit_app(app)
        assert payload(latest()['documents'][0]) == initial + 'x'
    print('open_while_typing passed', flush=True)


def partial_resume():
    local = Path('visible.txt').resolve()
    private = Path('private/secret.txt').resolve()
    private.parent.mkdir(exist_ok=True)
    for path in [local, private]:
        path.write_text('base\n')
    for reason in ['excluded', 'damaged']:
        fresh_store('partial-' + reason, [['Seed', local.as_uri(), private.as_uri()]])
        app = start('--new-document')
        open_first()
        wait_for(lambda: len(windows()) == 1 and local.name in windows()[0], 'seed layout')
        keys('Control_L+n', 'd', 'Control_L+Alt_L+s')
        wait_for(lambda: 'Save Session As' in windows(), 'new layout')
        keys('p', 'Return')
        wait_for(lambda: catalog()['named_save_history'], 'project saved')
        keys('1')
        if reason == 'damaged':
            keys('Control_L+n', 'b', 'Control_L+Alt_L+Page_Up')
        quit_app(app)
        old = latest()
        history = catalog()['named_save_history']
        assert old['opened_from'] and old['opened_from'] != old['current_session_id']
        assert payload(old['documents'][2]) == 'd1'
        if reason == 'excluded':
            settings([str(private.parent)], 'exclude', SCHEMA)
        else:
            (store / 'objects' / old['documents'][3]['draft_object']).write_text('broken')

        for i, key in enumerate(['z', 'q']):
            app = start('--new-document')
            open_first()
            wait_for(lambda: 'Unsaved Work' in windows(), 'pending project')
            keys('Alt_L+r')
            if i == 0 and reason == 'damaged':
                wait_for(lambda: len(windows()) == 2 and 'Unsaved Work' not in windows(),
                         'damaged sibling notice')
                keys('Return')
            wait_for(lambda: len(windows()) == 1 and windows()[0].startswith('*'),
                     'active recovered scratchpad')
            keys('End', key)
            quit_app(app)
            resumed = latest()
            assert resumed['current_session_id'] == old['current_session_id']
            assert resumed['opened_from'] == old['opened_from']
            assert len(resumed['documents']) == (2 if reason == 'excluded' else 3)
            assert payload(resumed['documents'][-1]) == ('d1z' if i == 0 else 'd1zq')
            assert catalog()['named_save_history'] == history
            original = catalog()['sessions'][old['session_id']]
            assert original['set_aside'] and original['documents'] == old['documents']
            assert payload(original['documents'][2]) == 'd1'
            if i == 0:
                copy_id = resumed['window_id']
                assert copy_id != old['window_id']
            else:
                assert resumed['window_id'] == copy_id
        settings([], 'exclude', SCHEMA)
    print('partial_resume passed', flush=True)


def restore_timers():
    # Both exit paths leave the invoking window's revision unchanged.
    # Expire each timer inside the nested GTK loop of the resume offer.
    for timer, answer in [('idle-seconds', 'Escape'), ('max-seconds', 'Alt_L+r')]:
        fresh_store('resume-' + timer)
        settings(300, 'max-seconds', SCHEMA)
        app = start('--new-document')
        keys('a')
        save_layout('p')
        keys('b')
        quit_app(app)
        pending = latest()
        assert payload(pending['documents'][0]) == 'ab'

        def caller_saved():
            return any(s['type'] == 'automatic' and s['window_id'] != pending['window_id']
                       and s['documents'] and payload(s['documents'][0]) == 'x'
                       for s in catalog()['sessions'].values())

        settings(4, timer, SCHEMA)
        app = start('--new-document')
        caller = existing_xed()
        keys('x')
        open_first()
        wait_for(lambda: 'Unsaved Work' in windows(), 'resume offer over pending edits')
        time.sleep(4.2)
        assert 'Unsaved Work' in windows() and not caller_saved()
        keys(answer)
        if answer == 'Escape':
            wait_for(lambda: len(windows()) == 1, 'offer canceled')
            assert catalog()['sessions'][pending['session_id']] == pending
        else:
            wait_for_xed(caller)
            assert len(windows()) == 2
            assert catalog()['sessions'][pending['session_id']]['closed_at'] is None
        # No further input or orderly quit may be needed for the original
        # window's work to reach disk.
        wait_for(caller_saved, timer + ' after resume offer')
        app.kill()
        app.wait(timeout=5)
        wait_for(lambda: not existing_xed(), 'caller process exit')
        assert caller_saved()
    subprocess.run(['gsettings', 'reset', SCHEMA, 'max-seconds'], check=True)
    print('restore_timers passed', flush=True)


def large_save():
    fresh_store('large-save-store')
    settings(1, 'idle-seconds', SCHEMA)
    local = Path('covered-small.txt')
    local.write_text('base\n')
    large = Path('outside-large.txt')
    data = (b'a' * 127 + b'\n') * (11 * 1024 * 8)
    large.write_bytes(data)
    app = start(str(local), str(large))
    # A first idle checkpoint means both loads and coverage probes are done.
    wait_for(lambda: (store / 'catalog.json').exists() and catalog()['sessions'],
             'initial coverage checks', timeout=60)
    keys('End', 'x', 'Control_L+Alt_L+Page_Down')
    wait_for(lambda: large.name in windows()[0], 'large tab selected', timeout=30)
    keys('Home', 'y')
    wait_for(lambda: windows()[0].startswith('*'), 'large edit', timeout=30)
    wait_for(lambda: latest()['documents'][0].get('modified'), 'covered edit', timeout=60)
    keys('Control_L+q')
    wait_for(lambda: len(windows()) == 2, 'mixed confirm', timeout=45)
    assert latest()['closed_at'] is None and payload(latest()['documents'][0]) == 'basex'
    keys('Alt_L+s')
    wait_for(lambda: large.stat().st_size == len(data) + 1, 'large source saved', timeout=60)
    # Slow disks can outlast the normal 2.5 s close grace period. The
    # completed check must still close the window without a second Ctrl+Q.
    assert app.wait(timeout=60) == 0
    assert latest()['closed_at'] and len(latest()['documents']) == 1
    assert payload(latest()['documents'][0]) == 'basex'
    assert local.read_text() == 'base\n' and large.read_bytes() == b'y' + data
    print('large_save passed', flush=True)


def mixed_close():
    private = Path('excluded-mixed').resolve()
    private.mkdir()
    secret = private / 'outside.txt'
    local = Path('covered.txt')
    for save in [False, True]:
        fresh_store('mixed-' + str(save))
        settings([str(private)], 'exclude', SCHEMA)
        secret.write_text('private\n')
        local.write_text('base\n')
        app = start(str(local), str(secret))
        keys('End', 'x', 'Control_L+Alt_L+Page_Down', 'End', 'y', 'Control_L+n', 'd')
        keys('Control_L+q')
        wait_for(lambda: len(windows()) == 2, 'only uncovered documents listed')
        shot('mixed')
        secured = latest()
        assert secured['closed_at'] is None
        assert [payload(d) for d in secured['documents']] == ['basex', 'd']
        assert str(private) not in json.dumps(catalog())
        assert all('private' not in p.read_text() for p in (store / 'objects').iterdir())
        keys('Escape')
        wait_for(lambda: len(windows()) == 1, 'mixed close canceled')
        keys('z', 'Alt_L+F4')
        wait_for(lambda: len(windows()) == 2, 'second close after cancel')
        ready = latest()
        assert payload(ready['documents'][1]) == 'dz' and ready['closed_at'] is None
        keys('Alt_L+s' if save else 'Alt_L+w')
        assert app.wait(timeout=8) == 0
        closed = latest()
        assert closed['closed_at'] and closed['window_id'] == secured['window_id']
        if not save:
            assert closed['saved_at'] == ready['saved_at']
        assert local.read_text() == 'base\n'
        assert secret.read_text() == ('privatey\n' if save else 'private\n')
        app = start()
        assert len(windows()) == 1 and windows()[0].startswith('*')
        assert latest()['closed_at'] is None
        keys('End', 'q')
        quit_app(app)
        assert [payload(d) for d in latest()['documents']] == ['basex', 'dzq']
    settings([], 'exclude', SCHEMA)
    print('mixed_close passed', flush=True)


def stopped_changes():
    for action in ['rename', 'delete', 'claim']:
        fresh_store('paused-' + action)
        app = start('--new-document')
        keys('a', 'Control_L+Alt_L+s')
        wait_for_dialog('Save Session As', 2)
        keys('p', 'Return')
        wait_for(lambda: catalog()['named_save_history'], 'name before stopping')
        keys('b')
        settings('false', 'automatic', SCHEMA)
        wait_for(lambda: latest()['tracking_stopped'], 'stopped before ' + action)
        old = latest()
        history = catalog()['named_save_history']
        assert old['current_session_id'] == history[-1]['session_id']
        assert payload(old['documents'][0]) == 'ab'
        sid = old['session_id']
        wid = old['window_id']
        with (store / 'locks' / wid).open() as lock:
            def released():
                try:
                    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                except BlockingIOError:
                    return False
                return True

            wait_for(released, 'stopped lease released')
            if action != 'claim':
                fcntl.flock(lock, fcntl.LOCK_UN)
                select_first(2)
                # Open and Open in New Window are disabled for this row.
                keys('Return')
                assert 'Manage Sessions' in windows() and len(windows()) == 2
                if action == 'rename':
                    keys('Alt_L+r')
                    wait_for(lambda: 'Rename' in windows(), 'rename stopped row')
                    keys('Control_L+a', 'r', 'Return')
                    wait_for(lambda: latest()['name'] == 'r', 'renamed stopped row')
                else:
                    keys('Alt_L+d')
                    wait_for(lambda: len(windows()) == 3, 'confirm deletion')
                    keys('Left', 'Return')
                    wait_for(lambda: sid not in catalog()['sessions'], 'deleted stopped row')
                keys('Escape')
                wait_for(lambda: len(windows()) == 1, 'return to live editor')
            keys('c')
            settings('true', 'automatic', SCHEMA)
            wait_for(lambda: any(s['type'] == 'automatic' and not s['tracking_stopped']
                                 and s['documents'] and payload(s['documents'][0]) == 'abc'
                                 for s in catalog()['sessions'].values()), 'live checkpoint after ' + action)
            live = latest()
            assert live['current_session_id'] == old['current_session_id']
            assert (live['window_id'] == wid) == (action != 'claim')
            assert (live['session_id'] == sid) == (action == 'rename')
            keys('d')
            quit_app(app)
            closed = latest()
            assert closed['closed_at'] and closed['session_id'] == live['session_id']
            assert payload(closed['documents'][0]) == 'abcd'
            assert catalog()['named_save_history'] == history
            if action == 'rename':
                assert closed['name'] == 'r'
            elif action == 'delete':
                assert sid not in catalog()['sessions']
            else:
                assert catalog()['sessions'][sid] == old
                assert payload(old['documents'][0]) == 'ab'
    print('stopped_changes passed', flush=True)


def stopped():
    for plugin in [False, True]:
        fresh_store('stop-' + str(plugin))
        path = Path('native.txt')
        path.write_text('text\n')
        app = start(str(path))
        keys('End', 'a', 'Control_L+Alt_L+s')
        wait_for(lambda: 'Save Session As' in windows(), 'name tracking test')
        keys('p', 'Alt_L+y')
        wait_for(lambda: catalog()['named_save_history'], 'name committed')
        old = latest()
        keys('b')

        def tracking(on):
            if plugin:
                settings(['sessionsaver'] if on else ['sort'])
            else:
                settings('true' if on else 'false', 'automatic', SCHEMA)

        tracking(False)
        wait_for(lambda: latest()['tracking_stopped'], 'stop flag')
        paused = latest()
        assert paused['closed_at'] is None and payload(paused['documents'][0]) == 'textab'
        # The catalog is published by the worker before GTK releases the lease.
        def released():
            with (store / 'locks' / old['window_id']).open() as lock:
                try:
                    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                except BlockingIOError:
                    return False
                return True

        wait_for(released, 'lease released after durable stop')
        keys('Control_L+s')
        wait_for(lambda: path.read_text().rstrip() == 'textab', 'native save')
        tracking(True)
        wait_for(lambda: not latest()['tracking_stopped'], 'reconciled working set')
        resumed = latest()
        assert resumed['window_id'] == old['window_id'] and not resumed['documents'][0]['modified']
        keys('x')
        tracking(False)
        wait_for(lambda: latest()['tracking_stopped'], 'second stop')
        saved = latest()
        assert payload(saved['documents'][0]) == 'textabx'
        keys('Control_L+q')
        wait_for(lambda: len(windows()) == 2, 'ordinary native close prompt')
        keys('Alt_L+w')
        assert app.wait(6) == 0
        tracking(True)
        app = start()
        assert len(windows()) == 1 and not windows()[0].startswith('*')
        assert latest() == saved
        open_first()
        # The title can carry the marker for a moment while the text loads.
        wait_for(lambda: len(windows()) == 1 and windows()[0].startswith(path.name), 'no offer after native discard')
        quit_app(app)
        assert catalog()['sessions'][saved['session_id']] == saved
    print('stopped passed', flush=True)


def terminate():
    def send_term(app):
        begin = time.monotonic()
        app.terminate()
        assert app.wait(timeout=4) == -signal.SIGTERM
        elapsed = time.monotonic() - begin
        print(f'SIGTERM exit {elapsed:.3f}s', flush=True)
        assert elapsed < 3
        wait_for(lambda: not existing_xed(), 'Xed terminated')

    fresh_store('term-store')
    app = start('--new-document')
    keys('a')
    start('--new-window')
    keys('b')
    send_term(app)
    sets = list(catalog()['sessions'].values())
    assert len(sets) == 2 and all(s['closed_at'] is None for s in sets)
    assert sorted(payload(s['documents'][0]) for s in sets) == ['a', 'b']

    fresh_store('term-busy')
    settings(1, 'idle-seconds', SCHEMA)
    app = start('--new-document')
    keys('x')
    wait_for(lambda: catalog()['sessions'], 'first durable text')
    before = latest()
    send_term(app)
    assert latest() == before
    app = start()
    with (store / 'locks/writer').open() as lock:  # take the baseline after resume
        fcntl.flock(lock, fcntl.LOCK_EX)
        before = latest()
        assert before['closed_at'] is None and payload(before['documents'][0]) == 'x'
        keys('End', 'y')
        time.sleep(1.2)
        keys('z')
        send_term(app)
    assert latest() == before
    app = start()
    keys('End', 's')
    send_term(app)
    assert latest()['closed_at'] is None and payload(latest()['documents'][0]) == 'xs'
    print('terminate passed', flush=True)


def desktop_end(desktop=''):
    fresh_store(f'desktop{desktop}-store')
    events = Path(f'session{desktop}.log')
    with events.open('w') as output:
        manager = subprocess.Popen([sys.executable, str(ROOT / 'tests/session-service.py'), *filter(None, [desktop])],
                                   stdin=subprocess.PIPE, stdout=output, stderr=output, text=True)
    running.append(manager)

    def send(name):
        manager.stdin.write(name + '\n')
        manager.stdin.flush()
        wait_for(lambda: name in events.read_text().splitlines(), name + ' delivered')

    def response(count):
        wait_for(lambda: events.read_text().count('response True') == count, 'end session response')

    wait_for(lambda: 'ready' in events.read_text(), 'private desktop service')
    path = Path(f'logout{desktop}.txt')
    path.write_text('base\n')
    app = start(str(path))
    wait_for(lambda: 'registered xed-sessionsaver' in events.read_text(), 'session client registration')
    if desktop == 'xfce':
        # Xfce must tell two Xed processes apart, and must not save a command
        # line with document paths to start again at the next login.
        assert f'registered xed-sessionsaver -{app.pid}\n' in events.read_text()
        wait_for(lambda: 'property RestartStyleHint Byte 3' in events.read_text(), 'restart opt-out')
    keys('End', 'x')
    start('--new-window')
    keys('a')
    send('query')
    response(1)
    assert events.read_text().count(' 1 There are unsaved documents') == 2
    assert 'uninhibit' not in events.read_text()
    sets = catalog()['sessions']
    assert len(sets) == 2 and all(s['closed_at'] is None for s in sets.values())
    assert sorted(payload(s['documents'][0]) for s in sets.values()) == ['a', 'basex']
    send('cancel')
    assert app.poll() is None and len(windows()) == 2 and all(w.startswith('*') for w in windows())
    for s in sets.values():
        with (store / 'locks' / s['window_id']).open() as lock:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                continue
            raise AssertionError('Canceled logout released a live lease')
    assert 'uninhibit' not in events.read_text()
    keys('b')
    send('end')
    response(2)
    after = catalog()['sessions']
    assert set(sets) == set(after) and all(s['closed_at'] is None for s in after.values())
    assert sorted(payload(s['documents'][0]) for s in after.values()) == ['ab', 'basex']
    assert path.read_text() == 'base\n'
    if desktop == 'xfce':
        assert app.wait(timeout=5) == 0
        assert catalog()['sessions'] == after
        assert path.read_text() == 'base\n'
    else:
        app.kill()
        app.wait(timeout=5)
    manager.stdin.close()
    assert manager.wait(timeout=5) == 0
    wait_for(lambda: not existing_xed(), 'desktop client exit')
    app = start()
    keys('End', 'z')
    quit_app(app)
    assert payload(latest()['documents'][0]) == 'abz'
    print(f'desktop_end {desktop}'.strip() + ' passed', flush=True)


def desktop_end_xfce():
    desktop_end('xfce')


def close_button():
    fresh_store('button-store')
    app = start('--new-document')
    keys('x')
    previous = existing_xed()
    start('--new-window')
    keys('y')
    wid = next(w for w, pid, _ in xed_clients() if (w, pid) not in previous)
    client = screen.create_resource_object('window', wid)
    top = client.get_full_property(screen.intern_atom('_NET_FRAME_EXTENTS'), X.AnyPropertyType).value[2]
    assert top > 8
    root = screen.screen().root
    pos = root.translate_coords(client, client.get_geometry().width - 16, -int(top / 2))
    xtest.fake_input(screen, X.MotionNotify, x=pos.x, y=pos.y)
    xtest.fake_input(screen, X.ButtonPress, 1)
    xtest.fake_input(screen, X.ButtonRelease, 1)
    screen.sync()
    wait_for(lambda: existing_xed() == previous, 'Metacity title-bar close button')
    second = latest()
    assert second['closed_at'] and payload(second['documents'][0]) == 'y'
    quit_app(app, 'Alt_L+F4')
    first = latest()
    assert first['closed_at'] and payload(first['documents'][0]) == 'x'
    assert first['window_id'] != second['window_id']
    app = start()
    assert latest()['closed_at'] is None and latest()['window_id'] == first['window_id']
    quit_app(app)
    waiting = catalog()['sessions'][second['session_id']]
    assert latest()['closed_at'] and waiting['generation'] > second['generation']
    assert waiting == dict(second, announced=True, generation=waiting['generation'])
    print('close_button passed', flush=True)


def close_all():
    fresh_store('close-all-store')
    app = start('--new-document')
    keys('x', 'Control_L+n', 'y')
    save_layout('p')
    working = latest()
    layout = catalog()['sessions'][working['current_session_id']]
    keys('Control_L+Shift_L+w')
    wait_for(lambda: len(windows()) == 2, 'native Close All confirmation')
    keys('Escape')
    wait_for(lambda: len(windows()) == 1, 'Close All canceled')
    assert latest() == working
    keys('Control_L+Shift_L+w', 'Alt_L+w')
    wait_for(lambda: len(windows()) == 1 and not windows()[0].startswith('*'), 'explicit discard')
    wait_for(lambda: not catalog()['sessions'].get(working['session_id'], {}).get('documents'),
             'automatic entries removed')
    quit_app(app)
    assert working['session_id'] not in catalog()['sessions']
    assert catalog()['sessions'][layout['session_id']] == layout
    print('close_all passed', flush=True)


def late_clipboard():
    # Deliver Xed's outstanding TARGETS replies only after destroying one
    # window. Its clipboard callback still owns a reference to that window.
    fresh_store('clipboard-store')
    app = start('--new-document')
    keys('a')
    start('--new-window')
    keys('b', 'Control_L+n', 'c')
    owner = screen.screen().root.create_window(0, 0, 1, 1, 0, X.CopyFromParent)
    owner.set_selection_owner(screen.intern_atom('CLIPBOARD'), X.CurrentTime)
    screen.sync()
    keys('Control_L+Alt_L+Page_Up', 'Control_L+q')
    wait_for(lambda: len(windows()) == 1, 'second window destruction')
    requests = []
    while screen.pending_events():
        req = screen.next_event()
        if req.type == X.SelectionRequest and req.target == screen.intern_atom('TARGETS'):
            requests.append(req)
    assert len(requests) >= 2
    for req in requests:
        req.requestor.send_event(event.SelectionNotify(time=req.time, requestor=req.requestor,
                                                       selection=req.selection, target=req.target,
                                                       property=X.NONE))
    screen.sync()
    owner.destroy()
    screen.sync()
    keys('x')
    quit_app(app)
    assert payload(latest()['documents'][0]) == 'ax'
    print('late_clipboard passed', flush=True)


def stop_failure():
    fresh_store('stop-failure-store')
    settings(1, 'idle-seconds', SCHEMA)
    app = start('--new-document')
    keys('a')
    wait_for(lambda: catalog()['sessions'], 'saved draft before disabling')
    old = latest()
    (store / 'objects').chmod(0o500)
    keys('b')
    settings('false', 'automatic', SCHEMA)
    wait_for(lambda: len(windows()) == 2, 'visible failure stopping tracking')
    paused = latest()
    assert paused['tracking_stopped'] and paused['saved_at'] == old['saved_at']
    assert payload(paused['documents'][0]) == 'a'
    (store / 'objects').chmod(0o700)
    keys('Return')
    settings('true', 'automatic', SCHEMA)
    wait_for(lambda: not latest()['tracking_stopped'], 'recovery after failed stop')
    assert payload(latest()['documents'][0]) == 'ab'
    quit_app(app)
    print('stop_failure passed', flush=True)


def write_failure():
    fresh_store('write-failure-store')
    path = Path('save-normally.txt')
    path.write_text('base\n')
    app = start(str(path))
    keys('End', 's', 'Control_L+n', 'd')
    (store / 'objects').chmod(0o500)
    keys('Control_L+q')
    wait_for(lambda: len(windows()) == 2, 'failed final checkpoint')
    keys('Left', 'Return', 'Alt_L+s')
    wait_for(lambda: path.read_text().rstrip() == 'bases', 'save selected file normally')
    wait_for(lambda: len(windows()) == 2, 'separate decision for the scratchpad')
    keys('Escape')
    wait_for(lambda: len(windows()) == 1, 'declined second save')
    assert app.poll() is None and not catalog()['sessions']
    (store / 'objects').chmod(0o700)
    quit_app(app)
    assert latest()['closed_at'] and payload(latest()['documents'][1]) == 'd'
    print('write_failure passed', flush=True)


def background_load():
    fresh_store('background-store')
    small = Path('small.txt')
    small.write_text('active\n')
    large = Path('background.txt')
    # A large unvisited tab keeps GTK busy after the first view maps.
    # Send the shortcut once. Repeating it could hide a lost first request.
    large.write_bytes(b'x' * (11 * 1024 * 1024))
    app = start(str(small), str(large))
    assert small.name in windows()[0]
    send_key('Control_L+Alt_L+m')
    wait_for(lambda: 'Manage Sessions' in windows(), 'menu shortcut during background load')
    shot('early-manager')
    # No edits to persist. Avoid waiting for the large tab to finish loading.
    app.kill()
    app.wait(timeout=5)
    wait_for(lambda: not existing_xed(), 'background load process exit')
    print('background_load passed', flush=True)


def scratchpad():
    fresh_store('scratchpad-store')
    settings(2, 'retain', SCHEMA)
    app = start('--new-document')
    keys('a')
    save_layout('p')
    quit_app(app)
    for _ in range(3):
        app = start('--new-document')
        open_first()
        wait_for(lambda: 'Unsaved Work' in windows() or windows()[0].startswith('*'),
                 'scratchpad loaded')
        assert 'Unsaved Work' not in windows(), windows()
        quit_app(app)
        sets = [s for s in catalog()['sessions'].values() if s['type'] == 'automatic']
        assert 0 < len(sets) <= 2 and all(not s['set_aside'] for s in sets)
        assert all(payload(s['documents'][0]) == 'a' for s in sets)
    settings(20, 'retain', SCHEMA)
    app = start('--new-document')
    open_first()
    wait_for(lambda: windows()[0].startswith('*'), 'scratchpad ready for edits')
    keys('End', 'b')
    quit_app(app)
    app = start('--new-document')
    open_first()
    wait_for(lambda: 'Unsaved Work' in windows(), 'scratchpad changed after save')
    shot('one-tab')
    keys('Alt_L+r')
    wait_for(lambda: windows()[0].startswith('*'), 'resume changed scratchpad')
    quit_app(app)
    assert payload(latest()['documents'][0]) == 'ab'
    print('scratchpad passed', flush=True)


def last_close():
    fresh_store('last-close-store')
    path = Path('older.txt')
    path.write_text('base\n')
    app = start(str(path))
    keys('End', 'x', 'Control_L+Alt_L+s')
    wait_for(lambda: 'Save Session As' in windows(), 'edited project')
    keys('p', 'Alt_L+y')
    wait_for(lambda: catalog()['named_save_history'], 'project saved')
    quit_app(app)
    old = latest()
    other = Path('newer.txt')
    other.write_text('other\n')
    app = start(str(other))
    quit_app(app)
    newer = latest()
    app = start('--new-document')
    open_first()
    wait_for(lambda: 'Unsaved Work' in windows(), 'older work')
    keys('Alt_L+r')
    wait_for(lambda: path.name in windows()[0] and windows()[0].startswith('*'), 'resume older file')
    quit_app(app)
    closed = catalog()['sessions'][old['session_id']]
    assert old['saved_at'] == closed['saved_at'] < newer['saved_at'] < closed['closed_at']
    app = start()
    assert path.name in windows()[0] and windows()[0].startswith('*'), windows()
    quit_app(app)
    print('last_close passed', flush=True)


def write_fixture(data):
    # Only edit the isolated catalog while Xed is stopped.
    data.pop('checksum')

    def packed():
        return json.dumps(data, ensure_ascii=False, separators=(',', ':'))

    data['checksum'] = hashlib.sha256(packed().encode()).hexdigest()
    (store / 'catalog.json').write_text(packed())


def enter_path(path):
    keys('Control_L+a')
    special = {'/': 'slash', '.': 'period', '-': 'minus', '_': 'Shift_L+minus'}
    for char in str(path):
        send_key(special.get(char, 'Shift_L+' + char.lower() if char.isupper() else char))
    time.sleep(.2)


def recovery_keyring():
    # Deliberately separate from the password-only test. Start a fresh
    # Secret Service on this test's private bus with a disposable login.
    assert Path(os.environ['HOME']) == Path.cwd()
    assert Path(os.environ['XDG_RUNTIME_DIR']) == Path.cwd() / 'RUNTIME_DIR'
    assert 'GNOME_KEYRING_CONTROL' not in os.environ
    subprocess.run(['gnome-keyring-daemon', '--unlock', '--components=secrets'],
                   input=b'isolated-test-login', check=True, timeout=10, stdout=log, stderr=log)
    subprocess.run(['gnome-keyring-daemon', '--start', '--components=secrets'],
                   check=True, timeout=10, stdout=log, stderr=log)
    assert (Path(os.environ['XDG_DATA_HOME']) / 'keyrings/login.keyring').is_file()
    fresh_store('before-keyring')
    app = start('--new-document')
    keys(*'notes')
    recovery_preferences()
    keys('Alt_L+k')
    wait_for_dialog('Encrypt Recovery', 2)
    keys(*'keyringtestphrase', 'Tab', *'keyringtestphrase', 'Return')
    wait_for_dialog('', 2)
    keys('Return')
    encrypted_editor()
    recovery_preferences()
    keys('Alt_L+k')
    wait_for_dialog('Password and Keyring', 2)
    keys(*'keyringtestphrase', 'Alt_L+u', 'Alt_L+a')
    encrypted_editor()
    quit_app(app)
    app = start()
    encrypted_editor()
    recovery_preferences()
    keys('Alt_L+k')
    wait_for_dialog('Password and Keyring', 2)
    keys('Alt_L+u', 'Alt_L+a')
    encrypted_editor()
    quit_app(app)
    # Simulate a stale preference with no credential. Automatic lookup
    # must fail back to the password prompt, never a new plain store.
    settings('true', 'keyring', SCHEMA)
    app = encrypted_start()
    keys(*'keyringtestphrase', 'Return')
    encrypted_editor()
    quit_app(app)
    print('recovery_keyring passed', flush=True)


def encrypted_start():
    # A modal unlock prompt can take focus before the editor settles.
    app = subprocess.Popen(['xed'], stdin=subprocess.DEVNULL, stdout=log, stderr=log)
    running.append(app)
    wait_for_dialog('Unlock Recovery', 2)
    window_counts[app.pid] += 1
    return app


def encrypted_editor():
    wait_for_focused_xed(1, lambda title: title.startswith('*'), 'restored encrypted draft')


def check_protection_dialog(title):
    wait_for_dialog(title, 2)
    wid = next(w for w, _, name in xed_clients() if name == title)
    client = screen.create_resource_object('window', wid)
    frame = client.get_full_property(screen.intern_atom('_NET_FRAME_EXTENTS'), X.AnyPropertyType)
    left, right, top, bottom = frame.value
    geometry = client.get_geometry()
    origin = screen.screen().root.translate_coords(client, 0, 0)
    assert 0 <= origin.x - left and origin.x + geometry.width + right <= screen.screen().width_in_pixels
    assert 0 <= origin.y - top and origin.y + geometry.height + bottom <= screen.screen().height_in_pixels
    print(title, geometry.width + left + right, geometry.height + top + bottom, flush=True)
    shot(title.lower().replace(' ', '-'))


def change_coverage(*specs):
    # The dialog closes before the worker publishes the new selection.
    # Quitting in between correctly leaves the tab outside recovery.
    current = Path(str(store) + '-encrypted', 'catalog.json')
    before = current.read_bytes()
    keys(*specs)
    wait_for(lambda: current.read_bytes() != before, 'published selection')


def protected_disk():
    # This separate test module reads only the mount tables below. Xed,
    # password setup, storage, user actions and text files are real.
    settings('false', 'create-backup-copy', 'org.x.editor.preferences.editor')
    point = Path('locked-volume').resolve()
    point.mkdir()
    path = point / 'private-file.txt'
    path.write_text('originaltext\n')
    device = Path('devices/dm-0')
    (device / 'slaves').mkdir(parents=True)
    (device / 'dm').mkdir()
    (device / 'dm/uuid').write_text('CRYPT-LUKS2-fixture')
    mount = str(point).replace(' ', '\\040')
    Path('fstab').write_text(f'UUID=volume-a {mount} auto defaults,nofail 0 2\n')
    root = '1 1 8:1 / / rw - ext4 /dev/disk rw\n'
    live = root + f'2 1 8:2 / {mount} rw - ext4 /dev/dm-0 rw\n'
    table = Path('mountinfo')
    # A data filesystem sharing the root mapper gets ordinary recovery
    # without registering the volume or enabling store encryption.
    system = Path('devices/dm-2')
    (system / 'slaves').mkdir(parents=True)
    (system / 'dm').mkdir()
    (system / 'dm/uuid').write_text('LVM-system')
    (system / 'slaves/container').symlink_to('../../dm-0')
    table.write_text(live.replace('/dev/disk', '/dev/dm-2'))
    fresh_store('shared-store')
    app = start(str(path))
    wait_for_focused_xed(1, lambda title: title.startswith(path.name), 'shared volume ready')
    keys('Control_L+End', 'a')
    quit_app(app)
    shared = latest()['documents'][0]
    assert shared['origin'] == 'local' and 'protected_id' not in shared
    assert payload(shared) == 'originaltexta' and path.read_text() == 'originaltext\n'

    offline_cycle(path, table, root, live, device)
    print('protected_disk passed', flush=True)


def protected_vault():
    settings('false', 'create-backup-copy', 'org.x.editor.preferences.editor')
    point = Path('locked-volume').resolve()
    point.mkdir()
    path = point / 'private-file.txt'
    path.write_text('originaltext\n')
    mount = str(point).replace(' ', '\\040')
    root = '1 1 8:1 / / rw - ext4 /dev/disk rw\n'
    # Enrollment checks the mount ID of the opened directory and marker.
    # Use the real fixture directory's ID even though the table is synthetic.
    with path.open() as source:
        info = Path(f'/proc/self/fdinfo/{source.fileno()}').read_text()
        mid = re.search(r'mnt_id:\s*(\d+)', info)[1]
    live = root + f'{mid} 1 0:45 / {mount} rw - fuse.fuse-nio-adapter fuse-nio-adapter rw,user_id={os.getuid()}\n'
    offline_cycle(path, Path('mountinfo'), root, live)
    print('protected_vault passed', flush=True)


def removable_drive():
    settings('false', 'create-backup-copy', 'org.x.editor.preferences.editor')
    point = Path('locked-volume').resolve()
    point.mkdir()
    path = point / 'private-file.txt'
    path.write_text('originaltext\n')
    mount = str(point).replace(' ', '\\040')
    root = '1 1 8:1 / / rw - ext4 /dev/disk rw\n'
    live = root + f'2 1 8:2 / {mount} rw - ext4 /dev/usb rw\n'
    (point / 'inner').mkdir()
    Path('fstab').write_text(f'UUID=usb {mount} auto noauto 0 0\n'
                            f'UUID=volume-a {mount}/inner ext4 defaults,nofail 0 0\n')
    offline_cycle(path, Path('mountinfo'), root, live, removable=True)
    print('removable_drive passed', flush=True)


def network_share():
    settings('false', 'create-backup-copy', 'org.x.editor.preferences.editor')
    point = Path('locked-volume').resolve()
    point.mkdir()
    path = point / 'private-file.txt'
    path.write_text('originaltext\n')
    mount = str(point).replace(' ', '\\040')
    with path.open() as source:
        info = Path(f'/proc/self/fdinfo/{source.fileno()}').read_text()
        mid = re.search(r'mnt_id:\s*(\d+)', info)[1]
    root = '1 1 8:1 / / rw - ext4 /dev/disk rw\n'
    live = root + f'{mid} 1 0:45 / {mount} rw - cifs //fileserver/team rw,username=tester,addr=192.0.2.10\n'
    (point / 'inner').mkdir()
    Path('fstab').write_text(f'//fileserver/team {mount} cifs _netdev,noauto 0 0\n'
                            f'UUID=volume-a {mount}/inner ext4 defaults,nofail 0 0\n')
    Path('mountinfo').write_text(live)
    private = point / 'restricted'
    private.mkdir()
    notes = private / 'notes.txt'
    notes.write_text('excluded reference\n')
    link = point / 'link.txt'
    link.symlink_to('restricted/notes.txt')
    # Start with an older reference saved before the rule existed.
    fresh_store('share-references', [['Earlier', link.as_uri(), path.as_uri()]])
    app = start('--new-document')
    wait_for(lambda: any(s['name'] == 'Earlier' for s in catalog()['sessions'].values()), 'prior layout')
    quit_app(app)
    earlier = next(s for s in catalog()['sessions'].values() if s['name'] == 'Earlier')
    assert [d['source_uri'] for d in earlier['documents']] == [link.as_uri(), path.as_uri()]
    settings([str(private)], 'exclude', SCHEMA)
    app = start('--new-document')
    open_first()
    wait_for_focused_xed(1, lambda title: title.startswith(path.name), 'reopen only the allowed reference')
    keys('Control_L+Alt_L+Page_Down')
    assert link.name not in windows()[0] and notes.name not in windows()[0]
    quit_app(app)
    app = start(str(link), str(notes), str(path))
    wait_for_focused_xed(1, lambda title: link.name in title, 'unregistered share link')
    keys('Control_L+Alt_L+s')
    wait_for_dialog('Save Session As', 2)
    keys('n', 'Alt_L+y')
    wait_for(lambda: any(s['name'] == 'n' for s in catalog()['sessions'].values()), 'filtered layout')
    saved = catalog()['sessions'][catalog()['named_save_history'][-1]['session_id']]
    assert [d['source_uri'] for d in saved['documents']] == [path.as_uri()], saved
    assert saved['documents'][0]['reference_only']
    recovery_preferences()
    keys('Alt_L+r')
    wait_for_dialog('', 3)
    keys('Alt_L+r')
    close_cleanup_result()
    cleaned = catalog()['sessions'][earlier['session_id']]
    assert [d['source_uri'] for d in cleaned['documents']] == [path.as_uri()]
    quit_app(app)
    settings([], 'exclude', SCHEMA)
    offline_cycle(path, Path('mountinfo'), root, live, network=True)
    settings([], 'exclude', SCHEMA)
    print('network_share passed', flush=True)


def install_merge_handler():
    # Keep folder launches inside the lab and avoid opening a real file manager.
    apps = Path(os.environ['XDG_DATA_HOME']) / 'applications'
    apps.mkdir(exist_ok=True)
    (apps / 'merge-test.desktop').write_text(
        '[Desktop Entry]\nType=Application\nName=Test Folder Handler\nExec=/usr/bin/true %f\nMimeType=inode/directory;\n')
    (Path(os.environ['XDG_CONFIG_HOME']) / 'mimeapps.list').write_text(
        '[Default Applications]\ninode/directory=merge-test.desktop;\n')
    handler = subprocess.check_output(['gio', 'mime', 'inode/directory'], text=True)
    assert 'merge-test.desktop' in handler.splitlines()[0], handler


def check_merge_export(name, base, draft, current):
    runtime = Path(os.environ['XDG_RUNTIME_DIR'])
    for accept in (False, True):
        keys('Control_L+s')
        wait_for_dialog('', 2)
        keys('Left', 'Return')
        wait_for_dialog('', 2)
        assert not list(runtime.glob('xed-merge-*'))
        if not accept:
            keys('Return')
            encrypted_editor()
            assert not list(runtime.glob('xed-merge-*'))
            continue
        keys('Left', 'Return')
        wait_for_dialog('', 2)
        folder, = runtime.glob('xed-merge-*')
        assert folder.stat().st_mode & 0o777 == 0o700
        assert {f.name: f.read_bytes() for f in folder.iterdir()} == {
            name + '.base': base, name + '.recovered': draft, name + '.current': current}
        assert all(f.stat().st_mode & 0o777 == 0o600 for f in folder.iterdir())
        keys('Left', 'Return')
        wait_for(lambda: not folder.exists(), 'decrypted merge cleanup')
        encrypted_editor()


def offline_cycle(path, table, root, live, device=None, removable=False, network=False):
    vault = device is None and not (removable or network)
    shortcut = 'Alt_L+n' if network else 'Alt_L+d' if removable else 'Alt_L+m'
    title = 'Network Shares' if network else 'Removable Drives' if removable else 'Protected Mounts'
    marker = path.parent / '.xed-recovery-id'
    install_merge_handler()
    fresh_store('disk-store')
    table.write_text(live)
    app = start(str(path))
    recovery_preferences()
    keys('Alt_L+k')
    wait_for_dialog('Encrypt Recovery', 2)
    password = 'disposablephrase'
    keys(*password, 'Tab', *password, 'Return')
    wait_for_dialog('', 2)
    keys('Return')
    wait_for_focused_xed(1, lambda title: title.startswith(path.name), 'encrypted store ready')
    recovery_preferences()
    keys(shortcut)
    check_protection_dialog(title)
    if not vault:
        change_coverage('space', 'Alt_L+a')
    else:
        keys('space', 'Alt_L+a')
        wait_for_dialog('', 2)
        keys('Return')  # Cancel is the default. Do not touch the vault.
        wait_for_focused_xed(1, lambda title: title.startswith(path.name), 'vault enrollment canceled')
        assert not marker.exists()
        recovery_preferences()
        keys('Alt_L+m')
        wait_for_dialog('Protected Mounts', 2)
        keys('space', 'Alt_L+a')
        wait_for_dialog('', 2)
        change_coverage('Left', 'Return')
    wait_for_focused_xed(1, lambda title: title.startswith(path.name), 'mount opted in')
    if removable or network:
        # Save As must not create a file underneath an absent nested mount.
        dest = path.parent / 'inner' / 'copy.txt'
        keys('Control_L+Shift_L+s')
        wait_for(lambda: len(windows()) == 2, 'removable Save As')
        keys('Control_L+l')
        enter_path(dest)
        keys('Return')
        wait_for_dialog('', 3)
        keys('Return', 'Escape')
        wait_for_focused_xed(1, lambda title: title.startswith(path.name), 'blocked nested Save As')
        assert not dest.exists()
    if vault:
        identity = marker.read_text()
        assert len(identity) == 36
    quit_app(app)
    sealed = Path(str(store) + '-encrypted')

    def resume(matches):
        app = encrypted_start()
        keys(*password, 'Return')
        wait_for_focused_xed(1, matches, 'protected tab')
        return app

    if network:
        private = path.parent / 'private'
        private.mkdir()
        alias = path.parent / 'alias'
        alias.symlink_to('private', target_is_directory=True)
        notes = private / 'notes.txt'
        notes.write_text('private notes\n')

        def open_notes():
            subprocess.run(['xed', str(notes)], check=True, timeout=5, stdin=subprocess.DEVNULL,
                           stdout=log, stderr=log)
            wait_for_focused_xed(1, lambda t: t.startswith(notes.name), 'direct path to private notes')
            keys('End', 'x')

        app = resume(lambda t: t.startswith(path.name))
        open_notes()
        quit_app(app)
        app = resume(lambda t: t.startswith('*notes.txt'))
        recovery_preferences()
        keys('Alt_L+e')
        enter_path(alias)
        keys('Alt_L+a')
        wait_for_dialog('', 3)
        keys('Alt_L+r')
        wait_for_dialog('Discard Stored Drafts?', 3)
        keys('Alt_L+d')
        wait_for_focused_xed(1, lambda t: t.startswith('*notes.txt'), 'private draft removed from recovery')
        keys('Control_L+w')
        wait_for_dialog('', 2)
        keys('Alt_L+w')
        wait_for_focused_xed(1, lambda t: t.startswith(path.name), 'private tab discarded')
        open_notes()
        # An excluded document needs a native confirmation on quit. Leave
        # the alias in place for the unrelated file's whole offline cycle.
        keys('Control_L+q')
        wait_for_dialog('', 2)
        keys('Alt_L+w')
        assert app.wait(5) == 0
        assert notes.read_text() == 'private notes\n'

    # An ordinary file at the exposed path must stay untouched.
    table.write_text(root)
    path.write_text('unrelated\n')
    app = resume(lambda title: 'Source unavailable' in title and not title.startswith('*'))
    keys('Control_L+End', 'z', 'Control_L+s')
    wait_for_dialog('', 2)
    keys('Escape')
    quit_app(app)
    assert path.read_text() == 'unrelated\n'
    if vault:
        marker.unlink()
    if network:
        table.write_text(live.replace('//fileserver/team', '//replacement/team'))
    else:
        table.write_text(live.replace('/dev/usb' if removable else '/dev/dm-0', '/dev/other'))
    app = resume(lambda title: 'Source unavailable' in title and title.startswith('*'))
    keys('Control_L+End', 'g')
    quit_app(app)
    # Also reject a changed SMB user or a cloned filesystem UUID on another drive.
    table.write_text(live)
    if network:
        live = live.replace('192.0.2.10', '192.0.2.11')
        table.write_text(live.replace('username=tester', 'username=another'))
    elif removable:
        table.write_text(live.replace('/dev/usb', '/dev/usb-clone'))
    elif vault:
        assert not marker.exists()
        marker.write_text('ba1d4ac3-491c-4be3-bc29-e1f8f8a87e90')
    else:
        (device / 'dm/uuid').write_text('unknown-fixture')
    app = resume(lambda title: 'Source unavailable' in title and title.startswith('*'))
    keys('Control_L+End', 'm', 'Control_L+s')
    wait_for_dialog('', 2)
    keys('Escape')
    quit_app(app)
    assert path.read_text() == 'unrelated\n'
    if removable or network:
        table.write_text(live)
    elif vault:
        assert marker.read_text() == 'ba1d4ac3-491c-4be3-bc29-e1f8f8a87e90'
        marker.write_text(identity)
    else:
        (device / 'dm/uuid').write_text('CRYPT-LUKS2-fixture')
    if network:
        # Only the address has changed. No contents can be fetched until
        # confirmation, and accepting must still surface the conflict.
        app = resume(lambda title: 'Server address changed' in title and title.startswith('*'))
        keys('Control_L+s')
        wait_for_dialog('', 2)
        shot('network-address')
        keys('Return')
        wait_for_focused_xed(1, lambda t: 'Server address changed' in t, 'default cancels reconnection')
        assert path.read_text() == 'unrelated\n'
        keys('Control_L+s')
        wait_for_dialog('', 2)
        before = set(client_ids())
        keys('Left', 'Return')
        wait_for(lambda: set(client_ids()) - before, 'separate conflict after reconnection')
        wait_for_dialog('', 2)
        keys('Return')  # Decide Later
        wait_for_focused_xed(1, lambda t: 'Conflict' in t, 'draft retained after reconnection')
        quit_app(app)
        assert path.read_text() == 'unrelated\n'
    app = resume(lambda title: 'Conflict' in title)
    check_merge_export(path.name, b'originaltext', b'originaltextzgm', b'unrelated')
    if removable or network:
        # Simulate an alternate spelling of the live file on a Linux fixture.
        # Even accepting GTK's overwrite prompt cannot bypass the conflict.
        alias = path.with_name('alias.txt')
        os.link(path, alias)
        keys('Control_L+Shift_L+s')
        wait_for(lambda: len(windows()) == 2, 'conflicted Save As')
        keys('Control_L+l')
        enter_path(alias)
        keys('Return')
        wait_for_dialog('', 3)
        before = set(client_ids())
        keys('Return')
        wait_for(lambda: set(client_ids()) - before, 'alias warning after overwrite prompt')
        wait_for_dialog('', 3)
        keys('Return', 'Escape')
        wait_for_focused_xed(1, lambda title: 'Conflict' in title, 'alias save blocked')
        assert alias.samefile(path) and path.read_text() == 'unrelated\n'
        alias.unlink()
    keys('Control_L+s')
    wait_for_dialog('', 2)
    keys('Return')
    quit_app(app)
    assert path.read_text() == 'unrelated\n'
    path.write_text('originaltext\n')
    app = resume(lambda title: 'Source returned' in title)
    keys('Control_L+s')
    wait_for_dialog('', 2)
    keys('Left', 'Return')
    wait_for_focused_xed(1, lambda title: title.startswith('*' + path.name) and '[' not in title,
                         'reattached with offline edits')
    assert path.read_text() == 'originaltext\n'
    keys('Control_L+s')
    wait_for(lambda: path.read_text() == 'originaltextzgm\n', 'verified protected save')
    backup = Path(str(path) + '~')
    unexpected_backup = backup.exists()
    # Refocusing triggers Xed's external-change check. A plugin write
    # that left GtkSourceFile's timestamp stale would block these keys.
    wait_for_focused_xed(1, lambda title: title.startswith(path.name), 'first save complete')
    recovery_preferences()
    keys('Escape')
    wait_for_focused_xed(1, lambda title: title.startswith(path.name), 'saved tab refocused')
    settings('true', 'create-backup-copy', 'org.x.editor.preferences.editor')
    keys('Control_L+End', 'q', 'Control_L+s')
    wait_for(lambda: path.read_text() == 'originaltextzgmq\n', 'second save after refocusing')
    assert not unexpected_backup, 'backup created with backups disabled'
    assert backup.read_text() == 'originaltextzgm\n'
    quit_app(app)
    # With no offline edits the current disk version wins. If the
    # returned file already matches an offline draft, reopen clean too.
    table.write_text(root)
    app = resume(lambda title: 'Source unavailable' in title and not title.startswith('*'))
    quit_app(app)
    path.write_text('changedoutside\n')
    table.write_text(live)
    app = resume(lambda title: title.startswith(path.name))
    quit_app(app)
    table.write_text(root)
    app = resume(lambda title: 'Source unavailable' in title and not title.startswith('*'))
    keys('Control_L+End', 'x')
    quit_app(app)
    path.write_text('changedoutsidex\n')
    table.write_text(live)
    app = resume(lambda title: title.startswith(path.name))
    if removable or network:
        assert not marker.exists()
        recovery_preferences()
        keys(shortcut)
        check_protection_dialog(title)
        change_coverage('space', 'Alt_L+a')
        wait_for_focused_xed(1, lambda title: title.startswith(path.name), 'drive unselected')
        keys('End', 'v', 'Control_L+s')
        wait_for_dialog('', 2)
        keys('Return')
        wait_for_focused_xed(1, lambda title: title.startswith('*'), 'revoked drive save blocked')
        keys('Control_L+w')
        wait_for_dialog('', 2)
        keys('Return')
        wait_for_dialog('', 2)
        keys('Return')
        wait_for_focused_xed(1, lambda title: title.startswith('*'), 'revoked drive close blocked')
        assert path.read_text() == 'changedoutsidex\n'
        keys('Control_L+w')
        wait_for_dialog('', 2)
        keys('Alt_L+w')
        wait_for_focused_xed(1, lambda title: path.name not in title, 'discard revoked tab')
    quit_app(app)
    for file in sealed.rglob('*'):
        if file.is_file():
            raw = file.read_bytes()
            assert all(token not in raw for token in
                       (b'locked-volume', b'private-file', b'originaltext', b'changedoutside', b'volume-a', b'removable:', b'protected_mounts',
                        b'network:', b'fileserver', b'tester'))
            if vault:
                assert identity.encode() not in raw and b'fuse-nio-adapter' not in raw


def remote_clean(title):
    return title.startswith('notes.txt') and '[' not in title


def enroll_remote(dav, password, parent=False):
    app = start(dav.uri)
    wait_for_focused_xed(1, remote_clean, 'open remote document')
    recovery_preferences()
    keys('Alt_L+k')
    wait_for_dialog('Encrypt Recovery', 2)
    keys(*password, 'Tab', *password, 'Return')
    wait_for_dialog('', 2)
    keys('Return')
    wait_for_focused_xed(1, remote_clean, 'encrypted store ready')
    recovery_preferences()
    keys('Alt_L+f')
    check_protection_dialog('Remote Folders')
    if parent:
        keys('Tab')  # Select the tree one level above the open file's folder.
    change_coverage('space', 'Alt_L+a')
    wait_for_focused_xed(1, remote_clean, 'remote folder selected')
    return app


def remote_recovery():
    import webdav

    def mount(*args):
        subprocess.run(['gio', 'mount', *args, dav.root], check=True, timeout=10, stdin=subprocess.DEVNULL)

    def resume(matches):
        app = encrypted_start()
        keys(*password, 'Return')
        wait_for_focused_xed(1, matches, 'recovered remote tab')
        return app

    def edited(title):
        return title.startswith('*notes.txt') and '[' not in title

    settings('false', 'create-backup-copy', 'org.x.editor.preferences.editor')
    install_merge_handler()
    fresh_store('remote-store')
    password = 'disposablephrase'
    with webdav.server() as dav:
        dav.root = dav.root.replace('dav://', 'dav://tester@')
        dav.path = '/project/sub/notes.txt'
        dav.uri = dav.root + dav.path.lstrip('/')
        mount()
        app = enroll_remote(dav, password, parent=True)
        quit_app(app)
        # Lose the transport during a read on an existing desktop connection.
        # The subsequent offline edit and merge must use the complete base.
        dav.interrupt_read = True
        app = resume(lambda title: 'Source ' in title and not title.startswith('*'))
        assert dav.interrupted and not dav.attempts
        quit_app(app)
        dav.interrupt_read = False
        mount('-u')
        app = resume(lambda title: 'Source unavailable' in title and not title.startswith('*'))
        keys('Control_L+End', 'z', 'Control_L+s')
        wait_for_dialog('', 2)
        keys('Escape')
        quit_app(app)
        mount()
        dav.denied = True
        app = resume(lambda title: 'Source ' in title and title.startswith('*'))
        keys('Control_L+End', 'x')
        quit_app(app)
        dav.denied = False
        dav.data = b'else text\n'
        app = resume(lambda title: 'Conflict' in title)
        check_merge_export('notes.txt', b'base text', b'base textzx', b'else text')
        keys('Control_L+s')
        wait_for_dialog('', 2)
        keys('Return')
        quit_app(app)
        assert not dav.writes
        dav.data = b'base text\n'
        app = resume(lambda title: 'Source returned' in title)
        keys('Control_L+s')
        wait_for_dialog('', 2)
        keys('Left', 'Return')
        wait_for_focused_xed(1, edited, 'reattached offline edits')
        assert not dav.writes
        keys('Control_L+s')
        wait_for_dialog('', 2)
        dav.data = b'race text\n'
        keys('Left', 'Return')
        wait_for_dialog('', 2)
        keys('Return')
        wait_for_focused_xed(1, edited, 'still edited after refused save')
        assert not dav.writes and dav.data == b'race text\n'
        # A writer can also win after the last content check, at PUT.
        dav.data = b'base text\n'
        dav.race = True
        keys('Control_L+s')
        wait_for_dialog('', 2)
        keys('Left', 'Return')
        wait_for_dialog('', 2)
        keys('Return')
        wait_for_focused_xed(1, edited, 'still edited after server refuses stale tag')
        assert not dav.writes and dav.data == b'late edit\n'
        dav.data = b'base text\n'
        settings('true', 'create-backup-copy', 'org.x.editor.preferences.editor')
        keys('Control_L+s')
        wait_for_dialog('', 2)
        keys('Left', 'Return')
        # This backend cannot make a backup. One-time consent is required.
        wait_for_dialog('', 2)
        keys('Left', 'Return')
        wait_for_focused_xed(1, remote_clean, 'remote save complete')
        assert dav.writes == [b'base textzx\n']
        assert subprocess.check_output(['gsettings', 'get', 'org.x.editor.preferences.editor',
                                        'create-backup-copy'], text=True).strip() == 'true'
        # Only the backup question repeats. Declining it must not write.
        tag = dav.tag
        keys('Control_L+End', 'b', 'Control_L+s')
        wait_for_dialog('', 2)
        keys('Escape')
        wait_for_focused_xed(1, edited, 'declined backup exception')
        assert dav.writes == [b'base textzx\n']
        keys('Control_L+s')
        wait_for_dialog('', 2)
        keys('Left', 'Return')
        wait_for_focused_xed(1, remote_clean, 'second conditional save')
        assert dav.attempts[-1] == tag and dav.data == b'base textzxb\n'
        settings('false', 'create-backup-copy', 'org.x.editor.preferences.editor')
        tag = dav.tag
        keys('Control_L+End', 'k', 'Control_L+Alt_L+s')
        wait_for_dialog('Save Session As', 2)
        keys('p', 'Alt_L+f')
        wait_for_focused_xed(1, remote_clean, 'save remote file and layout')
        assert dav.attempts[-1] == tag and dav.data == b'base textzxbk\n'
        # A remount of the same URI in the same Xed process needs fresh consent.
        mount('-u')
        keys('Control_L+End', 'v', 'Control_L+s')
        wait_for_dialog('', 2)
        keys('Escape')
        wait_for_focused_xed(1, lambda title: 'Source unavailable' in title, 'detached while disconnected')
        mount()
        # GVfs can still report the old daemon during a fast remount.
        # Retry explicitly until Xed offers reattachment, never Save As.
        for _ in range(8):
            keys('Control_L+s')
            wait_for_dialog('', 2)
            if any('Source returned' in title for title in windows()):
                break
            assert any('Source unavailable' in title for title in windows()), windows()
            keys('Escape')
            wait_for_focused_xed(1, lambda title: 'Source unavailable' in title, 'old mount released')
        else:
            raise AssertionError('GVfs did not return the remounted file')
        keys('Left', 'Return')
        wait_for_focused_xed(1, edited, 'reattached in same process')
        keys('Control_L+s')
        wait_for_dialog('', 2)
        keys('Escape')
        wait_for_focused_xed(1, edited, 'remount confirmation canceled')
        assert len(dav.writes) == 3
        tag = dav.tag
        keys('Control_L+s')
        wait_for_dialog('', 2)
        keys('Left', 'Return')
        wait_for_focused_xed(1, remote_clean, 'remounted folder confirmed')
        assert dav.attempts[-1] == tag and dav.data == b'base textzxbkv\n'
        quit_app(app)
        # A clean working copy should refresh without writing the remote file.
        dav.data = b'current version\n'
        app = resume(remote_clean)
        quit_app(app)
        mount('-u')
        app = resume(lambda title: 'Source unavailable' in title and not title.startswith('*'))
        keys('Control_L+End', 'c')
        quit_app(app)
        dav.data = b'current versionc\n'
        mount()
        app = resume(remote_clean)
        quit_app(app)
        assert len(dav.writes) == 4
        mount('-u')
        for file in Path(str(store) + '-encrypted').rglob('*'):
            if file.is_file():
                raw = file.read_bytes()
                assert all(token not in raw for token in
                           (b'remote_folders', b'tester', b'127.0.0.1', b'notes.txt', b'base text'))
    print('remote_recovery passed', flush=True)


def remote_status():
    import webdav

    def mount(*args):
        subprocess.run(['gio', 'mount', *args, dav.root], check=True, timeout=10, stdin=subprocess.DEVNULL)

    def unlock(matches, resume=True):
        settings(str(resume).lower(), 'resume', SCHEMA)
        app = encrypted_start()
        keys(*password, 'Return')
        wait_for_focused_xed(1, matches, 'unlocked store')
        return app

    def unresolved(*expected):
        app = unlock(lambda title: title.startswith('Unsaved Document'), resume=False)
        check_unresolved(expected, read_clipboard)
        quit_app(app)

    def offline(title):
        return 'Source unavailable' in title

    subprocess.run(['gsettings', 'reset-recursively', SCHEMA], check=True)
    fresh_store('remote-status')
    password = 'disposablephrase'
    # Always unresolved, so the list is never empty once it has loaded.
    gone = Path('gone.txt').resolve()
    gone.write_text('base\n')
    app = start(str(gone))
    keys('End', 'x')
    quit_app(app)
    gone.unlink()
    reader, read_clipboard = clipboard_reader()
    with webdav.server() as dav:
        mount()
        quit_app(enroll_remote(dav, password))
        mount('-u')
        quit_app(unlock(offline))  # Stores the lost connection.
        unresolved(gone, dav.uri)
        mount()
        unresolved(gone)  # A clean tab opens without a decision.
        mount('-u')
        app = unlock(offline)
        keys('Control_L+End', 'z')
        quit_app(app)
        mount()
        unresolved(gone, dav.uri)  # Edits still need reattaching.
        mount('-u')
    reader.destroy()
    print('remote_status passed', flush=True)


def remote_close():
    import webdav

    subprocess.run(['gsettings', 'reset-recursively', SCHEMA], check=True)
    settings('false', 'create-backup-copy', 'org.x.editor.preferences.editor')
    fresh_store('remote-close')
    password = 'disposablephrase'
    with webdav.server() as dav:
        subprocess.run(['gio', 'mount', dav.root], check=True, timeout=10, stdin=subprocess.DEVNULL)
        app = enroll_remote(dav, password)
        keys('Control_L+End', 'z', 'Control_L+w')
        wait_for_dialog('', 2)
        keys('Return')  # Native Save must go through the destination check.
        wait_for_dialog('', 2)
        keys('Return')  # Cancel the checked writer.
        wait_for_focused_xed(1, lambda title: title.startswith('*notes.txt'), 'close canceled')
        assert not dav.attempts
        dav.data = b'else text\n'
        keys('Control_L+w')
        wait_for_dialog('', 2)
        keys('Return')
        wait_for(lambda: any('Conflict' in title for title in windows()) or dav.attempts,
                 'checked close-time save')
        assert dav.attempts == [] and dav.data == b'else text\n', (dav.attempts, dav.data)
        wait_for_dialog('', 2)
        keys('Return')  # Decide Later
        wait_for_focused_xed(1, lambda title: title.startswith('*') and 'Conflict' in title,
                             'draft retained after close conflict')
        quit_app(app)
        dav.data = b'base text\n'
        app = encrypted_start()
        keys(*password, 'Return')
        wait_for_focused_xed(1, lambda title: 'Source returned' in title, 'retained remote draft')
        keys('Control_L+s')
        wait_for_dialog('', 2)
        keys('Left', 'Return')
        wait_for_focused_xed(1, lambda title: title.startswith('*notes.txt') and '[' not in title,
                             'remote draft reattached')

        local = Path('close-local.txt').resolve()
        local.write_text('local\n')
        subprocess.run(['xed', str(local)], check=True, timeout=5, stdin=subprocess.DEVNULL,
                       stdout=log, stderr=log)
        wait_for_focused_xed(1, lambda title: title.startswith(local.name), 'local file alongside remote')
        keys('End', 'a', 'Control_L+Shift_L+w')
        wait_for_dialog('', 2)
        keys('Alt_L+s')
        wait_for_dialog('', 2)
        keys('Escape')
        wait_for_focused_xed(1, lambda title: title.startswith('*'), 'mixed close canceled')
        assert not dav.attempts and local.read_text() == 'local\n'
        tag = dav.tag
        keys('Control_L+Shift_L+w')
        wait_for_dialog('', 2)
        keys('Alt_L+s')
        wait_for_dialog('', 2)
        keys('Left', 'Return')
        wait_for_focused_xed(1, lambda title: 'notes.txt' not in title and local.name not in title,
                             'mixed close finished')
        assert dav.attempts == [tag] and dav.data == b'base textz\n'
        assert local.read_text() == 'locala\n'

        # Open a different file two levels below the confirmed tree.
        dav.path = '/project/sub/deeper/notes.txt'
        dav.uri = dav.root + dav.path.lstrip('/')
        subprocess.run(['xed', dav.uri], check=True, timeout=5, stdin=subprocess.DEVNULL,
                       stdout=log, stderr=log)
        wait_for_focused_xed(1, remote_clean, 'open for single close')
        tag = dav.tag
        keys('End', 'x', 'Control_L+w')
        wait_for_dialog('', 2)
        keys('Return')  # Same tree and connection as Close All, no second destination prompt.
        wait_for_focused_xed(1, lambda title: 'notes.txt' not in title, 'single close finished')
        assert len(dav.attempts) == 2 and dav.attempts[-1] == tag and dav.data == b'base textzx\n'

        # Clearing the folder must not silently switch a live tab to an
        # unconditional write, either via Save or via the close prompt.
        subprocess.run(['xed', dav.uri], check=True, timeout=5, stdin=subprocess.DEVNULL,
                       stdout=log, stderr=log)
        wait_for_focused_xed(1, remote_clean, 'open before clearing folder')
        recovery_preferences()
        keys('Alt_L+f')
        check_protection_dialog('Remote Folders')
        change_coverage('space', 'Alt_L+a')
        wait_for_focused_xed(1, remote_clean, 'remote folder cleared')
        keys('End', 'q', 'Control_L+s')
        wait_for_dialog('', 2)
        keys('Return')
        wait_for_focused_xed(1, lambda title: title.startswith('*notes.txt'), 'excluded tab retained')
        keys('Control_L+w')
        wait_for_dialog('', 2)
        keys('Return')
        wait_for_dialog('', 2)
        keys('Return')
        wait_for_focused_xed(1, lambda title: title.startswith('*notes.txt'), 'excluded close canceled')
        assert len(dav.attempts) == 2 and dav.data == b'base textzx\n'
        keys('Control_L+w')
        wait_for_dialog('', 2)
        keys('Alt_L+w')
        wait_for_focused_xed(1, lambda title: 'notes.txt' not in title, 'explicit discard')
        quit_app(app)
        subprocess.run(['gio', 'mount', '-u', dav.root], check=True, timeout=10)
    # Closing the next single tab must not follow a stale notebook focus
    # entry left by the earlier Close All.
    assert "invalid unclassed pointer in cast to 'GtkWidget'" not in Path('events.log').read_text()
    print('remote_close passed', flush=True)


def preview_encrypted(text):
    # Put another text on the clipboard, so only the preview can match.
    keys('Control_L+End', 'Shift_L+Left', 'Control_L+c', 'Right')
    reader, read_clipboard = clipboard_reader()
    assert read_clipboard() == text[-1]
    # Turned on before the manager opens, the preview is in its first layout.
    # Turned on inside it, the pane takes no focus until the window manager
    # has let the dialog grow, and a Tab sent before that passes it by.
    settings('true', 'preview', SCHEMA)
    select_first(2)
    keys('Tab')

    def shown():
        keys('Control_L+a', 'Control_L+c')
        return read_clipboard() == text

    wait_for(shown, 'decrypted preview')
    shot('preview-encrypted')
    keys('Escape')
    wait_for_focused_xed(1, lambda title: title.startswith('*'), 'editor after preview')
    settings('false', 'preview', SCHEMA)
    reader.destroy()
    assert text not in Path('events.log').read_text()


def encryption():
    global store
    fresh_store('before-encryption')
    install_merge_handler()
    settings(1, 'idle-seconds', SCHEMA)
    app = start('--new-document')
    keys(*'private')
    wait_for(lambda: (store / 'catalog.json').exists() and catalog()['sessions'], 'plain draft')
    assert payload(latest()['documents'][0]) == 'private'
    recovery_preferences()
    keys('Alt_L+k')
    check_protection_dialog('Encrypt Recovery')
    keys(*'first', 'Tab', *'first', 'Return')
    wait_for_dialog('', 3)
    keys('Return')  # default goes back to password selection
    wait_for_dialog('Encrypt Recovery', 2)
    assert not (store / 'moved').exists()
    keys('Return')
    wait_for_dialog('', 3)
    keys('Alt_L+a')
    wait_for_dialog('', 2)
    keys('Return')
    encrypted_editor()
    sealed = Path(str(store) + '-encrypted')
    assert (store / 'moved').exists() and (sealed / 'key.header').exists()
    keys(*'notes')
    quit_app(app)

    def check_store():
        for item in sealed.rglob('*'):
            if item.is_file():
                raw = item.read_bytes()
                for sample in (b'private', b'first', b'session_id', b'named_save_history', b'Untitled'):
                    assert sample not in raw, (item.name, sample)

    check_store()
    current = sealed / 'catalog.json'
    saved = current.read_bytes()
    # Restore the exact handoff state after marking the old store moved
    # and before publishing the new preferences.
    settings("''", 'encrypted-directory', SCHEMA)
    settings(str(store), 'directory', SCHEMA)
    settings(str(sealed), 'pending-encrypted-directory', SCHEMA)
    app = encrypted_start()
    keys(*'wrong', 'Return')
    time.sleep(.6)
    wait_for_dialog('Unlock Recovery', 2)
    keys('Escape')
    wait_for_focused_xed(1, lambda title: not title.startswith('*'), 'locked editor')
    # While the store is locked, the session manager asks for the password.
    keys('Control_L+Alt_L+m')
    wait_for_dialog('Unlock Recovery', 2)
    keys('Escape')
    wait_for_focused_xed(1, lambda title: not title.startswith('*'), 'still locked editor')
    quit_app(app)
    assert current.read_bytes() == saved
    # A missing header must leave the folder locked even if an explicit
    # file launch bypasses the startup unlock dialog.
    header = sealed / 'key.header'
    header.rename(sealed / 'held-header')
    app = start('--new-document')
    quit_app(app)
    assert current.read_bytes() == saved and not header.exists()
    (sealed / 'held-header').rename(header)
    app = encrypted_start()
    keys(*'first', 'Return')
    encrypted_editor()
    preview_encrypted('privatenotes')
    recovery_preferences()
    keys('Alt_L+k')
    wait_for_dialog('Password and Keyring', 2)
    keys(*'first', 'Tab', *'second', 'Tab', *'second', 'Return')
    wait_for_dialog('', 3)
    keys('Alt_L+a')
    encrypted_editor()
    # Deny creation of the next encrypted object. A failed final checkpoint
    # must keep both the working buffer and the committed catalog intact.
    before = current.read_bytes()
    objects = sealed / 'objects'
    objects.chmod(0o500)
    try:
        keys('End', 'z', 'Control_L+q')
        wait_for_dialog('', 2)
        assert app.poll() is None and current.read_bytes() == before
        check_store()
    finally:
        objects.chmod(0o700)
    keys('Left', 'Left', 'Return')  # Retry
    assert app.wait(5) == 0
    assert current.read_bytes() != before
    check_store()
    app = encrypted_start()
    keys(*'second', 'Return')
    encrypted_editor()
    keys('Control_L+Shift_L+s')
    wait_for(lambda: len(windows()) == 2, 'decrypted Save As')
    dest = Path('verified.txt').resolve()
    keys('Control_L+l')
    enter_path(dest)
    keys('Return')
    wait_for(lambda: dest.is_file() and dest.read_text().rstrip('\n') == 'privatenotesz', 'exact restored text')
    wait_for_focused_xed(1, lambda title: title.startswith(dest.name), 'finished save')
    quit_app(app)
    check_store()
    # Exercise both responses to consent, then remove the verified copies.
    app = encrypted_start()
    keys(*'second', 'Return')
    wait_for_focused_xed(1, lambda title: title.startswith(dest.name), 'restored clean file')
    keys('Control_L+End', 'x')
    dest.write_text('other')
    check_merge_export(dest.name, b'privatenotesz', b'privatenoteszx', b'other')
    quit_app(app)
    assert dest.read_text() == 'other'
    check_store()
    # Start over without the original key. Neither a canceled request
    # nor a successful switch may mark or write to the locked folder.
    header.rename(sealed / 'held-header')

    def snapshot(path):
        return {p.relative_to(path): (p.read_bytes(), p.stat().st_mtime_ns)
                for p in path.rglob('*') if p.is_file()}

    untouched = snapshot(sealed)
    new = Path('replacement').resolve()
    app = encrypted_start()
    keys('Alt_L+n')
    check_protection_dialog('Start New Encrypted Recovery')
    keys('Escape')
    wait_for_focused_xed(1, lambda title: not title.startswith('*'), 'still locked')
    assert snapshot(sealed) == untouched
    keys('Control_L+Alt_L+p')
    wait_for_dialog('Unlock Recovery', 2)
    keys('Alt_L+n')
    wait_for_dialog('Start New Encrypted Recovery', 2)
    enter_path(new)
    keys('Tab', *'replacementphrase', 'Tab', *'replacementphrase', 'Return')
    wait_for_focused_xed(1, lambda title: not title.startswith('*'), 'new empty store')
    assert (new / 'key.header').exists()
    keys(*'newnote')
    quit_app(app)
    app = encrypted_start()
    keys(*'replacementphrase', 'Return')
    encrypted_editor()
    quit_app(app)
    assert snapshot(sealed) == untouched
    assert all(b'newnote' not in f.read_bytes() for f in new.rglob('*') if f.is_file())
    # Recover the earlier folder without merging the replacement's work.
    (sealed / 'held-header').rename(header)
    (new / 'key.header').rename(new / 'held-header')
    settings('true', 'keyring', SCHEMA)

    def selected():
        return subprocess.check_output(
            ['gsettings', 'get', SCHEMA, 'encrypted-directory'], text=True).strip()

    def auto_unlock():
        return subprocess.check_output(['gsettings', 'get', SCHEMA, 'keyring'], text=True).strip()

    before = snapshot(new)
    app = encrypted_start()
    keys('Alt_L+o')
    check_protection_dialog('Open Encrypted Recovery')
    keys('Alt_L+b')
    wait_for(lambda: len(windows()) == 3, 'encrypted folder chooser')
    keys('Escape')
    wait_for_dialog('Open Encrypted Recovery', 2)
    keys('Alt_L+f')
    enter_path(sealed)
    keys('Tab', *'wrong', 'Return')
    time.sleep(.6)
    wait_for_dialog('Open Encrypted Recovery', 2)
    assert selected() == repr(str(new)) and auto_unlock() == 'true'
    keys('Escape')
    quit_app(app)
    assert selected() == repr(str(new)) and snapshot(new) == before
    app = encrypted_start()
    keys('Alt_L+o')
    wait_for_dialog('Open Encrypted Recovery', 2)
    enter_path(sealed)
    keys('Tab', *'second', 'Return')
    wait_for_focused_xed(1, lambda title: 'Conflict' in title, 'original store conflict')
    assert selected() == repr(str(sealed)) and auto_unlock() == 'false'
    quit_app(app)
    assert snapshot(new) == before and not (sealed / 'moved').exists()

    # A path changed outside the plugin. A file launch must still open only
    # its requested file, even when switching from Recovery Preferences.
    relocated = sealed.rename(Path('relocated').resolve())
    explicit = Path('selected.txt').resolve()
    explicit.write_text('explicit')
    app = start(str(explicit))
    keys('Control_L+Alt_L+p')
    wait_for_dialog('Unlock Recovery', 2)
    keys('Alt_L+o')
    wait_for_dialog('Open Encrypted Recovery', 2)
    enter_path(relocated)
    keys('Tab', *'second', 'Return')
    wait_for_focused_xed(1, lambda title: title.startswith(explicit.name), 'preserved explicit launch')
    assert selected() == repr(str(relocated)) and not sealed.exists()
    quit_app(app)
    app = encrypted_start()
    keys(*'second', 'Return')
    wait_for_focused_xed(1, lambda title: title.startswith(explicit.name), 'restart with relocated store')
    quit_app(app)
    assert snapshot(new) == before and not sealed.exists()
    # Manual rollback from a pinned encrypted folder to a separate copy
    # of the plaintext store left behind by the first encryption.
    original = store
    retired = snapshot(original)
    encrypted = snapshot(relocated)
    assert (original / 'moved').read_text() == str(sealed)
    store = shutil.copytree(original, Path('manual-copy').resolve())
    (store / 'moved').rename(store / 'moved.retired')
    assert subprocess.check_output(['gsettings', 'get', SCHEMA, 'pending-encrypted-directory'],
                                   text=True).strip() == "''"
    settings('false', 'keyring', SCHEMA)
    settings(str(store), 'directory', SCHEMA)
    settings("''", 'encrypted-directory', SCHEMA)
    app = start()
    wait_for_focused_xed(1, lambda t: t.startswith('*'), 'pre-encryption draft')
    keys('Control_L+End', 'z')
    quit_app(app)
    assert payload(latest()['documents'][0]) == 'privatez'
    assert snapshot(original) == retired and snapshot(relocated) == encrypted
    print('encryption passed', flush=True)


def recovery_preferences():
    keys('Control_L+Alt_L+p')
    wait_for_dialog('Recovery Preferences', 2)


def close_cleanup_result():
    # The catalogs are published before the worker finishes collecting
    # objects and GTK displays the completion notice.
    wait_for_dialog('', 3)
    keys('Return')
    wait_for_dialog('Recovery Preferences', 2)
    keys('Escape')
    wait_for_focused_xed(1, lambda title: title and title != 'Recovery Preferences',
                         'editor focus after closing preferences')


def assert_scrubbed(*samples):
    for item in [store / 'catalog.json', store / 'catalog.previous.json', *(store / 'objects').iterdir()]:
        data = item.read_bytes()
        for sample in samples:
            assert sample.encode() not in data, (item.name, sample)


def privacy_limit():
    fresh_store('privacy-limit')
    settings(1, 'document-mib', SCHEMA)
    settings(1, 'idle-seconds', SCHEMA)
    big = Path('oversized.txt').absolute()
    data = ('é' * 63 + 'a\n').encode() * 8193  # UTF-8 bytes exceed 1 MiB, characters do not.
    big.write_bytes(data)
    local = Path('eligible.txt')
    local.write_text('small')
    app = start(str(big), str(local))
    wait_for(lambda: catalog()['sessions'] and len(latest()['documents']) == 1,
             'only eligible file checkpointed', timeout=30)
    assert latest()['documents'][0]['source_uri'] == local.absolute().as_uri()
    shot('over-limit-source')
    keys('Control_L+Alt_L+s')
    wait_for(lambda: 'Save Session As' in windows(), 'oversize layout')
    keys('q', 'Alt_L+y')
    wait_for(lambda: catalog()['named_save_history'], 'saved references')
    layout = catalog()['sessions'][catalog()['named_save_history'][0]['session_id']]
    ref = layout['documents'][0]
    assert ref['source_uri'] == big.as_uri() and ref['reference_only']
    assert set(ref) == {'document_id', 'source_uri', 'reference_only'}
    quit_app(app)
    app = start()
    assert local.name in windows()[0]
    keys('Control_L+Alt_L+Page_Down')
    assert local.name in windows()[0]
    quit_app(app)
    app = start('--new-document')
    open_first()
    wait_for(lambda: len(windows()) == 1 and big.name in windows()[0], 'reopen reference', timeout=30)
    # Xed sets the title while the file is still arriving in chunks. The
    # named window starts with an empty reservation until both loads finish.
    wait_for(lambda: latest()['closed_at'] is None and len(latest()['documents']) == 1,
             'complete reference load before copying', timeout=30)
    keys('Control_L+a', 'Control_L+c', 'Control_L+n', 'n')
    wait_for(lambda: any(d.get('modified') and payload(d) == 'n' for d in latest()['documents']),
             'covered draft')
    first = latest()
    keys('Control_L+v')
    time.sleep(1.8)
    shot('over-limit-draft')
    assert all(item.stat().st_size < 1024 for item in (store / 'objects').iterdir())
    keys('Control_L+q')
    wait_for(lambda: len(windows()) == 2, 'over-limit draft warning')
    assert [payload(d) for d in latest()['documents'] if d['modified']] == ['n']
    keys('Escape', 'Control_L+a', 'b')
    wait_for(lambda: any(d.get('modified') and payload(d) == 'b' for d in latest()['documents']),
             'draft covered again after shrinking')
    assert latest()['session_id'] == first['session_id']
    quit_app(app)
    assert big.read_bytes() == data
    settings(10, 'document-mib', SCHEMA)
    print('privacy_limit passed', flush=True)


def privacy_lower_limit():
    fresh_store('privacy-lower-limit')
    settings(10, 'document-mib', SCHEMA)
    settings(1, 'idle-seconds', SCHEMA)
    data = (b'a' * 127 + b'\n') * 8193
    files = [Path(f'lower-limit-{n}.txt') for n in range(3)]
    for path in files:
        path.write_bytes(data)
    small = Path('still-covered.txt')
    small.write_text('small\n')
    app = start(*(str(p) for p in [*files, small]))
    wait_for(lambda: catalog()['sessions'] and len(latest()['documents']) == 4,
             'all sources covered at 10 MiB', timeout=30)
    fingerprint = hashlib.sha256(data).hexdigest()
    assert all(d['source_sha256'] == fingerprint for d in latest()['documents'][:3])
    settings(1, 'document-mib', SCHEMA)
    wait_for(lambda: [d['source_uri'] for d in latest()['documents']] == [small.absolute().as_uri()],
             'size limit lowered to 1 MiB', timeout=30)

    for path, command in zip(files, ['Control_L+s', 'Control_L+Shift_L+l', None]):
        wait_for(lambda: path.name in windows()[0], 'select previously covered file')
        keys('Control_L+Home', 'x')
        if command is None:
            break
        keys(command)
        wait_for(lambda: path.stat().st_size == len(data) + 1 and not windows()[0].startswith('*'),
                 f'ordinary save after lowering limit via {command}', timeout=10)
        assert path.read_bytes() == b'x' + data
        keys('Control_L+Alt_L+Page_Down')

    # A change in the last chunk must block replacement even with identical
    # size and timestamp. Restore the original before saving on close.
    path = files[-1]
    before = path.stat()
    changed = data[:-2] + b'z\n'
    path.write_bytes(changed)
    os.utime(path, ns=(before.st_atime_ns, before.st_mtime_ns))
    keys('Control_L+s')
    wait_for_dialog('', 2)
    shot('lower-limit-changed')
    assert path.read_bytes() == changed and windows()[0].startswith('*')
    keys('Return')
    path.write_bytes(data)
    os.utime(path, ns=(before.st_atime_ns, before.st_mtime_ns))
    keys('Control_L+q')
    wait_for_dialog('', 2)
    keys('Alt_L+s')
    assert app.wait(timeout=15) == 0
    assert path.read_bytes() == b'x' + data
    assert not any((store / 'objects').iterdir())
    settings(10, 'document-mib', SCHEMA)
    print('privacy_lower_limit passed', flush=True)


def privacy_move():
    fresh_store('privacy-move')
    settings(1, 'idle-seconds', SCHEMA)
    app = start('--new-document')
    keys('x')
    wait_for(lambda: catalog()['sessions'], 'first draft')
    keys('y')
    wait_for(lambda: 'previous_draft' in latest()['documents'][0], 'previous version')
    old = store
    with tempfile.TemporaryDirectory(dir=lab) as outside:
        target = Path(outside) / 'moved'
        assert not target.is_relative_to(Path.home())
        recovery_preferences()
        keys('Alt_L+p')
        enter_path(target)
        keys('Alt_L+a')
        wait_for_dialog('', 3)
        shot('move-warning')
        keys('Escape')
        wait_for_dialog('Recovery Preferences', 2)
        assert not target.exists() and not (old / 'moved').exists()
        keys('Alt_L+a')
        wait_for_dialog('', 3)
        keys('Left', 'Return')
        wait_for_dialog('', 3)
        keys('Left', 'Return')
        wait_for(lambda: (old / 'moved').exists() and len(windows()) == 2, 'verified migration')
        keys('Return')
        wait_for(lambda: len(windows()) == 1, 'continue editing')
        keys('z')
        quit_app(app)
        migrated = json.loads((target / 'catalog.json').read_text())
        doc = next(iter(migrated['sessions'].values()))['documents'][0]
        assert (target / 'objects' / doc['draft_object']).read_bytes() == b'xyz'
        assert (target / 'objects' / doc['previous_draft']['draft_object']).read_bytes() == b'xy'
        assert payload(latest()['documents'][0]) == 'xy'
        for file in [target, *target.rglob('*')]:
            assert file.stat().st_uid == os.geteuid()
            assert file.stat().st_mode & 0o7777 == (0o700 if file.is_dir() else 0o600)
        recent = Path(os.environ['XDG_DATA_HOME']) / 'recently-used.xbel'
        if recent.exists():
            assert str(old) not in recent.read_text() and str(target) not in recent.read_text()
    print('privacy_move passed', flush=True)


def privacy_opt_out():
    # Toggle while an automatic capture is already queued. It must finish
    # before either generation can be cleaned. The named copy is independent.
    fresh_store('private-scratchpad')
    settings(1, 'idle-seconds', SCHEMA)
    app = start('--new-document')
    keys('a', 'Control_L+Alt_L+s')
    wait_for_dialog('Save Session As', 2)
    keys('p', 'Return')
    wait_for(lambda: catalog()['named_save_history'], 'saved scratchpad')
    layout_id = catalog()['named_save_history'][0]['session_id']
    layout = catalog()['sessions'][layout_id]
    sid = latest()['session_id']
    writer = store / 'locks/writer'
    with writer.open() as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        keys('b')
        wait_for(lambda: holds_open(app, writer), 'automatic capture waiting at writer lock')
        keys('Alt_L+t', 'End', 'Return')
    previous = store / 'catalog.previous.json'
    wait_for(lambda: not catalog()['sessions'][sid]['documents'] and
             not json.loads(previous.read_text())['sessions'][sid]['documents'] and
             len(list((store / 'objects').iterdir())) == 1, 'scratchpad opt-out after queued capture')
    assert catalog()['sessions'][layout_id] == layout and payload(layout['documents'][0]) == 'a'
    keys('Control_L+Alt_L+r')
    wait_for_dialog('', 2)
    keys('Return', 'Alt_L+t', 'End', 'Return')
    quit_app(app)
    assert payload(catalog()['sessions'][sid]['documents'][0]) == 'ab'
    print('privacy_opt_out passed', flush=True)


def unused_recovery_file():
    orphan = store / 'objects' / str(uuid4())
    orphan.write_bytes(b'unpublished')
    orphan.chmod(0o600)
    return orphan


def privacy_cleanup():
    fresh_store('privacy-cleanup')
    settings([], 'exclude', SCHEMA)
    settings(1, 'idle-seconds', SCHEMA)
    folder = Path('excluded-empty').absolute()
    folder.mkdir()
    app = start('--new-document')
    keys('x')
    wait_for(lambda: catalog()['sessions'], 'unrelated draft')
    orphan = unused_recovery_file()
    recovery_preferences()
    keys('Alt_L+e')
    enter_path(folder)
    keys('Alt_L+a')
    wait_for_focused_xed(1, lambda title: title.startswith('*'), 'applied exclusion with no matches')
    assert orphan.exists()

    recovery_preferences()
    shot('cleanup-preferences')
    keys('Alt_L+r')
    wait_for_dialog('', 3)
    # Cleanup must already have finished before the first response.
    assert not orphan.exists() and payload(latest()['documents'][0]) == 'x'
    shot('cleanup-unused')
    keys('Return')
    wait_for_dialog('Recovery Preferences', 2)
    keys('Alt_L+r')
    wait_for_dialog('', 3)
    shot('cleanup-empty')
    keys('Return')
    wait_for_dialog('Recovery Preferences', 2)

    # Leave the exclusions text view, then tab past the enabled exclusion
    # button to Clean Unused Recovery Files. It reports both outcomes too.
    unused = [unused_recovery_file(), unused_recovery_file()]
    for outcome in ('removed', 'empty'):
        keys('Alt_L+e', 'Control_L+Tab', 'Tab', 'Return')
        wait_for_dialog('', 3)
        assert all(not item.exists() for item in unused)
        assert payload(latest()['documents'][0]) == 'x'
        shot('clean-unused-' + outcome)
        if outcome == 'removed':
            keys('Return')
            wait_for_dialog('Recovery Preferences', 2)
    close_cleanup_result()
    assert payload(latest()['documents'][0]) == 'x'
    quit_app(app)
    settings([], 'exclude', SCHEMA)
    print('privacy_cleanup passed', flush=True)


def privacy_live():
    fresh_store('privacy-live')
    settings([], 'exclude', SCHEMA)
    folder = Path('excluded-live').absolute()
    folder.mkdir()
    hidden = folder / 'secret-live.txt'
    hidden.write_text('unique-live-content\n')
    public = Path('public-live.txt')
    public.write_text('public\n')
    app = start(str(hidden), str(public))
    wait_for(lambda: hidden.name in windows()[0], 'first file')
    keys('End', 'x', 'Control_L+Alt_L+s')
    wait_for(lambda: 'Save Session As' in windows(), 'layout name')
    keys('a', 'Alt_L+y')
    wait_for(lambda: catalog()['named_save_history'], 'stored named layout')
    named = catalog()['named_save_history'][0]['session_id']
    settings(1, 'idle-seconds', SCHEMA)
    keys('y')
    wait_for(lambda: 'previous_draft' in latest()['documents'][0], 'two versions')
    before = catalog()
    orphan = unused_recovery_file()
    recovery_preferences()
    keys('Alt_L+e')
    enter_path(folder)
    keys('Alt_L+a')
    wait_for_dialog('', 3)
    shot('exclude-decision')
    keys('Escape')
    wait_for_dialog('Recovery Preferences', 2)
    assert catalog() == before
    keys('Alt_L+a')
    wait_for_dialog('', 3)
    keys('Alt_L+r')
    wait_for_dialog('Discard Stored Drafts?', 3)
    shot('exclude-drafts')
    keys('Escape')
    wait_for_dialog('Recovery Preferences', 2)
    assert catalog() == before
    keys('Alt_L+a')
    wait_for_dialog('', 3)
    keys('Alt_L+t')
    wait_for_focused_xed(1, lambda title: hidden.name in title, 'edited file focused after Keep')
    keys('End', 'j', 'Control_L+Alt_L+Page_Down', 'End', 'o')
    wait_for(lambda: any(d['modified'] and d['source_uri'] == public.absolute().as_uri()
                         for d in latest()['documents']), 'checkpoint after Keep Them')
    kept = next(d for d in latest()['documents'] if d['source_uri'] == hidden.as_uri())
    assert orphan.exists()
    assert payload(kept) == 'unique-live-contentxy'
    assert_scrubbed('unique-live-contentxyj')
    keys('Control_L+Alt_L+Page_Up')
    recovery_preferences()
    keys('Alt_L+r')
    wait_for_dialog('', 3)
    keys('Alt_L+r')
    wait_for_dialog('Discard Stored Drafts?', 3)
    keys('Alt_L+d')
    close_cleanup_result()
    assert not orphan.exists()
    assert len(latest()['documents']) == 1
    assert hidden.name in windows()[0] and windows()[0].startswith('*')
    assert len(catalog()['sessions'][named]['documents']) == 1
    assert_scrubbed(hidden.name, folder.name, 'unique-live-content')
    keys('End', 'z', 'Control_L+Alt_L+Page_Down', 'End', 'p')
    wait_for(lambda: payload(latest()['documents'][0]) == 'publicop', 'new covered checkpoint')
    keys('Control_L+Alt_L+Page_Up', 'Control_L+w')
    wait_for(lambda: len(windows()) == 2, 'normal unsaved prompt')
    keys('Escape', 'Control_L+q')
    wait_for(lambda: len(windows()) == 2, 'uncovered quit prompt')
    keys('Escape', 'Control_L+s')
    wait_for(lambda: hidden.read_text() == 'unique-live-contentxyjz\n', 'open edits retained')
    quit_app(app)
    assert_scrubbed(hidden.name, folder.name, 'unique-live-content')
    settings([], 'exclude', SCHEMA)
    print('privacy_live passed', flush=True)


def privacy_lease():
    fresh_store('privacy-lease')
    settings([], 'exclude', SCHEMA)
    folder = Path('excluded-busy').absolute()
    folder.mkdir()
    private = folder / 'busy-file.txt'
    private.write_text('busy-marker\n')
    app = start(str(private))
    keys('End', 'x')
    quit_app(app)
    first = latest()
    sid = first['session_id']
    with (store / 'locks' / first['window_id']).open() as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        app = start('--new-document')
        recovery_preferences()
        keys('Alt_L+e')
        enter_path(folder)
        keys('Alt_L+a')
        wait_for_dialog('', 3)
        shot('exclusion-busy')
        keys('Alt_L+r')
        wait_for_dialog('Discard Stored Drafts?', 3)
        keys('Alt_L+d')
        wait_for_dialog('', 3)
        shot('exclusion-incomplete')
        keys('Return')
        wait_for(lambda: len(windows()) == 1, 'return after incomplete cleanup')
        assert payload(catalog()['sessions'][sid]['documents'][0]) == 'busy-markerx'
    recovery_preferences()
    keys('Alt_L+r')
    wait_for_dialog('', 3)
    keys('Alt_L+r')
    wait_for_dialog('Discard Stored Drafts?', 3)
    keys('Alt_L+d')
    close_cleanup_result()
    assert sid not in catalog()['sessions']
    quit_app(app)
    assert_scrubbed(private.name, folder.name, 'busy-marker')
    settings([], 'exclude', SCHEMA)
    print('privacy_lease passed', flush=True)


def privacy_aside():
    fresh_store('privacy-aside')
    settings([], 'exclude', SCHEMA)
    alias = Path('alias-for-exclusion').absolute()
    folder = Path('excluded-aside').absolute()
    folder.mkdir()
    alias.symlink_to(folder, target_is_directory=True)
    private = alias / 'aside-file.txt'
    private.write_text('aside-marker\n')
    app = start(str(private))
    keys('End', 'x', 'Control_L+n', 'k')
    quit_app(app)
    first = latest()
    app = start('--new-document')
    recovery_preferences()
    keys('Alt_L+e')
    enter_path(folder)
    keys('Alt_L+a')
    wait_for_dialog('', 3)
    keys('Alt_L+t')
    # Keep closes both dialogs before the window manager returns focus.
    # Sending Ctrl+Q during that gap can leave the clean window open.
    wait_for_focused_xed(1, lambda title: title.startswith('Unsaved'), 'editor focus after Keep')
    quit_app(app)
    assert payload(catalog()['sessions'][first['session_id']]['documents'][0]) == 'aside-markerx'
    app = start()
    wait_for(lambda: catalog()['sessions'][first['session_id']]['set_aside'], 'set-aside original')
    assert [payload(d) for d in latest()['documents']] == ['k']
    recovery_preferences()
    keys('Alt_L+r')
    wait_for_dialog('', 3)
    keys('Alt_L+r')
    wait_for_dialog('Discard Stored Drafts?', 3)
    keys('Alt_L+d')
    close_cleanup_result()
    cleaned = catalog()['sessions'][first['session_id']]
    assert len(cleaned['documents']) == 1
    assert cleaned['set_aside'] and payload(cleaned['documents'][0]) == 'k'
    assert_scrubbed(alias.name, private.name, 'aside-marker')
    quit_app(app)
    app = start('--new-document')
    ordered = sorted(catalog()['sessions'].values(), key=lambda s: s['saved_at'], reverse=True)
    index = next(i for i, s in enumerate(ordered) if s['session_id'] == first['session_id'])
    open_first(2, index)
    wait_for(lambda: not catalog()['sessions'][first['session_id']]['set_aside'], 'open cleaned original')
    wait_for_focused_xed(1, lambda title: title.startswith('*'), 'focus on cleaned original')
    keys('End', 'v')
    quit_app(app)
    assert latest()['session_id'] == first['session_id'] and payload(latest()['documents'][0]) == 'kv'
    assert_scrubbed(alias.name, private.name, 'aside-marker')
    settings([], 'exclude', SCHEMA)
    print('privacy_aside passed', flush=True)


def show_revert(shortcut='Control_L+Alt_L+r'):
    keys(shortcut)
    wait_for_dialog('Revert Unsaved Files', 2)


def revert_excluded():
    for kind in ('rule', 'tab'):
        fresh_store('revert-excluded-' + kind)
        folder = Path('private-' + kind).resolve()
        folder.mkdir()
        hidden = folder / 'hidden.txt'
        ordinary = Path('ordinary.txt').resolve()
        hidden.write_text('private-base\n')
        ordinary.write_text('ordinary\n')
        settings([str(folder)] if kind == 'rule' else [], 'exclude', SCHEMA)
        settings(1, 'idle-seconds', SCHEMA)
        app = start(str(hidden), str(ordinary))
        keys('End', 'x', 'Control_L+Alt_L+Page_Down', 'End', 'y', 'Control_L+Alt_L+Page_Up')
        wait_for(lambda: catalog()['sessions'] and latest()['documents'][-1].get('draft_object'),
                 'covered edits checkpointed')
        if kind == 'tab':
            keys('End', 'z')
            wait_for(lambda: 'previous_draft' in latest()['documents'][0], 'two private versions')
            assert payload(latest()['documents'][0]) == 'private-basexz'
            settings(120, 'idle-seconds', SCHEMA)
            keys('Alt_L+t', 'End', 'Return')  # Tools → Toggle Recovery for This Tab
        # No further edits or timer checkpoint should be necessary.
        catalogs = [store / name for name in ('catalog.json', 'catalog.previous.json')]
        wait_for(lambda: all(hidden.name not in f.read_text() for f in catalogs) and
                 len(list((store / 'objects').iterdir())) == 2, 'private tab and its objects removed')
        assert {p.read_text() for p in (store / 'objects').iterdir()} == {'ordinary', 'ordinaryy'}
        assert [d['source_uri'] for d in latest()['documents']] == [ordinary.as_uri()]
        show_revert()
        shot('excluded-mixed-' + kind)
        keys('Home', 'space', 'Alt_L+r')  # The first row stays disabled.
        wait_for(lambda: not latest()['documents'][0]['modified'], 'ordinary file reverted')
        wait_for_focused_xed(1, lambda title: hidden.name in title and title.startswith('*'), 'excluded edits kept')
        keys('Control_L+Alt_L+r')
        wait_for_dialog('', 2)  # Explanation, never an all-disabled checklist.
        shot('excluded-only-' + kind)
        keys('Return')
        wait_for(lambda: len(windows()) == 1, 'explanation closed')
        assert hidden.read_text() == 'private-base\n' and ordinary.read_text() == 'ordinary\n'
        if kind == 'tab':
            keys('Alt_L+t', 'End', 'Return')
            quit_app(app)
            assert payload(latest()['documents'][0]) == 'private-basexz'
        else:
            app.kill()
            app.wait(timeout=5)
    settings([], 'exclude', SCHEMA)
    print('revert_excluded passed', flush=True)


def revert_mixed():
    fresh_store('revert-mixed')
    files = [Path(name + '.txt').resolve() for name in ('local', 'conflict', 'missing', 'unreadable', 'uncertain')]
    for path in files:
        path.write_text('base\n')
    app = start(*map(str, files))
    for i, path in enumerate(files):
        if i:
            keys('Control_L+Alt_L+Page_Down')
        wait_for(lambda: path.name in windows()[0], 'editing ' + path.name)
        keys('End', 'x')
    keys('Control_L+n', 'd')
    quit_app(app)
    before = latest()
    assert [payload(d) for d in before['documents']] == ['basex'] * 5 + ['d']
    fixture = catalog()
    uncertain = fixture['sessions'][before['session_id']]['documents'][4]
    uncertain['uncertain'] = True  # Readable file, unverified original base.
    write_fixture(fixture)
    files[1].write_text('else\n')
    files[2].unlink()
    files[3].unlink()
    files[3].mkdir()  # Unreadable even when the test runs as root.
    app = start()
    keys('End', 'y')
    show_revert('Alt_L+u')  # Combined resume summary.
    shot('revert-defaults')
    keys('Alt_L+r')
    wait_for(lambda: latest()['generation'] > before['generation'] and
             not latest()['documents'][0]['modified'], 'immediate revert checkpoint')
    after = latest()
    assert after['session_id'] == before['session_id']
    assert after['active_document_id'] == before['active_document_id']
    assert [d['document_id'] for d in after['documents']] == [d['document_id'] for d in before['documents']]
    local, conflict, missing, unreadable, unverified, draft = after['documents']
    for doc, path in zip((local, conflict), files):
        assert not doc['modified'] and 'draft_object' not in doc and 'previous_draft' not in doc
        assert not doc.get('detached') and doc['source_uri'] == path.as_uri()
        assert doc['source_sha256'] == hashlib.sha256(path.read_bytes()).hexdigest()
    assert [missing['source_status'], unreadable['source_status']] == ['missing', 'unreadable']
    assert unverified['uncertain'] and unverified['source_uri'] == files[4].as_uri()
    assert [payload(d) for d in (missing, unreadable, unverified, draft)] == ['basex'] * 3 + ['dy']
    keys(*['Control_L+Alt_L+Page_Up'] * 4, 'End', 'z')
    quit_app(app)
    resumed = latest()['documents'][1]
    assert payload(resumed) == 'elsez' and payload(resumed, 'base') == 'else'
    assert 'previous_draft' not in resumed and files[1].read_text() == 'else\n'
    print('revert_mixed passed', flush=True)


def revert_choice():
    fresh_store('revert-choice')
    path = Path('working.txt').resolve()
    path.write_text('base\n')
    app = start(str(path))
    keys('End', 'x', 'Control_L+n', 'n', 'Control_L+Alt_L+s')
    wait_for(lambda: 'Save Session As' in windows(), 'named layout')
    keys('a', 'Alt_L+y')
    wait_for(lambda: catalog()['named_save_history'], 'saved layout')
    quit_app(app)
    named = catalog()['sessions'][catalog()['named_save_history'][0]['session_id']]
    app = start()
    keys('End', 'b', 'Control_L+Alt_L+Page_Up', 'End', 'y')
    before = latest()
    show_revert()
    keys('Home', 'space', 'Alt_L+r')
    assert 'Revert Unsaved Files' in windows()  # No checks, no confirmation.
    shot('revert-none')
    keys('Down', 'space', 'Up', 'space')
    shot('revert-both')
    keys('Escape')
    assert latest() == before
    show_revert()
    keys('End', 'space')
    path.unlink()  # The source disappears after the user reviews the choices.
    keys('Alt_L+r')
    wait_for(lambda: len(latest()['documents']) == 1, 'discard and failed reload checkpoint')
    wait_for(lambda: len(windows()) == 2 and 'Revert Unsaved Files' not in windows(), 'failure details')
    shot('revert-failed')
    keys('Return')
    kept = latest()['documents'][0]
    assert payload(kept) == 'basexy' and payload(kept, 'base') == 'base'
    assert kept['source_uri'] == path.as_uri() and not path.exists()
    keys('Control_L+n', 'd')
    show_revert()
    keys('Home', 'space', 'End', 'space')
    shot('revert-draft')
    keys('Alt_L+d')
    wait_for(lambda: len(windows()) == 1, 'discard draft only')
    quit_app(app)
    assert [payload(d) for d in latest()['documents']] == ['basexy']
    assert catalog()['sessions'][named['session_id']] == named and payload(named['documents'][1]) == 'n'
    print('revert_choice passed', flush=True)


def revert_changed():
    fresh_store('revert-changed')
    path = Path('changed.txt')
    path.write_text('base\n')
    app = start(str(path))
    keys('End', 'x')
    show_revert()
    stat = path.stat()
    path.write_text('else\n')
    os.utime(path, ns=(stat.st_atime_ns, stat.st_mtime_ns))
    keys('Alt_L+r')
    wait_for(lambda: len(windows()) == 2 and 'Revert Unsaved Files' not in windows(), 'disk change warning')
    shot('revert-changed')
    keys('Return')
    quit_app(app)
    doc = latest()['documents'][0]
    assert payload(doc) == 'basex' and payload(doc, 'base') == 'base'
    assert path.read_text() == 'else\n'
    app = start()
    wait_for(lambda: 'Conflict' in windows()[0], 'detached conflict')
    keys('Home', 'Right', 'y')
    show_revert()
    keys('Alt_L+r')
    wait_for(lambda: not latest()['documents'][0]['modified'], 'clean replacement')
    assert latest()['active_document_id'] == doc['document_id']
    assert latest()['documents'][0]['cursor_offset'] == 2
    keys('z')
    quit_app(app)
    assert payload(latest()['documents'][0]) == 'elzse'
    assert path.read_text() == 'else\n'
    print('revert_changed passed', flush=True)


def revert_bom():
    fresh_store('revert-bom')
    path = Path('bom.txt')
    path.write_bytes(b'base\n')
    app = start(str(path))
    keys('End', 'x')
    quit_app(app)
    original = latest()['documents'][0]
    assert payload(original) == 'basex' and not original['bom']
    # A different editor adds a BOM before the user reviews the conflict.
    disk = b'\xef\xbb\xbfelse\r\n'
    path.write_bytes(disk)
    app = start()
    wait_for(lambda: 'Conflict' in windows()[0], 'conflict with new BOM')
    show_revert()
    keys('Alt_L+r')
    wait_for(lambda: not latest()['documents'][0]['modified'], 'revert to file with new BOM')
    clean = latest()['documents'][0]
    assert clean['document_id'] == original['document_id'] and not clean['uncertain']
    assert clean['source_sha256'] == hashlib.sha256(disk).hexdigest()
    assert clean['bom'] and clean['newline'] == 'CRLF'
    keys('Control_L+End', 'y')
    quit_app(app)
    edited = latest()['documents'][0]
    base = '\ufeffelse' if clean.get('bom_in_buffer') else 'else'
    assert payload(edited, 'base') == base and payload(edited) == base + 'y'
    assert 'previous_draft' not in edited and path.read_bytes() == disk
    print('revert_bom passed', flush=True)


def revert_lines():
    for name, ending in [('crlf', b'\r\n'), ('lf', b'\n')]:
        fresh_store('revert-' + name)
        path = Path(name + '.txt')
        original = b'base' + ending + b'second' + ending
        path.write_bytes(original)
        app = start(str(path))
        keys('Control_L+Home', 'End', 'x')
        show_revert()
        keys('Alt_L+r')
        wait_for(lambda: catalog()['sessions'] and not latest()['documents'][0]['modified'],
                 'reverted ' + name)
        clean = latest()['documents'][0]
        keys('z', 'Control_L+s')
        wait_for(lambda: not windows()[0].startswith('*'), 'saved ' + name)
        assert path.read_bytes() == b'basez' + ending + b'second' + ending, path.read_bytes()
        assert (clean['cursor_offset'], clean['selection_bound']) == (4, 4)
        # Selection endpoints in a clean session can also become invalid
        # when a line is shortened externally before the next launch.
        keys('Shift_L+Left')
        quit_app(app)
        if name == 'crlf':
            saved = latest()['documents'][0]
            assert (saved['cursor_offset'], saved['selection_bound']) == (4, 5)
            path.write_bytes(original)
            app = start()
            keys('k', 'Control_L+s')
            wait_for(lambda: not windows()[0].startswith('*'), 'saved after resume')
            quit_app(app)
            assert path.read_bytes() == b'basek\r\nsecond\r\n', path.read_bytes()
    print('revert_lines passed', flush=True)


def revert_repeat():
    fresh_store('revert-repeat')
    path = Path('repeat.txt')
    path.write_text('base\n')
    app = start(str(path))
    keys('End', 'x')
    show_revert()
    # Hold the final checkpoint while the reloaded tab is already editable.
    writer = store / 'locks/writer'
    with writer.open('r') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        keys('Alt_L+r')
        wait_for_focused_xed(1, lambda t: path.name in t and not t.startswith('*'), 'reloaded file')
        wait_for(lambda: holds_open(app, writer), 'post-revert checkpoint at writer lock')
        keys('Control_L+Alt_L+r', 'Control_L+Alt_L+r', 'End', 'y')
        wait_for_focused_xed(1, lambda t: t.startswith('*'), 'edit after repeat requests')
    wait_for_dialog('Revert Unsaved Files', 2)
    # Both tab removal and reconciliation can commit. The second write
    # may already include the new edit when the next checklist appears.
    current = latest()
    clean = current['documents'][0]
    if clean['modified']:
        assert payload(clean) == 'basey' and 'previous_draft' not in clean
        previous = json.loads((store / 'catalog.previous.json').read_text())
        clean = previous['sessions'][current['session_id']]['documents'][0]
    assert not clean['modified'] and 'draft_object' not in clean
    keys('Escape')
    wait_for_focused_xed(1, lambda t: t.startswith('*'), 'one fresh review cancelled')
    quit_app(app)
    doc = latest()['documents'][0]
    assert doc['document_id'] == clean['document_id']
    assert payload(doc, 'base') == 'base' and payload(doc) == 'basey'
    assert path.read_text() == 'base\n'
    print('revert_repeat passed', flush=True)


def revert_pending_edit():
    # Hold a paste request until the user has reviewed the scratchpad.
    fresh_store('revert-paste')
    app = start()
    keys('a')
    owner = screen.screen().root.create_window(0, 0, 1, 1, 0, X.CopyFromParent)
    owner.set_selection_owner(screen.intern_atom('CLIPBOARD'), X.CurrentTime)
    screen.sync()
    keys('Control_L+v')
    show_revert()
    keys('space')

    def deliver():
        while screen.pending_events():
            req = screen.next_event()
            if req.type != X.SelectionRequest:
                continue
            prop = req.property
            utf8 = screen.intern_atom('UTF8_STRING')
            if req.target == screen.intern_atom('TARGETS'):
                req.requestor.change_property(prop, screen.intern_atom('ATOM'), 32, [utf8])
            elif req.target == utf8:
                req.requestor.change_property(prop, utf8, 8, b'bc')
            else:
                prop = X.NONE
            req.requestor.send_event(event.SelectionNotify(time=req.time, requestor=req.requestor,
                                                           selection=req.selection, target=req.target,
                                                           property=prop))
            screen.sync()
            if req.target == utf8:
                return True
        return False

    wait_for(deliver, 'paste while checklist is open')
    keys('Alt_L+d')
    wait_for(lambda: len(windows()) == 2 and 'Revert Unsaved Files' not in windows(), 'working edit warning')
    shot('revert-paste')
    keys('Return')
    owner.destroy()
    screen.sync()
    assert payload(latest()['documents'][0]) == 'abc'
    show_revert()
    # Alt+D must work even before the next GTK idle after the label change.
    send_key('space')
    send_key('Alt_L+d')
    wait_for(lambda: not any(s['documents'] for s in catalog()['sessions'].values()), 'last draft removed')
    quit_app(app)
    print('revert_pending_edit passed', flush=True)


def scratchpad_term():
    for named in (False, True):
        fresh_store('scratchpad-term-' + str(named))
        settings(1, 'idle-seconds', SCHEMA)
        app = start()
        keys('a')
        if named:
            save_layout('p')
        wait_for(lambda: catalog()['sessions'] and payload(latest()['documents'][0]) == 'a',
                 'first scratchpad checkpoint')
        first = latest()
        keys('b')
        wait_for(lambda: payload(latest()['documents'][0]) == 'ab', 'second scratchpad checkpoint')
        keys('c')
        app.terminate()
        assert app.wait(timeout=4) == -signal.SIGTERM
        wait_for(lambda: not existing_xed(), 'SIGTERM exit')
        saved = latest()
        assert saved['session_id'] == first['session_id'] and saved['closed_at'] is None
        assert len(saved['documents']) == 1
        doc = saved['documents'][0]
        assert payload(doc) == 'abc' and payload(doc['previous_draft']) == 'ab'
        app = start()
        wait_for(lambda: len(windows()) == 1 and windows()[0].startswith('*'), 'one recovered window')
        shot('scratchpad-term-' + str(named))
        keys('End', 'd')
        quit_app(app)
        assert len(latest()['documents']) == 1 and payload(latest()['documents'][0]) == 'abcd'
        assert latest()['documents'][0]['document_id'] == doc['document_id']
        assert latest()['session_id'] == saved['session_id']
    print('scratchpad_term passed', flush=True)


def manager_append(kind, index):
    select_first(kind, index)
    keys('Alt_L+a')
    wait_for(lambda: 'Manage Sessions' not in windows(), 'Append accepted')


def manager_self():
    fresh_store('manager-self')
    path = Path('project', 'notes.txt').resolve()
    path.parent.mkdir()
    path.write_text('base\n')
    app = start(str(path))
    keys('End', 'a', 'Control_L+n', 'b', 'Control_L+Alt_L+s')
    wait_for(lambda: 'Save Session As' in windows(), 'save layout with scratchpad')
    keys('p', 'Alt_L+y')
    wait_for(lambda: catalog()['named_save_history'], 'paired layout and checkpoint')
    original = latest()
    grouped_manager()
    keys('Down', 'Right')  # This window, expanded
    shot('own-checkpoint')
    keys('Return', 'Alt_L+a')
    time.sleep(.3)  # Let GTK dispatch the mnemonic.
    assert 'Manage Sessions' in windows(), 'Open and Append disabled on This window'
    keys('Escape')
    quit_app(app)
    assert [d['document_id'] for d in latest()['documents']] == [
        d['document_id'] for d in original['documents']]
    assert [payload(d) for d in latest()['documents']] == ['basea', 'b']
    assert path.read_text() == 'base\n'
    # The current name is a separate snapshot. Its scratchpad is eligible
    # for an explicit append even if its text matches an open draft.
    app = start()
    wait_for(lambda: len(windows()) == 1 and windows()[0].startswith('*'), 'resumed scratchpad')
    resumed = windows()[0]
    manager_append(1, 0)
    # The manager closes before the worker has read the copy. Quitting in
    # between correctly leaves it in the layout alone.
    # The title can change before focus returns from the manager.
    # Sending Ctrl+Q then can leave the editor open.
    wait_for_focused_xed(1, lambda title: title.startswith('*') and title != resumed,
                         'focus on the appended scratchpad')
    quit_app(app)
    file, first, second = latest()['documents']
    assert payload(file) == 'basea' and payload(first) == payload(second) == 'b'
    assert first['document_id'] != second['document_id']
    print('manager_self passed', flush=True)


def append_save_as():
    fresh_store('append-save-as')
    path = Path('notes.v1.txt').resolve()
    path.write_text('base\n')
    app = start(str(path))
    keys('End', 'a')
    quit_app(app)
    app = start(str(path))
    manager_append(2, 0)
    wait_for(lambda: 'Appended copy' in windows()[0], 'detached copy to save separately')
    keys('Control_L+Shift_L+s')
    wait_for(lambda: len(windows()) == 2, 'Save As chooser')
    shot('copy-suggestion')
    keys('Return')
    copy = Path('notes.v1 (copy).txt').resolve()
    wait_for(lambda: copy.exists() and copy.read_text() == 'basea\n', 'suggested copy name')
    # The copy can be complete on disk while Xed still shows the modified
    # appended tab or the chooser is handing focus back to the editor.
    wait_for_focused_xed(1, lambda title: title.startswith(copy.name), 'focused, clean Save As copy')
    quit_app(app)
    first, second = latest()['documents']
    assert first['source_uri'] == path.as_uri()
    # GIO and pathlib escape parentheses differently.
    assert unquote(second['source_uri']) == unquote(copy.as_uri())
    assert not second.get('appended_copy') and path.read_text() == 'base\n'
    print('append_save_as passed', flush=True)


def append_drafts():
    fresh_store('append-store')
    path = Path('versions.txt').resolve()
    path.write_text('base\n')
    app = start(str(path))
    keys('End', 'x', 'Control_L+Alt_L+s')
    wait_for(lambda: 'Save Session As' in windows(), 'source layout')
    keys('s', 'Alt_L+y')
    wait_for(lambda: catalog()['named_save_history'], 'source saved')
    quit_app(app)
    source = latest()
    sid = source['session_id']
    settings(1, 'idle-seconds', SCHEMA)
    app = start(str(path))
    keys('End', 'x', 'Control_L+Alt_L+s')
    wait_for(lambda: 'Save Session As' in windows(), 'destination layout')
    keys('t', 'Alt_L+y')
    wait_for(lambda: len(catalog()['named_save_history']) == 2, 'destination saved')
    dest = latest()
    events = catalog()['named_save_history']
    assert dest['current_session_id'] != source['current_session_id']
    # A named file is just a reference. An identical recovery draft
    # can be skipped only after verifying its base, text and save format.
    for kind, letter in [(1, 'q'), (2, 'y')]:
        manager_append(kind, 1)
        keys('End', letter)
        wait_for(lambda: payload(latest()['documents'][0]) == 'basex' + letter, 'original tab still active')
        assert len(latest()['documents']) == 1
        if kind == 1:
            keys('BackSpace')
            wait_for(lambda: payload(latest()['documents'][0]) == 'basex', 'restore identical text')
    # A live source can be copied, never claimed or changed.
    with (store / 'locks' / source['window_id']).open() as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        manager_append(2, 1)
        wait_for(lambda: 'Appended copy' in windows()[0], 'distinct copy')
        shot('appended-copy')
        keys('End', 'z')
        wait_for(lambda: len(latest()['documents']) == 2, 'both versions checkpointed')
        keys('Control_L+s')
        wait_for(lambda: len(windows()) == 2, 'explicit replacement choice')
        shot('append-confirm')
        keys('Escape')
        quit_app(app)
    paired = latest()
    assert catalog()['sessions'][sid] == source
    assert catalog()['named_save_history'] == events
    for key in ('session_id', 'window_id', 'current_session_id', 'opened_from'):
        assert paired[key] == dest[key]
    first, copy = paired['documents']
    assert first['document_id'] == dest['documents'][0]['document_id']
    assert copy['document_id'] not in (first['document_id'], source['documents'][0]['document_id'])
    assert copy['appended_copy'] and copy['detached']
    assert first['source_uri'] == copy['source_uri'] == path.as_uri()
    assert payload(first, 'base') == payload(copy, 'base') == 'base'
    assert payload(first) == 'basexy' and payload(copy) == 'basexz'
    assert path.read_text() == 'base\n'
    app = start()
    wait_for(lambda: 'Appended copy' in windows()[0], 'detached after restart')
    # Save the first version. The second must compare against its own base.
    keys('Control_L+Alt_L+Page_Up', 'Control_L+s')
    wait_for(lambda: path.read_text() == 'basexy\n', 'saved first version')
    keys('Control_L+Alt_L+Page_Down')
    wait_for(lambda: 'Conflict' in windows()[0], 'append sees a different disk version')
    keys('Control_L+s')
    wait_for(lambda: len(windows()) == 2, 'review the second version')
    keys('Left', 'Left', 'Return')
    wait_for(lambda: len(windows()) == 2, 'replacement confirmation')
    shot('append-replace')
    path.write_text('newer\n')
    keys('Left', 'Return')
    wait_for(lambda: len(windows()) == 2, 'save-time recheck')
    shot('append-rechecked')
    keys('Return')
    quit_app(app)
    assert path.read_text() == 'newer\n'
    assert payload(latest()['documents'][1]) == 'basexz'
    # A fresh decision can succeed. Only the confirmed copy closes.
    app = start()
    wait_for(lambda: 'Appended copy' in windows()[0], 'still detached after failed replacement')
    keys('Control_L+s')
    wait_for(lambda: len(windows()) == 2, 'another review')
    keys('Left', 'Left', 'Return', 'Left', 'Return')
    wait_for(lambda: path.read_text() == 'basexz\n' and len(windows()) == 1 and
             'Appended copy' not in windows()[0], 'checked replacement and copy closure')
    quit_app(app)
    assert len(latest()['documents']) == 1
    assert latest()['documents'][0]['document_id'] == first['document_id']
    assert catalog()['sessions'][sid]['documents'] == source['documents']
    print('append_drafts passed', flush=True)


def append_named():
    fresh_store('append-named')
    path, later = (Path(n).resolve() for n in ('original.txt', 'later.txt'))
    for file in (path, later):
        file.write_text('base\n')
    app = start(str(path), str(later))
    if later.name in windows()[0]:
        keys('Control_L+Alt_L+Page_Up')
    wait_for(lambda: path.name in windows()[0], 'first source')
    keys('End', 'x', 'Control_L+Alt_L+Page_Down', 'End', 'y')
    quit_app(app)
    source = latest()
    assert [payload(d) for d in source['documents']] == ['basex', 'basey']
    app = start(str(path))
    manager_append(2, 0)
    wait_for(lambda: later.name in windows()[0], 'second source loaded')
    keys('Control_L+Alt_L+Page_Up')
    wait_for(lambda: 'Appended copy' in windows()[0], 'appended version to save')
    keys('Control_L+Alt_L+Page_Down', 'Control_L+n', 'n')
    # Cancel, then race the checked write. Neither attempt may count a
    # tab as saved or advance to the second file. Finally accept a retry.
    for action in ('cancel', 'changed', 'replace'):
        keys('Control_L+Alt_L+s')
        wait_for(lambda: 'Save Session As' in windows(), 'save appended layout')
        keys('a', 'Alt_L+f')
        wait_for(lambda: len(windows()) == 2 and 'Save Session As' not in windows(), 'review copy')
        keys('Left', 'Left', 'Return')
        wait_for(lambda: len(windows()) == 2, 'confirm replacement')
        if action == 'cancel':
            keys('Escape')
        else:
            if action == 'changed':
                path.write_text('external\n')
            keys('Left', 'Return')
            if action == 'replace':
                break
            wait_for(lambda: len(windows()) == 2, 'write refused after external change')
            keys('Return')
        wait_for(lambda: len(windows()) == 2, 'layout unchanged notice')
        keys('Return')
        wait_for(lambda: len(windows()) == 1 and 'Appended copy' in windows()[0], 'copy retained')
        assert not catalog()['named_save_history']
        assert path.read_text() == ('base\n' if action == 'cancel' else 'external\n')
        assert later.read_text() == 'base\n'
    wait_for(lambda: path.read_text() == 'basex\n', 'confirmed write')
    wait_for(lambda: len(catalog()['named_save_history']) == 1, 'named save after copy closure')
    assert later.read_text() == 'basey\n'
    data = catalog()
    layout = data['sessions'][data['named_save_history'][0]['session_id']]
    working = latest()
    assert working['current_session_id'] == layout['session_id']
    assert working['generation'] == layout['generation']
    for record in (layout, working):
        first, second, note = record['documents']
        assert first['source_uri'] == path.as_uri() and second['source_uri'] == later.as_uri()
        assert 'draft_object' not in first and 'draft_object' not in second
        assert payload(note) == 'n'
    assert data['sessions'][source['session_id']] == source
    quit_app(app)
    print('append_named passed', flush=True)


def manager_busy():
    for append in (False, True):
        path = Path('requested.txt').resolve()
        path.write_text('hello\n')
        fresh_store('busy-' + str(append), [['Request', path.as_uri()]])
        settings(1, 'idle-seconds', SCHEMA)
        app = start('--new-document')
        caller = existing_xed()
        writer = store / 'locks/writer'
        with writer.open('r') as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            keys('x')
            wait_for(lambda: holds_open(app, writer), 'invoking window writing')
            if append:
                manager_append(1, 0)
            else:
                open_first()
        if not append:
            wait_for_xed(caller)
        wait_for_focused_xed(1 if append else 2, lambda title: path.name in title,
                             'focus on requested file after ' + ('Append' if append else 'Open'))
        keys('End', 'y')
        if not append:
            keys('Control_L+q')
            wait_for(lambda: existing_xed() == caller, 'only one new window')
        quit_app(app)
        sessions = [s for s in catalog()['sessions'].values() if s['type'] == 'automatic']
        assert len(sessions) == (1 if append else 2)
        drafts = sorted(payload(d) for s in sessions for d in s['documents'])
        assert drafts == ['helloy', 'x'], ('Append' if append else 'Open', drafts)
        assert path.read_text() == 'hello\n'
    print('manager_busy passed', flush=True)


def grouped_manager():
    settings(0, 'filter', SCHEMA)
    settings('true', 'group', SCHEMA)
    keys('Control_L+Alt_L+m')
    wait_for(lambda: 'Manage Sessions' in windows(), 'grouped manager')
    for _ in range(6):
        keys('Tab')
    keys('Home', 'Down')  # group heading, then its leading layout


def readme_screenshot():
    # Optional, for docs/images. The window shows full paths, so use a neutral
    # folder on the root disk instead of the lab inside someone's home.
    from PIL import Image
    folder = Path('/var/tmp/projects')
    folder.mkdir(mode=0o700)
    try:
        fresh_store('readme-store')
        for name, files, text, edit in (
                ('Website', ('index.html', 'style.css'), 'Example\n', 'x'),
                ('Recipes', ('bread.txt', 'soup.txt'), '500 g flour\n350 ml water\n10 g salt\n', '5 g yeast')):
            paths = [folder / file for file in files]
            for path in paths:
                path.write_text(text)
            app = start(*map(str, paths))
            wait_for(lambda: files[-1] in windows()[0] or files[0] in windows()[0], 'example files')
            keys('Control_L+Alt_L+s')
            wait_for(lambda: 'Save Session As' in windows(), 'example name')
            before = len(catalog()['named_save_history'])
            keys('Shift_L+' + name[0].lower(), *name[1:], 'Return')
            wait_for(lambda: len(catalog()['named_save_history']) == before + 1, 'example session')
            keys('Control_L+End', 'Return', *('space' if key == ' ' else key for key in edit))
            quit_app(app)
        app = start('--new-document')
        grouped_manager()
        # Preview the unsaved file below the layout and its two files.
        keys('Alt_L+e')
        time.sleep(.3)  # Let GTK activate the mnemonic button.
        show_preview()
        keys(*['Down'] * 4)
        time.sleep(.5)
        shot('manage-sessions')
        image = Image.open('manage-sessions.png')
        image.crop(image.getbbox()).save('manage-sessions.png', optimize=True)
        print(Path('manage-sessions.png').resolve(), flush=True)
        keys('Escape')
        quit_app(app)
        settings('false', 'preview', SCHEMA)
    finally:
        shutil.rmtree(folder)


def manager_pair():
    fresh_store('pair-store')
    app = start('--new-document')
    keys('a')
    save_layout('p')
    keys('b')
    quit_app(app)
    prior = latest()
    app = start('--new-document')
    open_first()
    wait_for(lambda: 'Unsaved Work' in windows(), 'choice')
    keys('Alt_L+s')
    wait_for(lambda: len(windows()) == 1 and windows()[0].startswith('*'), 'open saved')
    keys('End', 'c')
    quit_app(app)
    newer = latest()
    assert payload(newer['documents'][0]) == 'ac'
    earlier = catalog()['sessions'][prior['session_id']]
    assert earlier['set_aside'] and payload(earlier['documents'][0]) == 'ab'
    layout_id = newer['current_session_id']
    layout = catalog()['sessions'][layout_id]
    app = start('--new-document')
    grouped_manager()
    shot('paired-collapsed')
    keys('Alt_L+e')
    time.sleep(.3)  # Let GTK activate the mnemonic button.
    shot('paired-expanded')
    keys('Alt_L+c')
    time.sleep(.3)
    # Both pending rows stay visible even with the layout collapsed.
    keys('Down', 'Down', 'Return')
    wait_for(lambda: len(windows()) == 1 and windows()[0].startswith('*') and
             catalog()['sessions'][earlier['session_id']]['closed_at'] is None, 'resumed set-aside row')
    keys('End', 'd')
    quit_app(app)
    assert latest()['session_id'] == earlier['session_id'] and payload(latest()['documents'][0]) == 'abd'
    app = start('--new-document')
    grouped_manager()
    keys('Down', 'Alt_L+d')
    wait_for(lambda: len(windows()) == 3, 'discard only selected recovery')
    shot('paired-delete')
    keys('Left', 'Return')
    wait_for(lambda: earlier['session_id'] not in catalog()['sessions'], 'one recovery deleted')
    keys('Escape')
    quit_app(app)
    assert catalog()['sessions'][layout_id] == layout
    assert catalog()['sessions'][newer['session_id']] == newer
    print('manager_pair passed', flush=True)


def clipboard_reader():
    # Another X client, so this reads what any application would paste.
    root = screen.screen().root
    reader = root.create_window(0, 0, 1, 1, 0, X.CopyFromParent)
    clipboard = screen.intern_atom('CLIPBOARD')
    utf8 = screen.intern_atom('UTF8_STRING')

    def read():
        reader.delete_property(utf8)
        reader.convert_selection(clipboard, utf8, utf8, X.CurrentTime)
        screen.sync()
        wait_for(lambda: reader.get_full_property(utf8, utf8) is not None, 'clipboard text')
        return reader.get_full_property(utf8, utf8).value.decode()

    return reader, read


def manager_paths():
    files = [Path(name).resolve() for name in ['café & notes.txt', 'second #2.txt', 'other.txt']]
    for path in files:
        path.write_text('example\n')
    remote = 'sftp://user:password@example.invalid/file?secret=1'
    fresh_store('paths-store', [['A', files[0].as_uri(), files[1].as_uri(), remote, files[2].as_uri()]])
    settings(2, 'order', SCHEMA)
    settings('false', 'descending', SCHEMA)
    app = start(str(files[2]))
    keys('Control_L+n', 'x', 'Control_L+Alt_L+s')
    wait_for_dialog('Save Session As', 2)
    keys('b', 'Return')
    wait_for(lambda: catalog()['named_save_history'], 'layout with scratchpad')
    select_first()
    reader, read_clipboard = clipboard_reader()

    def check_paths(*paths):
        text = read_clipboard()
        assert text == '\n'.join(map(str, paths)), text

    # Collapsed session, individual file, reverse range, parent plus child.
    safe = 'sftp://example.invalid/file'
    keys('Control_L+c')
    check_paths(*files[:2], safe, files[2])
    keys('Right', 'Down', 'Control_L+c')
    check_paths(files[0])
    keys('Down', 'Shift_L+Up', 'Control_L+c')
    check_paths(*files[:2])
    keys('Home', 'Shift_L+Down', 'Return', 'Alt_L+d', 'Control_L+c')
    assert len(windows()) == 2 and 'Manage Sessions' in windows()
    check_paths(*files[:2], safe, files[2])
    # Two distinct file rows in different sessions can refer to the same path.
    keys('Home', 'Left', 'Shift_L+Down', 'Return', 'Control_L+c')
    check_paths(*files[:2], safe, files[2], files[2])
    keys('End', 'Right', 'Down', 'Control_L+c')
    check_paths(files[2])
    # A scratchpad without a location must leave the previous clipboard intact.
    keys('Down', 'Control_L+c')
    check_paths(files[2])
    xtest.fake_input(screen, X.MotionNotify, x=35, y=42)
    keys('Home', 'Right', 'Down', 'Down', 'Shift_L+F10')
    shot('keyboard-menu')
    keys('Down', 'Return')
    check_paths(files[1])
    # On this private Xvfb display the same physical key now types Cyrillic es.
    from Xlib.keysymdef.cyrillic import XK_Cyrillic_es
    code = screen.keysym_to_keycode(XK.string_to_keysym('c'))
    try:
        subprocess.run(['setxkbmap', '-layout', 'ru,us'], check=True)
        assert screen.get_keyboard_mapping(code, 1)[0][0] == XK_Cyrillic_es
        keys('Up', 'Control_L+c')
        check_paths(files[0])
        subprocess.run(['setxkbmap', '-layout', 'ru'], check=True)
        assert XK.string_to_keysym('c') not in screen.get_keyboard_mapping(code, 1)[0]
        keys('Down', 'Control_L+Insert')
        check_paths(files[1])
    finally:
        subprocess.run(['setxkbmap', '-layout', 'us'], check=True)
    keys('Escape')
    wait_for_focused_xed(1, lambda title: title.startswith('*'), 'back to scratchpad')
    select_first(2)
    keys('Control_L+c')
    check_paths(files[2])
    reader.destroy()
    keys('Escape')
    quit_app(app)
    settings(1, 'order', SCHEMA)
    settings('true', 'descending', SCHEMA)
    print('manager_paths passed', flush=True)


def show_preview():
    # GTK activates a button from its mnemonic after a short delay.
    keys('Alt_L+p')
    wait_for(lambda: subprocess.check_output(['gsettings', 'get', SCHEMA, 'preview'], text=True).strip() == 'true',
             'preview turned on')


def manager_preview():
    fresh_store('preview-store')
    path = Path('notes.txt').resolve()
    lines = [f'line {n}' for n in range(1, 401)]
    path.write_text('\n'.join(lines) + '\n')
    # Two windows with their own edits of one file, and a third scratchpad.
    for change in (['Control_L+End', 'a'], ['Control_L+Home', 'b']):
        app = start(str(path))
        keys(*change)
        quit_app(app)
    app = start('--new-document')
    keys('c', 'Control_L+n', 'd')
    quit_app(app)
    files = [path, store / 'catalog.json', store / 'catalog.previous.json']
    before = [(f.read_bytes(), f.stat().st_mtime_ns) for f in files]
    reader, read_clipboard = clipboard_reader()

    def check_preview(text, page=1):
        # Copy the page until the worker has loaded it, then return to the list.
        keys(*['Tab'] * page)

        def shown():
            keys('Control_L+a', 'Control_L+c')
            return read_clipboard() == text

        wait_for(shown, f'preview of {text[:20]!r}')
        keys(*['Shift_L+Tab'] * page)

    app = start('--new-document')
    select_first(2, 1)
    keys('Control_L+c', 'Home')
    assert read_clipboard() == str(path)
    shot('preview-off')
    show_preview()
    # Focus is back in the list. A session with several tabs shows none.
    shot('preview-hint')
    keys('Right', 'Down')
    check_preview('c')
    shot('preview-draft')
    keys('Down')
    check_preview('d')
    # A session with one tab needs no expanding.
    keys('Up', 'Left', 'Left', 'Down')
    top = '\n'.join(['bline 1', *lines[1:200]])
    bottom = '\n'.join(lines[396:]) + 'a'
    check_preview(top)
    keys('Down')
    check_preview(bottom)
    keys('Shift_L+Up')
    check_preview(top)
    check_preview(bottom, page=2)
    shot('preview-compare')
    # The list keeps its own shortcuts, and nothing here opened a session.
    keys('Home', 'Down', 'Control_L+c')
    assert read_clipboard() == str(path)
    check_preview(top)

    def hidden():
        # With no text to copy, the path from the list stays on the clipboard.
        keys('Control_L+c', 'Tab', 'Control_L+a', 'Control_L+c', 'Shift_L+Tab')
        return read_clipboard() == str(path)

    # Another process can exclude the file while its text is on screen.
    settings([str(path)], 'exclude', SCHEMA)
    wait_for(hidden, 'excluded text to disappear')
    shot('preview-excluded')
    settings([], 'exclude', SCHEMA)
    check_preview(top)
    keys('Escape')
    assert [(f.read_bytes(), f.stat().st_mtime_ns) for f in files] == before
    # The choice is remembered. An excluded draft stays unread.
    settings([str(path)], 'exclude', SCHEMA)
    select_first(2, 1)
    time.sleep(.3)
    assert hidden()
    keys('Escape')
    settings([], 'exclude', SCHEMA)
    settings('false', 'preview', SCHEMA)
    reader.destroy()
    quit_app(app)
    print('manager_preview passed', flush=True)


def check_unresolved(expected, read_clipboard):
    # Opens the manager on Unresolved / Error and copies every listed path.
    # Ctrl+A covers the rows again after the worker has checked the files.
    select_first(3)

    def listed():
        keys('Control_L+a', 'Control_L+c')
        return sorted(read_clipboard().split('\n')) == sorted(map(str, expected))

    wait_for(listed, f'unresolved files {expected}')
    shot('unresolved')
    keys('Escape')
    wait_for(lambda: 'Manage Sessions' not in windows(), 'closed manager')


def manager_status():
    fresh_store('status-store')
    gone, private, back = paths = [Path(name + '.txt').resolve() for name in ('gone', 'private', 'back')]
    for path in paths:
        path.write_text('base\n')
        app = start(str(path))
        keys('End', 'x')
        quit_app(app)
        path.unlink()
    # Checkpoint the last one while its file is missing.
    app = start()
    wait_for(lambda: 'Source missing' in windows()[0], 'missing source')
    keys('End', 'y')
    quit_app(app)
    assert latest()['documents'][0]['detached'] and payload(latest()['documents'][0]) == 'basexy'
    reader, read_clipboard = clipboard_reader()
    app = start('--new-document')
    back.write_text('base\n')  # Returned, and its draft still needs reattaching.
    check_unresolved([gone, private, back], read_clipboard)
    back.write_text('basexy\n')  # Nothing is left to decide or save.
    settings([str(private)], 'exclude', SCHEMA)
    check_unresolved([gone], read_clipboard)
    settings([], 'exclude', SCHEMA)
    reader.destroy()
    quit_app(app)

    # Inspect these: a layout with a draft, its unsaved file, then a changed draft.
    fresh_store('count-store')
    path = Path('notes.txt').resolve()
    path.write_text('base\n')
    app = start(str(path))
    keys('End', 'x', 'Control_L+n', 'n', 'Control_L+Alt_L+s')
    wait_for_dialog('Save Session As', 2)
    keys('p', 'Alt_L+y')
    wait_for(lambda: len(catalog()['named_save_history']) == 1, 'layout without files')
    for picture in ('status-counts', 'status-changed'):
        grouped_manager()
        keys('Alt_L+e')
        time.sleep(.3)  # Let GTK activate the mnemonic button.
        shot(picture)
        keys('Escape')
        wait_for(lambda: 'Manage Sessions' not in windows(), 'closed manager')
        before = latest()['generation']
        if picture == 'status-counts':
            settings(1, 'idle-seconds', SCHEMA)
            keys('o')
            wait_for(lambda: latest()['generation'] > before, 'checkpoint of the changed draft')
    quit_app(app)
    app = start('--new-document')
    open_first()
    wait_for(lambda: 'Unsaved Work' in windows(), 'offer with counts')
    shot('status-offer')
    keys('Escape')
    quit_app(app)
    settings(0, 'filter', SCHEMA)
    settings('true', 'group', SCHEMA)
    print('manager_status passed', flush=True)


def manager_refresh():
    files = [Path(n).resolve() for n in ['first.txt', 'second.txt']]
    for path in files:
        path.write_text('original\n')
    fresh_store('refresh-store', [['A', files[0].as_uri()], ['B', files[1].as_uri()]])
    settings(2, 'order', SCHEMA)
    settings('false', 'descending', SCHEMA)
    app = start('--new-document')
    select_first()
    first = next(s['session_id'] for s in catalog()['sessions'].values() if s['name'] == 'A')
    keys('Right', 'Down', 'Return')
    assert 'Manage Sessions' in windows(), 'files are view-only'
    shot('file-selected')
    keys('Up', 'Alt_L+r')
    wait_for(lambda: 'Rename' in windows(), 'rename selected layout')
    keys('Control_L+a', 'z', 'Return')
    wait_for(lambda: catalog()['sessions'][first]['name'] == 'z', 'selection moved by name sort')
    wait_for(lambda: len(windows()) == 2, 'rename closed')
    wait_for(lambda: 'Manage Sessions' in windows(), 'refreshed manager')
    shot('manager-refresh')
    # If expansion or identity was lost, this activates a layout instead.
    keys('Down', 'Return')
    assert 'Manage Sessions' in windows()
    keys('Up', 'Return')
    wait_for(lambda: len(windows()) == 1 and files[0].name in windows()[0], 'original session UUID')
    quit_app(app)
    assert latest()['current_session_id'] == first
    settings(1, 'order', SCHEMA)
    settings('true', 'descending', SCHEMA)
    # A checkpoint from a different window inserts a newer automatic row
    # above the expanded selection. Hold the writer until it is selected.
    original = latest()['session_id']
    settings(1, 'idle-seconds', SCHEMA)
    app = start('--new-document')
    caller = existing_xed()
    writer = store / 'locks/writer'
    with writer.open('r') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        keys('x')
        start('--new-window')
        select_first(2)
        keys('Right')
        wait_for(lambda: holds_open(app, writer), 'checkpoint in the other window')
    wait_for(lambda: latest()['session_id'] != original, 'checkpoint inserted ahead of selection')
    keys('Down', 'Return')
    assert 'Manage Sessions' in windows(), 'expanded file retained on checkpoint'
    keys('Up', 'Return')
    wait_for(lambda: len(windows()) == 2 and any(files[0].name in t for t in windows()),
             'original selection retained on checkpoint')
    assert catalog()['sessions'][original]['closed_at'] is None
    keys('Control_L+q')
    wait_for(lambda: existing_xed() == caller, 'resumed window closed')
    # Closing without edits preserves the earlier checkpoint timestamp.
    assert catalog()['sessions'][original]['closed_at'] is not None
    quit_app(app)
    print('manager_refresh passed', flush=True)


def crash_windows(folder):
    fresh_store(folder)
    settings(1, 'idle-seconds', SCHEMA)
    app = start('--new-document')
    for i, letter in enumerate('abc', 1):
        if i > 1:
            start('--new-window')
        keys(letter)
        wait_for(lambda: len(catalog()['sessions']) == i and
                 payload(latest()['documents'][0]) == letter, 'dirty window ' + letter)
    app.kill()
    app.wait(timeout=5)
    wait_for(lambda: not existing_xed(), 'crash exit')
    data = catalog()
    rows = sorted(data['sessions'].values(), key=lambda s: s['saved_at'])
    assert all(s['closed_at'] is None for s in rows)
    # One window was idle for days. Restart after a weekend.
    day = 86_400_000_000
    for row, days in zip(rows, [8, 4, 3]):
        row['saved_at'] -= days * day
    write_fixture(data)
    settings(120, 'idle-seconds', SCHEMA)
    return [s['session_id'] for s in rows]


def announced():
    return {key for key, row in catalog()['sessions'].items() if row.get('announced')}


def waiting_crash():
    a, b, c = crash_windows('waiting-crash')
    before = catalog()['sessions']
    app = start()
    wait_for(lambda: announced() == {a, b}, 'both other crash sets, including idle work')
    shot('waiting-crash')
    keys('End', 'z')
    quit_app(app)
    rows = catalog()['sessions']
    assert len(rows) == 3 and payload(rows[c]['documents'][0]) == 'cz'
    for key in [a, b]:
        assert rows[key]['saved_at'] == before[key]['saved_at']
        assert rows[key]['documents'] == before[key]['documents'] and not rows[key]['set_aside']
    print('waiting_crash passed', flush=True)


def waiting_file():
    a, b, c = crash_windows('waiting-file')
    path = Path('requested.txt').resolve()
    path.write_text('requested\n')
    app = start(str(path))
    wait_for(lambda: announced() == {a, b, c}, 'all crash sets on file launch')
    assert len(windows()) == 1 and windows()[0].startswith(path.name), windows()
    shot('waiting-file')
    keys('Alt_L+m')
    wait_for(lambda: 'Manage Sessions' in windows(), 'notice manager action')
    keys('Escape')
    wait_for(lambda: len(windows()) == 1, 'back to the waiting notice')
    keys('End', 'v')
    quit_app(app)
    saved = latest()
    assert len(saved['documents']) == 1 and payload(saved['documents'][0]) == 'requestedv'
    assert saved['documents'][0]['source_uri'] == path.as_uri()
    assert path.read_text() == 'requested\n' and announced() == {a, b, c}
    before = catalog()
    app = start(str(path))
    shot('waiting-no-repeat')
    assert catalog() == before
    quit_app(app)
    print('waiting_file passed', flush=True)


def waiting_lease():
    a, b, c = crash_windows('waiting-lease')
    owned = catalog()['sessions'][a]
    with (store / 'locks' / owned['window_id']).open() as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        app = start('--new-document')
        wait_for(lambda: announced() == {b, c}, 'live owner skipped')
    # A lease was released after launch. Neither another window nor
    # re-enabling the extension may consume the newly available notice.
    first = existing_xed()
    start('--new-window')
    shot('waiting-second-window')
    keys('x', 'Control_L+q')
    wait_for(lambda: existing_xed() == first, 'second window closed')
    keys('y')
    settings([])
    wait_for(lambda: latest().get('tracking_stopped'), 'tracking stopped in first window')
    settings(['sessionsaver'])
    wait_for(lambda: not latest()['tracking_stopped'], 'tracking restarted')
    quit_app(app)
    assert catalog()['sessions'][a] == owned
    app = start('--new-document')
    wait_for(lambda: announced() == {a, b, c}, 'released lease on next launch')
    shot('waiting-released')
    quit_app(app)
    print('waiting_lease passed', flush=True)


def waiting_close():
    fresh_store('waiting-close')
    for letter in 'abc':
        app = start('--new-document')
        keys(letter)
        quit_app(app)
    data = catalog()
    rows = sorted(data['sessions'].values(), key=lambda s: s['closed_at'])
    day = 86_400_000_000
    reference = rows[2]['saved_at'] - 3 * day
    for row, ago in zip(rows, [4 * day, 2 * day, 0]):
        row['saved_at'] = reference - ago
        row['closed_at'] = reference - ago + 1
    write_fixture(data)
    path = Path('normal-request.txt')
    path.write_text('file\n')
    app = start(str(path))
    assert not announced() and path.name in windows()[0]
    shot('waiting-normal-file')
    # End this request before its first checkpoint so the next launch
    # still sees the same three normally closed windows.
    app.kill()
    app.wait(timeout=5)
    wait_for(lambda: not existing_xed(), 'file request exit')
    assert catalog() == data
    app = start()
    wait_for(lambda: announced() == {rows[1]['session_id']}, 'only the related normal close')
    shot('waiting-weekend')
    quit_app(app)
    newest = catalog()['sessions'][rows[2]['session_id']]
    assert newest['closed_at'] and newest['saved_at'] == reference
    # The notice is independent of the blank-launch resume preference.
    settings('false', 'resume', SCHEMA)
    app = start()
    wait_for(lambda: announced() == {rows[1]['session_id'], rows[2]['session_id']},
             'newest also waiting when resume is off')
    assert not windows()[0].startswith('*')
    assert catalog()['sessions'][newest['session_id']]['closed_at'] == newest['closed_at']
    quit_app(app)
    settings('true', 'resume', SCHEMA)
    print('waiting_close passed', flush=True)


def waiting_summary():
    fresh_store('waiting-summary')
    app = start('--new-document')
    keys('a')
    quit_app(app)
    other = latest()
    path = Path('summary.txt')
    hidden = Path('hidden/omitted.txt').resolve()
    hidden.parent.mkdir()
    for f in (path, hidden):
        f.write_text('base\n')
    app = start(str(path), str(hidden))
    wait_for(lambda: path.name in windows()[0], 'first file')
    keys('End', 'x', 'Control_L+Alt_L+Page_Down')
    wait_for(lambda: hidden.name in windows()[0], 'file to be excluded')
    keys('End', 'h', 'Control_L+n', 'd')
    quit_app(app)
    saved = latest()
    assert [payload(d) for d in saved['documents']] == ['basex', 'baseh', 'd']
    settings([str(hidden.parent)], 'exclude', SCHEMA)
    app = start()
    wait_for(lambda: announced() == {other['session_id']}, 'one combined notification')
    shot('waiting-summary')
    # The copy and the flag must be durable before the first new edit.
    original = catalog()['sessions'][saved['session_id']]
    assert original == dict(saved, set_aside=True, generation=original['generation'])
    assert latest()['generation'] == original['generation'] > saved['generation']
    assert latest()['current_session_id'] is None and latest()['window_id'] != saved['window_id']
    assert [payload(d) for d in latest()['documents']] == ['basex', 'd']
    keys('End', 'y')
    quit_app(app)
    working = latest()
    assert [payload(d) for d in working['documents']] == ['basex', 'dy']
    app = start()
    wait_for(lambda: catalog()['sessions'][working['session_id']]['closed_at'] is None,
             'partial copy resumed')
    shot('waiting-again')
    keys('End', 'z')
    quit_app(app)
    assert announced() == {other['session_id']}, announced()
    assert [payload(d) for d in latest()['documents']] == ['basex', 'dyz']
    assert path.read_text() == hidden.read_text() == 'base\n'
    assert catalog()['sessions'][saved['session_id']] == original
    assert payload(original['documents'][1]) == 'baseh'
    settings([], 'exclude', SCHEMA)
    print('waiting_summary passed', flush=True)


def live_mount():
    # Redirect a directory symlink to a different location on a second
    # filesystem. This exercises live mount checking without mount privileges.
    fresh_store('live-mount-store')
    settings(1, 'idle-seconds', SCHEMA)
    original = Path('first-volume')
    original.mkdir()
    (original / 'live.txt').write_text('base\n')
    link = Path('mounted')
    link.symlink_to(original, target_is_directory=True)
    with tempfile.TemporaryDirectory(dir='/dev/shm') as tmp:
        other = Path(tmp) / 'live.txt'
        other.write_text('unrelated\n')
        app = start(str(link / 'live.txt'))
        wait_for(lambda: any(s['type'] == 'automatic' for s in catalog()['sessions'].values()),
                 'verified original checkpoint')
        before = latest()['documents'][0]
        assert before['source_relative_path'].endswith('first-volume/live.txt')
        link.unlink()
        link.symlink_to(tmp, target_is_directory=True)
        keys('Control_L+Alt_L+m')
        wait_for(lambda: 'Manage Sessions' in windows(), 'focus transfer')
        keys('Escape')
        wait_for(lambda: 'Source unavailable' in windows()[0], 'live detach')
        wait_for(lambda: latest()['documents'][0].get('detached'), 'clean detach checkpoint')
        clean = latest()['documents'][0]
        assert not clean['modified'] and 'draft_object' not in clean
        keys('Control_L+End', 'z')
        wait_for(lambda: latest()['documents'][0]['modified'], 'detached tab remains editable')
        edited = latest()['documents'][0]
        assert payload(edited) == 'basez' and payload(edited, 'base') == 'base'
        assert edited['source_relative_path'] == before['source_relative_path']
        keys('Control_L+s')
        wait_for(lambda: len(windows()) == 2, 'unavailable source warning')
        keys('Escape', 'Control_L+Shift_L+s')
        wait_for(lambda: len(windows()) == 2, 'save a detached tab elsewhere')
        keys('Control_L+a', 'c', 'o', 'p', 'y', 'Return')
        # Save As creates the file before it writes the text. Quitting then
        # can correctly trigger the busy warning on a slow filesystem.
        copy = Path('copy')
        copy_uri = copy.resolve().as_uri()

        def copy_checkpointed():
            doc = latest()['documents'][0]
            return doc.get('source_uri') == copy_uri and not doc.get('detached') and not doc['modified']

        wait_for(copy_checkpointed, 'clean Save As checkpoint for copy', timeout=15)
        quit_app(app)
        assert copy.read_text().rstrip() == 'basez'
        assert other.read_text() == 'unrelated\n' and (original / 'live.txt').read_text() == 'base\n'
        saved = latest()['documents'][0]
        assert not saved.get('detached') and saved['source_uri'] == copy_uri and not saved['modified']
    print('live_mount passed', flush=True)


def saved_version():
    fresh_store('project-store')
    path = Path('project.txt')
    path.write_text('base\n')
    app = start(str(path))
    keys('End', 'b', 'Control_L+Alt_L+s')
    wait_for(lambda: 'Save Session As' in windows(), 'project layout prompt')
    keys('p', 'Alt_L+y')
    wait_for(lambda: catalog()['named_save_history'], 'project saved')
    original = latest()
    name = original['current_session_id']
    assert payload(original['documents'][0]) == 'baseb'
    keys('c', 'Control_L+s')
    wait_for(lambda: path.read_text().rstrip() == 'basebc', 'ordinary save')
    quit_app(app)
    assert not latest()['documents'][0]['modified']
    app = start('--new-document')
    open_first()
    wait_for(lambda: len(windows()) == 1 and path.name in windows()[0], 'clean project')
    keys('End', 'd')
    quit_app(app)
    pending = latest()
    assert pending['opened_from'] == pending['current_session_id'] == name
    assert payload(pending['documents'][0]) == 'basebcd'
    assert pending['window_id'] != original['window_id']
    app = start('--new-document')
    open_first()
    wait_for(lambda: 'Unsaved Work' in windows(), 'saved layout choice')
    keys('Alt_L+s')
    wait_for_focused_xed(1, lambda t: path.name in t and not t.startswith('*'), 'clean saved layout')
    quit_app(app)
    assert catalog()['sessions'][pending['session_id']]['set_aside']
    assert latest()['window_id'] != pending['window_id']
    assert not latest()['documents'][0]['modified']
    app = start('--new-document')
    open_first()
    wait_for(lambda: len(windows()) == 1 and path.name in windows()[0], 'no repeat offer')
    quit_app(app)
    app = start('--new-document')
    ordered = sorted((s for s in catalog()['sessions'].values() if s['type'] == 'automatic'),
                     key=lambda s: s['saved_at'], reverse=True)
    index = next(i for i, s in enumerate(ordered) if s['session_id'] == pending['session_id'])
    open_first(2, index)
    wait_for(lambda: not catalog()['sessions'][pending['session_id']]['set_aside']
             and len(windows()) == 1 and path.name in windows()[0] and windows()[0].startswith('*'),
             'explicit resume with modified project tab loaded')
    keys('End', 'e')
    quit_app(app)
    assert latest()['window_id'] == pending['window_id']
    assert payload(latest()['documents'][0]) == 'basebcde'
    assert len(catalog()['named_save_history']) == 1
    assert path.read_text().rstrip() == 'basebc'
    print('saved_version passed', flush=True)


def reopen_references():
    with tempfile.TemporaryDirectory(dir='/dev/shm') as tmp:
        local = Path('local.txt').resolve()
        local.write_text('covered\n')
        ref = Path(tmp) / 'reference.txt'
        ref.write_text('hidden-marker\n')
        missing = Path(tmp) / 'missing.txt'
        remote = 'sftp://user:password@example.invalid/file?secret=1'
        fresh_store('reference-store', [['References', ref.as_uri(), remote, missing.as_uri(), local.as_uri()]])
        app = start('--new-document')
        open_first()
        wait_for(lambda: len(windows()) == 1 and 'reference.txt' in windows()[0], 'reference opened')
        time.sleep(.6)
        shot('references-open')
        keys('Control_L+Alt_L+Page_Down')
        assert 'Source unavailable' in windows()[0], windows()
        keys('Control_L+Alt_L+Page_Down')
        assert 'Source missing' in windows()[0], windows()
        missing.write_text('returned-marker\n')
        wait_for(lambda: 'Source missing' not in windows()[0] and missing.name in windows()[0],
                 'return of a reference-only source')
        keys('Control_L+Alt_L+Page_Down')
        assert local.name in windows()[0]
        quit_app(app)
        saved = next(s for s in catalog()['sessions'].values() if s['type'] == 'named')
        assert len(saved['documents']) == 4
        for ref_doc in saved['documents'][:3]:
            assert set(ref_doc) == {'source_uri', 'document_id', 'reference_only'}
        assert 'secret' not in json.dumps(saved) and 'password' not in json.dumps(saved)
        assert [d['source_uri'] for d in latest()['documents']] == [local.as_uri()]
        assert not list((store / 'objects').iterdir())
    print('reopen_references passed', flush=True)


def shared():
    paths = [Path(f'shared-{i}.txt').resolve() for i in range(5)]
    for path in paths:
        path.write_text('common\n')
    refs = [p.as_uri() for p in paths]
    fresh_store('shared-store', [['First', *refs], ['Second', *refs]])
    settings(1, 'idle-seconds', SCHEMA)
    app = start('--new-document')
    open_first()
    # The dialog can close before the automatic record exists, and the
    # tab title can appear before Xed finishes loading and positioning it.
    def first_checkpoint():
        sets = [s for s in catalog()['sessions'].values() if s['type'] == 'automatic']
        return len(sets) == 1 and [d['source_uri'] for d in sets[0]['documents']] == refs

    wait_for(first_checkpoint, 'first layout checkpoint')
    assert paths[0].name in windows()[0]
    keys('Control_L+End', 'x')
    previous = existing_xed()
    open_first(1, 1)
    wait_for_xed(previous)
    wait_for(lambda: sum(len(s['documents']) == 5 for s in catalog()['sessions'].values()
                         if s['type'] == 'automatic') == 2, 'both layouts ready')
    shot('shared')
    assert len(windows()) == 2 and all(paths[0].name in title for title in windows()), windows()
    keys('Alt_L+w', 'End', 'y')
    assert all(title.startswith('*') for title in windows()), windows()
    keys('Control_L+s')
    wait_for(lambda: paths[0].read_text().rstrip() == 'commony', 'first writer')
    keys('Control_L+q')
    wait_for(lambda: len(windows()) == 1, 'return to other writer')
    time.sleep(.5)
    shot('external-change')
    assert 'Conflict' not in windows()[0]
    keys('Control_L+s')
    wait_for(lambda: len(windows()) == 2, 'save-time conflict')
    keys('Escape')
    assert len(windows()) == 1
    quit_app(app)
    closed = latest()
    assert payload(closed['documents'][0]) == 'commonx'
    assert [d['source_uri'] for d in closed['documents']] == refs
    assert all(not d.get('detached') for d in closed['documents'][1:])
    assert paths[0].read_text().rstrip() == 'commony'
    app = start()
    assert len(windows()) == 1 and 'Conflict' in windows()[0], windows()
    keys('Control_L+s')
    wait_for(lambda: len(windows()) == 2, 'one conflict decision after resume')
    keys('Escape')
    assert len(windows()) == 1
    quit_app(app)
    assert payload(latest()['documents'][0]) == 'commonx'
    assert paths[0].read_text().rstrip() == 'commony'
    print('shared passed', flush=True)


def live_owner():
    fresh_store('owner-store')
    app = start('--new-document')
    keys('a')
    save_layout('p')
    original = latest()
    first = existing_xed()
    start('--new-window')
    keys('b')
    open_first()
    active = screen.intern_atom('_NET_ACTIVE_WINDOW')

    def focused():
        prop = screen.screen().root.get_full_property(active, X.AnyPropertyType)
        return prop and prop.value[0] == next(iter(first))[0]

    wait_for(focused, 'switch to the live owner')
    assert len(windows()) == 2
    keys('End', 'x', 'Control_L+q')
    wait_for(lambda: len(windows()) == 1, 'owner exit')
    quit_app(app)
    saved = catalog()
    owner = saved['sessions'][original['session_id']]
    assert payload(owner['documents'][0]) == 'ax'
    assert payload(latest()['documents'][0]) == 'b'

    # Hold a lease from a separate process with no activation handler.
    # Opening the name must neither claim the set nor offer its drafts.
    with (store / 'locks' / owner['window_id']).open('r') as handle:
        fcntl.flock(handle, fcntl.LOCK_EX)
        app = start('--new-document')
        open_first()
        settings(2, 'filter', SCHEMA)
        keys('Control_L+Alt_L+m')
        wait_for(lambda: 'Manage Sessions' in windows(), 'owner manager')
        assert len(windows()) == 2
        shot('external-owner')
        keys('Escape')
        quit_app(app)
        assert catalog() == saved
    print('live_owner passed', flush=True)


def load_race():
    fresh_store('load-race-store')
    paths = [Path(name) for name in ('changed.txt', 'stable.txt', 'gone.txt', 'reverted.txt')]
    changed, stable, gone, reverted = paths
    for path in paths:
        path.write_text(path.stem + '\n')
    app = start(*(str(path) for path in paths))
    for i, path in enumerate(paths):
        if i:
            keys('Control_L+Alt_L+Page_Down')
        assert path.name in windows()[0]
        keys('Control_L+End', 'x')
    keys('Control_L+n', 'z')
    quit_app(app)
    saved = latest()
    for path, doc in zip(paths, saved['documents']):
        assert payload(doc) == path.stem + 'x'
        path.write_text(payload(doc) + '\n')

    # A damaged sibling produces a modal notice after inspection but
    # before native loads. Use that boundary instead of racing a timer.
    sibling = saved['documents'][-1]
    assert payload(sibling) == 'z'
    (store / 'objects' / sibling['draft_object']).write_text('damaged')
    app = start()
    wait_for(lambda: len(windows()) == 2, 'restore plan ready')
    changed.write_text('external\n')
    reverted.write_text('reverted\n')
    gone.unlink()
    keys('Return')
    wait_for(lambda: len(windows()) == 1 and changed.name in windows()[0], 'first file loaded')
    quit_app(app)
    restored = latest()
    assert restored['session_id'] != saved['session_id']
    assert len(restored['documents']) == len(paths)
    by_uri = {d['source_uri']: d for d in restored['documents']}
    for path in (changed, gone):
        doc = by_uri[path.resolve().as_uri()]
        assert doc.get('detached') and doc['modified'], path.name
        assert payload(doc, 'base') == path.stem and payload(doc) == path.stem + 'x'
    assert by_uri[changed.resolve().as_uri()]['source_status'] == 'conflict'
    modified = by_uri[reverted.resolve().as_uri()]
    assert modified['modified'] and not modified.get('detached')
    assert payload(modified, 'base') == 'reverted' and payload(modified) == 'revertedx'
    assert reverted.read_text() == 'reverted\n'
    clean = by_uri[stable.resolve().as_uri()]
    assert not clean['modified'] and not clean.get('detached') and 'draft_object' not in clean
    assert changed.read_text() == 'external\n' and not gone.exists()
    # Skipping the damaged sibling sets the original aside. Only the
    # new working copy should reflect the changes during native loads.
    original = catalog()['sessions'][saved['session_id']]
    assert saved['generation'] < original['generation'] <= restored['generation']
    assert original == dict(saved, set_aside=True, generation=original['generation'])
    print('load_race passed', flush=True)


def source_returns():
    fresh_store('returns-store')
    path = Path('returns.txt')
    path.write_text('base\n')
    app = start(str(path))
    quit_app(app)
    path.unlink()
    app = start()
    assert len(windows()) == 1 and 'Source missing' in windows()[0]
    quit_app(app)
    clean = latest()['documents'][0]
    assert clean.get('detached') and not clean['modified'] and 'draft_object' not in clean
    path.write_text('base\n')
    app = start()
    assert len(windows()) == 1 and 'Source missing' not in windows()[0]
    keys('Control_L+End', 'x')
    quit_app(app)
    edited = latest()['documents'][0]
    assert not edited.get('detached') and payload(edited) == 'basex'
    path.unlink()
    app = start()
    assert 'Source missing' in windows()[0]
    keys('Control_L+End', 'y')
    quit_app(app)
    missing = latest()['documents'][0]
    assert missing['source_uri'] == path.resolve().as_uri() and payload(missing, 'base') == 'base'
    assert payload(missing) == 'basexy' and missing['source_status'] == 'missing'
    app = start()
    assert 'Source missing' in windows()[0]
    path.write_text('basexy\n')
    wait_for(lambda: len(windows()) == 1 and path.name in windows()[0] and
             'Source' not in windows()[0] and not windows()[0].startswith('*'), 'draft already on disk')
    quit_app(app)
    recovered = latest()['documents'][0]
    assert not recovered.get('detached') and not recovered['modified']
    assert recovered['document_id'] == edited['document_id'] and 'draft_object' not in recovered
    print('source_returns passed', flush=True)


def launch_intent():
    fresh_store('intent-store')
    app = start('--new-document')
    keys('s')
    quit_app(app)
    initial = latest()
    path = Path('request.txt')
    path.write_text('requested\n')
    app = start('--wait', str(path))
    keys('Control_L+n', 'z')
    quit_app(app)
    assert payload(latest()['documents'][1]) == 'z'
    assert latest()['documents'][0]['source_uri'] == path.resolve().as_uri()
    assert catalog()['sessions'][initial['session_id']] == initial
    for pipe in (False, True):
        previous = existing_xed()
        with path.open('rb') as f:
            app = subprocess.Popen(['xed'], stdin=subprocess.PIPE if pipe else f, stdout=log, stderr=log)
            running.append(app)
            if pipe:
                app.stdin.write(b'from pipe\n')
                app.stdin.close()
            wait_for_xed(previous)
            keys('Control_L+End', 'v')
            quit_app(app)
        assert latest()['window_id'] != initial['window_id']
        assert len(latest()['documents']) == 1
        assert payload(latest()['documents'][0]).endswith('v')
    print('launch_intent passed', flush=True)


def encoding():
    path = Path('latin1.txt')
    path.write_bytes(b'caf\xe9\n')
    app = start('--encoding=ISO-8859-1',str(path))
    keys('Control_L+End','x')
    quit_app(app)
    d = latest()['documents'][0]
    assert d['encoding'] == 'ISO-8859-1' and payload(d) == 'caféx'
    app = start()
    keys('Control_L+s')
    time.sleep(.6)
    quit_app(app)
    assert path.read_bytes() == b'caf\xe9x\n'
    print('encoding passed', flush=True)


def changed_source():
    path = Path('conflict.txt')
    path.write_text('same')
    app = start(str(path))
    keys('Control_L+End','d')
    stat = path.stat()
    path.write_text('else')
    os.utime(path, ns=(stat.st_atime_ns, stat.st_mtime_ns))
    keys('Control_L+s')
    time.sleep(.45)
    shot('before-save')
    assert path.read_text() == 'else'
    keys('Return')
    quit_app(app)
    assert latest()['documents'][0]['source_status'] == 'conflict'
    app = start()
    assert len(windows()) == 1 and 'Conflict' in windows()[0]
    keys('Control_L+s')
    time.sleep(.4)
    keys('Left','Left','Return')
    time.sleep(.3)
    shot('replace')
    # The version considered by the user has now changed yet again.
    path.write_text('third')
    keys('Left','Return')
    time.sleep(.3)
    shot('changed-again')
    assert path.read_text() == 'third'
    keys('Return')
    time.sleep(.4)
    quit_app(app)
    assert payload(latest()['documents'][0]) == 'samed'
    print('changed_source passed', flush=True)


def encrypted_checkpoint_benchmark():
    checkpoint_benchmark(encrypted=True)


def checkpoint_benchmark(encrypted=False):
    """Measure end-to-end publication and tab switching near the idle timer."""
    import statistics

    def publication():
        # Authenticated catalogs are opaque. Compare successive publications
        # without handling any keys or decoding the encrypted store.
        return sealed.read_bytes() if encrypted else catalog()['generation']

    for size in (4096, 1024 * 1024):
        if encrypted:
            # Give each sample size a separate store in this disposable profile.
            settings("''", 'encrypted-directory', SCHEMA)
            fresh_store(f'benchmark-store-{size}')
        settings(1, 'idle-seconds', SCHEMA)
        path = Path(f'sample-{size}.txt')
        path.write_text(('a' * 63 + '\n') * (size // 64))
        app = start(str(path))
        if encrypted:
            # A large document can map the window before its load completes.
            wait_for(lambda: (store / 'catalog.json').exists() and catalog()['sessions'],
                     'first file checkpoint', timeout=10)
            password = 'disposablephrase'
            sealed = Path(str(store) + '-encrypted') / 'catalog.json'
            recovery_preferences()
            keys('Alt_L+k')
            wait_for_dialog('Encrypt Recovery', 2)
            keys(*password, 'Tab', *password, 'Return')
            wait_for_dialog('', 2)
            keys('Return')
            wait_for_focused_xed(1, lambda t: t.startswith(path.name), 'benchmark file')
            wait_for(sealed.is_file, 'encrypted catalog')
        keys('Control_L+n', 'Control_L+Alt_L+Page_Up')
        time.sleep(1.4)
        assert path.name in windows()[0]
        samples = []
        for _ in range(5):
            before = publication()
            started = time.monotonic()
            send_key('b')
            time.sleep(max(0, started + 1 - time.monotonic()))
            switch = time.monotonic()
            send_key('Control_L+Alt_L+Page_Down')
            visible = published = None
            while visible is None or published is None:
                if visible is None and any('Unsaved' in title for title in windows()):
                    visible = time.monotonic() - switch
                if published is None and publication() != before:
                    published = time.monotonic() - started
                assert time.monotonic() - started < 6
                time.sleep(.002)
            samples.append([round(published * 1000, 1), round(visible * 1000, 1)])
            keys('Control_L+Alt_L+Page_Up')
        before = publication()
        keys('Right', 'Shift_L+Right', 'Left')
        time.sleep(1.4)
        assert publication() == before
        print(f'{size} bytes, median publication (including 1 s idle) and tab switch in ms',
              [statistics.median(v) for v in zip(*samples)], samples, flush=True)
        quit_app(app)


def benchmark():
    import statistics
    def mapped():
        return any(screen.create_resource_object('window', wid).get_attributes().map_state == X.IsViewable
                   for wid in client_ids())

    baseline = ['modelines', 'filebrowser', 'sort', 'taglist', 'docinfo', 'joinlines',
                'open-uri-context-menu','time', 'textsize', 'spell']
    results = {False: [], True: []}
    path = Path('bench.txt')
    path.write_text('a small local text file\n' * 30)
    for i in range(6):
        for enabled in (False, True) if i % 2 == 0 else (True, False):
            settings(baseline + (['sessionsaver'] if enabled else []))
            started = time.monotonic()
            app = subprocess.Popen(['xed', str(path)], stdin=subprocess.DEVNULL, stdout=log, stderr=log)
            running.append(app)
            while not mapped():
                assert time.monotonic() - started < 4
                time.sleep(.003)
            elapsed = (time.monotonic()-started)*1000
            window_counts[app.pid] += 1
            time.sleep(.55)
            pss = next(int(line.split()[1]) for line in Path(f'/proc/{app.pid}/smaps_rollup').read_text().splitlines()
                       if line.startswith('Pss:'))
            t = time.monotonic()
            for _ in range(60):
                code = screen.keysym_to_keycode(XK.string_to_keysym('a'))
                xtest.fake_input(screen,X.KeyPress,code)
                xtest.fake_input(screen,X.KeyRelease,code)
            screen.sync()
            keys('Control_L+n')
            while not any('Unsaved' in title for title in windows()):
                assert time.monotonic() - t < 4
                time.sleep(.002)
            edit_ms = (time.monotonic()-t-.13)*1000
            if i: results[enabled].append([round(elapsed,2),pss,round(edit_ms,2)])
            keys('Control_L+w','Control_L+z')
            app.terminate()
            app.wait(4)
            time.sleep(.15)
    report = {str(k):[statistics.median(c) for c in zip(*v)] for k,v in results.items()}
    print(report, flush=True)
    Path('benchmark.json').write_text(json.dumps([report,results]))

if __name__ == '__main__':
    if sys.argv[1:2] != ['inside']:
        sys.exit(launch())
    assert Path.cwd().parent == lab and int(os.environ['DISPLAY'][1:]) >= 99
    assert Path(os.environ['XDG_DATA_HOME']).parent == Path.cwd()
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    log = Path('events.log').open('w')
    running = []
    window_counts = Counter()
    wm = subprocess.Popen(['metacity', '--no-composite'], stdout=log, stderr=log)
    screen = display.Display()
    time.sleep(.5)
    try:
        settings(['sessionsaver'])
        scenarios = ['smoke', 'manager', 'encoding', 'view_state', 'revert_history', 'named', 'recovery', 'crash', 'failure', 'explicit',
                     'multi', 'named_busy', 'reattach', 'save_as', 'mount_loss', 'toggle', 'changed_source', 'exclude', 'fallback', 'maintenance']
        requested = sys.argv[2:]
        if requested[:1] == ['--localization']:
            scenarios = ['localization']
            requested = requested[1:]
        elif requested[:1] == ['--keyring']:
            scenarios = ['recovery_keyring']
            requested = requested[1:]
        elif requested[:1] == ['--remote']:
            scenarios = ['remote_recovery', 'remote_status', 'remote_close']
            requested = requested[1:]
        elif requested[:1] == ['--vaults']:
            scenarios = ['protected_vault']
            requested = requested[1:]
        elif requested[:1] == ['--shares']:
            scenarios = ['network_share']
            requested = requested[1:]
        elif requested[:1] == ['--removable']:
            scenarios = ['removable_drive']
            requested = requested[1:]
        elif requested[:1] == ['--mounts']:
            scenarios = ['protected_disk']
            requested = requested[1:]
        elif requested[:1] == ['--protected']:
            scenarios = ['encryption']
            requested = requested[1:]
        elif requested[:1] == ['--layouts']:
            scenarios = ['layouts', 'layout_off', 'layout_references', 'layout_empty_checkpoint',
                         'layout_timers', 'layout_duplicate_name', 'layout_update', 'layout_trial']
            requested = requested[1:]
        elif requested[:1] == ['--lifecycle']:
            scenarios = ['large_save', 'close_button', 'close_all', 'late_clipboard', 'mixed_close', 'stopped',
                         'stopped_changes', 'stop_failure', 'write_failure', 'desktop_end', 'desktop_end_xfce', 'terminate']
            requested = requested[1:]
        elif requested[:1] == ['--privacy']:
            scenarios = ['privacy_live', 'privacy_cleanup', 'privacy_opt_out', 'privacy_aside', 'privacy_lease', 'privacy_limit',
                         'privacy_lower_limit', 'privacy_move']
            requested = requested[1:]
        elif requested[:1] == ['--revert']:
            scenarios = ['revert_mixed', 'revert_excluded', 'revert_choice', 'revert_changed', 'revert_bom',
                         'revert_lines', 'revert_repeat', 'revert_pending_edit']
            requested = requested[1:]
        elif requested[:1] == ['--manager']:
            scenarios = ['manager_pair', 'manager_refresh', 'manager_paths', 'manager_preview', 'manager_status', 'manager_self', 'append_drafts',
                         'append_named', 'append_save_as', 'manager_busy', 'scratchpad_term']
            requested = requested[1:]
        elif requested[:1] == ['--waiting']:
            scenarios = ['waiting_crash', 'waiting_file', 'waiting_lease', 'waiting_close', 'waiting_summary']
            requested = requested[1:]
        elif requested[:1] == ['--resume']:
            scenarios = ['saved_version', 'reopen_references', 'shared', 'live_owner', 'source_returns', 'launch_intent',
                         'scratchpad', 'last_close', 'live_mount', 'background_load', 'load_race', 'restore_timers',
                         'partial_resume', 'open_while_typing']
            requested = requested[1:]
        for test in requested or scenarios:
            assert test in scenarios or test in ('benchmark', 'checkpoint_benchmark', 'encrypted_checkpoint_benchmark',
                                                 'readme_screenshot')
            subprocess.run(['gsettings', 'reset', SCHEMA, 'idle-seconds'], check=True)
            globals()[test]()
        check_events()
        print('All requested GUI tests passed', flush=True)
    except Exception:
        shot('failure')
        print(windows(), flush=True)
        raise
    finally:
        for proc in running:
            if proc.poll() is None:
                proc.terminate()
        wm.terminate()
        screen.close()

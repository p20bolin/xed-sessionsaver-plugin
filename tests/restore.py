# SPDX-FileCopyrightText: 2026 Peter Bolin
# SPDX-License-Identifier: GPL-3.0-only
"""Exercise the restore command's prompts and publication with disposable data."""
import json
import os
from pathlib import Path
import pty
import secrets
import shutil
import signal
import subprocess
import sys
import tempfile
import termios

fixture, restore, faults = sys.argv[1:]
# LD_PRELOAD searches the library path for a bare name, which Meson can pass.
faults = str(Path(faults).resolve())
password = secrets.token_hex(20).encode()
replacement = secrets.token_hex(20).encode()


def snapshot(folder):
    return {p.relative_to(folder): (p.lstat().st_mtime_ns, p.lstat().st_mode,
                                    p.read_bytes() if p.is_file() and not p.is_symlink() else None)
            for p in [folder, *folder.rglob('*')]}


def contents(folder):
    """Ignore the folder's own time, which changes when a failed copy is removed."""
    return {p: v for p, v in snapshot(folder).items() if p != Path('.')} if folder.exists() else None


def retired(tmp, kind=''):
    return Path(subprocess.check_output([fixture, '--retired-fixture' + kind], input=password + b'\n',
                                        env=dict(os.environ, TMPDIR=tmp)).decode().strip())


def state(folder, key=password):
    """What Xed reads from a restored copy, and which catalogs hold permissions."""
    return subprocess.check_output([fixture, '--restored-state', folder],
                                   input=key + b'\n').decode().splitlines()


def run(source, target, expected, *, key=password, answer=None, success=False, change=None,
        prompted=True, fault=None, mode=None, repeat=replacement):
    before = snapshot(source)
    original = contents(target)
    siblings = set(target.parent.iterdir())
    env = dict(os.environ, LD_PRELOAD=faults, **fault) if fault else None
    master, slave = pty.openpty()
    try:
        with subprocess.Popen([restore, source, target], stdin=slave, stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT, env=env) as proc:
            output = b''
            while True:
                chunk = os.read(proc.stdout.fileno(), 4096)
                if not chunk:
                    break
                output += chunk
                if output.endswith(b'time of the move: '):
                    assert not termios.tcgetattr(slave)[3] & termios.ECHO
                    if key is None:
                        proc.send_signal(signal.SIGINT)
                    else:
                        os.write(master, key + b'\n')
                elif output.endswith(b'Output format (Enter cancels): '):
                    assert mode is not None
                    os.write(master, mode + b'\n')
                elif output.endswith((b'New password: ', b'Repeat new password: ')):
                    assert mode == b'ENCRYPT'
                    assert not termios.tcgetattr(slave)[3] & termios.ECHO
                    os.write(master, (replacement if output.endswith(b'New password: ') else repeat) + b'\n')
                elif output.endswith(b'Enter to cancel: '):
                    assert answer is not None
                    if change:
                        change()
                        before = snapshot(source)
                    os.write(master, answer + b'\n')
            interrupted = key is None or (fault and 'INTERRUPT_READ' in fault)
            code = 130 if interrupted else (0 if success else 1)
            assert proc.wait() == code, output
            assert termios.tcgetattr(slave)[3] & termios.ECHO
    finally:
        os.close(master)
        os.close(slave)
    assert password not in output and replacement not in output
    assert expected in output, output
    assert (b'Password at the time of the move' in output) == prompted, output
    assert snapshot(source) == before
    if not success:
        assert contents(target) == original
    assert set(target.parent.iterdir()) == (siblings | {target} if success else siblings)
    return output


with tempfile.TemporaryDirectory() as tmp:
    root = retired(tmp)
    old = root / 'old'
    dest = root / 'private copy'
    dest.mkdir(mode=0o700)
    run(old, dest, b'Password', key=None)
    run(old, dest, b'authentication failed', key=b'wrong')
    run(old, old / 'nested', b'separate', prompted=False)
    run(old, root / 'new', b'empty private', prompted=False)
    # Ctrl+C part way through must leave an existing folder empty.
    run(old, dest, b'Interrupted', fault={'INTERRUPT_READ': '/private copy/key.header'})
    run(old, root / 'stopped', b'Interrupted', fault={'INTERRUPT_READ': '/stopped/key.header'})
    assert b'Permissions' not in run(old, dest, b'Verified copy', success=True)
    assert state(dest) == ['1 tab intact'] * 2
    assert not (dest / 'moved').exists()
    for p in [old / 'key.header', *old.glob('catalog*'), *(old / 'objects').iterdir()]:
        copy = dest / p.relative_to(old)
        assert copy.read_bytes() == p.read_bytes() and copy.stat().st_mode & 0o777 == 0o600
    assert dest.stat().st_mode & 0o777 == 0o700

    # A private folder stays usable whatever its parent allows.
    shared = root / 'shared'
    (shared / 'existing').mkdir(parents=True)
    (shared / 'existing').chmod(0o700)
    shared.chmod(0o2755)
    run(old, shared / 'existing', b'Verified copy', success=True)
    run(old, shared / 'created', b'Verified copy', success=True)
    fixed = root / 'fixed'
    (fixed / 'existing').mkdir(parents=True)
    (fixed / 'existing').chmod(0o700)
    fixed.chmod(0o555)
    try:
        run(old, fixed / 'existing', b'Verified copy', success=True)
        run(old, fixed / 'created', b'Cannot write to the destination', prompted=False)
    finally:
        fixed.chmod(0o755)

    # Permissions withdrawn after the move must not return in either catalog.
    granted = retired(tmp, '-permissions') / 'old'
    renewed = root / 'renewed'
    assert b'remote folders were not restored' in run(granted, renewed, b'Verified copy', success=True)
    assert state(renewed) == ['source intact'] * 4 + ['1 tab intact'] * 2
    shutil.copytree(granted, root / 'unmarked')
    (root / 'unmarked' / 'moved').unlink()
    assert len([line for line in state(root / 'unmarked') if 'permissions' in line]) == 2

    # One record the disk cannot return must not hide the others.
    lost = next((old / 'objects').iterdir()).name
    run(old, root / 'unread', b'cannot be read', answer=b'', fault={'FAIL_READ': '/' + lost})
    run(old, root / 'unread', b'Partial copy', answer=b'RESTORE', success=True, fault={'FAIL_READ': '/' + lost})
    assert not (root / 'unread' / 'objects' / lost).exists()
    assert len(list((root / 'unread' / 'objects').iterdir())) == len(list((old / 'objects').iterdir())) - 1
    run(old, root / 'previous', b'Partial copy', answer=b'RESTORE', success=True,
        fault={'FAIL_READ': '/old/catalog.json'})
    assert not (root / 'previous' / 'catalog.json').exists()
    run(old, root / 'neither', b'No usable catalog', fault={'FAIL_READ': '.json'})

    partial = root / 'partial'
    suspect = root / 'suspect'
    shutil.copytree(old, suspect)
    header = suspect / 'key.header'
    header.unlink()
    run(suspect, partial, b'Missing key.header', prompted=False)
    shutil.copy2(old / 'key.header', header)
    marker = suspect / 'moved'
    marker.write_bytes(b'incomplete')
    run(suspect, partial, b'incomplete', prompted=False)
    marker.write_bytes(b'forged')
    run(suspect, partial, b'authentication failed')
    marker.unlink()
    run(suspect, partial, b'missing', prompted=False)
    marker.write_bytes((old / 'moved').read_bytes())
    marker.chmod(0o600)
    obj = next((suspect / 'objects').iterdir())
    obj.unlink()
    obj.symlink_to(old / 'objects' / obj.name)
    run(suspect, partial, b'Unsafe recovery file')
    obj.unlink()
    run(suspect, partial, b'missing', answer=b'')
    run(suspect, partial, b'Partial copy', answer=b'RESTORE', success=True)
    assert not (partial / 'objects' / obj.name).exists()
    assert list((partial / 'objects').iterdir())
    obj.write_bytes(b'damaged')
    obj.chmod(0o600)
    run(suspect, root / 'bad-object', b'authentication failed', answer=b'no')
    run(suspect, root / 'changed', b'old store changed', answer=b'RESTORE',
        change=lambda: marker.write_bytes(b'changed during confirmation'))

    (old / 'catalog.json').write_bytes(b'damaged')
    fallback = root / 'fallback'
    run(old, fallback, b'catalog.json', answer=b'')
    run(old, fallback, b'Partial copy', answer=b'RESTORE', success=True)
    assert not (fallback / 'catalog.json').exists()
    assert (fallback / 'catalog.previous.json').is_file()
    (old / 'catalog.previous.json').write_bytes(b'damaged')
    run(old, root / 'unusable', b'No usable catalog')

    for kind in ('-plain', '-pre-encryption'):
        root = retired(tmp, kind)
        old = root / 'old'
        assert (root / 'new/key.header').exists() == (kind == '-pre-encryption')
        assert (old / 'moved').read_text() == str(root / 'new')
        assert not (old / 'key.header').exists()
        plain = root / 'plain'
        sealed = root / 'sealed'
        run(old, plain, b'Cancelled', prompted=False, mode=b'')
        run(old, sealed, b'did not match', prompted=False, mode=b'ENCRYPT', repeat=b'wrong')
        run(old, plain, b'Interrupted', prompted=False, mode=b'PLAINTEXT',
            fault={'INTERRUPT_READ': '/plain/catalog.json'})
        run(old, sealed, b'Interrupted', prompted=False, mode=b'ENCRYPT',
            fault={'INTERRUPT_READ': '/sealed/catalog.json'})
        run(old, plain, b'unencrypted', prompted=False, mode=b'PLAINTEXT', success=True)
        run(old, sealed, b'Verified copy', prompted=False, mode=b'ENCRYPT', success=True)
        assert not (plain / 'key.header').exists() and (sealed / 'key.header').is_file()
        assert not (plain / 'moved').exists() and not (sealed / 'moved').exists()
        assert state(plain, b'') == state(sealed, replacement) == ['1 tab intact'] * 2
        for p in [*old.glob('catalog*'), *(old / 'objects').iterdir()]:
            assert (plain / p.relative_to(old)).read_bytes() == p.read_bytes()
            assert p.read_bytes() != (sealed / p.relative_to(old)).read_bytes()
        for p in sealed.rglob('*'):
            if p.is_file():
                assert all(s not in p.read_bytes() for s in
                           (b'earlier version', b'later version', b'source_uri', replacement))

    # A header is authoritative even beside otherwise valid plaintext.
    suspect = root / 'suspect'
    shutil.copytree(old, suspect)
    shutil.copy2(sealed / 'key.header', suspect / 'key.header')
    run(suspect, root / 'mixed', b'authentication failed', key=replacement)
    (suspect / 'key.header').unlink()
    (suspect / 'moved').write_bytes(b'relative/path')
    run(suspect, root / 'invalid', b'Invalid plaintext', prompted=False)
    (suspect / 'moved').write_bytes(b'incomplete')
    run(suspect, root / 'incomplete', b'incomplete', prompted=False)
    obj = next((old / 'objects').iterdir())
    obj.write_bytes(b'changed')
    run(old, root / 'cancel', b'checksum mismatch', prompted=False, answer=b'')
    run(old, root / 'partial', b'Partial copy', prompted=False, mode=b'ENCRYPT', answer=b'RESTORE', success=True)
    assert not (root / 'partial/objects' / obj.name).exists()
    catalog = old / 'catalog.json'
    data = json.loads(catalog.read_bytes())
    data['generation'] += 1
    catalog.write_text(json.dumps(data))
    run(old, root / 'fallback', b'catalog validation failed', prompted=False,
        mode=b'PLAINTEXT', answer=b'RESTORE', success=True)
    assert not (root / 'fallback/catalog.json').exists()
    del data['checksum']
    (old / 'catalog.previous.json').write_text(json.dumps(data))
    run(old, root / 'unusable', b'No usable catalog', prompted=False)

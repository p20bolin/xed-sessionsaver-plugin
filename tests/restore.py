# SPDX-License-Identifier: GPL-3.0-only
"""Exercise the restore command's prompts and publication with disposable data."""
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

fixture, restore = sys.argv[1:]
password = secrets.token_hex(20).encode()


def snapshot(folder):
    return {p.relative_to(folder): (p.lstat().st_mtime_ns, p.lstat().st_mode,
                                    p.read_bytes() if p.is_file() and not p.is_symlink() else None)
            for p in [folder, *folder.rglob('*')]}


def run(source, target, expected, *, key=password, answer=None, success=False, change=None):
    before = snapshot(source)
    original = snapshot(target) if target.exists() else None
    master, slave = pty.openpty()
    try:
        with subprocess.Popen([restore, source, target], stdin=slave, stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT) as proc:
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
                elif output.endswith(b'Enter to cancel: '):
                    assert answer is not None
                    if change:
                        change()
                        before = snapshot(source)
                    os.write(master, answer + b'\n')
            code = 130 if key is None else (0 if success else 1)
            assert proc.wait() == code, output
            assert termios.tcgetattr(slave)[3] & termios.ECHO
    finally:
        os.close(master)
        os.close(slave)
    assert expected in output and password not in output
    assert snapshot(source) == before
    if not success:
        assert (snapshot(target) if target.exists() else None) == original
    assert not list(target.parent.glob('.xed-restore-*'))


with tempfile.TemporaryDirectory() as tmp:
    root = Path(subprocess.check_output([fixture, '--retired-fixture'], input=password + b'\n',
                                        env=dict(os.environ, TMPDIR=tmp)).decode().strip())
    old = root / 'old'
    dest = root / 'private copy'
    dest.mkdir(mode=0o700)
    run(old, dest, b'Password', key=None)
    run(old, dest, b'authentication failed', key=b'wrong')
    run(old, old / 'nested', b'separate')
    run(old, root / 'new', b'empty private')
    run(old, dest, b'Verified copy', success=True)
    assert not (dest / 'moved').exists()
    for p in [old / 'key.header', *old.glob('catalog*'), *(old / 'objects').iterdir()]:
        copy = dest / p.relative_to(old)
        assert copy.read_bytes() == p.read_bytes() and copy.stat().st_mode & 0o777 == 0o600
    assert dest.stat().st_mode & 0o777 == 0o700

    partial = root / 'partial'
    suspect = root / 'suspect'
    shutil.copytree(old, suspect)
    header = suspect / 'key.header'
    header.unlink()
    run(suspect, partial, b'Missing key.header')
    shutil.copy2(old / 'key.header', header)
    marker = suspect / 'moved'
    marker.write_bytes(b'incomplete')
    run(suspect, partial, b'incomplete')
    marker.write_bytes(b'forged')
    run(suspect, partial, b'authentication failed')
    marker.unlink()
    run(suspect, partial, b'missing')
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

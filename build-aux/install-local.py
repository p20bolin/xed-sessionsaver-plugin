#!/usr/bin/python3
# SPDX-FileCopyrightText: 2026 Peter Bolin
# SPDX-License-Identifier: GPL-3.0-only
"""Install the tested plugin for one user without changing active plugins."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

project = Path(__file__).resolve().parents[1]
share = Path(os.environ.get("XDG_DATA_HOME") or Path.home() / ".local/share")
if os.getuid() == 0 or not share.is_absolute():
    raise SystemExit("Run without sudo and use an absolute XDG_DATA_HOME.")
modules = share / "xed/plugins"
schemas = share / "glib-2.0/schemas"
domain = "com.github.tudo75.xed-sessionsaver-plugin"
schema = domain + ".gschema.xml"
catalogs = []
for line in (project / "po/LINGUAS").read_text().splitlines():
    for language in line.partition("#")[0].split():
        if language in (".", "..") or "/" in language:
            raise SystemExit("Invalid language in po/LINGUAS.")
        relative = Path(language) / "LC_MESSAGES" / (domain + ".mo")
        catalogs.append((project / "build/po" / relative, modules / "sessionsaver/locale" / relative))
files = [
    (project / "data" / schema, schemas / schema),
    (project / "build/src/libsessionsaver.so", modules / "libsessionsaver.so"),
    *catalogs,
    (project / "build/data/sessionsaver.plugin", modules / "sessionsaver.plugin"),
]
for src, dest in files:
    if not src.is_file():
        raise SystemExit(f"Missing {src}. Build and test first.")
    if dest.is_symlink() or (dest.exists() and dest.read_bytes() != src.read_bytes()):
        raise SystemExit(f"Existing installation at {dest}. Back it up before replacing it.")
for directory in dict.fromkeys(dest.parent for _, dest in files):
    directory.mkdir(exist_ok=True, parents=True)
    if directory.resolve() != directory or directory.stat().st_uid != os.getuid():
        raise SystemExit(f"Use a user-owned directory without symlinks for {directory}.")
cache = schemas / "gschemas.compiled"
if cache.is_symlink():
    raise SystemExit("Refusing to replace a linked schema cache.")
if cache.exists() and not list(schemas.glob("*.gschema.xml")):
    raise SystemExit("Existing compiled schemas have no XML originals. Install separately.")

# Stage beside the target and publish the descriptor last, after schema validation.
for src, dest in files:
    if not dest.exists():
        with tempfile.TemporaryDirectory(dir=dest.parent) as work:
            tmp = Path(work) / dest.name
            shutil.copyfile(src, tmp)
            os.link(tmp, dest)
    if dest.parent == schemas:
        subprocess.run(["glib-compile-schemas", "--strict", str(schemas)], check=True)
    print(dest)

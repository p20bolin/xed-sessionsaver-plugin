# AGENTS.md

SessionSaver & Recovery is a Vala plugin (one shared library, loaded by
libpeas) for the Xed text editor on Linux Mint. It saves named window layouts,
checkpoints unsaved text, and recovers it after a crash, logout or lost mount,
optionally in an encrypted store. It targets the desktops XApp supports:
Cinnamon, MATE and Xfce. The tested baseline is Xed 3.4.3 (GTK 3) on Cinnamon.
It is a public GPL-3.0-only fork of Nicola Tudino's SessionSaver.

People keep their only copy of unsaved work in it, so the rules under
"Principles" outrank convenience and brevity.

## Where guidance lives

- This file is what every session needs. `CLAUDE.md` only imports it: put
  guidance here, where Codex reads it too, and add to `CLAUDE.md`, after the
  import, only what is specific to Claude Code.
- `README.md`: for people installing and using the plugin. Keep developer
  detail out of it.
- `CONTRIBUTING.md`: test packages and commands, the GUI test environment,
  issues and pull requests.
- `docs/recovery.md`: the user guide. No test notes.
- `docs/testing.md`: what each GUI suite and storage test covers.
- `docs/keepUnsavedChgsPlan.md`: the local design. Requirements (R*, NFR*),
  decisions (D*), storage format (§7.2), write protocol (§7.3), test plan (§10).
- `docs/protectedRecoveryPlan.md`: encryption, protected mounts, removable
  drives, network shares and remote folders (P2-R*), with the threat model (§2).
- `docs/unreferencedDraftsPlan.md`: deferred design for inspecting unreferenced
  drafts in an offline copy, including owner access and informed consent (§3).
- `docs/phase1Acceptance.md`, `docs/phase2Acceptance.md`: dated records of what
  was tested on which version, and the remaining limits.

Change behaviour and the document that describes it in the same change. A gap
already recorded in a plan needs no separate GitHub issue. When such a gap is
taken up, then create an issue for it to track and agree on details.

## Code map (`src/`)

| Area | Files |
| --- | --- |
| Plugin entry, windows, menus, preferences | `sessionsaver.vala` |
| Application-wide state, the disk worker | `coordinator.vala` |
| Shutdown, logout and close | `lifecycle.vala` |
| Tracked tabs, saving, save guards | `document.vala`, `dialogs.vala` |
| Records and catalogs, store, locks | `session.vala`, `storage.vala` |
| Encryption | `vault.vala`, `protection.c` (`.h`, `.vapi`: libsodium, libsecret) |
| Reading sources, conflicts, merge export | `source.vala`, `merge-export.vala` |
| Which locations are covered | `mounts.vala`, `vault-mount.vala`, `network-share.vala`, `remote.vala`, `exclusions.vala` |
| Named layouts, resume, waiting windows | `layout.vala`, `named-dialog.vala`, `reopen.vala`, `routing.vala` |
| Status column and totals in the manager | `status.vala` |
| Draft previews in the manager | `preview.vala`, `preview-pane.vala` |
| Selective revert, other dialogs | `revert.vala`, `privacy-dialog.vala`, `protection-dialog.vala` |

`missing-xed-headers/` and `vapi/` are the Xed bindings the distribution does
not ship. `run.sh` builds as the user and installs under `/usr`,
`uninstall.sh` removes that copy, and `create-deb.sh` builds a package from
`debian/`, which takes its version from `meson.build`. The build packages are
listed in both `README.md` and `debian/control`.

## Never

- **Install into, or test with, the user's own Xed profile unless asked.**
  `build-aux/install-local.py`, `run.sh` and a plain `xed` reach the real
  plugin folder, settings and drafts. `tests/gui.py` builds its own home,
  X server, session bus and settings; use it.
- **Open, edit or clean the real recovery store**
  (`~/.local/state/xed/session-recovery/`, or wherever preferences point).
- **Run `create-deb.sh`, `run.sh` or `uninstall.sh` without being asked.** The
  first writes outside the checkout. The others use `sudo` and change `/usr`.
- **Write a user's source file except through an explicit save**, after the
  source has been checked again.
- **Fall back to plaintext** when an encrypted store is locked, missing its
  header or damaged.
- **Log document text, excluded paths or credentials**, or store passwords or
  raw mount options.
- **Put local paths, mount names, host names or email addresses in tracked
  files, issues or PRs.** The repository is public; use generic examples such
  as `/mnt/example-work`.
- **Put links to Claude Code or Codex sessions, tasks or project threads in
  commits, issues, PRs or comments.** List them in `session-links.local.md`,
  which Git ignores. One plain credit line to the agent is fine; when squashing,
  keep only one.

## Principles

- **A failed write leaves the last good checkpoint usable.** Objects are
  immutable, the catalog is replaced atomically with its predecessor kept, and
  cleanup removes only what neither catalog references.
- **Unknown is not a match.** An absent mount, an unverifiable identity or an
  empty mount directory never counts as the expected source. Keep the draft
  detached, and never recreate a file there implicitly.
- **Exclusions win** over every other rule, through symlinks and aliases too.
  Contents of removable, network, vault, remote and separately encrypted
  sources need an encrypted store and an explicit opt-in; otherwise a named
  layout keeps at most a reference.
- **Disk work runs on the coordinator's worker** (`Coordinator.run`, one FIFO).
  GTK and Xed objects are touched only on the main thread: copy plain values in,
  publish results from the continuation.
- **Hold the writer lock briefly.** Reload the catalog under it and reject stale
  updates. Never hold it across a dialog, a file save or a keyring prompt. After
  a dialog, check the lease, revision and source again.
- **Consent names what it covers.** If the mount, address, folder or list of
  affected files changes after the user agreed, ask again.

## When you change...

- **the source file list**: add the file to `sources` in `src/meson.build`. If
  `store-tests` needs it, also add it to that list in the root `meson.build`;
  files there must build without GTK or Xed.
- **the stored format**: version 2 stores must stay readable, and an unknown
  version is refused, never converted silently. Update plan §7.2.
- **a preference**: add the key to `data/*.gschema.xml` and describe it in
  `docs/recovery.md`.
- **a file's copyright notice**: a new file starts with
  `SPDX-FileCopyrightText: <year> <author>` and
  `SPDX-License-Identifier: GPL-3.0-only`, after any `#!` line. Never remove an
  existing holder, and copy the original author's line into any file that takes
  code from an original one. The project cannot become `-or-later`. Leave the
  notice out of generated files, build and configuration files (Meson, XML,
  desktop entries), and very short scripts that only do something standard:
  `debian/copyright` covers those. Leave Xed's files alone too.
- **the version**: `meson.build` and `data/sessionsaver-plugin.desktop.in` both
  carry it.
- **a call into Xed's private API**: check the C signature in
  `missing-xed-headers/`; the generated bindings are wrong in places
  (`document.vala` declares its own `finish_save`).

Match the surrounding Vala: four-space indents, a space before `(`, `internal`
by default, the copyright and licence lines first, and comments that say why.

## Tests

```sh
meson setup build --prefix=/usr --buildtype=debugoptimized   # once
meson compile -C build
meson test -C build --print-errorlogs       # storage and decisions, no GUI
/usr/bin/python3 tests/gui.py               # default GUI scenarios
/usr/bin/python3 tests/gui.py mount_loss    # one of the default scenarios
/usr/bin/python3 tests/gui.py --lifecycle late_clipboard   # one from a suite
meson compile -C build mount-lab            # before the four mount suites
```

| Change | GUI suites |
| --- | --- |
| Named layouts | `--layouts` |
| Resume, opening, shared files | `--resume`, `--waiting` |
| Close, logout, shutdown | `--lifecycle` |
| Session manager, previews, revert | `--manager`, `--revert` |
| Exclusions, size limit, moving the store | `--privacy` |
| Encryption, keyring | `--protected`, `--keyring` |
| Mounts and shares (`mount-lab`) | `--mounts`, `--vaults`, `--removable`, `--shares` |
| Remote folders | `--remote` |

- `tests/gui.py` tests what is in `build/` and does not rebuild it.
  `meson compile -C build` does not rebuild `mount-lab`, so compile that again
  too, or the four mount suites silently test old code.
- Use `/usr/bin/python3`: the harness needs the distribution's Python packages
  (`CONTRIBUTING.md` lists them all).
- The checkout must be on a covered local disk. A group-writable directory in
  its path stops the GUI suite unless a parent above it is yours and mode `0700`.
- Each run prints its folder under `build/gui/`, which keeps screenshots, logs
  and the recovery store. Read `failure.png` and `events.log` there first.
- An unexpected `CRITICAL` or Pango warning fails the run. Find its cause; do
  not widen the one accepted diagnostic.
- A new GUI scenario is a function in `tests/gui.py` plus its name in a suite's
  list. A new storage test goes in a `tests/*.vala` file listed in `meson.build`
  and is called from `main` in `tests/store.vala`.
- Mount tests use fixture tables (`tests/test-mounts.vala`). Never mount,
  unmount or unlock a real volume for a test.
- CI (`.github/workflows/`) runs the build, storage tests and every GUI suite on
  each pull request. A new suite also goes in the matrix in `mint.yml`, and a new
  build or test package in `build-aux/ci-container.sh`. Never add retries.
- Report what ran and what did not. Simulated mounts are not evidence about real
  hardware or servers, so say which one was used.

## Git and pull requests

- Work on a branch from `main` and open PRs against this fork:
  `gh pr create --repo p20bolin/xed-sessionsaver-plugin`. Never open one against
  the upstream `tudo75` repository.
- PRs are squash-merged, so the title becomes the commit subject: say what the
  user gains, as in "Recover WebDAV, SFTP and SMB files offline".
- In the body, summarise the behaviour, then list the verification that ran and
  the known limits.

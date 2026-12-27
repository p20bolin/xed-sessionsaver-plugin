# Contributing to SessionSaver & Recovery

Bug reports, tests on other desktops and code are all welcome. To install or use the plugin, start with the [README](README.md) and the [user guide](docs/recovery.md).

People may keep the only copy of unsaved work in this plugin. Protecting that work comes before convenience or shorter code.

## Reporting a problem

Open an [issue on this fork](https://github.com/p20bolin/xed-sessionsaver-plugin/issues), not on the original project. Include:

- your distribution, desktop and Xed version (`xed --version`)
- the plugin commit you built (`git rev-parse --short HEAD`) and whether you installed it for all users or one
- what you did, what you expected and what happened
- whether the document was local, removable, on a network share or in a vault, and whether recovery is encrypted

The repository is public. Remove document text, file paths, host names and account names from logs and screenshots. Never attach your recovery folder. If work is missing, quit Xed and copy the whole recovery folder somewhere safe before experimenting.

Reports from MATE and Xfce are especially useful, because only Cinnamon has been [tested in a real session](docs/recovery.md#desktop-shutdown).

## Where things are

- [AGENTS.md](AGENTS.md) has the code map, the design rules, and what else to update when you change a preference, the stored format or the version. It applies to people as well as coding agents.
- [Local recovery design](docs/keepUnsavedChgsPlan.md) covers requirements, storage format and write protocol.
- [Protected recovery design](docs/protectedRecoveryPlan.md) covers encryption, vaults, drives, shares and the threat model.
- [What the tests cover](docs/testing.md) describes the GUI and storage tests, with early results.
- The [Phase 1](docs/phase1Acceptance.md) and [Phase 2](docs/phase2Acceptance.md) acceptance records list what was tested, on which versions, and the known limits.

The bundled Xed bindings in `missing-xed-headers/` and `vapi/` target Xed's GTK 3 plugin API.

## Build and test

Install the [build packages](README.md#1-install-the-build-packages) from the README. The GUI tests need these as well:

```sh
sudo apt install xvfb xauth x11-xkb-utils metacity dbus gnome-keyring gvfs-backends \
    python3-xlib python3-pil python3-dbus python3-gi python3-polib locales
```

Run Meson and Ninja as your normal user. Building with `sudo` leaves root-owned files in `build/` that stop later builds.

```sh
meson setup build --prefix=/usr --buildtype=debugoptimized
meson compile -C build
meson test -C build --print-errorlogs
```

The Meson tests cover storage and recovery decisions without opening Xed. The GUI tests drive a real Xed on a private display. They use their own home folder, session bus and settings, so your Xed profile and drafts are not touched.

```sh
/usr/bin/python3 tests/gui.py
/usr/bin/python3 tests/gui.py --layouts
/usr/bin/python3 tests/gui.py --resume
/usr/bin/python3 tests/gui.py --lifecycle
/usr/bin/python3 tests/gui.py --waiting
/usr/bin/python3 tests/gui.py --manager
/usr/bin/python3 tests/gui.py --revert
/usr/bin/python3 tests/gui.py --privacy
/usr/bin/python3 tests/gui.py --protected
/usr/bin/python3 tests/gui.py --keyring
/usr/bin/python3 tests/gui.py --remote
```

Four more suites use a separate test module that is never installed. It gives Xed simulated mounts and devices. `meson compile -C build` does not rebuild it, so build it again after each change:

```sh
meson compile -C build mount-lab
/usr/bin/python3 tests/gui.py --mounts
/usr/bin/python3 tests/gui.py --vaults
/usr/bin/python3 tests/gui.py --removable
/usr/bin/python3 tests/gui.py --shares
```

You don't need every suite for every change. [AGENTS.md](AGENTS.md#tests) lists which ones go with which area. To run single scenarios, name them after the suite:

```sh
/usr/bin/python3 tests/gui.py view_state fallback
/usr/bin/python3 tests/gui.py --lifecycle late_clipboard
```

### Translating the plugin

English is the source language. Keep [the source list](po/POTFILES) in sync with the Vala, C, desktop and schema files. Mark visible text with `_ ("…")`, add context with `C_ ("context", "…")` and use `dngettext (SCHEMA, singular, plural, count)` for counts. Put a `// Translators:` comment above ambiguous messages. Keep action identifiers, storage values and user content out of translations. Format whole sentences and keep markup outside translated text.

After setting up the build, update the catalogs, review changes in both files and complete the Italian translations. Preserve placeholders, GTK mnemonic underscores and ellipses. Generate explicit English entries with `msgen` so that `LANGUAGE=en:it` stops at English. Empty entries would let gettext use Italian. Clear fuzzy matches first to avoid keeping outdated English wording. To add a language, add its code to `po/LINGUAS` and a matching UTF-8 PO file.

```sh
meson compile -C build com.github.tudo75.xed-sessionsaver-plugin-pot
meson compile -C build com.github.tudo75.xed-sessionsaver-plugin-update-po
msgattrib --clear-fuzzy --empty --no-obsolete po/en.po -o build/en-source.po
msgen build/en-source.po -o po/en.po
# Complete po/it.po and review both catalogs before continuing.
meson compile -C build
/usr/bin/python3 tests/translations.py
/usr/bin/python3 tests/gui.py --localization
```

The last command needs the Italian UTF-8 locale and Xed’s own Italian translations. Check with `locale -a`. On Mint, enable `it_IT.UTF-8` in the locale settings if missing. Review the Italian screenshots under the printed test folder, especially the meaning of the actions that discard changes.

### GUI test environment

- **Build first.** `tests/gui.py` tests what is in `build/` and does not rebuild it.
- **Use `/usr/bin/python3`.** The tests need the distribution's Python packages.
- **Use a checkout on a local disk that recovery covers**, such as your home folder. A tmpfs `/tmp` is not covered. A group-writable folder above the checkout also stops the suite, unless a folder above that one is yours with mode `0700`. The check names the failing folder.
- **Results stay in `build/gui/`.** Each run prints its folder, which holds screenshots, logs, test documents and the recovery store. After a failure, start with `failure.png` and `events.log`.
- **Warnings fail the run.** The one exception is a search bar assertion that Xed 3.9.5 logs once per window even without plugins. The suite accepts it only after reproducing it in a run without plugins, logged in `xed-control.log`. See [issue #9](https://github.com/p20bolin/xed-sessionsaver-plugin/issues/9).

### What some suites do

- `--lifecycle` simulates the session services of Cinnamon, MATE and Xfce. It never logs you out or reboots.
- `--protected` covers passwords and moving to an encrypted folder. `--keyring` creates a disposable login keyring on the private session bus.
- `--remote` runs a WebDAV server on the loopback interface with disposable files. It needs no network share or credentials.

[What the tests cover](docs/testing.md) describes individual scenarios and their screenshots in more detail.

### Continuous integration

GitHub Actions runs on every pull request and every push to `main`, in Linux Mint 21.2, Linux Mint 22.3 and LMDE 7 containers. Each part has its own result:

- **Build**, then the **storage tests** and all 16 **GUI suites** from the commands above, each on its own machine because they depend on timing. The benchmarks are not included.
- **Package**, which runs `create-deb.sh` and installs the result. The `.deb` is kept with the run for two weeks.
- **Docs links**, which checks that links between the Markdown files reach a real file and heading. Run it yourself with `python3 tests/doc-links.py`.

**Ubuntu** is tested only when someone starts it, because Ubuntu does not package Xed. Open the [Ubuntu workflow](https://github.com/p20bolin/xed-sessionsaver-plugin/actions/workflows/ubuntu.yml), choose **Run workflow**, and pick the Ubuntu release and the Xed tag, branch or commit. It builds Xed's packages from source, then runs the same build, tests and packaging with them. Use `master` to try the plugin with changes that no Xed release has yet. Its result does not affect pull requests.

When a GUI suite fails, open the run's **Summary** page and download its `gui-…` artifact. It holds `failure.png`, `events.log` and the whole test folder in `gui.tar.gz`. Tests are never retried automatically, because one that fails now and then can be a real recovery bug. Fix the cause, or raise the specific timeout.

One known failure is not the plugin's. About once in a thousand runs of `close_button` on Mint 22.3, the private X server crashes as the last window closes. The log then shows `(EE) Caught signal 11` from `xvfb.log`, and you can run that job again by hand.

CI cannot replace these checks, so say in the pull request which of them you did by hand:

- closing, logging out and restarting in a real Cinnamon, MATE or Xfce session
- real USB drives, encrypted disks and vaults, because CI only simulates mounts
- real SMB, NFS, SFTP and WebDAV servers, because CI only uses a WebDAV server on its own machine
- Ubuntu, unless you start the run above, and other releases of Mint and LMDE

The images are pinned in [`build-aux/ci-images.json`](build-aux/ci-images.json). Every Monday, the [CI images workflow](.github/workflows/ci-images.yml) looks for newer versions and opens a pull request if there are any. Choose **Approve workflows to run** on it to test them. To update the pins yourself, run `build-aux/update-ci-images.sh`, which needs Docker and `jq`. A new Mint or LMDE release is a new image, so add it to that file by hand.

[`build-aux/ci-container.sh`](build-aux/ci-container.sh) sets up each container. It installs the packages listed above and the packaging tools, so keep the lists the same.

### Benchmarks

These are optional and not part of any suite. `benchmark` compares startup with and without the plugin. The other two measure checkpoints and tab switching on two document sizes.

```sh
/usr/bin/python3 tests/gui.py benchmark
/usr/bin/python3 tests/gui.py checkpoint_benchmark
/usr/bin/python3 tests/gui.py encrypted_checkpoint_benchmark
```

### README screenshot

This recreates the picture in the README with made-up files. It prints where it saved the result. Copy that to `docs/images/manage-sessions.png` if the window has changed.

```sh
/usr/bin/python3 tests/gui.py readme_screenshot
```

## Making a change

- Branch from `main` and open the pull request against this fork.
- Never test with your everyday Xed profile or recovery folder. Use the GUI tests, or a disposable user account or virtual machine.
- Never mount, unmount or unlock a real volume from a test. Use the simulated ones.
- Update the document that describes the behaviour in the same pull request. For anything a user sees, that is usually [docs/recovery.md](docs/recovery.md).
- Match the surrounding Vala: four-space indents, a space before `(`, `internal` by default, copyright and SPDX licence lines first, and comments that say why.
- Keep local paths, mount names, host names and email addresses out of tracked files, issues and pull requests. Use examples such as `/mnt/example-work`.

Pull requests are squash-merged, so the title becomes the commit subject. Say what the user gains, for example "Recover WebDAV, SFTP and SMB files offline". In the description, summarise the behaviour, then list the tests you ran, the ones you didn't, and any known limits. Say whether mounts, servers and desktops were real or simulated.

Contributions are released under the project's [GPL-3.0-only licence](LICENSE.md).

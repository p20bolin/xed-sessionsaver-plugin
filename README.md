# SessionSaver & Recovery for Xed

This local Vala plugin saves named window layouts and checkpoints unsaved text in Xed 3.4.3. On a blank launch it resumes the newest eligible working window. The first window [reports other waiting work](docs/recovery.md#waiting-windows) once. Opening a name switches to its live window or offers pending work before opening the saved layout. Use **Tools → Manage Sessions…** to reopen others.

**Recovery defaults to plaintext.** You can [encrypt local recovery](docs/recovery.md#encrypted-recovery) from Recovery Preferences. Check exclusions before working with sensitive material. The plugin now covers eligible local boot disks listed in `/etc/fstab`, including verified local NTFS. Data volumes sharing the system’s dm-crypt container get ordinary recovery. Separate encrypted data volumes require [encrypted recovery and explicit selection](docs/recovery.md#protected-data-disks) for offline editing. To work offline with a [Cryptomator FUSE vault](docs/recovery.md#cryptomator-fuse-vaults), encrypt recovery and register the unlocked vault. For [WebDAV, SFTP and SMB](docs/recovery.md#remote-folders), select the remote folder separately after opening a file through the desktop connection. For [USB and removable drives](docs/recovery.md#removable-drives), select each mounted volume under **Removable Drives** in encrypted recovery. For [SMB and NFS shares mounted at local paths](docs/recovery.md#network-shares), use **Network Shares**. Named layouts can retain paths and filenames for unregistered removable drives, uncovered network shares, unregistered vaults, other FUSE mounts and oversized files. Automatic recovery skips their contents. See [covered locations and exclusions](docs/recovery.md#covered-locations-and-exclusions). An untitled document has no source to classify. Use **Tools → Toggle Recovery for This Tab** before typing sensitive text.

Read the [user guide](docs/recovery.md), the [local recovery plan](docs/keepUnsavedChgsPlan.md) and the [protected recovery acceptance report](docs/phase2Acceptance.md).

## Build and test

**Start version 2 in a fresh private folder.** The normal build includes named layouts, resume and window lifecycle handling. If Xed finds a version 1 trial store, choose another empty folder or cancel. Keep the old store and plugin backups. There is no conversion. Use disposable files to try [encrypted and offline recovery](docs/recovery.md#encrypted-recovery) before moving everyday work.

Use the Mint packages for Meson, Ninja, GCC, Vala, gettext, pkg-config and the development files for GTK 3, GtkSourceView 4, GLib, libpeas, libgee, JSON-GLib, XApp and Xed. Mount detection also needs `libmount-dev` and `libgudev-1.0-dev`. Install `libsodium-dev` and `libsecret-1-dev` for recovery encryption. The bundled Xed bindings target the GTK 3 plugin API.

```sh
meson setup build --prefix=/usr --buildtype=debugoptimized
meson compile -C build
meson test -C build --print-errorlogs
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
meson compile -C build mount-lab
/usr/bin/python3 tests/gui.py --mounts
/usr/bin/python3 tests/gui.py --vaults
/usr/bin/python3 tests/gui.py --removable
/usr/bin/python3 tests/gui.py --shares
```

The password and migration checks use `--protected`. The separate `--keyring` check requires `gnome-keyring-daemon` and creates a disposable login keyring on the private session bus.

The separate `--remote` test needs `gio`, GVfs and its WebDAV backend (`gvfs-backends` on Mint). It runs a loopback WebDAV server with disposable files, a private session bus and an isolated desktop profile. No network share or credentials are required.

The GUI runs exercise ordinary recovery, [named saves](docs/recovery.md#named-layouts), [resume and ownership](docs/recovery.md#opening-a-layout), [window close and shutdown](docs/recovery.md#what-closes-and-what-survives) and [first-window notices](docs/recovery.md#waiting-windows). The GUI suite requires Xed, Xvfb, xauth, Metacity, dbus-run-session, Python Xlib and Pillow. The lifecycle tests also use `python3-dbus` and `python3-gi` to simulate the Cinnamon session service. They never log out or reboot the host. It uses a separate home folder, X server, session bus, settings backend and XDG directories. Run `/usr/bin/python3 tests/gui.py mount_loss` for the missing-volume scenario alone. Screenshots, test documents, recovery stores and logs remain under the printed private directory in `build/gui/`. Run `/usr/bin/python3 tests/gui.py benchmark` for a separate warm-start comparison.

The `--mounts`, `--vaults`, `--removable` and `--shares` GUI tests use a separate, uninstalled test module built by the `mount-lab` target. It supplies disposable mount tables and simulated device metadata to Xed. The regular plugin always inspects the live system.

The Meson storage tests use simulated mount tables and can run with a tmpfs `/tmp`. The GUI suite checks real mount coverage and the recovery folder's privacy rules before launching Xed. Use a private checkout on a covered disk, such as a login-mounted home. A checkout under `/tmp` works when it shares the root filesystem and the checkout is inside a directory you own (mode `0700`). A separate tmpfs or a group-writable directory above the test folder can block GUI recovery. The check names the failing directory.

The GUI harness waits for a new active Xed window before typing. Xed 3.9.5 can log a search bar assertion once per window, even with all plugins disabled. The suite accepts that exact diagnostic only after checking the counts per process and reproducing it in an isolated plugin-free run. Compare `events.log` and `xed-control.log` in the test folder. Extra assertions, other critical messages and Pango warnings still fail the run.

For focused checks run `/usr/bin/python3 tests/gui.py view_state revert_history named_busy multi fallback`. The [manager checks](docs/recovery.md#managing-layouts-and-automatic-recovery) cover expansion, selection, copying file paths, direct resume, deletion, competing edits, busy checkpoints and scratchpad recovery. The clipboard check uses `setxkbmap` from `x11-xkb-utils` to switch layouts on the private Xvfb display. The [selective revert checks](docs/recovery.md#reverting-unsaved-files) cover the checklist, failed reads, disk changes and a delayed paste. Run the optional checkpoint benchmarks separately to compare publication and tab switching on two document sizes. The encrypted benchmark sets up a disposable encrypted store for each size and excludes setup time.

```sh
/usr/bin/python3 tests/gui.py checkpoint_benchmark
/usr/bin/python3 tests/gui.py encrypted_checkpoint_benchmark
```

## Per-user installation for a fresh trial

Close Xed after saving any work you need. Run the installer as your normal user.

```sh
/usr/bin/python3 build-aux/install-local.py
```

The installer leaves the active plugin list unchanged. In Xed's plugin preferences, disable **Restore Tabs**, then enable **SessionSaver & Recovery**. The plugin replaces the original SessionSaver module. The installer stops if it finds a different local copy.

Open **Tools → Recovery Preferences…** (Ctrl+Alt+P) to set the [document size limit and exclusions](docs/recovery.md#privacy-and-maintenance). Review existing records before removing stored drafts. Running Xed as root disables this plugin’s recovery features.

## Credits

Nicola Tudino's [SessionSaver](https://github.com/tudo75/xed-sessionsaver-plugin) (2021) and [Restore Tabs](https://github.com/tudo75/xed-restore-tabs-plugin) (2022) supplied the original Xed integration and legacy formats. SessionSaver derives from [Gedit Session Saver](https://gitlab.gnome.org/GNOME/gedit-plugins/-/tree/master/plugins/sessionsaver). This branch combines their functionality under GPL-3.0-only.

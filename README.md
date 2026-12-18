# SessionSaver & Recovery for Xed

This local Vala plugin saves named window snapshots and checkpoints unsaved text in Xed 3.4.3. On a blank launch it resumes the most recent available window. Use **Tools → Manage Sessions…** to reopen others.

**Recovery data is plaintext.** Check exclusions before working with sensitive material. The plugin now covers eligible local boot disks listed in `/etc/fstab`, including verified local NTFS. It skips USB and removable media, network shares, vaults and other FUSE mounts. See [covered locations and exclusions](docs/recovery.md#covered-locations-and-exclusions). An untitled document has no source to classify. Use **Tools → Toggle Recovery for This Tab** before typing sensitive text.

Read the [user guide and test report](docs/recovery.md) and the [implementation plan](docs/keepUnsavedChgsPlan.md).

## Build and test

Use the Mint packages for Meson, Ninja, GCC, Vala, gettext, pkg-config and the development files for GTK 3, GtkSourceView 4, GLib, libpeas, libgee, JSON-GLib, XApp and Xed. Mount detection also needs `libmount-dev` and `libgudev-1.0-dev`. The bundled Xed bindings target the GTK 3 plugin API.

```sh
meson setup build --prefix=/usr --buildtype=debugoptimized
meson compile -C build
meson test -C build --print-errorlogs
/usr/bin/python3 tests/gui.py
```

The GUI suite requires Xed, Xvfb, xauth, Metacity, dbus-run-session, Python Xlib and Pillow. It uses a separate home folder, X server, session bus, settings backend and XDG directories. Run `/usr/bin/python3 tests/gui.py mount_loss` for the missing-volume scenario alone. Screenshots, test documents, recovery stores and logs remain under the printed private directory in `build/gui/`. Run `/usr/bin/python3 tests/gui.py benchmark` for a separate warm-start comparison.

## Per-user installation

Close Xed after saving any work you need. Run the installer as your normal user.

```sh
/usr/bin/python3 build-aux/install-local.py
```

The installer leaves the active plugin list unchanged. In Xed's plugin preferences, disable **Restore Tabs**, then enable **SessionSaver & Recovery**. The plugin replaces the original SessionSaver module. The installer stops if it finds a different local copy.

## Credits

Nicola Tudino's [SessionSaver](https://github.com/tudo75/xed-sessionsaver-plugin) (2021) and [Restore Tabs](https://github.com/tudo75/xed-restore-tabs-plugin) (2022) supplied the original Xed integration and legacy formats. SessionSaver derives from [Gedit Session Saver](https://gitlab.gnome.org/GNOME/gedit-plugins/-/tree/master/plugins/sessionsaver). This branch combines their functionality under GPL-3.0-only.

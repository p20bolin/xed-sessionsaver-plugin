# SessionSaver & Recovery for Xed

A plugin for [Xed](https://github.com/linuxmint/xed), the Linux Mint text editor. It brings back unsaved work after you quit, log out or crash, and saves sets of open files as named sessions.

![The Manage Sessions window, listing two named sessions, their files and the unsaved changes kept for one of them](docs/images/manage-sessions.png)

## What you can do with it

- **Quit without saving.** Close Xed with edits and untitled notes still open. They return the next time you start it, and your original files stay unchanged until you save them.
- **Recover from a crash or power cut.** The plugin saves a copy of unsaved text after five seconds without typing, or every thirty seconds while you keep typing. You can change both times.
- **Switch between projects.** Save a window's tabs under a name, then reopen them together later.
- **Keep working when a drive or share goes away.** With encrypted recovery you can edit files from USB drives, network shares and Cryptomator vaults while they are disconnected, then save once they return.
- **Catch conflicts.** If a file changed on disk since your draft, the plugin asks before replacing anything.

## Before you rely on it

**Unsaved text is stored unencrypted by default**, in a private folder under your home directory. Before working with sensitive text, [turn on encryption](docs/recovery.md#encrypted-recovery) or [exclude those folders](docs/recovery.md#privacy-and-maintenance).

What is recovered depends on where the file is:

| Where the text is | Unsaved edits recovered? |
|---|---|
| Untitled documents | Yes |
| Internal disks: system, home, and data disks mounted at startup | Yes |
| [Separately encrypted disks](docs/recovery.md#protected-data-disks), [Cryptomator vaults](docs/recovery.md#cryptomator-fuse-vaults), [USB and removable drives](docs/recovery.md#removable-drives) | After you encrypt recovery and select each one |
| [SMB and NFS shares mounted as folders](docs/recovery.md#network-shares), [WebDAV, SFTP and SMB folders opened from the file manager](docs/recovery.md#remote-folders) | After you encrypt recovery and select each one |
| Documents over 10 MiB | No, unless you [raise the limit](docs/recovery.md#document-size) |

See [covered locations](docs/recovery.md#covered-locations-and-exclusions) for the exact rules. Recovery is not a backup, so keep saving your files as usual. If you lost access to a newer folder, you can [restore an earlier snapshot](docs/recovery.md#recover-a-retired-folder), including the plaintext folder left when you first enabled encryption.

## Supported platforms

The plugin aims to work wherever Xed does, on the desktops that XApp supports. Not every combination has been tried yet:

| System | Status |
|---|---|
| Linux Mint, Cinnamon | **Tested** on Mint 21.2 with Xed 3.4.3, including real logouts and reboots. On Mint 22.3 with Xed 3.8.9, the automated tests pass, but a real session has not been tried. |
| Linux Mint, MATE or Xfce | Supported, but not yet tried in a real session. Logout uses the same interface on MATE as on Cinnamon. Xfce support has been tested against a simulated session manager. |
| LMDE | On LMDE 7 with Xed 3.8.9, the plugin builds and passes its automated tests. A real session has not been tried. |
| Ubuntu and its variants | Experimental. Ubuntu does not package Xed, so you have to build Xed too. On Ubuntu 24.04 and 26.04 with Xed 3.9.5, the plugin builds and passes its automated tests. Other releases and real desktop sessions have not been tried. |

Logging out behaves differently on each desktop. See [what to expect](docs/recovery.md#desktop-shutdown). If you try one of the untested systems, please [tell us how it went](https://github.com/p20bolin/xed-sessionsaver-plugin/issues).

## Install

There is no ready-made download yet, so you build the plugin from source.

### 1. Install the build packages

On Linux Mint:

```sh
sudo apt install git build-essential meson ninja-build valac gettext pkg-config \
    libglib2.0-dev libgtk-3-dev libgtksourceview-4-dev libpeas-dev \
    libgee-0.8-dev libjson-glib-dev libxapp-dev xed-dev \
    libmount-dev libgudev-1.0-dev libsodium-dev libsecret-1-dev
```

Ubuntu does not package Xed or `xed-dev`. There, build and install [Xed from source](https://github.com/linuxmint/xed) first and leave `xed-dev` out of the command.

### 2. Get the code and install

Save your work and close Xed. If you have the original SessionSaver plugin, uninstall it first, because this one replaces it. Then run these as your normal user:

```sh
git clone https://github.com/p20bolin/xed-sessionsaver-plugin.git
cd xed-sessionsaver-plugin
./run.sh
```

`run.sh` builds the plugin and installs it for all users. **Don't start it with `sudo`.** It asks for your password when it's ready to install. Keep the folder, because updating and uninstalling use it.

<details>
<summary>Other ways to install</summary>

**By hand.** These are the steps `run.sh` performs:

```sh
meson setup build --prefix=/usr --buildtype=debugoptimized
meson compile -C build
sudo meson install -C build --no-rebuild
```

**For your own account only.** Build with the first two commands above, then run this without `sudo`:

```sh
/usr/bin/python3 build-aux/install-local.py
```

**As a package.** This needs `debhelper` and `dpkg-dev`. It builds a `.deb` in the folder above this one and prints the command to install it. On Ubuntu with Xed built from source, add `-d`:

```sh
./create-deb.sh
```

Choose only one of these. A leftover copy of one can hide updates to another.

</details>

### 3. Turn it on

1. Open Xed and go to **Edit → Preferences → Plugins**.
2. If **Restore Tabs** is listed, turn it off. The two can't run together.
3. Turn on **SessionSaver & Recovery**.

If the menu entries don't appear, see [troubleshooting](docs/recovery.md#troubleshooting-and-rollback).

### 4. Set it up

The defaults work without any changes. Open **Tools → Recovery Preferences…** to adjust them:

- **Excluded directories:** folders whose files should not be stored.
- **Encrypt Recovery (Key Setup)…:** protect stored text with a password. There is no way to recover a lost password.
- **Protected Mounts…, Removable Drives…, Network Shares… and Remote Folders…:** choose what else to cover, once recovery is encrypted.
- **Idle delay and Maximum interval:** how often unsaved text is stored.
- **Maximum document size:** larger documents are skipped.
- **Resume the latest available window on blank launch:** turn this off to start with an empty window.

### Update

Close Xed, then run this in the folder you cloned:

```sh
git pull
./run.sh
```

### Uninstall

Save any recovered drafts as ordinary files, turn the plugin off and close Xed. Then run this in the folder you cloned:

```sh
./uninstall.sh
```

It can report a few failures for shared folders that it leaves in place.

If you installed the package, use `sudo apt remove xed-sessionsaver-plugin` instead. For an own-account install, follow the [rollback steps](docs/recovery.md#troubleshooting-and-rollback), both to uninstall and before installing a newer version.

### Remove stored data

Uninstalling keeps your recovery folder and settings, so you can reinstall without losing drafts. To remove those too:

1. **Before uninstalling**, note the recovery folder shown in **Recovery Preferences…**. It is normally `~/.local/state/xed/session-recovery/`.
2. Turn the plugin off, close Xed and reset its settings. This also clears sessions saved by the original plugin:

    ```sh
    gsettings reset-recursively com.github.tudo75.xed-sessionsaver-plugin
    ```

3. Uninstall as above.
4. Delete the recovery folder, and any earlier one you moved from. **This permanently deletes the drafts in it.**
5. If you turned on automatic unlock, delete the "Xed recovery" entry in your desktop's password manager.

## Use

Try it with a throwaway file first. Type something, quit with Ctrl+Q, then start Xed again without a file name. Your text should come back.

Everything is in the **Tools** menu:

| Command | Shortcut | What it does |
|---|---|---|
| Save Session As… | Ctrl+Alt+S | Save this window's tabs under a name |
| Update Named Session… | | Save the current tabs over that session |
| Manage Sessions… | Ctrl+Alt+M | Open, preview, rename or delete sessions and recovered windows |
| Revert Unsaved Files… | Ctrl+Alt+R | Drop selected edits and go back to the files on disk |
| Recovery Preferences… | Ctrl+Alt+P | Set exclusions, timing, size limit, folder and encryption |
| Toggle Recovery for This Tab | | Stop or resume recovery for one tab. Use it before typing sensitive text. |

A few things to know:

- **Starting Xed on its own** brings back the most recent window. If other windows have unsaved work, a bar tells you. Opening a specific file skips this, and your earlier work stays in **Manage Sessions…**.
- **A named session remembers which files were open, not your edits to them.** Untitled notes are saved with it. Edits to existing files are kept separately, by automatic recovery.
- **Closing a tab and choosing not to save discards that text.** To keep unsaved work for later, quit or close the whole window instead.

The [user guide](docs/recovery.md) covers all of this in detail, including [opening sessions](docs/recovery.md#opening-a-layout), [what survives each way of closing](docs/recovery.md#what-closes-and-what-survives) and [missing or conflicting files](docs/recovery.md#missing-files-and-independent-edits).

## Help and contributing

Report problems in [this fork's issues](https://github.com/p20bolin/xed-sessionsaver-plugin/issues). [CONTRIBUTING.md](CONTRIBUTING.md) covers what to include, how to run the tests and how to send a change.

## Credits

Nicola Tudino's [SessionSaver](https://github.com/tudo75/xed-sessionsaver-plugin) (2021) and [Restore Tabs](https://github.com/tudo75/xed-restore-tabs-plugin) (2022) supplied the original Xed integration and legacy formats. SessionSaver derives from [Gedit Session Saver](https://gitlab.gnome.org/GNOME/gedit-plugins/-/tree/master/plugins/sessionsaver). This fork combines and extends them. Peter Bolin has modified it since December 2026.

The plugin is licensed under [GPL-3.0-only](LICENSE.md). The bundled Xed bindings keep their own notices. [debian/copyright](debian/copyright) lists the copyright holders.

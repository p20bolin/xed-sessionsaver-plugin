# Using SessionSaver & Recovery

This guide covers the local build for Xed 3.4.3 on Mint. See [build and installation](../README.md) and the [design](keepUnsavedChgsPlan.md).

## First run

Disable **Restore Tabs** in Xed's plugin preferences before enabling **SessionSaver & Recovery**. Each window has its own recovery set. Open **Tools → Recovery Preferences…** to check the folder, exclusions, retention and timing. The default is to checkpoint after five seconds of inactivity or thirty seconds of continuous editing. The recovery directory is normally `~/.local/state/xed/session-recovery/`, under `$XDG_STATE_HOME` when set.

The plugin keeps the original GSettings session lists intact. It imports eligible local URIs once per new store, including missing local files. The original Restore Tabs schema must be installed for its URI list to be visible. Empty entries are ignored. Legacy entries contain no unsaved text. Remote and excluded entries remain in the old settings.

### Try recovery

1. Type a distinctive line in a new unsaved document. Open a disposable text file, change it and leave it unsaved.
2. Choose **Tools → Save Session As…** and enter a name. Add another line after saving the snapshot.
3. Quit with Ctrl+Q. Check the original file using another viewer. It should be unchanged.
4. Launch Xed without a filename. The latest working text should return. Use **Tools → Manage Sessions…** to compare the named snapshot with the automatic one.
5. Try a second window. Quit each separately. Reopen either recovery set from the manager.

Opening an explicit file, starting Xed with options, receiving standard input, creating another window or pressing Ctrl+N bypasses blank-launch recovery. A plain launch checks the initial process arguments and the untouched startup tab. It leaves a startup tab alone if it changes during the check.

### What closes and what survives

| Action | Result |
|---|---|
| Ctrl+Q or window close | Capture the current revision, wait for a durable checkpoint, then close that window. |
| Ctrl+W or Close All | Xed handles the usual save or discard prompt. Discard removes the tab from subsequent automatic recovery. |
| Ctrl+S | Check the source and save explicitly. Detached drafts may require a decision first. |
| Ctrl+Shift+S | Xed opens Save As. A successful save establishes a new source. |
| Crash or power interruption | Resume the last completed checkpoint. Later keystrokes can be lost. |
| Disabled recovery or modified excluded tabs | Xed handles normal close prompts for the window. |

If saving recovery data fails, the window stays open. **Retry** attempts another checkpoint. **Save Normally** delegates closing to Xed. **Cancel** leaves the documents open. If Xed is busy loading, saving or displaying a file error, finish that operation before trying again.

## Named snapshots and automatic recovery

**Save Session As…** (Ctrl+Alt+S) creates a named snapshot. **Update Named Session…** offers the latest surviving save from this window. The manager's **Update…** button targets the selected named session. Replacements require explicit confirmation. Each successful save appends a sequenced event. Opening or renaming a session and automatic checkpoints leave that order unchanged. Deleting a name removes its associations and reveals the previous surviving save.

**Manage Sessions…** (Ctrl+Alt+M) shows the last named save, automatic status and the snapshot a window was opened from. A session can be named, associated with this window and unresolved at once. Each appears once in the grouped list, in priority order of unresolved, current window, named, automatic. The filters match all applicable records. Click a heading to sort by type, timestamp, name or tab count. Click again to reverse. Disable grouping for a global sort.

**Open** protects existing work by using a new window when needed. **Append** opens an independent copy in the current window. A live window holds a lease on its automatic session. Use **Preserve As…** to keep a named copy and **Delete** to remove a closed set or named session. The default limit of 20 closed clean windows excludes named snapshots and unresolved or modified recovery sets.

Named snapshots keep full text for unsaved work. Clean file entries reopen the current disk version. A named session is therefore unsuitable as a backup of a whole project.

## Missing files and independent edits

A detached draft retains its original URI and editing base. The tab names the problem and the warning bar provides **Retry**, **Locate Original…**, **Save As…** and **Details**. Monitoring the parent directory, focus changes and saving can detect a returning source. A matching original can be reattached with edits pending. A file that already contains the draft can reopen clean. Confirm reassociation when identity is uncertain. When the expected volume is present and the file alone is missing, **Recreate Original…** asks for confirmation and uses exclusive creation. If the volume is absent or has changed, the tab shows **Source unavailable**. The plugin keeps the base and draft. Reconnect the expected volume and choose **Retry**, or use **Save As…** on a different volume. A missing clean file has no cached text and is represented by a placeholder.

When a source has changed independently, **Decide Later** is the default. **Use Disk Version** requires confirmation to discard the working draft. **Recover My Changes** keeps the draft editable. To deliberately replace conflicting text, use Ctrl+S, choose **Recover My Changes** and confirm replacement. A fresh comparison and conditional write protect against a further disk edit. Ordinary Save As uses Xed’s filename and overwrite prompts.

**Prepare Merge…** writes private UTF-8 text files ending in `.base`, `.recovered` and `.current` in a separate `merge-<uuid>` folder and opens the default file manager. The dialog reports when the original editing base is unavailable, such as activation after editing has already begun. Compare and merge externally. Remove the exported folder manually after finishing. The files contain editor text, which may omit an implicit final newline.

## Covered locations and exclusions

Recovery includes ordinary local files on the root filesystem, home (including login-mounted eCryptfs), temporary storage on the root disk and local data volumes mounted at boot through `/etc/fstab`. A configured filesystem type of `auto` uses the live type. Supported types include ext2/3/4, XFS, Btrfs, ZFS, F2FS, overlay, NTFS, FAT and exFAT. A `fuseblk` volume qualifies only when device metadata identifies local NTFS.

- **Check exclusions before opening sensitive files on a boot disk.** Add directories under **Tools → Recovery Preferences…**. Exclusions apply through symlinks as well. A nested mount has its own rules.
- **Encrypted internal data disks unlocked at boot are covered like other local disks.** Recovery stores their drafts in plaintext. Until encrypted recovery is available, add each disk’s mount point to **Excluded directories**.
- USB and removable media, network filesystems, remote URIs, vaults, other FUSE mounts, `noauto` and `_netdev` entries stay outside content recovery. Additional mounts defined only by systemd units are outside this stage. Explicitly save edits to uncovered tabs before quitting.
- A mapped volume such as LVM or dm-crypt stays outside recovery if any backing disk is USB or removable, or if the plugin cannot inspect the backing devices. If `/etc/fstab` is missing or unreadable, only the usual system and home locations qualify. Xed can still save ordinary files on other mounted disks.
- A writable folder left behind by a missing `nofail` mount cannot stand in for the volume. The plugin checks the mount root, relative path and filesystem UUID where available. On a stacked home it can use the backing volume’s UUID. Without a stable identifier, compare the source carefully when reconnecting. File contents still determine conflicts.
- Group A adds optional fields to version 1 records without converting the store. Older records can lack identity information until the next verified capture. Keep a backup of the recovery folder before testing.

## Privacy and maintenance

The store is **plaintext**. Directories are owner-only (0700) and files are owner-only (0600). Eligibility as a source does not qualify a disk for the recovery folder. Use a filesystem that enforces private permissions. This check cannot identify sensitive text copied into a scratchpad. Exclude directories before opening them or use **Toggle Recovery for This Tab** before editing. Existing snapshots, the preceding generation, backups and merge exports can retain older contents. Excluding a path does not erase history.

Use **Recovery Preferences…** to move the store to an empty private folder. The plugin copies and verifies referenced objects and catalogs and switches active leases. It leaves the previous store with a `moved` marker. Keep it until the new location is verified. Avoid editing the location setting manually. **Clean Unused Objects** removes objects referenced by neither catalog. Routine commits also retire objects that age out of both generations.

The current and previous manifests are `catalog.json` and `catalog.previous.json`. Immutable UTF-8 content lives in `objects/`. The catalog maps object UUIDs to tabs and records SHA-256 fingerprints. Lock files contain no document text. GLib stages atomic file replacements in the destination directory. Keep the entire store together when backing it up with Xed closed.

## Troubleshooting and rollback

- **No recovery menu** — Check that the descriptor, module and compiled schema were installed for the same user and restart Xed. Disable the original Restore Tabs plugin.
- **No automatic restore** — Check the resume preference, launch without arguments and inspect the manager for active leases or saved sets. A window containing only untouched blank tabs creates no recovery set.
- **Write failure** — Keep Xed open. Check free space, ownership, permissions and symlinks. Save important drafts separately before attempting repairs.
- **Damaged data** — The plugin tries the previous generation and reports the fallback. Before further changes, copy the complete store with Xed closed or take a filesystem snapshot. Do not run cleanup while diagnosing corruption.
- **Session changed** — Reopen the manager and review the latest snapshot before confirming an update, or save under another name.
- **Rollback** — Save working drafts to ordinary files, disable the plugin and close Xed. Move `libsessionsaver.so` and `sessionsaver.plugin` out of `$XDG_DATA_HOME/xed/plugins/`. Move only `com.github.tudo75.xed-sessionsaver-plugin.gschema.xml` out of `$XDG_DATA_HOME/glib-2.0/schemas/` and recompile that directory with `glib-compile-schemas --strict`. The default data home is `~/.local/share`. Restore any earlier plugin and schema backups. Retain the private recovery directory until you have verified all needed drafts. Legacy plugins cannot read the new snapshots.

## Testing mount handling

`meson test -C build --print-errorlogs` uses private fstab, mountinfo and sysfs fixtures and simulated block-device metadata. It covers missing tables, repeated path separators, missing and substituted volumes, unstable device and inode numbers, nested mounts, exclusions, mapped USB and internal disks, NTFS and stacked filesystems with and without UUIDs. No administrator privileges or changes to real mounts are required.

`/usr/bin/python3 tests/gui.py mount_loss save_as` exercises Save, Save As, restart, conflict detection and normal overwriting of another file. The test changes only an isolated recovery catalog to simulate a missing mount. Physical hot-unplug and desktop logout still require separate testing.

## Baseline verification on 2026-12-17

The local branch starts at SessionSaver `592fd8692d9068739d6af2fdce9b3502c2bf8dcf`. The reference Restore Tabs checkout was `b5c22e47e3b4213c80b8b7365eff7a04a389a264`. Tests ran against the installed Xed 3.4.3. The local 3.9.5 checkout at `ca4a07a918e5835706d7c13d63f602fb6a15e335` retained the relevant APIs and action IDs in a source comparison. Its runtime remains untested.

The Meson test exercises catalog transactions, competing leases, stale updates, named history, classification, stable sorting, object reuse, corruption fallback, migration, symlink rejection, merge export, source decisions and legacy import. The isolated GUI tests drive the installed editor with XTest. They cover both quit paths, separate windows, named snapshot opening, Ctrl+N, Ctrl+W, crash recovery, failed writes, same-size conflicts, source reappearance, reassociation, recreation, Save As, encoding, exclusions and plugin reactivation.

A small-file comparison on the private display used the ordinary plugin list and the same list with SessionSaver enabled. Five warm runs per configuration followed one warm-up each. Startup ends at the first mapped window. Memory is proportional set size from `smaps_rollup` after a short idle. The editing measurement times a burst of 60 keystrokes and Ctrl+N, subtracting the fixed test delay. It is a coarse responsiveness check.

| Median | Ordinary Xed | With recovery |
|---|---:|---:|
| Warm startup | 318.76 ms | 310.91 ms |
| Idle PSS | 38,026 KiB | 38,520 KiB |
| Editing burst | 4.34 ms | 4.90 ms |

Startup varied between runs. The measured idle PSS increase was 494 KiB. Large workloads, actual power loss, a full physical disk, unusual mount configurations and daily-use acceptance remain outside this run. The failure test denied writes to the object directory. Phase 2 encryption, keyring support and offline protected or remote editing await daily-use acceptance.

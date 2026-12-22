# Using SessionSaver & Recovery

This guide covers the local build for Xed 3.4.3 on Mint. See [build and installation](../README.md) and the [design](keepUnsavedChgsPlan.md).

**Version 2 needs a fresh private recovery folder.** Keep the trial store intact and use disposable files for testing. See the [Phase 1 acceptance results](phase1Acceptance.md) for the tested Cinnamon logout and restart paths, storage safeguards and limits.

## Named layouts

The [normal build](../README.md#build-and-test) now saves version 2 layouts. If Xed encounters a version 1 trial, cancel or select a different empty private directory. Both catalogs and all existing drafts stay in the original folder. There is no automatic conversion.

**Save Session As…** keeps ordered file locations, the active tab, view positions for covered files and eligible untitled drafts. A file with a missing original still counts as a file. Its edits and editing base belong to the window’s automatic recovery set. A named layout alone cannot back up edits to an existing file.

| Choice | Effect |
|---|---|
| Save Session Only | Leave the originals untouched. With recovery on, publish the layout, covered edits, association and history together. With recovery off, save a layout and eligible scratchpads only after clearing all unsaved file edits. |
| Save Files and Session | Save modified files through Xed, including uncovered files, then capture the layout. An unfinished save stops the layout update. Files already saved remain on disk even if the layout fails. |
| Cancel | Leave the layout and save history alone. Ordinary timed checkpoints continue. |

**By default, paths and filenames are stored in plaintext. Exclude sensitive locations before saving.** A named layout can retain a location for USB drives, uncovered network shares, unregistered vaults and files over the size limit. Their edits have no automatic coverage. The dialog lists reference-only and omitted tabs, including clean tabs. The privacy link opens **Excluded directories** when a reference-only file will be kept. Use one absolute directory or remote prefix per line, for example `sftp://example.org/private`. Check the updated list before saving. Explicit exclusions omit even the location from new saves. [Review existing records](#privacy-and-maintenance) separately.

Xed opens accessible references from their original locations. Inaccessible ones get read-only placeholders with **Retry** and **Locate Original…**. A reference alone does not put a layout in **Unresolved / Error**. Reopen the name to see these tabs again. Automatic resume currently skips files over the size limit, even clean ones on a covered disk.

**Update Named Session…** asks before replacing the current layout. A window can open one name and save under another. The current name changes on open or successful save. The last named save is historical. Deleting the current name preserves its working drafts and makes the next update offer Save Session As. If a name is already taken, Save Session As lets you edit it and retry. To choose a replacement explicitly, select it in the manager and use **Update…**. To save a layout from an automatic set, open it first.

## Opening a layout

In **Tools → Manage Sessions…** select a layout and choose **Open**. Unrelated work stays open. If you type while Xed prepares an explicit **Open**, the requested session opens in a separate window. Typing during automatic startup recovery cancels that restore.

1. If a window is already working on that name, Xed switches to it. The current window takes priority when several match. Otherwise choose an owner. If the desktop blocks activation, look for the matching window ID beside **In use** in the manager. The live window keeps its lease.
2. If the name has pending edits, Xed offers the newest eligible working set, including its time and counts. **Resume Unsaved Work** continues that window with its own scratchpad text. **Open Saved Version** opens the layout with current disk files and its saved scratchpads. It marks only the offered set **Set aside**. **Cancel** leaves the offered recovery set and ownership untouched. If a checkpoint for the original window comes due during the offer, Xed runs it when the operation finishes, even after Cancel or when the project opens in another window.
3. With no pending work, Xed opens the saved layout directly. Different names can share files. They don't acquire each other’s recovery sets.

Xed counts pending changes against the current layout. An unchanged scratchpad still appears modified in the editor because it has no filename on disk. Its saved copy already holds the same text, so opening the name skips the offer. New or edited scratchpads and modified files still trigger it. Each saved copy covers one tab, even if several tabs have identical text.

**The offered scratchpad can be older than the saved layout.** Suppose you save a layout with the text `a` and quit. If a plain launch resumes that window and you update the layout to `ab`, the same working set now holds `ab`.

Opening a file or starting Xed with `--new-document` skips automatic resume. If you open the layout from **Manage Sessions** in that new window, update it to `ab` and quit, the first window still holds `a`. A plain launch with resume enabled reopens the newest eligible window. Opening the layout again from **Manage Sessions** can instead offer `a` because it now differs from the saved layout. The dialog shows the working set’s time only. Choose **Open Saved Version** for `ab` or **Resume Unsaved Work** for `a`. You can still retrieve the older set from **Manage Sessions** after opening the saved version.

When a resume skips some tabs because of exclusions or damage, Xed saves the recoverable tabs in a new working set. In the same step it marks the original **Set aside** in **Automatic**, even for an unnamed window. This keeps skipped drafts available without announcing the original as another waiting window on the next launch. If the window belonged to a named layout, reopening the name will offer any pending edits in the new copy. If Xed cannot save that copy or no tabs can be recovered, the original remains unchanged.

To retrieve work you set aside, open that automatic row directly with recovery enabled. This restores its window identity and makes it eligible for automatic resume again. Other pending sets remain available separately. The dismissible window bar summarizes recovered edits, drafts and skipped or unavailable tabs. Source warnings stay in their tabs.

## Isolated tests

The [test commands](../README.md#build-and-test) run against the same plugin in fresh profiles. The `--resume` suite covers unchanged and edited scratchpads, unchanged closes, opening the manager while a large background file loads, saved and pending versions, partial recovery after exclusions or damage, typing during Open, shared files, owner activation, a separate lease holder that cannot be focused, reference-only tabs, source return and explicit launch requests. The reference checks use a separate local mount and an unavailable remote URI. The live mount check redirects a symlink to a different filesystem and verifies that editing and Save As leave both sources untouched. See [the vault checks](protectedRecoveryPlan.md#dynamic-vaults) for separate FUSE coverage. The [remote tests](protectedRecoveryPlan.md#remote-folders) exercise separate desktop connections. Cross-desktop focus policies still need manual testing.

The `--waiting` suite uses three dirty windows and forced termination, then backdates disposable checkpoints to simulate an idle window and a weekend away. It checks file launches, ordinary closes, the resume preference, an external lease, later windows, plugin reactivation and a combined summary with an excluded file. Inspect the `waiting-*.png` screenshots. To check dismissal, click × on the bar and type into the active document. Quit and reopen the requested file. The edit should be in its automatic set and the original file should be unchanged. The storage tests also cover the exact 24-hour boundary, a later close, scratchpad matches, a competing launch, cancellation and failed notice publication.

The `--layouts` cases exercise immediate process termination, cancellation, native saves with recovery off, privacy warnings and exclusions, named updates, and a separate store for a version 1 trial. The storage tests cover failed publication, concurrent updates, detached file references, sequencing, URI sanitization and format rejection. The original trial reader also rejected a disposable version 2 store with both catalog and object checksums unchanged.

The `--revert` suite opens the checklist from the resume summary and the Tools shortcut. Inspect `revert-defaults.png`, `revert-none.png`, `revert-both.png` and `revert-draft.png` for the warning, disabled rows and counts. The tests compare document IDs, disk contents, new bases, active tab, cursor and saved layout. They also remove a source, rewrite a file with the same size and timestamp, and deliver a delayed clipboard paste while the checklist is open. The `revert_bom` case checks a newly added UTF-8 byte order mark. The `revert_lines` case checks the exact bytes saved after typing at a shortened line end in both CRLF and LF files.

The GUI harness ran on Xed 3.4.3 and a private build of Xed 3.9.5. A delayed launch reproduced lost keystrokes in the manager test. The harness now waits for a new active window and checks both the process ID and the X11 window ID because a restart can reuse an ID.

With all plugins disabled, Xed 3.9.5 calls `_xed_cmd_search_clear_highlight` during search bar initialization, before assigning the parent window. The harness checks that exact assertion against a plugin-free control as described in [issue #9](https://github.com/p20bolin/xed-sessionsaver-plugin/issues/9). A separate shutdown assertion reproduced in the shared-file scenario on 3.4.3. A debugger trace identified Xed’s asynchronous `EditPaste` lookup after its action group was destroyed. The `late_clipboard` test deliberately withholds clipboard replies until after the second window closes. It reproduced the GTK assertion on the Group D build even after pending display events had drained. The window now retains the action group until the last reference is released. The delayed replies, `shared`, `view_state` and `fallback` passed with the fix. Unexpected diagnostics still fail the suite.

## First run

Disable **Restore Tabs** in Xed's plugin preferences before enabling **SessionSaver & Recovery**. Each window has its own recovery set. Open **Tools → Recovery Preferences…** to check the folder, exclusions, retention and timing. The default is to checkpoint after five seconds of inactivity or thirty seconds of continuous editing. The recovery directory is normally `~/.local/state/xed/session-recovery/`, under `$XDG_STATE_HOME` when set.

The plugin keeps the original GSettings session lists intact. It imports eligible local URIs once per new store, including missing local files. The original Restore Tabs schema must be installed for its URI list to be visible. Empty entries are ignored. Legacy entries contain no unsaved text. Imported named layouts can include sanitized, reference-only locations. Excluded entries remain only in the old settings.

### Try recovery

1. Type a distinctive line in a new unsaved document. Open a disposable text file, change it and leave it unsaved.
2. Choose **Tools → Save Session As…** and enter a name. Add another line after saving the layout.
3. Quit with Ctrl+Q. Check the original file using another viewer. It should be unchanged.
4. Launch Xed without a filename. The latest working text should return. Use **Tools → Manage Sessions…** to compare the layout with the automatic working set.
5. Try a second window. Quit each separately. Reopen either recovery set from the manager.

A plain start resumes the eligible window with the most recent checkpoint or normal close, whichever came later. An unchanged close leaves the checkpoint timestamp alone. Opening a name still ranks pending work by checkpoint time.

Opening an explicit file, starting Xed with options, receiving standard input, creating another window or pressing Ctrl+N bypasses blank-launch recovery. A plain launch checks the initial process arguments and the untouched startup tab. It leaves a startup tab alone if it changes during the check.

### Waiting windows

With automatic recovery enabled, the first window of a new Xed process can report **“2 other windows have unsaved work.”** Use **Manage Sessions…** on the bar (Alt+M) to find the automatic sets. The same bar lists restored file edits and drafts, with **Details** for skipped tabs. Closing the bar returns focus to the document. Dismissal leaves the saved work and its eligibility for resume intact.

- **After interruption**, unclaimed windows with pending edits count even if their last checkpoint was days ago. Starting Xed by opening a file can show this count while keeping your requested file active.
- **After normal closes**, only a plain launch reports related windows. The trial includes windows closed from 24 hours before the newest eligible window’s last checkpoint onward. Taking the weekend off makes no difference. Closing a window without changes leaves its checkpoint time intact.
- **With blank-launch resume disabled**, the first window can still report waiting work. Xed takes the 24-hour cutoff from the initial catalog, so another process closing a newer window during startup cannot hide related work. No saved tabs open automatically. Later windows in the same process stay quiet.

A window already resumed, still open elsewhere, set aside or marked **Tracking stopped** is excluded. A scratchpad identical to its saved copy in the current layout does not count as pending. Each qualifying window is announced once. Resuming it and leaving pending work again makes it eligible for another notice. You can always check **Tools → Manage Sessions…** even when there is no notice.

### What closes and what survives

| Action | Result |
|---|---|
| Ctrl+Q or window close | Capture the current revision, wait for a durable checkpoint, then close that window. |
| Ctrl+W or Close All | Xed handles the usual save or discard prompt. Discard removes the tab from subsequent automatic recovery. |
| Ctrl+S | Check the source and save explicitly. Detached drafts may require a decision first. |
| Ctrl+Shift+S | Xed opens Save As. A successful save establishes a new source. |
| Crash or power interruption | Resume the last completed checkpoint. Later keystrokes can be lost. |
| Uncovered edits during window close | Checkpoint covered work first. Prompt only about dirty tabs outside recovery. |
| Recovery disabled | Xed handles ordinary close prompts. |
| Logout, restart or SIGTERM | Attempt a final checkpoint without recording a normal close. If interrupted, only the last completed checkpoint is available. |

If a window has both covered and uncovered edits, read the list before deciding. **Save** runs the native save for each listed tab and rechecks coverage, including any new location chosen through Save As. If those checks take longer than 2.5 seconds, Xed shows **Checking Recovery**. Let the checks finish to close automatically, or choose **Keep Window Open** to continue editing. Files already saved stay on disk. **Close without Saving** discards only the listed edits. Covered files and scratchpads remain recoverable. **Cancel** or a failed save leaves the window open. Use **Close All** only when you intend to save or discard the tabs themselves.

If saving recovery data fails, **Retry** attempts another checkpoint. **Save Normally** offers to save dirty tabs individually and leaves the window open. Skip a tab to keep its edits in memory. **Cancel** leaves the documents open. Resolve any outstanding file errors before trying to quit again.

Turning off automatic recovery or disabling the plugin checkpoints covered work, marks the row **Tracking stopped** and releases the lease. A stopped row stays available in **Manage Sessions…** and is skipped at startup and when opening a name. Native saves or discards while tracking is off can make that checkpoint stale. Re-enabling checkpoints the live tabs. If you renamed the stopped row, it keeps the new name. If you deleted it, the next checkpoint creates a new row for those tabs. If another window claimed or independently edited the set, the live tabs get a separate recovery identity so both versions survive. To inspect an older stopped row after closing that window, enable recovery and open the row directly. If stopping fails, check the last recorded version and its status before relying on it.

#### Desktop shutdown

The plugin leaves Xed’s logout inhibitor in place. Cinnamon may warn that there are unsaved documents. Cancel to keep editing or save uncovered work before proceeding. On a compatible session bus the plugin requests a checkpoint on the session query and again when the session ends. Its response budgets are 650 ms and 1.5 seconds respectively. SIGTERM allows up to 1.8 seconds on the main loop before delivery resumes. A stalled main loop, disk failure, forced kill or power cut can lose edits since the most recent completed checkpoint.

The isolated `--lifecycle` tests use Xvfb and Metacity. They click the title-bar close button, exercise mixed windows and tracking changes, deny writes and deliver real SIGTERM to disposable Xed processes. The `large_save` case saves an 11 MiB file on quit and verifies that the covered file’s edits survive without a second quit request. A private session service observed two “There are unsaved documents” inhibitors and no release on cancellation. Both windows stayed modified and retained their leases. The simulated end request preserved edits made after cancellation. These tests do not exercise Cinnamon’s actual confirmation dialog or reboot a computer.

The [separate Cinnamon guest run](phase1Acceptance.md#cinnamon-and-termination-evidence) confirmed both inhibitors, cancellation, logout and a real reboot. Both windows recovered their final edits. For a repeat on another system, use a disposable Cinnamon login with an isolated version 2 folder. Edit a local file and a scratchpad in separate windows. Note each checkpoint and add a distinct final character. Cancel logout once and confirm the tabs remain editable. Continue logout, then compare the restored texts, source files and unset `closed_at` fields before closing a window normally. Repeat for restart with one window idle. Record the warning, whether logout proceeded and the last recovered character in each window.

Moving the cursor, selecting text or switching tabs alone leaves the idle timer and catalog untouched. The next content or recovery change captures the current view. A normal exit also records a changed view. An unexpected exit can return to the last checkpoint's selection or active tab.

## Managing layouts and automatic recovery

**Save Session As…** (Ctrl+Alt+S) creates a named layout. **Update Named Session…** targets the current name. The manager's **Update…** button targets the selected named session. Replacements require explicit confirmation. Each successful save appends a sequenced event. Opening or renaming a session and automatic checkpoints leave that order unchanged. Deleting a name removes its associations and reveals the previous surviving save.

After you confirm a layout save, you can press Ctrl+Alt+S again even while Xed waits for an earlier checkpoint or checks which tabs to include. Repeated presses open one fresh Save Session As dialog after the save succeeds. They never authorize another save. If you stop tracking while a named save finishes, the stopped set keeps the link to the last successfully saved layout.

**Manage Sessions…** (Ctrl+Alt+M) shows the current name, last named save, automatic status and the layout a window was opened from. Use **[+]** and **[−]** or the right and left arrow keys to inspect a row’s files, folders and status. **Expand All** and **Collapse All** affect the file lists. The manager follows selected rows and expanded lists when a checkpoint, rename or sort moves them.

**Copy Path** — Select a file and press **Ctrl+C**, or right-click it and choose **Copy Path**. **Shift+F10** opens the menu at the focused row. Use **Ctrl+Insert** if your keyboard layouts have no Latin C. Select a layout or recovery row to copy every file it lists, even when collapsed. Use Ctrl+click, Shift+click or Shift+arrow keys to select several rows.

Xed copies one full path per file row in list order. Selecting a file and its parent together includes the file once. If two selected sessions list the same file, its path appears once for each session. Session actions such as **Open**, **Rename** and **Delete** require a single session row.

Scratchpads have no path. If the selection has no locations, your clipboard stays unchanged. Remote references use sanitized URIs. Local names containing line breaks or invalid UTF-8 use escaped file URIs to keep each entry on one line.

With **Group by Type** and **All**, each named layout leads a block. Every associated recovery set with pending work has its own **Unsaved changes** row, newest checkpoint first. These rows remain visible when you collapse the layout. Clean sets follow them. An unresolved file moves the block into **Unresolved / Error**. The filters match individual records, including when a set and its layout appear under the same heading. **Current Window** includes the current name even if you never saved it yourself. Click Type, Saved, Session / File or Tabs to sort, then click again to reverse. Disable grouping for a global sort.

- **Open** on a name checks for a live owner or pending work. Open an automatic row directly to resume that exact window, including work **Set aside**. Xed protects unrelated work by opening another window when needed. A live owner keeps its lease. **This window** cannot be opened again.
- **Append** copies the selected layout or checkpoint into this window. It is disabled on the automatic row marked **This window**. You can still append a named layout associated with this window. Each append copies its scratchpads, even when their text matches an open draft. The destination keeps its name and the source stays intact. If a file is already open, appending the layout skips the duplicate reference. To retrieve edits choose the automatic row. Xed skips a file draft only when the original, contents and save format match.
- A different draft of an open file appears as an **Appended copy**. Xed keeps it detached across restarts. Use **Save As** to keep both versions on disk. Ctrl+S offers a checked replacement and merge preparation. Confirming replacement closes just the appended copy after a successful write. **Save Files and Session** then continues with the remaining files and captures the tabs still open. Canceling replacement or a further disk change stops the named save and keeps the copy open. Review the other tab against its own original before saving it.
- **Open** and **Append** wait briefly if a checkpoint is writing. If Xed reports that it is still busy, retry from the manager.
- **Delete** asks for confirmation. Deleting one closed recovery row leaves the layout and other sets intact. Deleting a layout removes its own saved scratchpads and associations while keeping independent automatic sets. Live automatic rows are protected. The default limit of 20 closed clean windows includes windows whose scratchpads already match their layout. It excludes named layouts, pending changes, unresolved work, live windows and sets marked **Set aside** or **Tracking stopped**.

When windows share a file, Xed may show its usual **Edit Anyway** bar. A save in one window can trigger Xed’s disk-change warning in the other. Saving competing edits there runs the conflict check. Opening either window does not start a series of conflict dialogs.

If an automatic checkpoint starts while you enter or confirm a session name, Xed waits briefly for it to finish. If recovery remains busy, a message tells you the session was not saved. Retry when the window is ready.

### Reverting unsaved files

Choose **Tools → Revert Unsaved Files…** (Ctrl+Alt+R) or use **Revert Unsaved Files…** in the resume summary. The checklist uses the current window. **Confirming loses the selected edits, including anything typed since resume.** Check tab numbers if two drafts have the same path. Hover over a row to see its full path.

- Readable files with a verified editing base start checked. **Conflict · Use disk version** replaces the working text with the current disk version, even for a detached conflict. Clear the check to keep your edits.
- An unavailable, unreadable, missing or unverified source has a disabled checkbox. The draft and its original location stay together.
- Files and scratchpads outside recovery by your choice show **Excluded from recovery**. They stay open and cannot be checked. When no row is eligible, Xed explains why in a message instead of opening the checklist.
- Untitled drafts start unchecked. Checking **Discard draft** closes that tab and removes the draft from automatic recovery. A scratchpad previously saved in a named layout stays there.

The button counts the files and drafts selected. **Cancel** keeps everything. Xed loads each selected file before dropping its working version. If loading fails, the file changes during review or another edit arrives, Xed keeps the working version and identifies the problem. Review that tab again. Successful reloads keep their tab positions and establish new editing bases. Recovery checkpoints the resulting window when automatic recovery is enabled. This command never writes the source files or updates a named layout.

If you press Ctrl+Alt+R again while the previous revert is finishing its checkpoint, Xed checks the current tabs once the checkpoint finishes. Repeated presses open at most one new checklist. Any new edits still require your confirmation before Xed discards them.

With position restoration enabled, Revert keeps the cursor and each end of a selection on the same line and at the same character column when possible. If a line is shorter, the position stops before the line ending. If the line no longer exists, the position moves to the end of the document.

### Recovering an earlier draft

Each automatic session keeps the preceding distinct draft for each modified tab, together with its own editing base, encoding and source identity. Named sessions keep this fallback for untitled tabs.

An ordinary restart restores one version per document ID. A different checksum on the fallback does not create a second tab. Two independent scratchpads can have identical text. If unexpected duplicates appear, keep both until you have compared them. Note whether the duplicates appear on a plain launch, after opening a layout or after Append.

A successful save, **File → Revert** or reload from disk starts a new draft history. Even if you type immediately, the next successful checkpoint retires the old edits from active recovery. A checkpoint that records a clean file or a discarded tab also retires its automatic history.

If the newest draft or base fails verification, Xed names the affected tab and shows the recovered snapshot’s local date, time and generation. Older records may have only a generation number. Xed opens a copy, preserving the newest verified contents of the other tabs. Check the older text before saving. If neither version verifies, Xed reports the affected tab and leaves it out of the copy. The original recovery set stays in the manager. If no tab can be recovered, the operation stops with an error.

## Missing files and independent edits

A detached draft retains its original URI and editing base. The tab names the problem and the warning bar provides **Retry**, **Locate Original…**, **Save As…** and **Details**. Monitoring the parent directory, focus changes and saving can detect a returning source. A matching original can be reattached with edits pending. When a file has a recovered draft, Xed marks it clean only if the text it actually loads matches that draft. If the file changes or disappears during loading, recovery keeps the draft and its editing base. Confirm reassociation when identity is uncertain. When the expected volume is present and the file alone is missing, **Recreate Original…** asks for confirmation and uses exclusive creation. If the volume is absent or has changed, the tab shows **Source unavailable**. The plugin keeps the base and draft. Reconnect the expected volume and choose **Retry**, or use **Save As…** on a different volume. If the volume disappears while you have the file open, the loaded text stays editable and **Save As…** can copy it elsewhere. Editing starts a draft against the loaded text. If the file is still unavailable on a later launch and no draft was saved, only a read-only placeholder can be shown.

When a source has changed independently, its editable draft shows **Conflict**. Choose **Resolve…** or press Ctrl+S to compare versions. **Decide Later** is the default. **Use Disk Version** requires confirmation to discard the working draft. **Recover My Changes** keeps the draft editable. To deliberately replace conflicting text, use Ctrl+S, choose **Recover My Changes** and confirm replacement. A fresh comparison and conditional write protect against a further disk edit. Ordinary Save As uses Xed’s filename and overwrite prompts.

**Prepare Merge…** writes private UTF-8 text files ending in `.base`, `.recovered` and `.current` in a separate private folder and opens the default file manager. The dialog reports when the original editing base is unavailable, such as activation after editing has already begun. Compare and merge externally. With [encrypted recovery](#encrypted-recovery), review the destination and the cleanup offer. Otherwise remove the exported folder manually after finishing. The files contain editor text, which may omit an implicit final newline.

## Covered locations and exclusions

Recovery includes ordinary local files on the root filesystem, home (including login-mounted eCryptfs), temporary storage on the root disk and local data volumes mounted at boot through `/etc/fstab`. A configured filesystem type of `auto` uses the live type. Supported types include ext2/3/4, XFS, Btrfs, ZFS, F2FS, overlay, NTFS, FAT and exFAT. A `fuseblk` volume qualifies only when device metadata identifies local NTFS.

- **Check exclusions before opening sensitive files on a boot disk.** Add directories under **Tools → Recovery Preferences…**. Exclusions apply through symlinks as well. A nested mount has its own rules.
- **Check which container protects the disk.** Data volumes inside the same dm-crypt container as the system root (`/`) get ordinary recovery. For example, two LVM logical volumes for the system and data on a single unlocked partition need no registration or recovery password. A different or additional dm-crypt container requires [registration](#protected-data-disks) even when unlocked at boot. The system and login home mounts retain their usual coverage.
- Unregistered [USB and removable drives](#removable-drives), unregistered [network shares](#network-shares) mounted as local paths, unregistered [remote folders](#remote-folders), unregistered [vaults](#cryptomator-fuse-vaults), other FUSE mounts, and unregistered `noauto` and `_netdev` entries stay outside content recovery. A systemd unit alone does not qualify a boot disk for ordinary recovery. Explicitly save edits to uncovered tabs before quitting.
- A mapped volume such as LVM or dm-crypt stays outside ordinary recovery if any backing disk is USB or removable, or if the plugin cannot inspect the backing devices. On separate data disks the plugin recognizes LVM and dm-crypt. Other or unidentified device-mapper layers exclude the data disk from recovery. System and login home mounts still qualify when their backing disks are verified fixed media. If `/etc/fstab` is missing or unreadable, only the usual system and home locations qualify for ordinary recovery. Xed can still save ordinary files on other mounted disks.
- A writable folder left behind by a missing `nofail` mount cannot stand in for the volume. The plugin checks the mount root, relative path and filesystem UUID where available. On a stacked home it can use the backing volume’s UUID. Without a stable identifier, compare the source carefully when reconnecting. File contents still determine conflicts.

### Protected data disks

**Before upgrading**, save or export pending work from separately encrypted data volumes. Earlier builds treated these as ordinary boot disks. Existing snapshots can still contain plaintext. New builds skip these records until you enable coverage for the matching disk. Keep your previous store until you have checked your work.

**Shared system container.** The plugin checks the live backing devices for the source and `/`. If both use the same single dm-crypt mapping throughout, the volume keeps ordinary coverage and does not need to appear in **Protected Mounts**. Earlier explicit registrations remain active until cleared. Ordinary recovery includes unsaved edits. Only registered volumes also cache clean files for offline editing.

This check does not follow the recovery folder. If your home or chosen recovery folder lies outside the system container, plaintext drafts there may lack the original disk’s protection. [Encrypt recovery](#encrypted-recovery) or choose a folder inside the same container.

**Separate container.** To enable offline editing, follow these steps.

1. [Encrypt recovery](#encrypted-recovery) and unlock it. Enable automatic checkpoints. Mount the disk.
2. Open **Tools → Recovery Preferences… → Protected Mounts…**. Select the mounted disks you want to use offline and choose **Apply**. Each selection covers that mount, subject to the usual exclusions and document size limit. Unselected disks still allow ordinary file editing. Named layouts may keep references. Exclude sensitive paths to omit those too.
3. Open the file and allow a checkpoint or quit normally before disconnecting. **Automatic recovery** stores the loaded text even for a clean file. A **named layout** still stores only a reference to a sourced file. To edit offline, resume the working window or open its automatic set.
4. When the source is unavailable the cached tab remains editable. The plugin pauses Xed autosave for covered protected tabs. Use **Save As…** elsewhere for an ordinary file copy. Reconnect the volume and choose **Retry** or return focus to the window. Clean tabs can refresh from disk. If edits are pending, check **Source returned** or resolve a **Conflict** before replacing anything. Reattaching a draft leaves it unsaved. When saving an attached tab, the plugin verifies the file and holds it open until Xed finishes saving. Xed applies its normal backup preference. Avoid forced or lazy unmounts during a save because they can bypass open-file protection.

The list offers separately encrypted fixed data volumes with a filesystem UUID and a local boot entry in `/etc/fstab`, including LVM on dm-crypt. Ordinary LVM retains its previous coverage. A missing or different volume cannot take the place of the registered disk. The mount point, filesystem type, UUID and mounted subtree must match. A clone with identical identifiers cannot be distinguished by these checks. Keep the recovery store on a disk available while the source is offline.

To stop offline caching, clear the disk’s checkbox. Save pending changes first. For an earlier registration on a shared system container, reopen the file to use ordinary coverage. Existing encrypted copies may remain. For removal, use [the directory exclusion controls](#excluding-a-directory-after-saving). If a registered volume changes, remove the old selection and verify the replacement before enrolling it. A fallback to an older catalog disables mount permissions to avoid restoring withdrawn consent.

### Cryptomator FUSE vaults

1. Configure Cryptomator to unlock the vault at the same path each time. Use a Linux FUSE volume. Keep the [encrypted recovery store](#encrypted-recovery) outside the vault so you can unlock recovery independently. Enable automatic checkpoints.
2. Unlock both, then open **Tools → Recovery Preferences… → Protected Mounts…**. Select **Vault ·** followed by the intended mount path and choose **Apply**. Verify the path before continuing. Xed recognizes the FUSE adapter by its mount information. Other applications can use the same adapter.
3. **Continue** lets Xed read or create a small hidden file, `.xed-recovery-id`, at the root of the unlocked vault. It contains a random identifier and can sync with the vault. Cancel to leave the vault untouched. If an existing file is invalid, Xed leaves it alone and refuses registration.
4. Open a document and let it checkpoint before locking the vault. As with [protected disks](#protected-data-disks), automatic recovery caches the clean text and edits subject to exclusions and size limits. Named layouts keep references. Resume the automatic window to work offline. Unlock the same vault at the registered path and use **Retry**. Check any conflict before saving. Reattaching an edit leaves the original unchanged until you save.

**Repairing an identifier.** The file must contain exactly the original 36-character UUID, including its hyphens, with no trailing newline. Restore it from a trusted backup if possible. If you move the file aside and register the vault again, Xed can create a new identifier. Existing drafts still expect the old one. Save those edits elsewhere before clearing the old registration.

Xed checks the mount point, FUSE type, identifier and document path. A missing or changed identifier leaves the cached copy detached. A copied or forged identifier can match, so only register trusted vaults. Xed recognizes dynamically mounted `fuse.fuse-nio-adapter` and `fuse.cryptomator` roots owned by the current user. For WebDAV, use [Remote Folders](#remote-folders) instead.

Save pending edits before clearing the selection. Clearing stops caching and leaves the identifier and earlier encrypted copies in place. Remove the identifier manually only after every recovery store using the vault has been disconnected from it.

### Removable drives

1. [Encrypt recovery](#encrypted-recovery), unlock it and enable automatic checkpoints. Keep the recovery store on a disk that stays connected.
2. Mount the USB drive or removable card. Open **Tools → Recovery Preferences… → Removable Drives…**. Verify the mount path and filesystem ID, check the volume and choose **Apply**. This selection is independent of **Protected Mounts**, **Network Shares** and **Remote Folders**. No marker is written to the drive.
3. Open a file and let Xed checkpoint it or quit normally before ejecting the drive. **Encrypted copies stay on this computer after you eject the drive.** Automatic recovery keeps the text and edits of every eligible file you open, including clean files, in the configured recovery folder until the records are removed. A named layout keeps a reference. The size limit, directory exclusions and per-tab opt-outs still apply. Directory exclusions on selected drives ignore case, including on case-sensitive filesystems.
4. Resume the automatic window while disconnected. **Source unavailable** marks the editable cached copy. Reconnect the original drive at the same mount point and choose **Retry**. Clean files can refresh. For an edited copy, confirm reattachment or review a **Conflict**. Reattaching leaves edits unsaved. Use Ctrl+S to write them. Avoid disconnecting a drive during a save.

**Which drives appear?** Xed looks for a mounted local filesystem with a filesystem UUID or volume ID on a USB disk or a device the kernel marks removable. Desktop automounts and manually mounted `noauto` entries can qualify. Each partition has its own selection. A drive selection stops at nested mount points. If a nested mount listed in `/etc/fstab` is missing, recovery and **Save As…** skip the exposed directory. A single removable disk behind recognized LVM or dm-crypt mappings can qualify. Unidentified backing devices, multi-disk mappings, network mounts, system and home mounts and volumes without a filesystem ID are ineligible.

**If the drive changes**, Xed checks the mount point, mounted subtree, filesystem type and ID, and a hardware identifier when available. A mismatch keeps the draft detached. Without a hardware ID, two drives with the same filesystem ID, type and mounted subtree can look identical at the same path. This can include factory-formatted drives that share an ID. A clone with identical identifiers can also pass these checks. Verify the device before saving. If the desktop mounted it at a different path, restore the previous mount location or use **Save As…** for a separate copy.

**To stop caching**, save pending edits first and clear the drive in **Removable Drives…**. Further edits in previously registered tabs need **Save As…** to a separate location. Reopen the original for ordinary editing. Selecting the drive again creates a new permission. Earlier encrypted copies can remain. See [privacy and maintenance](#privacy-and-maintenance) for cleanup.

### Network shares

Use this option for a share mounted as a local folder by Linux. For addresses like `smb://server/team`, see [Remote Folders](#remote-folders). The permissions are independent.

1. [Encrypt recovery](#encrypted-recovery) and unlock the store. Mount the share through your system.
2. Open **Tools → Recovery Preferences… → Network Shares…**. Check the server, share or export and local mount point. Select the trusted mount and choose **Apply**.
3. Open files through that direct local path. Automatic recovery keeps encrypted copies of eligible files you open, including clean text and unsaved edits. The selection covers that mount across windows. Exclusions and size limits apply. It does not cover other mounts nested inside it. Named layouts remain lists of references.

If the share goes offline, unlock recovery to keep editing the cached copy. Reconnect or renew credentials through the system, then choose **Retry**. If the server copy changed independently, compare the versions before saving. Reattaching a draft leaves the server copy alone until you explicitly save. If the mount or identity differs, keep working offline or use **Save As…** to a separate local file. Xed will not recreate a missing original under a disconnected mount.

**What qualifies.** Linux SMB (`cifs` or `smb3`) and NFS (`nfs` or `nfs4`) mounts with an identifiable source qualify. Use a direct path without symlinks. Multiuser SMB, SSHFS and GVfs FUSE shortcuts are outside this selection. Xed stores the mount point and source in the encrypted catalog and checks the filesystem type, mounted subtree and available connection details such as server address and account. An identical mapping can hide a replacement server or account, especially on NFS. Register only mappings you trust. Xed neither records mount passwords nor creates a marker on the server.

**Server address changed.** If the server name, share or export, account, subtree and other checked details still match, choose **Reconnect…** on the detached tab or press Ctrl+S. Check the source, mount point and previous and new addresses, especially after switching networks or using a VPN. **Cancel** is the default and leaves the draft detached. **Reconnect** remembers the new address for this share across windows and restarts. Xed then checks the file and asks about any independent changes. Reconnecting alone writes nothing to the share. Another address change requires confirmation again.

If other details changed or the old and new numeric addresses cannot both be verified, use **Save As…** elsewhere or restore the original mapping. Registrations made with an earlier test build need a successful checkpoint while the original mapping is present before an address change can be recognized.

**Excluded directories.** Exclusions follow links on the same share in both directions. A link to an excluded file is omitted from named layouts, including when the share is unregistered. Earlier layouts skip that link on open. Use **Remove Excluded Records** to remove stored references. A directory exclusion specified through a link also covers its target. If Xed cannot verify an exclusion, it suspends new coverage for affected paths. An already checked copy can stay editable offline under unchanged rules. Reconnect before reviewing or removing stored records for a link.

**Slow or stalled connections.** Recovery waits up to five seconds per share read. While a kernel read is still pending, further attempts on that share use the cached copy when available. Up to four such reads can be outstanding across shares. Linux can still delay Xed’s own open and save operations or the file chooser. Avoid forced or lazy unmounts during a save.

**To stop caching**, save pending edits and clear the selection in **Network Shares…**. Previously covered tabs can use **Save As…** to keep a separate copy. Reopen the original for ordinary editing. Re-registering creates a new permission. Earlier encrypted copies remain until [removed](#privacy-and-maintenance).

### Remote folders

1. [Encrypt recovery](#encrypted-recovery) and keep automatic checkpoints enabled. The recovery folder must be available when the server is offline.
2. Connect to a trusted share in Nemo and open a file in Xed. Use a desktop URI such as `davs://example.org/project/notes.txt`, `sftp://example.org/project/notes.txt` or `smb://example.org/share/notes.txt`. For a local WebDAV service, `dav://` also works. Use a secure connection for sensitive files. Recovery encryption only protects the plugin’s store.
3. In that window, open **Tools → Recovery Preferences… → Remote Folders…**. Choose the folder containing the file or any parent up to the connected share root, then choose **Apply**. The selection covers that folder and **all subfolders** across windows. Selecting the share root caches every eligible file you open on that share, including clean files. Xed does not scan or download unopened files. Earlier direct-only selections stay narrow until you check **Include subfolders for this earlier selection**.
4. Allow a checkpoint or quit normally before disconnecting. Automatic recovery caches clean files as well as edits. Named layouts keep references. Resume the automatic window to edit offline, even if the underlying file was clean when you disconnected.
5. Reconnect through Nemo using the same server, account and mount root. Choose **Retry** on the tab. After a quick remount, the desktop may briefly report the old connection as unavailable. Give it a moment and choose **Retry** again. A clean copy can refresh from the server. If an edited copy needs reattachment, check the location and confirm. Reattachment leaves edits unsaved. For independent changes, review the conflict or prepare a merge.

**Choosing a scope.** Selecting `smb://example.org/share/project/` includes `project/src/notes.txt` and leaves `project-private/` outside the selection. Use **Excluded directories** for a private subfolder or **Toggle Recovery for This Tab** for a single file. These choices take precedence over every registration. Remote exclusions ignore the user name and compare decoded paths without regard to case, even on case-sensitive servers. The document size limit still applies. A server-side link or alias can lead outside the selected tree without revealing the target to Xed. Only select trees whose contents and links you trust.

**Saving.** On the first save anywhere in the tree, check both the file address and the selected root. After a successful save, Xed remembers your confirmation for the entire tree across tabs and windows in that process. A restart, a detected disconnection or a new folder registration requires confirmation again. Every write still checks the current contents and version tag. If the service cannot create a backup, you can explicitly allow that one save without a backup. The global preference stays unchanged.

Ctrl+S, **Save Files and Session**, and **Save** in the Ctrl+W and Close All prompts share these checks. In a mixed selection the plugin saves selected remote files first. If you cancel a check or a save fails, the tabs stay open. Completed saves still take effect. If the file is missing, the connection fails or no usable version tag is available, keep the draft and use **Save As…** for a separate copy. Remote providers differ in how precisely they detect simultaneous writes.

**Slow connections.** The plugin requests cancellation after five seconds for each connection check, complete file read or upload. A large file can hit this limit even while data is moving. If a tab shows **Source unavailable**, check the server copy and choose **Retry** when the connection improves. A timed-out upload may already have reached the server. Use **Save As…** to keep a local copy if timeouts persist.

**What qualifies.** Use a connection already mounted by the desktop. Log in through the file manager. An address can include a user name, as in `sftp://user@example.org/project/notes.txt`. The encrypted folder registration and automatic recovery record retain it. Reconnect under the same name. Named layouts omit the user name, so check the account when opening a layout. Exclusions apply across accounts. Addresses containing passwords, authentication parameters, query strings, fragments or ambiguous path separators cannot be registered. For system-mounted SMB or NFS paths use [Network Shares](#network-shares). A GVfs FUSE shortcut does not qualify. For a WebDAV vault, keep the same address, port and folder. Xed creates no identifier on the server. An identical address and mount root can still hide a server change or a different account when the service omits the user name. Only enroll folders where you control that mapping.

**Stopping recovery.** Selecting a parent combines earlier selections beneath it on the same connection into one tree. Existing drafts keep their identities. Save pending edits before clearing a selection. Clearing the parent stops recovery and withdraws write permission from open tabs throughout the tree, including those earlier selections. Use **Save As…** to keep any further edits separately, then close the tab and reopen the original file for ordinary Xed saving. Old copies may remain encrypted. Re-enrolling creates a new permission and does not reconnect drafts from a withdrawn permission. Review exclusions and existing records separately.

## Privacy and maintenance

**Recovery defaults to plaintext.** You can [encrypt the recovery folder](#encrypted-recovery). Open **Tools → Recovery Preferences…** (Ctrl+Alt+P) before working with sensitive material. Exclude directories before opening files. For a scratchpad, use **Toggle Recovery for This Tab** before typing or pasting sensitive text. The directory rules themselves are visible in your user settings.

Turning recovery off for one tab immediately starts removing that tab’s automatic record, including its base and previous draft, from both catalogs. You can keep editing. Save the tab normally before closing it, or turn recovery back on to resume checkpoints. Other windows, separately saved layouts and other copies of the same file keep their records. Only objects no longer needed by either catalog are removed.

If cleanup fails, the tab stays excluded and Xed warns that earlier data may remain. Check the storage permissions and available space. Use **Clean Unused Objects** for unreferenced data. For a file that is still listed, review the directory exclusion options below. Previous stores, backups and exported files are separate copies.

### Document size

**Maximum document size (MiB)** defaults to 10 and accepts 1–1024. Both the source bytes and the editor’s UTF-8 text must fit. A tab marked **Over size limit — edits not recovered** needs a normal save. The last eligible draft can still be recovered, but newer edits are outside that checkpoint. Closing asks what to do with those edits. Shrink a scratchpad or use Save As for a smaller file to restore coverage. For a clean oversized file, open its named layout to reopen the file. Automatic resume skips it.

If you lower the limit while editing a previously covered file, Save still checks the original against its recorded fingerprint. An unchanged original can be saved normally. If the check fails, review the disk file or use **Save As…** to keep a separate copy.

### Excluding a directory after saving

When you add a rule, review the counts for matching files, sessions and stored draft versions. The scan includes named layouts, automatic sets, set-aside originals and earlier versions in both catalogs.

- **Keep Them** applies the rule to future captures. Earlier filenames, paths and drafts can remain readable in the recovery folder.
- **Remove Stored Records** removes matches from this store. Check the file list before confirming **Discard Stored Drafts**. Open buffers keep their unsaved edits. Save them normally to retain those edits. Other tabs and objects still used by either catalog survive cleanup.
- **Cancel** at either prompt leaves the new exclusion unapplied and the records unchanged.

Use **Remove Excluded Records…** later to repeat cleanup with the saved rules. If another Xed process owns a listed window, close it and retry. If cleanup was interrupted, retry even if only unused objects remain. Review the new counts if the matching records changed.

Cleanup cannot guarantee secure erasure. Backups, earlier recovery folders, merge exports and Xed’s recent-file history can retain copies or paths. **Clean Unused Objects** removes objects referenced by neither catalog. Routine commits also retire objects that age out of both generations.

### Encrypted recovery

Encryption is optional for local recovery. It covers named layouts, paths, history, both catalogs, drafts, bases and fallback versions in the new folder. Selecting [protected data disks](#protected-data-disks), [Cryptomator FUSE vaults](#cryptomator-fuse-vaults), [removable drives](#removable-drives) or [network shares](#network-shares) requires an unlocked encrypted store. Remote folders require a [separate selection](#remote-folders) in that store.

1. Apply any preference changes first. Close other Xed processes that use the folder. Keep a backup and try this with disposable work first.
2. Open **Tools → Recovery Preferences… → Encrypt Recovery (Key Setup)…**. Choose a separate empty private folder, enter a strong unique password twice and choose **Encrypt**. Keep the password somewhere safe. There is no reset that can recover a lost key. Setup and password changes warn below 15 characters. **Choose Another Password** is the default. **Use Anyway** accepts a nonempty short password. Length alone cannot establish strength.
3. The plugin verifies both available generations, reads back their objects and claims the new locks before switching. It leaves the original folder marked as moved. If copying fails, keep the original, inspect the error and retry with another empty destination. A partial destination marked as incomplete cannot be used for recovery.
4. Quit Xed, launch it without arguments and unlock. Check recent work and older named layouts. **The previous folder and backups still contain plaintext.** Retire them separately after verification. Deleting files cannot guarantee secure erasure.

A plain launch prompts for the password. Cancel keeps the editor usable with ordinary save confirmations. Launching with a file or `--new-document` skips the modal password prompt. When recovery is locked, open **Recovery Preferences…** to unlock, then **Manage Sessions…** to choose earlier work. Save changes normally while locked. Missing keys and failed authentication never authorize creating a replacement plaintext catalog.

**If you cannot unlock the folder**, check that the intended volume is mounted and look for a complete backup, including `key.header`. When the key is accepted but both catalogs are unusable, retrying the password cannot repair them.

To continue separately, choose **Start New Encrypted Folder…** in **Unlock Recovery**. Record the old path first. Enter an absolute path to a different empty private folder, choose a new password and select **Create**. Cancel leaves recovery locked. A successful switch starts an empty encrypted store without importing any earlier sessions. It turns off automatic unlock for the new store and leaves the old folder and its keyring entry untouched. Save any open edits normally until setup succeeds.

**To return to an earlier encrypted folder or find one that moved**, mount its volume first. Use the following procedure if the path changed or you started a separate store. If the configured folder is back at the same path, simply unlock it.

1. Switch only while recovery is locked. If it is already unlocked, turn off automatic unlock in **Password and Keyring…** if enabled, quit all Xed windows and launch Xed without arguments. At **Unlock Recovery**, leave the current folder’s password blank.
2. In **Unlock Recovery**, choose **Open Existing Encrypted Folder…**. Use **Browse…** or enter the absolute path of the private folder containing `key.header`. Enter that folder’s password and choose **Open**.
3. Xed checks the password and reads a valid catalog before changing the setting. It refuses incomplete copies and folders retired by a move. Cancel or failure keeps the previous selection. A successful switch turns off automatic unlock and leaves the other folder and any remaining keyring entry alone.

**Start New Encrypted Folder…** leaves the earlier folder available for switching back. Moving recovery through **Recovery Preferences…** retires the old folder to block stale writes. Its data remains on disk, but Xed cannot reopen it. If the destination volume is unavailable, reconnect it and select the destination folder.

Each folder keeps its own sessions. Switching does not copy or merge work. Keep both locations and passwords if you plan to switch back. A plain launch follows your usual resume setting. If you opened a file while locked, use **Recovery Preferences…** to reach **Unlock Recovery**, then **Manage Sessions…** to open saved work alongside that file.

**Password and Keyring…** accepts the current password and a new password twice. This updates the wrapped key without rewriting the drafts. Restart any other process still using the previous header. An earlier header and its old password can still unlock copies using the same master key. Changing the password cannot revoke those copies.

**Automatic keyring unlock is off by default.** To enable it, enter the current password, leave the new password fields empty and check the keyring option. The desktop Secret Service stores a wrapping key specific to the header. Other applications with access to the unlocked keyring may be able to unlock recovery. Turn it off separately before changing the password. If removal fails, check the desktop keyring for an Xed recovery entry. Keep the password even when automatic unlock works.

The editor keeps its key while the plugin is active. Locking the desktop does not lock an already running editor. Quit all Xed processes to release their keys. Other visible information includes the recovery directory and exclusions in settings, opaque IDs, approximate sizes and update times. Xed’s recent files, legacy settings, swap, backups, and deliberate plaintext exports are outside this protection. Authentication cannot detect replacement by a complete older backup.

With encrypted recovery, **Prepare Merge…** shows the exact path before writing readable files. It prefers a private folder in `$XDG_RUNTIME_DIR`, falling back to a private folder under the user cache (`$XDG_CACHE_HOME/xed/merge/`, normally `~/.cache/xed/merge/`). Check the destination before accepting. Cache files may persist after logout. Cancel creates no copies.

After the file manager opens, choose **Remove Unchanged Copies** when finished or **Keep Files** to clean up manually later. Cleanup checks the exported contents and leaves edited files and unrelated files in place. If the editor closes before cleanup, check the displayed location yourself.

### Recovery folder

Running Xed as root disables recovery and leaves ordinary saving available. Use a folder owned by your user on a filesystem that enforces private permissions. The plugin checks directories (0700), files and locks (0600) and rejects unsafe links. A disk that supplies a source file may still be unsuitable for storing drafts.

Choose an empty private folder in **Recovery Preferences…**. Moving plaintext recovery outside your home requires an extra confirmation because a different disk may lack your home’s encryption. This confirmation cannot override permission checks. The plugin verifies both catalogs and their referenced objects and obtains the new window locks before switching. A failed move leaves the original active. A successful move leaves the previous store with a `moved` marker. Keep it until the new location is verified. Avoid editing the location setting manually.

The current and previous manifests are `catalog.json` and `catalog.previous.json`. Immutable objects live in `objects/`. With encryption enabled, both catalogs and the objects are binary. Include `key.header` in backups. The catalog maps object UUIDs to tabs and records SHA-256 fingerprints. Lock files contain no document text. GLib stages atomic file replacements in the destination directory. Keep the entire store together when backing it up with Xed closed.

### Group I verification

The `--privacy` GUI suite exercises a growing UTF-8 scratchpad, oversized file references, exclusion decisions with live edits, a set-aside original through a symlink, a second process holding a window lock and a move outside a disposable home. The storage tests check both size boundaries, simulated effective UID zero, permissions, failed migration and interrupted cleanup. Permission tests use real mode changes on a local filesystem to simulate unsafe masks. See the [additional filesystem checks](phase1Acceptance.md#sources-missing-files-and-conflicts) on FAT, exFAT and NTFS guest disks.

Run `/usr/bin/python3 tests/gui.py --privacy privacy_lower_limit` to check Ctrl+S, Save All and Save on close after lowering the limit. The test also changes a byte near the end of the original without changing the size or timestamp and verifies that Save leaves the external change intact.

## Troubleshooting and rollback

- **No recovery menu** — Check that the descriptor, module and compiled schema were installed for the same user and restart Xed. Disable the original Restore Tabs plugin.
- **No automatic restore** — Check the resume preference, launch without arguments and inspect the manager for active leases or saved sets. A window containing only untouched blank tabs creates no recovery set.
- **Write failure** — Keep Xed open. Check free space, ownership, permissions and symlinks. Save important drafts separately before attempting repairs.
- **Damaged data** — An unreadable catalog falls back to the previous valid catalog. Individual damaged objects use the affected tab’s earlier draft. Before further changes, copy the complete store with Xed closed or take a filesystem snapshot. Do not run cleanup while diagnosing corruption.
- **Session changed** — Reopen the manager and review the latest snapshot before confirming an update, or save under another name.
- **Rollback** — Save working drafts to ordinary files, disable the plugin and close Xed. Move `libsessionsaver.so` and `sessionsaver.plugin` out of `$XDG_DATA_HOME/xed/plugins/`. Move only `com.github.tudo75.xed-sessionsaver-plugin.gschema.xml` out of `$XDG_DATA_HOME/glib-2.0/schemas/` and recompile that directory with `glib-compile-schemas --strict`. The default data home is `~/.local/share`. Restore any earlier plugin and schema backups. Retain the private recovery directory until you have verified all needed drafts. Legacy plugins cannot read the new snapshots.

## Testing mount handling

`meson test -C build --print-errorlogs` uses private fstab, mountinfo and sysfs fixtures and simulated block-device metadata. It covers missing tables, repeated path separators, missing and substituted volumes, unstable device and inode numbers, nested mounts, exclusions, mapped USB and internal disks, NTFS and stacked filesystems with and without UUIDs. No administrator privileges or changes to real mounts are required.

`/usr/bin/python3 tests/gui.py mount_loss save_as` exercises Save, Save As, restart, conflict detection and normal overwriting of another file. The test changes only an isolated recovery catalog to simulate a missing mount. Physical hot-unplug and desktop logout still require separate testing.

## Group B verification on 2026-12-18

The Meson tests interrupt child processes after an object write and after the previous catalog is published. A separate process tries to clean unused objects during a commit. Tests check that saved drafts and their bases survive unrelated edits, automatic and manual cleanup, and a verified store move. They also inject a no-space error during catalog publication. The GUI test denies object writes and exercises Cancel and Retry. These tests do not fill a physical disk.

The isolated GUI suite ran from an eCryptfs login mount with Xed 3.4.3. The `named_busy` regression holds the writer lock until the name dialog closes. The `view_state` case checks two Unicode scratchpads, a UTF-8 file with a byte order mark and CRLF, tab order, active selection, zero cursor-only writes and an unchanged original. The `fallback` case damages one draft and verifies that the other tab stays current.

The optional `/usr/bin/python3 tests/gui.py checkpoint_benchmark` measured five edits per size with one second of idle time. Publication runs from the keystroke to observing a new catalog generation. The tab-switch measurement runs from the shortcut near the timer deadline to the new window title on the private display.

| File size | Median publication including idle delay | Median tab switch |
|---|---:|---:|
| 4 KiB | 1,020.2 ms | 4.0 ms |
| 1 MiB | 1,054.9 ms | 6.5 ms |

Both runs recorded zero catalog changes during subsequent cursor-only activity. These are local observations and include GTK scheduling and test polling.

## Baseline verification on 2026-12-17

The local branch starts at SessionSaver `592fd8692d9068739d6af2fdce9b3502c2bf8dcf`. The reference Restore Tabs checkout was `b5c22e47e3b4213c80b8b7365eff7a04a389a264`. Baseline tests ran against the installed Xed 3.4.3. The Xed 3.9.5 checkout at `ca4a07a918e5835706d7c13d63f602fb6a15e335` retained the relevant APIs and action IDs in a source comparison. Group C added runtime checks.

The Meson test exercises catalog transactions, competing leases, stale updates, named history, classification, stable sorting, object reuse, corruption fallback, migration, symlink rejection, merge export, source decisions and legacy import. The isolated GUI tests drive the installed editor with XTest. They cover both quit paths, separate windows, named snapshot opening, Ctrl+N, Ctrl+W, crash recovery, failed writes, same-size conflicts, source reappearance, reassociation, recreation, Save As, encoding, exclusions and plugin reactivation.

A small-file comparison on the private display used the ordinary plugin list and the same list with SessionSaver enabled. Five warm runs per configuration followed one warm-up each. Startup ends at the first mapped window. Memory is proportional set size from `smaps_rollup` after a short idle. The editing measurement times a burst of 60 keystrokes and Ctrl+N, subtracting the fixed test delay. It is a coarse responsiveness check.

| Median | Ordinary Xed | With recovery |
|---|---:|---:|
| Warm startup | 318.76 ms | 310.91 ms |
| Idle PSS | 38,026 KiB | 38,520 KiB |
| Editing burst | 4.34 ms | 4.90 ms |

Startup varied between runs. The measured idle PSS increase was 494 KiB. Large workloads, actual power loss, a full physical disk, unusual mount configurations and daily-use acceptance remain outside this run. The failure test denied writes to the object directory. For later encrypted and offline recovery results, see the [Phase 2 acceptance report](phase2Acceptance.md).

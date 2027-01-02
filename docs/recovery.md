# Using SessionSaver & Recovery

The plugin follows the desktop language. Italian translations include the recovery prompts and session manager. If English comes before Italian in your language preferences, the plugin uses English. English is also the fallback for unsupported languages. Changing language does not rename saved sessions or translate your drafts. The instructions below use English labels.

This guide explains how recovery and named sessions behave, and what to do when something goes wrong. To build and install the plugin, see the [README](../README.md#install). It describes the current build, tested on Xed 3.4.3 on Linux Mint.

- **Getting started:** [first run](#first-run), [what closes and what survives](#what-closes-and-what-survives)
- **Named sessions:** [saving](#named-layouts), [opening](#opening-a-layout), [managing](#managing-layouts-and-automatic-recovery)
- **Files that changed or went missing:** [missing files and conflicts](#missing-files-and-independent-edits), [reverting](#reverting-unsaved-files)
- **What is recovered:** [covered locations](#covered-locations-and-exclusions), [encrypted disks](#protected-data-disks), [Cryptomator vaults](#cryptomator-fuse-vaults), [removable drives](#removable-drives), [network shares](#network-shares), [remote folders](#remote-folders)
- **Privacy:** [exclusions and size limit](#privacy-and-maintenance), [encryption](#encrypted-recovery), [recovery folder](#recovery-folder)
- **Problems:** [recover a retired folder](#recover-a-retired-folder), [troubleshooting and rollback](#troubleshooting-and-rollback)

A named session is also called a layout here.

## First run

Disable **Restore Tabs** in Xed's plugin preferences before enabling **SessionSaver & Recovery**. Each window has its own recovery set. Open **Tools → Recovery Preferences…** to check the folder, exclusions, retention and timing. The default is to checkpoint after five seconds of inactivity or thirty seconds of continuous editing. The recovery directory is normally `~/.local/state/xed/session-recovery/`, under `$XDG_STATE_HOME` when set.

The original SessionSaver and Restore Tabs plugins keep lists of file paths in GSettings. This plugin leaves those lists intact. It imports eligible local URIs once per new store, including missing local files. The original Restore Tabs schema must be installed for its URI list to be visible. Empty entries are ignored. These lists contain no unsaved text. Imported named layouts can include sanitized, reference-only locations. Excluded entries remain only in the old settings.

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
- **After normal closes**, only a plain launch reports related windows. This includes windows closed up to 72 hours before the newest eligible window’s last checkpoint, or any time after it. The 72 hours count back from that checkpoint, not from today, so time away from the computer makes no difference. Closing a window without changes leaves its checkpoint time intact.
- **With blank-launch resume disabled**, the first window can still report waiting work. Xed takes the 72-hour cutoff from the initial catalog, so another process closing a newer window during startup cannot hide related work. No saved tabs open automatically. Later windows in the same process stay quiet.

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

The plugin leaves Xed’s logout inhibitor in place. Recovered drafts count as unsaved documents. What you see depends on the desktop:

| Desktop | Logging out with unsaved documents | Tested |
|---|---|---|
| Cinnamon | May warn that there are unsaved documents. Cancel to keep editing or save uncovered work before proceeding. | Real logout and reboot |
| MATE | Uses the same session interface as Cinnamon. | Not in a real session |
| Xfce 4.20 | Log Out, Restart and Shut Down are unavailable in the logout dialog. Close Xed first. Covered drafts return at the next launch. | Simulated session service only |
| Xfce 4.18 | No warning. Save uncovered work before logging out. | Not in a real session |

On all of them the plugin requests a checkpoint on the session query and again when the session ends. On Xfce it asks not to be started again from a saved session. The response budgets are 650 ms and 1.5 seconds respectively. SIGTERM allows up to 1.8 seconds on the main loop before delivery resumes. A stalled main loop, disk failure, forced kill or power cut can lose edits since the most recent completed checkpoint.

Moving the cursor, selecting text or switching tabs alone leaves the idle timer and catalog untouched. The next content or recovery change captures the current view. A normal exit also records a changed view. An unexpected exit can return to the last checkpoint's selection or active tab.

## Named layouts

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

Opening a file or starting Xed with `--new-document` skips automatic resume. If you open the layout from **Manage Sessions** in that new window, update it to `ab` and quit, the first window still holds `a`. A plain launch with resume enabled reopens the newest eligible window. Opening the layout again from **Manage Sessions** can instead offer `a` because it now differs from the saved layout. The dialog shows the working set’s time only. Choose **Open Saved Version** for `ab` or **Resume Unsaved Work** for `a`. To check first, choose **Cancel** and [preview both](#previewing-drafts). You can still retrieve the older set from **Manage Sessions** after opening the saved version.

When a resume skips some tabs because of exclusions or damage, Xed saves the recoverable tabs in a new working set. In the same step it marks the original **Set aside** in **Automatic**, even for an unnamed window. This keeps skipped drafts available without announcing the original as another waiting window on the next launch. If the window belonged to a named layout, reopening the name will offer any pending edits in the new copy. If Xed cannot save that copy or no tabs can be recovered, the original remains unchanged.

To retrieve work you set aside, open that automatic row directly with recovery enabled. This restores its window identity and makes it eligible for automatic resume again. Other pending sets remain available separately. The dismissible window bar summarizes recovered edits, drafts and skipped or unavailable tabs. Source warnings stay in their tabs.

## Managing layouts and automatic recovery

**Save Session As…** (Ctrl+Alt+S) creates a named layout. **Update Named Session…** targets the current name. The manager's **Update…** button targets the selected named session. Replacements require explicit confirmation. Each successful save appends a sequenced event. Opening or renaming a session and automatic checkpoints leave that order unchanged. Deleting a name removes its associations and reveals the previous surviving save.

After you confirm a layout save, you can press Ctrl+Alt+S again even while Xed waits for an earlier checkpoint or checks which tabs to include. Repeated presses open one fresh Save Session As dialog after the save succeeds. They never authorize another save. If you stop tracking while a named save finishes, the stopped set keeps the link to the last successfully saved layout.

**Manage Sessions…** (Ctrl+Alt+M) shows the current name, last named save, automatic status and the layout a window was opened from. Use **[+]** and **[−]** or the right and left arrow keys to inspect a row’s files, folders and status. **Expand All** and **Collapse All** affect the file lists. The manager follows selected rows and expanded lists when a checkpoint, rename or sort moves them.

**Copy Path** — Select a file and press **Ctrl+C**, or right-click it and choose **Copy Path**. **Shift+F10** opens the menu at the focused row. Use **Ctrl+Insert** if your keyboard layouts have no Latin C. Select a layout or recovery row to copy every file it lists, even when collapsed. Use Ctrl+click, Shift+click or Shift+arrow keys to select several rows.

Xed copies one full path per file row in list order. Selecting a file and its parent together includes the file once. If two selected sessions list the same file, its path appears once for each session. Session actions such as **Open**, **Rename** and **Delete** require a single session row.

Scratchpads have no path. If the selection has no locations, your clipboard stays unchanged. Remote references use sanitized URIs. Local names containing line breaks or invalid UTF-8 use escaped file URIs to keep each entry on one line.

<a id="previewing-drafts"></a>
**Preview** — Choose **Preview** (Alt+P) to read unsaved text without opening the session. Select a file or draft with the mouse or the arrow keys and its text appears below the list. Select two, for example with Ctrl+click, to compare them side by side. A session with one tab can be selected directly. Xed remembers whether the preview is on.

- The preview shows up to 200 lines or 16 KiB of the last checkpoint. For an edited file it starts near the first unsaved change and gives the line numbers. Open the session to see the rest.
- You can select and copy text from the preview, but not edit it. Previewing never opens the original file or changes the session, even one in use by another window.
- Files without unsaved changes have no stored text to show. Files you have excluded stay hidden. If the newest draft is damaged, the preview shows the earlier draft that Xed would recover and says so.
- Anyone who can see your screen can read the preview. Turn it off before sharing your screen.

With **Group by Type** and **All**, each named layout leads a block. Every associated recovery set with pending work has its own **Unsaved changes** row, newest checkpoint first. These rows remain visible when you collapse the layout. Clean sets follow them. A file that needs a decision moves the block into **Unresolved / Error**. The filters match individual records, including when a set and its layout appear under the same heading. **Current Window** includes the current name even if you never saved it yourself. Click Type, Saved, Session / File or Tabs to sort, then click again to reverse. Disable grouping for a global sort.

<a id="session-status"></a>
**Status** shows what you get by opening that row. A layout counts only its saved drafts, because it opens files from disk. A recovery row counts its unsaved files and its drafts.

- **1 draft, changed** on a recovery row means the draft's text isn't in the named session, because you edited or added it since. Use **Update Named Session…** to store it there.
- **Unresolved** counts files that need a decision, such as **Source missing** or **Conflict**. Expand the row to see which ones.
- **Source returned** means a missing or disconnected file is back. A file with edits still needs [reattaching](#missing-files-and-independent-edits). One without edits opens normally and isn't counted as unresolved.
- A file that already matches its recovered text has no status and isn't counted. It opens with nothing to save.
- **Excluded** files aren't counted either, because Xed won't open them.
- For network shares and remote folders, the list knows only whether you are connected. It doesn't contact the server, so open the session to find out whether the file there has changed.

The buttons act on the selected row:

- **Open** on a name checks for a live owner or pending work. Open an automatic row directly to resume that exact window, including work **Set aside**. Xed protects unrelated work by opening another window when needed. A live owner keeps its lease. **This window** cannot be opened again.
- **Append** copies the selected layout or checkpoint into this window. It is disabled on the automatic row marked **This window**. You can still append a named layout associated with this window. Each append copies its scratchpads, even when their text matches an open draft. The destination keeps its name and the source stays intact. If a file is already open, appending the layout skips the duplicate reference. To retrieve edits choose the automatic row. Xed skips a file draft only when the original, contents and save format match.
- A different draft of an open file appears as an **Appended copy**. Xed keeps it detached across restarts. Use **Save As** to keep both versions on disk. Ctrl+S offers a checked replacement and merge preparation. Confirming replacement closes just the appended copy after a successful write. **Save Files and Session** then continues with the remaining files and captures the tabs still open. Canceling replacement or a further disk change stops the named save and keeps the copy open. Review the other tab against its own original before saving it.
- **Open** and **Append** wait briefly if a checkpoint is writing. If Xed reports that it is still busy, retry from the manager.
- **Delete** asks for confirmation. Deleting one closed recovery row leaves the layout and other sets intact. Deleting a layout removes its own saved scratchpads and associations while keeping independent automatic sets. Live automatic rows are protected. The default limit of 20 closed clean windows includes windows whose scratchpads already match their layout. It excludes named layouts, pending changes, unresolved work, live windows and sets marked **Set aside** or **Tracking stopped**.

When windows share a file, Xed may show its usual **Edit Anyway** bar. A save in one window can trigger Xed’s disk-change warning in the other. Saving competing edits there runs the conflict check. Opening either window does not start a series of conflict dialogs.

If an automatic checkpoint starts while you enter or confirm a session name, Xed waits briefly for it to finish. If recovery remains busy, a message tells you the session was not saved. Retry when the window is ready.

### Reverting unsaved files

Choose **Tools → Revert Unsaved Files…** (Ctrl+Alt+R) or use **Revert Unsaved Files…** in the resume summary. In Italian, the command is **Scarta modifiche non salvate…**. The checklist uses the current window. **Confirming loses the selected edits, including anything typed since resume.** Check tab numbers if two drafts have the same path. Hover over a row to see its full path.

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

**Excluded directories.** Exclusions follow links on the same share in both directions. A link to an excluded file is omitted from named layouts, including when the share is unregistered. Earlier layouts skip that link on open. Use **Remove Excluded Recovery Files…** to remove saved paths and drafts. A directory exclusion specified through a link also covers its target. If Xed cannot verify an exclusion, it suspends new coverage for affected paths. An already checked copy can stay editable offline under unchanged rules. Reconnect before reviewing or removing saved paths and drafts for a link.

**Slow or stalled connections.** Recovery waits up to five seconds per share read. While a kernel read is still pending, further attempts on that share use the cached copy when available. Up to four such reads can be outstanding across shares. Linux can still delay Xed’s own open and save operations or the file chooser. Avoid forced or lazy unmounts during a save.

**To stop caching**, save pending edits and clear the selection in **Network Shares…**. Previously covered tabs can use **Save As…** to keep a separate copy. Reopen the original for ordinary editing. Re-registering creates a new permission. Earlier encrypted copies remain until [removed](#privacy-and-maintenance).

### Remote folders

1. [Encrypt recovery](#encrypted-recovery) and keep automatic checkpoints enabled. The recovery folder must be available when the server is offline.
2. Connect to a trusted share in your file manager and open a file in Xed. Use a desktop URI such as `davs://example.org/project/notes.txt`, `sftp://example.org/project/notes.txt` or `smb://example.org/share/notes.txt`. For a local WebDAV service, `dav://` also works. Use a secure connection for sensitive files. Recovery encryption only protects the plugin’s store.
3. In that window, open **Tools → Recovery Preferences… → Remote Folders…**. Choose the folder containing the file or any parent up to the connected share root, then choose **Apply**. The selection covers that folder and **all subfolders** across windows. Selecting the share root caches every eligible file you open on that share, including clean files. Xed does not scan or download unopened files. Earlier direct-only selections stay narrow until you check **Include subfolders for this earlier selection**.
4. Allow a checkpoint or quit normally before disconnecting. Automatic recovery caches clean files as well as edits. Named layouts keep references. Resume the automatic window to edit offline, even if the underlying file was clean when you disconnected.
5. Reconnect through the file manager using the same server, account and mount root. Choose **Retry** on the tab. After a quick remount, the desktop may briefly report the old connection as unavailable. Give it a moment and choose **Retry** again. A clean copy can refresh from the server. If an edited copy needs reattachment, check the location and confirm. Reattachment leaves edits unsaved. For independent changes, review the conflict or prepare a merge.

**Choosing a scope.** Selecting `smb://example.org/share/project/` includes `project/src/notes.txt` and leaves `project-private/` outside the selection. Use **Excluded directories** for a private subfolder or **Toggle Recovery for This Tab** for a single file. These choices take precedence over every registration. Remote exclusions ignore the user name and compare decoded paths without regard to case, even on case-sensitive servers. The document size limit still applies. A server-side link or alias can lead outside the selected tree without revealing the target to Xed. Only select trees whose contents and links you trust.

**Saving.** On the first save anywhere in the tree, check both the file address and the selected root. After a successful save, Xed remembers your confirmation for the entire tree across tabs and windows in that process. A restart, a detected disconnection or a new folder registration requires confirmation again. Every write still checks the current contents and version tag. If the service cannot create a backup, you can explicitly allow that one save without a backup. The global preference stays unchanged.

Ctrl+S, **Save Files and Session**, and **Save** in the Ctrl+W and Close All prompts share these checks. In a mixed selection the plugin saves selected remote files first. If you cancel a check or a save fails, the tabs stay open. Completed saves still take effect. If the file is missing, the connection fails or no usable version tag is available, keep the draft and use **Save As…** for a separate copy. Remote providers differ in how precisely they detect simultaneous writes.

**Slow connections.** The plugin requests cancellation after five seconds for each connection check, complete file read or upload. A large file can hit this limit even while data is moving. If a tab shows **Source unavailable**, check the server copy and choose **Retry** when the connection improves. A timed-out upload may already have reached the server. Use **Save As…** to keep a local copy if timeouts persist.

**What qualifies.** Use a connection already mounted by the desktop. Log in through the file manager. An address can include a user name, as in `sftp://user@example.org/project/notes.txt`. The encrypted folder registration and automatic recovery record retain it. Reconnect under the same name. Named layouts omit the user name, so check the account when opening a layout. Exclusions apply across accounts. Addresses containing passwords, authentication parameters, query strings, fragments or ambiguous path separators cannot be registered. For system-mounted SMB or NFS paths use [Network Shares](#network-shares). A GVfs FUSE shortcut does not qualify. For a WebDAV vault, keep the same address, port and folder. Xed creates no identifier on the server. An identical address and mount root can still hide a server change or a different account when the service omits the user name. Only enroll folders where you control that mapping.

**Stopping recovery.** Selecting a parent combines earlier selections beneath it on the same connection into one tree. Existing drafts keep their identities. Save pending edits before clearing a selection. Clearing the parent stops recovery and withdraws write permission from open tabs throughout the tree, including those earlier selections. Use **Save As…** to keep any further edits separately, then close the tab and reopen the original file for ordinary Xed saving. Old copies may remain encrypted. Re-enrolling creates a new permission and does not reconnect drafts from a withdrawn permission. Review exclusions and existing records separately.

## Privacy and maintenance

**Recovery defaults to plaintext.** You can [encrypt the recovery folder](#encrypted-recovery). Open **Tools → Recovery Preferences…** (Ctrl+Alt+P) before working with sensitive material. Exclude directories before opening files. For a scratchpad, use **Toggle Recovery for This Tab** before typing or pasting sensitive text. The directory rules themselves are visible in your user settings.

Turning recovery off for one tab immediately starts removing that tab’s automatic record, including its base and previous draft, from both catalogs. You can keep editing. Save the tab normally before closing it, or turn recovery back on to resume checkpoints. Other windows, separately saved layouts and other copies of the same file keep their records. Only objects no longer needed by either catalog are removed.

If cleanup fails, the tab stays excluded and Xed warns that earlier data may remain. Check the storage permissions and available space. Use **Clean Unused Recovery Files** to clear files no session needs. For a file that is still listed, review the directory exclusion options below. Previous stores, backups and exported files are separate copies.

### Document size

**Maximum document size (MiB)** defaults to 10 and accepts 1–1024. Both the source bytes and the editor’s UTF-8 text must fit. A tab marked **Over size limit — edits not recovered** needs a normal save. The last eligible draft can still be recovered, but newer edits are outside that checkpoint. Closing asks what to do with those edits. Shrink a scratchpad or use Save As for a smaller file to restore coverage. For a clean oversized file, open its named layout to reopen the file. Automatic resume skips it.

If you lower the limit while editing a previously covered file, Save still checks the original against its recorded fingerprint. An unchanged original can be saved normally. If the check fails, review the disk file or use **Save As…** to keep a separate copy.

### Excluding a directory after saving

When you add a rule, Xed checks named layouts, automatic sets, set-aside originals and earlier versions. If nothing matches, the rule takes effect without deleting anything. Otherwise, review the counts for matching files, sessions and stored draft versions.

- **Keep Them** applies the rule to future captures. Earlier filenames, paths and drafts can remain readable in the recovery folder.
- **Remove Recovery Files** clears matching paths and drafts, including earlier versions. It also deletes **all unused recovery files** in the active recovery folder. Check the file list before confirming **Discard Stored Drafts**. Your original files and open edits stay intact. Save open edits normally to keep them.
- **Cancel** at either prompt leaves the new exclusion unapplied and the recovery files unchanged.

Use **Remove Excluded Recovery Files…** to repeat cleanup with your saved rules. If another Xed process owns a listed window, close it and try again. If no matches remain, the button immediately clears unused recovery files across the active folder without asking again.

### Unused recovery files

An interrupted checkpoint or cleanup can leave a copy of text that no session or fallback version uses. These files can survive later checkpoints. They do not appear in **Manage Sessions** and Xed cannot restore them. They can contain edits or come from locations outside your exclusions.

**Clean Unused Recovery Files** deletes only these unused files. Both cleanup buttons preserve files needed by remaining sessions and their fallback versions. Ordinary checkpoints also remove older copies as they fall out of use.

Both buttons report the number and total size of recovery files deleted or tell you when there was nothing to remove. One document can have several recovery files, such as the original text, a draft and its previous version. If cleanup only removes a saved path, Xed reports that separately.

Cleanup cannot guarantee secure erasure. Backups, earlier recovery folders, merge exports and Xed’s recent-file history can retain copies or paths.

**Missing text after a crash?** An interrupted checkpoint may have left a copy that Xed cannot restore. Before running cleanup or moving recovery, preserve a private copy of the entire recovery folder, including the encryption header if present. Keep the copy secure. It can contain unsaved work and is outside automatic cleanup.

**Automatic cleanup.** While the plugin is running, it checks for unused recovery files at most once every 24 hours per folder. It can delete them once they are **seven days old**, measured from the last time the file was written. This can be earlier than when the copy fell out of use. The system clock and file timestamps affect the cutoff.

Xed keeps copies needed for recovery, including previous versions. Automatic cleanup waits while recovery is locked or either catalog is missing or cannot be verified. It can also be delayed if Xed is busy or closes soon after startup. The seven days apply only to background cleanup. Ordinary checkpoints still retire old versions as they fall out of use, and explicit cleanup can delete unused files immediately.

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

**Start New Encrypted Folder…** leaves the earlier folder available for switching back. Moving recovery through **Recovery Preferences…** retires the old folder to block stale writes. If the destination volume is unavailable, reconnect it and select the destination folder. If it is permanently lost, you can [recover a copy of the retired folder](#recover-a-retired-folder).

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

<a id="recover-an-earlier-encrypted-folder"></a>
### Recover a retired folder

If the newer folder is temporarily unavailable, reconnect it first. If you need the older work, **restore a separate copy**. It contains only what was saved at the time of the move. Later edits are missing, and older drafts may already have been saved or discarded.

This also works with the **original plaintext folder left behind when you first enabled encryption**. You don't need the password of the newer encrypted folder to recover that earlier snapshot. It cannot recover edits made after you enabled encryption.

Save open edits normally, record your current folder and quit **all** Xed processes. Leave both the newer folder and the retired original alone. The old folder's `moved` file prevents stale writes. If it contains the literal word `incomplete`, you have an interrupted copy. **Never remove that marker or use that copy.**

#### Check and restore a copy

In a terminal, substitute your own folder names, with the old folder first. Choose a separate new or empty private folder (0700) whose parent already exists.

```sh
xed-recovery-restore "$HOME/old-recovery" "$HOME/recovered-copy"
```

If you built without installing system-wide, use `./build/xed-recovery-restore` from the project folder. The command leaves Xed’s settings unchanged.

- **Plaintext original** — Type `ENCRYPT` and enter a new password twice to protect the copy. Save that password. The command encrypts the records before writing them. The original still contains readable text. Type `PLAINTEXT` only if you want another readable copy of your drafts and paths. Press Enter alone to cancel.
- **Encrypted original** — Enter the password in use at the time of the move. The copy stays encrypted with that password. A missing or damaged key does not authorize plaintext recovery.

The command checks the marker, available catalogs and the drafts, earlier versions and original text they reference. Plaintext checksums detect damage but cannot establish who created the files. Use only a trusted snapshot. If some records are damaged, unreadable or missing, press Enter to cancel or type `RESTORE` to accept a partial copy. Some tabs may be missing or older. A wrong password, invalid marker, unsupported version or no usable catalog stops the restore.

On failure or Ctrl+C the command tries to remove its partial copy. After a crash or power loss, the new folder may remain marked `incomplete`. Retry with a different new folder.

#### Copy by hand

1. Confirm the original move completed. In a retired plaintext folder, `moved` is a regular text file beside `catalog.json`. It contains the absolute path of the destination, even when the move first enabled encryption. In a retired encrypted folder the marker is encrypted too. If you are unsure, use the command above.
2. Copy the entire old folder into a separate private location, including the catalogs, `objects/` and, for encrypted stores, `key.header`. Preserve permissions (0700 for directories and 0600 for files). Do not use links. Check the copy finished without errors.
3. In **the copy only**, rename `moved` to `moved.retired` in the file manager. Xed checks the exact name `moved`. Renaming it does not change encryption. To encrypt a plaintext copy directly, use the command instead.

A manual copy skips the integrity checks and may bring back permissions you later withdrew. Clear unwanted permissions in **Recovery Preferences…** before opening files from those locations.

#### Open the restored copy

**If Xed already uses encrypted recovery and the copy is encrypted**, launch Xed and follow [Open Existing Encrypted Folder…](#encrypted-recovery) in **Unlock Recovery**. Select the copy and enter its password. You do not need to unlock the current folder.

**For a plaintext copy, or if Xed currently uses plaintext recovery**, the ordinary folder field starts a move and requires an empty folder. To select an existing copy, keep Xed closed and use **dconf Editor** under `/com/github/tudo75/xed-sessionsaver-plugin/`. Record the old values first. If `pending-encrypted-directory` is nonempty, stop and resolve the interrupted move before changing settings.

1. Set `keyring` to `false`. This turns off automatic unlock and leaves any stored key alone.
2. Set `directory` to the copy's full absolute path. Do not use `~` or a shell variable. Double-check that the catalogs are directly inside that folder.
3. For a **plaintext copy**, reset `encrypted-directory` to its empty default. **Future checkpoints will be plaintext too.** For an **encrypted copy**, set `encrypted-directory` to the same absolute path as `directory`. This setting takes precedence at startup.
4. Start Xed and check **Manage Sessions…**. To undo the switch, quit Xed and restore the settings you recorded. Switching folders does not merge their contents.

#### Match a disconnected draft to its source

The command drops old drive, share and remote folder permissions from both catalogs. It keeps each file's saved location and identity when available. It does not log a list of private paths. Reapproving a location creates a new permission and may leave older drafts detached.

1. Before using **Save As…**, expand the recovery set in **Manage Sessions…** (Ctrl+Alt+M). Check the file and folder, or use **Copy Path** (Ctrl+C) on the file or the whole session. Remote URIs are sanitized. Scratchpads have no location.
2. A mount path can be reused. Verify the drive or server independently. If it is offline or uncertain, keep the draft and use **Save As…** to save a separate private file.
3. Once you have the right source, compare it with your separate copy in a diff tool. For an available source in conflict, [Prepare Merge…](#missing-files-and-independent-edits) can also export the base, recovered and current text. Keep the original recovery folder until you have checked everything you need.

## Troubleshooting and rollback

- **No recovery menu** — Check that **SessionSaver & Recovery** is turned on under **Edit → Preferences → Plugins** and that **Restore Tabs** is off, then restart Xed. If it still fails, install again. Keep only one copy: either for all users or for your own account.
- **No automatic restore** — Check the resume preference, launch without arguments and inspect the manager for active leases or saved sets. A window containing only untouched blank tabs creates no recovery set.
- **Write failure** — Keep Xed open. Check free space, ownership, permissions and symlinks. Save important drafts separately before attempting repairs.
- **Damaged data** — An unreadable catalog falls back to the previous valid catalog. Individual damaged objects use the affected tab’s earlier draft. Before further changes, copy the complete store with Xed closed or take a filesystem snapshot. Do not run cleanup while diagnosing corruption.
- **Session changed** — Reopen the manager and review the latest snapshot before confirming an update, or save under another name.
- **Rollback** — Save working drafts to ordinary files, disable the plugin and close Xed. If you installed for all users, use the [uninstall steps](../README.md#uninstall). For an own-account install, move `libsessionsaver.so` and `sessionsaver.plugin` out of `$XDG_DATA_HOME/xed/plugins/`. Also move the plugin’s `com.github.tudo75.xed-sessionsaver-plugin.mo` files from the language folders under `$XDG_DATA_HOME/xed/plugins/sessionsaver/locale/`, leaving other catalogs in place. Move only `com.github.tudo75.xed-sessionsaver-plugin.gschema.xml` out of `$XDG_DATA_HOME/glib-2.0/schemas/` and recompile that directory with `glib-compile-schemas --strict`. The default data home is `~/.local/share`. Restore any earlier plugin and schema backups. Retain the private recovery directory until you have verified all needed drafts. The original SessionSaver and Restore Tabs plugins keep only lists of file paths in Xed’s settings (GSettings). They cannot read the layouts and drafts in this plugin’s recovery directory.

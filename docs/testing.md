# What the tests cover

This is for people working on the plugin. [CONTRIBUTING.md](../CONTRIBUTING.md#build-and-test) has the commands and setup. The [Phase 1](phase1Acceptance.md) and [Phase 2](phase2Acceptance.md) acceptance records list full results by version. The [user guide](recovery.md) describes the behaviour being tested.

## Isolated tests

The [test commands](../CONTRIBUTING.md#build-and-test) run against the same plugin in fresh profiles. The `--resume` suite covers unchanged and edited scratchpads, unchanged closes, opening the manager while a large background file loads, saved and pending versions, partial recovery after exclusions or damage, typing during Open, shared files, owner activation, a separate lease holder that cannot be focused, reference-only tabs, source return and explicit launch requests. The reference checks use a separate local mount and an unavailable remote URI. The live mount check redirects a symlink to a different filesystem and verifies that editing and Save As leave both sources untouched. See [the vault checks](protectedRecoveryPlan.md#dynamic-vaults) for separate FUSE coverage. The [remote tests](protectedRecoveryPlan.md#remote-folders) exercise separate desktop connections. Cross-desktop focus policies still need manual testing.

The default scenario `view_state` restores an edited file whose folder and file names both contain spaces. After the restart, the tab must still be attached to that file, not just hold its recovered text.

The `--waiting` suite uses three dirty windows and forced termination, then backdates disposable checkpoints to simulate an idle window and a weekend away. It checks file launches, ordinary closes, the resume preference, an external lease, later windows, plugin reactivation and a combined summary with an excluded file. Inspect the `waiting-*.png` screenshots. To check dismissal, click × on the bar and type into the active document. Quit and reopen the requested file. The edit should be in its automatic set and the original file should be unchanged. The storage tests also cover the exact 72-hour boundary, a later close, scratchpad matches, a competing launch, cancellation and failed notice publication.

The `--layouts` cases exercise immediate process termination, cancellation, native saves with recovery off, privacy warnings and exclusions, named updates, and a separate store for a version 1 trial. The storage tests cover failed publication, concurrent updates, detached file references, sequencing, URI sanitization and format rejection. The original trial reader also rejected a disposable version 2 store with both catalog and object checksums unchanged.

The `--revert` suite opens the checklist from the resume summary and the Tools shortcut. Inspect `revert-defaults.png`, `revert-none.png`, `revert-both.png` and `revert-draft.png` for the warning, disabled rows and counts. The tests compare document IDs, disk contents, new bases, active tab, cursor and saved layout. They also remove a source, rewrite a file with the same size and timestamp, and deliver a delayed clipboard paste while the checklist is open. The `revert_bom` case checks a newly added UTF-8 byte order mark. The `revert_lines` case checks the exact bytes saved after typing at a shortened line end in both CRLF and LF files.

The `manager_status` case in the `--manager` suite reads the **Unresolved** list through the clipboard. It checks a missing file, a returned file with edits, a file that already matches its recovered text and an excluded one. Inspect `status-counts.png`, `status-changed.png` and `status-offer.png` for the totals. `remote_status` in `--remote` does the same for a WebDAV file that was disconnected and reconnected, with and without edits. The storage tests check every label and total, that a reconnected share is not read, and that the stored catalog stays unchanged.

The `manager_preview` case in the `--manager` suite reads the preview through the clipboard for a scratchpad and for two drafts of one file. It checks that both catalogs and the source keep their contents and times, and that excluding the file from outside removes text already on screen. Inspect `preview-compare.png` and `preview-excluded.png`. The `--protected` suite checks that a locked store opens the password prompt instead of the manager. After unlocking, it reads a draft in the preview and looks for its text in the encrypted store and the log. The storage tests cover where a page starts and ends, line endings, long lines, encrypted stores, a set owned by another window and damaged drafts.

### Translations

`tests/translations.py` extracts messages into a temporary folder and compares active identifiers, contexts and plurals with each catalog. It checks the source list, common UI calls, formatting, Italian completeness and exact agreement between English translations and source text. It also checks for duplicate keyboard shortcuts in the plaintext and encrypted versions of Recovery Preferences. Deliberately damaged examples include two Italian buttons sharing Alt+R. The build and package jobs check both compiled catalogs and the descriptor, including the distinct Italian labels for damaged sessions and damaged documents.

`--localization` loads the per-user installation in Italian. It checks the name and description through libpeas. A test-only GTK module checks menu and dialog labels, one and two tabs, the preview hint, a discard warning and Xed’s gettext domain. It reports only fixed markers. The test cancels the warning, closes Xed and resumes both drafts with `LANGUAGE=en:it`. It checks the English UI and the next edit, then verifies English fallback for an unsupported language. Inspect `italian-preferences.png`, `italian-manager.png` and `italian-revert.png` for clipping and mnemonic conflicts. The other suites use English.

### Closing and logout

The isolated `--lifecycle` tests use Xvfb and Metacity. They click the title-bar close button, exercise mixed windows and tracking changes, deny writes and deliver real SIGTERM to disposable Xed processes. The `large_save` case saves an 11 MiB file on quit and verifies that the covered file’s edits survive without a second quit request. A private session service observed two “There are unsaved documents” inhibitors and no release on cancellation. Both windows stayed modified and retained their leases. The simulated end request preserved edits made after cancellation. `desktop_end` simulates the session service of Cinnamon and MATE, and `desktop_end_xfce` that of Xfce. These tests do not exercise any desktop’s actual confirmation dialog or reboot a computer.

The [separate Cinnamon guest run](phase1Acceptance.md#cinnamon-and-termination-evidence) confirmed both inhibitors, cancellation, logout and a real reboot. Both windows recovered their final edits. For a repeat on another system, use a disposable Cinnamon login with an isolated version 2 folder. Edit a local file and a scratchpad in separate windows. Note each checkpoint and add a distinct final character. Cancel logout once and confirm the tabs remain editable. Continue logout, then compare the restored texts, source files and unset `closed_at` fields before closing a window normally. Repeat for restart with one window idle. Record the warning, whether logout proceeded and the last recovered character in each window.

### Exclusions, size limit and moving the store

The default GUI scenario `maintenance` restarts Xed with an old unpublished file, a recent one and an old draft that a session still needs. Only the old unpublished file should disappear. The test allows for the one-minute deferral if the worker is busy at startup. The storage tests exercise the seven-day cutoff, the rolling 24-hour interval across store instances, a future-dated maintenance marker, writer contention, both catalog generations, previous drafts, invalid or missing catalogs, unsafe links, retired stores and locked and unlocked encrypted stores. They use synthetic times and disposable files. The `maintenance_batch` test makes a second writer publish a reference to one candidate between enumeration and deletion. The batch must keep that copy readable and remove the other candidate.

The `--privacy` GUI suite exercises a growing UTF-8 scratchpad, oversized file references, exclusion decisions with live edits, a set-aside original through a symlink, a second process holding a window lock and a move outside a disposable home. The storage tests check both size boundaries, simulated effective UID zero, permissions, failed migration and interrupted cleanup. Permission tests use real mode changes on a local filesystem to simulate unsafe masks. See the [additional filesystem checks](phase1Acceptance.md#sources-missing-files-and-conflicts) on FAT, exFAT and NTFS guest disks.

The `privacy_cleanup` case applies a rule with no matches and verifies that an unused recovery file survives until explicit cleanup. It checks deletion before the first dialog response, repeats cleanup with nothing left to remove and verifies an unrelated draft. It also runs **Clean Unused Recovery Files** with two unused copies and again with none. Check the counts and sizes in `clean-unused-removed.png` and the empty result in `clean-unused-empty.png`. The `privacy_live` case checks that an unused file survives Cancel and Keep Them and disappears with confirmed removal. The storage tests check file counts and byte totals after an interruption, an empty sweep and removal of a previous version alongside an unrelated unused file.

Run `/usr/bin/python3 tests/gui.py --privacy privacy_lower_limit` to check Ctrl+S, Save All and Save on close after lowering the limit. The test also changes a byte near the end of the original without changing the size or timestamp and verifies that Save leaves the external change intact.

The Meson test `restore retired store` runs the command through a private terminal with disposable plaintext and encrypted stores. It restores ordinary plaintext moves and the folder left after first encryption to both plaintext and newly encrypted destinations. It checks password confirmation, plaintext catalog and object checksums, missing headers and interrupted conversions. The `--protected` GUI suite also copies the original pre-encryption store, renames only the copy's marker, switches settings in its private profile and checks that a new edit reaches only the copy.

The command test checks hidden password entry, cancellation, the original files and their modification times, a complete copy, and explicit partial recovery with missing objects or a damaged current catalog. Unsafe links, incorrect passwords, invalid markers and two damaged catalogs must stop the restore. Destinations inside read-only and setgid parents must work, and permissions for mounts and remote folders must be absent from both restored catalogs while per-file source locations and identities remain. `tests/read-faults.c` is preloaded to simulate a disk read error in an object or catalog, and Ctrl+C during the copy. It is not evidence about a real failing disk.

### Known diagnostics

The GUI harness ran on Xed 3.4.3 and a private build of Xed 3.9.5. A delayed launch reproduced lost keystrokes in the manager test. The harness now waits for a new active window and checks both the process ID and the X11 window ID because a restart can reuse an ID.

With all plugins disabled, Xed 3.9.5 calls `_xed_cmd_search_clear_highlight` during search bar initialization, before assigning the parent window. The harness checks that exact assertion against a plugin-free control as described in [issue #9](https://github.com/p20bolin/xed-sessionsaver-plugin/issues/9). A separate shutdown assertion reproduced in the shared-file scenario on 3.4.3. A debugger trace identified Xed’s asynchronous `EditPaste` lookup after its action group was destroyed. The `late_clipboard` test deliberately withholds clipboard replies until after the second window closes. It reproduced the GTK assertion on the Group D build even after pending display events had drained. The window now retains the action group until the last reference is released. The delayed replies, `shared`, `view_state` and `fallback` passed with the fix. Unexpected diagnostics still fail the suite.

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

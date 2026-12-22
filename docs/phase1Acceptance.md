# Phase 1 acceptance record

Tested **2026-12-20** on the fork’s [main at 755e075](https://github.com/p20bolin/xed-sessionsaver-plugin/commit/755e075384d6a58b2fc503b69e2b991204f52403) with **Xed 3.4.3+victoria**, Linux Mint 21.2 and a fresh version 2 store for each run. The branch, version and setup here apply to every [§10](keepUnsavedChgsPlan.md#10-test-plan-and-maintainer-review) row below.

The maintainer reported daily-use testing of 1C and 1D, including overlapping edits in multiple windows interrupted by Ctrl+C and pkill. A few observations still need reproduction or a decision. This report distinguishes those observations from the controlled tests.

## Maintainer filesystem observations

These field observations supplement S2 and S5–S7. The exact build and launch sequence were not recorded.

- **Moved local file.** The maintainer moved a source within the home directory and tried both ways of reconnecting it. **Locate Original** let them select the file at its new location. In a separate trial, they left the draft detached, recovered the session and later moved the file back. The draft retained its missing-source status across recovery and could be reattached at the original path.
- **VeraCrypt volume.** The maintainer recalls adding a file from a mounted volume to a session, editing it and seeing **Excluded from recovery**. After unmounting, the file appeared as **Source missing**. After remounting, the maintainer recalls a prompt to reattach the modified buffer to its base, while an unmodified file reconnected automatically. The exact wording and what triggered the prompt remain unverified.

The VeraCrypt observation concerns reconnecting a source. It does not establish that excluded edits survived a restart. In Phase 1, a named layout can retain a reference to an uncovered file. Explicitly exclude sensitive locations before saving a layout to omit paths and filenames as well.

## What ran

For compatibility, the [independent WSL2 run on Xed 3.9.5 in PR #17](https://github.com/p20bolin/xed-sessionsaver-plugin/pull/17#issuecomment-7872617343) passed all eight GUI suites and the forced-delay checks at `7d4a63d`. Its Git tree matches `755e075`. The measurements and row-by-row results below are from the Xed 3.4.3 run.

- **Store** refers to the Meson suite, including catalog, mount, privacy, layout, routing and manager tests in [tests](../tests). The suite passed with fatal GLib warnings enabled.
- **GUI** refers to [tests/gui.py](../tests/gui.py) on Xvfb with Metacity, a disposable profile on eCryptfs, local D-Bus, settings and XDG directories. The [eight standard commands](../CONTRIBUTING.md#build-and-test) passed all **81 scenarios** with diagnostic checks enabled. Counts were 19 default, 8 layouts, 14 resume, 11 lifecycle, 5 waiting, 9 manager, 8 revert and 7 privacy. Both optional benchmarks also completed.
- **Extra** denotes targeted GUI exercises using the harness outside the regular suites. **Guest** denotes additional tests in an offline QEMU/KVM machine with disposable disks. The desktop tests ran Cinnamon 2D and the real Cinnamon session manager on Xvfb. The boot disk, user and login were private to the guest. No active host session was logged out or restarted.
- A plain start means opening Xed with no arguments. File means passing a local file to Xed. Manager means opening a saved entry explicitly. All reported document text is synthetic. The external services, device identities and injected faults represented by fixtures are identified below.

## Recovery and checkpoint cost

| ID | Coverage and launch | Observed disk and recovery state |
|---|---|---|
| I1 | GUI file → plain, `view_state`, `smoke`, `encoding`, `explicit` | With a Unicode filename, the file edit and two scratchpads retained three IDs and tab order. The selected character in `aé` was replaced on resume, giving `ak` alongside `bβz`. BOM, CRLF, implicit newline and source bytes survived. Explicit saves retained CRLF and ISO-8859-1. |
| I2 | Store `draft_tests`, GUI plain `fallback` | Damage after unrelated commits, cleanup and migration recovered the prior matched pair. In the GUI `ad` fell back to `a` while `bc` stayed current. The damaged set was retained separately. |
| I3 | Store drafts, GUI file → plain `view_state`, `revert_history` | Cursor and selection changes alone left the generation unchanged. A real edit and close preserved view state. Reverting `basea` started a new series. After restart `basecd` had only `basec` as fallback. Original stayed `base`. |
| I4 | Store `publication_tests`, separate child processes | Interrupted object and catalog writes left the previous commit usable. The cleaner waited for the writer. A damaged current manifest left both earlier drafts retrievable and destructive cleanup was refused. |
| I5 | GUI new document `failure`, `write_failure`, guest full filesystem, benchmarks | Denied writes and a 2 MiB guest tmpfs filled to zero free blocks both kept the last checkpoint and window open. Cancel kept `a` in storage. Freeing space and Retry committed `ar`. No host disk was filled. |

### Timing observations

Each checkpoint row gives the median of five edits, including a configured one-second idle delay. A tab switch was requested as that delay expired. Cursor-only activity produced **zero catalog generation changes** at both sizes.

| eCryptfs file | Edit to publication | Tab switch |
|---|---:|---:|
| 4 KiB | 1,033.5 ms | 4.9 ms |
| 1 MiB | 1,072.1 ms | 9.3 ms |

| Warm file launch | Median startup | Idle PSS | 60 keystrokes and new tab |
|---|---:|---:|---:|
| Ordinary plugins | 323.35 ms | 27,549 KiB | 4.88 ms |
| With SessionSaver | 350.22 ms | 28,637 KiB | 5.07 ms |
| Difference | +26.87 ms | +1,088 KiB | +0.19 ms |

Five measured runs per configuration followed one warm-up. Both differences subject to §5 targets were below 50 ms and 10 MiB respectively. Other tests were active. These are local observations, including scheduling and polling.

## Sources, missing files and conflicts

| ID | Coverage and launch | Observed disk and recovery state |
|---|---|---|
| S1 | Guest file → quit → plain, Store `mounts`, GUI `reattach`, `changed_source` | Real ext4 root, FAT via fstab auto, exFAT and NTFS3 disk images each kept `base` on disk. Recovered `basex` advanced to `basexz` with the original document ID. The eCryptfs GUI exercised save, recreation and conflict. Mount fixtures varied backing UUID availability and device numbers. |
| S2 | Store mount and reference fixtures, GUI `layout_references`, `reopen_references`, `privacy_limit`, Manager | Reference-only entries kept just URI, document ID and reference flag. Local, remote, missing and covered tabs reopened in order. A returning reference loaded and the automatic record contained only the covered local file. Explicit exclusions removed metadata. USB, SSHFS, noauto, network and vault classifications use fixtures. No live credentials, network provider or unlocked vault were required. |
| S3 | GUI `mount_loss`, guest plain twice with nofail FAT absent | A writable underlying directory remained empty. The status stayed unavailable, the base was `base` and the same draft advanced from `basexz` through `basexzg` to `basexzgg`. |
| S4 | Store mount fixtures, GUI `live_mount`, guest volume substitution | Mounting exFAT with a different UUID on the FAT path kept the FAT identity, blocked Save and left the exFAT file at `other`. The draft advanced to `basexzggg`. Returning the FAT disk showed Source returned with the same UUID, base and latest draft. An extra eCryptfs check exercised Retry and Save with a mismatched backing UUID. |
| S5 | GUI `recovery`, `source_returns`, `smoke`, file → repeated plain | Missing clean entries stayed discoverable. Detached edits retained URI, document ID and base through restarts. Untitled tabs had no missing-source status. |
| S6 | GUI `reattach`, `source_returns`, `recovery`, `live_mount`, `load_race` | A returned base allowed reattachment. A returned matching draft became clean without changing ID. Different text produced a conflict and survived Ctrl+S. Losing or changing the source during loading preserved the draft. |
| S7 | GUI `save_as`, `reattach`, `mount_loss`, extra file → plain | Canceled Save As retained the missing record. Completed Save As used the new URI. Exclusive recreation succeeded on the original disk. A competing creator inserted `winner` during confirmation. Its bytes survived, with `basez` still recoverable against `base`. |
| S8 | GUI `recovery`, `changed_source`, `privacy_lower_limit`, guest file → plain | Same-length changes with the old timestamp did not displace the editing base. A further write during confirmation preserved `third` and the `samed` draft. Merge produced `base`, `basex`, `other` in a 0700 directory with 0600 files. With an intentionally absent base, Xed explained its absence and exported only recovered and current text. |

## Named saves and window identity

| ID | Coverage and launch | Observed disk and recovery state |
|---|---|---|
| N1 | GUI `layouts`, `layout_off`, `layout_references`, `layout_update` | Cancel left the catalog intact. Save Session Only kept originals and committed covered edits to automatic recovery. Save Files and Session wrote files. Adding and then excluding a reference changed the privacy note and omissions. |
| N2 | GUI `layouts`, extra SIGKILL → Manager, Store layouts | An immediate kill after the named commit recovered file draft `basex` and note `n` under the same window ID. Editing the note yielded `nw`, source `base` unchanged. Failed publication left the complete catalog unchanged. |
| N2 · Repeat request | GUI `named_busy`, `layout_timers`, `layout_empty_checkpoint` | Blocking the writer during a prior checkpoint and during Save produced one committed save and one fresh dialog, which could be canceled. No duplicate history entry. |
| N3 | GUI `layout_off`, `layout_references`, `privacy_limit`, Store layout | With recovery off the explicit save preserved the note and saved files without an automatic row. In an extra GUI run the warning named the excluded and oversize tabs. Both remained dirty, only the oversize reference entered the layout, and the covered edit and note committed together. No excluded payload entered recovery. |
| N4 | Store transactions and layouts, GUI `multi`, `layout_duplicate_name` | A, B, A retained event order. A stale update was refused. Renaming and deleting A left B as last save and retained automatic work. Independent windows survived. |
| N5 | Store legacy import and version rejection, GUI `layout_trial` | Import twice ignored empty URIs and did not duplicate entries. Both v1 catalog variants were protected, including the fallback object. Cancel and selection of a fresh v2 store left both trial catalogs intact. The current store reader in v1 mode rejected v2. The original baseline binary check is recorded in the [guide](testing.md#isolated-tests). |
| N6 | GUI `saved_version`, `partial_resume`, `open_while_typing`, Store routing | Explicit Open read the newer disk version. Pending edits retained identity. Partial resume protected skipped work and newer edits. Publication failure kept the offer. Edits during a delayed Open survived separately. |
| N7 | Extra Manager → named Update, Save As and Delete, Store layout | After updating P and saving Q, only Q offered the subsequent Q edit. With a fixture assigning Q as last save and P as current, Update changed P alone. Deleting P then opened Save Session As. Q kept its own text. See the scratchpad observation below. |
| N8 | GUI `saved_version`, `manager`, `scratchpad`, `restore_timers` | Opening the saved layout set aside the offered work once. Direct resume cleared the flag. Cancel preserved the offer. Due checkpoints completed. Reopening the same unchanged note repeatedly produced no extra offers. |
| N9 | GUI `live_owner`, Store routing and leases | A live owner took precedence. The newest eligible pending set survived newer clean and bypassed rows. A separate lease holder without an activation handler retained its lease. |

**Scratchpad observation.** One run saved P with `a`, closed it, opened P in a different window, updated P to `ab`, then saved Q and edited Q further. Opening P offered the older window’s `a`. The Q edit remained under Q. This follows [§7.6](keepUnsavedChgsPlan.md#76-restore-decision-table), which compares each working set against the *current* layout. A previously matching scratchpad can thus become pending when another window replaces the layout. Repeating the targeting test without changing the saved P scratchpad removed this extra offer. This is separate from opening two tabs on a single crash recovery.

## Manager and selective revert

| ID | Coverage and launch | Observed disk and recovery state |
|---|---|---|
| M1 | GUI `manager_pair`, Store listing | Two different pending rows stayed accessible when the parent collapsed. Clean records remained visible in All and Automatic. |
| M2 | Store listing and decisions, GUI grouped Manager | Missing child and conflicting parent fixtures moved the block once. Direct filters and intersections retained independent membership. No document writes. |
| M3 | GUI `manager_paths`, `manager_refresh`, `manager_pair` | Copied file and session paths, expansion, collapse and selection survived rename and a checkpoint in another window. Opening used the selected UUID. |
| M4 | Store listing, extra Manager → restart | All four headers were clicked both ways grouped and flat. All 16 combinations updated the expected settings. Restart retained ungrouped Tabs ascending. Store assertions checked UUID ties and pending-row adjacency. |
| M5 | GUI `manager_self`, `manager_busy`, `manager_pair`, `append_named`, `append_drafts`, `append_save_as`, `shared` | Self-open and self-append were disabled. Direct resume and confirmed deletion affected only the selected row. During checkpoints Open and Append each completed once. Shared references and identical drafts did not duplicate files. Different drafts remained detached and recoverable with the source set intact. |
| M6 | GUI `revert_mixed`, `revert_bom`, `revert_lines` | Default selections reloaded eligible files in place. Missing, unreadable and untitled work survived. BOM and line handling were checked. |
| M7 | GUI `revert_choice`, `revert_changed` | Cancel preserved text. Confirmed choices affected only selected items. Failed reads and changes during review did not silently discard drafts. The named copy survived. |
| M7 · Discard shortcut | GUI `revert_choice`, `revert_pending_edit` | Immediate Alt+D recognized the new selection. A delayed paste invalidated the review and preserved the edit. |
| M7 · Exclusions | GUI `revert_excluded` | Both exclusion modes preserved the excluded edit and allowed only covered work to be reverted. An excluded-only selection explained why no work was eligible. |
| M7 · Repeat request | GUI `revert_repeat` | Repeated requests during a held write led to a fresh checklist once. Cancel preserved the post-revert edit and ID. Disk stayed unchanged. |

## Lifecycle and waiting windows

| ID | Coverage and launch | Observed disk and recovery state |
|---|---|---|
| L1 | GUI `multi`, `close_button`, `smoke`, guest title bar | Ctrl+Q, Alt+F4 and title-bar close kept separate IDs and final revisions. Normal close set the timestamp. Resume cleared it for the resumed window. The guest kept the original file intact and closed with scratchpad `zxy`. |
| L2 | GUI `explicit`, `close_all`, `mixed_close`, `large_save`, `stopped`, `stopped_changes`, `stop_failure`, `toggle`, `late_clipboard`, guest and extra | Native cancel, discard and failed final writes preserved the intended scope. Only the uncovered file needed a decision. The 11 MiB save closed on one request. Stopped sets stayed suppressed and later edits survived rename, deletion or a competing claim. See the delayed check below. |
| L3 | GUI `desktop_end` plus guest Cinnamon logout → fresh login | Two inhibitors, cancellation, further edits, Log Out Anyway and both recovered windows verified below. |
| L4 | Guest Cinnamon restart → new boot → fresh login | Idle file draft and last scratchpad edit recovered with the original window IDs and no normal-close markers. |
| L5 | GUI `terminate`, `crash`, `scratchpad_term`, extra file → plain | SIGTERM preserved both new edits, the idle revision and the last completed write under contention. SIGKILL never fabricated a close. A scratchpad reopened once as `abc` in both named and unnamed cases. The internal fallback stayed `ab`. |
| W1 | GUI `shared`, `source_returns`, `live_mount`, extra Manager | Two layouts sharing five files opened, closed and reopened without extra dialogs or detached clean records. No draft objects were written for those clean files. An extra restart cleared five stale detached flags without prompts. A clean missing file returned without a prompt. |
| W2 | GUI `shared`, extra conflict → Use Disk Version | The first writer saved `commony`. The other kept `commonx`, saw one save decision, then one after restart. In the separate reload check, accepting `two` and editing it produced `twoy` with `two` as base and on disk. |
| W3 | Guest Nemo double-click, GUI `explicit`, `launch_intent`, `multi` | Ctrl+N followed by `z` left the requested file at `wanted` and added a separate scratchpad. File, new document, extra window, stdin file, pipe and --wait launches preserved intent. |
| W4 | GUI `waiting_crash`, plain | Three unclosed windows with aged timestamps yielded one resumed set and two announcements. |
| W5 | GUI `waiting_file`, file | The requested file opened alone. All three interrupted sets were announced. |
| W6 | GUI `waiting_close`, `last_close`, Store routing, file and plain | File launch stayed silent. Plain launch reported the related close after a simulated weekend. Exactly 24 hours qualified, one microsecond earlier did not. Unchanged close preserved the checkpoint time. |
| W7 | GUI `waiting_file`, `waiting_lease`, Store routing | The announcement was not repeated in a later window or launch. Resume made new pending work eligible again. Live, clean, set-aside and stopped work stayed suppressed. |
| W8 | GUI `waiting_summary`, Store partial routing | The summary combined waiting work and recovered tabs. An excluded draft stayed in its set-aside original while the copy received new edits without a duplicate announcement. |

### Cinnamon and termination evidence

The guest used a file containing `base` followed by LF and a separate untitled window. After two completed checkpoints, the idle delay was extended to 120 seconds to distinguish shutdown capture from the normal timer. Cinnamon displayed **Some programs are still running** with two entries for **org.x.editor**, each reporting **There are unsaved documents**. Both logout inhibitors remained after cancel. The subsequent attempt proceeded using the dialog’s explicit override.

| Route | Last timed checkpoint, file / note | First warning | After cancel and further editing | Read back from Xed |
|---|---|---|---|---|
| Logout | `basex` / `a` | `basex` / `ab` | `basexy` / `abc` | `basexy` / `abc` |
| Restart | `basex` / `a` | `basex` / `ab` | `basex` / `abc` | `basex` / `abc` |

Both runs preserved `base\n` on disk. Both sets had null `closed_at` before and after restoration. On each fresh login a plain launch restored the scratchpad. Opening the other automatic row in the manager restored the file. The test selected and copied both buffers and compared them with the stored revisions. For restart the guest reported a kernel reboot and the boot ID changed from `87358e2d…` to `fb93fa9b…`.

The initial headless login was unable to authorize a restart. Another attempt reached shutdown but the disposable image lost its loader during unmount. Neither counted. The successful test used a seat-bound login and a persistent loader. The initial exploratory scripts also needed to wait for file loads, allow extra time for desktop activation and identify the Xed window when Nemo opened. The minimal guest reported unrelated service and read-only system directory unmount warnings. These results cover the real Cinnamon session manager in a virtual machine. They do not predict every physical desktop’s shutdown deadline.

**Signal timings.** SIGTERM took 64 ms for two freshly edited windows, 16 ms idle, 1,820 ms with a blocked writer and 32 ms after resuming and editing. With the lock held, `x` survived and the uncommitted `yz` did not. SIGKILL took about 7, 15 and 16 ms idle, editing and blocked respectively. All three recovered `basex` and left the original at `base`. Abrupt termination can lose edits since the last completed checkpoint.

**Close failures.** On Cinnamon, denying writes before the title-bar click left `z` committed and `zx` editable. Dismissing the warning and restoring access allowed `zx` to checkpoint. Canceling Ctrl+W, typing `y` and clicking close stored `zxy`. For the slow-check branch only, a separate disposable build delayed the large file’s coverage probe by six seconds. **Keep Window Open** allowed the covered edit to advance from `basex` to `basexz` without marking the window closed. The ordinary 11 MiB save and exit test used the unmodified build.

## Privacy and migration

| ID | Coverage and launch | Observed disk and recovery state |
|---|---|---|
| P1 | Store limits, GUI `privacy_limit`, `privacy_lower_limit`, extra file → Manager | At both 1 MiB and 10 MiB, files one byte below and at the limit entered automatic recovery. The third file, one byte above, appeared only as a named reference. Clean files created no objects. Growing a note retained the prior valid draft and triggered close confirmation. |
| P2 | Store `private_modes`, simulated effective UID zero | Read, lease, migration and cleanup were refused. Neither destination nor store was created. No privileged editor was launched. |
| P3 | Store mode and link tests, GUI `privacy_move`, guest store preflight | Non-private directories, unsafe locks and links were refused. FAT and exFAT exposed 0755 directories. The NTFS path failed the ancestor privacy check. Canceling the outside-home warning kept the old store. The successful move verified 0700 directories, 0600 files and no recovery paths in Recent Files. |
| P4 | Store `transfer_checks`, drafts, GUI `privacy_move` | Failed migration retained the working store. The verified destination held `xyz` and fallback `xy`, with `xy` still readable in the source. Checks included integrity and leases. |
| P5 | Store `remove_records`, `queued_policy`, GUI `privacy_live`, `privacy_lease` | Cancel, Keep, refusal and confirmation protected live and shared work. Cleanup handled aliases, interrupted publication and retry. Unique removed records disappeared from both generations and unused objects. |
| P5 · Set-aside original | GUI `privacy_aside`, Store partial routing | Cleanup found and removed the skipped draft in the original. Its other tabs remained retrievable. |
| P5 · Open dirty tab | GUI `privacy_live` | Earlier and newer excluded drafts stayed out of storage. The live modified text survived and still required confirmation after canceling a tab close. |
| P5 · Per-tab opt-out | GUI `privacy_opt_out`, Store `forget_one_tab` | A queued write did not restore removed objects. Other copies and named work survived. Re-enabling recovery committed the latest live text. |

## Interpretation and remaining decisions

Sections 10.6 and 10.7 describe decisions and defaults. They add no separate executable rows. The 24-hour interval and configurable 10 MiB limit passed their boundary checks. Keep both for now unless the maintainer’s daily-use observations call for a change. Keep the Cinnamon warning as allowed by Q3. The tests demonstrate recovery of completed revisions, with a measured loss window under contention.

These results support proceeding to the protected-recovery review. They do not certify an actual USB hot-unplug, a live SSHFS server, a specific vault provider, physical power loss or every desktop configuration. The controlled tests used only synthetic data and Phase 1 functionality.

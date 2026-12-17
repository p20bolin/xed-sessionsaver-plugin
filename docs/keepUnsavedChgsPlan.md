# Keep Unsaved Changes — Session Management and Recovery for Xed

**Status — Plan revision awaiting maintainer review, 2026-12-17.** The [trial baseline, f9bbd7b](https://github.com/p20bolin/xed-sessionsaver-plugin/pull/1) is installed and has had an initial multi-window trial. The design below describes the intended changes. The [guide and test report](recovery.md) describe the baseline. Use disposable files until the data-loss and shared-window cases in §9 pass review and testing.

**Target** — Linux Mint Cinnamon and Xed 3.4.3. SessionSaver & Recovery combines the SessionSaver and Restore Tabs plugins in Vala. Its purpose is to recover unsaved local text, keep useful scratchpads and reopen projects without losing changes made elsewhere.

**How to review this revision**

- Read the [five agreed directions](#106-agreed-directions-from-the-december-17-review) from `keepUnsavedChgsPlan_Review.md` and the [open questions and proposed defaults](#107-open-questions-and-proposed-defaults).
- The [proposed PR sequence](#proposed-pull-request-sequence) maps all eight findings to separate follow-up pull requests and acceptance tests. No finding is fixed by the baseline PR. Finding 6 corrects the documented lock order to match the implementation.
- The [protected and offline recovery plan](protectedRecoveryPlan.md) carries the Phase 2 design. Its implementation waits for Phase 1 acceptance in daily use.

## Table of Contents

1. [Problem](#1-problem)
2. [Use cases](#2-use-cases)
3. [Scope](#3-scope)
4. [Requirements](#4-requirements)
5. [Non-functional requirements](#5-non-functional-requirements)
6. [Decisions](#6-decisions)
7. [Design](#7-design)
8. [Risks](#8-risks)
9. [Phases and tasks](#9-phases-and-tasks)
10. [Test plan and maintainer review](#10-test-plan-and-maintainer-review)
11. [Future work](#11-future-work)

## Terms

| Term | Meaning |
|---|---|
| Base | Document contents as originally loaded or successfully saved |
| Draft | Unsaved contents of the editing buffer |
| Current | Contents currently available at the underlying source |
| Named session | An explicitly saved layout with source references and copies of eligible untitled drafts |
| Automatic recovery set | One window’s latest committed work, including eligible unsaved edits to files and untitled drafts |
| Current named session | The one named session a window most recently opened, saved or updated, if any |
| Set aside | A retained automatic set the user chose to bypass. It can still be resumed in the manager |
| Waiting set | An unowned automatic set containing pending work that the current launch did not resume |
| Window identity | A persistent UUID representing a logical working window across restarts |
| Missing source | A previously associated document whose location no longer resolves on its verified filesystem |
| Detached draft | A recovered editable buffer retaining an association with an unavailable or conflicting source |
| Untitled draft | A document that has never had an associated source |
| Unavailable source | A location whose expected storage is absent or cannot be verified |
| Protected source | A location requiring encrypted recovery storage when tracking is enabled |

## 1. Problem

Xed requires users to save or discard modified documents before closing. Untitled documents have no persistent backing file. Unexpected termination can lose work.

The two existing plugins address portions of this problem.

| Capability | SessionSaver | Restore Tabs | Phase 1 target |
|---|---|---|---|
| Named sessions | Yes | — | Yes |
| Automatic restoration | — | Partial | Yes |
| Untitled document recovery | — | — | Yes |
| Modified document recovery | — | — | Yes |
| Crash recovery | — | — | Yes |
| Independent window recovery | Defective | Last window only | Yes |
| Window-to-session associations | Limited | — | Yes |
| External modification detection | — | — | Yes |
| Missing-source recovery | — | — | Yes |
| Three-way merge preparation | — | — | Yes |

### 1.1 Existing defects

The December 16 review reproduced the following on Xed 3.4.3.

- SessionSaver overwrites session records created by another window because each window maintains its own copy of the session catalog.
- SessionSaver accepts a session consisting entirely of untitled documents and subsequently restores nothing.
- Restore Tabs can close a user-created document immediately after Ctrl+N. Subsequent typing modifies the previously active document.
- Restore Tabs misses Ctrl+Q session updates.
- Restore Tabs modifies the file browser preference without preserving its previous value.
- Restore Tabs can attempt to open an empty URI on first use.
- Both plugins omit unsaved buffer contents from their session representations.

The detailed review and GUI evidence are in `~/Projects/xed_test/xed-session-review.html`.

### 1.2 External modification and data loss

Consider the following sequence.

1. Open `example.conf`, containing version A.
2. Edit it in Xed, producing version B in memory.
3. Another application writes version C to disk.
4. Close Xed, preserving the modified document.
5. Reopen Xed.

Restoring B over C could destroy changes the user has never seen. Recording the original file's metadata only at step 4 could incorrectly identify C as the original version.

The plugin must preserve the relationship between the base, draft and current versions.

### 1.3 Missing and subsequently recovered sources

A modified document may have an unavailable original when Xed restarts. The underlying file might have been deleted, temporarily moved, or located on an unavailable filesystem.

The source could reappear at any time, including after the user resumes editing the recovered draft.

The plugin must remember that the document previously had an original source, whether that source was available at restore time, and whether it subsequently returned.

### 1.4 Findings from the trial

The baseline filters out local data disks, records stale edits in named sessions, and has no verified Cinnamon logout or restart path. A checkpoint can also displace the only fallback for an unrelated draft. A fresh start does not identify other waiting windows. Size and storage safeguards need clarification. Opening overlapping sessions can detach clean files and repeatedly prompt the user. The lock ordering in the original design also differed from the implementation.

For example, save **Project** with an edit B based on file A. Continue editing and save C to disk. Reopening the saved layout should read C. Only a still-pending automatic draft warrants comparison with the source. Opening a second project containing that file is not itself evidence of a conflict.

## 2. Use cases

**U1 — Persistent scratchpad.** Create an untitled document, type notes, quit Xed, and resume editing the next day without inventing a filename.

**U2 — Interrupted work.** Edit several files, log out or restart Cinnamon and recover at least the latest completed checkpoint without writing the drafts over their originals.

**U3 — Named projects.** Save a collection of source files, reference documents and scratchpads under a recognizable name. Reopen that collection later.

**U4 — Multiple windows.** Keep unrelated work in separate windows. Closing a temporary window preserves the recovery set belonging to a larger working window.

**U5 — Unexpected termination.** Recover recently checkpointed work after an application crash, desktop failure or power interruption.

**U6 — External changes.** Resume editing after a Git operation, package upgrade, synchronization service or another editor has changed the underlying file.

**U7 — Ordinary file opening.** Double-click a file in Nemo and quickly open the requested document.

**U8 and U9** — Disconnection and reconnection move to the [protected recovery plan](protectedRecoveryPlan.md). Their identifiers are reserved.

**U10 — Missing original.** Recover a modified file whose original has disappeared. Continue editing, recognize its missing-source status, and handle the original reappearing before the next save.

**U11 — Identifying a working session.** Determine which named session was most recently saved from the current window, even after several subsequent automatic checkpoints.

**U12 — Finding a session.** Locate sessions associated with the current window, recently saved named projects, unresolved recovery items or sessions containing large numbers of tabs.

**U13 — Reopen a project.** Choose between pending work and the saved layout, or switch directly to its live window.

**U14 — Overlapping projects.** Work on two projects containing the same files. Resolve only genuine content conflicts and revert selected recovered edits together.

**U15 — Find waiting work.** On the first window after a crash or a series of closes, see which other windows have unsaved work.

## 3. Scope

### Phase 1 — Local recovery

- Combined SessionSaver and Restore Tabs functionality.
- Ordinary local files, including verified local boot mounts under D9, and untitled documents.
- Named layouts, automatic recovery of edits, and persistent window associations.
- Independent automatic per-window recovery.
- Periodic checkpoints and crash recovery.
- External modification and missing-source detection.
- External three-way merge preparation.
- Session grouping, filtering and sorting.
- Configurable recovery storage and exclusions.
- Compatibility with existing saved session lists.
- Installation and testing on the maintainer's Mint system.

Phase 1 reserves the storage and source identity interfaces in §7.11. Protected and remote tracking remain disabled.

### Deferred

- Integrated graphical merge editor.
- Cloud synchronization between Xed installations.
- Collaborative editing.
- Unlimited document revision history.
- Binary document recovery.
- Changes to the installed Xed executable.
- Restoring undo history, syntax highlighting language or scroll position. A recovered tab starts with a new undo history.
- Opening individual files from the manager’s file lists.

## 4. Requirements

| ID | Requirement |
|---|---|
| R1 | Restore existing, modified and untitled text documents. |
| R2 | Preserve unsaved work without automatically writing it to the original file. |
| R3 | Store ordered file references, view positions and eligible untitled drafts in named sessions. Store edits to sourced files only in automatic sets, including edits to detached files. |
| R4 | Maintain an independent automatic recovery set for each window. |
| R5 | Resume the newest eligible window on a plain launch and announce other qualifying waiting sets on first launch under §7.5.3. |
| R6 | Preserve normal behavior when opening explicitly requested files. |
| R7 | Checkpoint work periodically and on orderly window exit. |
| R8 | Detect external changes relative to the original editing base. |
| R9 | Require an explicit user decision before replacing independently modified content. |
| R10 | Preserve drafts when sources disappear, become inaccessible or change permissions. |
| R11 | Preserve tab order, active tab, cursor, selection and encoding details. Undo history, highlighting language and scroll position are outside Phase 1. |
| R12 | Provide configurable storage, exclusions and recovery preferences. |
| R13 | Preserve existing URI-only session data through migration. |
| R14 | Protect the last good commit and each session’s previous distinct draft against interruption, corruption and unrelated checkpoints. |
| R15 | Provide explicit deletion and recovery management operations. |
| R16 | Reserve interfaces for the [separate Phase 2 plan](protectedRecoveryPlan.md). Never admit protected or remote content to plaintext recovery. |

**R17 — Closing and discarding.**

| User action | Expected behavior |
|---|---|
| Ctrl+S | Normal explicit save, subject to source checks |
| Save As | Save under the selected filename |
| Ctrl+W | Normal Xed confirmation for unsaved changes |
| Close All | Normal Xed confirmation |
| Ctrl+Q | Checkpoint the affected window and quit |
| Window close button or Alt+F4 | Follow the same verified commit rule as Ctrl+Q |
| Cinnamon logout | Keep the desktop warning if required. If logout proceeds, recover at least the last completed checkpoint |
| Cinnamon restart | Attempt a final checkpoint when notified. Restore the last completed work after reboot |
| SIGTERM | Request a bounded final checkpoint for each live window if possible. Preserve the previous commit if interrupted |
| Cancel | Preserve the open document and its recovery state |
| Unexpected termination | Recover the most recent completed checkpoint |

Discard removes the tab from automatic recovery. A named layout and its saved untitled drafts remain intact. A canceled close leaves the window active. Excluded dirty tabs keep Xed’s normal confirmation. Logout, restart, SIGTERM and sudden termination do not count as normal window closes (§7.5).

**R18 — Missing-source identity.** Persist and visibly indicate when a recovered document previously had a source that is now unavailable. Preserve its original location, base contents and source identity through subsequent checkpoints.

**R19 — Source reappearance.** Detect a previously missing source returning, including before a save or replacement operation. Evaluate the recovered draft against the source using the same conflict rules as an ordinary modified document.

**R20 — Named save association.** Record each successful named session save against its originating window identity. Display the most recent named save associated with the current window independently of automatic recovery activity.

**R21 — Session organization.** Support grouping and sorting by session type, error status and association with the current window, with secondary sorting by timestamp, name and tab count.

**R22 — Atomic named saves.** Save the layout, automatic recovery of pending work, current association and history event together. Identify any uncovered files and ensure that a successful named save leaves no pending edits unprotected (§7.3.1).

**R23 — Resume by identity.** Match by current named session UUID. Switch to a live owner or offer recovery of a closed set. Retain bypassed work until resumed or explicitly discarded.

**R24 — Shared files.** Reopen without per-file plugin prompts. Distinguish shared files from independently changed contents and present one window summary.

**R25 — Selective revert.** Let users review, reload or discard selected working versions without changing a named session.

**R26 — Local storage boundaries.** Include verified local boot disks. Respect exclusions, storage identity, size limits, the root guard and private store permissions.

## 5. Non-functional requirements

**NFR1 — Lightweight operation.** Avoid background helpers, full-directory startup scans, unchanged writes and repeated copying. Apply the document size limit before capture (§7.9). Defer cursor-only updates.

**NFR2 — Responsiveness.** Perform hashing and storage I/O outside the GTK main loop. Capture GTK buffer contents and update widgets on the main thread.

**NFR3 — Durability.** A failed checkpoint must leave the previous completed checkpoint recoverable.

**NFR4 — Privacy.** Use owner-only storage. Exclude sensitive sources unless their recovery policy permits them. Keep document contents out of logs.

**NFR5 — Predictability.** Recovery must never silently overwrite an original file.

**NFR6 — Maintainability.** Continue using Vala, GTK3, GLib, libpeas and Meson. Keep recovery logic independently testable.

**NFR7 — Compatibility.** Xed 3.4.3 is the tested baseline. The separate checkout at `~/Projects/xed` (3.9.5) was compared by source only. Runtime compatibility there remains unverified.

**NFR8 — Failure visibility.** Clearly indicate when recovery has failed, been suspended, excluded a document or encountered a missing source.

**NFR9 — Stable identity.** Session names, filenames, display order and timestamps must be independently changeable without breaking document or window associations.

Initial performance targets for small local documents are less than 50 ms additional median warm startup time and less than 10 MiB additional idle proportional memory. Measure larger workloads separately.

## 6. Decisions

### D1 — One combined plugin

**R1, R4, R13.** One application coordinator owns the catalog, recovery and preferences. Each window extension tracks tabs and presents actions. Separate writers lost updates between windows in the original plugins. Retain the original attributions and import both legacy formats.

### D2 — Save the layout and recover the work together

**R2–R4, R20, R22, R23 · Finding 2 · Agreed.** A named session stores file references, tab order, active document, cursor positions, selections and copies of eligible untitled drafts. A file with a missing original remains a sourced file. Its pending edits and base belong exclusively to automatic recovery.

Saving or updating a name also commits the window’s automatic set (§7.3.1). Later edits and normal file saves advance only that set. To reopen a name, resolve its current automatic sets first (§7.6). Copies of file edits under a name can outlive later Ctrl+S saves and create false conflicts. Use Save As or version control to keep deliberate variants. Untitled drafts need a named copy because they have no disk version.

### D3 — One automatic set per logical window

**R4, R14, R15.** Resuming a set reclaims its persistent window UUID and lease. A single global last window would let a temporary window displace another project. Show timestamps, tab previews, dirty counts and the latest named save.

Keep named sessions until explicitly removed. Retain unresolved and unsaved work, including set-aside sets, until saved or explicitly discarded. Initially keep the newest 20 closed clean sets. Never evict live sets.

**Finding 4 recommendation.** Retain each session’s preceding distinct draft per document, including its matching base. A previous global catalog protects catalog publication but can be rotated by another window. Keep both protections (§7.3.2).

### D4 — Resume one window and identify waiting work

**R5, R6, R23, R24 · Finding 5 · Agreed.** On a plain launch resume the newest eligible, nonempty automatic set. Preserve explicit file opening, stdin, new-document requests, Ctrl+N, additional windows and `--wait`. Opening every window would interfere with a specific request. Complete silence can make older work appear lost. Apply the one-time notice rule in §7.5.3, with a provisional 24-hour interval.

### D5 — Full base and draft for modified files

**R8–R11, R14.** Capture what Xed actually loaded or last saved. Promote the base into durable storage when a file becomes dirty. Reuse immutable objects by content. Metadata alone misses same-size edits and changes made before a checkpoint. A diff alone depends on a base that may have disappeared. Full editor text permits external three-way merging. Keep raw source and editor-text digests distinct (§7.2.1).

### D6 — Checkpoint meaningful changes

**R7, R14, R17, R22 · Findings 3 and 4.** Automatic recovery, resume, and position restoration default to enabled. Use configurable delays of five seconds after editing stops and thirty seconds during continuous edits. A timer-only policy can miss the final edit. A write on every cursor move causes unnecessary synchronization and can displace a usable fallback. Use the triggers in §7.4 and the close rules in §7.5.

### D7 — Persistent private recovery directory

**R12, R14, R26.** Default to `$XDG_STATE_HOME/xed/session-recovery/`, normally `~/.local/state/xed/session-recovery/`. Temporary and cache directories may be cleared between runs. A user-selected directory must pass the same safety and migration checks (§7.9).

### D8 — Quiet restore and explicit conflict resolution

**R2, R8, R9, R19, R24 · Findings 2 and 8 recommendation.** Restore editable drafts, mark conflicts on the tab and defer the decision until Save or explicit Resolve. Per-file dialogs can block the entire restore. Opening a shared file alone does not change its contents. Default to keeping both versions. Verify the disk version again immediately before replacement.

### D9 — Include local boot disks by default

**R10, R12, R18, R19, R26 · Finding 1 · Agreed.** A fixed list of root and home paths misses ordinary data disks. Accepting every native pathname would admit remote mounts and unlocked vaults. Evaluate exclusions first, then the configured mount and its live identity.

| Location | Phase 1 policy |
|---|---|
| Excluded document or directory, including resolved path aliases | Exclude. This overrides every inclusion below |
| `/`, `/home`, login-mounted home and `/tmp` on the root disk | Include ordinary local documents |
| Local boot mount in `/etc/fstab` without `noauto` | Include local filesystems, including NTFS, FAT and exFAT, when verified |
| Network filesystem, even if listed in `/etc/fstab`, or remote URI | Exclude |
| `noauto` entry, USB or removable media, vaults and other FUSE mounts | Exclude |
| Additional boot mount provided only by a systemd unit | Outside Phase 1 detection. Document this limitation |

Use the most specific expected mount point and the live filesystem type. An fstab type of `auto` conveys no type guarantee. Include local `ext4`, `xfs`, `ntfs3`, `vfat`, `exfat` and verified local NTFS presented as `fuseblk`. Do not treat arbitrary FUSE mounts such as `fuse.sshfs` as NTFS. Apply the rules to nested mounts as well. The maintainer’s four boot disks are test cases, never hard-coded exceptions.

| Mount point | Expected live type | Special case |
|---|---|---|
| `/mnt/data2` | ext4 | Ordinary local data disk |
| `/mnt/xfsstore` | xfs | Ordinary local data disk |
| `/mnt/xfsstore2` | xfs | `auto`, `nofail` |
| `/mnt/ntfs_backup` | fuseblk (NTFS) | `auto`, `nofail` |

Record the filesystem UUID, mount root and relative path. Device numbers may change across boots. Inodes are hints and can be unstable or unavailable on FAT. When a listed disk fails to mount, its empty mount directory may still exist on the root filesystem. Retain the original identity, mark **Source unavailable**, and block recreation or replacement there (§7.6.1). The store itself must independently satisfy §7.9.

### D10 — Keep protected storage separate

**R16 · Agreed.** Leave extensible source identity and storage interfaces (§7.11). Plaintext caching of a protected file defeats the protection users expect when its volume is locked. The [separate design](protectedRecoveryPlan.md) defines the threat model and rollout gate.

### D11 — Separate origin from availability

**R10, R18, R19.** Preserve the original URI, source identity, availability and base independently of GTK’s internal tab type. Turning an unavailable file into an ordinary untitled draft would lose the ability to detect a returning original. Retain the association until successful Save As, confirmed reassociation or explicit discard.

### D12 — Keep current session, provenance and save history distinct

**R20, R22, R23.** Each automatic set has one nullable `current_session_id`. Opening, saving or updating a named session sets it. `opened_from` records where a window started. It becomes stale for resume routing after Save Session As. A successful named save appends one ordered event. Opens, autosaves, renames and file saves append none. Remove **Preserve As…** from Phase 1 because it copied file drafts into a name. A user can resume and save a layout through the normal transaction.

### D13 — Independent classifications and expandable rows

**R15, R21, R23–R25.** Type, association and unresolved status overlap. A single classification hides valid matches. Group related rows without duplicating records. A normal child row disappears when its parent collapses, so an unsaved set needs its own expandable row next to the named session (§7.8).

## 7. Design

### 7.1 Architecture

```text
Xed application
    |
    +-- Application recovery coordinator
    |       |
    |       +-- Session catalog
    |       +-- Window and named-save associations
    |       +-- Document snapshot store
    |       +-- Checkpoint scheduler
    |       +-- Source availability monitor
    |       +-- Restore and conflict resolver
    |       +-- Private storage provider
    |
    +-- Window extension A
    |       +-- Tab and document tracking
    |       +-- Session menu and dialogs
    |
    +-- Window extension B
            +-- Independent recovery identity
```

Use Xed's application and window activatable interfaces.

Keep persistence operations independent of GTK widgets so storage, classification and conflict resolution can be tested without launching Xed.

### 7.2 Storage layout

```text
session-recovery/
    catalog.json
    catalog.previous.json
    objects/
        <opaque-object-id>
    staging/
    locks/
```

The catalog contains window identities, named sessions, automatic recovery records, named-save associations and references to immutable content objects.

Use opaque identifiers for storage objects.

#### 7.2.1 Document records

A proposed automatic record for a previously sourced file on a verified disk. Object IDs and hashes are illustrative.

```json
{
  "document_id": "document-uuid",
  "source_uri": "file:///home/user/example.conf",
  "display_name": "example.conf",
  "origin": "local",
  "source_status": "missing",
  "source_missing_since": "2026-12-17T14:32:00Z",
  "detached": true,
  "modified": true,
  "base_object": "base-object-uuid",
  "draft_object": "draft-object-uuid",
  "base_sha256": "...",
  "draft_sha256": "...",
  "source_sha256": "...",
  "source_mount": "/home",
  "source_relative_path": "user/example.conf",
  "filesystem_uuid": "filesystem-uuid",
  "source_device": "51",
  "source_inode": "123456",
  "bom": false,
  "implicit_newline": true,
  "uncertain": false,
  "source_mtime_us": 1797460000000000,
  "source_size": 4280,
  "encoding": "UTF-8",
  "newline": "LF",
  "cursor_offset": 312,
  "selection_bound": 312
}
```

| Field | Meaning |
|---|---|
| `source_sha256` | SHA-256 over raw source bytes at a verified load or successful save, including encoding, BOM and actual line endings |
| `base_sha256`, `draft_sha256` | SHA-256 over the exact UTF-8 editor text in the corresponding immutable object. Never compare these directly with a raw-byte digest |
| `encoding`, `bom`, `newline`, `implicit_newline` | Decode the current file using the same editor conventions. Account for a hidden final newline and preserve CRLF pairs |
| `uncertain` | The load and disk read disagreed or the original could not be established. Do not promote a later disk read into a verified base |
| `filesystem_uuid`, `source_mount`, `source_relative_path` | Durable source identity and expected location. Device and inode fields are diagnostic hints |

Recheck identity before comparing contents. A raw-byte change can affect encoding or line endings even when displayed text matches. Preserve the current disk representation when loading a clean match. Require review of uncertain comparisons before writing.

**Document origins**

| Origin | Meaning |
|---|---|
| `untitled` | Never associated with a source |
| `local` | Ordinary local file |
| `protected` | Registered protected filesystem |
| `remote` | Registered remote document |

**Source states**

| Status | Meaning |
|---|---|
| `none` | No original source exists |
| `available` | Source is accessible |
| `missing` | Previously associated source cannot be found |
| `unavailable` | Source storage or connection is unavailable |
| `unreadable` | Source exists but cannot be read |
| `conflict` | Source and recovered draft require resolution |
| `unknown` | Source identity or current state requires verification |

An automatic draft whose source goes missing retains its original metadata and editing base. Subsequent checkpoints update the draft independently. A clean reference has no cached text.

#### 7.2.2 Session records

Both types have a stable session UUID, type, optional name, originating window UUID, creation and save times, ordered document records, active document ID, status and storage generation. Derive counts from the records. Persist times as UTC microseconds since the Unix epoch unless a field explicitly uses ISO 8601. Use a monotonic sequence to break ordering ties.

| Record | Stored content |
|---|---|
| Named | Source references and view metadata. Only eligible untitled documents carry draft text. Omit sourced-file base, draft and previous-draft references |
| Automatic | Full eligible working state, base and draft references, previous distinct draft per document, and the fields below |

| Automatic field | Transition |
|---|---|
| `current_session_id` | Set on opening or successfully saving a name. Clear on deletion of that name. No inference from file overlap |
| `opened_from` | Record the starting named session separately from later saves |
| `closed_at` | Set only on committed normal window close. Clear on resume. A missing value needs a lease check before classifying a crash |
| `set_aside` | Set when choosing Open Saved Version. Clear when the user resumes this set |
| `announced` | Mark when included in the one-time notice. Reset on resume, never on mere catalog refresh |
| `saved_at` | Last successful window checkpoint. Notice, rename and set-aside metadata writes must not change this timestamp |

Lease ownership is live process state. A stored flag alone cannot prove that a window is running.

#### 7.2.3 Window and named-save associations

The catalog-wide `named_save_history` is keyed by logical window and named session UUID. Preserving the sequence, even when timestamps coincide or clocks change, lets the manager display the latest surviving save and later expose full chronology.

```json
{
  "window_id": "window-uuid",
  "session_id": "automatic-set-uuid",
  "current_session_id": "project-2-uuid",
  "opened_from": "project-uuid",
  "closed_at": null,
  "set_aside": false,
  "announced": false,
  "saved_at": 1797524100000000
}
```

An example of the corresponding catalog event list follows.

```json
{
  "named_save_history": [
    {"window_id": "window-uuid", "session_id": "project-uuid", "saved_at": 1797523200000000, "sequence": 41},
    {"window_id": "window-uuid", "session_id": "project-2-uuid", "saved_at": 1797524100000000, "sequence": 47}
  ]
}
```

After opening Project and saving as Project2, only Project2 can offer this window’s pending work. A rename follows the UUID. Removing a name drops its active save associations and exposes the previous surviving event for display. Keep its automatic drafts as independent sets. Never retarget pending work to an older name just because that event is now the latest. Version the format independently of the plugin.

### 7.3 Durable writes and concurrency

**R4, R7, R14, R20, R22 · Findings 2, 4, 6.** Publication and garbage collection share one critical section. The baseline already holds the lock during cleanup.

1. Capture a coherent revision of each eligible buffer and window on the GTK thread. Stage, flush and validate new data privately on a worker. Keep unpublished files out of the object collection.
2. Acquire the catalog writer lock. Reload the newest valid catalog, check leases, expected record generations and captured revisions. Reject stale updates. Merge only the affected records.
3. Publish and verify new immutable objects **under the lock** before referencing them. Reuse identical, verified content. Preserve prior distinct draft references as described below.
4. Prepare the affected automatic sets, named record and save event as one logical change where applicable. Atomically replace the catalog, retaining a valid predecessor. Sync the files and containing directories before reporting success.
5. Still holding the lock, collect only objects unreachable from **both** valid catalogs, including all current and fallback base/draft references. Skip cleanup when reachability cannot be verified. Cleanup failure must not undo a durable commit.
6. Release the lock. Report completion or failure. A failed publication leaves the last good generation usable. Newly orphaned objects can be reclaimed on a later locked pass.

A process must claim a window lease before taking ownership. Recheck it after user interaction. Two processes cannot own one set. For competing named updates, reload and offer another name or a freshly confirmed replacement. Do not hold the writer lock while awaiting a dialog or a file save.

#### 7.3.1 Saving and updating a named session

Use the same workflow for **Save Session As…** and **Update Named Session…**. Confirm replacement of an existing name. Count modified sourced files separately from untitled drafts. When files are dirty, explain the count, for example “3 files have unsaved changes. Named sessions store file references. Your automatic recovery set keeps eligible edits.” Always list by name any files whose edits will lack recovery because recovery is disabled, excluded or over the limit. Do not add a preference to bypass this decision.

| Choice | Effect |
|---|---|
| **Save Files and Session** | Run the normal source checks and explicit file saves. Wait for success, then recapture the window. An unresolved, canceled or failed save stops the named operation |
| **Save Session Only** | Leave every original untouched. Capture eligible pending work in the automatic set at the same revision as the layout |
| **Cancel** | Leave both session records, the current association and save history unchanged |

A successful named operation **must** commit the layout, the window’s automatic checkpoint including all eligible pending edits and drafts, its `current_session_id` and one save event in the **same catalog generation**. A timer is insufficient. A failed checkpoint fails the named operation. File writes the user already approved cannot be undone by a later catalog failure. Never silently turn recovery on or override an exclusion. §10.7 proposes how to handle uncovered work before committing.

#### 7.3.2 Independent fallback for each draft

Keep the previous **distinct** draft reference in each session’s document record with its own hash, matching base, format and identity metadata. Advance it only after a different draft for that document is durably published. Other windows, other tabs, unchanged text and cursor-only updates cannot displace it. This applies to named untitled drafts as well as automatic drafts. Never add a sourced-file draft to a named session.

If the newest object fails verification, try that document’s prior valid version, report the damage and identify which version was recovered. Keep other documents at their newest valid revisions. A damaged manifest still uses `catalog.previous.json`. If neither copy is usable, retain the evidence and report the failure. Never silently substitute an empty document. Once a draft is explicitly discarded, reverted or resolved by saving, retire its fallback from active recovery so an old edit cannot reappear.

### 7.4 Document identity and tracking

Track document identity independently of its filename and tab position.

Checkpoint on a content or recovery-state change. Debounce edits using D6. Queue a prompt checkpoint after successful saves, explicit discards, changes to tab membership or order, ownership transfers, changes of source availability or association, and confirmed reverts. A move must not drop the last durable copy before the destination takes ownership.

Cursor movement, selection and active-tab changes alone update in-memory view state. Include them at the next real checkpoint or on normal exit. Compare captured state to the last commit and skip no-op writes, including timer wakeups. A named save event, a change to `closed_at` or a notice flag is a real metadata change. Reuse text objects without advancing draft history.

| Event | Recovery action |
|---|---|
| Document loaded or successfully reloaded | Establish original base and fingerprint from what Xed loaded |
| First modification | Preserve original base and schedule draft checkpoint |
| Subsequent edits | Update draft at next checkpoint |
| Save completed | Establish new base and retire superseded automatic draft references |
| Save As completed | Associate document with its new location |
| Save failed | Preserve previous base and current draft |
| Undo to original | Reclassify as clean after verifying content equivalence |
| Move tab between windows | Transfer automatic recovery ownership |
| Explicitly discard tab | Remove automatic recovery entry |
| Source disappears | Record missing or unavailable status and preserve original association |
| Source reappears | Verify identity and compare current contents with base and draft |

Establish the base from content Xed actually loaded. If the disk file changes during initial capture, mark the base uncertain and require conservative conflict handling.

For an attached file, let Xed show its own **changed on disk** bar and Reload option on focus. A successful reload establishes a new base. A failed or canceled reload preserves the prior base and draft. Do not stack a duplicate plugin warning. A detached draft instead uses the recovery bar below.

#### 7.4.1 Detecting source reappearance

Use GIO filesystem monitoring where available, including monitoring the containing directory when the original file has disappeared.

Recheck availability on restore, window focus, Retry, relevant filesystem or mount events, and immediately before saving or replacing the associated source.

Monitoring provides early notification. The final save-time verification remains authoritative.

Avoid continuous polling of unavailable remote locations.

#### 7.4.2 Visible missing-source indication

A recovered document should be readily distinguishable from an ordinary untitled draft.

The tab label names the source and its status.

```text
*example.conf [Source missing]
*notes.txt [Source unavailable]
*settings.ini [Conflict]
*Unsaved Document 1
```

Display a persistent information bar for the affected document.

```text
The original file is missing.

/home/user/example.conf

Your recovered changes are available.
The original location has been retained.

[Retry]  [Locate Original…]  [Save As…]  [Details]
```

Use an icon and text so status remains understandable independently of color.

The session manager displays the same status. For a conflict the tab offers **Resolve…**. For a returning source that needs a decision, show an inline reattachment action. Monitoring, focus and restore never open an individual file dialog. Once a verified file has no draft or matches the draft, clear stale detached flags, labels and bars automatically.

### 7.5 Startup and window lifecycle

#### 7.5.1 Launch and window close

Xed 3.4.3 shows a window before it finishes opening documents. A plain launch requires **no command-line arguments beyond the executable** and **stdin that is neither a pipe nor a regular file**. When detection is uncertain, preserve the launch request. Defer resume until initial opening settles. Recheck that the first window still contains only the very same untouched startup tab. Never close the next arbitrary untitled tab.

When resume is enabled, choose the newest eligible nonempty automatic set. Skip set-aside sets and live leases. Explicit launches keep requested files, stdin, `--wait` and new-document behavior. §7.5.3 governs the one possible notice independently of whether a set was automatically opened.

Ctrl+Q invokes `FileQuit`. The close button and Alt+F4 reach `window_delete_event()`, which in Xed 3.4.3 checks busy states and calls the same `_xed_cmd_file_quit()`. Cover both entry points and guard against duplicate commits.

1. Check for loading, saving, printing or another unsafe state. Keep excluded or unprotected changes subject to Xed’s normal save confirmation.
2. Prevent edits while capturing final buffers and view positions. Durably commit the current revisions and the normal close time, even if only metadata changed.
3. Verify the committed revisions and the close decision before releasing ownership. Clear any provisional close marker if closure is canceled. Close through Xed without writing originals or asking twice.
4. On checkpoint failure keep the window open. Offer **Retry**, **Save Normally** and **Cancel**. Never treat a failure as consent to discard.

Clear `closed_at` and reset the notice and set-aside flags when resuming a window. Persist this transition before accepting new edits so an immediate crash can be detected.

#### 7.5.2 Logout, restart and termination

Xed 3.4.3’s `update_can_close()` in `xed-window.c` installs a GTK logout inhibitor when tabs cannot close. Its cookie is private. Cinnamon may report “There are unsaved documents” even after a checkpoint because recovered edits deliberately remain modified. Preserve that warning if safe plugin-level removal is unavailable. Document the observed behavior after testing. Never mark a draft clean to silence it.

On a supported desktop termination notification or SIGTERM, request a bounded final checkpoint of all live windows through the main loop and storage worker. Avoid GTK or file I/O in an asynchronous signal handler. Respect termination deadlines and normal process exit. If no hook runs, a deadline expires or a write fails, restore at least the most recent complete commit. A kill or power cut cannot promise later keystrokes. At the default intervals, edits since the last checkpoint can include five seconds of idle delay or thirty seconds of continuous typing, plus any write in progress.

Leave `closed_at` unset for logout, restart, SIGTERM and crashes, even when a final checkpoint succeeds. Verify this separately from normal window close. A canceled logout must leave live documents and leases intact.

#### 7.5.3 First-window notice

**R5, R6, R24 · Finding 5.** Only the first window of a fresh Xed process can announce waiting windows. Take the newest eligible set’s last successful checkpoint time **before** updating any launch metadata as the reference. Count only other sets with pending work. On an explicit file launch no set has been resumed, so all unowned crash sets are candidates.

| Waiting automatic set | Plain start | Start by opening a file |
|---|---|---|
| No `closed_at` and no live lease, regardless of checkpoint age | Announce | Announce |
| Normally closed from zero through 24 hours before the reference checkpoint | Announce | Silent |
| Normally closed earlier | Silent | Silent |
| Already resumed, live anywhere, clean, set aside or already announced | Silent | Silent |

Check the exclusion row first. Use one named constant, `RELATED_CLOSE_WINDOW`, initially 24 hours. Comparing with the current wall clock would hide work after a weekend. Comparing only checkpoint ages would hide a window left idle before a crash. Revalidate leases under the catalog lock, record each included set as announced once, and leave dismissal independent of set-aside status. A set becomes eligible for another notice only after resume and a subsequent departure with pending work. All sets remain accessible through the manager.

#### 7.5.4 One window summary

Combine restored files and drafts, waiting windows and skipped files in **one dismissible bar**. Show only relevant clauses and actions. For example, “Restored 3 files with unsaved changes and 1 draft. 2 other windows have unsaved work. 1 file skipped.” Offer **Revert Unsaved Files…**, **Manage Sessions…** and skipped-file details as applicable. Never repeat the waiting count in later windows of the process. Keep source-specific warnings inside their own tabs. Recovery failure can still require an immediate dialog.

### 7.6 Restore decision table

**First resolve the session.** A named open looks up automatic sets by exact `current_session_id`. Neither overlapping paths, `opened_from`, history nor a comparison with the named save time is sufficient. A successful named save writes both records together. Consider the newest matching set, with a stable tie-breaker. Leave all other matches accessible in the manager.

| Newest matching set | Action |
|---|---|
| Owned by a live window | Switch to that window. If it is already here, stay here. Never claim another process’s live lease |
| No match, clean closed set or set aside | Open the saved layout from current files and named untitled drafts |
| Unowned, pending and eligible, including after a crash | Offer **Resume Unsaved Work**, **Open Saved Version** and **Cancel**, with counts and time such as “3 files and 1 draft from today at 5:40 PM” |

**Resume Unsaved Work** claims the existing set and its window ID, clears the flags in §7.5.1 and restores the working versions, including newer untitled text. **Open Saved Version** retains the matched set and marks it set aside. Exclude it from automatic resume and subsequent offers until the user explicitly resumes its row. Give the saved layout its own working set. **Cancel** leaves ownership and stored state untouched. Opening an automatic row resumes it directly. Opening Project does not search for work belonging to Project2.

**Then resolve each document.** The named-session offer is a single response to an explicit open. Do not show per-file plugin popups on open or resume. Validate storage and source identity before treating a file as available.

| Stored state | Current source | Action |
|---|---|---|
| Untitled draft | No original | Restore modified with no missing-source warning |
| Sourced file with no draft, including stale detached records | Available and verified | Load current disk text normally. Clear any obsolete detached state |
| Clean reference | Missing, inaccessible or unavailable | Keep an entry with its status and offer Retry or Locate inline |
| Modified file | Matches draft | Load current file as clean and clear detached state, including on reappearance |
| Modified file | Matches base | Apply draft as modified without writing the file |
| Modified file | Differs from both | Keep editable draft, label **Conflict**, offer Resolve on the tab. Defer the dialog until Save or Resolve |
| Modified file | Missing on verified disk | Preserve base, draft and location. Show **Source missing** |
| Modified file | Disk absent or wrong filesystem | Keep detached draft with **Source unavailable**. Prohibit writes there |
| Modified file | Unreadable | Retain detached draft with access warning, Retry and Save As |
| Previously missing | Returns matching base with pending changes | Offer inline reattachment as modified |
| Previously missing | Returns independently changed | Show **Conflict** inline. Apply §7.7 on Save or Resolve |
| Any sourced entry | Identity uncertain | Preserve versions and require explicit verification before reassociation or replacement |
| Any draft | Damaged object | Attempt that document’s previous distinct draft, report damage and preserve healthy siblings |
| File open in another window | Any content | Apply the same comparisons. Open normally with its own draft where applicable. Leave Xed’s existing cross-window bar and Edit Anyway choice to Xed |

A second window is not a conflict. Never overwrite an existing dirty buffer while appending. Preserve both working versions if necessary. If two projects independently edit one file, the first ordinary save succeeds against the base. On focus the other attached tab gets Xed’s normal disk-change bar. If still dirty, its save rechecks the source and shows one conflict dialog if required. Suspend automatic source writes for unresolved drafts.

#### 7.6.1 Missing-source save behavior

When the user requests Save on a detached document, recheck the original location before proceeding.

If the original is still missing, the user can choose among three actions.

- **Recreate Original…** with explicit confirmation when the parent filesystem is verified.
- **Save As…**
- **Cancel**

If the original has returned, follow the applicable comparison and conflict rules.

Verify the expected mount and filesystem UUID immediately before recreation or replacement. An unmounted `nofail` disk, a different UUID or uncertain identity forbids writing to that path, including via Save As. A different safe Save As destination remains available. Use exclusive creation so a file returning during the decision cannot be overwritten.

A successful Save As establishes a new association. A canceled or failed save retains the original missing-source information and recovery objects.

### 7.7 Conflict dialog

Only Save or an explicit **Resolve…** action opens this dialog. Passive restore, filesystem events and focus changes update inline state. Keep **Decide Later** as the default.

```text
example.conf has changed since you started editing it.

Original version       Dec 14, 10:32 AM
Your recovered edits   Dec 16,  3:42 PM
Current disk file      Dec 16,  4:18 PM

The disk file contains changes that may be lost if you
replace it with your recovered edits.

[Use Disk Version]   [Recover My Changes]
[Prepare Merge…]     [Decide Later]
```

**Use Disk Version** opens the current source. Confirm before permanently discarding the recovered draft.

**Recover My Changes** keeps the current draft editable and leaves the disk version intact. On the explicit Save path, require separate confirmation before replacing the reviewed disk version.

**Prepare Merge** produces three private, clearly named files.

```text
example.conf.base
example.conf.recovered
example.conf.current
```

Open the containing directory in Nemo. The user can perform the merge using an external application of their choice.

**Decide Later** keeps the working text, underlying file and unresolved recovery entry intact.

When a complete base is unavailable, offer the remaining versions and explain which one is missing.

Immediately before replacing an original, verify that its contents still match the version considered during conflict resolution. Repeat the decision if another modification has occurred.

### 7.8 Session manager

Keep these commands on Xed’s Tools menu.

- **Save Session As…**
- **Update Named Session…**
- **Manage Sessions…**
- **Revert Unsaved Files…**
- **Recovery Preferences…**

#### 7.8.1 Current window summary

Display the current window's automatic recovery status and most recent named save prominently in the session manager.

```text
Current window

Automatic recovery     Today, 3:42 PM
Last named save         Xed Development
                        Today, 2:15 PM

8 tabs · 3 unsaved · 1 missing source

[Update Named Session…]  [Save Session As…]
```

Display the working association separately from the starting name and the last successful named save. An open can change the working association without a save event.

```text
Opened from             Xed Development
Current session         Xed Experiments
Last named save         Xed Experiments
Automatic recovery      Today, 3:42 PM
```

A new window with no successful named saves displays `None` for the last named save.

The Update Named Session action defaults to the most recently saved surviving named session for that window. Require confirmation before replacing its saved layout. Apply §7.3.1 on either named-save action.

#### 7.8.2 Grouping and filtering

**R15, R20, R21, R23.** Keep **Group by Type**, a classification selector and independent **Current Window only** and **Unresolved only** filters. Each record retains its actual type, recovery status and association regardless of display placement.

| Classification | Matching records |
|---|---|
| Named | All named layouts |
| Automatic | Every automatic set, including associated clean, set-aside and live sets |
| Unresolved / Error | Records with missing, inaccessible, conflicting or damaged documents |
| Current Window | This window’s automatic set, current name and named saves associated with its UUID |
| All | Every record, including those condensed in the grouped overview |

The grouped overview uses **Unresolved / Error → Current Window → Named → Automatic** precedence. Treat a name and its associated pending sets as one group for placement. If any has a conflict, missing source or error, promote the entire group to **Unresolved / Error**. Preserve type and current-window indicators on individual rows. Only automatic sets without a current name belong in the standalone **Automatic** group.

Place a separate, indented **Unsaved changes** row immediately below its named session’s file list for every associated set with pending work, including set-aside work. Order multiple pending sets newest first. Keep the rows visible even if the named file list is collapsed. A clean associated set gets no unsaved row. The explicit Automatic and All listings still expose every set, including clean ones, once each. Direct filters match records independently of their position in the grouped overview.

#### 7.8.3 Sorting

Support ascending and descending heading clicks. Default to newest successful save first, using named-save time for named rows and checkpoint time for automatic rows. Type defaults to group precedence, name to alphabetical and tab count to largest first. Break equal keys by stable session UUID. Sort groups of related rows by their leading row within each group, keeping associated pending rows adjacent. In an ungrouped view sort all filtered records together. Remember grouping, filtering and sorting across launches.

#### 7.8.4 Example manager layout and actions

```text
Manage Sessions
[Group by Type ✓] [All ▼] [Expand All] [Collapse All]

Session                       Saved            Contents
▼ Unresolved / Error
  [+] Server configuration    Today 3:39 PM    6 tabs
    [+] Unsaved changes       Today 3:41 PM    1 conflict

▼ Current Window
  [+] Xed Development         Today 2:15 PM    8 tabs
    [+] Unsaved changes       Today 3:42 PM    3 files, 1 draft · This window

▼ Named
  [-] Project                 Today 2:15 PM    3 tabs
        main.c                ~/src/app
        notes.txt             ~/src/app
        Untitled 1                             draft
    [+] Unsaved changes       Today 5:40 PM    1 file, 1 draft
    [+] Unsaved changes       Yesterday        2 files · Set aside
  [+] Packaging               Dec 12           9 tabs

▼ Automatic
  [+] shopping.txt            Dec 14           1 tab

[Open] [Open in New Window] [Append] [Rename] [Delete]
```

Use a tree model with separate expandable session and unsaved-set rows. Only files are children of those rows. Start collapsed. Provide **[+] / [−]**, **Expand All** and **Collapse All**. List every file with its folder and applicable state, such as unsaved, conflict, missing, unavailable or draft. File rows are view-only. Restore expansion and selection by stable IDs after checkpoints, resorting and catalog refreshes.

| Action | Result |
|---|---|
| Open a named session | Apply the live-owner and pending-work rules in §7.6. Preserve unrelated work by using another window when necessary |
| Open an unsaved or automatic row | Resume that exact set directly, including a set previously put aside, or switch to its live owner |
| Select the current automatic set | Mark **This window** and disable **Open** and other ownership-taking actions. Do not issue an ownership popup |
| Append | Preserve unrelated work and existing ownership. Never use Append to claim a live set or silently import bypassed edits |
| Rename | Keep the session UUID and event history |
| Delete an unsaved changes row | Confirm which pending work will be lost. Discard only that set’s pending work. Leave the named layout and other windows untouched. Protect live sets |
| Delete a named session | Confirm removal. Preserve automatic work independently and update associations under §7.2.3 |

**Preserve As…** is removed from Phase 1. Resume the set, then use the normal named-save workflow.

#### 7.8.5 Future named-save history

Retain sufficient information to subsequently display a chronological list of named saves associated with a logical window.

```text
Today       2:15 PM   Xed Development
Yesterday   4:20 PM   Plugin Experiments
Dec 14      9:42 AM   Xed Development
```

Phase 1 requires the association data and latest-save display. The expanded history interface is deferred.

#### 7.8.6 Revert Unsaved Files…

**R2, R9, R15, R25.** Expose this action under Tools and in the post-resume summary. List the current working versions in the window, including edits made since resume. Head the checkbox column **Revert** and warn that reverting also loses anything typed since the resume.

| Item | Revert default | Result when selected |
|---|---|---|
| Modified file with readable original | Checked | Reload from disk, establish a new base and keep the tab open |
| Conflicting file with readable original | Checked | Apply **Use Disk Version** even when detached. Keep the tab open |
| Missing, unavailable, unverified or unreadable original | Disabled | Preserve the draft and association |
| Untitled draft | Unchecked, labelled **Discard draft** | Close the tab and remove only its automatic draft |

Update the confirmation button as checks change, for example **Revert 3 Files** or **Revert 3 Files and Discard 1 Draft**. Disable it when nothing is selected. Cancel has no effect. Recheck the source and working revision before discarding. If a file can no longer be loaded, retain its working version and identify the failure. Checkpoint the resulting window without altering any named session.

### 7.9 Preferences and privacy

**R12, R14, R26 · Finding 7 recommendations.** Provide controls for automatic recovery and resume, position restoration, idle and maximum intervals, clean-set retention, recovery folder, excluded directories, per-tab exclusion, manager grouping/filtering/sorting and storage usage and cleanup.

- **Document size.** Set a per-document limit (§10.7). Check source size before a full read and buffer size as it grows, before making additional full snapshots. Show **Excluded — size limit** in the tab and explain the limit. Oversize documents use Xed’s native close confirmation. Never silently evict a previous valid checkpoint or claim that newer text is covered. Re-evaluate after shrinking or Save As.
- **Root.** When running as root, disable recovery before opening, creating, migrating or cleaning the store. Explain why and preserve Xed’s normal save handling. This prevents a privileged invocation with the user’s home from creating root-owned recovery data.
- **Private storage.** Require user ownership, effective directory mode `0700` and file mode `0600`. Reject unsafe links and filesystems that cannot enforce those protections. FAT and NTFS as mounted on the trial system can be sources but cannot host this store. Keep managed objects out of GTK Recent Files.
- **Moving outside home.** Warn before accepting a location outside the home directory. On the trial system the eCryptfs home protects logged-out data. Copies on another disk may remain readable at rest. The store contains plaintext text, filenames and session metadata. Require acknowledgment even when Unix permissions pass. The warning cannot override a failed safety check.
- **Migration and cleanup.** Copy and verify all current and fallback references before switching paths and leases. Retain the working original until the destination is verified. Leave the prior location active on failure. Explain that existing copies and merge exports may remain. Apply §7.3 locking to explicit cleanup as well.

### 7.10 Compatibility and migration

Import existing SessionSaver named session lists and Restore Tabs URI lists into the new storage format.

Treat their contents as clean source references because neither legacy format contains draft text.

Ignore empty URI entries. Preserve valid unavailable entries.

Legacy sessions without known window associations remain unassociated until the user saves them from a working window.

Make migration repeatable without creating duplicate sessions. Retain the original settings to support rollback.

Guard against simultaneous activation of the combined plugin and the original Restore Tabs plugin.

#### 7.10.1 Existing trial stores

Preserve the baseline catalog before any upgrade. Never drop a file draft merely because the new named layout cannot hold it. §10.7 proposes a migration for unique pending versions. Reopening a verified source with no draft or identical text repairs stale detached flags left by the old shared-file behavior. Preserve genuine missing, inaccessible and conflicting drafts. Treat a missing lifecycle field in an older record as unknown until migrated. Do not invent a crash, a save event or a current name based on unrelated files.

### 7.11 Interfaces reserved for Phase 2

Keep storage operations behind a provider boundary. Permit versioned source identities and availability states. A future provider must be able to report a locked or unavailable store without falling back to plaintext. Keep protected and remote tracking disabled in Phase 1. See the [protected and offline recovery plan](protectedRecoveryPlan.md) for the design, tests and threat model.

## 8. Risks

| Risk | Mitigation |
|---|---|
| Failed recovery write followed by exit | Require successful final checkpoint before automatic close |
| Crash during catalog replacement | Atomic publication and last valid catalog |
| Another window rotates the previous catalog | Per-document previous distinct draft and matching base stay reachable |
| A later layout hides unsaved work | Commit its automatic set together and resolve by current session UUID |
| Shared files trigger a chain of dialogs | Xed handles sharing. Recovery shows inline conflicts and one summary |
| Desktop ends Xed before a final write | Bound the termination attempt and keep the last completed checkpoint |
| Unannounced idle window after a crash | Use close state, live lease and notice flag even for old checkpoints |
| Concurrent window updates | Shared coordinator, record-level updates and writer locking |
| Stale asynchronous writes | Document revision checks |
| External file modification | Preserve original base and compare content before replacement |
| Missing source mistaken for untitled document | Persist origin and source availability independently |
| Original reappears before save | Recheck source immediately before replacement |
| Mount point reused by another filesystem | Verify source identity before reassociation |
| Incorrect latest named session | Transactional save-event recording and stable session UUIDs |
| Duplicate or misleading session listings | Independent classification properties and deterministic grouping |
| Xed autosave overwriting recovered conflicts | Suspend automatic source writes for unresolved recovered documents |
| Sensitive plaintext recovery | Exclusion precedence, verified local mounts, private storage and a warning outside home |
| Exhausted disk space | Visible failure and no silent draft eviction |
| Excessive memory use | Lazy loading, immutable object reuse and bounded background work |
| Plugin lifecycle incompatibility | Early feasibility tests against installed Xed |
| Large file or privileged invocation | Exclude oversize tabs visibly and disable recovery for root |

## 9. Phases and tasks

### Phase 0 — Design and lifecycle evidence

- [x] Preserve the trial implementation, tests, installer and original plan on `local/keep-unsaved-changes` in [fork PR #1](https://github.com/p20bolin/xed-sessionsaver-plugin/pull/1). Source revisions are in the [baseline report](recovery.md).
- [x] Establish the isolated Xed 3.4.3 GUI harness. Exercise ordinary startup, Ctrl+Q, Alt+F4, canceled close, failed persistence and forced termination.
- [ ] Maintainer review of this revision, including the open choices in §10.7. Pause before implementation.
- [ ] Verify the physical window close control, Cinnamon logout and restart, canceled logout and SIGTERM under a disposable Cinnamon login. Record observed warnings and the last restored revision for each route.
- [ ] Verify orderly shutdown for all supported paths or document each remaining limitation for maintainer acceptance.

**Evidence for R5–R7 and R17** — The following distinguishes the baseline test results from proposed behavior. Xed source references use 3.4.3 commit `1e5c857`.

| Route | Evidence so far | Remaining acceptance |
|---|---|---|
| Ctrl+Q | `tests/gui.py` smoke and multi-window tests reopened committed edits without changing originals. The write-denial case kept Xed open | Repeat with boot disks, mixed exclusions and final view state |
| Alt+F4 | The smoke, multiple-window and reactivation cases exercised window deletion and recovery | Verify normal-close marker and one commit per exit |
| Window close button | Source inspection of `window_delete_event()` confirms the native path converges on quit | Exercise the actual button separately, including cancellation and write failure |
| Ctrl+W and Close All | The explicit-save GUI case checks Ctrl+W cancel and discard | Verify Close All and mixed covered/excluded windows separately |
| Forced kill | The crash case killed Xed after a checkpoint and recovered its text | Include multiple windows and an idle window |
| Cinnamon logout | Source inspection confirms Xed’s logout inhibitor. No desktop test recorded | Observe warning, cancellation, forced continuation and recovery |
| Restart | No actual restart test recorded | Restart a disposable Cinnamon system with dirty documents and verify recovered revisions |
| SIGTERM | Teardown of a test process is not evidence of a checkpoint | Deliver SIGTERM during editing and during a write. Check bounded exit and last durable state |

**Exit criterion** — Every route has test evidence or an explicitly reviewed limitation. A retained desktop warning is acceptable only with documentation and recovery of the last completed checkpoint.

### Phase 1 — Baseline and follow-up groups

The initial 1A–1D implementation is a trial baseline. The isolated tests exercised a subset of the design. The multi-window trial exposed gaps. The checklist below supersedes the original blanket completion marks.

- [x] **1A** — Combined plugin, coordinator, window IDs, named-save event log, URI migration and startup guards in the baseline (R4, R6, R13, R20).
- [x] **1B** — Versioned objects, atomic catalog replacement, leases, base capture, draft checkpoints, storage preferences and write-failure handling in the baseline (R1, R7, R12, R14).
- [ ] **1B** — Independent corruption fallback after unrelated and no-op checkpoints, including cleanup and migration (R14).
- [x] **1C** — Baseline source checks, missing-file identity, Save As, conflict choices, position and encoding restoration and merge export (R8–R11, R18, R19).
- [ ] **1C** — Shared files, deferred conflicts, verified mounted disks and safe recovery of trial records (R8–R10, R18, R19, R24, R26).
- [x] **1D** — Baseline manager, preferences, isolated tests, small-file performance comparison and local trial installation (R12, R15, R20, R21).
- [ ] **1D** — Verify orderly shutdown, first-window notices, revised named workflow, manager and selective revert in the follow-ups (R3–R7, R15, R17, R20–R25).

#### Proposed pull request sequence

After plan approval, use one PR per group against `p20bolin/xed-sessionsaver-plugin`. Keep the baseline separate. Each change includes its regression tests and corresponding user-guide updates. Do not publish to the upstream project. Groups split the large storage, restore and manager changes so each can be reviewed independently.

| Group | Findings | Scope | Requirements | Tests |
|---|---|---|---|---|
| A | 1 | Local boot disks, UUID verification, absent mount safeguards | R10, R12, R17, R18, R19, R26 | S1–S4 |
| B | 4, 6 | Independent draft fallback, no-op suppression and locked cleanup regression. Finding 6 needs no lock reordering in the baseline code | R1, R2, R4, R7, R11, R14, R17 | I1–I5 |
| C | 2 | Named contents, simultaneous automatic checkpoint, history, migration, update prompt and removal of Preserve As | R3, R4, R13, R14, R20, R22 | N1–N5 |
| D | 2, 8 | Current-session routing, switch or resume, set aside, quiet shared-file restore and summary bar | R5, R8–R11, R18, R19, R23, R24 | N6–N9, S5–S8, W1–W3 |
| E | 3 | Normal close state, Cinnamon lifecycle, SIGTERM and failure evidence | R2, R7, R17 | L1–L5 |
| F | 5 | One-time first-window notice using close state, leases and summary bar | R5, R6, R23, R24 | W4–W8 |
| G | 2, 8 | Expandable manager rows, grouping, filtering, live ownership and selection | R15, R20, R21, R23 | M1–M5 |
| H | 2 | Revert Unsaved Files checklist and confirmation | R2, R9, R15, R25 | M6–M7 |
| I | 7 | Per-document limit, root guard, private store checks and outside-home warning | R12, R14, R26 | P1–P4 |

**Phase 1 exit criterion** — Pass the local data-integrity and lifecycle tests on Xed 3.4.3, document accepted limitations and repeat the maintainer’s daily-use trial after the fixes. Confirm or adjust the notice interval and size limit. Keep Phase 2 pending until these conditions hold.

## 10. Test plan and maintainer review

These are acceptance criteria for the revised design. The evidence table in §9 records what has actually run. Use disposable documents, recovery stores and desktop sessions. For each result record the branch, Xed version, launch mode and observed disk and recovery state.

### 10.1 Recovery, integrity and checkpoint cost

| ID | Exercise and expected result | Requirements |
|---|---|---|
| I1 | Recover two distinct Unicode untitled buffers and a modified file. Check exact text, IDs, tab order, active tab, cursor, selection and unchanged original. Repeat with unusual names, BOM, CRLF, implicit newline and non-UTF-8 text | R1, R2, R11 |
| I2 | Checkpoint draft v1 then v2. Let another window commit, run cleanup and damage v2. Restore v1 with its matching base. Other documents retain their newest good versions | R14 |
| I3 | Repeat I2 with unchanged text, a different dirty tab, cursor movements, selection and tab switches. No cursor-only timer write or draft rotation. Next real commit and normal exit preserve view state | R7, R11, R14 |
| I4 | Interrupt object and catalog publication, damage the manifest, then race a writer against cleanup in another process. At least one valid catalog survives. Neither catalog nor any fallback loses a referenced object | R4, R14 |
| I5 | Deny writes and separately exhaust a disposable store. Check the last good set, visible error, retry and cancel. Measure checkpoint time and UI responsiveness for small and larger workloads on the maintainer’s eCryptfs home. Count writes during cursor-only activity | R7, R14, R17, NFR1–NFR3 |

### 10.2 Sources, missing files and conflicts

| ID | Exercise and expected result | Requirements |
|---|---|---|
| S1 | Edit, quit and resume a file on each D9 disk, including the two `auto` entries. Cover root, login home, FAT, exFAT and NTFS fixtures. A changed device number with a stable UUID is accepted | R1, R10, R26 |
| S2 | Exclude a whole data disk and a subdirectory. Test an alias, `noauto`, USB, a network fstab entry, vault and SSHFS. No excluded content enters the store. Modified excluded files retain native confirmation | R12, R17, R26 |
| S3 | Simulate a missing `nofail` mount with a writable empty directory beneath it. Restart twice and edit the recovered draft. Show Source unavailable, keep the original base and never write beneath the mount point | R10, R18, R26 |
| S4 | Return the expected filesystem, then substitute another UUID at the same path. Verify rechecking on focus, Retry and Save, including unstable inode cases. Prevent replacement or recreation on the wrong volume | R9, R19, R26 |
| S5 | Delete a file on its verified disk. Restart repeatedly, edit the detached draft and check the missing indicator, original URI and base. A clean missing entry remains discoverable. Ordinary untitled text has no source warning | R1, R10, R18 |
| S6 | Return the base, the draft, independently changed text and uncertain identity in turn. Check inline reassociation, clean reopening, deferred conflict and guarded confirmation respectively. Repeat immediately before Ctrl+S | R8–R10, R19, R24 |
| S7 | Cancel or fail Save As and verify the old association. Complete it and check the new base. Confirm recreation on the right disk and race it against another creator | R2, R9, R18, R19 |
| S8 | Change a file before and after checkpointing, including with preserved size and mtime. Keep the true base. Check private three-way merge output, missing-base explanation, canceled resolution and another disk change during confirmation | R2, R8, R9, R14 |

### 10.3 Named saves and window identity

| ID | Exercise and expected result | Requirements |
|---|---|---|
| N1 | Save a layout with modified files and untitled drafts. Try all three choices. Only Save Files and Session writes originals. Cancel changes neither record. No named record retains sourced-file edits | R2, R3, R22 |
| N2 | Kill Xed immediately after a named save, before the timer fires. Open the name explicitly and resume every eligible edit and draft. Simulate checkpoint failure and verify that neither name, association nor history advanced | R4, R14, R20, R22 |
| N3 | Turn automatic recovery off, then test excluded and oversize modified files. Name every uncovered file, enforce the reviewed safeguard and verify no hidden recovery writes | R12, R22, R26 |
| N4 | Save A, B, A, then checkpoint, rename A and delete it. Events retain their order across equal timestamps. B becomes the last surviving save. Deletion preserves automatic work. Check concurrent windows and stale named updates | R4, R14, R20 |
| N5 | Import URI-only sessions twice, ignoring empty entries. Upgrade a trial store with unique old named drafts and clean detached files. Preserve all unique work without manufacturing associations or conflicts | R3, R13, R14, R24 |
| N6 | Save Project with edit B, then save later text C to disk normally. Reopen and read C without a stale conflict. Repeat with newer unsaved edits and Ctrl+Q. Opening Project offers Resume Unsaved Work and restores its window ID | R3, R8, R23 |
| N7 | Open Project, save as Project2, edit and quit. Only Project2 offers those edits. Opening a name updates current identity without adding a save event. Verify provenance independently | R20, R23 |
| N8 | Choose Open Saved Version, quit, then open the name again. The bypassed set stays listed without another offer. Explicit resume clears set-aside state. Cancel leaves all records unchanged | R15, R23 |
| N9 | With multiple matching sets, offer the newest and retain the rest. Include untitled-only work. Switch to a live owner instead of duplicating it and reject competing process claims | R4, R20, R23 |

### 10.4 Session manager and selective revert

| ID | Exercise and expected result | Requirements |
|---|---|---|
| M1 | Open a current named project with multiple pending sets. Show one independent row per dirty set and none for clean sets. Collapsing the name leaves pending rows visible. Automatic and All still expose clean records | R21, R23 |
| M2 | Mark either side of a pair missing or conflicting. Group the pair under Unresolved / Error once. Verify all matching direct filters and intersections, including Current Window | R20, R21 |
| M3 | Expand every kind of row. Check complete names, folders, states, view-only file rows, Expand All and Collapse All. Refresh by checkpoint and update from another window. Preserve selection and expansion by UUID | R15, R21 |
| M4 | Sort by type, timestamp, name and tab count both ways, grouped and ungrouped. Verify ties, adjacent pending rows and remembered preferences after restart | R21 |
| M5 | Disable Open for This window. Resume a pending row directly. Delete a closed unsaved row after confirmation. Verify the name and other windows survive unchanged | R4, R15, R23 |
| M6 | Resume modified, conflicting, missing, unreadable and untitled documents. With default Revert ticks reload modified and conflicting files in place and retain the others, including untitled text | R9, R25 |
| M7 | Change ticks, include Discard draft, type after resume, cancel, then confirm. Check the loss warning, button counts, disabled items and a read failure. A named layout stays unchanged | R2, R15, R25 |

### 10.5 Lifecycle, waiting windows and privacy

| ID | Exercise and expected result | Requirements |
|---|---|---|
| L1 | Close two windows in reverse order using Ctrl+Q, Alt+F4 and the physical close button. Verify independent IDs, final revisions, persisted close times and cleared markers on resume | R4, R7, R17 |
| L2 | Test Ctrl+W, Close All, excluded tabs, failed final writes and cancellation. Verify explicit discard only affects automatic work. Disable and re-enable the plugin without duplicate handlers or changed file-browser preferences | R6, R15, R17 |
| L3 | Log out of Cinnamon with unsaved files and scratchpads in several windows. Record inhibitor behavior. Cancel once, then proceed. Recover at least the last completed revisions with no normal-close marker | R2, R7, R17 |
| L4 | Repeat with Cinnamon restart, including an idle window. Compare the stored and recovered revisions after reboot and document any warning | R5, R7, R17 |
| L5 | Send SIGTERM while idle, editing and writing a checkpoint. Check exit time and last complete revisions. Repeat with forced kill. No partial commit or fabricated normal close | R7, R14, R17 |
| W1 | Open two sessions sharing five clean files, quit and reopen both. No per-file plugin popup, spurious detached record or reattachment prompt. Repair stale clean flags from the trial | R6, R24 |
| W2 | Edit one shared file in both windows. The first save succeeds. On focus Xed alone reports the disk change. The second save offers one conflict decision. Repeat with resume before the second save. Successful reload establishes a new base | R8, R9, R24 |
| W3 | Double-click a file, press Ctrl+N immediately and type. Repeat launches with explicit options, stdin pipe, stdin file, `--wait` and an extra window. Preserve launch intent and all new tabs | R5, R6 |
| W4 | Crash with three dirty windows, one idle for more than a day. Plain start restores one and announces two, even after a weekend | R5, R24 |
| W5 | Repeat W4 starting by opening a file. Open only that file and announce all three crash sets | R5, R6 |
| W6 | Close three windows normally two days ago, one hour ago and now. After a weekend, a plain start resumes the last and announces only the middle one. An explicit file launch stays silent. Test both sides of the 24-hour boundary | R5, R6 |
| W7 | Dismiss the notice and relaunch. No repeated notice or notice in later windows. Resume and leave work again to requalify. Suppress live, clean and set-aside sets | R4, R5, R23 |
| W8 | Combine restored edits, untitled drafts, waiting sets and skipped files. Show one summary with only applicable actions plus individual status details inside affected tabs | R5, R24, R25 |
| P1 | Open files below, at and above the reviewed limit. Grow an untitled buffer past it. Check visible exclusion, bounded copying, previous valid data and native close confirmation | R12, R17, R26 |
| P2 | Simulate effective UID zero with a disposable user home. Verify no recovery directory, files, migrations or ownership changes | R26, NFR4 |
| P3 | Select private and non-private stores, symlinks, FAT and NTFS without owner-only protection. Check outside-home warning and cancellation, permissions and absence of recovery paths from Recent Files | R12, R26, NFR4 |
| P4 | Move a store with current and previous drafts successfully, then interrupt another migration. Verify checksums, leases and continued access to the last complete store | R14, R26 |

### 10.6 Agreed directions from the December 17 review

| Question | Maintainer decision | Design |
|---|---|---|
| Q1 | Include local boot-mounted data disks, including NTFS and FAT. Exclusions win | D9, §7.6.1 |
| Q2 | Named layouts omit edits to sourced files. A named save must guarantee the automatic recovery copy in the same commit | D2, D12, §7.3.1, §7.6, §7.8 |
| Q3 | The logout warning may remain if it cannot safely be removed, is documented and the last checkpoint is recovered | R17, §7.5.2 |
| Q4 | Announce related waiting work once in the first window. Trial the 24-hour interval | D4, §7.5.3 |
| Q5 | Give protected and offline recovery a separate plan, gated by acceptance of local recovery | D10, §7.11 |

The earlier decisions on independent windows, keeping changes after successful quit, explicit replacement, external merge preparation, private storage, missing-source identity, ordered save history and secondary sorting remain in force. The review recommendations in §§7–9 await approval with this revision.

### 10.7 Open questions and proposed defaults

| Question | Recommendation for review |
|---|---|
| What happens if automatic recovery is off or an exclusion prevents a complete copy? | List uncovered files explicitly. Keep all three choices visible and explain why **Save Session Only** is disabled for unprotected edits. Offer file saving or cancellation. If automatic recovery is off, ask for explicit re-enabling before committing either named-save choice. Never silently override an exclusion or publish a partial success |
| How large should a recoverable document be? | Start with a configurable 10 MiB per document, checking raw source and UTF-8 buffer size. Trial the threshold with eCryptfs timing and larger logs. This value is a proposal |
| How should the trial’s older named file drafts migrate? | Keep a verified backup. Preserve unique versions as separately labelled, set-aside automatic recovery copies before stripping file edits from named layouts. Require a verified migration and leave the old store usable on failure |
| How should a live owner in another Xed process be handled if focus cannot be transferred? | Attempt activation through supported desktop APIs. Otherwise identify the owner in the manager and leave its lease intact |
| How should Append affect the current name? | Treat Append as a copy into the destination. Preserve the destination’s working association and never take a lease from the source |
| Is 24 hours appropriate for normal close notices? | Keep one interval constant through the next daily-use trial. Adjust from observed false notices or missed related windows |
| What can Cinnamon guarantee at termination? | Record the warning and last recovered revision for every tested path. Keep the warning if necessary. Document any time limits and remaining loss window before acceptance |

## 11. Future work

- Open individual files from the manager’s file lists.
- Present chronological named saves and optional historical revisions.
- Add integrated comparisons and a configurable external merge application.
- Consider user-defined workspace groups and session search.
- Investigate systemd-only local boot mounts after the fstab policy is validated.
- Follow the separate [protected and offline recovery plan](protectedRecoveryPlan.md) after daily-use acceptance.

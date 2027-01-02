# Keep Unsaved Changes — Session Management and Recovery for Xed

**Status — Phase 1 acceptance review, 2026-12-20.** The [acceptance record](phase1Acceptance.md) maps all 54 rows in §§10.1–10.5 to automated and supplemental checks on Xed 3.4.3. The maintainer has exercised the local recovery build in daily use. Review the scratchpad observation, remaining limitations and trial defaults before the [protected recovery work](protectedRecoveryPlan.md).

**Target** — Xed 3.4.3 on Linux Mint, under the desktops XApp supports: Cinnamon, MATE and Xfce. Cinnamon is the tested baseline. SessionSaver & Recovery combines the SessionSaver and Restore Tabs plugins in Vala. Its purpose is to recover unsaved local text, keep useful scratchpads and reopen projects without losing changes made elsewhere.

**Review and rollout**

- The [PR #2 review](https://github.com/p20bolin/xed-sessionsaver-plugin/pull/2) settled the [design decisions](#106-agreed-directions-from-the-december-17-review) and [trial defaults](#107-maintainer-decisions-and-trial-defaults). The maintainer approved [cleanup after a new exclusion](#791-adding-an-exclusion-after-saving) and deferred conversion of [trial stores](#7101-existing-trial-stores).
- The [proposed PR sequence](#proposed-pull-request-sequence) maps all eight findings to separate follow-up pull requests and acceptance tests. No finding is fixed by the baseline PR. Finding 6 corrects the documented lock order to match the implementation.
- [Group C](https://github.com/p20bolin/xed-sessionsaver-plugin/pull/7) staged the version 2 writer. Group D activates it with [resume and owner routing](recovery.md#opening-a-layout). Start with a fresh recovery folder and preserve trial stores.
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
| Missing source | A file missing from its expected location while the correct filesystem is mounted |
| Reference only | A named layout can remember the file’s location for reopening. Recovery does not capture its text |
| Explicit exclusion | A location or tab the user chose to omit from both named layouts and automatic recovery |
| Detached draft | A recovered editable buffer retaining an association with an unavailable or conflicting source |
| Untitled draft | A document that has never had an associated source |
| Unavailable source | A location whose expected storage is absent, mismatched or inaccessible |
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

See the [baseline test report](recovery.md) and the [isolated GUI scenarios](../tests/gui.py) for the combined plugin’s test coverage.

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

**U2 — Interrupted work.** Edit several files, log out or restart the desktop and recover at least the latest completed checkpoint without writing the drafts over their originals.

**U3 — Named projects.** Save a collection of source files, reference documents and scratchpads under a recognizable name. Reopen that collection later.

**U4 — Multiple windows.** Keep unrelated work in separate windows. Closing a temporary window preserves the recovery set belonging to a larger working window.

**U5 — Unexpected termination.** Recover recently checkpointed work after an application crash, desktop failure or power interruption.

**U6 — External changes.** Resume editing after a Git operation, package upgrade, synchronization service or another editor has changed the underlying file.

**U7 — Ordinary file opening.** Double-click a file in the file manager and quickly open the requested document.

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
- Installation and testing on Linux Mint Cinnamon.

Phase 1 reserves the storage and source identity interfaces in §7.11. Named layouts may contain paths to protected and remote files. Recovery of their contents remains disabled.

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
| R3 | Keep ordered file references, view positions and eligible untitled drafts in named sessions. Keep only a reference for USB, network, vault and oversize files. Omit explicitly excluded tabs. Only automatic sets can hold edits to covered sourced files, including detached drafts. |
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
| R16 | Reserve interfaces for the [separate Phase 2 plan](protectedRecoveryPlan.md). Never admit protected or remote file contents to plaintext recovery. Apply the reference policy in D9. |

**R17 — Closing and discarding.**

| User action | Expected behavior |
|---|---|
| Ctrl+S | Normal explicit save, subject to source checks |
| Save As | Save under the selected filename |
| Ctrl+W | Normal Xed confirmation for unsaved changes |
| Close All | Normal Xed confirmation |
| Ctrl+Q | Checkpoint the affected window and quit |
| Window close button or Alt+F4 | Follow the same verified commit rule as Ctrl+Q |
| Desktop logout | Keep the desktop warning if required. If logout proceeds, recover at least the last completed checkpoint |
| Desktop restart | Attempt a final checkpoint when notified. Restore the last completed work after reboot |
| SIGTERM | Request a bounded final checkpoint for each live window if possible. Preserve the previous commit if interrupted |
| Cancel | Preserve the open document and its recovery state |
| Unexpected termination | Recover the most recent completed checkpoint |

Discard removes the tab from automatic recovery. A named layout and its saved untitled drafts remain intact. A canceled close leaves the window active. On window quit, prompt for uncovered dirty tabs only after securing covered work (§7.5.1). Logout, restart, SIGTERM and sudden termination do not count as normal window closes (§7.5).

**R18 — Missing-source identity.** Persist and visibly indicate when a recovered document previously had a source that is now unavailable. Preserve its original location, base contents and source identity through subsequent checkpoints.

**R19 — Source reappearance.** Detect a previously missing source returning, including before a save or replacement operation. Evaluate the recovered draft against the source using the same conflict rules as an ordinary modified document.

**R20 — Named save association.** Record each successful named session save against its originating window identity. Display the most recent named save associated with the current window independently of automatic recovery activity.

**R21 — Session organization.** Support grouping and sorting by session type, error status and association with the current window, with secondary sorting by timestamp, name and tab count.

**R22 — Atomic named saves.** When recovery is enabled, commit the layout, automatic set with every covered pending edit and draft, current association and history event together. Uncovered file edits may remain open after a warning naming each one. With recovery off, a named save can proceed after all sourced edits are saved. Eligible untitled drafts stay in the named layout (§7.3.1).

**R23 — Resume by identity.** Match by current named session UUID. Switch to a live owner or offer recovery of a closed set. Retain bypassed work until resumed or explicitly discarded.

**R24 — Shared files.** Reopen without per-file plugin prompts. Distinguish shared files from independently changed contents and present one window summary.

**R25 — Selective revert.** Let users review, reload or discard selected working versions without changing a named session.

**R26 — Local storage boundaries.** Include verified local boot disks. Respect exclusions, storage identity, size limits, the root guard and private store permissions.

**R27 — Draft preview.** Let users read part of a stored draft in the session manager, and compare two, without opening or claiming a recovery set ([#48](https://github.com/p20bolin/xed-sessionsaver-plugin/issues/48)).

## 5. Non-functional requirements

**NFR1 — Lightweight operation.** Avoid background helpers, full-directory startup scans, unchanged writes and repeated copying. Apply the document size limit before capture (§7.9). Defer cursor-only updates.

**NFR2 — Responsiveness.** Perform hashing and storage I/O outside the GTK main loop. Capture GTK buffer contents and update widgets on the main thread.

**NFR3 — Durability.** A failed checkpoint must leave the previous completed checkpoint recoverable.

**NFR4 — Privacy.** Use owner-only storage. Disclose plaintext references and respect explicit exclusions for names, paths and contents. Keep file contents, excluded paths and credentials out of logs.

**NFR5 — Predictability.** Recovery must never silently overwrite an original file.

**NFR6 — Maintainability.** Continue using Vala, GTK3, GLib, libpeas and Meson. Keep recovery logic independently testable.

**NFR7 — Compatibility.** Xed 3.4.3 is the tested baseline. Group C also exercised Xed 3.9.5 in the [isolated GUI suite](testing.md#isolated-tests).

**NFR8 — Failure visibility.** Clearly indicate when recovery has failed, been suspended, excluded a document or encountered a missing source.

**NFR9 — Stable identity.** Session names, filenames, display order and timestamps must be independently changeable without breaking document or window associations.

Initial performance targets for small local documents are less than 50 ms additional median warm startup time and less than 10 MiB additional idle proportional memory. Measure larger workloads separately.

## 6. Decisions

### D1 — One combined plugin

**R1, R4, R13.** One application coordinator owns the catalog, recovery and preferences. Each window extension tracks tabs and presents actions. Separate writers lost updates between windows in the original plugins. Retain the original attributions and import both legacy formats.

### D2 — Save the layout and recover the work together

**R2–R4, R20, R22, R23 · Finding 2 · Agreed.** A named session stores file references, tab order, active document, view state for covered files and copies of eligible untitled drafts. A file with a missing original remains a sourced file. Its pending edits and base belong exclusively to automatic recovery.

For USB, network, vault and oversize files, save only the reference needed to reopen the tab. Explicit exclusions override even this reference. Explain any omissions by name in the save dialog. See D9 for privacy and §7.3.1 for edits that cannot be recovered.

When recovery is on, saving or updating a name also commits the window’s automatic set (§7.3.1). Later edits and normal file saves advance only that set. To reopen a name, resolve its current automatic sets first (§7.6). Copies of file edits under a name can outlive later Ctrl+S saves and create false conflicts. Use Save As or version control to keep deliberate variants. Untitled drafts need a named copy because they have no disk version.

### D3 — One automatic set per logical window

**R4, R14, R15.** Resuming a set reclaims its persistent window UUID and lease. A single global last window would let a temporary window displace another project. Show timestamps, tab previews, dirty counts and the latest named save.

Keep named sessions until explicitly removed. Retain unresolved and unsaved work, including set-aside sets, until saved or explicitly discarded. Initially keep the newest 20 closed clean sets. Never evict live sets.

**Finding 4 recommendation.** Retain each session’s preceding distinct draft per document, including its matching base. A previous global catalog protects catalog publication but can be rotated by another window. Keep both protections (§7.3.2).

### D4 — Resume one window and identify waiting work

**R5, R6, R23, R24 · Finding 5 · Agreed.** On a plain launch resume the newest eligible, nonempty automatic set. Preserve explicit file opening, stdin, new-document requests, Ctrl+N, additional windows and `--wait`. Opening every window would interfere with a specific request. Complete silence can make older work appear lost. Apply the one-time notice rule in §7.5.3, with a 72-hour interval (24 hours during the trial).

### D5 — Full base and draft for modified files

**R8–R11, R14.** Capture what Xed actually loaded or last saved. Promote the base into durable storage when a file becomes dirty. Reuse immutable objects by content. Metadata alone misses same-size edits and changes made before a checkpoint. A diff alone depends on a base that may have disappeared. Full editor text permits external three-way merging. Keep raw source and editor-text digests distinct (§7.2.1).

### D6 — Checkpoint meaningful changes

**R7, R14, R17, R22 · Findings 3 and 4.** Automatic recovery, resume, and position restoration default to enabled. Use configurable delays of five seconds after editing stops and thirty seconds during continuous edits. A timer-only policy can miss the final edit. A write on every cursor move causes unnecessary synchronization and can displace a usable fallback. Use the triggers in §7.4 and the close rules in §7.5.

### D7 — Persistent private recovery directory

**R12, R14, R26.** Default to `$XDG_STATE_HOME/xed/session-recovery/`, normally `~/.local/state/xed/session-recovery/`. Temporary and cache directories may be cleared between runs. A user-selected directory must pass the same safety and migration checks (§7.9).

### D8 — Quiet restore and explicit conflict resolution

**R2, R8, R9, R19, R24 · Findings 2 and 8 recommendation.** Restore editable drafts, mark conflicts on the tab and defer the decision until Save or explicit Resolve. Per-file dialogs can block the entire restore. Opening a shared file alone does not change its contents. Default to keeping both versions. Verify the disk version again immediately before replacement.

### D9 — Separate file references from content recovery

**R3, R10, R12, R18, R19, R26 · Finding 1 and PR #2 comment 8.** Decide separately whether the project may remember a file and whether the plugin may copy its text. Evaluate explicit exclusions first, including resolved aliases. Then apply the most specific configured and live mount, including nested mounts.

| Source | Named layout | Automatic content recovery |
|---|---|---|
| Explicitly excluded location or tab | Omit entirely, even if another row would allow a reference | None |
| Local root, home, login-mounted home or temporary directory on the root disk | File reference and view state | Eligible |
| Local boot mount listed in `/etc/fstab` without `noauto`, including NTFS, FAT and exFAT | File reference and view state | Eligible while mounted on the expected filesystem |
| Network filesystem, including a boot mount, or remote URI | Reference only | None |
| USB or removable media, `noauto`, vaults and other FUSE mounts | Reference only | None |
| Additional boot mount defined only in a systemd unit | Reference only | Outside Phase 1 mount detection |
| File over the document size limit | Reference only, even on an otherwise eligible disk | None for the oversized text |

**Clean oversized files in the trial.** Under §7.9, only a named layout saves a new reference for a file over the limit. A plain launch resumes the automatic set and therefore skips that clean tab. Group I keeps this behavior for daily-use review. P1 checks both launch paths and the retention of prior valid drafts when a buffer grows past the limit.

**Paths and filenames can be sensitive.** Phase 1 stores named references in plaintext. Until Phase 2 encryption is available, add sensitive locations to **Recovery Preferences → Excluded directories** before saving a session if their paths or filenames should remain private. This includes locked vaults and network shares. The exclusion must also work for remote location prefixes and aliases. An exclusion blocks new records. For existing copies see §7.9.1.

**Filesystem coverage.** Retain the baseline’s `ext2`, `ext3`, `ext4`, `btrfs`, `xfs`, `zfs`, `f2fs`, `ecryptfs` and `overlay` support. Extend it to local boot filesystems, including `ntfs3`, `vfat`, `exfat` and verified local NTFS reported as `fuseblk`. Match the live type when fstab says `auto`. An arbitrary FUSE mount such as `fuse.sshfs` does not qualify. These generic fixtures illustrate the rules.

| Example mount | Live type | Configuration |
|---|---|---|
| `/mnt/example-work` | ext4 | Local boot disk |
| `/mnt/example-archive` | xfs | Local boot disk with `auto` and `nofail` |
| `/mnt/example-shared` | fuseblk (local NTFS) | Local boot disk with `auto` and `nofail` |
| `/media/example-removable` | exfat | Removable USB drive, reference only |

**Mount identity.** Store the expected mount root and relative path. Prefer a filesystem UUID. For a stacked filesystem such as eCryptfs or overlay without its own UUID, compare filesystem type, mount root and the backing filesystem UUID when it can be identified. Device numbers may change and inodes are only hints.

- If the expected mount is absent or identity positively differs, show **Source unavailable**, retain any prior draft and prohibit recreation or replacement there. A writable empty `nofail` mount directory is still an absent mount.
- If the expected mount is present but no stable identifier can be obtained, record **identity unverifiable**. Use the normal base, draft and current content checks for existing files. A missing UUID alone must not block a save. For missing files require the explicit, exclusive recreation procedure in §7.6.1.
- If mount presence itself cannot be established, defer writing until the expected mount can be checked. Never infer presence solely from a directory’s existence.

Source eligibility does not establish that a filesystem can securely host the recovery store (§7.9).

### D10 — Keep protected storage separate

**R16 · Agreed.** Leave extensible source identity and storage interfaces (§7.11). Plaintext caching of a protected file defeats the protection users expect when its volume is locked. The [separate design](protectedRecoveryPlan.md) defines the threat model and rollout gate.

### D11 — Separate origin from availability

**R10, R18, R19.** Preserve the original URI, source identity, availability and base independently of GTK’s internal tab type. Turning an unavailable file into an ordinary untitled draft would lose the ability to detect a returning original. Retain the association until successful Save As, confirmed reassociation or explicit discard.

### D12 — Keep current session, provenance and save history distinct

**R20, R22, R23.** Each automatic set has one nullable `current_session_id`. Opening, saving or updating a named session sets it. `opened_from` records where a window started. It becomes stale for resume routing after Save Session As. A successful named save appends one ordered event. Opens, autosaves, renames and file saves append none. Remove **Preserve As…** from Phase 1 because it copied file drafts into a name. A user can resume and save a layout through the normal transaction.

### D13 — Independent classifications and expandable rows

**R15, R21, R23–R25.** Type, association and unresolved status overlap. A single classification hides valid matches. Group related rows without duplicating records. A normal child row disappears when its parent collapses, so an unsaved set needs its own expandable row next to the named session (§7.8).

### D14 — Preview drafts in the manager, not in tooltips

**R15, R27, NFR2, NFR4.** Sets often share a title or hold different edits of the same file. Telling them apart meant opening each one, which claims it. A tooltip and a preview pane are both feasible.

| | Tooltip on a row | Pane under the list |
|---|---|---|
| Comparison | One draft, gone when the pointer moves | Stays open and shows two side by side |
| Text | A few lines without scrolling | A page that scrolls and can be copied |
| Keyboard | Hard to reach | Follows the selection |
| Privacy | Any hover puts document text on screen | Appears only after the user turns it on |
| Disk work | GTK expects the text at once, so the worker needs a cache and a second query | Shows **Loading…** until the worker answers |

Use the pane. Keep the tooltip for the full path, which it already shows. A separate window for each draft would need its own handling beside the modal manager and leave the user to arrange the windows. See §7.8.7.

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
        maintenance
```

The catalog contains window identities, named sessions, automatic recovery records, named-save associations and references to immutable content objects.

Use opaque identifiers for storage objects.

The optional `locks/maintenance` marker is empty and private (0600). Its modification time records the last automatic cleanup attempt in this folder. It contains no identifiers, paths or text. It is local to the folder, outside both catalogs and omitted from a move. Existing version 2 stores need no conversion.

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
| `filesystem_uuid`, `source_mount`, `source_relative_path` | Optional filesystem UUID and expected location. For stacked filesystems record `filesystem_type` and `backing_uuid` when available. Device and inode fields are diagnostic hints |

Recheck identity before comparing contents. A raw-byte change can affect encoding or line endings even when displayed text matches. Preserve the current disk representation when loading a clean match. Require review if the editing base is uncertain. A present mount without an available UUID is a separate case under D9.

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
| Named | Covered file references and view metadata, minimal references for USB, network, vault and oversize files, and text for eligible untitled drafts only. Omit explicitly excluded entries and all sourced-file base and draft objects, including previous versions |
| Automatic | Full eligible working state, base and draft references, previous distinct draft per document, and the fields below |

For a reference-only tab, retain its position and a credential-free location sufficient to reopen it. Do not store contents, previews, content hashes, base objects or drafts. Strip credentials, access tokens and sensitive query parameters before persisting a URI. If no safe reference is possible, omit the entry and warn in the dialog. An explicit exclusion leaves no new entry, path, filename or derived preview in either record.

| Automatic field | Transition |
|---|---|
| `current_session_id` | Set on opening or successfully saving a name. Clear on deletion of that name. No inference from file overlap |
| `opened_from` | Record the starting named session separately from later saves |
| `closed_at` | Set only on committed normal window close. Clear on resume. A missing value needs a lease check before classifying a crash |
| `set_aside` | Set when choosing Open Saved Version or publishing a partial recovery copy. Clear when the user resumes this set |
| `announced` | Mark when included in the one-time notice. Reset on resume, never on mere catalog refresh |
| `tracking_stopped` | Set when the plugin or automatic recovery is disabled. Preserve the last covered checkpoint for manual inspection. Clear after explicit resume or re-enabling in the same live window (§7.5.5) |
| `saved_at` | Last successful working checkpoint. A normal close with no changed work or view state updates only `closed_at`. Notice, rename, tracking and set-aside metadata writes leave `saved_at` unchanged |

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
  "tracking_stopped": false,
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

**Automatic cleanup of interrupted writes ([#58](https://github.com/p20bolin/xed-sessionsaver-plugin/issues/58)).** Routine publication still retires objects as they leave both catalogs. Explicit cleanup can immediately remove all unreferenced objects. For leftovers that routine publication misses, use the following best-effort pass.

1. Schedule one timer per coordinator after initialization, successful unlock or a change of store. Check again hourly while enabled. Defer while busy and cancel the timer on deactivation. Do all disk work on the FIFO without prompting for keys.
2. Take the writer lock without waiting. Require the existing private directories, an active version 2 store, the expected encryption header if encrypted and two readable catalogs with verified checksums. Under the lock, check and reserve the rolling 24-hour interval using the marker. A crash after reservation can defer work until the next day. If a clock correction leaves the marker in the future, reset it to the current time and wait another 24 hours before scanning. Never adjust object timestamps.
3. Enumerate outside the lock. Consider only private, single-link regular files with UUID names in `objects/` that neither generation uses. Require a positive modification time at least seven days old. The file is immutable, so this estimates age since writing. The instant it lost its last reference is unknown.
4. In batches of up to 128 candidates, reacquire the writer lock without waiting. Revalidate the store and both catalogs, including previous drafts and all bases, and check each file's safety and age again before unlinking. Stop on contention or failed catalog validation. A failure can leave more unused files for a later pass. Never rewrite catalogs or read source documents as part of this work.

#### 7.3.1 Saving and updating a named session

Use the same workflow for **Save Session As…** and **Update Named Session…**. Confirm the exact replacement target. After applying exclusions, show the inline privacy note from §7.9 only if the layout will retain a **reference-only** entry under D9. This includes USB, network, vault and oversize files. Link directly to **Excluded directories**. Recheck the list if the user changes exclusions before saving. Do not open a separate alert.

For all saves, list any omitted tabs by name in the dialog, even when clean. Keep the list transient. Never copy it into a session or log.

Count dirty sourced files separately from untitled drafts. Name each file whose changes will lack recovery and distinguish **reference only** from **omitted**. For example, “The session will save only the path to big.log. You’ll lose your edits to big.log if you close without saving.” An excluded file gets the same warning about edits plus an explanation that its path will be omitted.

| Choice | Result |
|---|---|
| **Save Files and Session** | Available with recovery on or off. Run the normal source checks and save all dirty sourced files, including those outside recovery. Wait for success and recapture the window. Cancellation, unresolved conflicts or failed writes stop the named operation. Eligible untitled drafts remain in the named layout |
| **Save Session Only**, recovery on | Leave originals and working edits untouched. Allow excluded, oversize and other uncovered file edits to remain open after the individual warnings. Capture every covered pending edit and draft in the same commit as the layout |
| **Save Session Only**, recovery off | Disable while any sourced file has unsaved edits. Offer to enable recovery explicitly or save the files first. With no dirty sourced files, allow the layout and eligible untitled drafts to be saved |
| **Cancel** | Leave both session records, the current association and save history unchanged |

With recovery enabled, publish the layout, automatic checkpoint, `current_session_id` and one named-save event in the **same catalog generation**. If the required checkpoint fails, fail the named save. Never downgrade a covered file to a warning because persistence failed. Only the predeclared coverage exceptions above may bypass automatic capture.

With recovery off, do not enable it implicitly or create an automatic checkpoint. Commit the layout and save event together, and update the live window’s current name. Previously stopped sets stay separate. Disk writes already approved by the user cannot be undone by a later catalog failure. Recheck revisions and coverage before committing, and repeat the warning if the uncovered list changed. §7.5.1 still protects unsaved work on close.

#### 7.3.2 Independent fallback for each draft

Keep the previous **distinct** draft reference in each session’s document record with its own hash, matching base, format and identity metadata. Advance it only after a different draft for that document is durably published. Other windows, other tabs, unchanged text and cursor-only updates cannot displace it. This applies to named untitled drafts as well as automatic drafts. Never add a sourced-file draft to a named session.

If the newest object fails verification, try that document’s prior valid version, report the damage and identify which version was recovered. Keep other documents at their newest valid revisions. A damaged manifest still uses `catalog.previous.json`. If neither copy is usable, retain the evidence and report the failure. Never silently substitute an empty document. Once a draft is explicitly discarded, reverted or resolved by saving, retire its fallback from active recovery so an old edit cannot reappear.

**Group B trial format.** The optional `previous_draft` contains one document record, its `saved_generation` and the snapshot’s `saved_at` timestamp when available, with no nested history. A successful save, Revert or reload from disk changes `draft_epoch` so an immediate edit cannot revive the discarded draft even if a clean checkpoint never ran. Restoring a pending draft continues its existing history. A source URI or document ID change also breaks the sequence. During the version 1 trial, named files retain the baseline snapshot behavior without additional sourced-file history. The named format changes with Groups C and D.

An interrupted publication may also leave text outside both catalogs. The [optional inspector design](unreferencedDraftsPlan.md) describes how an independent reader could examine a private copy. These files have no role in automatic recovery.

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

When resume is enabled, choose the newest eligible nonempty automatic set by the later of `saved_at` and `closed_at`, breaking ties by session UUID. This includes a recently resumed window closed without changes. Named offers and the reference checkpoint for §7.5.3 still use `saved_at`. Skip set-aside sets, stopped tracking records and live leases. Explicit launches keep requested files, stdin, `--wait` and new-document behavior. §7.5.3 governs the one possible notice independently of whether a set was automatically opened.

Ctrl+Q invokes `FileQuit`. The close button and Alt+F4 reach `window_delete_event()`, which in Xed 3.4.3 checks busy states and calls the same `_xed_cmd_file_quit()`. Cover both entry points and guard against duplicate commits.

For a normal window close or Ctrl+Q with recovery enabled, use the following sequence. Ctrl+W and Close All retain their explicit tab-discard semantics.

1. Check for loading, saving, printing or another unsafe state. Separate covered edits and drafts from uncovered dirty tabs. Capture a consistent revision and prevent changes while finalizing.
2. Durably checkpoint every covered edit, untitled draft and final view position **before** asking about uncovered files. Keep the lease and leave `closed_at` unset during the decision. Do not rotate unchanged draft history.
3. List **only uncovered dirty tabs** by name and offer **Save**, **Close without Saving** and **Cancel**. If Xed cannot limit its prompt to those tabs, use a plugin dialog. Never hand a mixed window to a blanket discard prompt.
4. **Save** waits for successful native saves of the listed tabs. **Close without Saving** discards only those uncovered edits. **Cancel**, a failed save or a changed revision leaves the window open and the covered checkpoint intact. Recheck coverage after Save As. If only the saved tabs’ coverage checks are still pending after 2.5 seconds, show **Checking Recovery** with **Keep Window Open**. Unless canceled, finish closing when the checks complete and the revisions still match. If other activity blocks closing, explain that the files were saved and the user can retry.
5. For a confirmed exit, verify final revisions, commit any remaining changes and set `closed_at` before releasing ownership. Leave the covered set resumable. Tab destruction during shutdown must never be mistaken for an explicit discard. A timestamp-only close leaves `saved_at` unchanged.
6. On checkpoint failure keep the window open. Offer **Retry**, **Save Normally** and **Cancel**. Saving normally can write files the user explicitly selects. It cannot bypass protection of remaining covered drafts or silently authorize discard.

With recovery off, use Xed’s ordinary save and close prompts. On resume of an automatic set, clear `closed_at`, `tracking_stopped`, `announced` and `set_aside`. Persist the transition before accepting edits so an immediate crash can be detected.

#### 7.5.2 Logout, restart and termination

Xed 3.4.3’s `update_can_close()` in `xed-window.c` installs a GTK logout inhibitor when tabs cannot close. Its cookie is private. Cinnamon may report “There are unsaved documents” even after a checkpoint because recovered edits deliberately remain modified. Preserve that warning if safe plugin-level removal is unavailable. Document the observed behavior after testing. Never mark a draft clean to silence it.

Cinnamon and MATE offer `org.gnome.SessionManager`. Xfce offers `org.xfce.SessionManager` with the same registration, query, end, cancel and stop steps. Watch for both names and register with the one that appears. Two details apply only to Xfce. Its 4.18 release builds a client’s object path from the registration strings alone, so include the process ID. It also keeps a registered client’s command line in a saved session. Set `RestartStyleHint` to never, because that command line can name excluded documents and resuming work is the plugin’s job.

On a supported desktop termination notification or SIGTERM, request a bounded final checkpoint of all live windows through the main loop and storage worker. Avoid GTK or file I/O in an asynchronous signal handler. Respect termination deadlines and normal process exit. If no hook runs, a deadline expires or a write fails, restore at least the most recent complete commit. A kill or power cut cannot promise later keystrokes. At the default intervals, edits since the last checkpoint can include five seconds of idle delay or thirty seconds of continuous typing, plus any write in progress.

Leave `closed_at` unset for logout, restart, SIGTERM and crashes, even when a final checkpoint succeeds. Verify this separately from normal window close. A canceled logout must leave live documents and leases intact.

#### 7.5.3 First-window notice

**R5, R6, R24 · Finding 5.** Only the first window of a fresh Xed process can announce waiting windows. Take the newest eligible set’s last successful checkpoint time **before** updating any launch metadata as the reference. Count only other sets with pending work. On an explicit file launch no set has been resumed, so all unowned crash sets are candidates.

| Waiting automatic set | Plain start | Start by opening a file |
|---|---|---|
| No `closed_at` and no live lease, regardless of checkpoint age | Announce | Announce |
| Normally closed no earlier than 72 hours before the reference checkpoint, including closes after it | Announce | Silent |
| Normally closed earlier | Silent | Silent |
| Already resumed, live anywhere, clean, set aside, tracking stopped or already announced | Silent | Silent |

Check the exclusion row first. For a normal close use `closed_at >= reference_saved_at - RELATED_CLOSE_WINDOW`, 72 hours, with no upper bound. The trial used 24 hours, which missed a window closed on Friday once another had been used on Monday. A window can close after the reference without advancing its own last checkpoint. Comparing with the current wall clock would hide work after a weekend. Comparing only checkpoint ages would hide a window left idle before a crash. Revalidate leases under the catalog lock, record each included set as announced once, and leave dismissal independent of set-aside status. A set becomes eligible for another notice only after resume and a subsequent departure with pending work. All sets remain accessible through the manager.

#### 7.5.4 One window summary

Combine restored files and drafts, waiting windows and skipped files in **one dismissible bar**. Show only relevant clauses and actions. For example, “Restored 3 files with unsaved changes and 1 draft. 2 other windows have unsaved work. 1 file skipped.” Offer **Revert Unsaved Files…**, **Manage Sessions…** and skipped-file details as applicable. Never repeat the waiting count in later windows of the process. Keep source-specific warnings inside their own tabs. Recovery failure can still require an immediate dialog.

#### 7.5.5 Disabling the plugin or stopping automatic recovery

When the plugin or automatic recovery is disabled for a live window, checkpoint its covered working state and mark the set `tracking_stopped` before relinquishing the lease. If persistence fails, report the failure and retain the last good record. Stopping tracking is separate from normal close and crash detection. Do not automatically reopen, announce or offer this set by name. Label it **Tracking stopped** in the manager and allow explicit inspection or resume.

Capture edits before detaching the document handlers. If a paired named save is still writing, wait for it to finish and apply the resulting current session ID to the stopped record before committing it.

Native saves and discards while the plugin is disabled can make the recorded text stale. Re-enabling in the same live window reconciles against the current tabs, clears the flag and checkpoints the live state. Recheck the stopped record and claim the lease under the catalog writer lock. Keep the window identity and any renamed title. After deletion allocate a new automatic session ID. If the original identity is in use, belongs to another set or has independent edits, assign fresh window and session IDs to the live tabs and preserve the other set. Do not replay the stopped checkpoint over the live buffers. A later launch after a native close leaves the old set available only through the manager.

### 7.6 Restore decision table

**First resolve the session.** Examine **all** automatic sets whose `current_session_id` matches the requested name’s UUID. File overlap, save history, `opened_from` and the time of the named save cannot establish ownership. Apply these rules in order.

| Priority | Action |
|---|---|
| 1. Any live owner | Switch to the owning window even when a newer closed set exists. Stay here if this is the owner. If several windows own matching sets, prefer the current window, otherwise let the user choose. Never take a live lease |
| 2. No live owner, at least one eligible set with pending work | Filter out clean, set-aside and tracking-stopped records **before** sorting. Offer the newest remaining set by checkpoint time with a stable UUID tie-breaker. Show counts and time, with **Resume Unsaved Work**, **Open Saved Version** and **Cancel** |
| 3. No owner and no eligible pending work | Open the saved layout using current source files and named untitled drafts |

If another process owns the set, request activation using the desktop’s supported interfaces. If focus cannot move, identify the owning window in the manager and leave its lease intact. Recheck ownership before claiming a set. All other matching records remain available in the manager.

**Resume Unsaved Work** claims the existing set and its window ID, clears the flags in §7.5.1 and restores the working versions, including newer untitled text. **Open Saved Version** retains the matched set and marks it set aside. Exclude it from automatic resume and subsequent offers until the user explicitly resumes its row. Give the saved layout its own working set. **Cancel** leaves the offered set and ownership untouched. An unrelated checkpoint due in the invoking window runs after the dialog and restore finish, including on Cancel. Opening an automatic row resumes it directly. Opening Project does not search for work belonging to Project2.

**Partial resume.** When exclusions or damage require a copy of an automatic set associated with a named layout, publish the verified tabs under a fresh window ID. Apply the same rule to an unnamed window when some tabs are skipped, so the next launch does not announce the original as another waiting window. Carry over `current_session_id` and `opened_from` when present without recording a named save. Mark the original set aside in the same transaction and retain all its data for direct access. Leave the original unchanged on cancellation, failed publication or an empty result. Append keeps the destination’s associations.

Typing in the invoking window supersedes automatic startup restore. During an explicit Open, keep the edits and open the requested session in another window. A change to exclusions or the recovery store cancels the pending request.

**What counts as pending work.** Every modified sourced file counts. Compare untitled drafts with the current named layout by content hash, matching each saved copy at most once. A draft with no matching copy counts as pending. A matching scratchpad still opens as modified in Xed. It needs no resume offer or waiting notification by itself. A closed set with no pending or unresolved work is subject to clean retention unless set aside or tracking stopped.

**Then resolve each document.** The named-session offer is a single response to an explicit open. Do not show per-file plugin popups on open or resume. Validate storage and source identity before treating a file as available.

| Stored state | Current source | Action |
|---|---|---|
| Untitled draft | No original | Restore modified with no missing-source warning |
| Covered file with no draft, including stale detached records | Available and verified | Load current disk text normally. Clear any obsolete detached state |
| Reference only | Accessible | Reopen the source through Xed. Keep the tab outside automatic content recovery while it remains ineligible under D9 |
| Clean or reference-only entry | Missing, inaccessible or unavailable | Keep the reference and show the status inline with Retry or Locate. Never fabricate a draft or silently drop the tab |
| Modified file | Matches draft | Load current file as clean and clear detached state, including on reappearance |
| Modified file | Matches base | Apply draft as modified without writing the file |
| Modified file | Differs from both | Keep editable draft, label **Conflict**, offer Resolve on the tab. Defer the dialog until Save or Resolve |
| Modified file | Missing on verified disk | Preserve base, draft and location. Show **Source missing** |
| Modified file | Disk absent or wrong filesystem | Keep detached draft with **Source unavailable**. Prohibit writes there |
| Modified file | Unreadable | Retain detached draft with access warning, Retry and Save As |
| Previously missing | Returns matching base with pending changes | Offer inline reattachment as modified |
| Previously missing | Returns independently changed | Show **Conflict** inline. Apply §7.7 on Save or Resolve |
| Any sourced entry | Expected mount present, stable identifier unavailable | Apply D9 and compare contents. Preserve any uncertain editing base for explicit review. Lack of a UUID alone does not imply a mismatch |
| Any draft | Damaged object | Attempt that document’s previous distinct draft, report damage and preserve healthy siblings |
| File open in another window | Any content | Apply the same comparisons. Open normally with its own draft where applicable. Leave Xed’s existing cross-window bar and Edit Anyway choice to Xed |

If a verified mount disappears under a live tab, keep the loaded text editable and allow Save As elsewhere. Leave a clean tab clean until edited, then keep its loaded base with the draft. Reserve read-only placeholders for entries restored without text.

A second window is not a conflict. Apply §7.8.4 when appending to a window that already has edits. If two projects independently edit one file, the first ordinary save succeeds against the base. On focus the other attached tab gets Xed’s normal disk-change bar. If still dirty, its save rechecks the source and shows one conflict dialog if required. Suspend automatic source writes for unresolved drafts.

#### 7.6.1 Missing-source save behavior

When the user requests Save on a detached document, recheck the original location before proceeding.

If the original is still missing, the user can choose among three actions.

- **Recreate Original…** with explicit confirmation after checking that the expected mount is present and has no known mismatch.
- **Save As…**
- **Cancel**

If the original has returned, follow the applicable comparison and conflict rules.

Immediately before recreation or replacement, repeat the D9 mount and identity checks. An absent expected mount or positive mismatch blocks the original destination, including via Save As. When the mount is present but a stable identity is unavailable, require normal content checks for an existing file or explicit confirmation for a missing file. A different safe Save As destination remains available. Use exclusive creation so a file returning during the decision cannot be overwritten.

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

Open the containing directory in the default file manager. The user can perform the merge using an external application of their choice.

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

8 tabs · 2 unsaved files · 1 draft
1 unresolved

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

**Update Named Session…** defaults to the live window’s `current_session_id`, including immediately after opening a name. If the ID is empty or its target was deleted, offer **Save Session As…** or let the user explicitly choose a target. Always display the target name in the replacement confirmation. **Last named save** is informational only. Apply §7.3.1 on either named-save action.

#### 7.8.2 Grouping and filtering

**R15, R20, R21, R23.** Keep **Group by Type**, a classification selector and independent **Current Window only** and **Unresolved only** filters. Each record retains its actual type, recovery status and association regardless of display placement.

| Classification | Matching records |
|---|---|
| Named | All named layouts |
| Automatic | Every automatic set, including associated clean, set-aside and live sets |
| Unresolved / Error | Records with missing, inaccessible, conflicting or damaged documents, or edits waiting to be reattached (§7.8.8) |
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

Use a tree model with separate expandable session and unsaved-set rows. Only files are children of those rows. Start collapsed. Provide **[+] / [−]**, **Expand All** and **Collapse All**. List every file with its folder and applicable state, such as unsaved, conflict, missing, unavailable or draft. File rows support inspection and copying paths. Restore expansion and selection by stable IDs after checkpoints, resorting and catalog refreshes.

For [#16](https://github.com/p20bolin/xed-sessionsaver-plugin/issues/16), **Ctrl+C** and **Copy Path** copy the selected locations in list order. Include all files of a selected session, skip scratchpads and count each child row once. Keep session actions restricted to a single session row.

| Action | Result |
|---|---|
| Open a named session | Apply the live-owner and pending-work rules in §7.6. Preserve unrelated work by using another window when necessary |
| Open an unsaved or automatic row | Resume that exact set directly, including a set previously put aside, or switch to its live owner |
| Select the current automatic set | Mark **This window** and disable **Open**, **Open in New Window** and **Append**. Do not issue an ownership popup or duplicate the window’s scratchpads |
| Append | Copy the selected layout or checkpoint. Preserve the destination’s current name and save history. Leave the source set, flags and lease untouched |
| Rename | Keep the session UUID and event history |
| Delete an unsaved changes row | Confirm which pending work will be lost. Discard only that set’s pending work. Leave the named layout and other windows untouched. Protect live sets |
| Delete a named session | Confirm removal. Preserve automatic work independently and update associations under §7.2.3 |

**Append when a file is already open.** A named layout contains a file reference, even if an associated automatic set holds unsaved edits. Keep the open tab and skip that duplicate reference. To copy those edits, append the recovery row explicitly. This uses its last committed checkpoint. Keep unrelated untitled drafts separate even if their text matches.

- Keep the destination tab unchanged. Skip an incoming draft only when the source, base, text and save format are known to match. Treat uncertain matches as distinct.
- For a different incoming draft, open a detached **Appended copy** with a new document ID. Retain its source, base and source status. Checkpoint the two versions separately under the destination’s normal recovery policy.
- Never autosave the copy to the shared path. Offer Save As. Before replacing the original, require explicit confirmation and repeat the source checks in §§7.6–7.7. If one version has been saved since the other was loaded, check the other against its own base before writing.

**Preserve As…** is removed from Phase 1. Resume the set, then use the normal named-save workflow.

The **Status** column follows §7.8.8.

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
| File or scratchpad excluded by directory or per-tab choice | Disabled, labelled **Excluded from recovery** | Keep the live edits. If every row is disabled, explain the reasons without opening the checklist |
| Untitled draft | Unchecked, labelled **Discard draft** | Close the tab and remove only its automatic draft |

Update the confirmation button as checks change, for example **Revert 3 Files** or **Revert 3 Files and Discard 1 Draft**. Disable it when nothing is selected. Cancel has no effect. Recheck the source and working revision before discarding. If a file can no longer be loaded, retain its working version and identify the failure. Checkpoint the resulting window without altering any named session.

#### 7.8.7 Draft preview

**R27 · D14.** A **Preview** button shows a read-only pane below the list. It is off by default. Remember the choice like the grouping and filters.

| Selection | Pane |
|---|---|
| One file or scratchpad, or a session with a single tab | Its stored draft |
| Two of these | Both, side by side in list order |
| Anything else | A line explaining what to select |

- **Which text.** Show the stored draft of an automatic set or a named scratchpad. For **This window** that is the last checkpoint, not the live buffer. Never read the source file. Rows without stored text, such as clean files and reference-only locations, say so.
- **Which part.** Show up to 200 lines or 16 KiB. Start a scratchpad at the top. Start an edited file three lines before the first difference from its editing base, because two drafts of one file usually begin the same. State the line numbers and the total.
- **Read only.** Read under the writer lock so that cleanup in another process cannot remove the object, and release it before showing anything. Take no lease and publish nothing. A set in use elsewhere can be previewed.
- **Worker.** Load, verify, decrypt and cut the text on the coordinator’s worker. Only the page reaches GTK. While one draft loads, remember only the latest selection.
- **Exclusions.** Apply the same coverage check as a restore before reading the draft. An excluded file shows **Excluded from recovery** and no text. If the exclusions change while a page is open, clear it at once and check again. Check again after a catalog change too, because it can withdraw a drive, share or remote folder. Discard any read that started under the old rules.
- **Damage.** If the newest draft or its base fails verification, show the previous distinct draft that a restore would use (§7.3.2), with its time. If neither verifies, show no text.
- **Encryption.** The page exists only in memory. The manager is unavailable while the store is locked. If recovery can later lock itself while Xed runs ([#32](https://github.com/p20bolin/xed-sessionsaver-plugin/issues/32)), locking must clear an open page.

#### 7.8.8 Status column

**R15, R23 · [#63](https://github.com/p20bolin/xed-sessionsaver-plugin/issues/63).** A row describes what opening it gives, and its totals match the tabs listed below it. Count files and drafts separately. Use the same wording in the window summary and the resume offer.

| Row | Totals | File | Untitled draft |
|---|---|---|---|
| Named | `1 draft` | No label, because it opens from disk | `Draft` |
| Automatic | `1 unsaved file`, `1 draft` | `Unsaved` if edited | `Draft` |
| Automatic, draft text not in its named layout | `1 draft, changed` or `2 drafts, 1 changed` | | `Draft`, `Changed` |

The number of tabs with work that the named layout lacks still decides what to offer, which row is called **Unsaved changes** and what retention may remove. Do not display that number, because it leaves out drafts that the layout also holds.

| State found when the manager loads | Label | Counted as unsaved | Counted as unresolved |
|---|---|---|---|
| Missing, unavailable, unreadable, conflicting or damaged | Its own label | If edited | Yes |
| Source back, with edits to reattach | `Source returned` | Yes | Yes |
| Source back, no edits | `Source returned` | No | No, it opens normally |
| Disk already holds the recovered text | None | No | No |
| Excluded location | `Excluded` | No | No, it will not open |
| Appended copy, even if its text matches the disk | `Appended copy` | Yes | Yes |

Session rows show totals only. Put a state on the tab’s own line.

Compare local files on the worker each time the list loads. Never contact a server for this list. The mount table or desktop connection shows that a lost share or remote folder is back, which replaces a stored `Source unavailable` or `Server address changed`. Other stored states, such as `Conflict`, stay until the tab is opened. If the server fails while the connection stays open, the list can say `Source returned` until then.

These results exist only in the manager’s copy of the catalog. Do not store them, and keep retention on the stricter stored status.

### 7.9 Preferences and privacy

**R12, R14, R26 · Finding 7 recommendations.** Provide controls for automatic recovery and resume, position restoration, idle and maximum intervals, clean-set retention, recovery folder, excluded directories, per-tab exclusion, manager grouping/filtering/sorting and storage usage and cleanup.

**Per-tab opt-out ([#18](https://github.com/p20bolin/xed-sessionsaver-plugin/issues/18)).** Skip the tab in new captures and remove its automatic recovery record from both catalogs without waiting for another edit. Match by window, automatic session and document ID. Preserve the open buffer, named layouts, independent copies and objects still referenced by either generation. Wait for an in-flight checkpoint and check the lease and generation before removal. Report incomplete cleanup. Directory exclusions retain the separate choices in §7.9.1.

- **Sensitive references.** Recovery Preferences and the user guide should both say “Paths and filenames are stored in plaintext. Exclude sensitive locations before saving.” Repeat this line in the save dialog only under §7.3.1. Exclusions apply to both named layouts and automatic recovery. Match both local and remote prefixes on path boundaries. Apply exclusions to future writes. Offer a separate choice for existing records (§7.9.1).
- **Document size.** Start with a configurable 10 MiB limit per text document (§10.7). Check source size before a full read and buffer size as it grows, before making additional full snapshots. Show **Over size limit — edits not recovered** in the tab. Keep only the named reference for a sourced file. An oversized untitled draft has no reference to keep. Warn the user and include it in §7.5.1’s uncovered-tab confirmation. Never silently evict a previous valid checkpoint or claim that newer text is covered. Re-evaluate after shrinking or Save As.
- **Root.** When running as root, disable recovery before opening, creating, migrating or cleaning the store. Explain why and preserve Xed’s normal save handling. This prevents a privileged invocation with the user’s home from creating root-owned recovery data.
- **Private storage.** Require user ownership, effective directory mode `0700` and file mode `0600`. Reject unsafe links and filesystems that cannot enforce those protections. A FAT or NTFS mount that cannot enforce private modes can still supply a file reference but cannot host this store. Keep managed objects out of GTK Recent Files.
- **Moving outside home.** Warn before accepting a location outside the home directory. Moving from an encrypted home to another disk may leave persistent copies readable at rest. The store contains plaintext drafts, filenames and session metadata. Require acknowledgment even when Unix permissions pass. The warning cannot override a failed safety check.
- **Migration and cleanup.** Copy and verify all current and fallback references before switching paths and leases. Retain the working original until the destination is verified. Leave the prior location active on failure. Explain that existing copies and merge exports may remain. Apply §7.3 locking to explicit cleanup as well.

#### 7.9.1 Adding an exclusion after saving

**Approved for the trial.** Keep retroactive cleanup in one optional operation that previews matching records and applies the confirmed removal through the existing store transaction. Future captures always respect the exclusion, even if the cleanup option is later withdrawn.

When adding an exclusion, check named layouts, automatic sets and per-document fallbacks in both catalogs. Include originals set aside during partial resume (§7.6), even for unnamed windows. A skipped draft can remain in the original after its other tabs reopen in a new working set. Match location prefixes and known aliases, including detached documents’ original locations. Show how many files, sessions and drafts are affected. If matches exist, offer these choices before applying the change.

| Choice | Effect |
|---|---|
| **Keep Them** | Apply the exclusion to future captures. Explain that existing paths, filenames and any stored drafts remain readable in the recovery folder |
| **Remove Recovery Files** | Apply the exclusion and remove matching records from the active store. List any unsaved versions by file and require separate confirmation before discarding them |
| **Cancel** | Leave the exclusion list, saved paths and drafts unchanged. Canceling the draft confirmation also returns without deleting anything |

After **Keep Them**, allow the user to run the same cleanup later without lifting the exclusion. Remove only matching records. Keep the other tabs in a set-aside original retrievable. For a dirty tab open in this process, confirmed removal deletes its stored draft and leaves the buffer and its modified state intact. Subsequent checkpoints must respect the exclusion. Closing the tab or window still requires Xed’s ordinary save or discard decision (§7.5.1).

**Remove Excluded Recovery Files…** uses the saved rules. Disclose that confirmed removal also sweeps all unused recovery files in the active folder. When no matches remain, the explicit button runs that sweep without another question. Report the count and combined size of files deleted, distinguish removal of session references alone and say when nothing needed removal. Applying a new rule with no matches, choosing **Keep Them** or cancelling must never trigger the sweep. **Clean Unused Recovery Files** runs the sweep alone and reports the count and combined size of deleted files or says when none were found.

Keep the exclusion rule in preferences, separate from recovery records. Explain that the rule itself can reveal the directory name. Skip records owned by a live window in another Xed process. Identify those windows and offer to retry after they close. Do not report a complete cleanup while any match remains.

Follow §7.3. Collect decisions outside the writer lock. Under the lock, recheck leases, revisions and the exclusion policy. Ask again if the removal scope changed. Reject stale checkpoints that could reintroduce excluded records. Publish and verify a cleaned current catalog and a valid cleaned `catalog.previous.json`. Preserve unrelated sessions, remove derived previews and collect only objects no longer reachable from either catalog. An interrupted cleanup must leave a usable catalog. Report incomplete cleanup and allow a retry, including when only the previous catalog or unreferenced objects still need cleaning.

Removal cannot guarantee secure erasure. Backups, merge exports, the previous store after a move and Xed’s own recent-file history are outside this cleanup.

### 7.10 Compatibility and migration

Import existing SessionSaver named session lists and Restore Tabs URI lists into the new storage format.

Treat their contents as clean source references because neither legacy format contains draft text.

Ignore empty URI entries. Preserve valid unavailable references in named layouts, applying D9 exclusions and URI sanitization before importing. Do not import uncovered file contents.

Legacy sessions without known window associations remain unassociated until the user saves them from a working window.

Make migration repeatable without creating duplicate sessions. Retain the original settings to support rollback.

Guard against simultaneous activation of the combined plugin and the original Restore Tabs plugin.

#### 7.10.1 Existing trial stores

**Version 1 compatibility.** Group A adds optional mount identity fields. Group B adds an optional previous draft and its matching base to each document record. Neither group converts the store or changes its version. For older records, recheck mount identity under D9 and assume no per-document fallback until one is recorded.

In the [baseline store](../src/storage.vala), `Store.parse()` accepts unknown fields in a valid version 1 catalog. `Store.references()` counts only `base_object` and `draft_object`. Baseline cleanup can delete objects referenced only by a new fallback field, and a store move can omit them. Use isolated stores for A and B tests. Keep fallback writes out of the installed store until D activates the new version (§9).

**Trial conversion deferred.** The trial used disposable edits. Defer a version 1 to version 2 converter, including conversion of old named drafts, until real data needs it. Start version 2 trials in a fresh store. If the selected folder contains a version 1 store, leave both catalogs and all objects intact, explain the version difference and offer another location. Never silently reset, delete or reinterpret an older store.

This deferral applies only to trial data. Keep the URI-only imports in §7.10, verified recovery-folder moves in §7.9 and protection of current and fallback drafts in §7.3.2. If conversion becomes necessary, verify the new store and account for every pending version before switching.

### 7.11 Interfaces reserved for Phase 2

Keep storage operations behind a provider boundary. Permit versioned source identities and availability states. A future provider must be able to report a locked or unavailable store without falling back to plaintext. Keep protected and remote content recovery disabled in Phase 1. D9 permits credential-free named references unless explicitly excluded. See the [protected and offline recovery plan](protectedRecoveryPlan.md) for the design, tests and threat model.

## 8. Risks

| Risk | Mitigation |
|---|---|
| Failed recovery write followed by exit | Require successful final checkpoint before automatic close |
| Crash during catalog replacement | Atomic publication and last valid catalog |
| Another window rotates the previous catalog | Per-document previous distinct draft and matching base stay reachable |
| A later layout hides unsaved work | Commit covered work together and check live owners and all eligible pending sets for the current session UUID |
| Mixed close discards protected work | Checkpoint covered edits before prompting only about uncovered tabs |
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
| Sensitive paths in plaintext named layouts | Explain that even an uncovered file can reveal a path. Apply explicit exclusions before saving or importing any references and warn before moving outside home |
| Exhausted disk space | Visible failure and no silent draft eviction |
| Excessive memory use | Lazy loading, immutable object reuse and bounded background work |
| Plugin lifecycle incompatibility | Early feasibility tests against installed Xed |
| Large file or privileged invocation | Exclude oversize tabs visibly and disable recovery for root |
| Document text visible to others while browsing sessions | Keep the preview off until the user turns it on. Never show text on hover |

## 9. Phases and tasks

### Phase 0 — Design and lifecycle evidence

- [x] Preserve the trial implementation, tests, installer and original plan on `local/keep-unsaved-changes` in [fork PR #1](https://github.com/p20bolin/xed-sessionsaver-plugin/pull/1). Source revisions are in the [baseline report](recovery.md).
- [x] Establish the isolated Xed 3.4.3 GUI harness. Exercise ordinary startup, Ctrl+Q, Alt+F4, canceled close, failed persistence and forced termination.
- [x] Maintainer review of the design and trial defaults in §§10.6–10.7. The [desktop results](phase1Acceptance.md#cinnamon-and-termination-evidence) supplement the original trial evidence.
- [x] Exercise title-bar close, mixed close, disabling and re-enabling tracking, delayed clipboard callbacks, cancellation, disk failure and SIGTERM in isolated Xed profiles.
- [x] Exercise Cinnamon logout, cancellation and restart in a disposable QEMU/KVM guest. The guest ran the Cinnamon session manager on Xvfb and rebooted. Record the [warnings and last restored revisions](phase1Acceptance.md#cinnamon-and-termination-evidence).
- [x] Document the [shutdown results and limitations](phase1Acceptance.md#lifecycle-and-waiting-windows) for maintainer review. The desktop checks covered the virtual machine. Physical desktop shutdown remains untested.

**Historical evidence for R5–R7 and R17** — The following records the earlier isolated runs. See the [Phase 1 acceptance record](phase1Acceptance.md) for follow-up results, including the actual Cinnamon logout and guest reboot. Xed source references use 3.4.3 commit `1e5c857`.

| Route | Earlier evidence | Follow-up requested at the time |
|---|---|---|
| Ctrl+Q | The mixed close test committed a modified file and scratchpad before the excluded-file decision. Cancel retained both, Save wrote only the listed file, and discard left both original files intact. Write denial kept the window open | Repeat on the maintainer’s boot disks |
| Alt+F4 | Independent closes, final selections, close timestamps and clearing on resume passed. The mixed prompt preserved the original checkpoint time on discard | Confirm with the desktop theme in use |
| Window close button | XTest clicked Metacity’s actual close control on the second window. Both independent drafts survived in the correct sets | Check Cinnamon decorations, cancellation and failure |
| Ctrl+W and Close All | Native cancel and discard passed. Close All removed automatic tabs and left the named snapshot intact | Check with everyday files |
| Tracking stopped | Disabling the extension or automatic recovery committed the final edits and released the lease. Re-enabling used native saves, preserved the ID and skipped stopped rows on subsequent startup or named Open | Inspect manually resumed stopped rows |
| First window after interruption | Three dirty windows were killed together. A plain launch resumed one and announced two, including an idle draft. A file launch preserved the requested file and announced all three. A second launch skipped announced sets | Check the wording during daily use |
| Related normal closes | The weekend fixture reported one related window. Storage tests included a close exactly 24 hours before the reference and excluded one a microsecond earlier. Xed renumbering an untitled tab no longer changes the checkpoint time | Confirm the trial interval |
| Forced kill | The crash test recovered a completed checkpoint. A private session service exercised two windows, including one left idle after cancellation | Verify with a disposable desktop session |
| Cinnamon logout | The isolated D-Bus service observed both GTK inhibitors, query and end responses, and retained leases on cancel. The source stayed unchanged and the scratchpad advanced from `a` to `ab` before forced exit and recovery | Observe the actual desktop warning, cancellation, forced continuation and recovery |
| Restart | The same end-session protocol is handled without a normal-close marker. No machine reboot was performed | Restart a disposable Cinnamon system and verify recovered revisions |
| SIGTERM | Real signals preserved two newly edited windows, an unchanged idle checkpoint and the previous draft when the writer was locked. The blocked process exited in about 1.8 seconds. No normal-close marker appeared | Repeat under desktop load |

**Exit criterion** — Every route has test evidence or an explicitly reviewed limitation. A retained desktop warning is acceptable only with documentation and recovery of the last completed checkpoint.

### Phase 1 — Baseline and follow-up groups

The initial 1A–1D implementation is a trial baseline. The isolated tests exercised a subset of the design. The multi-window trial exposed gaps. The checklist below supersedes the original blanket completion marks.

- [x] **1A** — Combined plugin, coordinator, window IDs, named-save event log, URI migration and startup guards in the baseline (R4, R6, R13, R20).
- [x] **1B** — Versioned objects, atomic catalog replacement, leases, base capture, draft checkpoints, storage preferences and write-failure handling in the baseline (R1, R7, R12, R14).
- [x] **1B** — Independent corruption fallback after unrelated and no-op checkpoints, including cleanup and migration (R14). See [Group B verification](testing.md#group-b-verification-on-2026-12-18).
- [x] **1C** — Baseline source checks, missing-file identity, Save As, conflict choices, position and encoding restoration and merge export (R8–R11, R18, R19).
- [x] **1C** — Shared files, deferred conflicts, verified mounted disks and safe handling of older stores (R8–R10, R18, R19, R24, R26).
- [x] **1D** — Baseline manager, preferences, isolated tests, small-file performance comparison and local trial installation (R12, R15, R20, R21).
- [x] **1D** — First-window notices and combined restore summary in isolated profiles (R5, R6, R23, R24). See [waiting windows](recovery.md#waiting-windows). Daily-use confirmation of the interval remains open.
- [x] **1D** — Group G manager tree, independent filters, ownership and protected Append in isolated profiles (R2, R4, R9, R15, R20, R21, R23). See [manager behavior](recovery.md#managing-layouts-and-automatic-recovery) and M1–M5.
- [x] **1D** — Group H selective revert in isolated profiles (R2, R9, R15, R25). See [Reverting unsaved files](recovery.md#reverting-unsaved-files) and M6–M7.
- [x] **1D** — Group I size limits, exclusion cleanup, root and permission guards and verified moves in isolated profiles (R12, R14, R15, R26). See [Privacy and maintenance](recovery.md#privacy-and-maintenance) and P1–P5. The [follow-up tests](phase1Acceptance.md#privacy-and-migration) include real filesystems on guest disks.
- [x] **1D** — Repeat the daily-use trial and exercise shutdown, named updates and selective revert in controlled tests (R3–R7, R15, R17, R20–R25).
- [ ] Review the [observations and limits](phase1Acceptance.md#interpretation-and-remaining-decisions) and confirm the 10 MiB default for Phase 2.

#### Proposed pull request sequence

Use one PR per group against `p20bolin/xed-sessionsaver-plugin`. Keep the baseline separate. Each change includes its regression tests and corresponding user-guide updates. Do not publish to the upstream project. Groups split the large storage, restore and manager changes so each can be reviewed independently.

| Group | Findings | Scope | Requirements | Tests |
|---|---|---|---|---|
| A | 1 | Local boot disks, stacked and UUID-less filesystems, absent mount safeguards | R1, R3, R9, R10, R12, R16–R19, R26 | S1, S2 classification, S3–S4 |
| B | 4, 6 | Independent draft fallback, no-op suppression and locked cleanup regression. Finding 6 needs no lock reordering in the baseline code | R1, R2, R4, R7, R11, R14, R17 | I1–I5 |
| C | 2 | Complete record format, named references, coverage prompts, atomic automatic checkpoint, update targeting and the version 2 writer | R3, R4, R12, R13, R14, R20, R22, R26 | N1–N5, S2 storage and exclusions |
| D | 2, 8 | Live-owner routing, resume, set aside, quiet shared-file restore, reopening reference-only tabs and unavailable placeholders, summary bar and activation of the new named format | R2–R6, R8–R12, R14–R20, R22–R24, R26 | N6–N9, S2 reopen, S5–S8, W1–W3 |
| E | 3 | Mixed-window close, tracking stopped, Cinnamon lifecycle, SIGTERM and failure evidence | R2, R4–R7, R15, R17, R23 | L1–L5 |
| F | 5 | One-time first-window notice using close state, leases and summary bar | R5, R6, R23, R24 | W4–W8 |
| G | 2, 8 | Expandable manager rows, grouping, filtering, live ownership, selection and Append | R2, R4, R9, R15, R20, R21, R23 | M1–M5 |
| H | 2 | Revert Unsaved Files checklist and confirmation | R2, R9, R15, R25 | M6–M7 |
| I | 7 | Per-document limit, exclusion cleanup, root guard, private store checks and outside-home warning | R12, R14, R15, R26 | P1–P5 |

**Deployment dependency for C and D.** Review them in separate PRs and install them together. A and B use optional version 1 fields in isolated stores (§7.10.1). C defines the complete version 2 record, including fields for E and F, and stages its writer. D enables version 2 in a fresh store once the named-save tests pass and users can resume pending work. Verify that the baseline rejects version 2. Never install C alone or overwrite a trial store.

**Phase 1 exit criterion** — Pass the local data-integrity and lifecycle tests on Xed 3.4.3, document accepted limitations and repeat the maintainer’s daily-use trial after the fixes. Confirm or adjust the notice interval and size limit. Keep Phase 2 pending until these conditions hold.

## 10. Test plan and maintainer review

These are acceptance criteria for the revised design. The [acceptance record](phase1Acceptance.md) gives the results for each row. Use disposable documents, recovery stores and desktop sessions. For each result record the branch, Xed version, launch mode and observed disk and recovery state.

### 10.1 Recovery, integrity and checkpoint cost

| ID | Exercise and expected result | Requirements |
|---|---|---|
| I1 | Recover two distinct Unicode untitled buffers and a modified file. Check exact text, IDs, tab order, active tab, cursor, selection and unchanged original. Repeat with unusual names, BOM, CRLF, implicit newline and non-UTF-8 text | R1, R2, R11 |
| I2 | Checkpoint draft v1 then v2. Let another window commit, run cleanup and damage v2. Restore v1 with its matching base. Other documents retain their newest good versions. Repeat after moving the store and verify all fallback objects survive | R14 |
| I3 | Repeat I2 with unchanged text, a different dirty tab, cursor movements, selection and tab switches. No cursor-only timer write or draft rotation. Next real commit and normal exit preserve view state. Revert a checkpointed edit and type before the next checkpoint. Verify that only post-revert drafts can become fallbacks, including after restart | R7, R11, R14 |
| I4 | Interrupt object and catalog publication, damage the manifest, then race a writer against cleanup in another process. At least one valid catalog survives. Neither catalog nor any fallback loses a referenced object | R4, R14 |
| I5 | Deny writes and separately exhaust a disposable store. Check the last good set, visible error, retry and cancel. Measure checkpoint time and UI responsiveness for small and larger workloads on an eCryptfs test home. Count writes during cursor-only activity | R7, R14, R17, NFR1–NFR3 |

### 10.2 Sources, missing files and conflicts

| ID | Exercise and expected result | Requirements |
|---|---|---|
| S1 | Edit, quit and resume on local boot fixtures including `auto`, root, FAT, exFAT and NTFS. On an eCryptfs home exercise save, exclusive recreation and conflict resolution with a backing UUID and with no stable ID. Keep baseline types eligible and tolerate device renumbering | R1, R9, R10, R26 |
| S2 | Save and reopen a layout containing USB, network, vault and oversize files. Check each reference, order and unavailable placeholder. Verify no contents, hashes or credentials in the store. Repeat with explicit exclusions for a directory, remote prefix, alias and tab. Omit all their metadata and name omissions only in the save dialog. Include `noauto`, network fstab and SSHFS cases | R3, R12, R16, R17, R26 |
| S3 | Simulate a missing `nofail` mount with a writable empty directory beneath it. Restart twice and edit the recovered draft. Show Source unavailable, keep the original base and never write beneath the mount point | R10, R18, R26 |
| S4 | Return the expected filesystem, then substitute another UUID at the same path. Verify rechecking on focus, Retry and Save, including unstable inode cases. Prevent replacement or recreation on the wrong volume | R9, R19, R26 |
| S5 | Delete a file on its verified disk. Restart repeatedly, edit the detached draft and check the missing indicator, original URI and base. A clean missing entry remains discoverable. Ordinary untitled text has no source warning | R1, R10, R18 |
| S6 | Return the base, the draft, independently changed text and a mismatched volume in turn. Check inline reassociation, clean reopening, deferred conflict and blocked writes respectively. Repeat immediately before Ctrl+S | R8–R10, R19, R24 |
| S7 | Cancel or fail Save As and verify the old association. Complete it and check the new base. Confirm recreation on the right disk and race it against another creator | R2, R9, R18, R19 |
| S8 | Change a file before and after checkpointing, including with preserved size and mtime. Keep the true base. Check private three-way merge output, missing-base explanation, canceled resolution and another disk change during confirmation | R2, R8, R9, R14 |

### 10.3 Named saves and window identity

| ID | Exercise and expected result | Requirements |
|---|---|---|
| N1 | Save a layout with modified files and untitled drafts. Try all three choices. Only Save Files and Session writes originals. Cancel changes neither record. No named record retains sourced-file edits. On save and update, check that a covered layout shows no privacy note. Add a clean reference-only file, follow the note’s link and exclude it. The note disappears and the omission remains visible | R2, R3, R12, R22 |
| N2 | Kill Xed immediately after a named save, before the timer fires. Open the name explicitly and resume every eligible edit and draft. Simulate checkpoint failure and verify that neither name, association nor history advanced | R4, R14, R20, R22 |
| N2 · Repeat request | Confirm Save Session As while an earlier checkpoint holds up the save. Press Ctrl+Alt+S twice and release the writer lock. Check for exactly one successful save and one fresh dialog. Cancel it. Repeat while the named save itself is waiting for the lock | R3, R14, R20 |
| N3 | With recovery off, save dirty files and a named layout without enabling recovery. Verify untitled drafts, no automatic write and a disabled Save Session Only with an offer to enable recovery while sourced edits remain. With recovery on, choose Save Session Only after warnings naming excluded and oversize files. Check that edits stay open, excluded paths are omitted, oversize references survive and all covered edits and drafts commit atomically | R3, R12, R22, R26 |
| N4 | Save A, B, A, then checkpoint, rename A and delete it. Events retain their order across equal timestamps. B becomes the last surviving save. Deletion preserves automatic work. Check concurrent windows and stale named updates | R4, R14, R20 |
| N5 | Import URI-only sessions twice, ignoring empty entries. Select a version 1 store with and without optional A and B fields. Verify that both catalogs and all objects stay unchanged. Cancel or choose a fresh destination. Check version 2 activation at D, rejection by the old reader and no C-only rollout | R3, R13, R14, R24 |
| N6 | Save Project with edit B, then save later text C to disk normally. Reopen and read C without a stale conflict. Repeat with newer unsaved edits and Ctrl+Q. Opening Project offers Resume Unsaved Work and restores its window ID. Repeat with an excluded tab or a damaged sibling. Edit the recovered copy and verify the next offer contains those edits. Fail publication and verify the original is still offered. Type in a blank or edited window while an explicit Open waits for the catalog lock. Verify both the caller’s edits and the requested project in a separate window. | R3, R8, R23 |
| N7 | Open Project in a fresh window and update it. Save as Project2, edit and quit. Only Project2 offers those edits. Reopen Project in the same logical window and check Update targets Project even if Project2 was the last named save. Delete the current name and verify the picker or Save Session As, never a fallback overwrite | R20, R22, R23 |
| N8 | Choose Open Saved Version, quit, then open the name again. The bypassed set stays listed without another offer. Explicit resume clears set-aside state. Cancel leaves the offer unchanged. Let a checkpoint fall due in the invoking window during the offer. Cancel or resume elsewhere and verify that the original edits reach disk without further typing. Reopen an unchanged named scratchpad repeatedly without offers or extra set-aside sets. Editing it triggers the offer | R15, R23 |
| N9 | A newer clean or set-aside set cannot hide an older pending set. A newer closed set cannot hide an older idle live owner. Include untitled-only work, multiple pending sets and competing processes. Switch to a live owner first, otherwise offer the newest eligible pending set. Deny focus transfer and verify that the manager identifies the owner without taking its lease | R4, R20, R23 |

### 10.4 Session manager and selective revert

**Group G follow-up for M5.** In the Group B trial, holding the catalog writer lock until the destination’s checkpoint was waiting caused **Append** to close the manager without adding the selected tab or displaying a message. The same steps with the lock free added the tab. Test **Open** separately when it targets an existing window. Opening in a new window uses a different destination.

The Group F trial also reproduced a lost **Open** request in the `shared` scenario on Xed 3.4.3. Hold the writer lock until the edited window’s checkpoint is waiting. Choose another named layout that shares its files and press Enter. The manager closed without a message and the second window never opened, even after the checkpoint finished. Selecting the same layout after the checkpoint completed opened it successfully. Include the invoking window in M5 even when the destination will be a new window.

| ID | Exercise and expected result | Requirements |
|---|---|---|
| M1 | Open a current named project with multiple pending sets. Show one independent row per dirty set and none for clean sets. Collapsing the name leaves pending rows visible. Automatic and All still expose clean records | R21, R23 |
| M2 | Mark either side of a pair missing or conflicting. Group the pair under Unresolved / Error once. Verify all matching direct filters and intersections, including Current Window | R20, R21 |
| M3 | Expand every kind of row. Check names, folders, states, copying paths from files and sessions, Expand All and Collapse All. Refresh by checkpoint and update from another window. Preserve selection and expansion by UUID | R15, R21 |
| M4 | Sort by type, timestamp, name and tab count both ways, grouped and ungrouped. Verify ties, adjacent pending rows and remembered preferences after restart | R21 |
| M5 | Disable Open and Append for This window. Verify its scratchpads stay single and appending an independent layout still copies its drafts. Resume a pending row directly. Try Open and Append during a checkpoint in the invoking or destination window. Each request must complete once or show a visible retry message. Delete a closed unsaved row after confirmation. Append a named reference, an identical draft and a different draft to a dirty tab in turn. Only the last adds a detached copy. Verify separate recovery after restart, save-time checks, unchanged destination name and intact source set and lease | R2, R4, R9, R15, R20, R23 |
| M6 | Resume modified, conflicting, missing, unreadable and untitled documents. With default Revert ticks reload modified and conflicting files in place and retain the others, including untitled text | R9, R25 |
| M7 | Change ticks, include Discard draft, type after resume, cancel, then confirm. Check the loss warning, button counts, disabled items and a read failure. A named layout stays unchanged | R2, R15, R25 |
| M7 · Discard shortcut | Select an untitled draft with Space and press Alt+D immediately. Verify the new shortcut works without waiting for GTK to repaint. A paste delivered during the review must still prevent discard | R2, R15, R25 |
| M7 · Exclusions | Revert a covered file alongside a tab excluded by directory or per-tab choice. Check that only the covered edit is lost. Repeat with only excluded edits and verify the explanation | R2, R12, R25 |
| M7 · Repeat request | Hold the writer lock while confirming Revert. When the reloaded tab accepts input, press Ctrl+Alt+R twice and edit again. Release the lock. Verify one fresh checklist, cancel it and check that the new edit survives with its original document ID and the disk file is unchanged | R2, R9, R25 |
| M8 | Added after the Phase 1 acceptance record. Preview a scratchpad, an edited file and two drafts of the same file side by side. Check the starting line, line counts and copied text. Preview a set owned by another window. Check that both catalogs and the source stay unchanged and that arrow keys, Copy Path and Enter still act on the list. Exclude the file while its text is shown and check that the text goes away. Remove the exclusion and check that it returns. Damage the newest draft and check that the earlier one is identified. Repeat with an encrypted store and inspect it for plaintext | R15, R27 |
| M9 | Added after the Phase 1 acceptance record. Save a layout while a file and a draft are unsaved. Check the totals in the window summary, both rows and the resume offer, then edit the draft and check **changed**. Check each state in §7.8.8, including a reconnected remote file with and without edits. Verify that the stored catalog stays unchanged | R15, R23 |

### 10.5 Lifecycle, waiting windows and privacy

| ID | Exercise and expected result | Requirements |
|---|---|---|
| L1 | Close two windows in reverse order using Ctrl+Q, Alt+F4 and the physical close button. Verify independent IDs, final revisions, persisted close times and cleared markers on resume | R4, R7, R17 |
| L2 | Test Ctrl+W, Close All, cancellation and failed final writes. Quit with one covered dirty file, one untitled draft and one excluded dirty file. Confirm only the excluded item is listed and Close without Saving preserves both covered versions across restart. Repeat with a dirty 11 MiB file, choose Save and verify the window closes without a second quit request. During a slow check, choose Keep Window Open and confirm editing can continue. Disable the plugin, save or discard natively and close. Verify no automatic restore, offer or crash notice. Re-enable in the same window and check the live state, flag reset, single handlers and unchanged file-browser preferences. Repeat after renaming, deleting or claiming the stopped row. Verify the live drafts checkpoint and close successfully without undoing another window’s work | R2, R4–R7, R15, R17, R23 |
| L3 | Log out of Cinnamon with unsaved files and scratchpads in several windows. Record inhibitor behavior. Cancel once, then proceed. Recover at least the last completed revisions with no normal-close marker | R2, R7, R17 |
| L4 | Repeat with Cinnamon restart, including an idle window. Compare the stored and recovered revisions after reboot and document any warning | R5, R7, R17 |
| L5 | Send SIGTERM while idle, editing and writing a checkpoint. Check exit time and last complete revisions. Repeat with forced kill. No partial commit or fabricated normal close. Restart with a checkpointed scratchpad and verify that the latest valid version reopens once and the fallback stays internal | R7, R14, R17 |
| W1 | Open two sessions sharing five clean files, quit and reopen both. No per-file plugin popup, spurious detached record or reattachment prompt. Repair stale clean flags from the trial. Repeat with the disk absent during checkpoint and back before restore. Verify its identity and clear detached flags on clean files without prompting | R6, R24 |
| W2 | Edit one shared file in both windows. The first save succeeds. On focus Xed alone reports the disk change. The second save offers one conflict decision. Repeat with resume before the second save. Successful reload establishes a new base | R8, R9, R24 |
| W3 | Double-click a file, press Ctrl+N immediately and type. Repeat launches with explicit options, stdin pipe, stdin file, `--wait` and an extra window. Preserve launch intent and all new tabs | R5, R6 |
| W4 | Crash with three dirty windows, one idle for more than a day. Plain start restores one and announces two, even after a weekend | R5, R24 |
| W5 | Repeat W4 starting by opening a file. Open only that file and announce all three crash sets | R5, R6 |
| W6 | Close three windows normally four days ago, two days ago and now. After a weekend, a plain start resumes the last and announces only the middle one. An explicit file launch stays silent. Test both sides of the 72-hour threshold and a window last edited before the reference checkpoint but closed after it. A close with no new work updates `closed_at` and leaves `saved_at` unchanged | R5, R6 |
| W7 | Dismiss the notice and relaunch. No repeated notice or notice in later windows. Resume and leave work again to requalify. Suppress sets that are live, clean, set aside or marked `tracking_stopped` | R4, R5, R23 |
| W8 | Combine restored edits, untitled drafts, waiting sets and skipped files. Show one summary with only applicable actions plus individual status details inside affected tabs. Resume an unnamed window with an excluded draft. Relaunch and verify no second notice for its original, the copy has the newer edits and the skipped draft survives in the set-aside original | R5, R24, R25 |
| P1 | Open files below, at and above 10 MiB, then repeat with a custom limit. Compare blank-launch resume and reopening a named layout for a clean oversized local file (D9). Grow an untitled buffer past the limit. Check visible limits, bounded copying, prior valid data, named file references and uncovered-tab confirmation | R12, R17, R26 |
| P2 | Simulate effective UID zero with a disposable user home. Verify no recovery directory, files, migrations or ownership changes | R26, NFR4 |
| P3 | Select private and non-private stores, symlinks, FAT and NTFS without owner-only protection. Check outside-home warning and cancellation, permissions and absence of recovery paths from Recent Files | R12, R26, NFR4 |
| P4 | Move a store with current and previous drafts successfully, then interrupt another migration. Verify checksums, leases and continued access to the last complete store | R14, R26 |
| P5 | Exclude a directory with a named reference, a pending draft and a fallback, including an alias. Test Keep, Cancel, declining draft disposal and confirmed removal. For unique test content, verify no matching path, filename or text survives in either catalog or the object store after removal. Preserve open edits, unrelated sessions and shared objects. Repeat with a lease held by another process and an interrupted cleanup, then retry | R12, R14, R15, R26, NFR4 |
| P5 · Set-aside original | Choose **Keep Them** when excluding a directory, then partially resume an unnamed window that skips an edited file there. Verify cleanup finds the set-aside original. Confirm removal and check both catalogs and the object store for any remaining draft, path or filename for that file. Open the original directly and retrieve its other tabs | R4, R14, R15, R26, NFR4 |
| P5 · Open dirty tab | Checkpoint an edit and keep the tab open while excluding its directory and confirming removal. Verify the stored draft is gone. Edit again and trigger a checkpoint with a covered tab. Verify neither version of the excluded draft appears in storage and the buffer still contains all edits and is marked modified. Close the tab, cancel the ordinary save prompt, then close the window and verify the prompt again | R2, R7, R12, R15, R17, R26, NFR4 |
| P5 · Per-tab opt-out | Opt out after two checkpoints and during a queued write. Check both generations and unreferenced objects without another edit. Keep a separately saved scratchpad, a second copy of the same file and other windows intact. Re-enable and recover the latest live text | R2, R12, R14, R15, NFR4 |

### 10.6 Agreed directions from the December 17 review

| Question | Maintainer decision | Design |
|---|---|---|
| Q1 | Include local boot-mounted data disks, including NTFS and FAT. Exclusions win | D9, §7.6.1 |
| Q2 | Named layouts omit edits to sourced files. With recovery on, the same commit protects all covered pending edits. See Q6 and Q7 for exceptions | D2, D12, §7.3.1, §7.6, §7.8 |
| Q3 | The logout warning may remain if it cannot safely be removed, is documented and the last checkpoint is recovered | R17, §7.5.2 |
| Q4 | Announce related waiting work once in the first window. The interval is 72 hours | D4, §7.5.3 |
| Q5 | Give protected and offline recovery a separate plan, gated by acceptance of local recovery | D10, §7.11 |
| Q6 · PR #2 comment 8 | Keep references only for USB, network, vault and oversize files. Explicit exclusions omit even paths and filenames. Warn users to exclude sensitive locations before saving plaintext layouts | D2, D9, §§7.2.2, 7.3.1, 7.9, S2 |
| Q7 · PR #2 comment 9 | Save Files and Session works with recovery off. Disable Save Session Only while recovery is off and sourced edits remain, offering to enable it. With recovery on, allow uncovered edits after naming each file and warning about loss on close. Commit all covered work together | R22, §7.3.1, N3 |

The earlier decisions on independent windows, keeping changes after successful quit, explicit replacement, external merge preparation, private storage, missing-source identity, ordered save history and secondary sorting remain in force. The maintainer’s follow-up decisions appear below.

### 10.7 Maintainer decisions and trial defaults

| Question | Decision |
|---|---|
| What should happen when a new exclusion matches existing records? | Offer Keep Them, Remove Recovery Files and Cancel. Keep retroactive cleanup self-contained. Confirm draft disposal separately and report skipped live records (§7.9.1, P5) |
| How large should a recoverable document be? | Start with a configurable 10 MiB per document, checking raw source and UTF-8 buffer size. Trial the threshold with eCryptfs timing and larger logs. Binary files remain outside scope |
| How should older trial drafts migrate? | Defer conversion until needed. The trial used disposable edits. Preserve older stores and use a fresh destination for version 2 (§7.10.1, N5) |
| How should a live owner in another Xed process be handled if focus cannot be transferred? | Attempt activation through supported desktop APIs. Otherwise identify the owner in the manager and leave its lease intact |
| How should Append affect the current name? | Treat Append as a copy into the destination. Preserve the destination’s working association and the source lease. Keep differing drafts separate (§7.8.4, M5) |
| Is 24 hours appropriate for normal close notices? | Raised to 72 hours in the review of PR 36, so that work left on Friday is still announced after a Monday session. Adjust from observed false notices or missed related windows |
| What can Cinnamon guarantee at termination? | Record the warning and last recovered revision for every tested path. Keep the warning if necessary. Document any time limits and remaining loss window before acceptance |

## 11. Future work

Prioritize integrated comparisons and support for local boot mounts defined only in systemd when functional or privacy needs warrant them. Verify mount identity and exclusions before extending coverage beyond the fstab policy.

- Search saved sessions by session name or by the name of a file in the session.
- Show a draft beside its editing base in the manager’s preview (§7.8.7), with the base on the left. First list the pairs of rows a user can select and what each side should show. Today the file rows of a named layout have no text to compare.
- Consider optional groups of named sessions. For example, a “Documentation” group could contain the “Manual” and “Release notes” sessions. Grouping would have no effect on directories, mounts, recovery coverage or exclusions.
- Open individual files from the manager’s file lists.
- Present chronological named saves and optional historical revisions.
- Allow users to configure an external merge application.
- Follow the separate [protected and offline recovery plan](protectedRecoveryPlan.md) after daily-use acceptance.

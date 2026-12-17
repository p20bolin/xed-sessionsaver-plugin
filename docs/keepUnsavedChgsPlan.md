# Keep Unsaved Changes — Session Management and Recovery for Xed

**Status** — Revised 2026-12-17. The Phase 1 build is installed for the maintainer's account. Daily-use acceptance is pending. Phase 2 remains gated on that trial.

See the [user guide, test report and rollback steps](recovery.md). The implementation uses a catalog-wide event sequence keyed by window ID, with automatic records linked by the same ID. It stores timestamps as integer microseconds and stages GLib atomic replacements beside each destination.

**Document:** `~/Projects/xed_test/xed-sessionsaver-plugin/docs/keepUnsavedChgsPlan.md`

**Target:** Linux Mint Cinnamon, Xed 3.4.3, with compatibility with newer Xed releases where practical.

**Implementation:** A combined, locally maintained Vala plugin derived from SessionSaver and Restore Tabs.

The goal is to make Xed suitable for everyday editing, persistent scratchpads and lightweight project sessions, with recovery behavior comparable to Notepad++ and session management inspired by Tab Session Manager.

Phase 1 covers ordinary local documents and untitled buffers. Phase 2 adds encrypted recovery, protected mounts, remote documents and offline editing after Phase 1 passes acceptance testing.

**Revision 2026-12-17**

- Preserve missing-source status throughout recovery and handle subsequent source reappearance (§7.4, §7.6).
- Record the association and chronological history of named saves for each window (§7.2, §7.8).
- Support session grouping, filtering and secondary sorting (§7.8).

## Table of Contents

1. Problem
2. Use cases
3. Scope
4. Requirements
5. Non-functional requirements
6. Decisions
7. Design
8. Risks
9. Phases and tasks
10. Test plan and maintainer review
11. Future work

## Terms

| Term | Meaning |
|---|---|
| Base | Document contents as originally loaded or successfully saved |
| Draft | Unsaved contents of the editing buffer |
| Current | Contents currently available at the underlying source |
| Named session | An explicitly saved snapshot of a window |
| Automatic recovery set | The latest committed working state of a window |
| Window identity | A persistent UUID representing a logical working window across restarts |
| Missing source | A previously associated document whose original location no longer resolves |
| Detached draft | A recovered editable buffer retaining an association with an unavailable or conflicting source |
| Untitled draft | A document that has never had an associated source |
| Protected source | A location requiring encrypted recovery storage when tracking is enabled |

## 1. Problem

Xed requires users to save or discard modified documents before closing. Untitled documents have no persistent backing file. Unexpected termination can lose work.

The two existing plugins address portions of this problem.

| Capability | SessionSaver | Restore Tabs | Combined plugin |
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
| Encrypted offline recovery | — | — | Phase 2 |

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

## 2. Use cases

**U1 — Persistent scratchpad.** Create an untitled document, type notes, quit Xed, and resume editing the next day without inventing a filename.

**U2 — Interrupted work.** Edit several existing files, restart the computer and recover the unsaved edits without writing them to their originals.

**U3 — Named projects.** Save a collection of source files, reference documents and scratchpads under a recognizable name. Reopen that collection later.

**U4 — Multiple windows.** Keep unrelated work in separate windows. Closing a temporary window preserves the recovery set belonging to a larger working window.

**U5 — Unexpected termination.** Recover recently checkpointed work after an application crash, desktop failure or power interruption.

**U6 — External changes.** Resume editing after a Git operation, package upgrade, synchronization service or another editor has changed the underlying file.

**U7 — Ordinary file opening.** Double-click a file in Nemo and quickly open the requested document.

**U8 — Disconnected storage.** Reboot with a Cryptomator vault locked or a network drive unavailable. Retain session entries and continue working from encrypted cached copies. Phase 2.

**U9 — Reconnection.** Reconnect an unavailable source after editing its offline copy. Detect changes made independently at either end. Phase 2.

**U10 — Missing original.** Recover a modified file whose original has disappeared. Continue editing, recognize its missing-source status, and handle the original reappearing before the next save.

**U11 — Identifying a working session.** Determine which named session was most recently saved from the current window, even after several subsequent automatic checkpoints.

**U12 — Finding a session.** Locate sessions associated with the current window, recently saved named projects, unresolved recovery items or sessions containing large numbers of tabs.

## 3. Scope

### Phase 1 — Local recovery

- Combined SessionSaver and Restore Tabs functionality.
- Existing local files and untitled documents.
- Named sessions and persistent window associations.
- Independent automatic per-window recovery.
- Periodic checkpoints and crash recovery.
- External modification and missing-source detection.
- External three-way merge preparation.
- Session grouping, filtering and sorting.
- Configurable recovery storage and exclusions.
- Compatibility with existing saved session lists.
- Installation and testing on the maintainer's Mint system.

### Phase 2 — Protected and remote recovery

- Password-protected encrypted recovery storage.
- Optional desktop keyring integration.
- Explicitly enabled protected mount and remote source tracking.
- Encrypted offline copies of clean and modified documents.
- Preservation of unavailable session entries.
- Reconnection and conflict resolution.

### Deferred

- Integrated graphical merge editor.
- Cloud synchronization between Xed installations.
- Collaborative editing.
- Unlimited document revision history.
- Binary document recovery.
- Changes to the installed Xed executable.

## 4. Requirements

| ID | Requirement |
|---|---|
| R1 | Restore existing, modified and untitled text documents. |
| R2 | Preserve unsaved work without automatically writing it to the original file. |
| R3 | Support explicit named session snapshots. |
| R4 | Maintain an independent automatic recovery set for each window. |
| R5 | Resume the newest eligible window on a plain Xed launch. |
| R6 | Preserve normal behavior when opening explicitly requested files. |
| R7 | Checkpoint work periodically and on orderly window exit. |
| R8 | Detect external changes relative to the original editing base. |
| R9 | Require an explicit user decision before replacing independently modified content. |
| R10 | Preserve drafts when sources disappear, become inaccessible or change permissions. |
| R11 | Preserve tab order, active tab, cursor position and document encoding information. |
| R12 | Provide configurable storage, exclusions and recovery preferences. |
| R13 | Preserve existing URI-only session data through migration. |
| R14 | Retain usable recovery data through failed or interrupted writes. |
| R15 | Provide explicit deletion and recovery management operations. |
| R16 | Support encrypted recovery and offline protected documents in Phase 2. |

**R17 — Closing and discarding.**

| User action | Expected behavior |
|---|---|
| Ctrl+S | Normal explicit save, subject to source checks |
| Save As | Save under the selected filename |
| Ctrl+W | Normal Xed confirmation for unsaved changes |
| Close All | Normal Xed confirmation |
| Ctrl+Q | Checkpoint the affected window and quit |
| Window close button | Checkpoint the affected window and close |
| Cancel | Preserve the open document and its recovery state |
| Unexpected termination | Recover the most recent completed checkpoint |

An explicit decision to discard a document removes its automatic recovery entry. Independently saved named sessions remain available.

**R18 — Missing-source identity.** Persist and visibly indicate when a recovered document previously had a source that is now unavailable. Preserve its original location, base contents and source identity through subsequent checkpoints.

**R19 — Source reappearance.** Detect a previously missing source returning, including before a save or replacement operation. Evaluate the recovered draft against the source using the same conflict rules as an ordinary modified document.

**R20 — Named save association.** Record each successful named session save against its originating window identity. Display the most recent named save associated with the current window independently of automatic recovery activity.

**R21 — Session organization.** Support grouping and sorting by session type, error status and association with the current window, with secondary sorting by timestamp, name and tab count.

## 5. Non-functional requirements

**NFR1 — Lightweight operation.** Avoid continuously running helper processes, full-directory scans during startup and repeated copying of unchanged documents.

**NFR2 — Responsiveness.** Perform hashing, storage I/O and encryption outside the GTK main loop. Capture GTK buffer contents and update widgets on the main thread.

**NFR3 — Durability.** A failed checkpoint must leave the previous completed checkpoint recoverable.

**NFR4 — Privacy.** Use owner-only storage. Exclude sensitive sources unless their recovery policy permits them. Keep document contents out of logs.

**NFR5 — Predictability.** Recovery must never silently overwrite an original file.

**NFR6 — Maintainability.** Continue using Vala, GTK3, GLib, libpeas and Meson. Keep recovery logic independently testable.

**NFR7 — Compatibility.** Establish Xed 3.4.3 as the minimum tested baseline. Check compatibility with the newer Xed checkout already present in the project.

**NFR8 — Failure visibility.** Clearly indicate when recovery has failed, been suspended, excluded a document or encountered a missing source.

**NFR9 — Stable identity.** Session names, filenames, display order and timestamps must be independently changeable without breaking document or window associations.

Initial performance targets for small local documents are less than 50 ms additional median warm startup time and less than 10 MiB additional idle proportional memory. Measure larger workloads separately.

## 6. Decisions

### D1 — One combined plugin

Develop the combined plugin in the existing `xed-sessionsaver-plugin` repository on a local development branch.

Use the Restore Tabs repository as a source of compatible functionality and retain its attribution.

Working name: **SessionSaver & Recovery**.

One application-level coordinator will own session storage, document tracking, recovery and preferences. Window-level extensions will manage GUI operations and report changes to the coordinator.

### D2 — Separate named sessions and automatic recovery

Named sessions capture an explicit point in time.

Automatic recovery maintains the latest committed state of each working window.

Editing a document after saving a named session updates automatic recovery. The named snapshot changes only when the user explicitly replaces it.

### D3 — One automatic recovery set per window

Assign each window a persistent recovery UUID. Reopening a recovered window resumes ownership of that recovery set.

Display timestamped entries with descriptive previews.

```text
Automatic recovery

Dec 16, 3:42 PM   xed-window.c, session.vala + 6
                   8 tabs · 3 unsaved
                   Last named save: Xed Development

Dec 16, 2:19 PM   shopping.txt, Untitled 2
                   2 tabs · 1 unsaved

Dec 15, 9:31 PM   notes.txt
                   1 tab
```

Retain the most recent checkpoint for each window, with the preceding committed generation available internally for corruption recovery.

Keep named sessions indefinitely until explicitly removed. Retain unresolved automatic drafts until saved or explicitly discarded. Initially retain up to 20 closed, clean recovery sets, newest first.

### D4 — Restore only on an ordinary blank launch

Automatically recover the newest eligible, nonempty window when Xed starts without an explicit document request.

Preserve ordinary handling of files supplied through Nemo or the command line, Ctrl+N, additional windows, explicit new-document requests, standard input and `--wait` invocations.

Offer all other saved windows through the session manager.

### D5 — Full base and draft snapshots

Use full text snapshots for modified documents.

A digest establishes whether content changed. A complete base also enables an external three-way merge.

Preserve the original loaded content before editing and promote it into durable recovery storage when the document becomes dirty.

Record SHA-256 content fingerprints, original URI and file identity, modification time, size, encoding, byte order mark, newline convention, base content and draft content.

Reuse immutable snapshots when their contents are identical.

### D6 — Automatic checkpoints

| Setting | Default |
|---|---|
| Automatic recovery | Enabled |
| Checkpoint after editing stops | 5 seconds |
| Maximum interval during continuous editing | 30 seconds |
| Final checkpoint on quit | Required |
| Resume latest window | Enabled |
| Preserve cursor and active tab | Enabled |
| Protected mount tracking | Disabled |
| Remote source tracking | Disabled |
| Keyring integration | Disabled |

Checkpoint timing will be configurable.

Explicit session saves and orderly exits require a successfully committed snapshot of the current buffer revision.

### D7 — Durable private storage

Default recovery root:

```text
$XDG_STATE_HOME/xed/session-recovery/
```

Normally:

```text
~/.local/state/xed/session-recovery/
```

The user may select another suitable directory through plugin preferences.

Recovery data lives in persistent state storage because it must survive reboots and cache cleanup.

### D8 — Conflict resolution before saving

When the original file has independently changed, present a decision similar to a package manager's configuration-file conflict.

The default action preserves both versions.

Restoring recovered text creates an editable, modified document. Writing it over the original requires a separate explicit save.

### D9 — Protected storage is opt-in

Phase 1 supports ordinary local files, including the maintainer's login-mounted home filesystem, and untitled buffers.

Treat separately mounted vaults, FUSE-backed document locations, network filesystems, remote URIs and user-designated sensitive directories conservatively.

Phase 2 adds distinct preferences for protected mounts and remote sources. Enabling either requires encryption of the complete recovery store.

### D10 — Preserve offline working context

Phase 2 caches clean protected documents as well as modified drafts, allowing continued work without reconnecting to the source.

The offline copy becomes the editing base if the document is subsequently modified.

### D11 — Separate document origin from source availability

A document's historical origin and the current availability of its source are independent properties.

An existing file whose original disappears retains its identity as a previously sourced document, even when GTK requires its recovered buffer to operate as an untitled document internally.

Keep the original association until a successful Save As, an explicit reassociation or an explicit discard resolves it.

### D12 — Record named saves as events

Each successful named save produces a chronological association between the named session and the originating window.

The latest named save is determined from these events. Automatic checkpoints, session renames and opening an existing named session do not constitute named saves.

Preserve the event sequence so a future interface can display the order of named saves without requiring a storage migration.

### D13 — Session classifications may overlap

A named session can simultaneously belong to the current window and contain an unresolved document.

Represent the underlying session type, current-window association and recovery status independently.

The manager will provide grouped views and filters without duplicating the underlying session records.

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
    |       +-- Storage and encryption provider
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

A representative recovered document whose original is missing:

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
  "source_mtime_us": 1797460000000000,
  "source_size": 4280,
  "encoding": "UTF-8",
  "newline": "LF",
  "cursor_offset": 312,
  "selection_bound": 312
}
```

Document origin values:

| Origin | Meaning |
|---|---|
| `untitled` | Never associated with a source |
| `local` | Ordinary local file |
| `protected` | Registered protected filesystem |
| `remote` | Registered remote document |

Source status values:

| Status | Meaning |
|---|---|
| `none` | No original source exists |
| `available` | Source is accessible |
| `missing` | Previously associated source cannot be found |
| `unavailable` | Source storage or connection is unavailable |
| `unreadable` | Source exists but cannot be read |
| `conflict` | Source and recovered draft require resolution |
| `unknown` | Source identity or current state requires verification |

A missing source retains its original metadata and base snapshot. Subsequent draft checkpoints update the draft independently.

#### 7.2.2 Session records

Each session records:

- Session UUID.
- Type, either named or automatic.
- Optional user-assigned name.
- Originating window UUID.
- Creation and last successful save timestamps.
- Ordered document records.
- Active document ID.
- Recovery and error status.
- Storage generation.

Derive tab counts, unsaved counts and unresolved counts from document records.

#### 7.2.3 Window and named-save associations

Maintain a persistent logical window record.

```json
{
  "window_id": "window-uuid",
  "automatic_session_id": "auto-session-uuid",
  "named_save_history": [
    {
      "session_id": "named-session-a",
      "saved_at": "2026-12-16T14:30:00Z",
      "sequence": 41
    },
    {
      "session_id": "named-session-b",
      "saved_at": "2026-12-16T16:15:00Z",
      "sequence": 47
    }
  ]
}
```

The latest successful named save in this example is session B, regardless of when the automatic recovery set was last updated.

Use a catalog-wide monotonic sequence to preserve save order when timestamps coincide or the system clock changes.

The history records associations. Previous contents of overwritten named snapshots need not be retained.

Renaming a session preserves its UUID and associations. Removing a session removes its associations from the active catalog, allowing the preceding surviving named save to become the most recent.

Opening a named session in a new window records the session it was opened from separately from subsequent named-save events.

Version the storage format independently of the plugin version.

### 7.3 Durable writes and concurrency

1. Capture the relevant document revisions.
2. Write new immutable objects into staging.
3. Flush completed content and validate its integrity.
4. Acquire the catalog writer lock.
5. Reload the latest catalog and apply only the affected changes.
6. Update session records and named-save associations together.
7. Publish the new catalog using atomic replacement and directory synchronization.
8. Release the lock.
9. Remove unreferenced objects after confirming that neither valid catalog generation requires them.

Use revision checks to prevent stale asynchronous checkpoints from replacing newer ones.

Use process-level recovery leases to distinguish running windows from abandoned sessions. Separate Xed processes must never concurrently claim the same recovery set.

When two windows attempt to update the same named session, detect a conflicting catalog generation and offer to save under another name or confirm replacement.

A failed named save must never advance the window's latest named-save association.

### 7.4 Document identity and tracking

Track document identity independently of its filename and tab position.

Observe successful document loading and saving, buffer changes, location changes, tab additions and removals, tab reordering and window destruction.

| Event | Recovery action |
|---|---|
| Document loaded | Establish original base and fingerprint |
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

#### 7.4.1 Detecting source reappearance

Use GIO filesystem monitoring where available, including monitoring the containing directory when the original file has disappeared.

Recheck source availability:

- When restoring a session.
- When the relevant window regains focus.
- When the user selects Retry.
- Before saving or replacing the associated source.
- When a relevant filesystem or mount event occurs.

Monitoring provides early notification. The final save-time verification remains authoritative.

Avoid continuous polling of unavailable remote locations.

#### 7.4.2 Visible missing-source indication

A recovered document should be readily distinguishable from an ordinary untitled draft.

Example tab labels:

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

The session manager displays the same status.

### 7.5 Startup and window lifecycle

Xed 3.4.3 creates and shows a window before processing requested documents. The existing Restore Tabs plugin incorrectly assumes a later untitled tab is disposable.

Observe application launch intent and defer restoration until the initial document-opening sequence settles.

Reuse only a positively identified, untouched startup document. Never install a general handler that closes the next untitled tab.

Normal window closing and the `FileQuit` action follow separate paths in Xed. Both require explicit integration.

Prototype and verify interception of both paths on Xed 3.4.3 before implementing the remaining lifecycle functionality.

The quit sequence will:

1. Check whether any affected document is loading, saving or otherwise unsafe to close.
2. Prevent concurrent edits during final recovery persistence.
3. Capture and durably commit the latest document revisions.
4. Verify that the committed revisions still match the window.
5. Complete the close without writing original documents or displaying redundant save prompts.

If the checkpoint fails, keep the window open and offer Retry, Save Normally or Cancel.

Documents excluded from recovery retain Xed's normal save confirmation.

If plugin-only integration cannot safely control a particular exit path, preserve Xed's native confirmation on that path and document the limitation for maintainer review.

### 7.6 Restore decision table

| Stored state | Current source | Action |
|---|---|---|
| Untitled draft | No original | Restore as a modified untitled document |
| Clean local file | Available | Load current disk version |
| Clean local file | Missing | Preserve missing-source entry and offer Retry or Locate |
| Modified file | Matches base | Restore draft as modified |
| Modified file | Matches draft | Open current file as clean |
| Modified file | Differs from base and draft | Present conflict dialog |
| Modified file | Missing | Restore detached draft, retain original location and base, and display **Source missing** |
| Modified file | Unreadable | Restore detached draft with access warning and offer Retry or Save As |
| Previously missing source | Returns unchanged from base | Offer to reattach the modified draft |
| Previously missing source | Returns matching draft | Offer to reattach as clean |
| Previously missing source | Returns independently modified | Present conflict dialog |
| Previously missing source | Returns with uncertain identity | Require confirmation before reassociation |
| Any draft | Recovery object damaged | Try the previous valid generation and report damage |
| Existing dirty tab | Same source requested | Preserve both working versions and request a decision |

Use content fingerprints for authoritative comparisons. File timestamps and sizes assist with diagnostics and change detection.

#### 7.6.1 Missing-source save behavior

When the user requests Save on a detached document, recheck the original location before proceeding.

If the original is still missing, offer:

- **Recreate Original…** with explicit confirmation when the parent filesystem is verified.
- **Save As…**
- **Cancel**

If the original has returned, follow the applicable comparison and conflict rules.

When the source is unavailable because an expected filesystem is unmounted, disable recreation at that location until the intended filesystem is verified.

A successful Save As establishes a new association. A canceled or failed save retains the original missing-source information and recovery objects.

### 7.7 Conflict dialog

Example:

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

**Recover My Changes** restores the draft into an editable document and retains the conflicting disk version until the user has resolved the conflict.

**Prepare Merge** produces three private, clearly named files.

```text
example.conf.base
example.conf.recovered
example.conf.current
```

Open the containing directory in Nemo. The user can perform the merge using an external application of their choice.

**Decide Later** preserves the unresolved recovery entry and allows other documents to reopen.

When a complete base is unavailable, offer the remaining versions and explain which one is missing.

Immediately before replacing an original, verify that its contents still match the version considered during conflict resolution. Repeat the decision if another modification has occurred.

### 7.8 Session manager

Retain the existing Tools menu integration and provide:

- **Save Session As…**
- **Update Named Session…**
- **Manage Sessions…**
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

If the window was opened from a named session, display that information separately when useful.

```text
Opened from             Xed Development
Last named save         Xed Experiments
Automatic recovery      Today, 3:42 PM
```

A new window with no successful named saves displays `None` for the last named save.

The Update Named Session action defaults to the most recently saved surviving named session for that window. Require confirmation before replacing its stored snapshot.

#### 7.8.2 Grouping and filtering

Provide the following selectable classifications.

| Classification | Contents |
|---|---|
| Named | Explicitly saved named sessions |
| Automatic | Automatic window recovery sets |
| Unresolved / Error | Sessions containing missing, inaccessible, conflicting or damaged documents |
| Current Window | The current automatic recovery set and named sessions associated with this window |
| All | Every available session |

Provide a **Group by Type** option and independent filters for current-window association and unresolved status.

The default grouped view displays each session once, using the following precedence:

1. Unresolved / Error.
2. Current Window.
3. Named.
4. Automatic.

Display the underlying named or automatic type and current-window association even when a session appears under a higher-priority group.

Selecting a classification directly includes every matching record, regardless of its placement in the default grouped view.

#### 7.8.3 Sorting

Support column-based sorting in ascending and descending order.

| Sort field | Default direction |
|---|---|
| Type | Group precedence |
| Session timestamp | Newest first |
| Name | Alphabetical |
| Tab count | Largest first |

When grouping is enabled, apply the selected secondary sort within each group.

When grouping is disabled, apply the selected sort across the complete filtered list.

Use the last successful explicit save timestamp for named sessions and the last successful checkpoint timestamp for automatic sessions.

Use stable session IDs as the final tie-breaker. Remember grouping, filtering and sorting preferences across launches.

#### 7.8.4 Example manager layout

```text
Manage Sessions

Current window
Last named save: Xed Development       Today 2:15 PM
Last recovery:                         Today 3:42 PM

[Group by Type ✓]  [Filter: All ▼]  [Sort: Timestamp ▼]

Session                      Saved          Tabs  Unsaved

▼ Unresolved / Error
  Server Configuration       Today 3:39 PM     6      2
    1 missing source

▼ Current Window
  Automatic recovery         Today 3:42 PM     8      3
  Xed Development            Today 2:15 PM     7      2
  Plugin Experiments         Yesterday         5      1

▼ Named
  Time Limits Manager        Dec 14           12      0
  Packaging                  Dec 12            9      2

▼ Automatic
  notes.txt + 2              Yesterday         3      1
  shopping.txt               Dec 14            1      0

[Open] [Open in New Window] [Append] [Rename] [Delete]
```

Allow opening a session in a new window, appending it to the current window, renaming it, preserving an automatic session as a named snapshot and deleting it explicitly.

Opening a session preserves unrelated work already open in Xed.

#### 7.8.5 Future named-save history

Retain sufficient information to subsequently display a chronological list of named saves associated with a logical window.

```text
Today       2:15 PM   Xed Development
Yesterday   4:20 PM   Plugin Experiments
Dec 14      9:42 AM   Xed Development
```

Phase 1 requires the association data and latest-save display. The expanded history interface is deferred.

### 7.9 Preferences and privacy

Provide settings for:

- Automatic recovery and restoration.
- Recovery storage directory.
- Checkpoint timing.
- Clean-session retention.
- Excluded directories.
- Per-document recovery exclusion.
- Session manager grouping, filtering and sorting.
- Storage usage and cleanup.
- Protected mount tracking and remote tracking in Phase 2.
- Encryption and keyring preferences in Phase 2.

Create storage directories with mode `0700` and files with mode `0600`.

Validate ownership and prevent unsafe symlink traversal when creating or replacing recovery files.

Moving the storage location requires a verified migration. Retain the previous working store until the destination is complete.

Keep recovery object paths out of GTK Recent Files.

### 7.10 Compatibility and migration

Import existing SessionSaver named session lists and Restore Tabs URI lists into the new storage format.

Treat their contents as clean source references because neither legacy format contains draft text.

Ignore empty URI entries. Preserve valid unavailable entries.

Legacy sessions without known window associations remain unassociated until the user saves them from a working window.

Make migration repeatable without creating duplicate sessions. Retain the original settings to support rollback.

Guard against simultaneous activation of the combined plugin and the original Restore Tabs plugin.

### 7.11 Phase 2 — Encrypted recovery

Encrypt the entire plugin-managed recovery store when protected or remote tracking is enabled, including filenames, URIs, session names, window associations, save histories, document contents and base snapshots.

Use established cryptographic library interfaces:

- libsodium Argon2id password derivation.
- A randomly generated recovery master key wrapped by the password-derived key.
- Authenticated encryption using libsodium's XChaCha20-Poly1305 secretstream interface.
- Optional libsecret integration for the desktop keyring.

Store the format version, derivation parameters, random salt and wrapped key in the minimal unencrypted store header.

Use unique encryption state for each content object and authenticate catalog metadata. Reject incomplete, corrupted or incorrectly authenticated records.

Password changes rewrap the master key. Keyring integration is an explicit preference.

A locked recovery store must never silently fall back to plaintext storage. A forgotten password without an available keyring copy makes the encrypted recovery data inaccessible.

Encryption migration must verify the encrypted destination before retiring earlier plaintext recovery records and explain the limits of secure deletion on the underlying filesystem.

[libsodium password hashing](https://doc.libsodium.org/password_hashing/default_phf) · [Authenticated file encryption](https://doc.libsodium.org/secret-key_cryptography/secretstream) · [libsecret](https://gnome.pages.gitlab.gnome.org/libsecret/)

### 7.12 Phase 2 — Protected mounts and remote sources

Cryptomator can expose unlocked files through FUSE or WebDAV, so a local-looking pathname alone is insufficient to classify a document. [Cryptomator volume types](https://docs.cryptomator.org/desktop/volume-type/)

Associate protected sources with a configured source identity, mount root and relative document path.

Maintain separate opt-in settings for protected mounts and remote connections.

Cache the complete last-known clean content of each opted-in document. When edited, retain that clean original as the merge base and checkpoint the draft independently.

When a protected source disappears:

1. Preserve its session record and source identity.
2. Mark the source unavailable.
3. Reopen the encrypted cached copy after recovery-store unlock.
4. Allow continued offline editing.
5. Keep the document detached from the unavailable destination.
6. Offer Retry Connection, Locate Source or Save As.

An unavailable mount must never cause Xed to create a replacement file in the underlying empty mount directory.

When the source returns, verify its identity and compare the base, draft and current versions using the same conflict rules as local documents.

| Offline state | Reconnected source | Result |
|---|---|---|
| Clean | Unchanged | Reattach |
| Clean | Changed | Refresh from source |
| Modified | Unchanged | Reattach as modified |
| Modified | Matches draft | Reattach as clean |
| Modified | Changed independently | Present conflict dialog |
| Any | Identity uncertain | Require explicit confirmation |
| Any | Still unavailable | Retain offline state |

Avoid storing connection passwords or authentication tokens in document URIs.

For protected documents, external merge preparation requires explicit consent to create decrypted temporary files. Offer a private destination, explain the exposure and provide cleanup.

## 8. Risks

| Risk | Mitigation |
|---|---|
| Failed recovery write followed by exit | Require successful final checkpoint before automatic close |
| Crash during catalog replacement | Atomic publication and previous valid generation |
| Concurrent window updates | Shared coordinator, record-level updates and writer locking |
| Stale asynchronous writes | Document revision checks |
| External file modification | Preserve original base and compare content before replacement |
| Missing source mistaken for untitled document | Persist origin and source availability independently |
| Original reappears before save | Recheck source immediately before replacement |
| Mount point reused by another filesystem | Verify source identity before reassociation |
| Incorrect latest named session | Transactional save-event recording and stable session UUIDs |
| Duplicate or misleading session listings | Independent classification properties and deterministic grouping |
| Xed autosave overwriting recovered conflicts | Suspend automatic source writes for unresolved recovered documents |
| Sensitive plaintext recovery | Conservative source classification, exclusions and Phase 2 encryption |
| Exhausted disk space | Visible failure and no silent draft eviction |
| Excessive memory use | Lazy loading, immutable object reuse and bounded background work |
| Plugin lifecycle incompatibility | Early feasibility tests against installed Xed |
| Forgotten encryption password | Explicit recovery limitations and optional keyring integration |

## 9. Phases and tasks

### Phase 0 — Design and feasibility

- [x] Save this design as `docs/keepUnsavedChgsPlan.md`.
- [x] Maintainer review.
- [x] Create a local development branch.
- [x] Preserve the reviewed upstream revisions.
- [x] Prototype safe Ctrl+Q, window close and application startup handling.
- [x] Verify recovery can operate through plugin interfaces on Xed 3.4.3.
- [x] Establish a repeatable isolated GUI test environment.

**Exit criterion:** All required lifecycle operations have a demonstrated safe implementation path or an explicitly reviewed limitation.

### Phase 1A — Combined plugin and existing defects

- [x] Consolidate the two plugins.
- [x] Implement application-wide session coordination.
- [x] Implement persistent window identities and named-save associations.
- [x] Fix stale session catalogs and concurrent window updates.
- [x] Fix Ctrl+N, startup handling and empty URI restoration.
- [x] Preserve existing file browser preferences.
- [x] Implement legacy session migration.
- [x] Verify named and automatic URI-only session behavior.

### Phase 1B — Recovery storage

- [x] Implement versioned session records and immutable content objects.
- [x] Implement atomic writes, locking, recovery leases and corruption fallback.
- [x] Establish document identity and original base capture.
- [x] Implement untitled and modified document checkpoints.
- [x] Persist original source identity and availability independently.
- [x] Implement configurable recovery location and exclusions.
- [x] Verify storage failures leave documents recoverable.

### Phase 1C — Restoration and conflict resolution

- [x] Implement the restore decision table.
- [x] Restore cursor positions, tab ordering, active tab and encoding information.
- [x] Implement external modification detection and conflict choices.
- [x] Implement missing-source indicators, monitoring and reassociation.
- [x] Handle source reappearance immediately before saving.
- [x] Implement external merge preparation.
- [x] Prevent unwanted source writes during recovery.

### Phase 1D — GUI and daily use

- [x] Implement named and automatic session management.
- [x] Display the current window's most recent named save.
- [x] Implement grouping, filtering and secondary sorting.
- [x] Implement recovery preferences.
- [x] Verify orderly shutdown and unexpected termination.
- [x] Run the storage suite and isolated Xed 3.4.3 GUI tests.
- [ ] Complete maintainer acceptance with ordinary daily work.
- [x] Compare startup time, memory use and editing responsiveness with ordinary Xed.
- [x] Install the tested build locally for the acceptance trial, leaving activation to the maintainer.
- [x] Document installation, recovery, troubleshooting and rollback.

**Phase 1 exit criterion:** All local recovery and data-loss prevention tests pass on Xed 3.4.3. The maintainer has exercised the plugin with ordinary daily work before beginning Phase 2.

### Phase 2A — Encrypted storage

- [ ] Implement the encryption provider and password setup.
- [ ] Implement authenticated store migration.
- [ ] Implement optional keyring integration.
- [ ] Implement password changes and locked-store handling.
- [ ] Test interrupted migrations, incorrect passwords and corrupted encrypted objects.
- [ ] Verify protected content and session metadata never enter plaintext recovery storage.

### Phase 2B — Offline documents

- [ ] Implement protected source registration and mount identification.
- [ ] Implement remote source preferences.
- [ ] Cache clean documents and modified drafts.
- [ ] Implement offline editing and reconnection.
- [ ] Implement protected-document conflict and merge workflows.
- [ ] Validate using a disposable Cryptomator vault and controlled remote storage.

### Phase 2C — Acceptance and rollout

- [ ] Test reboot with a locked vault.
- [ ] Test unavailable network sources.
- [ ] Test changes made independently while disconnected.
- [ ] Test mount-point reuse and incorrect source identity.
- [ ] Test keyring availability and password fallback.
- [ ] Repeat performance and failure-recovery testing.
- [ ] Document security properties and recovery limitations.

## 10. Test plan and maintainer review

### 10.1 Recovery and data integrity

| Test | Expected result |
|---|---|
| Save and restore two untitled documents | Exact contents and document identities preserved |
| Close with unsaved local edits | Original disk file unchanged |
| Reopen modified document | Recovered text present and marked modified |
| Modify original externally before checkpoint | Original editing base retained |
| Modify original externally after checkpoint | Conflict dialog appears |
| Modify file without changing size or timestamp | Content comparison detects change |
| Kill Xed during editing | Latest committed checkpoint restored |
| Interrupt a checkpoint | Previous committed generation usable |
| Fill recovery filesystem | Visible failure and no silent loss |
| Cancel a close | Working state preserved |
| Disable and re-enable plugin | No duplicate handlers or lost sessions |
| Recover Unicode and unusual filenames | Exact document contents and valid references |
| Restore CRLF or non-UTF-8 document | Original encoding and newline behavior preserved |
| Prepare external merge | Correct base, recovered and current contents |

### 10.2 Missing sources

| Test | Expected result |
|---|---|
| Delete original after saving session | Detached draft and visible missing-source indicator |
| Restart repeatedly while original is missing | Original identity and base persist |
| Edit recovered draft before original returns | New edits checkpointed against preserved base |
| Restore original with unchanged content | Offer safe reassociation |
| Restore original with independently changed content | Conflict dialog appears |
| Restore original immediately before Ctrl+S | Save-time verification detects reappearance |
| Cancel Save As | Missing-source state retained |
| Successfully Save As | New source association established |
| Same pathname becomes a different filesystem | Identity verification prevents accidental replacement |
| Restore ordinary untitled draft | No missing-source warning |

### 10.3 Windows and named sessions

| Test | Expected result |
|---|---|
| Save named sessions from two different windows | Both survive restart |
| Close windows in reverse order | Independent recovery sets remain available |
| Save A, then B, then A from one window | A is the most recent named save and chronological events are retained |
| Automatic checkpoint after named save | Latest named save remains identifiable |
| Rename latest named session | Association follows the session UUID |
| Delete latest named session | Previous surviving association becomes visible |
| Open a named session without saving | Opened-from information is distinct from named-save history |
| Fail a named save | Latest successful association remains correct |
| Restore an automatic window | Window identity and named-save associations return |
| Open a file and immediately press Ctrl+N | New document remains active |
| Ctrl+Q, Alt+F4 and window close | Consistent recovery |

### 10.4 Session manager

- Verify grouping by named, automatic, unresolved/error and current-window classifications.
- Verify an associated named session containing a missing source remains discoverable through all applicable filters.
- Verify timestamp, name and tab-count sorting in both directions.
- Verify stable ordering for equal sort values.
- Verify grouping and sorting preferences survive restart.
- Verify selection remains associated with the correct session UUID after a catalog refresh.
- Verify updating a named session from another window refreshes the manager safely.

### 10.5 Phase 2

- Locked Cryptomator vault on reboot.
- Offline editing of previously clean documents.
- Offline editing of previously modified documents.
- Reconnection after independent changes.
- Unavailable network and expired authentication.
- Incorrect password and unavailable keyring.
- Corrupted or truncated encrypted recovery objects.
- Interrupted plaintext-to-encrypted migration.
- Protected merge export and cleanup.

### 10.6 Decisions already agreed

- **O1.** One combined plugin.
- **O2.** Explicit named snapshots, automatic exit recovery and crash checkpoints.
- **O3.** Keep and quit after successful recovery persistence.
- **O4.** Independent window recovery sets.
- **O5.** Resume the newest eligible set on blank launch.
- **O6.** Prepare files for external three-way merging.
- **O7.** Private local recovery storage with configurable location.
- **O8.** Protected mount and remote support in Phase 2.
- **O9.** Encrypt the entire recovery store when protected tracking is enabled.
- **O10.** Cache clean protected files for offline use as well as modified drafts.
- **O11.** Preserve missing-source identity and display its status throughout recovery.
- **O12.** Retain chronological window-to-named-session save associations and display the latest.
- **O13.** Support type grouping and secondary sorting in the session manager.

### 10.7 Proposed defaults for review

| Decision | Recommendation |
|---|---|
| Recovery directory | `~/.local/state/xed/session-recovery/` |
| Idle checkpoint delay | 5 seconds |
| Continuous editing checkpoint interval | 30 seconds |
| Closed clean window retention | 20 |
| Unsaved draft retention | Until resolved or explicitly discarded |
| Conflict default | Decide Later |
| Named session updates | Explicit |
| Default session grouping | Unresolved, Current Window, Named, Automatic |
| Default secondary sorting | Most recent timestamp first |
| Automatic keyring unlock | Opt-in |
| External merge application | User selected outside Xed |
| Initial release target | Xed 3.4.3 on the maintainer's Mint system |

## 11. Future work

Potential follow-on enhancements after the two planned phases:

- Graphical presentation of chronological named-save history.
- Multiple historical checkpoints per window.
- Per-document revision browsing.
- Integrated visual comparisons.
- Configurable external merge-tool invocation.
- Encrypted session export and import.
- User-defined workspace groups and session search.
- Optional recovery integration upstream in Linux Mint Xed.

The first release should demonstrate reliable recovery of ordinary everyday editing sessions while preserving Xed's lightweight character.

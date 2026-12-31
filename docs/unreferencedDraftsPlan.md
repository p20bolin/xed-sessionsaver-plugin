<!-- SPDX-FileCopyrightText: 2026 Peter Bolin -->
<!-- SPDX-License-Identifier: GPL-3.0-only -->

# Inspecting unreferenced drafts

**Design only · [Enhancement #59](https://github.com/p20bolin/xed-sessionsaver-plugin/issues/59).** Implementation is deferred until someone requests it. No inspector, command or new recovery setting ships with this plan. The proposed interface is a starting point for an independent tool. It is not a supported plugin API.

## 1. When inspection might help

A writer saves a new paragraph to an immutable file and Xed stops before the catalog update. On the next launch the last committed draft opens without the paragraph. A copy of the new text may still be in the recovery folder.

An unreferenced file could equally be an old editing base, discarded scratchpad, duplicate or damaged write. No surviving catalog entry tells us its role, original path, owner window or edit time. Call it a **candidate**. Never promise it is newer or complete.

| Use case | Successful outcome |
| --- | --- |
| I-U1 · A writer remembers a sentence missing after a crash | Recognize it in a bounded preview and explicitly save a separate copy |
| I-U2 · An owner has an encrypted backup | Inspect eligible candidates after unlocking that copy, leaving the working store and keyring alone |
| I-U3 · A developer wants a different interface | Build a local viewer against the same scanning, policy and export rules without loading Xed |

Try ordinary recovery and [Manage Sessions](recovery.md#managing-layouts-and-automatic-recovery) for committed work. If missing text matters, preserve a private snapshot before further writes or cleanup. A move or [restore of a retired folder](recovery.md#recover-a-retired-folder) copies referenced data and can omit the very files being sought.

## 2. Scope and decisions

| Decision | Reason |
| --- | --- |
| I-D1 · Start with an offline, read-only copy | A stable copy avoids racing live saves and cleanup or holding the writer lock while someone reads. Never discover a profile automatically |
| I-D2 · Keep inspection separate from Manage Sessions | Unknown text cannot safely become a session, a previous draft, a saved layout or a proposed replacement for a source |
| I-D3 · Show metadata first, one preview on request | Dates and sizes can narrow the search without exposing every document or indexing private text |
| I-D4 · Export one new file at a time | Users choose which text leaves recovery and where it goes. Nothing writes back to a source or attaches to a tab |
| I-D5 · Keep version 2 unchanged | No manifest of abandoned edits, new plaintext metadata, retention preference, background indexing or exemption from cleanup |

**Lifetime.** Ordinary publication retires versions that leave both catalogs. [Explicit cleanup](https://github.com/p20bolin/xed-sessionsaver-plugin/issues/56) can delete unused copies immediately across the active folder. The [automatic cleanup proposal](https://github.com/p20bolin/xed-sessionsaver-plugin/issues/58) allows deletion after seven days from file modification, at most once per 24 hours per folder. Neither an edit date nor the moment a file lost its last reference is available. Never display a guaranteed countdown. Inspection must not touch timestamps to prolong retention.

## 3. Privacy and trust boundaries

Follow the [protected recovery threat model](protectedRecoveryPlan.md#2-what-protection-means). Treat the snapshot as sensitive, untrusted input. The owner selects a coherent private copy made while writers were stopped or by an atomic filesystem snapshot. Retain the two catalogs, the complete objects directory and the original header if encrypted. Preserve opaque filenames, permissions and timestamps. Keep the copy separate from every configured recovery folder. A read-only mount is preferable. Copying itself creates another sensitive copy outside plugin cleanup.

- **Exclusions win.** An anonymous object cannot be checked against a directory, URI, symlink or per-tab exclusion. The inspector needs an explicit policy for the selected snapshot. If exclusions could apply or the applicable policy is unknown, withhold text and export. An empty list in another profile proves nothing. Never ask someone to disable exclusions to inspect a copy.
- **Protected content.** Require an encrypted snapshot and explicit permission covering any protected sources in scope. Unlocking alone cannot establish that permission. Never probe a mount or reconnect to establish origin. Limit mixed stores with uncertain scope to aggregate counts and sizes. In version 2, reliable per-candidate filtering by original path is impossible.
- **Secrets.** Prompt only on explicit unlock. Use the existing password and authenticated record reader. Never pass a password in arguments, write it to settings, use an automatic keyring lookup or try plaintext after an unlock failure. An expected encrypted copy without its header stays locked. Reject ambiguous protection state.
- **Disclosure.** Keep content, filenames, object IDs, fingerprints, paths and credentials out of logs, history, crash reports and telemetry. No thumbnails, recent-file entries, clipboard writes, search cache or temporary plaintext previews. Clear previews, cancel work and release key references on lock or close. A visible screen, a compromised account, swap and deliberate exports remain risks. Secure erasure cannot be guaranteed.

The frontend must supply the applicable policy separately. A version 2 store does not carry the user's complete exclusion settings. For example, a dedicated local scratchpad snapshot with known coverage and no exclusions can allow text.

**Even one excluded directory limits the entire version 2 snapshot to aggregate counts and sizes.** In that case the writer in I-U1 cannot preview or export a candidate, even if they believe the missing sentence came from another directory. The same restriction applies when the policy is unknown. Ownership of a private copy does not override exclusions. Never infer consent from a successful decryption or the absence of a path.

## 4. Requirements and user flow

| ID | Acceptance condition |
| --- | --- |
| I-R1 | Opening a copy cannot create locks or directories, repair data, change the active store or renew permissions |
| I-R2 | List only objects proven absent from both valid catalogs, including every retained base and draft |
| I-R3 | Identify candidates by temporary row number, stored byte size and filesystem modification time. Explain that encrypted sizes include overhead |
| I-R4 | Require a deliberate preview action. Show plain text, its verification status and a truncation indicator. Never infer a filename or source encoding |
| I-R5 | Bind export consent to one verified selection and one new destination. A change invalidates the decision |
| I-R6 | Users can cancel at every step. Failure leaves recovery data unchanged and never substitutes blank text for a failed read |

1. **Choose a recovery copy.** Explain that inspection can reveal discarded work. Show the selected copy and protection state. Verify policy and, if necessary, unlock before listing anything.
2. **Review candidates.** Report candidate and skipped counts separately. Start with newest modification time first. Allow sorting by size. Distinguish “No unused files found” from “Cannot verify both catalogs” and “Preview unavailable under the current exclusions”.
3. **Preview selected text.** Leave the pane blank until asked. Show “Original file unknown” and either “Authenticated encrypted copy” or “Unverified plaintext”. An empty valid document has its own status. Changing selection clears the old preview immediately.
4. **Export a copy…** Show the full destination, the selected row and the complete text size. Make clear that the entire candidate will be exported even if the preview is truncated. For an encrypted copy, explicitly confirm that the result will be readable plaintext. Default to Cancel. Leave opening and comparing the export to the user.

## 5. Implementation outline for other interfaces

Keep a small GTK-independent reader. Run disk work off the UI thread and return plain values. A future Xed integration would use `Coordinator.run` and publish only on the main thread. A standalone tool can use its own serial worker. The following operations are illustrative.

| Operation | Contract |
| --- | --- |
| `open(copy, protection, policy)` | Check eligibility and pin directory identity. Return a locked handle or a verified view |
| `unlock(handle, password)` | Authenticate the original header and catalogs in memory. Release credentials promptly |
| `scan(view, cancel)` | Return a snapshot token, counts and paged rows with opaque, process-local handles. Return only aggregate counts and sizes when policy restricts access |
| `preview(token, row, cancel)` | Revalidate permissions and identity, read one complete candidate and return a bounded excerpt, full text size and a selection token |
| `export_copy(selection, destination, consent, cancel)` | Revalidate the exact selection and destination, then exclusively publish a separate file |
| `close(handle)` | Invalidate all tokens and outstanding callbacks, discard previews and release resources |

Return stable outcomes such as `locked`, `invalid_snapshot`, `policy_restricted`, `stale`, `too_large`, `unreadable` and `cancelled`. Translate them in the frontend. A catalog failure invalidates the entire view. A read failure for one candidate disables only that row unless the snapshot itself changed. A successful scan with zero rows is a distinct result.

### 5.1 Validate and classify

In a plaintext copy, intact content objects are ordinary UTF-8 files. Standard tools can apply the same selection rules below to an eligible copy. The privacy checks in §3 still apply before reading any candidate text.

Use the read-only approach in [the restore tool](../tools/restore.vala). Avoid constructing a live writer, calling `Store.read()` or taking the restore tool's partial-recovery path. An inspector needs stronger evidence of absence than a reader recovering one available session.

1. Refuse root, an active store, an incomplete migration or an unsafe directory tree. Use owner-only directories (0700) and regular user-owned, single-link files (0600). Open relative to pinned directory descriptors without following links. Check file type, identity and size before and after reads. Refuse special files and unexpected path components. A retired copy must never redirect the reader to another location.
2. Read `catalog.json` and `catalog.previous.json` separately. For encryption use [Vault.open_record](../src/vault.vala) with the actual basename of each record. Use [Store.decode_catalog](../src/storage.vala) for version 2 with checksum verification required. Reject missing, malformed, unsupported or unauthenticated generations. Even a legitimate single-generation folder cannot yield a complete two-catalog comparison under this design.
3. Check reference structure, UUIDs and conflicting digests before combining maps. Use `Store.references` on both catalogs. Include all named, automatic, stopped and set-aside sessions, all `base_object` and `draft_object` fields and their equivalents inside `previous_draft`. A damaged referenced file is still referenced. Never subtract by content hash.
4. Enumerate direct UUID filenames in `objects/` only. Ignore staging files, markers, catalogs and locks. Reject unsafe entries without reading them. Subtract the union of referenced IDs. Do not open candidate contents for this step. Report incomplete enumeration as a failure.
5. Bind the scan token to the pinned copy, both catalog fingerprints, header identity, protection state and policy revision. Bind each row to file identity, size and times. Recheck at preview and export, including after any dialog. Discard stale results and rescan if the copy changes.

For example, current references A and B, its previous draft uses C, and the previous catalog still needs D. Of A through F on disk, only E and F qualify. If the previous catalog cannot be read, neither qualifies. These letters stand for distinct UUIDs, even if two files contain identical bytes.

### 5.2 Read and export

**I-NFR1 · Bounded work.** Limit candidate size before allocation. A first implementation could cap stored input at 16 MiB per candidate, with a separate catalog size and row limit. Mark oversized candidates unavailable. Read one at a time. Check cancellation between entries and discard late results. The existing encrypted format authenticates a whole record, so never show a prefix from a partially verified stream.

**I-NFR2 · Fidelity.** Validate the complete byte length as UTF-8 and reject embedded NULs or malformed data. Authenticate encrypted records against their original UUID. Plaintext has no trusted catalog digest for an orphan. A fingerprint taken now can detect a later change only. Reuse [Excerpt](../src/preview.vala) with no comparison base for up to 200 lines or 16 KiB. Render literal text without markup, links or terminal escape interpretation. Preserve the full verified UTF-8 contents for export, including existing line endings. Original on-disk bytes cannot be reconstructed reliably.

**I-NFR3 · Safe publication.** Re-read and compare the complete selected record fingerprint before export. Recheck policy and the chosen private local directory, including its identity and exclusion status. Require a fresh name outside all recovery folders. Use a private 0600 file and atomic no-replace publication in that directory. Flush the file and sync the directory. Never overwrite, follow a link or open an external application. On cancellation or failure remove only a verified temporary file created by this operation. Report any possible remaining plaintext, including a published file whose directory sync failed.

## 6. Verification and release gate

These are proposed tests. Use disposable stores and synthetic text throughout.

| Test | Expected evidence |
| --- | --- |
| I-T1 · Interrupt publication after the object write, as in [publication tests](../tests/publication.vala) | Normal recovery opens the committed draft. Only the unpublished text is an eligible candidate in a policy-cleared copy |
| I-T2 · Shared bases, previous-only drafts, named scratchpads, stopped and set-aside sets | Exact candidate set matches an independently built list. Damaging a referenced payload never promotes it |
| I-T3 · Absent, corrupt, swapped, checksumless or unknown-version catalogs | No candidate list. The reader never falls back to one generation |
| I-T4 · Wrong password, missing header, renamed or truncated encrypted object | No plaintext fallback or partial preview. A valid unlock works and no keyring settings change |
| I-T5 · Exclusions, ambiguous permissions, symlinks, hard links, unsafe modes and oversized files | A single excluded directory limits the whole snapshot to aggregate counts and sizes. No disallowed content reaches the UI, logs or exports. No source or network access |
| I-T6 · Empty text, NULs, malformed UTF-8, long lines, CRLF and multibyte boundaries | Correct status and bounded preview. A verified export exactly matches the complete stored text |
| I-T7 · Change selection, replace a candidate or directory, change policy, lock, cancel or close mid-read | Stale callbacks cannot expose text. Changed consent requires a fresh decision |
| I-T8 · Existing destination, full disk, interrupted export and cleanup failure | No overwrite. Check partial-file reporting and compare snapshot contents, names, modes and modification times before and after every test |

If implementation is requested, first review the policy for anonymous content and the supported snapshot types. Prototype the reader and storage tests before choosing a UI. Add translated safety prompts, keyboard and accessibility checks, isolated GUI tests and user documentation only when an interface exists. Any live-store integration, provenance metadata or retention change requires its own design review.

# Protected and offline recovery for Xed

**Status — Phase 2C acceptance review, 2026-12-22.** See the [acceptance results and limits](phase2Acceptance.md). [Local recovery encryption](recovery.md#encrypted-recovery) and [encrypted folder selection](https://github.com/p20bolin/xed-sessionsaver-plugin/pull/23) have merged. [Fixed encrypted data disks](https://github.com/p20bolin/xed-sessionsaver-plugin/pull/25) have merged. [Cryptomator FUSE vaults](https://github.com/p20bolin/xed-sessionsaver-plugin/pull/26) have merged. [Remote folders opened by URI](https://github.com/p20bolin/xed-sessionsaver-plugin/pull/28) have merged. [USB and removable drives](https://github.com/p20bolin/xed-sessionsaver-plugin/pull/29) have merged. [Locally mounted network shares](https://github.com/p20bolin/xed-sessionsaver-plugin/pull/30) have merged.

## 1. Scope and goals

**U8 — Disconnected storage.** Reboot with a Cryptomator vault locked or a network drive unavailable. Retain session entries and continue working from encrypted cached copies.

**U9 — Reconnection.** Reconnect an unavailable source after editing its offline copy. Detect changes made independently at either end.

This plan owns requirement R16. It reuses the source identity, conflict handling, window leases, atomic catalog updates and manager behavior of the local plan. Each implementation group needs its own review and tests.

| Requirement | Acceptance condition |
|---|---|
| P2-R1 | The locked store protects managed contents and identifying metadata. Only a minimal format and key-derivation header and opaque storage structure remain visible |
| P2-R2 | Encryption, password changes, optional keyring unlock and migration fail safely. No plaintext fallback when locked or corrupt |
| P2-R3 | Protected mounts and remote sources require separate explicit opt-ins and encryption of the whole store |
| P2-R4 | Cache clean content and pending edits of opted-in sources, preserving the editing base and document identities through offline use |
| P2-R5 | Verify the returning source, block writes to an unmounted path and require explicit conflict resolution before replacement |
| P2-R6 | Require informed consent for decrypted merge exports and offer cleanup |

## 2. What protection means

Design for someone obtaining a **locked** recovery folder, a copy of a backup or an offline disk. They should be unable to read drafts, cached originals, source paths, project names or associations without unlocking the store. Detect tampering, truncation and incorrect keys before using a record. Apply the same boundary to current and preceding catalogs, per-document fallback objects and temporary publication files. Avoid sensitive data in logs or lock names.

Document what remains observable, including approximate storage size, object counts and update times. Authentication alone cannot establish that a complete older backup is the latest store. Treat rollback detection as an open design issue.

An unlocked editor exposes text to the logged-in user. A compromised running account, privileged process, screen or clipboard capture, swap, external editor, intentionally decrypted export or earlier plaintext backup is outside this protection. Keyring availability changes who can unlock the store. Explain this before opting in. Do not promise secure erasure on filesystems that may retain prior blocks.

## 3. Storage and unlock design

Encrypt the entire plugin-managed recovery store when protected or remote tracking is enabled, including filenames, URIs, session names, window associations, save histories, document contents and base snapshots.

Use established cryptographic library interfaces for the following operations.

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

Protect the entire catalog because paths, session history and names can disclose the subject of a project even when file contents are encrypted. Keep keyring access optional so password-only unlock remains possible.

## 4. Source identity, offline editing and reconnection

Cryptomator can expose unlocked files through FUSE or WebDAV, so a local-looking pathname alone is insufficient to classify a document. [Cryptomator volume types](https://docs.cryptomator.org/desktop/volume-type/)

Internal data volumes sharing the system root’s single dm-crypt container retain ordinary recovery under the [maintainer decision](https://github.com/p20bolin/xed-sessionsaver-plugin/pull/25#issuecomment-7914006199). A different or additional dm-crypt layer requires encrypted recovery and registration, including beneath LVM. Compare live mapper devices across all backing paths. Keep USB and removable storage outside ordinary recovery. The recovery folder location does not change the classification.

Associate protected sources with a configured source identity, mount root and relative document path.

Maintain separate opt-in settings for protected mounts and remote connections. On 2026-12-21 the maintainer also approved separate review groups for USB and removable drives, then network shares mounted as local paths. Both require encrypted recovery and explicit selection. Each should cache clean documents as well as edits, retain detached copies across disconnection and verify the source before any write. Keep the Phase 1 reference policy for unregistered locations.

Cache the complete last-known clean content of each opted-in document. When edited, retain that clean original as the merge base and checkpoint the draft independently.

When a protected source disappears, follow these steps.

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

A missing remote connection or locked volume remains an unavailable source. Do not issue background connection loops. Use explicit Retry or a relevant connectivity event. The automatic set owns sourced edits and the last known clean comparison base. Named layouts retain references according to D2 of the local plan.

## 5. Phases, tests and rollout

### Phase 2A — Encrypted storage

- [x] Implement the encryption provider and password setup.
- [x] Implement authenticated store migration.
- [x] Implement optional keyring integration.
- [x] Implement password changes and locked-store handling.
- [x] Test interrupted migrations, incorrect passwords and corrupted encrypted objects.
- [x] Inspect encrypted local content, history and metadata for plaintext. Repeat with protected sources in 2B.

Format 1 keeps the existing version 2 catalog inside the encrypted envelope. The fixed header profile records Argon2id 1.3, three passes and 64 MiB, followed by a random salt and a wrapped random master key. Unknown profiles are rejected before derivation. Each record has a fresh secretstream header and one authenticated final message. Additional data binds the wrapper to the profile and salt, and each record to its catalog slot or object UUID. Only ciphertext goes to atomic replacement files. Window UUIDs remain visible for process leases. See the [password hashing](https://doc.libsodium.org/password_hashing/default_phf) and [secretstream](https://doc.libsodium.org/secret-key_cryptography/secretstream) interfaces.

A separate encrypted directory preference prevents a missing header or volume from silently starting a plaintext store. The verified handoff records the pending destination before marking the source moved. Startup checks the source marker under the writer lock. Password-only unlock is the default. Automatic unlock stores a per-header wrapping key with libsecret. [Keyring removal](https://gnome.pages.gitlab.gnome.org/libsecret/func.password_clear_sync.html) operates on unlocked entries. The editor reports unsuccessful removal.

**Opening an existing encrypted folder** is available only while locked so no live window leases need to change stores. Authenticate the selected header and read a valid catalog before switching preferences. Reject incomplete and retired copies. Disable automatic unlock on success. Keep the stores separate and leave the previous folder untouched. The isolated tests cover switching back, an external rename, cancel, a wrong password and an explicit file launch.

The storage tests cover truncation, mismatched slots, damaged keys, fallback, named history, interrupted copies, password changes, stale writers and encrypted moves. The isolated Xed tests cover setup, short-password warnings, canceled unlock, a missing header, starting a separate encrypted store, interrupted preference publication, recovered edits verified through Save As, a separate disposable keyring, password fallback, and merge export consent and cleanup. The [guide](recovery.md#encrypted-recovery) records backup, desktop lock and rollback limitations.

### Phase 2B — Offline documents

- [x] Register separately encrypted boot data volumes, including dm-crypt beneath LVM, and preserve ordinary recovery on a shared system container.
- [x] Exercise clean caching, offline edits, reconnection, explicit saves and conflicts for that group.
- [x] Register dynamically mounted Cryptomator FUSE vaults.
- [x] Exercise clean caching, offline edits, reconnection and conflicts with simulated mounts and validate the offline cycle with a disposable Cryptomator vault.
- [x] Implement separate remote folder preferences including WebDAV.
- [x] Cache clean remote documents and modified drafts.
- [x] Implement remote offline editing and reconnection.
- [x] Add opt-in encrypted recovery for USB and removable media in a separate PR. Test removal, device and path reuse, changed files, revocation and reattachment on disposable media.
- [x] Add opt-in encrypted recovery for locally mounted network shares in a separate PR. Check the server, share or export and mount root. Test stale mounts, offline startup, missing credentials, mount substitution and reconnection.
- [x] Verify conflict and merge workflows across protected disks, vaults and remote sources.
- [x] Validate URI-based recovery using controlled remote storage.

#### Fixed encrypted disks

The encrypted catalog holds per-mount permissions. Registration binds the absolute mount point to the mounted subtree, filesystem type and UUID. The worker checks the device mapper and its backing disks. A protected automatic record carries this identity and a complete base even when clean. Named layouts remain references. Removing permission prevents queued edits from being published under obsolete consent.

The storage fixtures exercise both mapper orders, shared and separate containers, mixed backing devices, revocation, plaintext refusal for protected records, mismatched disks and subtrees. The `--mounts` GUI lab changes the mount table between launches while retaining a writable unrelated file at the exposed path. The exercise checks clean offline editing, conflict detection, reattachment and an explicit save. A separate offline virtual machine exercised direct dm-crypt, LVM over dm-crypt and plain LVM on disposable block devices. With the probe rooted on a sibling logical volume, it covered the shared container and excluded the independently encrypted volume. Xed resumed a clean cached file after unmounting the encrypted LVM volume, retained the offline edit, then reattached after remount. Only the subsequent Save changed the file.

#### Dynamic vaults

The Linux FUSE mount ID is temporary. Use it to recheck the selected mount and the open directory and marker descriptors during enrollment. With explicit consent, read or create a random UUID in `.xed-recovery-id` inside the unlocked vault. Bind the encrypted registration to the mount path, adapter type and UUID. Retain the relative path on each document. Never create the identifier on restore or retry. A clone carrying the same marker can match. Registration depends on the user recognizing a trusted vault.

**Known limit.** The storage worker checks the identifier when inspecting a registered vault. If the FUSE service stops responding, checkpoints for all windows in that Xed process can stall. Registration also holds the catalog writer lock while checking and creating identifiers, so other processes using that store can be delayed. The lock lets Xed reject a stale selection before writing inside the vault.

Storage tests cover owner and adapter selection, stale consent, invalid or symlinked markers and revocation. The `--vaults` Xed fixture covers cancellation, offline edits, missing and mismatched identifiers, conflict decisions, explicit saving and checks for plaintext in the encrypted store.

In an offline virtual machine, Xed 3.4.3 used a disposable vault mounted through Cryptomator 1.20.0’s CryptoFS and FUSE NIO Adapter libraries (`fuse.fuse-nio-adapter`). The regular plugin registered the vault, cached a clean document, resumed it after unmount and retained an offline edit across restart. After remount, reattachment left the file unchanged until an explicit save. This exercised the filesystem through the libraries. The [Phase 2C reboot test](phase2Acceptance.md#offline-guest-tests) used the same adapter. Desktop unlock and other adapters remain untested.

#### Removable drives

Require an unlocked encrypted store and a separate selection for each mounted volume. Detect USB ancestry and kernel removable flags on the backing disk, including through recognized single-disk mapper chains. An unknown backing chain cannot qualify. Accept desktop mounts without a boot entry. Bind the mount path, filesystem UUID or volume ID, mounted subtree, filesystem type and a digest of the available hardware ID. Identical clones remain indistinguishable. A fresh registration gets a fresh permission ID. Keep the other mount selections intact when applying or clearing a drive.

The storage tests exercise plaintext refusal, stale selection, independent permission groups, case-insensitive exclusions, changed serials with the same filesystem ID, path and subtree reuse, revocation, re-registration and catalog fallback. The `--removable` GUI scenario checks clean caching, offline edits, substitution, conflict detection, reattachment, explicit saving, backups and withdrawal of permission. A separate offline virtual machine exercised the regular plugin with two disposable USB mass-storage devices, using ext4 and exFAT in separate runs. Xed retained the draft with the first disk unmounted and with the second disk mounted at the same location. Reattachment left the original unchanged until an explicit Save. On exFAT, the Save As check also blocked a case variant of the original after accepting the file chooser’s overwrite prompt. The automated fixture uses a hard link to exercise the same live device and inode check.

#### Locally mounted network shares

Use **Network Shares** to opt in to one Linux SMB or NFS mount at a time with an unlocked encrypted store. Keep permissions independent of desktop URI connections, removable drives and protected disks. Bind the mount point, filesystem type, server and share or export, subtree and available account and connection details to a new registration ID. Do not store raw mount options or write markers on the server. Reject multiuser SMB and indirect paths. A matching mapping cannot prove server ownership.

When only the numeric server address changes, leave the tab detached until the user chooses **Reconnect…** or Save and confirms the change. Show the source, mount point and both addresses. Default to Cancel. Reproducing the original fingerprint with only the address substituted verifies the other identity fields. Recheck the live mount ID, registration and proposed address under the writer lock. Keep the original and approved address in the encrypted catalog with the same registration ID across windows. Resume ordinary exclusion, content and conflict checks before reattaching. Missing addresses or any other identity change do not qualify.

Check the live mount table before source access and verify the opened file’s mount ID before reading. Limit the wait to five seconds for a recovery read. Allow one pending read per mount point and four in the process. A late result cannot change the recovered document. Compare the entered paths and the resolved targets of both document links and exclusion rules. Share a one-second lookup budget across the mount table inspection, including unregistered network references. An unresolved rule blocks new capture and cleanup. The encrypted document record retains a fingerprint of the checked rule set, permission and path so unrelated drafts can continue offline under unchanged rules. Before native save, pin the parent directory and recheck the mount, file identity and contents. Holding the old file open instead prevented Samba from replacing the destination during testing. Native file operations can still block if the server becomes unresponsive.

The storage tests use SMB and NFS mount tables to exercise opt-in, stale registration, altered endpoints, subtrees, accounts, permission loss, exclusions, mount ID changes and revocation. The `--shares` Xed fixture covers clean caching, offline edits across restarts, a different server and account, conflicts, reattachment, backup and explicit saves. In a separate offline virtual machine, Xed 3.4.3 used the regular plugin and a Linux CIFS mount backed by loopback Samba. Recovery survived unmount, rejected credentials and another share mounted at the same path. Reattachment kept server contents unchanged until explicit save. A second loopback address for the same Samba share exercised cancellation, confirmation, reattachment and a separate explicit save. With Samba paused and the mount still present, Xed opened the encrypted copy, accepted an edit and quit before service resumed. The [acceptance run](phase2Acceptance.md#offline-guest-tests) adds a live NFSv4.1 export and actual SMB password expiry.

#### Remote folders

Select the containing folder of an open WebDAV, SFTP or SMB file or any ancestor through the desktop connection root. Cover opened files throughout that tree. Bind the exact selected URI, desktop connection root, random permission ID and complete relative path in the encrypted catalog. Match whole path segments on the same account and connection. Directory exclusions compare decoded, case-folded paths across accounts. Exclusions and per-tab opt-outs always win. Server-side aliases can hide a target outside the tree.

Preserve direct-only registrations until explicit expansion. When selections overlap, use the outermost selected tree for new records and write confirmation. Retain earlier nested identities only for bound drafts. Clearing the tree withdraws all those grants together.

Allow a user name in the encrypted folder identity and automatic records. Strip it from named references and exclusion rules. Reject passwords, authentication parameters, noncanonical locations, query strings, fragments and ambiguous separators. Do not place a marker file on a shared server. A reused endpoint with an identical mount root cannot establish account or server identity on its own. Show the destination and selected root before the first write anywhere in each registered tree. Remember a successful confirmation in memory across windows in one Xed process. Invalidate it when the desktop reports a mount change for that connection or a source becomes unavailable. Re-registering a folder creates a new permission ID. Keep backup consent, conflict decisions and version checks separate for every write.

Only use existing desktop connections. Unavailable files remain editable from the automatic set. Checkpointing and listing sessions do not fetch remote file contents. Bound each content read by the document size limit and request cancellation after five seconds. Before replacement, compare the full contents and version tag again and pass the tag to [GIO replacement](https://docs.gtk.org/gio/method.File.replace_contents.html). Verify the saved bytes before marking a draft clean. Provider version tags can have coarse time resolution. A concurrent change after the final comparison may escape a provider with weak concurrency controls. Decline replacement when the tag is absent or explicitly weak.

The `--remote` Xed test uses the normal plugin and a loopback WebDAV server on a private desktop bus. It covers a clean cached file, unmount, offline edits, denied access, a same-size external change, safe cancellation, reattachment, concurrent writes during confirmation and at conditional PUT, one-time backup handling, encrypted storage and folder revocation. The server accepts unconditional PUTs so the tests can detect a missing version check. Ctrl+W and mixed local and remote Close All selections exercise cancellation, conflict detection and successful conditional writes to different levels of a single tree. Tests also cover a user name in the connection address, password rejection, sanitized named references, repeat saves, reconnection, permission scope, stale selection and revocation. In a separate VM without an external network interface, Xed 3.4.3 used OpenSSH SFTP and Samba SMB shares over loopback. Both connections recovered a clean file after disconnection, kept offline edits across a restart, reattached the draft after reconnection and changed the server copy only on explicit save.

The [acceptance run](phase2Acceptance.md) adds an interrupted WebDAV transfer on an existing connection. The expired password test uses a kernel CIFS mount.

### Phase 2C — Acceptance and rollout

- [x] Test reboot with a locked vault.
- [x] Test unavailable network sources, including desktop connections and shares mounted as local paths.
- [x] Repeat offline recovery with a missing removable drive and with a different device at its former mount point.
- [x] Test changes made independently while disconnected.
- [x] Test mount-point reuse and incorrect source identity.
- [x] Test keyring availability and password fallback.
- [x] Repeat performance and failure-recovery testing.
- [x] Document security properties and recovery limitations.

| Tests | Expected result | Requirements |
|---|---|---|
| Locked store inspection, including recovery, fallback and staging artifacts | No recognizable content or identifying catalog fields | P2-R1, P2-R3 |
| Incorrect password, unavailable keyring, password change or interrupted migration | No fallback to plaintext. Last verified store remains usable with the appropriate key | P2-R1, P2-R2 |
| Corrupt or truncate an encrypted record | Authentication fails before use. Preserve other valid work | P2-R1, P2-R2 |
| Boot with an unlocked internal encrypted data disk, with and without LVM | Verify ordinary coverage on a shared system container and on plain LVM. Require opt-in and encrypted recovery for a separate or additional container | P2-R3 |
| Reboot with a locked disposable vault or unavailable network, including expired credentials | Unlock recovery independently. Retain clean and modified documents and permit offline editing | P2-R3, P2-R4 |
| Change a file at either end and reconnect. Substitute a different mount at the same path | Apply the reconnection table. Prevent writes to an incorrect or missing volume | P2-R4, P2-R5 |
| Decline, then approve protected merge export and run cleanup | No decrypted file before consent. Only private requested exports remain until cleanup | P2-R6 |

## 6. Rollout decisions and limits

- The [user guide](recovery.md#encrypted-recovery) describes visible metadata, retained plaintext stores and key lifetime. Restarting with a complete earlier backup can replay an older state. Freshness verification remains open.
- The key stays available in the running editor until the plugin releases it. Desktop locking does not lock recovery. Automatic keyring unlock remains opt-in.
- The [document size limit](recovery.md#document-size) also applies to offline coverage. Recovery requires an available store. Reconnect or renew credentials through the system before retrying. The plugin does not manage network credentials.
- Review the [tested configurations and remaining limits](phase2Acceptance.md#rollout-limits) before using a new filesystem or desktop provider with sensitive work.

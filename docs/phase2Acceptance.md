# Phase 2 acceptance record

Tested **2026-12-22 UTC** on Linux Mint 21.2 Cinnamon with **Xed 3.4.3+victoria**. The plugin code came from [the merge of #30](https://github.com/p20bolin/xed-sessionsaver-plugin/commit/be1a7a25ede0d355606ec2584ab668bf14ed7c36). This review adds tests and documentation. The tested configurations passed the [protected recovery plan](protectedRecoveryPlan.md#phase-2c--acceptance-and-rollout) checks.

## Repeatable tests

The [build and test instructions](../CONTRIBUTING.md#build-and-test) list the commands. The Meson storage suite passed twice. All **89 GUI scenarios** passed across 15 separate invocations of [the Xed harness](../tests/gui.py). These comprised the 81 local scenarios from [Phase 1](phase1Acceptance.md), one each for password protection, keyring, disks, vaults, removable drives and mounted shares, and two for remote folders. The three optional benchmarks are separate.

Each GUI invocation used Xvfb, Metacity, a private session bus and disposable home, settings and recovery directories. The four local mount scenarios used the test module with simulated mount and device metadata. The WebDAV tests used GVfs and a loopback HTTP server. The guest checks below provide independent coverage with the regular plugin.

| Plan requirements | Exercise | Observed result |
|---|---|---|
| P2-R1, R3 | Inspect locked files after migration, interrupted copying and protected checkpoints | Scans found none of the selected plaintext markers for source paths, registrations, session metadata, bases or drafts. Unregistered devices required explicit selection and an encrypted store for offline contents. |
| P2-R1, R2 | Damage an object, swap catalog slots, change a password and interrupt migration | The store rejected invalid records and used a valid fallback where available. A partial destination could not be opened. Changing the password left object and catalog bytes intact. The stale writer could not publish. |
| P2-R2 | Wrong password, missing header, keyring and final checkpoint failure | Failed unlock preserved the catalog. A disposable login keyring unlocked automatically after opt-in. Removing the entry and simulating a stale preference brought back the password prompt. Denying encrypted object creation kept Xed open with the previous catalog intact. Retry after restoring access preserved the latest keystroke through restart and Save As. |
| P2-R3, R4 | Unmount, substitute a source, edit offline and restart | The automatic window retained clean text and edits. An unrelated file at the old path stayed intact. The correct source returned without receiving an automatic write. |
| P2-R4, R5 | Drop a WebDAV GET halfway through its advertised bytes, then disconnect and deny access | The editor retained the complete cached base. Later edits and an independent same-size server change produced a conflict. Neither the partial response nor failed saves replaced the base. The server also rejected a stale conditional PUT. |
| P2-R5 | Reconnect after changes on one or both sides | Clean copies refreshed. A returned file matching the draft reopened clean. Unchanged originals accepted reattachment with edits pending. Conflicts survived deferral. Approving an SMB address change still required a separate conflict decision. |
| P2-R6 | Prepare Merge on encrypted local text, protected disk, vault, removable drive, mounted share and WebDAV | Declining left no export in the private runtime directory. The approved exports matched the expected editor text for the base, draft and current versions. In the mount tests, the source file’s final newline was absent from the exported `.current` file. The directory had mode 0700 and files 0600. Cleanup removed the unchanged copies. The storage test separately preserved edited and unrelated files. |

The merge tests routed folder launches to a disposable desktop handler. They checked the files and decisions inside Xed. They did not run an external merge application.

## Offline guest tests

These supplemental checks used isolated QEMU/KVM guests with disposable snapshot disks, test accounts and no external network interface. Only the vault guest rebooted. The host desktop, personal keyring and live mounts were outside the exercise. The VM fixtures are separate from the repository test suite.

| Source | Procedure and result |
|---|---|
| Encrypted data disks | Created direct dm-crypt, LVM on dm-crypt and plain LVM devices. Plain LVM received ordinary coverage. The two independent encrypted volumes required selection. With a sibling logical volume as the probe root, the shared container received ordinary coverage and a separate container remained excluded. Xed restored the cached file from the encrypted LVM volume while unmounted, accepted edits and reattached after remount. |
| Cryptomator | Mounted a disposable vault through CryptoFS and its Linux FUSE NIO adapter. Checkpointed one clean file and one edited file, closed the vault and rebooted the guest. Verified a new boot ID and an absent mount before unlocking recovery. Both tabs reported **Source unavailable**. Edited both, quit, reopened the same vault and resumed. Both originals retained their starting text through reattachment. Explicit saves included the pre-reboot edit and both offline edits. |
| USB | Registered an exFAT USB mass-storage disk. Tested the exposed directory and a second ext4 USB device at the same path. Save left both substitutes untouched. The original disk accepted reattachment and then the explicit save. |
| Desktop network folders | OpenSSH SFTP and Samba SMB over guest loopback each recovered clean text after disconnect, retained an offline edit across Xed restart and required explicit saving after reconnection. |
| Kernel CIFS | Expired the disposable Samba password. The kernel refused the remount with a key-expired error. After renewal, substituting a different share kept the draft detached. Remounting the correct share at another address required confirmation. Cancellation preserved detachment. Approval, reattachment and Save were separate actions. With Samba paused on a live mount, Xed resumed the cached document, accepted another edit and quit before the server resumed. |
| Kernel NFS | Used a Linux NFSv4.1 server and client over guest loopback. Unmounted the registered path, edited offline, then mounted another exported directory in its place. The unrelated file and the exposed directory copy stayed unchanged. Remounting the original allowed reattachment. Only Save changed the server file. |

## Timing observations

The local benchmarks ran sequentially on a login-mounted home directory. Each value is a median of five samples. Checkpoint times include the one-second idle delay. The harness requested a tab switch as the delay expired and watched for a new catalog generation or changed ciphertext. Cursor and selection movement alone caused no publication. The encrypted test starts measuring after setup.

| Local text | Plain publication | Encrypted publication | Plain tab switch | Encrypted tab switch |
|---|---:|---:|---:|---:|
| 4 KiB | 1,028.4 ms | 1,028.0 ms | 3.6 ms | 3.3 ms |
| 1 MiB | 1,060.6 ms | 1,067.8 ms | 3.6 ms | 8.4 ms |

| Warm file launch | First mapped window | Idle PSS | 60 keystrokes and a new tab |
|---|---:|---:|---:|
| Ordinary plugins | 234.48 ms | 35,945 KiB | 4.66 ms |
| With SessionSaver | 240.92 ms | 37,600 KiB | 4.43 ms |

After one warm-up per configuration, the additional **6.44 ms** and **1,655 KiB** were within the local 50 ms and 10 MiB targets. This compares default local operation. It excludes password entry and unlock. Small differences include scheduling and polling noise.

## Rollout limits

- Phase 2 was tested on Xed 3.4.3. The [Xed 3.9.5 run](phase1Acceptance.md#what-ran) covered Phase 1 only.
- [Encryption](recovery.md#encrypted-recovery) protects the locked recovery store. Its location, exclusions, opaque IDs, sizes and timing can remain visible. Desktop lock leaves a running editor unlocked. A complete older backup can replay earlier state. Old plaintext stores, backups, recent-file history and readable merge exports require separate care.
- [Source identity](protectedRecoveryPlan.md#4-source-identity-offline-editing-and-reconnection) depends on trusted mappings. Cloned identifiers, reused endpoints and provider version tags can hide changes. Stalled FUSE services and native network operations can delay work. The loopback checks do not establish reliability for every provider, adapter or network fault.
- The Cryptomator test used the filesystem libraries. It did not exercise the graphical unlock flow. Simulated USB devices and virtual disks do not cover physical removal during a write or sudden host power loss.
- Before relying on a new configuration, try a disposable file, verify that the automatic window resumes offline, and confirm the destination before saving. Keep a separate backup through migration and review the [rollback instructions](recovery.md#troubleshooting-and-rollback).

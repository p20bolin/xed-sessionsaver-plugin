// SPDX-FileCopyrightText: 2026 Peter Bolin
// SPDX-License-Identifier: GPL-3.0-only
namespace SessionSaverPlugin {
    internal bool below (string path, string root) {
        return path == root || path.has_prefix (root == "/" ? "/" : root + "/");
    }

    // Resolve the existing part, including the parent of a deleted file. Never
    // fall back to the lexical name of a broken symlink or inaccessible tree.
    internal string? resolved_path (string path) {
        string parent = path;
        while (true) {
            string? actual = Posix.realpath (parent);
            if (actual != null) return Filename.canonicalize (actual + path.substring (parent.length));
            if (Posix.errno != Posix.ENOENT || parent == "/" ||
                FileUtils.test (parent, FileTest.IS_SYMLINK)) return null;
            parent = Path.get_dirname (parent);
        }
    }

    // A device number is a lookup key for the *current* boot only.
    internal class VolumeInfo : Object {
        public string id;
        public string type_name;
        // Unknown backing chains also disqualify a volume from ordinary
        // recovery, but only positive hardware evidence permits enrollment.
        public bool removable;
        public bool unverified;
        public int leaves;
        public string media_id = "";
        public void mark_removable (string serial) {
            removable = true;
            media_id = Checksum.compute_for_string (ChecksumType.SHA256, serial);
        }
        // Canonical sysfs paths identify live mappings only within this
        // inspection. Never persist them or compare user-assigned labels.
        public Gee.Set<string> crypt_devices = new Gee.HashSet<string> ();
        public bool crypt { get { return !crypt_devices.is_empty; } }
        public bool plain_leg;
        public bool unknown_mapper;
        public VolumeInfo (string id = "", string type_name = "") {
            this.id = id;
            this.type_name = type_name;
        }
    }

    // A permission is specific to the selected mount point (catalog key),
    // filesystem, backing device when identifiable, and registration lifetime.
    internal class MountGrant : Object {
        public const string REMOVABLE = "removable:";
        public static MountGroup group (string id) {
            if (id.has_prefix (REMOVABLE)) return MountGroup.REMOVABLE;
            if (id.has_prefix (NetworkShare.PREFIX)) return MountGroup.NETWORK;
            return MountGroup.PROTECTED;
        }
        public static bool managed (string id) {
            return group (id) != MountGroup.PROTECTED;
        }
        public static string prefix (MountGroup group) {
            return group == MountGroup.NETWORK ? NetworkShare.PREFIX : REMOVABLE;
        }
        public static string describe (string id) {
            int offset = id.has_prefix (REMOVABLE) ? REMOVABLE.length + 37 : 0;
            if (id.length <= offset) return "";
            int end = id.index_of_char (':', offset);
            if (end <= offset) return "";
            return id.substring (offset, end - offset);
        }
        // A FAT or NTFS device may accept multiple spellings for a path.
        // Be conservative for exclusions only, never for permission checks.
        public static bool excluded (string path, string[] rules, Mounts mounts) {
            if (!path.validate ()) return true;
            string folded = path.casefold ().normalize ();
            foreach (var rule in rules) {
                if (!Path.is_absolute (rule)) continue;
                var dir = Filename.canonicalize (rule);
                if (below (folded, dir.casefold ().normalize ())) return true;
                string? actual = mounts.exclusion_path (dir);
                if (actual != null && actual.validate () &&
                    below (folded, actual.casefold ().normalize ())) return true;
            }
            return false;
        }
        public static bool matches (string grant, string identity, MountGroup kind) {
            string key = prefix (kind);
            return identity != "" && grant.has_prefix (key) &&
                grant.length == key.length + 37 + identity.length &&
                Uuid.string_is_valid (grant.substring (key.length, 36)) &&
                grant.has_suffix (":" + identity);
        }
    }

    internal class SourceMount : Object {
        public string root = "";
        public string relative = "";
        public string fs = "";
        public string id = "";
        public string backing = "";
        public string protected_id = "";
        // Live consent can be broader than an older document binding.
        public string remote_tree = "";
        public string remote_consent_id = "";
        public int mount_id;
        public string share_rules = "";
        public bool offline_rules;
        public AddressChange? address_change;
        public string unavailable_status {
            get { return address_change == null ? "unavailable" : AddressChange.STATUS; }
        }
        public bool network { get { return protected_id.has_prefix (NetworkShare.PREFIX); } }
        public bool remote { get { return protected_id.has_prefix ("remote:"); } }
        public bool available;
        public bool covered;
        public bool blocked;
        public bool matches (Json.Object record, bool same_file = true) {
            string required = str (record, "protected_id");
            if (required != "" && required != protected_id) return false;
            if (str (record, "source_mount") == "") return true;
            if (str (record, "source_mount") != root ||
                (same_file && str (record, "source_relative_path") != relative)) return false;
            string previous = str (record, "filesystem_uuid");
            if (previous != "" && id != "") return previous.ascii_casecmp (id) == 0;
            string old_type = str (record, "filesystem_type");
            if (old_type != "" && old_type != fs) return false;
            previous = str (record, "backing_uuid");
            return previous == "" || backing == "" || previous.ascii_casecmp (backing) == 0;
        }
        public static void copy_identity (Json.Object? from, Json.Object to) {
            foreach (var key in new string[] {"source_mount", "source_relative_path", "filesystem_type",
                                             "filesystem_uuid", "backing_uuid", "identity_unverifiable", "protected_id", "share_rules"}) {
                if (from != null && from.has_member (key)) to.set_member (key, from.get_member (key).copy ());
                else to.remove_member (key);
            }
        }
        public void remember (Json.Object record) {
            if (!available || root == "") return;
            if (network && share_rules != "") record.set_string_member ("share_rules", share_rules);
            else record.remove_member ("share_rules");
            if (protected_id != "") {
                record.set_string_member ("protected_id", protected_id);
                record.set_string_member ("origin", remote ? "remote" : "protected");
            }
            record.set_string_member ("source_mount", root);
            record.set_string_member ("source_relative_path", relative);
            record.set_string_member ("filesystem_type", fs);
            // A temporarily unavailable UUID must not erase a known identity.
            if (id != "") record.set_string_member ("filesystem_uuid", id);
            if (backing != "") record.set_string_member ("backing_uuid", backing);
            record.set_boolean_member ("identity_unverifiable", id == "" && backing == "");
        }
    }

    // One worker-side view per inspection or batch. Tests supply private
    // tables and synthetic block metadata without changing system mounts.
    internal class Mounts : Object {
        private Mount.Table? boot;
        private Mount.Table? live;
        private GUdev.Client? devices;
        private static Once<string> login_home;
        // Supplied from the unlocked catalog only. Paths and volume IDs
        // must never be written to the desktop settings backend.
        internal Json.Object registered = new Json.Object ();
        internal Json.Object addresses = new Json.Object ();
        internal Json.Object remotes = new Json.Object ();

        // HOME can point inside the login mount (e.g. an isolated test run).
        // Only trust the exact account mount, never an arbitrary ancestor.
        private static string account_home () {
            for (int size = 4096; size <= 1024 * 1024; size *= 2) {
                uint8[] buffer = new uint8[size];
                Account.Entry entry;
                Account.Entry* found;
                int status = Account.lookup (Posix.getuid (), out entry, buffer, size, out found);
                if (status == Posix.ERANGE) continue;
                if (status == 0 && found != null && entry.pw_dir != null) return entry.pw_dir;
                break;
            }
            return "";
        }
        private Gee.HashMap<string,VolumeInfo> volumes = new Gee.HashMap<string,VolumeInfo> ();

        public Mounts (string fstab = "/etc/fstab", string mountinfo = "/proc/self/mountinfo") {
            boot = read_table (fstab);
            live = read_table (mountinfo);
        }

        // Normalize before lookup as well as comparison. libmount tolerates
        // trailing slashes when searching, but not repeated internal slashes.
        private static Mount.Table? read_table (string path) {
            var table = Mount.Table.read (path);
            if (table == null) return null;
            var iter = new Mount.Iterator ();
            unowned Mount.Entry entry;
            while (table.next (iter, out entry) == 0) {
                unowned string target = entry.target ();
                if (target == null || !target.has_prefix ("/") || target == "/") continue;
                if (target.has_suffix ("/") || target.contains ("//")) {
                    string clean = Filename.canonicalize (target);
                    // GLib preserves a leading double slash.
                    entry.set_target (clean.has_prefix ("//") ? clean.substring (1) : clean);
                }
            }
            return table;
        }

        private unowned Mount.Entry? nearest (Mount.Table? table, string path) {
            if (table == null) return null;
            string dir = path;
            while (true) {
                unowned var entry = table.find (dir);
                if (entry != null || dir == "/") return entry;
                dir = Path.get_dirname (dir);
            }
        }
        // Partitions inherit their disk's bus and removable flag. For a
        // mapper node the disk itself is virtual, so also follow its slaves.
        private static string disk_path (GUdev.Device dev, VolumeInfo volume) {
            var disk = dev.get_parent_with_subsystem ("block", "disk") ?? dev;
            if (dev.get_property ("ID_BUS") == "usb" || disk.get_property ("ID_BUS") == "usb" ||
                disk.get_parent_with_subsystem ("usb", null) != null ||
                disk.get_sysfs_attr ("removable") == "1") {
                volume.mark_removable (disk.get_property ("ID_WWN") ??
                    disk.get_property ("ID_SERIAL_SHORT") ?? disk.get_sysfs_attr ("device/cid") ?? "");
            }
            return disk.get_sysfs_path ();
        }
        internal virtual string? backing_disk (string path, VolumeInfo volume) {
            var dev = devices.query_by_sysfs_path (path);
            return dev == null ? null : disk_path (dev, volume);
        }
        internal bool scan_backing (string? disk, Gee.Set<string> seen, VolumeInfo volume,
                                     bool encrypted = false) {
            if (disk == null) return false;
            // Two legs can reach the same physical disk through both an
            // encrypted and a plain path. Visit each protection state once.
            if (!seen.add (encrypted ? "crypt:" + disk : disk)) return true;
            string slaves = disk + "/slaves";
            try {
                // Inspect every mapper, including the physical volumes
                // below LVM. An unknown mapper cannot prove ordinary storage.
                if (Path.get_basename (disk).has_prefix ("dm-")) {
                    string kind;
                    try { FileUtils.get_contents (disk + "/dm/uuid", out kind); }
                    catch (FileError e) { kind = ""; }
                    if (kind.has_prefix ("CRYPT-")) {
                        volume.crypt_devices.add (disk);
                        encrypted = true;
                    } else if (!kind.has_prefix ("LVM-")) volume.unknown_mapper = true;
                    // Continue checking all backing disks. System and home
                    // allow other mapper types only on verified fixed media.
                }
                var dir = Dir.open (slaves);
                string? name;
                bool leaf = true;
                while ((name = dir.read_name ()) != null) {
                    leaf = false;
                    var path = Posix.realpath (slaves + "/" + name);
                    if (path == null || !scan_backing (backing_disk (path, volume), seen, volume, encrypted)) return false;
                }
                if (leaf) {
                    volume.leaves++;
                    if (!encrypted) volume.plain_leg = true;
                }
            } catch (FileError e) {
                // An unreadable backing chain cannot establish local storage.
                return false;
            }
            return true;
        }
        internal virtual VolumeInfo? device_info (Mount.Entry entry) {
            string key = ((uint64) entry.devno ()).to_string ();
            if (volumes.has_key (key)) return volumes[key];
            if (devices == null) devices = new GUdev.Client (null);
            var dev = devices.query_by_device_number (GUdev.DeviceType.BLOCK, (GUdev.DeviceNumber) entry.devno ());
            // Some filesystems (e.g. btrfs) have a virtual superblock device.
            string source = entry.source () ?? "";
            if (dev == null && source.has_prefix ("/dev/"))
                dev = devices.query_by_device_file (source);
            if (dev == null) return null;
            var result = new VolumeInfo (dev.get_property ("ID_FS_UUID") ?? "",
                dev.get_property ("ID_FS_TYPE") ?? "");
            result.unverified = !scan_backing (disk_path (dev, result), new Gee.HashSet<string> (), result);
            if (result.unverified) result.removable = true;
            volumes[key] = result;
            return result;
        }
        private static bool local_type (string fs) {
            switch (fs) {
                case "ext2": case "ext3": case "ext4": case "btrfs": case "xfs":
                case "zfs": case "ecryptfs": case "overlay": case "f2fs":
                case "ntfs": case "ntfs3": case "vfat": case "exfat": case "msdos":
                case "fuseblk": return true;
                default: return false;
            }
        }
        private static string expected_uuid (Mount.Entry configured) {
            string source = configured.source () ?? "";
            if (source.has_prefix ("UUID=")) return source.substring (5);
            if (source.has_prefix ("/dev/disk/by-uuid/")) return Path.get_basename (source);
            return "";
        }
        // A manual mount can have an ordinary file in the underlying folder.
        // Keep that file outside recovery, but allow an in-place save. Never
        // create a file there or bypass a missing boot mount above it.
        private bool bare_manual_file (Mount.Entry configured, string root, string path) {
            unowned Mount.Entry? point = configured;
            while (point != null && point.target () != root && below (point.target (), root)) {
                if (!("noauto" in (point.options () ?? "").split (","))) return false;
                point = nearest (boot, Path.get_dirname (point.target ()));
            }
            return FileUtils.test (path, FileTest.IS_REGULAR);
        }
        private VolumeInfo? backing_device (Mount.Entry layer) {
            string? path = null;
            if (layer.fs_type () == "ecryptfs") {
                path = layer.source ();
                // A login mount often covers its own encrypted backing directory.
                if (path != null && below (path, layer.target ())) path = Path.get_dirname (layer.target ());
            } else if (layer.fs_type () == "overlay") {
                foreach (var opt in (layer.options () ?? "").split (","))
                    if (opt.has_prefix ("upperdir=")) path = opt.substring (9);
            }
            if (path == null || !Path.is_absolute (path)) return null;
            unowned var parent = nearest (live, path);
            if (parent == null || parent.target () == layer.target ()) return null;
            return device_info (parent);
        }

        // The UUID alone cannot distinguish bind mounts or subvolumes.
        // Match the root within the filesystem as well as the mount point.
        private static string binding (Mount.Entry entry, VolumeInfo volume) {
            string subtree = entry.fs_root () ?? "";
            if (!volume.crypt || volume.removable || volume.unknown_mapper || volume.id == "" || subtree == "") return "";
            return volume.id.ascii_down () + ":" + entry.fs_type () + ":" + subtree;
        }
        private static bool system_mount (string root) {
            return root == "/" || root == "/home" || root == Environment.get_home_dir () ||
                root == login_home.once (account_home);
        }

        // Root and data may be different LVs. Ordinary recovery applies
        // only when every leg of both volumes uses one common container.
        private bool shares_system_container (VolumeInfo data) {
            if (data.removable || data.plain_leg || data.crypt_devices.size != 1) return false;
            unowned var root = live.find ("/");
            if (root == null || root.network ()) return false;
            var system = device_info (root);
            return system != null && !system.removable && !system.unknown_mapper && !system.plain_leg &&
                system.crypt_devices.size == 1 && system.crypt_devices.contains_all (data.crypt_devices);
        }

        private bool vault_mount (Mount.Entry entry) {
            string point = entry.target ();
            return point != null && point.validate () && point.has_prefix ("/") && !system_mount (point) &&
                VaultMount.supported (entry) && live.find (point) == entry &&
                (boot == null || boot.find (point) == null);
        }

        public string enroll_vault (string point, string offer) throws Error {
            unowned var entry = live == null ? null : live.find (point);
            if (entry == null || !vault_mount (entry) || VaultMount.offer (entry) != offer)
                throw new IOError.BUSY (_ ("The vault changed. Reopen Protected Mounts."));
            return VaultMount.identity (entry, true);
        }

        // Desktop automounts usually have no fstab entry. Match the live
        // block device, never the volume label or a /media path convention.
        private string removable_identity (Mount.Entry entry) {
            string point = entry.target ();
            string fs = entry.fs_type () ?? "";
            string subtree = entry.fs_root () ?? "";
            if (point == null || !point.validate () || !point.has_prefix ("/") || system_mount (point) ||
                point == "/tmp" || live.find (point) != entry || entry.network () ||
                !local_type (fs) || fs == "overlay" || fs == "ecryptfs" || fs == "zfs" ||
                subtree == "" || !subtree.validate ()) return "";
            var device = device_info (entry);
            if (device == null || !device.removable || device.media_id == "" || device.unverified ||
                device.unknown_mapper || device.leaves != 1 || device.id == "" || !device.id.validate () ||
                (fs == "fuseblk" && device.type_name != "ntfs")) return "";
            unowned var config = nearest (boot, point);
            if (config != null && config.target () == point) {
                string expected = expected_uuid (config);
                if (config.network () || "_netdev" in (config.options () ?? "").split (",") ||
                    (expected != "" && expected.ascii_casecmp (device.id) != 0)) return "";
            }
            return device.id.ascii_down () + ":" + fs + ":" + device.media_id + ":" + subtree;
        }

        public Json.Object registrations (MountGroup kind, bool others = false) {
            var group = new Json.Object ();
            foreach (var point in registered.get_members ()) {
                string id = str (registered, point);
                if ((MountGrant.group (id) == kind) != others) group.set_string_member (point, id);
            }
            return group;
        }

        private string network_identity (Mount.Entry entry, bool check_address = true) {
            string point = entry.target ();
            if (point == null || !point.validate () || !point.has_prefix ("/") || system_mount (point) ||
                point == "/tmp" || live.find (point) != entry) return "";
            string grant = str (registered, point);
            string saved = str (addresses, grant);
            if (!check_address || saved == "") return NetworkShare.identity (entry);
            var pair = saved.split ("|");
            if (pair.length != 2 || pair[1] == "" || NetworkShare.address (entry) != pair[1]) return "";
            return NetworkShare.identity (entry, pair[0]);
        }

        // Retain the registration UUID and all document associations.
        // Earlier builds stored only a fingerprint, so learn their address
        // only when the original mapping still matches in full.
        public Json.Object retain_addresses (Json.Object approved) {
            var kept = new Json.Object ();
            foreach (var point in approved.get_members ()) {
                string grant = str (approved, point);
                if (!grant.has_prefix (NetworkShare.PREFIX)) continue;
                if (addresses.has_member (grant)) {
                    kept.set_string_member (grant, str (addresses, grant));
                    continue;
                }
                unowned var entry = live == null ? null : live.find (point);
                if (entry == null || !MountGrant.matches (grant, network_identity (entry, false),
                                                           MountGroup.NETWORK)) continue;
                string addr = NetworkShare.address (entry);
                kept.set_string_member (grant, addr == "" ? "" : addr + "|" + addr);
            }
            return kept;
        }

        public AddressChange? address_change (string root) {
            string grant = str (registered, root);
            if (!grant.has_prefix (NetworkShare.PREFIX) || live == null) return null;
            var pair = str (addresses, grant).split ("|");
            if (pair.length != 2 || pair[0] == "" || pair[1] == "") return null;
            unowned var entry = live.find (root);
            if (entry == null || network_identity (entry, false) == "") return null;
            string current = NetworkShare.address (entry);
            if (current == "" || current == pair[1] ||
                !MountGrant.matches (grant, NetworkShare.identity (entry, pair[0]), MountGroup.NETWORK))
                return null;
            return new AddressChange () { root = root, grant = grant, previous = pair[1],
                                         current = current, mount_id = entry.mount_id () };
        }

        private Json.Object managed_candidates (MountGroup kind) {
            var choices = new Json.Object ();
            if (live == null) return choices;
            var iter = new Mount.Iterator ();
            unowned Mount.Entry row;
            while (live.next (iter, out row) == 0) {
                string identity = kind == MountGroup.NETWORK ? network_identity (row) : removable_identity (row);
                if (identity == "") continue;
                string point = row.target ();
                string grant = str (registered, point);
                if (grant == "") choices.set_string_member (point, identity);
                else if (MountGrant.matches (grant, identity, kind)) choices.set_string_member (point, grant);
            }
            return choices;
        }

        // Offer unregistered vaults using only the live mount table. Read
        // a marker only for existing registrations or after consent.
        public Json.Object candidates (MountGroup kind = MountGroup.PROTECTED) {
            if (kind != MountGroup.PROTECTED) return managed_candidates (kind);
            var choices = new Json.Object ();
            if (live == null) return choices;
            var iter = new Mount.Iterator ();
            unowned Mount.Entry row;
            while (live.next (iter, out row) == 0) {
                if (!vault_mount (row)) continue;
                string point = row.target ();
                if (!registered.has_member (point))
                    choices.set_string_member (point, VaultMount.offer (row));
                else if (str (registered, point).has_prefix (VaultMount.PREFIX)) {
                    try { choices.set_string_member (point, VaultMount.identity (row)); }
                    catch (Error e) { /* Keep the saved permission visible as unavailable. */ }
                }
            }
            if (boot == null) return choices;
            iter = new Mount.Iterator ();
            while (boot.next (iter, out row) == 0) {
                string root = row.target ();
                if (root == null || !root.has_prefix ("/") || system_mount (root) ||
                    row.network () || "_netdev" in (row.options () ?? "").split (",")) continue;
                unowned var mounted = live.find (root);
                if (mounted == null || mounted.network () || !local_type (mounted.fs_type () ?? "")) continue;
                var device = device_info (mounted);
                if (device == null || !device.crypt) continue;
                var identity = binding (mounted, device);
                if (identity == "" || !identity.validate () || !root.validate ()) continue;
                var m = inspect (File.new_for_path (root).get_uri (), {}, null, true);
                if (m.protected_id == identity && m.root == root && m.available)
                    choices.set_string_member (root, identity);
            }
            return choices;
        }

        private string registered_root (string path) {
            string root = "";
            foreach (string point in registered.get_members ())
                if (point.length > root.length && below (path, point)) root = point;
            return root;
        }

        private static bool on_network (Mount.Entry? entry) {
            return entry != null && (entry.network () ||
                entry.fs_type () in new string[] {"cifs", "smb3", "nfs", "nfs4"});
        }

        // Keep the lexical comparison independent of server access.
        // network_excluded checks both link targets with a shared deadline.
        public string? exclusion_path (string path) {
            var point = registered_root (path);
            if (point != "" && str (registered, point).has_prefix (NetworkShare.PREFIX)) return path;
            unowned var entry = nearest (live, path);
            if (on_network (entry)) return path;
            return resolved_path (path);
        }

        // Reuse lookups only within this inspection. The next check (e.g.
        // publishing a layout) must see a link that has been retargeted.
        private Gee.Map<string,string> targets = new Gee.HashMap<string,string> ();
        private int64 rule_budget = TimeSpan.SECOND;
        public bool unresolved_rules { get; private set; }

        private string? network_target (string root, string path, int mount_id) {
            string key = mount_id.to_string () + ":" + path;
            if (!targets.has_key (key)) {
                int64 start = get_monotonic_time ();
                string? target = rule_budget <= 0 ? null :
                    ShareRead.resolve_target (root, path, mount_id, (uint64) rule_budget);
                rule_budget -= get_monotonic_time () - start;
                targets[key] = target != null && target.validate () ? target : "";
            }
            return targets[key] == "" ? null : targets[key];
        }

        public bool network_excluded (string path, string[] rules, Json.Object? record,
                                      SourceMount? result = null) {
            if (rules.length == 0) return false;
            string root = registered_root (path);
            string grant = str (registered, root);
            unowned var entry = nearest (live, path);
            bool selected = grant.has_prefix (NetworkShare.PREFIX);
            if (!selected) {
                if (!on_network (entry)) return false;
                root = entry.target ();
            }
            var relevant = new Gee.TreeSet<string> ();
            foreach (var skip in rules) {
                if (!Path.is_absolute (skip)) continue;
                string dir = Filename.canonicalize (skip);
                if (below (dir, root)) relevant.add (dir);
            }
            // Direct cached files are checked by ShareRead. A named
            // reference can instead go straight to Xed, even on a share
            // that was never registered. Verify its destination as well.
            if (relevant.is_empty && (result != null ||
                (selected && record != null && str (record, "protected_id") == grant))) return false;
            if (!path.validate ()) return true;
            string folded = path.casefold ().normalize ();
            foreach (var dir in relevant)
                if (below (folded, dir.casefold ().normalize ())) return true;

            bool verified = entry != null && entry.target () == root &&
                (!selected || MountGrant.matches (grant, network_identity (entry), MountGroup.NETWORK));
            string? actual = verified ? network_target (root, path, entry.mount_id ()) : null;
            verified = actual != null && below (actual, root);
            if (verified) {
                string resolved = actual.casefold ().normalize ();
                foreach (var dir in relevant) {
                    if (below (resolved, dir.casefold ().normalize ())) return true;
                    string? target = network_target (root, dir, entry.mount_id ());
                    if (target == null) { verified = false; continue; }
                    string rule = target.casefold ().normalize ();
                    if (below (folded, rule) || below (resolved, rule)) return true;
                }
            }

            // An unreachable rule cannot authorize a new capture or a
            // deletion. Only continue a previously checked draft offline
            // under the exact same permission, path and exclusion set.
            var policy = new StringBuilder (grant);
            policy.append ("\n" + Uri.escape_string (path));
            foreach (var dir in relevant) policy.append ("\n" + Uri.escape_string (dir));
            string stamp = digest (policy.str);
            if (verified) {
                if (result != null) result.share_rules = stamp;
                return false;
            }
            unresolved_rules = true;
            if (result != null) result.offline_rules = true;
            return !selected || record == null || str (record, "protected_id") != grant ||
                str (record, "share_rules") != stamp;
        }

        public bool excluded_drive_path (string uri, string[] rules) {
            if (rules.length == 0 || !uri.has_prefix ("file:///") || registered.get_size () == 0)
                return false;
            string? path = File.new_for_uri (uri).get_path ();
            if (path == null) return true;
            foreach (string test in new string[] {path, exclusion_path (path) ?? path}) {
                string point = registered_root (test);
                if (point != "" && MountGrant.managed (str (registered, point)) &&
                    MountGrant.excluded (test, rules, this)) return true;
            }
            return false;
        }

        // realpath can preserve the caller's spelling on FAT and exFAT.
        // Compare both live names, since a remount or external replacement
        // can invalidate the device and inode saved with the draft.
        private static bool same_existing_file (string path, string dest) {
            Posix.Stat original, target;
            if (Posix.stat (path, out original) != 0) return false;
            if (Posix.stat (dest, out target) != 0) return false;
            return original.st_dev == target.st_dev && original.st_ino == target.st_ino;
        }

        // Save As may target a different file on the absent disk. Check both
        // its own fstab rule and the volume expected by the working document.
        public bool save_as_blocked (string uri, Json.Object d) {
            if (!uri.has_prefix ("file:///")) {
                string source = str (d, "source_uri");
                return source != "" && !source.has_prefix ("file:///") &&
                    (File.new_for_uri (uri).equal (File.new_for_uri (source)) ||
                     safe_location (uri, true) == safe_location (source, true));
            }
            string? dest = File.new_for_uri (uri).get_path ();
            if (dest == null) return true;
            string? actual = resolved_path (dest);
            var target = inspect (uri, {});
            if (actual == null || target.blocked) return true;
            string old = str (d, "source_uri");
            if (!old.has_prefix ("file:///")) return false;
            string? path = File.new_for_uri (old).get_path ();
            if (path == null) return false;
            // Saving a detached share draft to local storage must not
            // contact the old server to check for a hard link.
            if (str (d, "protected_id").has_prefix (NetworkShare.PREFIX)) {
                if (path == dest || path == actual) return true;
                unowned var entry = nearest (live, actual);
                if (entry != null && !entry.network () && !below (actual, str (d, "source_mount"))) return false;
            }
            if (path == dest || actual == resolved_path (path) || same_existing_file (path, dest))
                return flag (d, "detached") || MountGrant.managed (str (d, "protected_id")) ||
                    inspect (old, {}, d).blocked;
            string root = str (d, "source_mount");
            if (root == "" || !below (actual, root)) return false;
            // A separate nested volume can still be a valid explicit Save As
            // destination, even if recovery does not cover it (e.g. USB).
            if (target.root != root && below (target.root, root)) return false;
            return !target.available || !target.matches (d, false);
        }

        public SourceMount inspect (string uri, string[] excluded, Json.Object? record = null,
                                    bool preview = false) {
            var result = new SourceMount ();
            if (uri == "") {
                result.covered = true;
                return result;
            }
            if (!uri.has_prefix ("file:///")) return Remote.inspect (uri, excluded, record, remotes);
            if ((record != null && known_exclusion (record, excluded, this)) ||
                excluded_drive_path (uri, excluded)) return result;
            var path = File.new_for_uri (uri).get_path ();
            if (path == null || network_excluded (path, excluded, record, result)) return result;
            foreach (var skip in excluded)
                if (Path.is_absolute (skip) && below (path, Filename.canonicalize (skip))) return result;
            // Inspect known network paths from mount metadata alone.
            // The bounded reader verifies the actual path and mount ID.
            string saved = record == null ? "" : str (record, "protected_id");
            string old_root = record == null ? "" : str (record, "source_mount");
            string expected_root = registered_root (path);
            bool network = saved.has_prefix (NetworkShare.PREFIX) ||
                (expected_root != "" && str (registered, expected_root).has_prefix (NetworkShare.PREFIX));
            unowned var origin = nearest (live, path);
            string? actual;
            if (network) actual = path;
            else if (on_network (origin)) {
                actual = network_target (origin.target (), path, origin.mount_id ());
                if (actual != null && !below (actual, origin.target ())) actual = null;
            } else actual = resolved_path (path);
            foreach (var skip in excluded) {
                if (!Path.is_absolute (skip)) continue;
                string dir = Filename.canonicalize (skip);
                if (actual != null && below (actual, exclusion_path (dir) ?? dir)) return result;
            }

            // Preserve only previously covered work while its mount is absent
            // or replaced. No read of the file itself is permitted in that case.
            result.covered = record != null && str (record, "source_mount") != "";
            result.blocked = true;
            // Revocation ends capture immediately. Still verify identity
            // below so an attached file on the same disk can be saved.
            if (saved != "" && saved != str (registered, old_root))
                result.covered = false;
            // A missing fstab contributes no extra eligible disks. Only the
            // live table is required to verify the filesystem at this path.
            if (actual == null || live == null) return result;
            // A symlink within a bare nofail directory must not bypass its
            // missing mount by pointing back onto the root filesystem.
            if (actual != path) {
                unowned var expected = nearest (boot, path);
                if (expected != null && live.find (expected.target ()) == null) return result;
            }
            unowned var entry = nearest (live, actual);
            if (entry == null) return result;
            string root = entry.target ();
            result.root = root;
            if (!preview) {
                // Never let the exposed directory underneath a missing
                // volume (even a symlink out of it) become the source.
                foreach (string test in new string[] {path, actual}) {
                    var bound = registered_root (test);
                    if (bound != "" && root != bound && !below (root, bound)) return result;
                }
                if (saved != "" && root != old_root) return result;
            }
            string grant = str (registered, root);
            bool managed = MountGrant.managed (saved) || MountGrant.managed (grant);
            // A noauto mount can be selected explicitly. Its permission
            // never extends into the exposed directory of a missing mount.
            unowned var configured = nearest (boot, actual);
            if (configured != null && configured.target () != root &&
                below (configured.target (), root)) {
                if (!managed && !result.covered && saved == "" && bare_manual_file (configured, root, actual))
                    result.blocked = false;
                return result;
            }
            if (managed) {
                if (preview || grant == "" || (saved != "" && saved != grant)) return result;
                var kind = MountGrant.group (grant);
                if (kind == MountGroup.NETWORK && path != actual) return result;
                string identity = kind == MountGroup.NETWORK ? network_identity (entry) : removable_identity (entry);
                if (!MountGrant.matches (grant, identity, kind)) {
                    if (kind == MountGroup.NETWORK && saved == grant && root == old_root &&
                        actual == Path.build_filename (root, str (record, "source_relative_path")))
                        result.address_change = address_change (root);
                    return result;
                }
                if (result.offline_rules) return result;
                result.protected_id = grant;
                result.relative = actual == root ? "" : actual.substring (root.length + 1);
                result.fs = entry.fs_type ();
                if (result.network) result.mount_id = entry.mount_id ();
                else result.id = device_info (entry).id;
                if (record != null && !result.matches (record)) return result;
                result.blocked = false;
                result.available = true;
                result.covered = true;
                return result;
            }
            if (configured != null && configured.target () != root) configured = null;
            if (configured != null) {
                var flags = (configured.options () ?? "").split (",");
                if ("noauto" in flags || "_netdev" in flags || configured.network ()) {
                    result.blocked = result.covered || saved != "" || registered.has_member (root);
                    return result;
                }
            }
            string fs = entry.fs_type () ?? "";
            bool system = system_mount (root);
            if (root == "/tmp") {
                unowned var base_mount = live.find ("/");
                system = base_mount != null && entry.devno () == base_mount.devno ();
            }
            if (!system && vault_mount (entry)) {
                string permission = str (registered, root);
                if (actual == Path.build_filename (root, VaultMount.MARKER)) {
                    result.covered = false;
                    return result;
                }
                if (permission == "" && saved == "") {
                    result.blocked = old_root != "";
                    result.covered = false;
                    return result;
                }
                if (!permission.has_prefix (VaultMount.PREFIX) && !saved.has_prefix (VaultMount.PREFIX))
                    return result;
                string identity;
                try { identity = VaultMount.identity (entry); }
                catch (Error e) { return result; }
                // A revoked tab may still save to its verified original.
                if (permission == "") {
                    result.blocked = identity != saved;
                    return result;
                }
                if (identity != permission) return result;
                result.protected_id = identity;
                result.relative = actual == root ? "" : actual.substring (root.length + 1);
                result.fs = fs;
                if (record != null && !result.matches (record)) return result;
                result.blocked = false;
                result.available = true;
                result.covered = true;
                return result;
            }
            if ((!system && configured == null) || entry.network () || !local_type (fs)) {
                result.blocked = result.covered || saved != "" || registered.has_member (root);
                return result;
            }
            bool stacked = fs == "overlay" || fs == "ecryptfs";
            var device = stacked ? backing_device (entry) : device_info (entry);
            if (configured != null && device != null && !stacked) {
                string expected = expected_uuid (configured);
                if (expected != "" && device.id != "" && expected.ascii_casecmp (device.id) != 0)
                    return result;
            }
            if (!system && device != null && (device.unknown_mapper || (device.crypt && stacked))) {
                result.blocked = result.covered || saved != "" || registered.has_member (root);
                // The replacement cannot supply text. Keep only a previously
                // enrolled cache whose permission survived the check above.
                if (saved == "") result.covered = false;
                return result;
            }
            // Existing registrations still need their identity checks and
            // offline cache, including those made before this distinction.
            if (!system && device != null && device.crypt &&
                (saved != "" || registered.has_member (root) || !shares_system_container (device))) {
                result.protected_id = binding (entry, device);
                if (!preview && !registered.has_member (root)) {
                    // Unregistered data disks keep native editing and
                    // reference-only named layouts, including old records.
                    result.covered = false;
                    result.blocked = (old_root != "" && old_root != root) ||
                        (saved != "" && saved != result.protected_id);
                    return result;
                }
                if (result.protected_id == "" || (!preview && result.protected_id != str (registered, root)))
                    return result;
            } else if (!preview && (saved != "" || registered.has_member (root))) return result;
            if ((device != null && device.removable) ||
                (fs == "fuseblk" && (device == null || device.type_name != "ntfs")) ||
                (!system && !stacked && fs != "zfs" && device == null)) {
                result.blocked = result.covered || saved != "" || registered.has_member (root);
                return result;
            }
            result.relative = actual == root ? "" : actual.substring (root == "/" ? 1 : root.length + 1);
            result.fs = fs;
            if (device != null) {
                if (stacked) result.backing = device.id;
                else result.id = device.id;
            }
            if (record != null && !result.matches (record)) return result;
            result.blocked = false;
            result.available = true;
            result.covered = true;
            return result;
        }
    }
}

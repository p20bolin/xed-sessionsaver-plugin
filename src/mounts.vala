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
        public bool removable;
        public VolumeInfo (string id = "", string type_name = "", bool removable = false) {
            this.id = id;
            this.type_name = type_name;
            this.removable = removable;
        }
    }

    internal class SourceMount : Object {
        public string root = "";
        public string relative = "";
        public string fs = "";
        public string id = "";
        public string backing = "";
        public bool available;
        public bool covered;
        public bool blocked;
        public bool matches (Json.Object record, bool same_file = true) {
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
                                             "filesystem_uuid", "backing_uuid", "identity_unverifiable"}) {
                if (from != null && from.has_member (key)) to.set_member (key, from.get_member (key).copy ());
                else to.remove_member (key);
            }
        }
        public void remember (Json.Object record) {
            if (!available || root == "") return;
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
        private Gee.HashMap<string,VolumeInfo> volumes = new Gee.HashMap<string,VolumeInfo> ();

        public Mounts (string fstab = "/etc/fstab", string mountinfo = "/proc/self/mountinfo") {
            boot = Mount.Table.read (fstab);
            live = Mount.Table.read (mountinfo);
        }

        private unowned Mount.Entry? nearest (Mount.Table table, string path) {
            string dir = path;
            while (true) {
                unowned var entry = table.find (dir);
                if (entry != null || dir == "/") return entry;
                dir = Path.get_dirname (dir);
            }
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
            var disk = dev.get_parent_with_subsystem ("block", "disk") ?? dev;
            bool removable = dev.get_property ("ID_BUS") == "usb" ||
                disk.get_property ("ID_BUS") == "usb" ||
                disk.get_parent_with_subsystem ("usb", null) != null ||
                disk.get_sysfs_attr ("removable") == "1";
            var result = new VolumeInfo (dev.get_property ("ID_FS_UUID") ?? "",
                dev.get_property ("ID_FS_TYPE") ?? "", removable);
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

        // Save As may target a different file on the absent disk. Check both
        // its own fstab rule and the volume expected by the working document.
        public bool save_as_blocked (string uri, Json.Object d) {
            if (!uri.has_prefix ("file:///")) return false;
            string? dest = File.new_for_uri (uri).get_path ();
            if (dest == null) return true;
            string? actual = resolved_path (dest);
            var target = inspect (uri, {});
            if (actual == null || target.blocked) return true;
            string old = str (d, "source_uri");
            if (!old.has_prefix ("file:///")) return false;
            string? path = File.new_for_uri (old).get_path ();
            if (path == null) return false;
            if (path == dest || actual == resolved_path (path))
                return flag (d, "detached") || inspect (old, {}, d).blocked;
            string root = str (d, "source_mount");
            if (root == "" || !below (actual, root)) return false;
            // A separate nested volume can still be a valid explicit Save As
            // destination, even if recovery does not cover it (e.g. USB).
            if (target.root != root && below (target.root, root)) return false;
            return !target.available || !target.matches (d, false);
        }

        public SourceMount inspect (string uri, string[] excluded, Json.Object? record = null) {
            var result = new SourceMount ();
            if (uri == "") {
                result.covered = true;
                return result;
            }
            if (!uri.has_prefix ("file:///")) return result;
            var path = File.new_for_uri (uri).get_path ();
            if (path == null) return result;
            foreach (var skip in excluded)
                if (skip != "" && below (path, Filename.canonicalize (skip))) return result;
            var actual = resolved_path (path);
            foreach (var skip in excluded) {
                if (skip == "") continue;
                string dir = Filename.canonicalize (skip);
                if (actual != null && below (actual, resolved_path (dir) ?? dir)) return result;
            }

            // Preserve only previously covered work while its mount is absent
            // or replaced. No read of the file itself is permitted in that case.
            result.covered = record != null && str (record, "source_mount") != "";
            result.blocked = true;
            if (actual == null || live == null || boot == null) return result;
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
            unowned var configured = nearest (boot, actual);
            if (configured != null && configured.target () != root &&
                below (configured.target (), root)) return result; // unmounted child, including nofail
            if (configured != null && configured.target () != root) configured = null;
            if (configured != null) {
                var flags = (configured.options () ?? "").split (",");
                if ("noauto" in flags || "_netdev" in flags || configured.network ()) {
                    result.blocked = result.covered;
                    return result;
                }
            }
            string fs = entry.fs_type () ?? "";
            bool system = root == "/" || root == "/home" || root == Environment.get_home_dir ();
            if (root == "/tmp") {
                unowned var base_mount = live.find ("/");
                system = base_mount != null && entry.devno () == base_mount.devno ();
            }
            if ((!system && configured == null) || entry.network () || !local_type (fs)) {
                result.blocked = result.covered;
                return result;
            }
            bool stacked = fs == "overlay" || fs == "ecryptfs";
            var device = stacked ? backing_device (entry) : device_info (entry);
            if (configured != null && device != null && !stacked) {
                string expected = expected_uuid (configured);
                if (expected != "" && device.id != "" && expected.ascii_casecmp (device.id) != 0)
                    return result;
            }
            if ((device != null && device.removable) ||
                (fs == "fuseblk" && (device == null || device.type_name != "ntfs")) ||
                (!system && !stacked && fs != "zfs" && device == null)) {
                result.blocked = result.covered;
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

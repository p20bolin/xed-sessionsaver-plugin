// SPDX-FileCopyrightText: 2026 Peter Bolin
// SPDX-License-Identifier: GPL-3.0-only
namespace SessionSaverPlugin {
    internal enum MountGroup { PROTECTED, REMOVABLE, NETWORK }

    // A proposal is short lived. Compare it again under the writer lock
    // after the user has checked the source and the two addresses.
    internal class AddressChange : Object {
        public const string STATUS = "address changed";
        public string root;
        public string grant;
        public string previous;
        public string current;
        public int mount_id;

        public bool matches (AddressChange? other) {
            return other != null && root == other.root && grant == other.grant &&
                previous == other.previous && current == other.current && mount_id == other.mount_id;
        }
    }

    // Match only kernel SMB and NFS mounts. Never store mount options,
    // passwords, arbitrary URIs, or a marker on the server.
    internal class NetworkShare : Object {
        public const string PREFIX = "network:";
        // Missing, ambiguous and nonnumeric addresses cannot be confirmed.
        public static string address (Mount.Entry entry) {
            string value = "";
            foreach (string option in (entry.options () ?? "").split (",")) {
                if (!option.has_prefix ("addr=")) continue;
                if (value != "") return "";
                value = option.substring (5);
                if (new InetAddress.from_string (value) == null) return "";
            }
            return value;
        }

        // The original grant includes addr=. Substituting just that
        // field must reproduce the entire original fingerprint.
        public static string identity (Mount.Entry entry, string? original_address = null) {
            string fs = entry.fs_type () ?? "";
            string source = entry.source () ?? "";
            string subtree = entry.fs_root () ?? "";
            bool smb = fs == "cifs" || fs == "smb3";
            if ((!smb && fs != "nfs" && fs != "nfs4") || entry.mount_id () <= 0 ||
                !source.validate () || !subtree.validate () || !subtree.has_prefix ("/")) return "";
            foreach (string mark in new string[] {"@", "\\", "\n", "\r", "\t", "?", "#", ";", "=", "%"})
                if (source.contains (mark)) return "";
            if (source.length < 3) return "";
            int split = smb ? source.index_of_char ('/', 2) : source.index_of (":/");
            if (smb && (!source.has_prefix ("//") || split <= 2 || split == source.length - 1)) return "";
            if (!smb && split <= 0) return "";
            string host = smb ? source.substring (2, split - 2) : source.substring (0, split);
            if (host.contains ("/") || host.contains (" ") || (host.contains (":") &&
                !(host.has_prefix ("[") && host.has_suffix ("]")))) return "";
            string name = source.substring (smb ? split : split + 1);
            if (Filename.canonicalize (name) != name || name.has_prefix ("//")) return "";
            // Include the endpoint, account context and subdirectory when the
            // kernel exposes them. Never copy the entire option string.
            var options = new Gee.TreeSet<string> ();
            foreach (string option in (entry.options () ?? "").split (",")) {
                if (option == "multiuser") return "";
                if (original_address != null && option.has_prefix ("addr=")) {
                    options.add ("addr=" + original_address);
                    continue;
                }
                foreach (string key in new string[] {"username=", "domain=", "sec=", "port=", "addr=", "prefixpath=", "cruid="})
                    if (option.has_prefix (key)) options.add (option);
            }
            var hash = new Checksum (ChecksumType.SHA256);
            foreach (string part in new string[] {fs, source, subtree}) {
                hash.update (part.data, part.length);
                hash.update ({0}, 1);
            }
            foreach (string opt in options) {
                hash.update (opt.data, opt.length);
                hash.update ({0}, 1);
            }
            return hash.get_string () + ":" + source;
        }

        public static string describe (string id) {
            int offset = (id.has_prefix (PREFIX) ? PREFIX.length + 37 : 0) + 65;
            if (id.length <= offset) return "";
            return id.substring (offset);
        }
    }

    // A hard mount can leave a kernel read pending after connectivity
    // disappears. Bound the wait for recovery, with at most one outstanding
    // read per mount. Late results cannot modify the tab or its checkpoint.
    internal class ShareRead : Object {
        private static Gee.HashSet<string>? busy;
        public string status = "unavailable";
        public uint8[] bytes;
        public Posix.Stat info;
        public string? etag;

        private string? target;

        // Resolve a document or rule inside the verified share without letting a
        // stalled realpath() tie up the catalog worker. Use the same cap as
        // content reads. The thread owns copies of all its inputs.
        public static string? resolve_target (string root, string path, int mount_id, uint64 timeout) {
            var result = run (root, path, mount_id, 0, timeout, true);
            return result == null ? null : result.target;
        }

        public static ShareRead? fetch (string root, string path, int mount_id, int limit) {
            return run (root, path, mount_id, limit, 5 * TimeSpan.SECOND, false);
        }

        private static ShareRead? run (string root, string path, int mount_id, int limit,
                                       uint64 timeout, bool resolve_only) {
            lock (busy) {
                if (busy == null) busy = new Gee.HashSet<string> ();
                if (busy.size >= 4 || !busy.add (root)) return null;
            }
            var queue = new AsyncQueue<ShareRead> ();
            new Thread<void*> ("xed-share-read", () => {
                var result = new ShareRead ();
                try {
                    if (resolve_only) {
                        int fd = Posix.open (root, Posix.O_RDONLY | Posix.O_DIRECTORY | Posix.O_CLOEXEC | Posix.O_NOFOLLOW);
                        if (fd >= 0) {
                            try {
                                if (VaultMount.mount_id (fd) == mount_id) result.target = resolved_path (path);
                            } finally { Posix.close (fd); }
                        }
                    } else result.read (path, mount_id, limit);
                } catch (Error e) { result.status = "unavailable"; }
                lock (busy) { busy.remove (root); }
                queue.push (result);
                return null;
            });
            return queue.timeout_pop (timeout);
        }

        private void read (string path, int mount_id, int limit) throws Error {
            // Require a direct path within the selected tree. Check the
            // descriptor's actual mount before reading even a single byte.
            string? actual = resolved_path (path);
            if (actual == null || actual != path) return;
            int fd = Posix.open (path, Posix.O_RDONLY | Posix.O_NONBLOCK | Posix.O_NOFOLLOW | Posix.O_CLOEXEC);
            if (fd < 0) {
                if (Posix.errno == Posix.EACCES) status = "unreadable";
                return;
            }
            try {
                if (VaultMount.mount_id (fd) != mount_id || Posix.fstat (fd, out info) != 0 ||
                    !Posix.S_ISREG (info.st_mode)) return;
                if (info.st_size > limit) { status = "over size limit"; return; }
                var input = new ByteArray ();
                uint8[] block = new uint8[65536];
                while (true) {
                    ssize_t n = Posix.read (fd, block, block.length);
                    if (n < 0 && Posix.errno == Posix.EINTR) continue;
                    if (n < 0 || n > limit - (int) input.len) return;
                    if (n == 0) break;
                    input.append (block[0:(int) n]);
                }
                etag = File.new_for_path (path).query_info ("etag::value", FileQueryInfoFlags.NONE).get_etag ();
                Posix.Stat after;
                if (Posix.stat (path, out after) != 0 || info.st_dev != after.st_dev ||
                    info.st_ino != after.st_ino || input.len != info.st_size || info.st_size != after.st_size ||
                    info.st_mtim.tv_sec != after.st_mtim.tv_sec || info.st_mtim.tv_nsec != after.st_mtim.tv_nsec)
                    return;
                input.append ({0});
                bytes = input.steal ();
                bytes.length--;
                status = "available";
            } finally { Posix.close (fd); }
        }
    }
}

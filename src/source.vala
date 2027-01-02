// SPDX-FileCopyrightText: 2021-2022 Nicola Tudino
// SPDX-FileCopyrightText: 2026 Peter Bolin
// SPDX-License-Identifier: GPL-3.0-only
// Based on SessionSaver and Restore Tabs. Modified since 2026 in this fork.

namespace SessionSaverPlugin {

    internal class Disk : Object {
        public string status = "unknown";
        public string? text;
        public string raw_hash = "";
        public string device = "";
        public string inode = "";
        public string? etag;
        public int64 size;
        public int64 mtime;
        public bool bom;
        public bool can_recreate;
        public bool identity_changed;
        public bool allowed;
        public string newline = "LF";
        public SourceMount mount;
        private int limit;
        public Disk (Json.Object d, string[] excluded, Mounts? mounts = null, int limit = LAYOUT_LIMIT) {
            this.limit = limit;
            string uri = str (d, "source_uri");
            mount = (mounts ?? new Mounts ()).inspect (uri, excluded, d);
            allowed = mount.covered;
            if (uri == "") { status = "none"; return; }
            if (!mount.available) { status = mount.unavailable_status; return; }
            var file = File.new_for_uri (uri);
            if (mount.remote) {
                try {
                    var data = Remote.read (file, limit, out etag);
                    decode (data, d);
                } catch (IOError.MESSAGE_TOO_LARGE e) { status = "over size limit"; }
                  catch (IOError.NOT_FOUND e) { status = "missing"; }
                  catch (IOError.PERMISSION_DENIED e) { status = "unreadable"; }
                  catch (Error e) { status = "unavailable"; }
                return;
            }
            string path = file.get_path ();
            if (mount.network) {
                var read = ShareRead.fetch (mount.root, path, mount.mount_id, limit);
                status = read == null ? "unavailable" : read.status;
                if (status == "available") {
                    device = ((uint64) read.info.st_dev).to_string ();
                    inode = ((uint64) read.info.st_ino).to_string ();
                    identity_changed = str (d, "source_inode") != "" && inode != str (d, "source_inode");
                    mtime = (int64) read.info.st_mtim.tv_sec * 1000000 + read.info.st_mtim.tv_nsec / 1000;
                    etag = read.etag;
                    decode (read.bytes, d);
                }
                if (status != "available") {
                    mount.available = false;
                    mount.blocked = true;
                    // A failed first read never establishes a new association.
                    if (!d.has_member ("protected_id")) allowed = false;
                }
                return;
            }
            Posix.Stat st;
            if (Posix.stat (path, out st) != 0) {
                int err = Posix.errno;
                if (err == Posix.ENOENT) {
                    status = "missing";
                    if (Posix.stat (Path.get_dirname (path), out st) == 0 && Posix.S_ISDIR (st.st_mode)) {
                        device = ((uint64) st.st_dev).to_string ();
                        // A newly discovered path alone is not proof a
                        // previously associated source lived on this mount.
                        can_recreate = str (d, "source_mount") != "" ||
                            (str (d, "source_device") != "" && str (d, "source_device") == device);
                    }
                } else status = err == Posix.EACCES ? "unreadable" : "unavailable";
                return;
            }
            if (!Posix.S_ISREG (st.st_mode)) { status = "unreadable"; return; }
            device = ((uint64) st.st_dev).to_string ();
            inode = ((uint64) st.st_ino).to_string ();
            identity_changed = str (d, "source_inode") != "" && inode != str (d, "source_inode");
            mtime = (int64) st.st_mtim.tv_sec * 1000000 + st.st_mtim.tv_nsec / 1000;
            size = st.st_size;
            if (size > limit) { status = "over size limit"; return; }
            try {
                uint8[] data;
                file.load_contents (null, out data, out etag);
                decode (data, d);
            } catch (Error e) { status = "unreadable"; }
        }
        private void decode (uint8[] data, Json.Object d) {
            try {
                size = data.length;
                if (size > limit) { status = "over size limit"; return; }
                raw_hash = Checksum.compute_for_data (ChecksumType.SHA256, data);
                string charset = str (d, "encoding");
                if (charset == "") charset = "UTF-8";
                size_t written;
                string decoded = convert ((string) data, data.length, "UTF-8", charset, null, out written);
                if (decoded.length != written || !decoded.validate ()) { status = "unreadable"; return; }
                bom = decoded.has_prefix ("\ufeff");
                if (bom && !flag (d, "bom_in_buffer")) decoded = decoded.substring (3);
                if (decoded.contains ("\r\n")) newline = "CRLF";
                else if (decoded.contains ("\r")) newline = "CR";
                // GtkSourceView 4 keeps CRLF pairs in the buffer and hides only
                // one final line ending when implicit-trailing-newline is set.
                if (flag (d, "implicit_newline")) {
                    if (decoded.has_suffix ("\r\n")) decoded = decoded.substring (0, decoded.length - 2);
                    else if (decoded.has_suffix ("\n") || decoded.has_suffix ("\r"))
                        decoded = decoded.substring (0, decoded.length - 1);
                }
                if (decoded.length > limit) { status = "over size limit"; return; }
                text = decoded;
                status = "available";
            } catch (Error e) { status = "unreadable"; }
        }
        // A previously covered source can exceed a newly lowered limit.
        // Verify the original bytes for native Save without capturing or
        // decoding the file, and reject a replacement during the read.
        public static bool matches_source (Json.Object d) {
            string? path = File.new_for_uri (str (d, "source_uri")).get_path ();
            string expected = str (d, "source_sha256");
            if (path == null || expected == "") return false;
            int fd = Posix.open (path, Posix.O_RDONLY | Posix.O_NONBLOCK | Posix.O_CLOEXEC);
            if (fd < 0) return false;
            try {
                Posix.Stat start, end;
                if (Posix.fstat (fd, out start) != 0 || !Posix.S_ISREG (start.st_mode) ||
                    (d.has_member ("source_size") && start.st_size != num (d, "source_size"))) return false;
                var hash = new Checksum (ChecksumType.SHA256);
                var block = new uint8[64 * 1024];
                int64 total = 0;
                while (true) {
                    ssize_t n = Posix.read (fd, block, block.length);
                    if (n < 0 && Posix.errno == Posix.EINTR) continue;
                    if (n < 0 || total + n > start.st_size) return false;
                    if (n == 0) break;
                    total += n;
                    hash.update (block, (size_t) n);
                }
                if (total != start.st_size || hash.get_string () != expected) return false;
                if (Posix.stat (path, out end) != 0) return false;
                return start.st_dev == end.st_dev &&
                    start.st_ino == end.st_ino && start.st_size == end.st_size &&
                    start.st_ctim.tv_sec == end.st_ctim.tv_sec && start.st_ctim.tv_nsec == end.st_ctim.tv_nsec;
            } finally { Posix.close (fd); }
        }

        // Keep a descriptor open through Xed’s async save so a normal
        // unmount cannot expose the bare directory during the handoff.
        // Recheck both the mounted volume and the bytes after pinning.
        public int pin_for_save (Json.Object d, string[] filters, Mounts mounts) throws Error {
            string? path = File.new_for_uri (str (d, "source_uri")).get_path ();
            if (path == null || status != "available" || !mount.available)
                throw new IOError.FAILED (_ ("Source unavailable."));
            // Holding the file itself open can prevent SMB rename on save.
            // Pin the share via its directory. ShareRead verifies the file
            // descriptor, mount and bytes separately before handing off.
            int fd = mount.network ?
                Posix.open (Path.get_dirname (path), Posix.O_RDONLY | Posix.O_CLOEXEC | Posix.O_DIRECTORY) :
                Posix.open (path, Posix.O_RDONLY | Posix.O_CLOEXEC | Posix.O_NONBLOCK);
            if (fd < 0) throw new IOError.FAILED (_ ("Cannot open the original file."));
            Posix.Stat pinned;
            var current = new Disk (d, filters, mounts, limit);
            if (Posix.fstat (fd, out pinned) != 0 ||
                (mount.network && (VaultMount.mount_id (fd) != mount.mount_id ||
                                   current.mount.mount_id != mount.mount_id)) ||
                ((uint64) pinned.st_dev).to_string () != device ||
                (!mount.network && (!Posix.S_ISREG (pinned.st_mode) || ((uint64) pinned.st_ino).to_string () != inode)) ||
                current.status != "available" || current.device != device || current.inode != inode ||
                current.raw_hash != raw_hash || current.etag != etag) {
                Posix.close (fd);
                throw new IOError.BUSY (_ ("Source changed again. Retry to review the new version."));
            }
            return fd;
        }

        // Pin the parent before the final check. A disappearing mount cannot
        // redirect exclusive creation into its newly exposed mount directory.
        public void write_original (Json.Object d, string[] filters, uint8[] bytes,
                                    bool create, Mounts? mounts = null, bool backup = false,
                                    Cancellable? connection = null) throws Error {
            if (mount.remote) {
                var current = new Disk (d, filters, mounts, limit);
                if (create || !current.mount.remote || current.status != "available" ||
                    current.mount.remote_consent_id != mount.remote_consent_id ||
                    current.raw_hash != raw_hash || current.etag != etag)
                    throw new IOError.BUSY (_ ("Remote source changed or disconnected. Retry to review the current version."));
                if (connection == null || connection.is_cancelled ())
                    throw new IOError.BUSY (_ ("Remote connection changed. Check the account and retry."));
                Remote.replace (File.new_for_uri (str (d, "source_uri")), bytes, etag, backup);
                return;
            }
            string? path = File.new_for_uri (str (d, "source_uri")).get_path ();
            if (path == null || !mount.available)
                throw new IOError.FAILED (_ ("Source unavailable."));
            string parent = Path.get_dirname (path);
            int fd = Posix.open (parent, Posix.O_DIRECTORY | Posix.O_RDONLY | Posix.O_CLOEXEC);
            if (fd < 0) throw new IOError.FAILED (_ ("Cannot open the original directory."));
            try {
                var current = new Disk (d, filters, mounts, limit);
                Posix.Stat pinned, live;
                if (Posix.fstat (fd, out pinned) != 0)
                    throw new IOError.FAILED (_ ("Cannot inspect the original directory."));
                if (mount.network && (VaultMount.mount_id (fd) != mount.mount_id ||
                        current.mount.mount_id != mount.mount_id))
                    throw new IOError.BUSY (_ ("Network mount changed. Check the connection and retry."));
                if (Posix.stat (parent, out live) != 0 || pinned.st_dev != live.st_dev ||
                    pinned.st_ino != live.st_ino ||
                    !current.mount.available || current.device != device ||
                    (create ? !current.can_recreate : (current.status != "available" ||
                    current.raw_hash != raw_hash || current.inode != inode || current.etag == null)))
                    throw new IOError.BUSY (_ ("Source changed again. Retry to review the new version."));
                var target = File.new_for_path ("/proc/self/fd/%d/%s".printf (fd, Path.get_basename (path)));
                if (create) {
                    var stream = target.create (FileCreateFlags.PRIVATE);
                    stream.write_all (bytes, null);
                    stream.close ();
                } else {
                    target.replace_contents (bytes, current.etag, backup, FileCreateFlags.NONE, null);
                }
            } finally { Posix.close (fd); }
        }
        public void establish (Json.Object d, string? loaded) {
            mount.remember (d);
            // GtkSourceView can expose the UTF-8 BOM as a buffer character.
            // Retain the representation actually loaded for future comparisons.
            if (bom && text != null && loaded != null && loaded == "\ufeff" + text) {
                text = loaded;
                d.set_boolean_member ("bom_in_buffer", true);
            }
            d.set_string_member ("source_status", status);
            d.set_string_member ("source_device", device);
            d.set_string_member ("source_inode", inode);
            d.set_int_member ("source_size", size);
            d.set_int_member ("source_mtime_us", mtime);
            d.set_boolean_member ("bom", bom);
            d.set_boolean_member ("uncertain", text == null || loaded == null || loaded != text);
            if (text != null && loaded == text) d.set_string_member ("source_sha256", raw_hash);
        }
        public string compare (Json.Object d, string? original, string? draft) {
            if (status != "available" || draft == null) return status;
            if (text == draft) return "clean";
            if (flag (d, "uncertain") || original == null || original != text ||
                (str (d, "source_sha256") != "" && raw_hash != str (d, "source_sha256"))) return "conflict";
            return "modified";
        }
    }

    // An excluded reference never enters the editor. Accessible references
    // use Xed's loader directly, without copying their contents into Disk.
    internal string reference_status (string uri, string[] filters, Mounts mounts) {
        string? safe = safe_location (uri);
        if (safe == null || explicitly_excluded (safe, filters, mounts)) return "omitted";
        if (safe.has_prefix ("file:///") && mounts.inspect (safe, {}).blocked) return "unavailable";
        return file_status (File.new_for_uri (safe));
    }

    // Let Xed detect the encoding of a clean file. A metadata query also
    // avoids reading an entire oversized reference into the restore plan.
    internal string file_status (File file) {
        var stop = new Cancellable ();
        var timer = new TimeoutSource (3000);
        timer.set_callback (() => { stop.cancel (); return false; });
        timer.attach (null);
        try {
            var info = file.query_info ("standard::type,access::can-read", FileQueryInfoFlags.NONE, stop);
            if (info.get_file_type () != FileType.REGULAR ||
                (info.has_attribute ("access::can-read") && !info.get_attribute_boolean ("access::can-read")))
                return "unreadable";
            return "available";
        } catch (IOError.NOT_FOUND e) { return "missing"; }
          catch (IOError.PERMISSION_DENIED e) { return "unreadable"; }
          catch (Error e) { return "unavailable"; }
        finally { timer.destroy (); }
    }

    internal void import_legacy (Catalog c, Variant saved, string[] uris, string[] excluded,
                                 Mounts? table = null, int limit = LAYOUT_LIMIT) throws Error {
        if (flag (c.root, "imported")) return;
        var mounts = table ?? new Mounts ();
        foreach (Variant list in saved) {
            string[] items = list.dup_strv ();
            if (items.length > 1 && items[0] != "") import_list (c, items[0], items[1:items.length], excluded, mounts, limit);
        }
        import_list (c, "", uris, excluded, mounts, limit);
        c.root.set_boolean_member ("imported", true);
    }
    private void import_list (Catalog c, string name, string[] uris, string[] excluded, Mounts mounts, int limit) throws Error {
        var s = session (name == "" ? uuid () : "", name);
        foreach (var uri in uris) {
            if (uri == "") continue;
            if (num (c.root, "version") == 2) {
                var tab = new LayoutTab (document (uri, ""), "", false, false, false, limit);
                tab.classify (mounts, excluded);
                if (tab.kind == Coverage.OMITTED ||
                    (!named (s) && tab.kind == Coverage.REFERENCE)) continue;
                var ref_doc = tab.reference ();
                if (tab.kind == Coverage.COVERED && str (ref_doc, "source_status") == "available" &&
                    !File.new_for_uri (tab.location).query_exists ())
                    ref_doc.set_string_member ("source_status", "missing");
                docs (s).add_object_element (ref_doc);
                continue;
            }
            var location = mounts.inspect (uri, excluded);
            if (!location.available) continue;
            var f = File.new_for_uri (uri);
            var d = document (uri, f.get_basename () ?? uri);
            location.remember (d);
            if (!f.query_exists ()) d.set_string_member ("source_status", "missing");
            docs (s).add_object_element (d);
        }
        if (docs (s).get_length () > 0) c.put (s, 0);
    }
}

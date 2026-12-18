// SPDX-License-Identifier: GPL-3.0-only
// Based on SessionSaver and Restore Tabs, copyright 2021 Nicola Tudino.

namespace SessionSaverPlugin {

    internal bool below (string path, string root) {
        return path == root || path.has_prefix (root == "/" ? "/" : root + "/");
    }
    // Only local system/home volumes. A native GFile can still be a vault or network mount.
    internal bool permitted (string uri, string[] excluded) {
        if (uri == "") return true;
        var f = File.new_for_uri (uri);
        var path = f.get_path ();
        if (!f.is_native () || path == null || !uri.has_prefix ("file:///")) return false;
        string? actual = Posix.realpath (path);
        if (actual == null) {
            if (FileUtils.test (path, FileTest.IS_SYMLINK)) return false;
            actual = path;
        }
        foreach (var skip in excluded) {
            if (skip == "") continue;
            string dir = Filename.canonicalize (skip);
            if (below (path, dir) || below (actual, Posix.realpath (dir) ?? dir)) return false;
        }
        var m = new UnixMountEntry.@for (actual);
        if (m == null) return false;
        string root = m.get_mount_path ();
        if (root != "/" && root != "/home" && root != Environment.get_home_dir ()) {
            Posix.Stat system, temp;
            if (root != "/tmp") return false;
            if (Posix.stat ("/", out system) != 0) return false;
            if (Posix.stat (root, out temp) != 0 || temp.st_dev != system.st_dev) return false;
        }
        switch (m.get_fs_type ()) {
            case "ext2": case "ext3": case "ext4": case "btrfs": case "xfs":
            case "zfs": case "ecryptfs": case "overlay": case "f2fs": return true;
            default: return false;
        }
    }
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
        public Disk (Json.Object d, string[] excluded) {
            string uri = str (d, "source_uri");
            allowed = permitted (uri, excluded);
            if (uri == "") { status = "none"; return; }
            if (!allowed) { status = "unavailable"; return; }
            var file = File.new_for_uri (uri);
            string path = file.get_path ();
            Posix.Stat st;
            if (Posix.stat (path, out st) != 0) {
                int err = Posix.errno;
                if (err == Posix.ENOENT) {
                    status = "missing";
                    if (Posix.stat (Path.get_dirname (path), out st) == 0) {
                        device = ((uint64) st.st_dev).to_string ();
                        can_recreate = device == str (d, "source_device");
                        if (!can_recreate && str (d, "source_device") != "") status = "unavailable";
                    }
                } else status = err == Posix.EACCES ? "unreadable" : "unavailable";
                return;
            }
            if (!Posix.S_ISREG (st.st_mode)) { status = "unreadable"; return; }
            device = ((uint64) st.st_dev).to_string ();
            inode = ((uint64) st.st_ino).to_string ();
            identity_changed = str (d, "source_device") != "" &&
                (device != str (d, "source_device") || inode != str (d, "source_inode"));
            mtime = (int64) st.st_mtim.tv_sec * 1000000 + st.st_mtim.tv_nsec / 1000;
            try {
                uint8[] data;
                file.load_contents (null, out data, out etag);
                size = data.length;
                raw_hash = Checksum.compute_for_data (ChecksumType.SHA256, data);
                string charset = str (d, "encoding");
                if (charset == "") charset = "UTF-8";
                size_t written;
                string decoded = convert ((string) data, data.length, "UTF-8", charset, null, out written);
                if (decoded.length != written || !decoded.validate ()) { status = "unreadable"; return; }
                bom = decoded.has_prefix ("\ufeff");
                if (bom) decoded = decoded.substring (3);
                if (decoded.contains ("\r\n")) newline = "CRLF";
                else if (decoded.contains ("\r")) newline = "CR";
                // GtkSourceView 4 keeps CRLF pairs in the buffer and hides only
                // one final line ending when implicit-trailing-newline is set.
                if (flag (d, "implicit_newline")) {
                    if (decoded.has_suffix ("\r\n")) decoded = decoded.substring (0, decoded.length - 2);
                    else if (decoded.has_suffix ("\n") || decoded.has_suffix ("\r"))
                        decoded = decoded.substring (0, decoded.length - 1);
                }
                text = decoded;
                status = "available";
            } catch (Error e) { status = "unreadable"; }
        }
        public void establish (Json.Object d, string? loaded) {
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
        public string export_merge (Store store, Json.Object d, string? original, string draft) throws Error {
            string folder = store.path + "/merge-" + uuid ();
            private_dir (folder);
            string name = Path.get_basename (str (d, "display_name"));
            if (name.length > 200 || name == "/") name = "document";
            string prefix = folder + "/" + name;
            if (original != null) durable (prefix + ".base", original);
            durable (prefix + ".recovered", draft);
            if (text != null) durable (prefix + ".current", text);
            return folder;
        }
    }

    internal void import_legacy (Catalog c, Variant saved, string[] uris, string[] excluded) throws Error {
        if (flag (c.root, "imported")) return;
        foreach (Variant list in saved) {
            string[] items = list.dup_strv ();
            if (items.length > 1 && items[0] != "") import_list (c, items[0], items[1:items.length], excluded);
        }
        import_list (c, "", uris, excluded);
        c.root.set_boolean_member ("imported", true);
    }
    private void import_list (Catalog c, string name, string[] uris, string[] excluded) throws Error {
        var s = session (name == "" ? uuid () : "", name);
        foreach (var uri in uris) {
            if (uri == "" || !permitted (uri, excluded)) continue;
            var f = File.new_for_uri (uri);
            var d = document (uri, f.get_basename () ?? uri);
            if (!f.query_exists ()) d.set_string_member ("source_status", "missing");
            docs (s).add_object_element (d);
        }
        if (docs (s).get_length () > 0) c.put (s, 0);
    }
}

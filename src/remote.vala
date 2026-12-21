// SPDX-License-Identifier: GPL-3.0-only
namespace SessionSaverPlugin {
    // Remote grants cover direct children of one folder. Keep the connection
    // root as well: mounting a different share over the same URI is not consent.
    internal class Remote : Object {
        private const string PREFIX = "remote:";

        // Login names belong only to encrypted grants and working copies.
        // Compare both round trips so the only difference from a sanitized
        // reference is the account, never a password or a hidden parameter.
        private static bool valid_address (string uri) {
            var safe = safe_location (uri);
            if (safe == null) return false;
            if (uri == safe) return true;
            try {
                var parsed = Uri.parse (uri, UriFlags.ENCODED_PATH |
                    UriFlags.HAS_PASSWORD | UriFlags.HAS_AUTH_PARAMS);
                var user = parsed.get_user ();
                if (user == null || user.strip () == "" || parsed.get_password () != null ||
                    parsed.get_auth_params () != null || parsed.get_query () != null ||
                    parsed.get_fragment () != null) return false;
                foreach (var separator in new string[] {":", ";", "/", "\\", "\r", "\n", "\t", "%", "="})
                    if (user.contains (separator)) return false;
                return parsed.to_string () == uri && parsed.to_string_partial (UriHideFlags.USERINFO) == safe;
            } catch (UriError e) { return false; }
        }

        // Unlike a layout reference, a writable identity must survive a
        // round-trip unchanged. Never strip credentials and then authorize
        // a different URI, or conflate escaped separators and dot segments.
        public static string? folder (string uri) {
            if (!(uri.has_prefix ("dav://") || uri.has_prefix ("davs://") ||
                  uri.has_prefix ("sftp://") || uri.has_prefix ("smb://")) ||
                !valid_address (uri) || uri.has_suffix ("/")) return null;
            int slash = uri.index_of_char ('/', uri.index_of ("://") + 3);
            if (slash < 0) return null;
            foreach (var part in uri.substring (slash + 1).split ("/")) {
                string? decoded = Uri.unescape_string (part, "/\\");
                if (decoded == null || decoded == "" || decoded == "." || decoded == ".." ||
                    decoded.contains ("\n") || decoded.contains ("\r")) return null;
            }
            return uri.substring (0, uri.last_index_of_char ('/') + 1);
        }

        // Ask the desktop for an existing mount. Never start a connection
        // or request credentials from a checkpoint, manager or retry.
        public static string? connection (string parent) {
            if (folder (parent + "file") != parent) return null;
            var cancel = new Cancellable ();
            var timer = deadline (cancel);
            try {
                var file = File.new_for_uri (parent);
                if (file.is_native ()) return null;
                var root = file.find_enclosing_mount (cancel).get_root ().get_uri ();
                if (!valid_address (root)) return null;
                if (!root.has_suffix ("/")) root += "/";
                return parent.has_prefix (root) ? root : null;
            } catch (Error e) { return null; }
            finally { timer.destroy (); }
        }

        public static string grant (string root) {
            return PREFIX + uuid () + ":" + root;
        }
        public static bool matches (string id, string? root) {
            return root != null && id.has_prefix (PREFIX) &&
                id.length == PREFIX.length + 37 + root.length &&
                Uuid.string_is_valid (id.substring (PREFIX.length, 36)) && id.has_suffix (":" + root);
        }
        public static bool authorized (Json.Object d, Json.Object grants) {
            string uri = str (d, "source_uri");
            string? parent = folder (uri);
            string id = str (d, "protected_id");
            return parent != null && id.has_prefix (PREFIX) && id == str (grants, parent) &&
                parent == str (d, "source_mount") && uri.substring (parent.length) == str (d, "source_relative_path");
        }
        public static SourceMount inspect (string uri, string[] excluded, Json.Object? record, Json.Object grants) {
            var result = new SourceMount ();
            var parent = folder (uri);
            if (parent == null || !grants.has_member (parent) || explicitly_excluded (uri, excluded)) return result;
            result.root = parent;
            result.relative = uri.substring (parent.length);
            result.protected_id = str (grants, parent);
            result.fs = Uri.parse_scheme (uri);
            if (record != null && !result.matches (record)) {
                result.blocked = true;
                return result;
            }
            result.available = matches (result.protected_id, connection (parent));
            result.blocked = !result.available;
            // Only continue a known working copy when the connection is gone.
            result.covered = result.available || (record != null && authorized (record, grants));
            return result;
        }

        private static TimeoutSource deadline (Cancellable cancel) {
            var timer = new TimeoutSource (5000);
            timer.set_callback (() => { cancel.cancel (); return false; });
            timer.attach (null);
            return timer;
        }

        // Never trust a remote Content-Length to bound allocations. Compare
        // version tags around the read and check the full bytes again on Save.
        public static uint8[] read (File file, int limit, out string? tag) throws Error {
            tag = null;
            var cancel = new Cancellable ();
            var timer = deadline (cancel);
            try {
                var info = file.query_info ("standard::type,standard::size,etag::value",
                                            FileQueryInfoFlags.NOFOLLOW_SYMLINKS, cancel);
                if (info.get_file_type () != FileType.REGULAR)
                    throw new IOError.NOT_REGULAR_FILE ("Expected a regular file.");
                if (info.get_size () > limit) throw new IOError.MESSAGE_TOO_LARGE ("Over size limit.");
                var stream = file.read (cancel);
                var bytes = new ByteArray ();
                var chunk = new uint8[65536];
                while (true) {
                    ssize_t n = stream.read (chunk, cancel);
                    if (n == 0) break;
                    if (n > limit - (int) bytes.len) throw new IOError.MESSAGE_TOO_LARGE ("Over size limit.");
                    bytes.append (chunk[0:(int) n]);
                }
                stream.close (cancel);
                if (info.has_attribute ("standard::size") && bytes.len != info.get_size ())
                    throw new IOError.PARTIAL_INPUT ("Remote file size changed during the read.");
                tag = file.query_info ("etag::value", FileQueryInfoFlags.NONE, cancel).get_etag ();
                if (tag != info.get_etag ()) throw new IOError.BUSY ("Remote file changed during the read.");
                bytes.append ({0});
                var data = bytes.steal ();
                data.length--;
                return data;
            } finally { timer.destroy (); }
        }
        public static void replace (File file, uint8[] bytes, string? tag, bool backup) throws Error {
            if (tag == null || tag.strip () == "" || tag.strip () == "*" || tag.has_prefix ("W/"))
                throw new IOError.NOT_SUPPORTED ("No reliable remote version tag. Use Save As to keep a separate copy.");
            var cancel = new Cancellable ();
            var timer = deadline (cancel);
            try {
                file.replace_contents (bytes, tag, backup, FileCreateFlags.NONE, null, cancel);
            } catch (IOError.CANT_CREATE_BACKUP e) {
                throw new IOError.CANT_CREATE_BACKUP ("The remote service cannot create a backup.");
            } catch (Error e) {
                throw new IOError.FAILED ("Could not verify the remote save. Check the connection and retry before replacing the file.");
            } finally { timer.destroy (); }
        }
    }
}

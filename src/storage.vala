// SPDX-FileCopyrightText: 2021-2022 Nicola Tudino
// SPDX-FileCopyrightText: 2026 Peter Bolin
// SPDX-License-Identifier: GPL-3.0-only
// Based on SessionSaver and Restore Tabs. Modified since 2026 in this fork.

namespace SessionSaverPlugin {
    internal unowned string root_warning () { return _ ("Recovery is disabled while Xed runs as root. This protects your user-owned recovery files. Save documents normally."); }

    internal void require_user (Posix.uid_t uid) throws Error {
        if (uid == 0) throw new IOError.PERMISSION_DENIED (root_warning ());
    }

    internal bool private_file (Posix.Stat st) {
        return Posix.S_ISREG (st.st_mode) && st.st_uid == Posix.geteuid () &&
               (st.st_mode & 07777) == 0600 && st.st_nlink == 1;
    }

    [CCode (cname="flock", cheader_filename="sys/file.h")]
    private extern int flock (int fd, int operation);

    internal class Lease : Object {
        private int fd = -1;
        private string file;
        public bool owns (string path) { return fd >= 0 && file == path; }
        public Lease (string path, bool wait = false) throws Error {
            require_user (Posix.geteuid ());
            file = path;
            fd = Posix.open (path, Posix.O_RDWR | Posix.O_CREAT | Posix.O_NOFOLLOW | Posix.O_CLOEXEC, 0600);
            Posix.Stat st;
            if (fd < 0) throw new IOError.FAILED (_ ("Cannot open recovery lock."));
            if (Posix.fstat (fd, out st) != 0 || !private_file (st))
                throw new IOError.FAILED (_ ("Cannot securely lock recovery storage."));
            if (flock (fd, wait ? 2 : 6) != 0)
                throw new IOError.BUSY (_ ("Recovery set is in use by another window."));
        }
        ~Lease () { if (fd >= 0) Posix.close (fd); }
    }

    internal string default_path () {
        return Path.build_filename (Environment.get_user_state_dir (), "xed", "session-recovery");
    }
    internal void private_dir (string path, bool create = true) throws Error {
        require_user (Posix.geteuid ());
        if (!Path.is_absolute (path) || Filename.canonicalize (path) != path || path == "/")
            throw new IOError.INVALID_ARGUMENT (_ ("Use an absolute recovery directory."));
        Posix.Stat root;
        if (Posix.stat ("/", out root) != 0) throw new IOError.FAILED (_ ("Cannot inspect root."));
        string part = "/";
        bool private_tree = false;
        foreach (var component in path.split ("/")) {
            if (component == "") continue;
            part = Path.build_filename (part, component);
            Posix.Stat st;
            if (Posix.lstat (part, out st) != 0) {
                if (!create) throw new IOError.NOT_FOUND (_ ("Cannot inspect the existing folder."));
                if (Posix.mkdir (part, 0700) != 0 && Posix.errno != Posix.EEXIST)
                    throw new IOError.FAILED (_ ("Cannot create recovery directory %s"), part);
                if (Posix.lstat (part, out st) != 0) throw new IOError.FAILED (_ ("Cannot inspect directory."));
            }
            if (!Posix.S_ISDIR (st.st_mode) || (st.st_uid != Posix.geteuid () && st.st_uid != root.st_uid) ||
                (!private_tree && (st.st_mode & 0022) != 0 && (st.st_mode & 01000) == 0) ||
                (part == path && (st.st_uid != Posix.geteuid () || (st.st_mode & 07777) != 0700)))
                throw new IOError.PERMISSION_DENIED (_ ("Use a private directory (0700) with no symlinks. Check %s"), part);
            if (st.st_uid == Posix.geteuid () && (st.st_mode & 0077) == 0) private_tree = true;
        }
    }
    internal bool regular (string path, out int64 size = null) throws Error {
        size = 0;
        require_user (Posix.geteuid ());
        Posix.Stat st;
        if (Posix.lstat (path, out st) != 0) {
            if (Posix.errno == Posix.ENOENT) return false;
            throw new IOError.FAILED (_ ("Cannot inspect recovery file."));
        }
        if (!private_file (st))
            throw new IOError.PERMISSION_DENIED (_ ("Unsafe recovery file. Check permissions and links."));
        size = st.st_size;
        return true;
    }
    internal void durable (string path, string text) throws Error {
        regular (path);
        FileUtils.set_contents_full (path, text, -1,
            FileSetContentsFlags.CONSISTENT | FileSetContentsFlags.DURABLE, 0600);
        if (!regular (path)) throw new IOError.FAILED (_ ("Could not verify recovery file permissions."));
    }
    private string read_private (string path) throws Error {
        if (!regular (path)) throw new IOError.NOT_FOUND (_ ("Recovery data is missing."));
        string text;
        size_t len;
        FileUtils.get_contents (path, out text, out len);
        if (len != text.length || !text.validate ()) throw new IOError.INVALID_DATA (_ ("Damaged recovery data."));
        return text;
    }
    internal delegate void Change (Catalog c) throws Error;
    internal delegate void Verify () throws Error;
    private delegate bool Transaction (Catalog c) throws Error;
    internal enum Checkpoint {
        PERIODIC, VIEW, CLOSE, PAIRED
    }

    internal class Store : Object {
        public string path;
        public int version { get; private set; }
        public int retention = 20;
        public Settings? policy;
        public int limit { get { return policy == null ? LAYOUT_LIMIT : policy.get_int ("document-mib") * 1024 * 1024; } }
        private string current;
        private string previous;
        private string objects;
        private string header;
        private Vault? vault;
        public bool require_encryption;
        public bool encrypted { get { return vault != null; } }

        // Used on the coordinator's serial worker. The writer always
        // refreshes this view before accepting any queued protected edits.
        private Json.Object registrations = new Json.Object ();
        private Json.Object addresses = new Json.Object ();
        private Json.Object remotes = new Json.Object ();
        public Mounts mounts () {
#if MOUNT_LAB
            var result = new TestMounts (Environment.get_home_dir ());
#else
            var result = new Mounts ();
#endif
            if (encrypted) {
                result.registered = registrations;
                result.addresses = addresses;
                result.remotes = remotes;
            }
            return result;
        }
        private void load_registrations (Catalog c) {
            registrations = encrypted && c.root.has_member ("protected_mounts") ?
                duplicate (c.root.get_object_member ("protected_mounts")) : new Json.Object ();
            addresses = encrypted && c.root.has_member ("share_addresses") ?
                duplicate (c.root.get_object_member ("share_addresses")) : new Json.Object ();
            remotes = encrypted && c.root.has_member ("remote_folders") ?
                duplicate (c.root.get_object_member ("remote_folders")) : new Json.Object ();
        }
        public Catalog configure_remotes (Json.Object expected, Json.Object selected) throws Error {
            if (!encrypted) throw new IOError.PERMISSION_DENIED (_ ("Unlock encrypted recovery first."));
            // Resolve only newly selected connections, outside the writer lock.
            var grants = new Json.Object ();
            foreach (var parent in selected.get_members ()) {
                string id = str (selected, parent);
                if (expected.has_member (parent) && id == str (expected, parent))
                    grants.set_string_member (parent, id);
                else if (expected.has_member (parent) && id == Remote.expand (str (expected, parent)) &&
                         Remote.matches (id, Remote.connection (parent)))
                    grants.set_string_member (parent, id);
                else if (!expected.has_member (parent) && id == Remote.connection (parent))
                    grants.set_string_member (parent, Remote.grant (id));
                else throw new IOError.BUSY (_ ("Remote connection changed. Reopen Remote Folders."));
            }
            // Retain old nested IDs only while the encompassing tree is
            // selected. Clearing that tree revokes the whole group at once.
            foreach (var point in expected.get_members ()) {
                if (grants.has_member (point)) continue;
                string id = str (expected, point);
                string? root = Remote.connection_root (id);
                if (root != null && Remote.scope (grants, point, root) != null)
                    grants.set_string_member (point, id);
            }
            return change ((c) => {
                if (c.fallback || !remotes.equal (expected))
                    throw new IOError.BUSY (_ ("Remote permissions changed. Reopen Remote Folders."));
                c.root.set_object_member ("remote_folders", grants);
            });
        }
        public Catalog configure_mounts (Json.Object expected, Json.Object selected,
                                         Mounts? table = null, bool allow_markers = false,
                                         MountGroup kind = MountGroup.PROTECTED) throws Error {
            if (!encrypted) throw new IOError.PERMISSION_DENIED (_ ("Unlock encrypted recovery first."));
            return change ((c) => {
                var current = mounts ();
                if (c.fallback || !current.registrations (kind).equal (expected))
                    throw new IOError.BUSY (_ ("Protected mounts changed. Reopen the list."));
                var sources = table ?? current;
                var live = sources.candidates (kind);
                // Editing one group must preserve the others, including
                // changes committed by another Xed process in the meantime.
                var approved = current.registrations (kind, true);
                foreach (var root in selected.get_members ()) {
                    var id = str (selected, root);
                    if (id == "" || approved.has_member (root) ||
                        (id != str (expected, root) && id != str (live, root)))
                        throw new IOError.BUSY (_ ("A volume changed. Reopen the list and check its identity."));
                    if (kind != MountGroup.PROTECTED && !expected.has_member (root)) {
                        approved.set_string_member (root, MountGrant.prefix (kind) + uuid () + ":" + id);
                    } else if (kind == MountGroup.PROTECTED && id.has_prefix (VaultMount.OFFER)) {
                        if (!allow_markers || expected.has_member (root))
                            throw new IOError.PERMISSION_DENIED (_ ("Confirm vault registration first."));
                        approved.set_string_member (root, sources.enroll_vault (root, id));
                    } else approved.set_string_member (root, id);
                }
                c.root.set_object_member ("protected_mounts", approved);
                if (kind == MountGroup.NETWORK) {
                    sources.addresses = addresses;
                    c.root.set_object_member ("share_addresses", sources.retain_addresses (approved));
                }
            });
        }

        public Catalog reconnect_share (AddressChange offer, Mounts? table = null) throws Error {
            if (!encrypted) throw new IOError.PERMISSION_DENIED (_ ("Unlock encrypted recovery first."));
            return change ((c) => {
                var live = table ?? mounts ();
                live.registered = registrations;
                live.addresses = addresses;
                if (c.fallback || !offer.matches (live.address_change (offer.root)))
                    throw new IOError.BUSY (_ ("The network share changed again. Check the connection and retry."));
                var updated = duplicate (addresses);
                string original = str (updated, offer.grant).split ("|")[0];
                updated.set_string_member (offer.grant, original + "|" + offer.current);
                c.root.set_object_member ("share_addresses", updated);
            });
        }

        private string read_record (string file) throws Error {
            if (encrypted) return vault.read (file);
            if (require_encryption) throw new IOError.PERMISSION_DENIED (_ ("Recovery is locked."));
            return read_private (file);
        }

        public bool needs_unlock () throws Error {
            if (require_encryption) return true;
            private_dir (path);
            return regular (header);
        }

        // A pinned encrypted directory must never bootstrap an empty store
        // when the header or both catalogs have disappeared.
        public void unlock (string? password) throws Error {
            require_encryption = true;
            if (!regular (header)) throw new IOError.NOT_FOUND (_ ("Recovery key.header is missing. Check the location or restore a complete backup."));
            private_dir (path);
            var candidate = new Vault.unlock (private_bytes (header), password);
            vault = candidate;
            try { read (); }
            catch (Error e) {
                vault = null;
                // Header authentication succeeded. Re-entering the same
                // password cannot repair a missing or invalid catalog.
                if (e is IOError.INVALID_DATA || e is IOError.NOT_FOUND)
                    throw new IOError.INVALID_DATA (_ ("Recovery key accepted, but no valid catalog is available. Check the recovery folder or restore a complete backup."));
                throw e;
            }
        }

        public void keyring (bool enable, string password) throws Error {
            Bytes wrapped;
            {
                var guard = writer ();
                if (!encrypted) throw new IOError.PERMISSION_DENIED (_ ("Unlock recovery first."));
                wrapped = vault.header;
            }
            // Secret Service can prompt the desktop user. Never block a
            // different process's checkpoint while waiting for that prompt.
            if (enable) RecoveryKey.remember (wrapped, password);
            else RecoveryKey.forget (wrapped);
        }

        public void change_password (string old_password, string password) throws Error {
            var guard = writer ();
            if (!encrypted) throw new IOError.PERMISSION_DENIED (_ ("Unlock recovery first."));
            var verified = new Vault.unlock (vault.header, old_password);
            var replacement = verified.rewrap (password);
            var next = new Vault.unlock (replacement, password);
            durable_bytes (header, replacement);
            if (replacement.compare (private_bytes (header)) != 0)
                throw new IOError.INVALID_DATA (_ ("Could not verify the new recovery header. Keep your backup and check the recovery folder."));
            vault = next;
        }
        public Store (string dir = "", int version = 1) {
            this.version = version;
            path = dir == "" ? default_path () : dir;
            current = path + "/catalog.json";
            previous = path + "/catalog.previous.json";
            objects = path + "/objects";
            header = path + "/key.header";
        }
        private void check_marker (bool selecting = false) throws Error {
            var marker = path + "/moved";
            if (regular (marker)) {
                if (private_bytes (marker).compare (new Bytes ("incomplete".data)) == 0)
                    throw new IOError.CLOSED (_ ("This encrypted copy is incomplete. Retry from the original store into a different empty folder."));
                if (selecting)
                    throw new IOError.CLOSED (_ ("This folder was retired when recovery moved. Choose the folder at the new location."));
                throw new IOError.CLOSED (_ ("Recovery location changed. Restart Xed."));
            }
        }

        private Lease writer (bool catalog_only = false, bool creating = false, bool background = false) throws Error {
            require_user (effective_uid ());
            // Maintenance must neither bootstrap a missing folder nor queue
            // behind a writer that is saving someone's work.
            private_dir (path, !background);
            private_dir (path + "/locks", !background);
            if (!catalog_only) {
                private_dir (objects, !background);
                private_dir (path + "/staging", !background);
            }
            var guard = new Lease (path + "/locks/writer", !background);
            check_marker ();
            if (creating) {
                if (regular (header) || regular (current) || regular (previous))
                    throw new IOError.EXISTS (_ ("Destination is in use."));
            } else if (encrypted) {
                if (vault.header.compare (private_bytes (header)) != 0)
                    throw new IOError.CLOSED (_ ("Recovery key changed. Restart Xed and unlock again."));
            } else if (require_encryption || regular (header)) {
                throw new IOError.PERMISSION_DENIED (_ ("Recovery is locked. Open Recovery Preferences to unlock it."));
            }
            return guard;
        }
        protected virtual Posix.uid_t effective_uid () { return Posix.geteuid (); }
        public Lease claim (string wid) throws Error {
            require_user (effective_uid ());
            if (!Uuid.string_is_valid (wid)) throw new IOError.INVALID_DATA (_ ("Invalid window ID."));
            private_dir (path + "/locks");
            return new Lease (path + "/locks/" + wid);
        }
        public bool in_use (Json.Object s) throws Error {
            try {
                var test = claim (str (s, "window_id"));
                return false;
            } catch (IOError.BUSY e) { return true; }
        }
        // A stopped window holds no lease. Read and claim under the same
        // writer lock as Manage Sessions so a rename cannot race the claim.
        public int64 reclaim (Json.Object live, int64 expected, Json.Object? stopped,
                              out Lease held) throws Error {
            var guard = writer ();
            var c = latest ();
            string wid = str (live, "window_id");
            var row = c.lookup (str (live, "session_id"));
            bool available = row == null;
            if (row == null) {
                // A different set may already have replaced the deleted one.
                foreach (var id in c.sessions.get_members ()) {
                    var other = c.lookup (id);
                    if (!named (other) && str (other, "window_id") == wid) { available = false; break; }
                }
            } else {
                available = !named (row) && str (row, "window_id") == wid &&
                    (num (row, "generation") == expected || same_stopped_work (row, stopped));
            }
            if (available) {
                try {
                    held = claim (wid);
                    if (row == null) {
                        // Respect deletion, including deletion of a custom title.
                        if (expected != 0) live.set_string_member ("session_id", uuid ());
                        live.set_string_member ("name", "");
                        return 0;
                    }
                    live.set_string_member ("name", str (row, "name"));
                    return num (row, "generation");
                } catch (IOError.BUSY e) { /* A different window owns this identity. */ }
            }
            // A live owner or independent edits must keep their original
            // row. Give the still-open tabs their own recovery identity.
            wid = uuid ();
            held = claim (wid);
            live.set_string_member ("window_id", wid);
            live.set_string_member ("session_id", uuid ());
            live.set_string_member ("name", "");
            return 0;
        }

        private static bool same_stopped_work (Json.Object row, Json.Object? stopped) {
            if (stopped == null || !flag (row, "tracking_stopped") || !flag (stopped, "tracking_stopped"))
                return false;
            var current = duplicate (row);
            var previous = duplicate (stopped);
            foreach (var key in new string[] {"generation", "name"}) {
                current.remove_member (key);
                previous.remove_member (key);
            }
            return current.equal (previous);
        }

        public Route route (string id) throws Error {
            var guard = writer ();
            return new Route (this, latest (), id);
        }

        public Catalog announce (WaitingNotice waiting, Json.Object? restored, Cancellable cancel,
                                 out int windows) throws Error {
            int marked = 0;
            var result = publish ((c) => {
                cancel.set_error_if_cancelled ();
                marked = waiting.mark (this, c, restored);
                return marked > 0;
            }, () => cancel.set_error_if_cancelled ());
            windows = marked;
            return result;
        }

        // Reserve a fresh layout's identity before showing any tabs. The empty
        // row lets a second process find its live owner before the first edit.
        public Catalog accept (Route preview, bool saved, Snapshot? fresh, out Lease? held,
                               Cancellable? cancel = null) throws Error {
            Lease? acquired = null;
            Lease? source_guard = null;
            var result = publish ((c) => {
                cancel?.set_error_if_cancelled ();
                var route = new Route (this, c, preview.request);
                route.verify (preview);
                var s = route.selected (saved);
                if (!named (s) && fresh != null) {
                    // Publish the verified subset and retire the original
                    // from offers in a single transaction. Keep all of its
                    // tabs retrievable through the automatic row.
                    var copy = fresh.record;
                    string layout = str (s, "current_session_id");
                    if (named (copy) || docs (copy).get_length () == 0 ||
                        layout != str (preview.selected (saved), "current_session_id") ||
                        (layout == "" && docs (copy).get_length () >= docs (s).get_length ()))
                        throw new IOError.BUSY (_ ("The session changed. Open it again."));
                    source_guard = claim (str (s, "window_id"));
                    acquired = claim (str (copy, "window_id"));
                    if (layout != "") copy.set_string_member ("current_session_id", layout);
                    if (str (s, "opened_from") != "")
                        copy.set_string_member ("opened_from", str (s, "opened_from"));
                    s.set_boolean_member ("set_aside", true);
                    c.put (s, num (s, "generation"), false);
                    return apply_snapshot (c, fresh, 0, Checkpoint.VIEW);
                }
                if (!named (s)) {
                    acquired = claim (str (s, "window_id"));
                    if (!flag (s, "set_aside") && !flag (s, "tracking_stopped") &&
                        !flag (s, "announced") && num (s, "closed_at") == 0) return false;
                    s.set_null_member ("closed_at");
                    foreach (var key in new string[] {"set_aside", "tracking_stopped", "announced"})
                        s.set_boolean_member (key, false);
                    c.put (s, num (s, "generation"), false);
                    return true;
                }
                if (route.pending != null) {
                    var pending = route.pending;
                    pending.set_boolean_member ("set_aside", true);
                    c.put (pending, num (pending, "generation"), false);
                }
                if (fresh != null) {
                    acquired = claim (str (fresh.record, "window_id"));
                    fresh.record.set_string_member ("current_session_id", route.request);
                    fresh.record.set_string_member ("opened_from", route.request);
                    c.put (fresh.record, 0);
                }
                return fresh != null || route.pending != null;
            }, () => { cancel?.set_error_if_cancelled (); });
            held = acquired;
            return result;
        }
        private Catalog parse (string file) throws Error {
            return decode_catalog (read_record (file), version);
        }

        // The offline restore tool must validate a snapshot without opening
        // a writer or creating any directories in the retired store.
        internal static Catalog decode_catalog (string text, int version, bool require_checksum = false) throws Error {
            var node = Json.from_string (text);
            if (node == null || node.get_node_type () != Json.NodeType.OBJECT)
                throw new IOError.INVALID_DATA (_ ("Invalid recovery catalog."));
            var c = new Catalog ();
            c.root = node.get_object ();
            if (c.root.has_member ("checksum")) {
                var checksum = str (c.root, "checksum");
                c.root.remove_member ("checksum");
                if (digest (encode (c.root)) != checksum)
                    throw new IOError.INVALID_DATA (_ ("Recovery catalog checksum mismatch."));
            } else if (require_checksum)
                throw new IOError.INVALID_DATA (_ ("Recovery catalog checksum missing."));
            if (num (c.root, "version") != version)
                throw new IOError.NOT_SUPPORTED (_ ("Recovery folder uses version %s. This build requires version %d. Choose a separate empty folder.").printf (
                    num (c.root, "version").to_string (), version));
            if (!c.root.has_member ("sessions") || !c.root.has_member ("named_save_history") ||
                !c.root.has_member ("generation")) throw new IOError.INVALID_DATA (_ ("Incomplete catalog."));
            c.sessions = c.root.get_object_member ("sessions");
            c.events = c.root.get_array_member ("named_save_history");
            if (c.sessions == null || c.events == null) throw new IOError.INVALID_DATA (_ ("Invalid records."));
            foreach (var id in c.sessions.get_members ()) {
                var s = c.lookup (id);
                if (!Uuid.string_is_valid (id) || s == null || str (s, "session_id") != id ||
                    !s.has_member ("documents") || docs (s) == null)
                    throw new IOError.INVALID_DATA (_ ("Invalid session."));
                if (version == 2 && named (s)) validate_layout (s);
                for (uint i = 0; i < docs (s).get_length (); i++) {
                    var d = docs (s).get_object_element (i);
                    if (d == null || !Uuid.string_is_valid (str (d, "document_id")) ||
                        (flag (d, "modified") && str (d, "draft_object") == ""))
                        throw new IOError.INVALID_DATA (_ ("Invalid recovery document."));
                    if (d.has_member ("previous_draft")) {
                        var node_before = d.get_member ("previous_draft");
                        if (node_before.get_node_type () != Json.NodeType.OBJECT ||
                            !same_series (d, node_before.get_object ()) ||
                            node_before.get_object ().has_member ("previous_draft"))
                            throw new IOError.INVALID_DATA (_ ("Invalid draft history."));
                    }
                }
            }
            int64 seq = 0;
            for (uint i = 0; i < c.events.get_length (); i++) {
                var e = c.events.get_object_element (i);
                if (e == null || !Uuid.string_is_valid (str (e, "window_id")) ||
                    c.lookup (str (e, "session_id")) == null || num (e, "sequence") <= seq)
                    throw new IOError.INVALID_DATA (_ ("Invalid named save history."));
                seq = num (e, "sequence");
            }
            return c;
        }
        // An older catalog cannot renew a revoked opt-in.
        internal static bool drop_permissions (Catalog c) {
            bool dropped = false;
            foreach (var key in new string[] {"protected_mounts", "share_addresses", "remote_folders"}) {
                if (!c.root.has_member (key)) continue;
                if (c.root.get_object_member (key).get_size () > 0) dropped = true;
                c.root.remove_member (key);
            }
            return dropped;
        }
        internal static string serialize (Catalog c) {
            var manifest = duplicate (c.root);
            manifest.set_string_member ("checksum", digest (encode (c.root)));
            return encode (manifest);
        }
        private Catalog latest () throws Error {
            if (!regular (current) && !regular (previous)) {
                if (encrypted) throw new IOError.INVALID_DATA (_ ("Encrypted recovery catalogs are missing."));
                return new Catalog (version);
            }
            Catalog c;
            try { c = parse (current); }
            catch (IOError.NOT_SUPPORTED e) { throw e; }
            catch (Error e) {
                c = parse (previous);
                c.fallback = true;
                drop_permissions (c);
            }
            load_registrations (c);
            return c;
        }
        public Catalog read () throws Error {
            var guard = writer ();
            return latest ();
        }
        public Catalog read_startup (bool plain, out WaitingNotice waiting) throws Error {
            // Take the initial lease checks and the catalog snapshot under
            // one lock. Announcement checks each candidate again later.
            var guard = writer ();
            var c = latest ();
            waiting = new WaitingNotice (this, c, plain);
            return c;
        }
        protected virtual void publish_file (string file, string data) throws Error {
            if (encrypted) vault.write (file, data);
            else durable (file, data);
        }
        // Keep the lock through publication. GLib stages each file alongside its
        // destination and syncs both the replacement and its containing directory.
        public Catalog change (Change edit) throws Error {
            return publish ((c) => { edit (c); return true; });
        }
        private Catalog publish (Transaction edit, Verify? verify = null, bool catalog_only = false) throws Error {
            var guard = writer (catalog_only);
            var exclusions = policy == null ? null : policy.get_value ("exclude");
            int size_limit = limit;
            var c = latest ();
            bool rotate = !c.fallback && regular (current);
            // Only collect objects which have just aged out of both catalogs.
            // An interrupted write can also leave orphans for explicit cleanup.
            Gee.Map<string,string>? expired = null;
            if (rotate && regular (previous) && !catalog_only) {
                try {
                    expired = references (parse (previous));
                    foreach (var id in references (c).keys) expired.unset (id);
                } catch (IOError.NOT_SUPPORTED e) { throw e; }
                catch (Error e) { expired = null; }
            }
            if (!edit (c)) return c;
            // An exact match can upgrade a registration made before
            // address confirmations were supported. Never infer a missing
            // address from a share that has already changed.
            if (encrypted && !c.fallback && c.root.has_member ("protected_mounts")) {
                var grants = c.root.get_object_member ("protected_mounts");
                var known = c.root.has_member ("share_addresses") ?
                    c.root.get_object_member ("share_addresses") : new Json.Object ();
                foreach (var point in grants.get_members ()) {
                    string grant = str (grants, point);
                    if (!grant.has_prefix (NetworkShare.PREFIX) || known.has_member (grant)) continue;
                    var table = mounts ();
                    table.addresses = known;
                    c.root.set_object_member ("share_addresses", table.retain_addresses (grants));
                    break;
                }
            }
            c.root.set_int_member ("generation", num (c.root, "generation") + 1);
            var manifest = serialize (c);
            if (verify != null) verify ();
            if (rotate) publish_file (previous, read_record (current));
            if (verify != null) verify ();
            if (exclusions != null && (!exclusions.equal (policy.get_value ("exclude")) || size_limit != limit))
                throw new IOError.BUSY (_ ("Recovery preferences changed. Retry the operation."));
            publish_file (current, manifest);
            load_registrations (c);
            if (expired != null && !expired.is_empty) {
                var keep = references (c);
                foreach (var id in expired.keys) {
                    if (!Uuid.string_is_valid (id) || keep.has_key (id)) continue;
                    string path = objects + "/" + id;
                    try { if (regular (path)) FileUtils.unlink (path); }
                    catch (Error e) { /* Never roll back a successful commit for cleanup. */ }
                }
            }
            return c;
        }
        private static void include_objects (Gee.Map<string,string> refs, Json.Object d) {
            foreach (var kind in new string[] {"base","draft"}) {
                string ref_id = str (d, kind + "_object");
                if (ref_id != "") refs[ref_id] = str (d, kind + "_sha256");
            }
        }
        internal static Gee.Map<string,string> references (Catalog c) {
            var refs = new Gee.HashMap<string,string> ();
            foreach (var id in c.sessions.get_members ()) {
                var a = docs (c.lookup (id));
                for (uint i = 0; i < a.get_length (); i++) {
                    var d = a.get_object_element (i);
                    include_objects (refs, d);
                    if (d.has_member ("previous_draft"))
                        include_objects (refs, d.get_object_member ("previous_draft"));
                }
            }
            return refs;
        }
        private string fetch (string id, string hash) throws Error {
            if (!Uuid.string_is_valid (id)) throw new IOError.INVALID_DATA (_ ("Invalid recovery object ID."));
            var text = read_record (objects + "/" + id);
            if (digest (text) != hash) throw new IOError.INVALID_DATA (_ ("Recovery checksum mismatch."));
            return text;
        }
        public string? payload (Json.Object d, string kind) throws Error {
            string id = str (d, kind + "_object");
            if (id == "") return null;
            return fetch (id, str (d, kind + "_sha256"));
        }
        // Document IDs survive reordering. Saves and explicit reloads start
        // a new series even if another edit precedes the next checkpoint.
        private static bool same_series (Json.Object d, Json.Object old) {
            return flag (d, "modified") && flag (old, "modified") &&
                str (old, "draft_object") != "" &&
                str (old, "document_id") == str (d, "document_id") &&
                str (old, "source_uri") == str (d, "source_uri") &&
                str (old, "draft_epoch") == str (d, "draft_epoch");
        }
        private static Gee.Map<string,Json.Object> by_document (Json.Object? s) {
            var index = new Gee.HashMap<string,Json.Object> ();
            if (s != null) {
                for (uint i = 0; i < docs (s).get_length (); i++) {
                    var d = docs (s).get_object_element (i);
                    index[str (d, "document_id")] = d;
                }
            }
            return index;
        }
        private static Json.Object previous_version (Json.Object old, Json.Object session_record) {
            var prior = duplicate (old);
            prior.remove_member ("previous_draft");
            prior.set_int_member ("saved_generation", num (session_record, "generation"));
            prior.set_int_member ("saved_at", num (session_record, "saved_at"));
            return prior;
        }
        private void remember_draft (Json.Object d, Json.Object? old, Json.Object session_record) {
            if (old == null || !same_series (d, old)) return;
            Json.Object? prior = old.has_member ("previous_draft") ? old.get_object_member ("previous_draft") : null;
            if (str (d, "draft_sha256") != str (old, "draft_sha256")) {
                // Never let an already damaged revision displace a good pair.
                try {
                    payload (old, "base");
                    payload (old, "draft");
                    prior = previous_version (old, session_record);
                } catch (Error e) { /* Retain the older distinct pair if present. */ }
            }
            if (prior != null && str (d, "draft_sha256") != str (prior, "draft_sha256"))
                d.set_object_member ("previous_draft", prior);
        }
        private void load_pair (Snapshot snap, Json.Object d) throws Error {
            // Validate both objects before adding either to the working copy.
            string? original = payload (d, "base");
            string? draft = payload (d, "draft");
            var copy = duplicate (d);
            copy.remove_member ("previous_draft");
            copy.remove_member ("saved_generation");
            copy.remove_member ("saved_at");
            snap.add (copy, original, draft);
        }
        // An older v1 store may still have this document in the preceding
        // manifest. Never roll unrelated documents back to that manifest.
        private Json.Object? previous_pair (Json.Object s, Json.Object d, bool using_previous) {
            if (d.has_member ("previous_draft")) return d.get_object_member ("previous_draft");
            if (using_previous) return null;
            try {
                var prior = parse (previous).lookup (str (s, "session_id"));
                if (prior == null || num (prior, "generation") >= num (s, "generation")) return null;
                var saved = by_document (prior)[str (d, "document_id")];
                if (saved == null || !same_series (d, saved)) return null;
                return previous_version (saved, prior);
            } catch (Error e) { return null; }
        }
        public Snapshot restore (string id, out bool damaged) throws Error {
            var guard = writer ();
            var c = latest ();
            var s = c.lookup (id);
            if (s == null) throw new IOError.NOT_FOUND (_ ("Session is missing."));
            var record = duplicate (s);
            record.set_array_member ("documents", new Json.Array ());
            var snap = new Snapshot (record);
            if (c.fallback) snap.recovery_notes.add (_ ("Using the previous catalog."));
            for (uint i = 0; i < docs (s).get_length (); i++) {
                var d = docs (s).get_object_element (i);
                try {
                    load_pair (snap, d);
                    continue;
                } catch (Error e) { /* Try this document's matching base and draft. */ }
                string label = str (d, "display_name");
                var prior = previous_pair (s, d, c.fallback);
                if (prior != null) {
                    try {
                        load_pair (snap, prior);
                        string version = _ ("generation %s").printf (num (prior, "saved_generation").to_string ());
                        int64 saved_at = num (prior, "saved_at");
                        if (saved_at > 0) {
                            var local = new DateTime.from_unix_local (saved_at / 1000000);
                            if (local != null) version = local.format (_ ("%Y-%m-%d %H:%M:%S %Z")) + ", " + version;
                        }
                        snap.recovery_notes.add (_ ("%s — recovered the previous draft (%s).").printf (label, version));
                        continue;
                    } catch (Error e) { /* Leave both versions in the original session. */ }
                }
                snap.recovery_notes.add (_ ("%s — no verified draft available. Skipped this tab.").printf (label));
            }
            damaged = !snap.recovery_notes.is_empty;
            if (damaged && docs (record).get_length () == 0)
                throw new IOError.INVALID_DATA (_ ("Damaged recovery data. %s").printf (string.joinv ("\n", snap.recovery_notes.to_array ())));
            return snap;
        }
        // Show one tab as restore() would recover it. The lock only keeps
        // cleanup away from the objects. The set stays with its owner.
        public DraftPreview preview (string id, string document_id, string[] filters,
                                     Mounts? table = null) throws Error {
            var guard = writer ();
            var c = latest ();
            var s = c.lookup (id);
            var d = by_document (s)[document_id];
            if (d == null) throw new IOError.NOT_FOUND (_ ("This tab is no longer in the session."));
            var result = new DraftPreview ();
            result.saved_at = num (s, "saved_at");
            if (str (d, "draft_object") == "") {
                result.note = flag (d, "reference_only") ? _ ("Only the location of this file is stored.") :
                    _ ("No unsaved text is stored for this tab.");
                return result;
            }
            // An excluded draft can remain stored. Leave it unread.
            string uri = str (d, "source_uri");
            if (uri != "" && !(table ?? mounts ()).inspect (uri, filters, d).covered) {
                result.note = _ ("Excluded from recovery.");
                return result;
            }
            try {
                result.page = new Excerpt (payload (d, "base"), payload (d, "draft"));
                return result;
            } catch (Error e) { /* Try the draft that a restore falls back to. */ }
            result.note = _ ("This draft is damaged and cannot be shown.");
            var prior = previous_pair (s, d, c.fallback);
            if (prior == null) return result;
            try {
                result.page = new Excerpt (payload (prior, "base"), payload (prior, "draft"));
                result.saved_at = num (prior, "saved_at");
                result.note = _ ("The newest draft is damaged. This is the earlier draft that opening it would recover.");
            } catch (Error e) { /* Neither version verifies. */ }
            return result;
        }
        private void trim (Catalog c, string active) throws Error {
            var clean = new Gee.ArrayList<Json.Object> ();
            int remaining = retention;
            foreach (var id in c.sessions.get_members ()) {
                var s = c.lookup (id);
                if (named (s) || flag (s, "set_aside") || flag (s, "tracking_stopped") ||
                    flag (s, "damaged") || count (s, true) > 0 || c.pending_count (s) > 0) continue;
                if (id == active) {
                    // The closing writer still holds its lease. Count its
                    // own clean row toward the limit without evicting it.
                    if (num (s, "closed_at") > 0 && remaining > 0) remaining--;
                    continue;
                }
                try {
                    var test = claim (str (s, "window_id"));
                    clean.add (s);
                } catch (IOError.BUSY e) { continue; }
            }
            clean.sort ((a,b) => by_time (last_use (b), last_use (a)));
            for (int i = remaining; i < clean.size; i++) c.drop (str (clean[i], "session_id"));
        }
        // Ignore publication bookkeeping. View state joins the next actual
        // change, or can by itself justify the final write on orderly exit.
        private static Json.Object comparable (Json.Object s, bool include_view) {
            var copy = duplicate (s);
            foreach (string key in new string[] {"created", "saved_at", "generation", "closed_at"})
                copy.remove_member (key);
            if (!include_view) copy.remove_member ("active_document_id");
            var tabs = new Json.Array ();
            for (uint i = 0; i < docs (s).get_length (); i++) {
                var d = duplicate (docs (s).get_object_element (i));
                // Xed renumbers untitled tabs on restore. That alone must
                // not advance the checkpoint used by the next launch.
                if (str (d, "origin") == "untitled") d.remove_member ("display_name");
                if (!include_view) {
                    d.remove_member ("cursor_offset");
                    d.remove_member ("selection_bound");
                }
                tabs.add_object_element (d);
            }
            copy.set_array_member ("documents", tabs);
            return copy;
        }
        public Catalog commit (Snapshot snap, int64 expected, bool final_view = false) throws Error {
            return checkpoint (snap, expected, final_view ? Checkpoint.CLOSE : Checkpoint.PERIODIC);
        }

        // Capture the final view independently of the normal-close marker.
        // The mixed-window decision and desktop termination keep the row open.
        public Catalog checkpoint (Snapshot snap, int64 expected, Checkpoint mode,
                                   Cancellable? guard = null) throws Error {
            if (mode == Checkpoint.PAIRED || (version == 2 && named (snap.record)))
                throw new IOError.INVALID_ARGUMENT (_ ("Use the named layout transaction."));
            return publish ((c) => {
                guard?.set_error_if_cancelled ();
                return apply_snapshot (c, snap, expected, mode);
            }, () => { guard?.set_error_if_cancelled (); });
        }

        public Catalog finish_close (string id, int64 expected, Cancellable guard) throws Error {
            return publish ((c) => {
                guard.set_error_if_cancelled ();
                var s = c.lookup (id);
                if (s == null || named (s) || num (s, "generation") != expected)
                    throw new IOError.BUSY (_ ("The working set changed before closing."));
                if (docs (s).get_length () == 0) c.drop (id);
                else {
                    s.set_int_member ("closed_at", now ());
                    c.put (s, expected, false);
                    trim (c, id);
                }
                return true;
            }, () => guard.set_error_if_cancelled ());
        }

        public Catalog stop_previous (string id, int64 expected) throws Error {
            // If the object directory is unwritable, mark the previous set
            // stopped using only the private catalog and writer lock. Never
            // read, write or collect objects on this fallback path.
            return publish ((c) => {
                var s = c.lookup (id);
                if (s == null || flag (s, "tracking_stopped")) return false;
                s.set_boolean_member ("tracking_stopped", true);
                s.set_null_member ("closed_at");
                c.put (s, expected, false);
                return true;
            }, null, true);
        }

        // No dialog or native save runs while the catalog is locked. Both
        // records get the same generation and only one event is appended.
        public Catalog commit_layout (Snapshot layout, int64 expected, Snapshot? working,
                                      int64 generation, Lease held, Verify verify) throws Error {
            string wid = str (layout.record, "window_id");
            if (version != 2 || !named (layout.record) || docs (layout.record).get_length () == 0 ||
                !held.owns (path + "/locks/" + wid) || (working != null &&
                (named (working.record) || str (working.record, "window_id") != wid)))
                throw new IOError.INVALID_ARGUMENT (_ ("Invalid layout or window lease."));
            validate_layout (layout.record);
            for (uint i = 0; i < docs (layout.record).get_length (); i++) {
                var d = docs (layout.record).get_object_element (i);
                string key = str (d, "document_id");
                if (layout.payloads.has_key (key + "base") ||
                    (str (d, "source_uri") != "" && layout.payloads.has_key (key + "draft")))
                    throw new IOError.INVALID_ARGUMENT (_ ("Named layouts cannot store file contents."));
            }
            return publish ((c) => {
                verify ();
                apply_snapshot (c, layout, expected, Checkpoint.PAIRED);
                if (working != null) {
                    working.record.set_string_member ("current_session_id", str (layout.record, "session_id"));
                    apply_snapshot (c, working, generation, Checkpoint.PAIRED);
                }
                return true;
            }, verify);
        }

        private bool apply_snapshot (Catalog c, Snapshot snap, int64 expected, Checkpoint mode) throws Error {
            bool paired = mode == Checkpoint.PAIRED;
            bool final_view = mode != Checkpoint.PERIODIC;
            var s = snap.record;
            var before = c.lookup (str (s, "session_id"));
            if ((before == null ? 0 : num (before, "generation")) != expected)
                throw new IOError.BUSY (_ ("Session changed. Refresh and confirm again."));
            // A queued capture may have been taken before a privacy change.
            // Recheck under the catalog lock, including new sessions which
            // have no prior generation against which to detect a stale write.
            if (policy != null) {
                var rules = policy.get_strv ("exclude");
                rules += path;
                var table = mounts ();
                for (uint i = 0; i < docs (s).get_length (); i++)
                    check_location (docs (s).get_object_element (i), rules, table);
            }
            var prior = by_document (before);
            var index = new Gee.HashMap<string,string> ();
            var refs = references (c);
            foreach (var key in refs.keys) index[refs[key]] = key;
            for (uint i = 0; i < docs (s).get_length (); i++) {
                var d = docs (s).get_object_element (i);
                string binding = str (d, "protected_id");
                var uri = str (d, "source_uri");
                if (uri != "" && !uri.has_prefix ("file:///")) {
                    if ((!named (s) || !flag (d, "reference_only")) &&
                        (!encrypted || !Remote.authorized (d, remotes)))
                        throw new IOError.PERMISSION_DENIED (_ ("Remote folder permission changed. Check Recovery Preferences."));
                } else if (binding != "" && (!encrypted || binding != str (registrations, str (d, "source_mount"))))
                    throw new IOError.PERMISSION_DENIED (_ ("Protected mount permission changed. Check Recovery Preferences."));
                foreach (var kind in new string[] {"base","draft"}) {
                    string? text = snap.payloads[str (d, "document_id") + kind];
                    if (text == null) continue;
                    if (policy != null && text.length > limit)
                        throw new IOError.BUSY (_ ("Document size limit changed. Retry the checkpoint."));
                    string hash = digest (text);
                    string? obj = index[hash];
                    if (obj != null) {
                        try { fetch (obj, hash); } catch (Error e) { obj = null; }
                    }
                    if (obj == null) {
                        obj = uuid ();
                        publish_file (objects + "/" + obj, text);
                        fetch (obj, hash);
                        index[hash] = obj;
                    }
                    d.set_string_member (kind + "_object", obj);
                    d.set_string_member (kind + "_sha256", hash);
                }
                d.remove_member ("previous_draft");
                // Only automatic sets and named scratchpads own draft history.
                if (before != null && (!named (s) || str (d, "source_uri") == ""))
                    remember_draft (d, prior[str (d, "document_id")], before);
            }
            if (version == 2 && !named (s)) {
                // Never re-import excluded data from a queued snapshot. A
                // cleanup, Save As or discard breaks this match permanently.
                foreach (var key in snap.retain_drafts) {
                    var last = prior[str (key, "document_id")];
                    if (last != null && same_series (key, last))
                        docs (s).add_object_element (duplicate (last));
                }
                var target = c.lookup (str (s, "current_session_id"));
                if (target == null || !named (target)) s.set_null_member ("current_session_id");
                if (mode == Checkpoint.CLOSE) s.set_int_member ("closed_at", now ());
                else s.set_null_member ("closed_at");
            }
            // Do not retain a live-only reservation as an empty closed set.
            if (version == 2 && !named (s) && (mode == Checkpoint.CLOSE || flag (s, "tracking_stopped")) &&
                docs (s).get_length () == 0) {
                if (before == null) return false;
                c.drop (str (s, "session_id"));
                return true;
            }
            if (!named (s) && !c.fallback && before != null &&
                comparable (s, final_view).equal (comparable (before, final_view))) {
                if (paired || num (s, "closed_at") != num (before, "closed_at")) {
                    s.set_int_member ("saved_at", num (before, "saved_at"));
                    c.put (s, expected, false);
                    if (num (s, "closed_at") > 0) trim (c, str (s, "session_id"));
                    return true;
                }
                snap.record = before;
                return false;
            }
            c.put (s, expected);
            if (!named (s)) {
                string id = str (s, "session_id");
                if (docs (s).get_length () == 0 && !paired && str (s, "current_session_id") == "") c.drop (id);
                trim (c, id);
            }
            return true;
        }
        public Catalog manage (Json.Object entry, string? name, string? preserve_for = null) throws Error {
            return change ((c) => {
                var id = str (entry, "session_id");
                var s = c.lookup (id);
                if (s == null || num (s, "generation") != num (entry, "generation"))
                    throw new IOError.BUSY (_ ("Session changed. Refresh the list."));
                if (preserve_for != null) {
                    if (version == 2) throw new IOError.NOT_SUPPORTED (_ ("Open the set and save its layout."));
                    var copy = duplicate (s);
                    var tabs = new Json.Array ();
                    for (uint i = 0; i < docs (s).get_length (); i++) {
                        var d = docs (s).get_object_element (i);
                        payload (d, "base");
                        payload (d, "draft");
                        var tab = duplicate (d);
                        if (str (tab, "source_uri") != "") tab.remove_member ("previous_draft");
                        tabs.add_object_element (tab);
                    }
                    copy.set_array_member ("documents", tabs);
                    copy.set_string_member ("type", "named");
                    copy.set_string_member ("window_id", preserve_for);
                    copy.set_string_member ("session_id", uuid ());
                    copy.set_string_member ("name", name);
                    copy.set_int_member ("created", now ());
                    c.put (copy, 0);
                } else {
                    Lease? check = null;
                    if (!named (s)) check = claim (str (s, "window_id"));
                    if (name == null) c.drop (id);
                    else {
                        s.set_string_member ("name", name);
                        c.put (s, num (s, "generation"), false);
                    }
                }
            });
        }
        private void check_location (Json.Object d, string[] rules, Mounts table) throws Error {
            string uri = str (d, "source_uri");
            if (uri == "") return;
            var safe = safe_location (uri);
            if (safe == null || explicitly_excluded (safe, rules, table, d) || known_exclusion (d, rules, table))
                throw new IOError.BUSY (_ ("File exclusions changed. Retry the checkpoint."));
        }

        public ExclusionReview review_exclusions (string[] dirs, Gee.List<Lease> owned,
                                                 ExclusionReview? confirmed = null) throws Error {
            var guard = writer ();
            var c = latest ();
            if (c.fallback)
                throw new IOError.INVALID_DATA (_ ("Repair the damaged catalog before removing records."));
            Catalog? prior = regular (previous) ? parse (previous) : null;
            var review = new ExclusionReview (dirs);
            var guards = new Gee.ArrayList<Lease> ();
            bool changed = review.scan (this, c, "current", owned, guards);
            bool old_changed = prior != null && review.scan (this, prior, "previous", owned, guards);
            if (confirmed == null) return review;
            if (!review.same_scope (confirmed))
                throw new IOError.BUSY (_ ("The matching files or the windows using them changed. Review them again."));
            if (policy != null) {
                var active = policy.get_strv ("exclude");
                foreach (var rule in dirs)
                    if (!(rule in active)) throw new IOError.BUSY (_ ("Exclusions changed. Review them again."));
            }
            publish_cleanup (c, prior, changed, old_changed);
            review.remaining_bytes = usage_locked (c, true, out review.removed_files, out review.removed_bytes);
            return review;
        }

        private void publish_cleanup (Catalog c, Catalog? prior, bool changed, bool old_changed) throws Error {
            // Never rotate the unsanitized primary into the backup. A failed
            // first write leaves the primary intact. A later interruption can
            // be retried even when only unreferenced objects remain.
            if (old_changed || (prior == null && changed)) {
                var backup = prior ?? c;
                publish_file (previous, serialize (backup));
                if (encode (parse (previous).root) != encode (backup.root))
                    throw new IOError.INVALID_DATA (_ ("Could not verify the previous recovery catalog."));
            }
            if (changed) {
                publish_file (current, serialize (c));
                if (encode (parse (current).root) != encode (c.root))
                    throw new IOError.INVALID_DATA (_ ("Could not verify the current recovery catalog."));
            }
        }

        private bool remove_tab (Catalog c, string id, string wid, string doc_id, bool live,
                                 Gee.Map<string,string> removed) throws Error {
            var s = c.lookup (id);
            if (s == null) return false;
            if (named (s) || str (s, "window_id") != wid)
                throw new IOError.BUSY (_ ("This recovery set belongs to another window."));
            var keep = new Json.Array ();
            for (uint i = 0; i < docs (s).get_length (); i++) {
                var d = docs (s).get_object_element (i);
                if (str (d, "document_id") != doc_id) {
                    keep.add_object_element (d);
                    continue;
                }
                include_objects (removed, d);
                if (d.has_member ("previous_draft"))
                    include_objects (removed, d.get_object_member ("previous_draft"));
            }
            if (keep.get_length () == docs (s).get_length ()) return false;
            c.retain_documents (s, keep, live);
            c.root.set_int_member ("generation", num (c.root, "generation") + 1);
            return true;
        }

        // The same URI can belong to several independent drafts. A tab opt-out
        // applies only to its document ID within this window's automatic set.
        public Catalog forget_tab (string id, string wid, string doc_id, int64 expected, Lease? held,
                                   out string? incomplete) throws Error {
            incomplete = null;
            var guard = writer ();
            var c = latest ();
            if (version != 2 || c.fallback)
                throw new IOError.INVALID_DATA (_ ("Repair the recovery catalog before removing records."));
            var owner = held ?? claim (wid);
            var s = c.lookup (id);
            if (!owner.owns (path + "/locks/" + wid) || (s == null ? 0 : num (s, "generation")) != expected)
                throw new IOError.BUSY (_ ("The recovery set changed. Retry after checking Manage Sessions."));
            Catalog? prior = regular (previous) ? parse (previous) : null;
            var removed = new Gee.HashMap<string,string> ();
            bool changed = remove_tab (c, id, wid, doc_id, held != null, removed);
            bool old_changed = prior != null && remove_tab (prior, id, wid, doc_id, held != null, removed);
            try {
                publish_cleanup (c, prior, changed, old_changed);
                if (!removed.is_empty) {
                    var keep = references (c);
                    if (prior != null) keep.set_all (references (prior));
                    foreach (var key in removed.keys) {
                        if (keep.has_key (key) || !Uuid.string_is_valid (key)) continue;
                        string file = objects + "/" + key;
                        if (regular (file) && FileUtils.unlink (file) != 0)
                            throw new IOError.FAILED (_ ("Could not remove unused recovery files."));
                    }
                }
                return c;
            } catch (Error e) {
                // Publication may have completed before object cleanup failed.
                // Resume the live writer at the actual generation on disk.
                incomplete = e.message;
                return latest ();
            }
        }

        public int64 usage (bool clean, out int removed_files = null, out int64 removed_bytes = null) throws Error {
            var guard = writer ();
            return usage_locked (latest (), clean, out removed_files, out removed_bytes);
        }
        private int64 usage_locked (Catalog c, bool clean, out int removed_files,
                                    out int64 removed_bytes) throws Error {
            removed_files = 0;
            removed_bytes = 0;
            if (clean && c.fallback)
                throw new IOError.INVALID_DATA (_ ("Repair the damaged catalog before cleaning unused recovery files."));
            var refs = references (c);
            if (regular (previous)) refs.set_all (references (parse (previous)));
            var dir = Dir.open (objects);
            string? id;
            int64 total = 0;
            while ((id = dir.read_name ()) != null) {
                string file = objects + "/" + id;
                if (!Uuid.string_is_valid (id)) continue;
                int64 size;
                if (!regular (file, out size)) continue;
                if (clean && !refs.has_key (id)) {
                    if (FileUtils.unlink (file) != 0)
                        throw new IOError.FAILED (_ ("Cleanup incomplete. Retry removing unused recovery files."));
                    removed_files++;
                    removed_bytes += size;
                    continue;
                }
                total += size;
            }
            return total;
        }

        // Background deletion requires positive evidence from both generations.
        // In particular, never use latest()'s empty or fallback catalog here.
        private Gee.Map<string,string> maintenance_references () throws Error {
            var keep = references (decode_catalog (read_record (current), 2, true));
            keep.set_all (references (decode_catalog (read_record (previous), 2, true)));
            return keep;
        }

        private static int64 private_mtime (string file) {
            Posix.Stat st;
            if (Posix.lstat (file, out st) != 0 || !private_file (st)) return 0;
            return (int64) st.st_mtim.tv_sec * TimeSpan.SECOND + st.st_mtim.tv_nsec / 1000;
        }

        private static bool old_file (string file, int64 cutoff) {
            int64 modified = private_mtime (file);
            return modified > 0 && modified <= cutoff;
        }

        protected virtual void remove_old_files (Gee.List<string> candidates, int64 cutoff) throws Error {
            var guard = writer (false, false, true);
            var keep = maintenance_references ();
            foreach (var id in candidates) {
                if (!Uuid.string_is_valid (id) || keep.has_key (id)) continue;
                string file = objects + "/" + id;
                if (old_file (file, cutoff)) FileUtils.unlink (file);
            }
        }

        internal void maintain (int64 at) throws Error {
            if (version != 2) return;
            Gee.Map<string,string> keep;
            {
                var guard = writer (false, false, true);
                // An empty marker coordinates windows, processes and restarts.
                // Reserve the pass before releasing the lock for enumeration.
                string stamp = path + "/locks/maintenance";
                bool clock_reversed = false;
                if (regular (stamp)) {
                    int64 last = private_mtime (stamp);
                    if (last <= 0) return;
                    clock_reversed = last > at;
                    if (!clock_reversed && last > at - TimeSpan.DAY) return;
                }
                if (!regular (current) || !regular (previous)) return;
                keep = maintenance_references ();
                durable (stamp, "");
                // After a clock correction start a fresh 24-hour interval.
                // Never use a future timestamp to authorize an early deletion.
                if (clock_reversed) return;
            }
            // The immutable file's mtime is the only age available after a
            // crash. Recheck both age and reachability under short writer leases.
            int64 cutoff = at - 7 * TimeSpan.DAY;
            var candidates = new Gee.ArrayList<string> ();
            var dir = Dir.open (objects);
            string? id;
            while ((id = dir.read_name ()) != null) {
                if (!Uuid.string_is_valid (id) || keep.has_key (id) || !old_file (objects + "/" + id, cutoff))
                    continue;
                candidates.add (id);
                if (candidates.size == 128) {
                    remove_old_files (candidates, cutoff);
                    candidates.clear ();
                }
            }
            if (!candidates.is_empty) remove_old_files (candidates, cutoff);
        }

        // Both operations hold the destination writer lease until the
        // verified catalogs and their header are visible together.
        private void begin_encrypted (Vault key) throws Error {
            durable (path + "/moved", "incomplete");
            require_encryption = true;
            vault = key;
            durable_bytes (header, key.header);
            if (key.header.compare (private_bytes (header)) != 0)
                throw new IOError.INVALID_DATA (_ ("Recovery key verification failed."));
        }

        private void finish_encrypted () throws Error {
            if (FileUtils.unlink (path + "/moved") != 0)
                throw new IOError.FAILED (_ ("Could not finalize the new encrypted store."));
            int fd = Posix.open (path, Posix.O_RDONLY | Posix.O_DIRECTORY | Posix.O_NOFOLLOW);
            bool synced = fd >= 0 && Posix.fsync (fd) == 0;
            if (fd >= 0) Posix.close (fd);
            if (!synced) throw new IOError.FAILED (_ ("Cannot sync encrypted directory."));
        }

        // Only the candidate is inspected. The configured folder can be on
        // an absent volume. Never bootstrap a missing or plaintext candidate.
        public Store open_encrypted (string destination, string password) throws Error {
            if (!Path.is_absolute (destination) || below (destination, path) || below (path, destination))
                throw new IOError.INVALID_ARGUMENT (_ ("Choose a separate encrypted recovery folder."));
            Posix.Stat st;
            if (Posix.lstat (destination, out st) != 0)
                throw new IOError.NOT_FOUND (_ ("Recovery folder not found. Check that the volume is mounted."));
            private_dir (destination);
            var dest = new Store (destination, version);
            dest.check_marker (true);
            dest.unlock (password);
            dest.policy = policy;
            dest.retention = retention;
            return dest;
        }

        // Starting over must not read or mark the locked folder, including
        // when the old volume is absent. Do not import legacy paths either.
        public Store start_encrypted (string destination, string password) throws Error {
            if (below (destination, path) || below (path, destination))
                throw new IOError.INVALID_ARGUMENT (_ ("Choose a separate empty recovery folder."));
            private_dir (destination);
            if (Dir.open (destination).read_name () != null)
                throw new IOError.EXISTS (_ ("Choose an empty recovery directory."));
            var dest = new Store (destination, version);
            var guard = dest.writer (false, true);
            dest.begin_encrypted (new Vault.create (password));
            var empty = new Catalog (version);
            empty.root.set_int_member ("generation", 1);
            empty.root.set_boolean_member ("imported", true);
            dest.publish_file (dest.current, serialize (empty));
            if (encode (dest.parse (dest.current).root) != encode (empty.root))
                throw new IOError.INVALID_DATA (_ ("New encrypted catalog verification failed."));
            dest.finish_encrypted ();
            dest.policy = policy;
            dest.retention = retention;
            return dest;
        }

        public Store migrate (string destination, Gee.Collection<string> owned_windows, Gee.List<Lease>? new_locks = null,
                              string? password = null, Verify? before_mark = null) throws Error {
            var dest = new Store (destination, version);
            if (password != null && (dest.path == path || encrypted))
                throw new IOError.INVALID_ARGUMENT (_ ("Encrypt into a separate empty recovery directory."));
            if (dest.path == path) return this;
            var guard = writer ();
            var source = latest ();
            if (source.fallback) throw new IOError.INVALID_DATA (_ ("Repair damaged catalog before moving."));
            if (dest.path.has_prefix (path + "/") || path.has_prefix (dest.path + "/"))
                throw new IOError.INVALID_ARGUMENT (_ ("Choose a separate empty folder."));
            private_dir (dest.path);
            if (Dir.open (dest.path).read_name () != null)
                throw new IOError.EXISTS (_ ("Choose an empty recovery directory."));
            var locks = Dir.open (path + "/locks");
            string? wid;
            while ((wid = locks.read_name ()) != null) {
                if (!Uuid.string_is_valid (wid) || owned_windows.contains (wid)) continue;
                var test = claim (wid);
            }
            var lock2 = dest.writer (false, true);
            if (password != null || encrypted)
                dest.begin_encrypted (password == null ? vault : new Vault.create (password));
            // For first-time encryption only the destination can seal data.
            var output = dest.encrypted ? dest : this;
            var refs = references (source);
            Catalog? prior = regular (previous) ? parse (previous) : null;
            if (prior != null) refs.set_all (references (prior));
            foreach (var id in refs.keys) {
                output.publish_file (dest.objects + "/" + id, fetch (id, refs[id]));
                dest.fetch (id, refs[id]);
            }
            if (prior != null) {
                output.publish_file (dest.previous, serialize (prior));
                if (encode (dest.parse (dest.previous).root) != encode (prior.root))
                    throw new IOError.INVALID_DATA (_ ("Previous catalog verification failed."));
            }
            output.publish_file (dest.current, serialize (source));
            if (encode (dest.parse (dest.current).root) != encode (source.root))
                throw new IOError.INVALID_DATA (_ ("Destination verification failed."));
            dest.load_registrations (source);
            dest.retention = retention;
            dest.policy = policy;
            if (new_locks != null) {
                foreach (var id in owned_windows) new_locks.add (dest.claim (id));
            }
            if (dest.encrypted) dest.finish_encrypted ();
            if (new_locks != null) {
                if (before_mark != null) before_mark ();
                // Never put the destination pathname into an encrypted backup.
                if (encrypted) vault.write (path + "/moved", dest.path);
                else durable (path + "/moved", dest.path);
            }
            return dest;
        }
    }
}

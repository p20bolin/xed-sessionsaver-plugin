// SPDX-FileCopyrightText: 2026 Peter Bolin
// SPDX-License-Identifier: GPL-3.0-only
namespace SessionSaverPlugin {
    internal const int LAYOUT_LIMIT = 10 * 1024 * 1024;

    // Rebuild hierarchical references from the non-secret parts. Never fall
    // back to a raw URI, a parse name, or an untrusted display name.
    internal string? safe_location (string uri, bool for_exclusion = false) {
        try {
            string? scheme, host, path, query, fragment;
            int port;
            Uri.split (uri, UriFlags.ENCODED_PATH, out scheme, null, out host, out port,
                       out path, out query, out fragment);
            if (scheme == null || host == null || path == null || !path.has_prefix ("/")) return null;
            if (scheme == "file") {
                if (host != "" || !uri.has_prefix ("file:///") ||
                    query != null || fragment != null) return null;
                var f = File.new_for_uri (uri);
                return f.get_path () == null ? null : f.get_uri ();
            }
            var decoded = Uri.unescape_string (path);
            if (host == "" || decoded == null || !decoded.validate () ||
                decoded.contains (";") || decoded.contains ("=") ||
                !(scheme in new string[] {"sftp", "ssh", "ftp", "ftps", "smb",
                    "dav", "davs", "http", "https", "nfs", "afp"})) return null;
            // Compare decoded, case-folded aliases for exclusions even
            // when the server ignores case. Never widen grants this way.
            if (for_exclusion)
                return Uri.join (UriFlags.NONE, scheme, null, host.ascii_down (), port,
                                 Filename.canonicalize (decoded.casefold ().normalize ()), null, null);
            return Uri.join (UriFlags.ENCODED_PATH, scheme, null, host.ascii_down (),
                             port, path, null, null);
        } catch (UriError e) { return null; }
    }

    private bool matches_prefix (string uri, string root) {
        return below (uri, root.has_suffix ("/") ? root.substring (0, root.length - 1) : root);
    }

    internal bool explicitly_excluded (string safe, string[] exclusions, Mounts? mounts = null,
                                       Json.Object? record = null) {
        if (exclusions.length == 0) return false;
        if (safe.has_prefix ("file:///")) {
            string path = File.new_for_uri (safe).get_path ();
            var table = mounts ?? new Mounts ();
            var actual = table.exclusion_path (path);
            foreach (var skip in exclusions) {
                if (!Path.is_absolute (skip)) continue;
                var dir = Filename.canonicalize (skip);
                if (below (path, dir) || (actual != null &&
                    below (actual, table.exclusion_path (dir) ?? dir))) return true;
            }
            return table.network_excluded (path, exclusions, record);
        }
        var candidate = safe_location (safe, true);
        if (candidate == null) return true;
        foreach (var skip in exclusions) {
            if (skip == "" || Path.is_absolute (skip)) continue;
            var root = safe_location (skip);
            if (root == null) continue;
            if (matches_prefix (safe, root)) return true;
            var alias = safe_location (root, true);
            if (alias != null && matches_prefix (candidate, alias)) return true;
        }
        return false;
    }

    internal enum Coverage { COVERED, REFERENCE, OMITTED }

    // The last verified mount and relative path can still identify the
    // original when a symlink was removed or retargeted after capture.
    internal bool known_exclusion (Json.Object record, string[] rules, Mounts mounts) {
        string root = str (record, "source_mount");
        string name = str (record, "source_relative_path");
        if (rules.length == 0 || !Path.is_absolute (root) || name == "") return false;
        string path = Filename.canonicalize (name, root);
        return below (path, root) && (explicitly_excluded (File.new_for_path (path).get_uri (), rules, mounts, record) ||
            (MountGrant.managed (str (record, "protected_id")) && MountGrant.excluded (path, rules, mounts)));
    }

    // Only this transient object knows about omitted tabs. The dialog and
    // worker operate on metadata copies, never on live GTK buffers.
    internal class LayoutTab : Object {
        public Json.Object info;
        public string label;
        public bool dirty;
        public bool opted_out;
        public bool large;
        public Coverage kind;
        public string? location;
        public bool sourced { get { return str (info, "source_uri") != ""; } }

        private int limit;
        public LayoutTab (Json.Object meta, string name, bool edited, bool excluded, bool oversize,
                          int limit = LAYOUT_LIMIT) {
            this.limit = limit;
            info = duplicate (meta);
            label = name;
            dirty = edited;
            opted_out = excluded;
            large = oversize;
        }
        public void classify (Mounts mounts, string[] filters) {
            kind = Coverage.OMITTED;
            if (opted_out) return;
            if (!sourced) {
                if (!large) kind = Coverage.COVERED;
                return;
            }
            location = safe_location (str (info, "source_uri"));
            if (location == null || explicitly_excluded (location, filters, mounts, info) ||
                known_exclusion (info, filters, mounts) ||
                mounts.excluded_drive_path (location, filters)) return;
            kind = Coverage.REFERENCE;
            if (large) return;
            // Only the exact account-bearing URI can match a remote grant.
            // Keep location sanitized for the separate named reference.
            string source = location.has_prefix ("file:///") ? location : str (info, "source_uri");
            var disk = mounts.inspect (source, filters, info);
            if (!disk.covered) return;
            Posix.Stat st = {};
            if (!disk.remote && !disk.network && disk.available && Posix.stat (File.new_for_uri (location).get_path (), out st) == 0 &&
                st.st_size > limit) { large = true; return; }
            kind = Coverage.COVERED;
            if (disk.blocked) {
                info.set_string_member ("source_status", disk.unavailable_status);
                info.set_boolean_member ("detached", true);
            } else disk.remember (info);
        }
        public void verify (Mounts mounts, string[] filters) throws Error {
            var current = new LayoutTab (info, label, dirty, opted_out, large, limit);
            current.classify (mounts, filters);
            if (kind != current.kind || location != current.location ||
                str (info, "source_status") != str (current.info, "source_status"))
                throw new IOError.BUSY (_ ("Recovery coverage changed. Review the file list and try again."));
        }

        // Use an allowlist. In particular, a missing source with a detached
        // draft is still a file reference, even when Xed gives it no location.
        public Json.Object reference () {
            var d = new Json.Object ();
            d.set_string_member ("document_id", str (info, "document_id"));
            d.set_string_member ("source_uri", location);
            if (kind == Coverage.REFERENCE ||
                (!location.has_prefix ("file:///") && location != str (info, "source_uri"))) {
                d.set_boolean_member ("reference_only", true);
                return d;
            }
            d.set_string_member ("origin", !location.has_prefix ("file:///") ? "remote" :
                (str (info, "protected_id") == "" ? "local" : "protected"));
            d.set_string_member ("display_name", File.new_for_uri (location).get_basename () ?? location);
            SourceMount.copy_identity (info, d);
            foreach (var key in new string[] {"encoding", "newline", "implicit_newline", "bom",
                    "bom_in_buffer", "cursor_offset", "selection_bound", "source_status"})
                if (info.has_member (key)) d.set_member (key, info.get_member (key).copy ());
            return d;
        }
    }

    internal void validate_layout (Json.Object s) throws Error {
        for (uint i = 0; i < docs (s).get_length (); i++) {
            var d = docs (s).get_object_element (i);
            string uri = str (d, "source_uri");
            if (uri == "" && str (d, "origin") == "untitled") continue;
            if (uri == "" || uri != safe_location (uri) || flag (d, "modified"))
                throw new IOError.INVALID_DATA (_ ("Invalid named file reference."));
            foreach (var key in d.get_members ()) {
                if (key == "source_uri" || key == "reference_only" || key == "document_id") continue;
                if (flag (d, "reference_only") || key.has_suffix ("_sha256") ||
                    key.has_suffix ("_object") || key == "previous_draft")
                    throw new IOError.INVALID_DATA (_ ("Unexpected data in named file reference."));
            }
        }
    }
}

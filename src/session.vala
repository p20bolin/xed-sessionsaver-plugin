// SPDX-FileCopyrightText: 2021-2022 Nicola Tudino
// SPDX-FileCopyrightText: 2026 Peter Bolin
// SPDX-License-Identifier: GPL-3.0-only
// Based on SessionSaver and Restore Tabs. Modified since 2026 in this fork.

namespace SessionSaverPlugin {

    internal const string SCHEMA = "com.github.tudo75.xed-sessionsaver-plugin";
    internal const string RESTORE_SCHEMA = "com.github.tudo75.xed-restore-tabs-plugin";
    internal string uuid () { return Uuid.string_random (); }
    internal int by_time (int64 a, int64 b) { return a == b ? 0 : (a < b ? -1 : 1); }
    internal int64 now () { return get_real_time (); }
    internal string digest (string text) { return Checksum.compute_for_string (ChecksumType.SHA256, text); }

    // Small, typed accessors keep the on-disk schema independent of GTK and GObject.
    internal string str (Json.Object o, string key) {
        return o.get_string_member_with_default (key, "");
    }
    internal int64 num (Json.Object o, string key) {
        return o.get_int_member_with_default (key, 0);
    }
    internal bool flag (Json.Object o, string key) {
        return o.get_boolean_member_with_default (key, false);
    }
    internal string encode (Json.Object o) {
        var node = new Json.Node (Json.NodeType.OBJECT);
        node.set_object (o);
        return Json.to_string (node, false);
    }
    internal Json.Object duplicate (Json.Object o) {
        var copy = new Json.Object ();
        foreach (var k in o.get_members ()) copy.set_member (k, o.get_member (k).copy ());
        return copy;
    }
    internal Json.Object document (string uri, string name) {
        var d = new Json.Object ();
        d.set_string_member ("document_id", uuid ());
        d.set_string_member ("display_name", name);
        d.set_string_member ("source_uri", uri);
        d.set_string_member ("origin", uri == "" ? "untitled" : "local");
        d.set_string_member ("source_status", uri == "" ? "none" : "available");
        return d;
    }
    internal Json.Object session (string window_id, string name = "") {
        var s = new Json.Object ();
        s.set_string_member ("session_id", uuid ());
        s.set_string_member ("window_id", window_id);
        s.set_string_member ("type", name == "" ? "automatic" : "named");
        s.set_string_member ("name", name);
        s.set_int_member ("created", now ());
        s.set_array_member ("documents", new Json.Array ());
        return s;
    }
    internal bool named (Json.Object s) { return str (s, "type") == "named"; }
    // Equality of the visible text alone cannot establish that a later
    // save would have the same effect. Unknown bases stay independent.
    internal bool same_draft (Json.Object a, string? base_a, string text_a,
                              Json.Object b, string? base_b, string text_b) {
        if (base_a == null || base_a != base_b || text_a != text_b ||
            !a.has_member ("uncertain") || !b.has_member ("uncertain") ||
            flag (a, "uncertain") || flag (b, "uncertain")) return false;
        foreach (var key in new string[] {"source_uri", "source_sha256", "encoding", "newline"})
            if (str (a, key) == "" || str (a, key) != str (b, key)) return false;
        foreach (var key in new string[] {"source_mount", "filesystem_uuid", "backing_uuid",
                                         "source_device", "source_inode", "protected_id"})
            if (str (a, key) != str (b, key)) return false;
        foreach (var key in new string[] {"bom", "implicit_newline"})
            if (!a.has_member (key) || !b.has_member (key) || flag (a, key) != flag (b, key)) return false;
        return flag (a, "bom_in_buffer") == flag (b, "bom_in_buffer");
    }
    internal unowned Json.Array docs (Json.Object s) { return s.get_array_member ("documents"); }
    internal bool scratchpad (Json.Object d) {
        return str (d, "source_uri") == "" && str (d, "origin") == "untitled";
    }
    internal bool unresolved (Json.Object d) {
        string status = str (d, "source_status");
        // A minimal reference has no status until an open attempt.
        if (status == "" && flag (d, "reference_only")) return flag (d, "detached");
        return flag (d, "detached") || (status != "available" && status != "none");
    }
    internal int count (Json.Object s, bool issues = false) {
        int n = 0;
        for (uint i = 0; i < docs (s).get_length (); i++) {
            var d = docs (s).get_object_element (i);
            if (issues ? unresolved (d) : flag (d, "modified")) n++;
        }
        return n;
    }
    internal int64 last_use (Json.Object s) {
        return int64.max (num (s, "saved_at"), num (s, "closed_at"));
    }
    internal string unresolved_count (int n) {
        return dngettext (SCHEMA, "%d unresolved", "%d unresolved", n).printf (n);
    }

    // Only presentation uses translated labels. The catalog and save guards
    // always operate on the original source_status codes.
    internal unowned string source_label (string status) {
        switch (status) {
            case "unavailable": return _ ("Source unavailable");
            case "unreadable": return _ ("Source unreadable");
            case "missing": return _ ("Source missing");
            case "over size limit": return _ ("Source over size limit");
            // Translators: the stored document failed verification, even if it has no source file.
            case "damaged": return C_ ("stored document", "Damaged");
            case "conflict": return _ ("Conflict");
            case AddressChange.STATUS: return _ ("Server address changed");
            case "available": return _ ("Source returned");
            // Translators: status of a file in a location the user excluded from recovery.
            case "excluded": return _ ("Excluded");
            default: return _ ("Check source");
        }
    }

    internal string tab_count (uint n) {
        return dngettext (SCHEMA, "%u tab", "%u tabs", n).printf (n);
    }
    internal string title (Json.Object s) {
        if (str (s, "name") != "") return str (s, "name");
        var a = docs (s);
        if (a.get_length () == 0) return _ ("Empty window");
        string label = str (a.get_object_element (0), "display_name");
        if (a.get_length () > 1) label += ", " + str (a.get_object_element (1), "display_name");
        if (a.get_length () > 2) label += " + %u".printf (a.get_length () - 2);
        return label;
    }

    internal class Catalog : Object {
        public Json.Object root;
        public Json.Object sessions;
        public Json.Array events;
        public bool fallback;
        public Catalog (int version = 1) {
            root = new Json.Object ();
            root.set_int_member ("version", version);
            sessions = new Json.Object ();
            events = new Json.Array ();
            root.set_object_member ("sessions", sessions);
            root.set_array_member ("named_save_history", events);
        }
        public Json.Object? lookup (string id) {
            return sessions.has_member (id) ? sessions.get_object_member (id) : null;
        }
        public Json.Object? latest (string wid, string id = "") {
            for (uint i = events.get_length (); i > 0; i--) {
                var e = events.get_object_element (i - 1);
                if (str (e, "window_id") == wid && (id == "" || str (e, "session_id") == id))
                    return e;
            }
            return null;
        }
        private Json.Object? layout_of (Json.Object s) {
            var layout = lookup (str (s, "current_session_id"));
            return layout == null || !named (layout) || num (root, "version") != 2 ? null : layout;
        }
        // Flag each tab whose draft differs from the associated layout.
        // A named layout owns a copy of each saved scratchpad. Reopening
        // creates new document IDs, so consume one matching hash per tab.
        // Keep GTK's modified flag and the actual drafts intact.
        public bool[] changed_drafts (Json.Object s) {
            var changed = new bool[docs (s).get_length ()];
            var layout = layout_of (s);
            if (layout == null) return changed;
            var saved = new Gee.HashMultiSet<string> ();
            for (uint i = 0; i < docs (layout).get_length (); i++) {
                var d = docs (layout).get_object_element (i);
                string hash = str (d, "draft_sha256");
                if (str (d, "origin") == "untitled" && hash != "" && str (d, "draft_object") != "")
                    saved.add (hash);
            }
            for (uint i = 0; i < changed.length; i++) {
                var d = docs (s).get_object_element (i);
                changed[i] = flag (d, "modified") && scratchpad (d) && !saved.remove (str (d, "draft_sha256"));
            }
            return changed;
        }
        // The tabs with work that the associated layout lacks. This decides
        // what to offer, highlight and retain. Totals says what to display.
        public int pending_count (Json.Object s) {
            if (layout_of (s) == null) return count (s);
            var changed = changed_drafts (s);
            int pending = 0;
            for (uint i = 0; i < changed.length; i++) {
                var d = docs (s).get_object_element (i);
                if (changed[i] || (flag (d, "modified") && !scratchpad (d))) pending++;
            }
            return pending;
        }
        public bool associated (string wid, Json.Object s) {
            return str (s, "window_id") == wid || latest (wid, str (s, "session_id")) != null;
        }
        // Both exclusion paths must remove previews and repair active-tab IDs
        // without turning a privacy edit into a new save.
        public void retain_documents (Json.Object s, Json.Array keep, bool local) throws Error {
            if (keep.get_length () == 0 && (named (s) || !local)) {
                drop (str (s, "session_id"));
                return;
            }
            s.set_array_member ("documents", keep);
            foreach (var key in new string[] {"preview", "preview_name", "preview_uri"})
                s.remove_member (key);
            string active = str (s, "active_document_id");
            if (active != "") {
                bool found = false;
                for (uint i = 0; i < keep.get_length (); i++)
                    if (str (keep.get_object_element (i), "document_id") == active) found = true;
                if (!found) {
                    if (keep.get_length () > 0)
                        s.set_string_member ("active_document_id", str (keep.get_object_element (0), "document_id"));
                    else s.set_null_member ("active_document_id");
                }
            }
            put (s, num (s, "generation"), false);
        }
        public void drop (string id) {
            sessions.remove_member (id);
            if (num (root, "version") == 2) {
                // A deletion is not a new checkpoint. A live writer with the
                // old association also checks it under the publication lock.
                foreach (var key in sessions.get_members ()) {
                    var s = lookup (key);
                    if (!named (s) && str (s, "current_session_id") == id)
                        s.set_null_member ("current_session_id");
                }
            }
            for (uint i = events.get_length (); i > 0; i--)
                if (str (events.get_object_element (i - 1), "session_id") == id)
                    events.remove_element (i - 1);
        }
        public void put (Json.Object s, int64 expected, bool saving = true) throws Error {
            string id = str (s, "session_id");
            var before = lookup (id);
            if ((before == null ? 0 : num (before, "generation")) != expected)
                throw new IOError.BUSY (_ ("Session changed in another window. Refresh and confirm again or save under another name."));
            if (named (s)) {
                if (num (root, "version") == 2) validate_layout (s);
                foreach (var other in sessions.get_members ())
                    if (other != id && named (lookup (other)) && str (lookup (other), "name") == str (s, "name"))
                        throw new IOError.EXISTS (_ ("That name is in use. Choose another name or update the existing session."));
            } else if (num (root, "version") == 2) {
                var current = lookup (str (s, "current_session_id"));
                if (current == null || !named (current)) s.set_null_member ("current_session_id");
                if (!s.has_member ("opened_from")) s.set_null_member ("opened_from");
                if (!s.has_member ("closed_at")) s.set_null_member ("closed_at");
                foreach (var key in new string[] {"set_aside", "announced", "tracking_stopped"})
                    if (!s.has_member (key)) s.set_boolean_member (key, false);
            }
            int64 next = num (root, "generation") + 1;
            s.set_int_member ("generation", next);
            if (saving) s.set_int_member ("saved_at", now ());
            if (before != null) s.set_int_member ("created", num (before, "created"));
            sessions.set_object_member (id, s);
            if (saving && named (s) && str (s, "window_id") != "") {
                var e = new Json.Object ();
                e.set_string_member ("window_id", str (s, "window_id"));
                e.set_string_member ("session_id", id);
                e.set_int_member ("saved_at", num (s, "saved_at"));
                e.set_int_member ("sequence", next);
                events.add_object_element (e);
            }
        }
    }

    internal class Listing : Object {
        public bool grouped = true;
        public bool current_only;
        public bool issues_only;
        public bool descending = true;
        public int filter;
        public int order = 1;
        public string wid;
        public Catalog catalog;
        private string current_name;
        public Listing (Catalog c, string window_id, string current_name = "") {
            catalog = c;
            wid = window_id;
            this.current_name = current_name;
        }
        public bool associated (Json.Object s) {
            return (named (s) && str (s, "session_id") == current_name) || catalog.associated (wid, s);
        }
        public int group (Json.Object s) {
            if (unresolved_tabs (s) > 0 || flag (s, "damaged")) return 0;
            if (associated (s)) return 1;
            return named (s) ? 2 : 3;
        }
        public bool includes (Json.Object s) {
            bool current = associated (s);
            bool issue = group (s) == 0;
            if ((current_only && !current) || (issues_only && !issue)) return false;
            switch (filter) {
                case 1: return named (s);
                case 2: return !named (s);
                case 3: return issue;
                case 4: return current;
                default: return true;
            }
        }
        public int compare (Json.Object a, Json.Object b) {
            return compare_groups (a, b, group (a), group (b));
        }
        private int compare_groups (Json.Object a, Json.Object b, int ga, int gb) {
            int value = ga - gb;
            if (grouped && value != 0 && order != 0) return value;
            switch (order) {
                case 1: value = by_time (num (a, "saved_at"), num (b, "saved_at")); break;
                case 2: value = title (a).collate (title (b)); break;
                case 3: value = (int) docs (a).get_length () - (int) docs (b).get_length (); break;
            }
            if (value == 0) return strcmp (str (a, "session_id"), str (b, "session_id"));
            return descending ? -value : value;
        }

        // Filter individual records first. Only a visible layout can
        // lead a block. Its rows are siblings so each expands separately.
        public Gee.ArrayList<SessionBlock> blocks () {
            var result = new Gee.ArrayList<SessionBlock> ();
            var layouts = new Gee.HashMap<string,SessionBlock> ();
            var sets = new Gee.ArrayList<Json.Object> ();
            foreach (var id in catalog.sessions.get_members ()) {
                var s = catalog.lookup (id);
                if (!includes (s)) continue;
                if (grouped && !named (s)) { sets.add (s); continue; }
                var block = new SessionBlock (s, group (s));
                result.add (block);
                if (named (s)) layouts[id] = block;
            }
            foreach (var s in sets) {
                var block = layouts[str (s, "current_session_id")];
                if (block == null) {
                    result.add (new SessionBlock (s, group (s)));
                    continue;
                }
                block.group = int.min (block.group, group (s));
                if (catalog.pending_count (s) > 0) block.pending.add (s);
                else block.clean.add (s);
            }
            foreach (var block in result) {
                block.pending.sort (SessionBlock.newest);
                block.clean.sort (SessionBlock.newest);
            }
            result.sort ((a, b) => compare_groups (a.lead, b.lead, a.group, b.group));
            return result;
        }
    }

    internal class SessionBlock : Object {
        public Json.Object lead;
        public int group;
        public Gee.ArrayList<Json.Object> pending = new Gee.ArrayList<Json.Object> ();
        public Gee.ArrayList<Json.Object> clean = new Gee.ArrayList<Json.Object> ();
        public SessionBlock (Json.Object lead, int group) {
            this.lead = lead;
            this.group = group;
        }
        public static int newest (Json.Object a, Json.Object b) {
            int by_date = by_time (num (b, "saved_at"), num (a, "saved_at"));
            return by_date != 0 ? by_date : strcmp (str (a, "session_id"), str (b, "session_id"));
        }
    }

    // Snapshot payloads live only until the worker publishes immutable objects.
    internal class Snapshot : Object {
        public Json.Object record;
        // An open draft can become oversized or newly excluded. Keep only
        // the identity needed to find its last checkpoint under the lock.
        public Gee.List<Json.Object> retain_drafts = new Gee.ArrayList<Json.Object> ();
        public void keep_previous (Json.Object meta) {
            var key = new Json.Object ();
            foreach (var field in new string[] {"document_id", "draft_epoch", "source_uri"})
                key.set_string_member (field, str (meta, field));
            key.set_boolean_member ("modified", true);
            retain_drafts.add (key);
        }
        public Gee.Map<string,string> payloads = new Gee.HashMap<string,string> ();
        public Gee.List<string> recovery_notes = new Gee.ArrayList<string> ();
        public Snapshot (Json.Object s) { record = s; }
        public void add (Json.Object d, string? base_text, string? draft) {
            docs (record).add_object_element (d);
            string id = str (d, "document_id");
            if (base_text != null) payloads[id + "base"] = base_text;
            if (draft != null) payloads[id + "draft"] = draft;
        }
    }
}

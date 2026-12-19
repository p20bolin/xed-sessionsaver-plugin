// SPDX-License-Identifier: GPL-3.0-only
namespace SessionSaverPlugin {
    // The UI keeps only the preview. Each scan uses freshly parsed catalogs
    // and temporary leases, all released before asking the user a question.
    internal class ExclusionReview : Object {
        public Gee.Set<string> files = new Gee.HashSet<string> ();
        public Gee.Set<string> sessions = new Gee.HashSet<string> ();
        public Gee.Set<string> blocked = new Gee.TreeSet<string> ();
        public Gee.Map<string,int> drafts = new Gee.TreeMap<string,int> ();
        private Gee.Set<string> versions = new Gee.HashSet<string> ();
        private Gee.Set<string> scope = new Gee.HashSet<string> ();
        public int draft_count { get { return versions.size; } }
        public string[] rules;
        public ExclusionReview (string[] dirs) { rules = dirs; }

        public bool same_scope (ExclusionReview other) {
            return scope.size == other.scope.size && scope.contains_all (other.scope);
        }

        private void count_version (Json.Object d, string uri) {
            string obj = str (d, "draft_object");
            if (obj == "" || !versions.add (str (d, "document_id") + "/" + obj + "/" + uri)) return;
            var name = File.new_for_uri (uri).get_parse_name ();
            drafts[name] = drafts.has_key (name) ? drafts[name] + 1 : 1;
        }

        private bool available (Store store, string wid, Gee.List<Lease> leases) throws Error {
            if (wid == "") return true; // Imported layout without an owner.
            foreach (var held in leases)
                if (held.owns (store.path + "/locks/" + wid)) return true;
            try { leases.add (store.claim (wid)); }
            catch (IOError.BUSY e) { return false; }
            return true;
        }

        // Removing from a private copy during preview also tests whether the
        // proposed edit is valid. No data is published until confirmation.
        public bool scan (Store store, Catalog c, string catalog, Gee.List<Lease> owned,
                          Gee.List<Lease> guards) throws Error {
            var ids = new Gee.ArrayList<string> ();
            foreach (var id in c.sessions.get_members ()) ids.add (id);
            bool changed = false;
            foreach (var id in ids) {
                var s = c.lookup (id);
                var keep = new Json.Array ();
                bool active_removed = false;
                for (uint i = 0; i < docs (s).get_length (); i++) {
                    var d = docs (s).get_object_element (i);
                    string uri = str (d, "source_uri");
                    // parse() requires every previous_draft to belong to
                    // exactly the same document and original URI.
                    string? safe = safe_location (uri);
                    if (uri == "" || safe == null ||
                        (!explicitly_excluded (safe, rules) && !known_exclusion (d, rules))) {
                        keep.add_object_element (d);
                        continue;
                    }
                    files.add (safe);
                    count_version (d, safe);
                    if (d.has_member ("previous_draft"))
                        count_version (d.get_object_member ("previous_draft"), safe);
                    if (str (s, "active_document_id") == str (d, "document_id")) active_removed = true;
                }
                if (keep.get_length () == docs (s).get_length ()) continue;
                sessions.add (id);
                string wid = str (s, "window_id");
                bool local = false;
                foreach (var lease in owned)
                    if (lease.owns (store.path + "/locks/" + wid)) local = true;
                bool writable = local || available (store, wid, guards);
                scope.add (catalog + "/" + id + "/" + digest (encode (s)) + "/" +
                           digest (encode_documents (keep)) + "/" + writable.to_string () + "/" + local.to_string ());
                if (!writable) {
                    blocked.add (title (s) + " · " + wid);
                    continue;
                }
                changed = true;
                // Keep a live automatic reservation even when its last draft
                // is removed. Its next checkpoint must advance from this edit.
                if (keep.get_length () == 0 && (named (s) || !local)) {
                    c.drop (id);
                    continue;
                }
                s.set_array_member ("documents", keep);
                foreach (var key in new string[] {"preview", "preview_name", "preview_uri"})
                    s.remove_member (key);
                if (active_removed) {
                    if (keep.get_length () > 0)
                        s.set_string_member ("active_document_id", str (keep.get_object_element (0), "document_id"));
                    else s.set_null_member ("active_document_id");
                }
                c.put (s, num (s, "generation"), false);
            }
            if (changed) c.root.set_int_member ("generation", num (c.root, "generation") + 1);
            return changed;
        }

        private string encode_documents (Json.Array list) {
            var node = new Json.Node (Json.NodeType.ARRAY);
            node.set_array (list);
            return Json.to_string (node, false);
        }
    }
}

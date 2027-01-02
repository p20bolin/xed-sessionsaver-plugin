// SPDX-FileCopyrightText: 2026 Peter Bolin
// SPDX-License-Identifier: GPL-3.0-only
namespace SessionSaverPlugin {
    // Marks a tab in the manager's own copy of the catalog, never in the
    // store: the file on disk already holds the recovered text.
    private const string MATCHES = "matches_source";

    // Opening this tab would leave its file with unsaved changes.
    private bool unsaved_file (Json.Object d) {
        return str (d, "source_uri") != "" && flag (d, "modified") &&
               !flag (d, MATCHES) && str (d, "source_status") != "excluded";
    }
    // The tab lost its file, and the file is back. An appended copy is
    // detached on purpose.
    private bool source_returned (Json.Object d) {
        return str (d, "source_status") == "available" && flag (d, "detached") &&
               !flag (d, MATCHES) && !flag (d, "appended_copy");
    }

    // Count the tabs that need a decision. Leave out those that open without
    // one and those the user excluded. Retention keeps the stricter
    // unresolved (), because a stored status can be out of date.
    internal int unresolved_tabs (Json.Object s) {
        int n = 0;
        for (uint i = 0; i < docs (s).get_length (); i++) {
            var d = docs (s).get_object_element (i);
            if (str (d, "source_status") == "excluded" || flag (d, MATCHES) ||
                (source_returned (d) && !flag (d, "modified"))) continue;
            if (unresolved (d)) n++;
        }
        return n;
    }

    // What opening a session would bring back, so that a row agrees with the
    // tabs listed below it.
    internal class Totals : Object {
        public int files;
        public int drafts;
        // Drafts whose text the associated layout does not hold.
        public int changed;
        public bool empty { get { return files == 0 && drafts == 0; } }

        public Totals () {}
        public Totals.of (Catalog c, Json.Object s) {
            var differs = c.changed_drafts (s);
            for (uint i = 0; i < differs.length; i++) {
                var d = docs (s).get_object_element (i);
                if (str (d, "source_uri") == "") drafts++;
                else if (unsaved_file (d)) files++;
                if (differs[i]) changed++;
            }
        }
        public string[] labels () {
            string[] parts = {};
            if (files > 0 || drafts == 0)
                parts += dngettext (SCHEMA, "%d unsaved file", "%d unsaved files", files).printf (files);
            if (drafts == 0) return parts;
            string scratch = dngettext (SCHEMA, "%d draft", "%d drafts", drafts).printf (drafts);
            if (changed > 0 && drafts == 1)
                // Translators: %s is "1 draft". Its text differs from the saved session.
                scratch = _ ("%s, changed").printf (scratch);
            else if (changed > 0)
                // Translators: %s is a number of drafts, such as "3 drafts". %d of them differ from the saved session.
                scratch = dngettext (SCHEMA, "%s, %d changed", "%s, %d changed", changed).printf (scratch, changed);
            parts += scratch;
            return parts;
        }
    }

    // The Status column for one tab.
    internal string tab_status (Json.Object d, bool changed) {
        string state = str (d, "source_status");
        if (source_returned (d)) state = source_label ("available");
        else if (state == "available" || state == "none") state = "";
        else if (state != "") state = source_label (state);
        if (flag (d, "reference_only")) state = _ ("Reference only\n") + state;
        if (str (d, "source_uri") == "") {
            // Translators: a draft whose text differs from the saved session.
            if (changed) state = C_ ("draft", "Changed") + "\n" + state;
            state = _ ("Draft\n") + state;
        } else if (unsaved_file (d)) state = _ ("Unsaved\n") + state;
        if (flag (d, "appended_copy")) state = _ ("Appended copy\n") + state;
        return state.strip ();
    }

    // Compare each stored tab with its file. Runs on the worker and changes
    // only the given copy of the catalog.
    internal void check_sources (Store store, Catalog c, string[] excluded, Mounts mounts) {
        foreach (var key in c.sessions.get_members ()) {
            var s = c.lookup (key);
            for (uint i = 0; i < docs (s).get_length (); i++) {
                var d = docs (s).get_object_element (i);
                try {
                    check_source (store, d, excluded, mounts);
                } catch (Error e) {
                    d.set_string_member ("source_status", "damaged");
                    s.set_boolean_member ("damaged", true);
                }
            }
        }
    }
    private void check_source (Store store, Json.Object d, string[] excluded, Mounts mounts) throws Error {
        string uri = str (d, "source_uri");
        string state;
        if (flag (d, "reference_only")) {
            if (!uri.has_prefix ("file:///")) return;
            state = reference_status (uri, excluded, mounts);
            d.set_string_member ("source_status", state == "omitted" ? "excluded" : state);
            return;
        }
        string? draft = store.payload (d, "draft");
        string? original = store.payload (d, "base");
        if (uri == "") return;
        var source = mounts.inspect (uri, excluded, d);
        if (!source.covered) state = "excluded";
        else if (!source.available) state = source.unavailable_status;
        else if (source.remote || source.network) {
            // Opening the manager must not poll servers. The desktop knows
            // that a lost connection is back. Opening the tab checks the rest.
            state = str (d, "source_status");
            if (state == "unavailable" || state == AddressChange.STATUS) state = "available";
        } else if (draft == null) state = file_status (File.new_for_uri (uri));
        else {
            state = new Disk (d, excluded, mounts, store.limit).compare (d, original, draft);
            // An appended copy stays separate even when its text matches.
            if (state == "clean" && !flag (d, "appended_copy")) d.set_boolean_member (MATCHES, true);
            if (state == "modified" || state == "clean") state = "available";
        }
        d.set_string_member ("source_status", state);
    }
}

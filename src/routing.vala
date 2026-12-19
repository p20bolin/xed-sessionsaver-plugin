// SPDX-License-Identifier: GPL-3.0-only
namespace SessionSaverPlugin {
    // A decision is a preview, never a reservation. Recompute it while
    // holding the writer lock after the dialog and the source checks.
    internal class Route : Object {
        public string request;
        public Json.Object? target;
        public Json.Object? pending;
        public int pending_edits;
        public Gee.ArrayList<Json.Object> owners = new Gee.ArrayList<Json.Object> ();

        private static bool newer (Json.Object a, Json.Object? b, bool launch) {
            if (b == null) return true;
            // Closing an unchanged window records use without advancing
            // its checkpoint. Named offers still rank the actual edits.
            int order = launch ? by_time (last_use (a), last_use (b)) :
                by_time (num (a, "saved_at"), num (b, "saved_at"));
            return order > 0 || (order == 0 && strcmp (str (a, "session_id"), str (b, "session_id")) < 0);
        }
        public Route (Store store, Catalog c, string id) throws Error {
            request = id;
            if (id != "") {
                target = c.lookup (id);
                if (target == null) throw new IOError.NOT_FOUND ("Session is missing.");
                if (!named (target)) {
                    if (store.in_use (target)) owners.add (target);
                    return;
                }
            }
            foreach (var key in c.sessions.get_members ()) {
                var s = c.lookup (key);
                if (named (s) || flag (s, "tracking_stopped")) continue;
                if (id != "" && str (s, "current_session_id") != id) continue;
                if (store.in_use (s)) {
                    if (id != "") owners.add (s);
                    continue;
                }
                if (flag (s, "set_aside") || docs (s).get_length () == 0) continue;
                if (id == "") {
                    if (newer (s, target, true)) target = s;
                } else {
                    int edits = c.pending_count (s);
                    if (edits > 0 && newer (s, pending, false)) {
                        pending = s;
                        pending_edits = edits;
                    }
                }
            }
            if (!owners.is_empty) pending = null;
        }
        public Json.Object? selected (bool saved) {
            return saved || pending == null ? target : pending;
        }
        private static bool same (Json.Object? a, Json.Object? b) {
            if (a == null || b == null) return a == b;
            return str (a, "session_id") == str (b, "session_id") &&
                   num (a, "generation") == num (b, "generation");
        }
        public void verify (Route previous) throws Error {
            if (!owners.is_empty || !previous.owners.is_empty || target == null ||
                !same (target, previous.target) || !same (pending, previous.pending))
                throw new IOError.BUSY ("Session or ownership changed. Open it again to review the current work.");
        }
    }
}

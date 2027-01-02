// SPDX-FileCopyrightText: 2026 Peter Bolin
// SPDX-License-Identifier: GPL-3.0-only
namespace SessionSaverPlugin {
    // Later windows must neither enter the count nor shift the cutoff
    // while the first window is loading.
    internal class WaitingNotice : Object {
        // Counted back from the newest window's checkpoint, not from now.
        // Three days link a window closed on Friday to work on Monday.
        private const int64 RELATED_CLOSE_WINDOW = 3 * TimeSpan.DAY;
        private bool plain;
        private int64? startup_cutoff;
        private Gee.ArrayList<string> candidates = new Gee.ArrayList<string> ();
        public bool has_others (Json.Object? restored) {
            return !candidates.is_empty && (candidates.size > 1 || restored == null ||
                candidates[0] != str (restored, "session_id"));
        }

        public WaitingNotice (Store store, Catalog initial, bool plain) throws Error {
            this.plain = plain;
            foreach (var id in initial.sessions.get_members ())
                if (eligible (initial, initial.lookup (id))) candidates.add (id);
            if (plain && !candidates.is_empty) {
                // With resume off, even a clean window can set the reference.
                var reference = new Route (store, initial, "").target;
                if (reference != null)
                    startup_cutoff = num (reference, "saved_at") - RELATED_CLOSE_WINDOW;
            }
        }

        private bool eligible (Catalog c, Json.Object s) {
            return !named (s) && !flag (s, "announced") && !flag (s, "set_aside") &&
                !flag (s, "tracking_stopped") && (plain || num (s, "closed_at") == 0) &&
                c.pending_count (s) > 0;
        }

        // Called only under the writer lock. Use the pre-resume snapshot
        // even when the recovered tabs now belong to a partial copy.
        public int mark (Store store, Catalog c, Json.Object? restored) throws Error {
            int64? cutoff = startup_cutoff;
            if (restored != null) cutoff = num (restored, "saved_at") - RELATED_CLOSE_WINDOW;
            int windows = 0;
            foreach (var id in candidates) {
                if (restored != null && id == str (restored, "session_id")) continue;
                var s = c.lookup (id);
                if (s == null || !eligible (c, s)) continue;
                int64 closed = num (s, "closed_at");
                if (closed > 0 && (cutoff == null || closed < cutoff)) continue;
                if (store.in_use (s)) continue;
                s.set_boolean_member ("announced", true);
                c.put (s, num (s, "generation"), false);
                windows++;
            }
            return windows;
        }
    }

    // A decision is a preview, never a reservation. Recompute it while
    // holding the writer lock after the dialog and the source checks.
    internal class Route : Object {
        public string request;
        public Json.Object? target;
        public Json.Object? pending;
        // What resuming the pending work would bring back.
        public Totals? totals;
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
                if (target == null) throw new IOError.NOT_FOUND (_ ("Session is missing."));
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
                    if (c.pending_count (s) > 0 && newer (s, pending, false)) {
                        pending = s;
                        totals = new Totals.of (c, s);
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
                throw new IOError.BUSY (_ ("Session or ownership changed. Open it again to review the current work."));
        }
    }
}

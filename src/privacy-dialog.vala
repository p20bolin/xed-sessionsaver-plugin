// SPDX-FileCopyrightText: 2026 Peter Bolin
// SPDX-License-Identifier: GPL-3.0-only
namespace SessionSaverPlugin {
    // Like Save As, keep the calling dialog open while the FIFO does the I/O.
    // Only copies of the rules and strong references to leases cross threads.
    private ExclusionReview inspect_records (SessionSaverWindow w, Gtk.Dialog dialog, string[] dirs,
                                             ExclusionReview? approved = null) throws Error {
        var core = w.core;
        if (!w.alive || !core.ready || core.moving || core.incompatible)
            throw new IOError.PENDING ("Recovery is busy or paused. Retry when ready.");
        var leases = new Gee.ArrayList<Lease> ();
        var windows = new Gee.ArrayList<SessionSaverWindow> ();
        foreach (var window in ((Xed.App) w.window.application).get_main_windows ()) {
            var owner = window.get_data<SessionSaverWindow> ("sessionsaver-owner");
            if (owner == null || owner.lease == null) continue;
            windows.add (owner);
            leases.add (owner.lease);
        }
        var store = core.store;
        ExclusionReview? result = null;
        Catalog? refreshed = null;
        Error? failure = null;
        var loop = new MainLoop ();
        core.moving = true;
        dialog.sensitive = false;
        core.run.begin (() => {
            Error? incomplete = null;
            try { result = store.review_exclusions (dirs, leases, approved); }
            catch (Error e) { incomplete = e; }
            // A failed object cleanup can follow a successful publication.
            if (approved != null) refreshed = store.read ();
            if (incomplete != null) throw (owned) incomplete;
        }, (obj, res) => {
            try { core.run.end (res); }
            catch (Error e) { failure = e; }
            loop.quit ();
        });
        loop.run ();
        dialog.sensitive = true;
        core.moving = false;
        if (refreshed != null) {
            foreach (var owner in windows)
                if (owner.alive && approved.sessions.contains (owner.auto_id))
                    owner.after_cleanup (refreshed);
            core.publish (refreshed);
        }
        if (failure != null) throw (owned) failure;
        if (!w.alive) throw new IOError.CANCELLED ("Window closed.");
        return result;
    }

    private bool same_rules (string[] a, string[] b) {
        if (a.length != b.length) return false;
        for (int i = 0; i < a.length; i++) if (a[i] != b[i]) return false;
        return true;
    }

    private bool approve_drafts (Gtk.Dialog parent, ExclusionReview review) {
        var dialog = new Gtk.Dialog.with_buttons ("Discard Stored Drafts?", parent,
            Gtk.DialogFlags.MODAL | Gtk.DialogFlags.DESTROY_WITH_PARENT,
            "_Cancel", Gtk.ResponseType.CANCEL, "_Discard Stored Drafts", Gtk.ResponseType.ACCEPT);
        dialog.set_default_response (Gtk.ResponseType.CANCEL);
        var box = (Gtk.Box) dialog.get_content_area ();
        box.border_width = 12;
        box.spacing = 10;
        box.pack_start (new Gtk.Label ("Stored versions will be lost. Open edits stay in Xed.\n" +
                                      "Other processes keep their in-use sets until you retry."), false, false);
        var list = new Gtk.TextView ();
        list.editable = false;
        list.cursor_visible = false;
        list.wrap_mode = Gtk.WrapMode.WORD_CHAR;
        var lines = new StringBuilder ();
        foreach (var name in review.drafts.keys)
            lines.append_printf ("%d × %s\n", review.drafts[name], name);
        list.buffer.text = lines.str;
        var scroll = new Gtk.ScrolledWindow (null, null);
        scroll.set_size_request (510, 160);
        scroll.add (list);
        box.pack_start (scroll);
        dialog.show_all ();
        bool discard = dialog.run () == Gtk.ResponseType.ACCEPT;
        dialog.destroy ();
        return discard;
    }

    internal bool apply_exclusions (SessionSaverWindow w, Gtk.Dialog parent, string[] rules,
                                    bool retry = false) {
        var p = w.core.settings;
        var initial = p.get_strv ("exclude");
        // A new store must import legacy references with the new rules.
        // The incompatible trial store stays untouched.
        if (w.core.incompatible && !retry)
            return same_rules (initial, rules) || p.set_strv ("exclude", rules);
        string[] added = {};
        foreach (var rule in rules) if (retry || !(rule in initial)) added += rule;
        if (added.length == 0) {
            if (retry) notice (parent, "Apply the excluded directories first.");
            else if (!same_rules (initial, rules)) return p.set_strv ("exclude", rules);
            return true;
        }
        bool applied = retry;
        while (w.alive) {
            try {
                var review = inspect_records (w, parent, added);
                bool remove = false;
                if (!review.sessions.is_empty) {
                    string message = (review.files.size == 1 ? "1 file" : "%d files".printf (review.files.size)) +
                        (review.sessions.size == 1 ? " in 1 session" : " in %d sessions".printf (review.sessions.size)) +
                        (review.draft_count == 1 ? ", including 1 stored draft version.\n\n" :
                            ", including %d stored draft versions.\n\n".printf (review.draft_count)) +
                        "Keep Them leaves stored paths, filenames and drafts readable. " +
                        "Removal affects both catalogs in this folder. The exclusion itself reveals the directory name.\n\n" +
                        "Backups, previous stores, merge exports and recent files may remain. Removal cannot guarantee secure erasure.";
                    if (!review.blocked.is_empty)
                        message += "\n\nIn use by another process. Close these windows and retry.\n" +
                            string.joinv ("\n", review.blocked.to_array ());
                    int answer = ask (parent, message, {"Keep _Them", "_Remove Stored Records", "_Cancel"});
                    if (answer != 0 && answer != 1) return false;
                    remove = answer == 1;
                    if (remove && review.draft_count > 0 && !approve_drafts (parent, review)) return false;
                } else if (retry) {
                    remove = confirm (parent, "No matching records remain. Clean unused objects left by interrupted writes?");
                    if (!remove) return false;
                }
                if (!w.alive || !same_rules (p.get_strv ("exclude"), applied ? rules : initial))
                    throw new IOError.FAILED ("Exclusions changed. Reopen Recovery Preferences.");
                if (!applied && !p.set_strv ("exclude", rules))
                    throw new IOError.FAILED ("Cannot save exclusions.");
                applied = true;
                Settings.sync ();
                if (!remove) return true;
                var result = inspect_records (w, parent, added, review);
                if (!result.blocked.is_empty)
                    notice (parent, "Cleanup incomplete. Retry Remove Excluded Records after these windows close.\n" +
                        string.joinv ("\n", result.blocked.to_array ()));
                else if (retry) notice (parent, "Cleanup complete for the active recovery folder.");
                return true;
            } catch (IOError.BUSY e) {
                if (ask (parent, e.message, {"_Review Again", "_Cancel"}) != 0) return false;
            } catch (Error e) {
                if (w.alive) notice (parent, (applied ?
                    "Exclusions are active. Cleanup incomplete. Retry Remove Excluded Records.\n" :
                    "Exclusions unchanged.\n") + e.message);
                return false;
            }
        }
        return false;
    }
}

// SPDX-FileCopyrightText: 2026 Peter Bolin
// SPDX-License-Identifier: GPL-3.0-only
namespace SessionSaverPlugin {
    // Like Save As, keep the calling dialog open while the FIFO does the I/O.
    // Only copies of the rules and strong references to leases cross threads.
    private ExclusionReview inspect_records (SessionSaverWindow w, Gtk.Dialog dialog, string[] dirs,
                                             ExclusionReview? approved = null) throws Error {
        var core = w.core;
        if (!w.alive || !core.ready || core.moving || core.incompatible)
            throw new IOError.PENDING (_ ("Recovery is busy or paused. Retry when ready."));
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
        if (!w.alive) throw new IOError.CANCELLED (_ ("Window closed."));
        return result;
    }

    private bool same_rules (string[] a, string[] b) {
        if (a.length != b.length) return false;
        for (int i = 0; i < a.length; i++) if (a[i] != b[i]) return false;
        return true;
    }

    private bool approve_drafts (Gtk.Dialog parent, ExclusionReview review) {
        var dialog = new Gtk.Dialog.with_buttons (_ ("Discard Stored Drafts?"), parent,
            Gtk.DialogFlags.MODAL | Gtk.DialogFlags.DESTROY_WITH_PARENT,
            _ ("_Cancel"), Gtk.ResponseType.CANCEL, _ ("_Discard Stored Drafts"), Gtk.ResponseType.ACCEPT);
        dialog.set_default_response (Gtk.ResponseType.CANCEL);
        var box = (Gtk.Box) dialog.get_content_area ();
        box.border_width = 12;
        box.spacing = 10;
        box.pack_start (new Gtk.Label (_ ("Stored versions will be lost. Open edits stay in Xed.\n") +
                                      _ ("Other processes keep their in-use sets until you retry.")), false, false);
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
                                    Gtk.Label usage, bool retry = false) {
        var p = w.core.settings;
        var initial = p.get_strv ("exclude");
        // A new store must import legacy references with the new rules.
        // The incompatible trial store stays untouched.
        if (w.core.incompatible && !retry)
            return same_rules (initial, rules) || p.set_strv ("exclude", rules);
        string[] added = {};
        foreach (var rule in rules) if (retry || !(rule in initial)) added += rule;
        if (added.length == 0) {
            if (retry) notice (parent, _ ("Apply the excluded directories first."));
            else if (!same_rules (initial, rules)) return p.set_strv ("exclude", rules);
            return true;
        }
        bool applied = retry;
        while (w.alive) {
            try {
                var review = inspect_records (w, parent, added);
                // Only the explicit cleanup button requests a sweep without matches.
                bool remove = retry;
                if (!review.sessions.is_empty) {
                    // Translators: numbers of files, sessions and stored draft versions.
                    string message = _ ("%s in %s, including %s.\n\n").printf (
                        dngettext (SCHEMA, "%d file", "%d files", review.files.size).printf (review.files.size),
                        dngettext (SCHEMA, "%d session", "%d sessions", review.sessions.size).printf (review.sessions.size),
                        dngettext (SCHEMA, "%d stored draft version", "%d stored draft versions", review.draft_count).printf (review.draft_count)) +
                        _ ("Keep Them leaves stored paths, filenames and drafts readable. ") +
                        _ ("Removal clears matching paths and drafts from recovery, including fallback copies. It also deletes all unused recovery files in this folder. The exclusion itself reveals the directory name.\n\n") +
                        _ ("Backups, previous stores, merge exports and recent files may remain. Removal cannot guarantee secure erasure.");
                    if (!review.blocked.is_empty)
                        message += _ ("\n\nIn use by another process. Close these windows and retry.\n%s").printf (string.joinv ("\n", review.blocked.to_array ()));
                    int answer = ask (parent, message, {_ ("Keep _Them"), _ ("_Remove Recovery Files"), _ ("_Cancel")});
                    if (answer != 0 && answer != 1) return false;
                    remove = answer == 1;
                    if (remove && review.draft_count > 0 && !approve_drafts (parent, review)) return false;
                }
                if (!w.alive || !same_rules (p.get_strv ("exclude"), applied ? rules : initial))
                    throw new IOError.FAILED (_ ("Exclusions changed. Reopen Recovery Preferences."));
                if (!applied && !p.set_strv ("exclude", rules))
                    throw new IOError.FAILED (_ ("Cannot save exclusions."));
                applied = true;
                Settings.sync ();
                if (!remove) return true;
                var result = inspect_records (w, parent, added, review);
                usage.label = recovery_usage (result.remaining_bytes);
                if (!result.blocked.is_empty)
                    notice (parent, _ ("Cleanup incomplete. Retry Remove Excluded Recovery Files after these windows close.\n%s").printf (string.joinv ("\n", result.blocked.to_array ())));
                else if (retry) {
                    if (result.removed_files > 0)
                        notice (parent, dngettext (SCHEMA,
                            "Removed %d recovery file (%s).\nNo excluded recovery files remain.",
                            "Removed %d recovery files (%s).\nNo excluded recovery files remain.",
                            result.removed_files).printf (result.removed_files, format_size (result.removed_bytes)));
                    else if (result.sessions.is_empty)
                        notice (parent, _ ("No excluded or unused recovery files found."));
                    else
                        notice (parent, _ ("Removed excluded files from saved sessions."));
                }
                return true;
            } catch (IOError.BUSY e) {
                if (ask (parent, e.message, {_ ("_Review Again"), _ ("_Cancel")}) != 0) return false;
            } catch (Error e) {
                if (w.alive) notice (parent, (applied ?
                    _ ("Exclusions are active. Cleanup incomplete. Retry Remove Excluded Recovery Files.\n%s") :
                    _ ("Exclusions unchanged.\n%s")).printf (e.message));
                return false;
            }
        }
        return false;
    }
}

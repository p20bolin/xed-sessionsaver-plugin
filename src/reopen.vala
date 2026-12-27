// SPDX-FileCopyrightText: 2026 Peter Bolin
// SPDX-License-Identifier: GPL-3.0-only
namespace SessionSaverPlugin {
    // An excluded reference never enters the editor. Accessible references
    // use Xed's loader directly, without copying their contents into Disk.
    internal string reference_status (string uri, string[] filters, Mounts mounts) {
        string? safe = safe_location (uri);
        if (safe == null || explicitly_excluded (safe, filters, mounts)) return "omitted";
        if (safe.has_prefix ("file:///") && mounts.inspect (safe, {}).blocked) return "unavailable";
        return file_status (File.new_for_uri (safe));
    }

    // Let Xed detect the encoding of a clean file. A metadata query also
    // avoids reading an entire oversized reference into the restore plan.
    internal string file_status (File file) {
        var stop = new Cancellable ();
        var timer = new TimeoutSource (3000);
        timer.set_callback (() => { stop.cancel (); return false; });
        timer.attach (null);
        try {
            var info = file.query_info ("standard::type,access::can-read", FileQueryInfoFlags.NONE, stop);
            if (info.get_file_type () != FileType.REGULAR ||
                (info.has_attribute ("access::can-read") && !info.get_attribute_boolean ("access::can-read")))
                return "unreadable";
            return "available";
        } catch (IOError.NOT_FOUND e) { return "missing"; }
          catch (IOError.PERMISSION_DENIED e) { return "unreadable"; }
          catch (Error e) { return "unavailable"; }
        finally { timer.destroy (); }
    }

    internal class RestoreEntry : Object {
        public Json.Object info;
        public string? draft;
        public string? original;
        public string state;
        // The summary and duplicate checks describe the initial inspection.
        // Keep the actual draft for the later native load in either case.
        public bool pending_draft { get { return draft != null && state != "clean"; } }

        public RestoreEntry (Json.Object d, Snapshot snap, string[] filters, Mounts mounts, int limit = LAYOUT_LIMIT) {
            info = d;
            string uri = str (d, "source_uri");
            if (flag (d, "reference_only")) {
                state = reference_status (uri, filters, mounts);
                info.set_string_member ("display_name", File.new_for_uri (uri).get_basename () ?? uri);
                info.set_string_member ("origin", "reference");
                return;
            }
            string key = str (d, "document_id");
            draft = snap.payloads[key + "draft"];
            original = snap.payloads[key + "base"];
            if (uri != "" && draft == null) {
                var source = mounts.inspect (uri, filters, d);
                if (!source.covered) state = "omitted";
                else if (source.network || (source.remote && source.available && original != null))
                    state = new Disk (d, filters, mounts, limit).status;
                else state = source.available ? file_status (File.new_for_uri (uri)) : source.unavailable_status;
                return;
            }
            var disk = new Disk (d, filters, mounts, limit);
            if (!disk.allowed) { state = "omitted"; return; }
            state = disk.compare (d, original, draft);
            // A disk match is provisional until native_loaded() verifies
            // the buffer. A returning base still needs the user's decision.
            if (state == "modified" && flag (d, "detached")) state = "returned";
        }
    }

    internal class RestorePlan : Object {
        public Snapshot snapshot;
        public Gee.ArrayList<RestoreEntry> entries = new Gee.ArrayList<RestoreEntry> ();
        public bool reserve;
        public RestoreEntry? active;
        public Snapshot? partial;
        public int edits;
        public int drafts;
        public int unavailable;
        public int skipped;
        public int duplicates;
        public RestorePlan (Store store, Json.Object target, string[] filters, bool append) throws Error {
            bool damaged;
            snapshot = store.restore (str (target, "session_id"), out damaged);
            if (num (snapshot.record, "generation") != num (target, "generation"))
                throw new IOError.BUSY (_ ("The session changed. Open it again."));
            bool copy = append || damaged || named (target);
            skipped = (int) docs (target).get_length () - (int) docs (snapshot.record).get_length ();
            var mounts = store.mounts ();
            for (uint i = 0; i < docs (snapshot.record).get_length (); i++) {
                var d = docs (snapshot.record).get_object_element (i);
                var entry = new RestoreEntry (d, snapshot, filters, mounts, store.limit);
                if (entry.state == "omitted") {
                    copy = true;
                    skipped++;
                    continue;
                }
                if (entry.state == "none") drafts++;
                else if (entry.pending_draft) edits++;
                else if (entry.state != "available" && entry.state != "clean") unavailable++;
                if (str (d, "document_id") == str (snapshot.record, "active_document_id")) active = entry;
                entries.add (entry);
            }
            reserve = !copy || (!append && named (target));
            if (!copy || entries.is_empty) return;
            // A partial resume needs its own durable working set before we
            // can set aside the original. Use the same new IDs in the editor.
            // An unnamed set with skipped tabs would otherwise reappear
            // as another waiting window. A complete fallback copy still
            // leaves the damaged, unassociated original untouched.
            if (!append && !named (target) && (skipped > 0 || str (target, "current_session_id") != "")) {
                partial = new Snapshot (session (uuid ()));
                reserve = true;
            }
            foreach (var entry in entries) {
                string id = uuid ();
                entry.info = duplicate (entry.info);
                entry.info.set_string_member ("document_id", id);
                if (partial == null) continue;
                if (entry == (active ?? entries[0]))
                    partial.record.set_string_member ("active_document_id", id);
                partial.add (duplicate (entry.info), entry.original, entry.draft);
            }
        }
        public string? details () {
            if (entries.is_empty) return _ ("There are no eligible tabs to open. The original session is unchanged.");
            return skipped == 0 ? null : _ ("Excluded or damaged tabs were skipped. The saved session has been retained.");
        }
        public string summary (bool append = false) {
            string files = dngettext (SCHEMA, "%d unsaved file", "%d unsaved files", edits).printf (edits);
            string scratch = dngettext (SCHEMA, "%d draft", "%d drafts", drafts).printf (drafts);
            string text = "";
            if (append) {
                int added = entries.size - duplicates;
                if (added > 0) text = dngettext (SCHEMA, "Appended %d tab.", "Appended %d tabs.", added).printf (added);
                if (duplicates > 0) text += " " + dngettext (SCHEMA, "%d tab already open.", "%d tabs already open.", duplicates).printf (duplicates);
            } else if (edits > 0 && drafts > 0)
                text = _ ("Restored %s and %s.").printf (files, scratch);
            else if (edits > 0 || drafts > 0)
                text = _ ("Restored %s.").printf (edits > 0 ? files : scratch);
            if (unavailable > 0) text += " " + dngettext (SCHEMA, "%d file unavailable.", "%d files unavailable.", unavailable).printf (unavailable);
            if (skipped > 0) text += " " + dngettext (SCHEMA, "%d tab skipped.", "%d tabs skipped.", skipped).printf (skipped);
            return text.strip ();
        }
    }

    internal int offer_work (Xed.Window parent, Route route) {
        var set = route.pending;
        var dialog = new Gtk.MessageDialog (parent, Gtk.DialogFlags.MODAL | Gtk.DialogFlags.DESTROY_WITH_PARENT,
            Gtk.MessageType.QUESTION, Gtk.ButtonsType.NONE, _ ("Resume unsaved work for “%s”?"), title (route.target));
        dialog.title = _ ("Unsaved Work");
        // Translators: date, tab count and unsaved count for the pending work.
        dialog.secondary_text = _ ("%s   ·   %s   ·   %s\n\nOpening the saved layout puts this work aside. You can still resume it in Manage Sessions.").printf (
            stamp (num (set, "saved_at")), tab_count (docs (set).get_length ()), unsaved_count (route.pending_edits));
        dialog.add_button (_ ("_Resume Unsaved Work"), 0);
        dialog.add_button (_ ("Open _Saved Version"), 1);
        dialog.add_button (_ ("Cancel"), Gtk.ResponseType.CANCEL);
        dialog.set_default_response (Gtk.ResponseType.CANCEL);
        int answer = dialog.run ();
        dialog.destroy ();
        return answer;
    }

    internal const string OWNER_BUS = "org.x.editor.SessionSaver";
    internal const string OWNER_PATH = "/org/x/editor/SessionSaver";
    internal string owner_label (Json.Object s) {
        return _ ("Window %s · %s · %s").printf (str (s, "window_id").substring (0, 8), title (s), stamp (num (s, "saved_at")));
    }
    internal bool present_owner (Xed.App app, string id) {
        foreach (var win in app.get_main_windows ()) {
            var owner = win.get_data<SessionSaverWindow> ("sessionsaver-owner");
            if (owner != null && owner.alive && owner.wid == id) {
                win.present ();
                return true;
            }
        }
        return false;
    }

    // With automatic checkpoints disabled a live layout may have no
    // persisted working set. Its local window still owns the open name.
    internal void include_local_owners (SessionSaverWindow w, Route route) {
        foreach (var win in ((Xed.App) w.window.application).get_main_windows ()) {
            var owner = win.get_data<SessionSaverWindow> ("sessionsaver-owner");
            if (owner == null || !owner.alive || owner.current_session_id != route.request) continue;
            bool found = false;
            foreach (var row in route.owners)
                if (str (row, "window_id") == owner.wid) found = true;
            if (found) continue;
            var local = session (owner.wid);
            local.set_string_member ("name", win.title);
            route.owners.add (local);
        }
    }

    internal void activate_owner (SessionSaverWindow w, Route route) {
        var owners = route.owners;
        var choices = new Gee.ArrayList<string> ();
        foreach (var s in owners) {
            if (str (s, "window_id") == w.wid) {
                w.show_summary (_ ("“%s” is already open in this window.").printf (title (route.target)));
                return;
            }
            choices.add (owner_label (s));
        }
        choices.add (_ ("Cancel"));
        int index = owners.size == 1 ? 0 : ask (w.window, _ ("Choose an open window"), choices.to_array ());
        if (index < 0 || index >= owners.size || !w.alive) return;
        string id = str (owners[index], "window_id");
        var app = (Xed.App) w.window.application;
        if (present_owner (app, id)) return;
        // Only an opaque window UUID crosses the session bus. The owner
        // alone can present its window. A denied request never breaks a lease.
        try {
            app.get_dbus_connection ()?.emit_signal (null, OWNER_PATH, OWNER_BUS, "Present", new Variant ("(s)", id));
        } catch (Error e) { /* A separate desktop may be unreachable. */ }
        w.show_summary (_ ("In use by %s").printf (choices[index]), _ ("If focus did not switch, check the owning desktop."));
    }
}

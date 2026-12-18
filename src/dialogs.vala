// SPDX-License-Identifier: GPL-3.0-only
// Based on SessionSaver and Restore Tabs, copyright 2021 Nicola Tudino.

namespace SessionSaverPlugin {

    // Xed 3.4.3 creates its Save As chooser and connects the response
    // handler before showing it. Attach while it adds the action buttons,
    // so we can veto an unsafe destination before Xed starts its saver.
    internal bool guard_save_dialog (SignalInvocationHint hint, Value[] args) {
        var button = args[0].get_object () as Gtk.Button;
        if (button == null || button.get_parent () == null) return true;
        var dialog = button.get_toplevel () as Xed.FileChooserDialog;
        if (dialog != null && !dialog.get_data<bool> ("recovery-guard")) {
            dialog.set_data<bool> ("recovery-guard", true);
            dialog.response.connect (guard_response);
        }
        return true;
    }
    private void guard_response (Gtk.Dialog sender, int response) {
        var dialog = (Xed.FileChooserDialog) sender;
        if (response != Gtk.ResponseType.OK || dialog.get_action () != Gtk.FileChooserAction.SAVE) return;
        var window = dialog.get_transient_for () as Xed.Window;
        if (window == null || window.get_active_document () == null) return;
        var w = window.get_data<SessionSaverWindow> ("sessionsaver-owner");
        if (w == null || !w.alive) return;
        var uri = dialog.get_uri ();
        if (uri == null || !uri.has_prefix ("file:///")) return;
        if (!dialog.sensitive) {
            Signal.stop_emission_by_name (dialog, "response");
            return;
        }

        // GTK has already asked about overwriting. Finish this response
        // exactly once: replaying it would repeat the overwrite question.
        var record = duplicate (w.tracked (window.get_active_document ()).meta);
        var wait = new MainLoop ();
        bool blocked = true;
        dialog.sensitive = false;
        w.core.run.begin (() => { blocked = new Mounts ().save_as_blocked (uri, record); }, (obj, res) => {
            try { w.core.run.end (res); }
            catch (Error e) { blocked = true; }
            wait.quit ();
        });
        wait.run ();
        dialog.sensitive = true;
        if (!w.alive || !dialog.get_visible () || dialog.get_uri () != uri || blocked) {
            Signal.stop_emission_by_name (dialog, "response");
            if (blocked && w.alive && dialog.get_visible ())
                notice (dialog, "Cannot safely use that location. Choose another folder or use Save to check the original.");
        }
    }

    internal int ask (Gtk.Window? parent, string message, string[] choices) {
        var dialog = new Gtk.MessageDialog (parent, Gtk.DialogFlags.MODAL | Gtk.DialogFlags.DESTROY_WITH_PARENT,
            choices.length == 1 ? Gtk.MessageType.INFO : Gtk.MessageType.QUESTION, Gtk.ButtonsType.NONE, "%s", message);
        for (int i = 0; i < choices.length; i++) dialog.add_button (choices[i], i);
        dialog.set_default_response (choices.length - 1);
        int answer = dialog.run ();
        dialog.destroy ();
        return answer;
    }
    internal void notice (Gtk.Window? parent, string text) { ask (parent, text, {"OK"}); }
    internal bool confirm (Gtk.Window parent, string text) { return ask (parent, text, {"Continue","Cancel"}) == 0; }
    internal string? request_name (Gtk.Window parent, string label, string value) {
        var d = new Gtk.Dialog.with_buttons (label, parent, Gtk.DialogFlags.MODAL | Gtk.DialogFlags.DESTROY_WITH_PARENT,
            "Cancel", Gtk.ResponseType.CANCEL, "Save", Gtk.ResponseType.OK);
        var entry = new Gtk.Entry ();
        entry.margin = 14;
        entry.width_chars = 36;
        entry.text = value;
        entry.activates_default = true;
        d.get_content_area ().add (entry);
        d.set_default_response (Gtk.ResponseType.OK);
        d.show_all ();
        int answer = d.run ();
        string name = entry.text.strip ();
        d.destroy ();
        return answer == Gtk.ResponseType.OK && name != "" ? name : null;
    }
    public class ConfigSessionSaver : Peas.ExtensionBase, PeasGtk.Configurable {
        public Gtk.Widget create_configure_widget () {
            var b = new Gtk.Button.with_label ("Recovery Preferences…");
            b.clicked.connect (() => {
                var app = (Xed.App) Application.get_default ();
                var windows = app.get_main_windows ();
                if (windows != null) {
                    var w = windows.data.get_data<SessionSaverWindow> ("sessionsaver-owner");
                    if (w != null) preferences (w);
                    else notice (null, "Enable SessionSaver & Recovery first.");
                }
            });
            return b;
        }
    }

    internal string stamp (int64 time) {
        if (time == 0) return "None";
        return new DateTime.from_unix_local (time / 1000000).format ("%b %e, %Y  %H:%M");
    }
    internal void preferences (SessionSaverWindow w, bool focus_exclusions = false) {
        var dialog = new Gtk.Dialog.with_buttons ("Recovery Preferences", w.window, Gtk.DialogFlags.MODAL,
            "Cancel", Gtk.ResponseType.CANCEL, "_Apply", Gtk.ResponseType.APPLY);
        var grid = new Gtk.Grid ();
        grid.margin = 18;
        grid.row_spacing = 8;
        grid.column_spacing = 12;
        var p = w.core.settings;
        var toggles = new Gee.ArrayList<Gtk.CheckButton> ();
        string[] flags = {"automatic", "resume", "positions"};
        string[] names = {"Checkpoint local documents and keep changes on quit",
            "Resume the latest available window on blank launch", "Restore cursor and selection"};
        int row = 0;
        for (int i = 0; i < flags.length; i++) {
            var b = new Gtk.CheckButton.with_label (names[i]);
            b.active = p.get_boolean (flags[i]);
            toggles.add (b);
            grid.attach (b, 0, row++, 2);
        }
        var spins = new Gee.ArrayList<Gtk.SpinButton> ();
        string[] keys = {"idle-seconds","max-seconds","retain"};
        string[] labels = {"Idle delay (seconds)", "Maximum interval (seconds)", "Closed clean sessions to keep"};
        int[] limits = {600,3600,1000};
        for (int i = 0; i < keys.length; i++) {
            var spin = new Gtk.SpinButton.with_range (1, limits[i], 1);
            spin.value = p.get_int (keys[i]);
            spins.add (spin);
            var label = new Gtk.Label (labels[i]);
            label.xalign = 0;
            grid.attach (label, 0, row);
            grid.attach (spin, 1, row++);
        }
        var dir = new Gtk.Entry ();
        dir.text = w.core.store.path;
        dir.width_chars = 48;
        var browse = new Gtk.Button.with_label ("Choose Folder…");
        browse.clicked.connect (() => {
            var chooser = new Gtk.FileChooserNative ("Select an empty private folder", dialog,
                Gtk.FileChooserAction.SELECT_FOLDER, "Choose", "Cancel");
            chooser.local_only = true;
            if (chooser.run () == Gtk.ResponseType.ACCEPT) dir.text = chooser.get_filename ();
            chooser.destroy ();
        });
        grid.attach (new Gtk.Label ("Private recovery directory (plaintext)"), 0, row++, 2);
        grid.attach (dir, 0, row);
        grid.attach (browse, 1, row++);
        bool layouts = w.core.store.version == 2;
        if (layouts) {
            var privacy = new Gtk.Label (PRIVACY_NOTICE);
            privacy.wrap = true;
            privacy.max_width_chars = 60;
            grid.attach (privacy, 0, row++, 2);
        }
        grid.attach (new Gtk.Label (layouts ? "Excluded directories, one absolute path or remote URI per line" :
            "Excluded directories, one absolute path per line"), 0, row++, 2);
        var exclude = new Gtk.TextView ();
        exclude.buffer.text = string.joinv ("\n", p.get_strv ("exclude"));
        var scroll = new Gtk.ScrolledWindow (null, null);
        scroll.set_size_request (420, 85);
        scroll.add (exclude);
        grid.attach (scroll, 0, row++, 2);
        var usage = new Gtk.Label ("Checking storage…");
        var clean = new Gtk.Button.with_label ("Clean Unused Objects");
        clean.clicked.connect (() => show_usage.begin (w, usage, true));
        grid.attach (usage, 0, row);
        grid.attach (clean, 1, row++);
        show_usage.begin (w, usage, false);
        dialog.get_content_area ().add (grid);
        dialog.show_all ();
        if (focus_exclusions) exclude.grab_focus ();
        else if (w.core.incompatible) dir.grab_focus ();
        while (dialog.run () == Gtk.ResponseType.APPLY) {
            var skips = new GenericArray<string> ();
            bool valid = true;
            foreach (var line in exclude.buffer.text.split ("\n")) {
                if (line.strip () == "") continue;
                string value = line.strip ();
                if (!Path.is_absolute (value)) {
                    var safe = layouts ? safe_location (value) : null;
                    if (safe == null || safe.has_prefix ("file:")) { valid = false; break; }
                    value = safe;
                }
                skips.add (value);
            }
            if (!valid || !Path.is_absolute (dir.text.strip ())) {
                notice (dialog, "Use absolute paths for storage and local exclusions. Check remote URI prefixes.");
                continue;
            }
            bool move = dir.text.strip () != w.core.store.path;
            if (move) {
                if (!confirm (dialog, w.core.incompatible ? "Start a new recovery store here? The old folder will remain untouched." :
                    "Copy and verify the recovery store in the new location?\nThe old folder will remain as a private backup.")) continue;
            }
            for (int i = 0; i < flags.length; i++) p.set_boolean (flags[i], toggles[i].active);
            for (int i = 0; i < keys.length; i++) p.set_int (keys[i], spins[i].get_value_as_int ());
            p.set_strv ("exclude", skips.data);
            if (move) move_store.begin (w, dir.text.strip ());
            break;
        }
        dialog.destroy ();
    }
    private async void show_usage (SessionSaverWindow w, Gtk.Label label, bool clean) {
        try {
            int64 n = 0;
            yield w.core.run (() => { n = w.core.store.usage (clean); });
            label.label = "Snapshot objects   " + format_size (n);
        } catch (Error e) { label.label = e.message; }
    }
    private async void move_store (SessionSaverWindow w, string path) {
        bool fresh = w.core.incompatible;
        try {
            yield w.core.move (path, (Xed.App) w.window.application);
            if (w.alive) notice (w.window, fresh ? "New recovery store verified. The old folder is unchanged." :
                "Recovery store verified and moved.");
        } catch (Error e) { if (w.alive) notice (w.window, "Recovery directory unchanged.\n" + e.message); }
    }
    internal void manage_sessions (SessionSaverWindow w) {
        var manager = new Manager (w);
        manager.display ();
    }

    internal class Manager : Object {
        private SessionSaverWindow w;
        private Settings p;
        private Gtk.Dialog dialog;
        private Gtk.Label summary;
        private Gtk.ListStore rows;
        private Gtk.TreeView view;
        private bool open;
        private bool refreshing;
        private Catalog data;
        private string selected_id () {
            Gtk.TreeIter iter;
            string id = "";
            if (view.get_selection ().get_selected (null, out iter)) rows.get (iter, 0, out id);
            return id;
        }
        public Manager (SessionSaverWindow owner) {
            w = owner;
            p = w.core.settings;
            data = w.core.catalog;
            dialog = new Gtk.Dialog.with_buttons ("Manage Sessions", w.window,
                Gtk.DialogFlags.MODAL | Gtk.DialogFlags.DESTROY_WITH_PARENT, "Close", Gtk.ResponseType.CLOSE);
            dialog.set_default_size (915, 540);
            var body = dialog.get_content_area ();
            body.margin = 14;
            body.spacing = 10;
            summary = new Gtk.Label ("");
            summary.xalign = 0;
            summary.ellipsize = Pango.EllipsizeMode.END;
            var top = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            top.pack_start (summary, true, true);
            var actions = new Gtk.Box (Gtk.Orientation.VERTICAL, 6);
            var save = new Gtk.Button.with_label ("Save Session As…");
            save.clicked.connect (() => w.save_named.begin (false));
            var update = new Gtk.Button.with_label ("Update Named Session…");
            update.clicked.connect (() => {
                if (w.core.store.version == 2) { w.save_named.begin (true); return; }
                var last = data.latest (w.wid);
                var target = last == null ? data.lookup (selected_id ()) : data.lookup (str (last, "session_id"));
                if (target == null || !named (target)) notice (dialog, "Select a named session to update.");
                else w.save_named.begin (true, target);
            });
            actions.add (save);
            actions.add (update);
            top.pack_end (actions, false, false);
            body.pack_start (top, false, false);
            var filters = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 10);
            string[] flags = {"group", "only-current", "only-issues"};
            string[] names = {"Group by Type", "Current Window only", "Unresolved only"};
            for (int i = 0; i < flags.length; i++) {
                var button = new Gtk.CheckButton.with_label (names[i]);
                p.bind (flags[i], button, "active", SettingsBindFlags.DEFAULT);
                button.notify["active"].connect (() => { Idle.add (() => { if (open) refresh (); return false; }); });
                filters.add (button);
            }
            var filter = new Gtk.ComboBoxText ();
            foreach (var name in new string[] {"All", "Named", "Automatic", "Unresolved / Error", "Current Window"})
                filter.append_text (name);
            filter.active = p.get_int ("filter");
            filter.changed.connect (() => { p.set_int ("filter", filter.active); refresh (); });
            filters.pack_end (filter, false, false);
            body.pack_start (filters, false, false);
            rows = new Gtk.ListStore (7, typeof (string), typeof (string), typeof (string), typeof (string),
                typeof (string), typeof (string), typeof (int));
            view = new Gtk.TreeView.with_model (rows);
            view.set_search_column (3);
            view.row_activated.connect (() => dialog.response (0));
            string[] headers = {"Type", "Saved", "Session", "Tabs", "Unsaved"};
            for (int i = 0; i < headers.length; i++) {
                int index = i;
                var cell = new Gtk.CellRendererText ();
                if (i == 2) cell.ellipsize = Pango.EllipsizeMode.MIDDLE;
                var col = new Gtk.TreeViewColumn.with_attributes (headers[i], cell, "text", i + 1, "weight", 6);
                col.resizable = true;
                col.expand = i == 2;
                col.clickable = i < 4;
                if (i < 4) col.clicked.connect (() => {
                    bool desc = index == p.get_int ("order") ? !p.get_boolean ("descending") : index == 1 || index == 3;
                    p.set_int ("order", index);
                    p.set_boolean ("descending", desc);
                    refresh ();
                });
                view.append_column (col);
            }
            var scroll = new Gtk.ScrolledWindow (null, null);
            scroll.add (view);
            body.pack_start (scroll, true, true);
            var ops = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
            string[] commands = {"Open", "Open in New Window", "Append", "Rename", "Preserve As…", "Update…", "Delete"};
            for (int i = 0; i < commands.length; i++) {
                if (i == 4 && w.core.store.version == 2) continue;
                int index = i;
                var b = new Gtk.Button.with_label (commands[i]);
                b.clicked.connect (() => dialog.response (index));
                ops.add (b);
            }
            body.pack_end (ops, false, false);
        }
        private void refresh () {
            if (!open) return;
            string keep = selected_id ();
            var last = data.latest (w.wid);
            var auto_set = data.lookup (w.auto_id);
            var from = data.lookup (w.opened);
            string last_text = last == null ? "None" : title (data.lookup (str (last, "session_id"))) +
                "   " + stamp (num (last, "saved_at"));
            string recovery = auto_set == null ? "Pending" : stamp (num (auto_set, "saved_at"));
            if (!p.get_boolean ("automatic")) recovery = "Disabled";
            summary.label = "Current window   ·   %u tabs   ·   %u unsaved\nLast named save    %s\nAutomatic recovery    %s".printf (
                w.window.get_documents ().length (),
                w.window.get_unsaved_documents ().length (),
                last_text, w.core.problem ?? recovery) + (from == null ? "" : "\nOpened from    " + title (from));
            if (w.core.store.version == 2) {
                var current = data.lookup (w.current_session_id);
                summary.label += "\nCurrent session    " + (current == null ? "None" : title (current));
            }
            if (auto_set != null && count (auto_set, true) > 0)
                summary.label += "\n%d unresolved".printf (count (auto_set, true));
            var list = new Listing (data, w.wid);
            list.filter = p.get_int ("filter");
            list.grouped = p.get_boolean ("group");
            list.current_only = p.get_boolean ("only-current");
            list.issues_only = p.get_boolean ("only-issues");
            list.order = p.get_int ("order");
            list.descending = p.get_boolean ("descending");
            for (int i = 0; i < 4; i++) {
                var column = view.get_column (i);
                column.sort_indicator = i == list.order;
                column.sort_order = list.descending ? Gtk.SortType.DESCENDING : Gtk.SortType.ASCENDING;
            }
            var sessions = new Gee.ArrayList<Json.Object> ();
            foreach (var key in data.sessions.get_members ()) {
                var s = data.lookup (key);
                if (list.includes (s)) sessions.add (s);
            }
            sessions.sort (list.compare);
            rows.clear ();
            int group = -1;
            string[] groups = {"Unresolved / Error","Current Window","Named","Automatic"};
            foreach (var s in sessions) {
                Gtk.TreeIter iter;
                if (list.grouped && group != list.group (s)) {
                    group = list.group (s);
                    rows.append (out iter);
                    rows.set (iter, 0, "", 1, groups[group], 6, 700);
                }
                string id = str (s, "session_id");
                string kind = named (s) ? "Named" : "Automatic";
                if (list.catalog.associated (w.wid, s)) kind += " · Current";
                string label = title (s);
                if (flag (s, "damaged")) label += "  [Damaged]";
                for (uint i = 0; i < docs (s).get_length (); i++) {
                    var d = docs (s).get_object_element (i);
                    if (unresolved (d)) {
                        var display = flag (d, "reference_only") ?
                            File.new_for_uri (str (d, "source_uri")).get_basename () : str (d, "display_name");
                        label += "\n" + display + " · " + str (d, "source_status");
                    }
                }
                rows.append (out iter);
                rows.set (iter, 0, id, 1, kind, 2, stamp (num (s, "saved_at")), 3, label,
                          4, docs (s).get_length ().to_string (), 5, count (s).to_string (), 6, 400);
                if (keep == id) view.get_selection ().select_iter (iter);
            }
        }
        private void updated () {
            data = w.core.catalog;
            refresh ();
            reload.begin ();
        }
        private async void reload () {
            if (refreshing) return;
            refreshing = true;
            try {
                Catalog snapshot = null;
                var excluded = w.core.exclusions ();
                yield w.core.run (() => {
                    var store = w.core.store;
                    snapshot = store.read ();
                    foreach (var key in snapshot.sessions.get_members ()) {
                        var s = snapshot.lookup (key);
                        for (uint i = 0; i < docs (s).get_length (); i++) {
                            var d = docs (s).get_object_element (i);
                            try {
                                if (flag (d, "reference_only")) {
                                    d.set_string_member ("source_status", "unverified reference");
                                    continue;
                                }
                                var disk = new Disk (d, excluded);
                                string state = disk.compare (d, store.payload (d, "base"), store.payload (d, "draft"));
                                if (state == "modified" || state == "clean") state = "available";
                                d.set_string_member ("source_status", state);
                            } catch (Error e) { s.set_boolean_member ("damaged", true); }
                        }
                    }
                });
                if (open && num (snapshot.root, "generation") >= num (data.root, "generation")) {
                    data = snapshot;
                    refresh ();
                }
            } catch (Error e) { if (open) summary.label = e.message; }
            finally { refreshing = false; }
        }
        private async void change (Json.Object selected, string? name, bool preserve) {
            try {
                Catalog c = null;
                var id = w.wid;
                yield w.core.run (() => { c = w.core.store.manage (selected, name, preserve ? id : null); });
                w.core.publish (c);
            } catch (Error e) { if (open) { notice (dialog, e.message); reload.begin (); } }
        }
        public void display () {
            open = true;
            w.core.refreshed.connect (updated);
            updated ();
            dialog.show_all ();
            while (w.alive) {
                int answer = dialog.run ();
                if (answer < 0) break;
                var s = data.lookup (selected_id ());
                if (s == null) { notice (dialog, "Select a session first."); continue; }
                if (answer <= 2) {
                    bool append = answer == 2;
                    if (!append && !named (s) && str (s, "window_id") == w.wid) {
                        notice (dialog, "This window already owns that recovery set. Use Append to open a copy.");
                        continue;
                    }
                    var dest = w;
                    if (answer == 1 || (!append && (w.window.get_documents ().length () > 1 ||
                        (w.window.get_active_document () != null && !w.window.get_active_document ().is_untouched ())))) {
                        var other = ((Xed.App) w.window.application).create_window (w.window.get_screen ());
                        other.show ();
                        dest = other.get_data<SessionSaverWindow> ("sessionsaver-owner");
                    }
                    if (dest != null) dest.open_session.begin (s, append);
                    break;
                } else if (answer == 3 || answer == 4) {
                    var name = request_name (dialog, answer == 3 ? "Rename" : "Preserve As", title (s));
                    if (name != null) change.begin (s, name, answer == 4);
                } else if (answer == 5) {
                    if (named (s)) w.save_named.begin (true, s);
                    else notice (dialog, "Open the recovery set and use Save Session As to save a layout.");
                } else if (confirm (dialog, "Delete “" + title (s) + "” including any unsaved drafts?"))
                    change.begin (s, null, false);
            }
            open = false;
            w.core.refreshed.disconnect (updated);
            dialog.destroy ();
        }
    }
}

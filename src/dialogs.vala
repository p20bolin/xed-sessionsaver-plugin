// SPDX-FileCopyrightText: 2021-2022 Nicola Tudino
// SPDX-FileCopyrightText: 2026 Peter Bolin
// SPDX-License-Identifier: GPL-3.0-only
// Based on SessionSaver and Restore Tabs. Modified since 2026 in this fork.

namespace SessionSaverPlugin {

    // Xed 3.4.3 creates its Save As chooser and connects the response
    // handler before showing it. Attach while it adds the action buttons,
    // so we can veto an unsafe destination before Xed starts its saver.
    internal bool guard_save_dialog (SignalInvocationHint hint, Value[] args) {
        var button = args[0].get_object () as Gtk.Button;
        if (button == null || button.get_parent () == null) return true;
        var top = button.get_toplevel ();
        if (top.get_type ().name () == "XedCloseConfirmationDialog") {
            var close = (Gtk.Dialog) top;
            // Xed has connected the handler that collects the checked rows,
            // but has not yet connected the handler that writes and closes.
            if (close.get_response_for_widget (button) == Gtk.ResponseType.YES &&
                !close.get_data<bool> ("recovery-guard")) {
                close.set_data<bool> ("recovery-guard", true);
                close.response.connect (guard_close_response);
            }
            return true;
        }
        var dialog = top as Xed.FileChooserDialog;
        if (dialog != null && !dialog.get_data<bool> ("recovery-guard")) {
            dialog.set_data<bool> ("recovery-guard", true);
            dialog.show.connect (suggest_copy_name);
            dialog.response.connect (guard_response);
        }
        return true;
    }
    [CCode (cname = "xed_close_confirmation_dialog_get_selected_documents",
            cheader_filename = "xed/xed-close-confirmation-dialog.h")]
    private extern GLib.List<weak Xed.Document> close_selection (
        [CCode (type = "XedCloseConfirmationDialog*")] Gtk.Dialog dialog);

    private void guard_close_response (Gtk.Dialog dialog, int response) {
        if (response != Gtk.ResponseType.YES) return;
        var window = dialog.get_transient_for () as Xed.Window;
        if (window == null) return;
        var w = window.get_data<SessionSaverWindow> ("sessionsaver-owner");
        if (w == null || !w.alive) return;
        var selected = new Gee.ArrayList<Tracked> ();
        var others = new Gee.ArrayList<Tracked> ();
        foreach (var doc in close_selection (dialog)) {
            var tab = doc.get_data<Tracked> ("recovery-document");
            if (tab == null || tab.owner != w) {
                Signal.stop_emission_by_name (dialog, "response");
                dialog.response (Gtk.ResponseType.CANCEL);
                return;
            }
            var file = doc.get_location ();
            var binding = str (tab.meta, "protected_id");
            if (MountGrant.managed (binding) ||
                (file != null && !file.is_native () && (tab.probing || binding.has_prefix ("remote:"))))
                selected.add (tab);
            else others.add (tab);
        }
        if (selected.is_empty) return;
        Signal.stop_emission_by_name (dialog, "response");
        dialog.hide ();
        selected.add_all (others);
        w.checked_close.begin (dialog, selected);
    }

    private void suggest_copy_name (Gtk.Widget sender) {
        var dialog = (Xed.FileChooserDialog) sender;
        if (dialog.get_action () != Gtk.FileChooserAction.SAVE) return;
        var window = dialog.get_transient_for () as Xed.Window;
        var doc = window?.get_active_document ();
        if (doc == null || doc.get_location () != null) return;
        var t = doc.get_data<Tracked> ("recovery-document");
        // Xed uses the tab label for a detached document. Replace only
        // that initial suggestion, leaving user edits and other tabs alone.
        if (t == null || t.owner == null || !flag (t.meta, "appended_copy") ||
            dialog.get_current_name () != doc.get_short_name_for_display ()) return;
        var name = File.new_for_uri (str (t.meta, "source_uri")).get_basename ();
        if (name == null || !name.validate ()) return;
        int dot = name.last_index_of_char ('.');
        if (dot <= 0 || dot == name.length - 1) dot = name.length;
        dialog.set_current_name (name.substring (0, dot) + _ (" (copy)") + name.substring (dot));
    }
    private void guard_response (Gtk.Dialog sender, int response) {
        var dialog = (Xed.FileChooserDialog) sender;
        if (response != Gtk.ResponseType.OK || dialog.get_action () != Gtk.FileChooserAction.SAVE) return;
        var window = dialog.get_transient_for () as Xed.Window;
        if (window == null || window.get_active_document () == null) return;
        var w = window.get_data<SessionSaverWindow> ("sessionsaver-owner");
        if (w == null || !w.alive) return;
        if (w.tracked (window.get_active_document ()).placeholder) {
            Signal.stop_emission_by_name (dialog, "response");
            notice (dialog, _ ("This tab has no recovered text. Retry or locate the original before saving."));
            return;
        }
        var uri = dialog.get_uri ();
        if (uri == null || (!uri.has_prefix ("file:///") &&
            !str (w.tracked (window.get_active_document ()).meta, "protected_id").has_prefix ("remote:"))) return;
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
        w.core.run.begin (() => { blocked = w.core.store.mounts ().save_as_blocked (uri, record); }, (obj, res) => {
            try { w.core.run.end (res); }
            catch (Error e) { blocked = true; }
            wait.quit ();
        });
        wait.run ();
        dialog.sensitive = true;
        if (!w.alive || !dialog.get_visible () || dialog.get_uri () != uri || blocked) {
            Signal.stop_emission_by_name (dialog, "response");
            if (blocked && w.alive && dialog.get_visible ())
                notice (dialog, _ ("Cannot safely use that location. Choose another folder or use Save to check the original."));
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
    internal void notice (Gtk.Window? parent, string text) { ask (parent, text, {_ ("OK")}); }
    internal bool confirm (Gtk.Window parent, string text) { return ask (parent, text, {_ ("Continue"), _ ("Cancel")}) == 0; }
    internal string? request_name (Gtk.Window parent, string label, string value) {
        var d = new Gtk.Dialog.with_buttons (label, parent, Gtk.DialogFlags.MODAL | Gtk.DialogFlags.DESTROY_WITH_PARENT,
            _ ("Cancel"), Gtk.ResponseType.CANCEL, C_ ("button", "Save"), Gtk.ResponseType.OK);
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
            var b = new Gtk.Button.with_label (_ ("Recovery Preferences…"));
            b.clicked.connect (() => {
                if (Posix.geteuid () == 0) { notice (null, root_warning ()); return; }
                var app = (Xed.App) Application.get_default ();
                var windows = app.get_main_windows ();
                if (windows != null) {
                    var w = windows.data.get_data<SessionSaverWindow> ("sessionsaver-owner");
                    if (w != null) preferences (w);
                    else notice (null, _ ("Enable SessionSaver & Recovery first."));
                }
            });
            return b;
        }
    }

    internal string stamp (int64 time) {
        if (time == 0) return C_ ("timestamp", "None");
        // Translators: GLib date and time format for the session manager.
        return new DateTime.from_unix_local (time / 1000000).format (_ ("%b %e, %Y  %H:%M"));
    }
    internal void preferences (SessionSaverWindow w, bool focus_exclusions = false) {
        if (!w.core.ready || w.core.moving || w.core.prompting) return;
        if (w.core.locked) { protection_dialog.begin (w, false); return; }
        var dialog = new Gtk.Dialog.with_buttons (_ ("Recovery Preferences"), w.window, Gtk.DialogFlags.MODAL,
            _ ("Cancel"), Gtk.ResponseType.CANCEL, _ ("_Apply"), Gtk.ResponseType.APPLY);
        var grid = new Gtk.Grid ();
        grid.margin = 18;
        grid.row_spacing = 8;
        grid.column_spacing = 12;
        var p = w.core.settings;
        var toggles = new Gee.ArrayList<Gtk.CheckButton> ();
        string[] flags = {"automatic", "resume", "positions"};
        string[] names = {_ ("Checkpoint covered documents and keep changes on quit"),
            _ ("Resume the latest available window on blank launch"), _ ("Restore cursor and selection")};
        int row = 0;
        for (int i = 0; i < flags.length; i++) {
            var b = new Gtk.CheckButton.with_label (names[i]);
            b.active = p.get_boolean (flags[i]);
            toggles.add (b);
            grid.attach (b, 0, row++, 2);
        }
        var spins = new Gee.ArrayList<Gtk.SpinButton> ();
        string[] keys = {"idle-seconds","max-seconds","retain","document-mib"};
        string[] labels = {_ ("Idle delay (seconds)"), _ ("Maximum interval (seconds)"), _ ("Closed clean sessions to keep"),
                           _ ("Maximum document size (MiB)")};
        int[] limits = {600,3600,1000,1024};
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
        var browse = new Gtk.Button.with_label (_ ("Choose Folder…"));
        browse.clicked.connect (() => {
            var chooser = new Gtk.FileChooserNative (_ ("Select an empty private folder"), dialog,
                Gtk.FileChooserAction.SELECT_FOLDER, _ ("Choose"), _ ("Cancel"));
            chooser.local_only = true;
            if (chooser.run () == Gtk.ResponseType.ACCEPT) dir.text = chooser.get_filename ();
            chooser.destroy ();
        });
        var dir_label = new Gtk.Label.with_mnemonic (w.core.store.encrypted ? _ ("_Private recovery directory (encrypted)") : _ ("_Private recovery directory (plaintext)"));
        dir_label.mnemonic_widget = dir;
        grid.attach (dir_label, 0, row++, 2);
        grid.attach (dir, 0, row);
        grid.attach (browse, 1, row++);
        var privacy = new Gtk.Label (w.core.store.encrypted ? protected_notice () : privacy_notice ());
        privacy.wrap = true;
        privacy.max_width_chars = 60;
        grid.attach (privacy, 0, row++, 2);
        var exclude = new Gtk.TextView ();
        var exclude_label = new Gtk.Label.with_mnemonic (_ ("_Excluded directories, one absolute path or remote URI per line"));
        exclude_label.mnemonic_widget = exclude;
        grid.attach (exclude_label, 0, row++, 2);
        exclude.buffer.text = string.joinv ("\n", p.get_strv ("exclude"));
        var scroll = new Gtk.ScrolledWindow (null, null);
        scroll.set_size_request (420, 85);
        scroll.add (exclude);
        grid.attach (scroll, 0, row++, 2);
        var scope = new Gtk.Label (_ ("Both actions delete all unused recovery files."));
        scope.wrap = true;
        scope.justify = Gtk.Justification.CENTER;
        scope.max_width_chars = 42;
        grid.attach (scope, 0, row);
        var usage = new Gtk.Label (_ ("Checking storage…"));
        var retry = new Gtk.Button.with_mnemonic (_ ("Remove Excluded _Recovery Files…"));
        retry.tooltip_text = _ ("Remove paths and drafts that match your saved exclusions. Delete unused recovery files throughout the active folder even if nothing matches.");
        retry.sensitive = p.get_strv ("exclude").length > 0 && !w.core.incompatible;
        retry.clicked.connect (() => apply_exclusions (w, dialog, p.get_strv ("exclude"), usage, true));
        grid.attach (retry, 1, row++);
        var clean = new Gtk.Button.with_label (_ ("Clean Unused Recovery Files"));
        clean.tooltip_text = _ ("Remove only files that no session or fallback copy needs for recovery.");
        clean.clicked.connect (() => show_usage.begin (w, dialog, usage, true));
        grid.attach (usage, 0, row);
        grid.attach (clean, 1, row++);
        show_usage.begin (w, dialog, usage, false);
        var protect = new Gtk.Button.with_mnemonic (w.core.store.encrypted ? _ ("Password and _Keyring…") : _ ("Encrypt Recovery (_Key Setup)…"));
        protect.sensitive = !w.core.incompatible;
        protect.clicked.connect (() => dialog.response (101));
        grid.attach (protect, 0, row, 1);
        var volumes = new Gtk.Button.with_mnemonic (_ ("Protected _Mounts…"));
        volumes.sensitive = w.core.store.encrypted && !w.core.incompatible;
        volumes.tooltip_text = _ ("Encrypt and unlock recovery to select data disks and mounted vaults for offline editing.");
        volumes.clicked.connect (() => dialog.response (102));
        var remote = new Gtk.Button.with_mnemonic (_ ("Remote _Folders…"));
        remote.sensitive = volumes.sensitive;
        remote.tooltip_text = _ ("Encrypt and unlock recovery to select folders from open WebDAV, SFTP and SMB files.");
        remote.clicked.connect (() => dialog.response (103));
        var drives = new Gtk.Button.with_mnemonic (_ ("Removable _Drives…"));
        drives.sensitive = volumes.sensitive;
        drives.tooltip_text = _ ("Encrypt and unlock recovery to select USB and removable drives.");
        drives.clicked.connect (() => dialog.response (104));
        var shares = new Gtk.Button.with_mnemonic (_ ("_Network Shares…"));
        shares.sensitive = volumes.sensitive;
        shares.tooltip_text = _ ("Encrypt and unlock recovery to select SMB or NFS mounts at local paths.");
        shares.clicked.connect (() => dialog.response (105));
        var locations = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
        locations.pack_start (volumes, true, true);
        locations.pack_start (remote, true, true);
        locations.pack_start (drives, true, true);
        locations.pack_start (shares, true, true);
        grid.attach (locations, 1, row++);
        dialog.get_content_area ().add (grid);
        dialog.show_all ();
        if (focus_exclusions) exclude.grab_focus ();
        else if (w.core.incompatible) dir.grab_focus ();
        int response;
        while ((response = dialog.run ()) == Gtk.ResponseType.APPLY) {
            var skips = new GenericArray<string> ();
            bool valid = true;
            foreach (var line in exclude.buffer.text.split ("\n")) {
                if (line.strip () == "") continue;
                string value = line.strip ();
                if (!Path.is_absolute (value)) {
                    var safe = safe_location (value);
                    if (safe == null || safe.has_prefix ("file:")) { valid = false; break; }
                    value = safe;
                }
                skips.add (value);
            }
            if (!valid || !Path.is_absolute (dir.text.strip ())) {
                notice (dialog, _ ("Use absolute paths for storage and local exclusions. Check remote URI prefixes."));
                continue;
            }
            bool move = dir.text.strip () != w.core.store.path;
            if (move) {
                if (!w.core.store.encrypted && !below (Filename.canonicalize (dir.text.strip ()), Environment.get_home_dir ()) &&
                    !confirm (dialog, _ ("Move recovery outside your home directory?\n\nPlaintext drafts, filenames and session metadata may remain readable at rest on another disk, even if your home is encrypted. Private permissions are still required."))) continue;
                if (!confirm (dialog, w.core.incompatible ? _ ("Start a new recovery store here? The old folder will remain untouched.") :
                    _ ("Copy and verify the recovery store in the new location?\nThe old folder will keep its data, but Xed will mark it as moved and refuse to reopen it."))) continue;
            }
            if (!apply_exclusions (w, dialog, skips.data, usage)) {
                retry.sensitive = p.get_strv ("exclude").length > 0 && !w.core.incompatible;
                continue;
            }
            for (int i = 0; i < flags.length; i++) p.set_boolean (flags[i], toggles[i].active);
            for (int i = 0; i < keys.length; i++) p.set_int (keys[i], spins[i].get_value_as_int ());
            if (move) move_store.begin (w, dir.text.strip ());
            break;
        }
        dialog.destroy ();
        if (response == 101) protection_dialog.begin (w, false);
        if (response >= 102 && response <= 105)
            mount_dialog.begin (w, response == 103, response == 105 ? MountGroup.NETWORK :
                response == 104 ? MountGroup.REMOVABLE : MountGroup.PROTECTED);
    }
    internal string recovery_usage (int64 bytes) {
        return _ ("Recovery files   %s").printf (format_size (bytes));
    }
    internal string removed_recovery_files (int count, int64 bytes) {
        return dngettext (SCHEMA, "Removed %d recovery file (%s).", "Removed %d recovery files (%s).",
                          count).printf (count, format_size (bytes));
    }
    private async void show_usage (SessionSaverWindow w, Gtk.Dialog dialog, Gtk.Label label, bool clean) {
        var store = w.core.store;
        if (clean) dialog.sensitive = false;
        try {
            int64 n = 0;
            int removed = 0;
            int64 bytes = 0;
            yield w.core.run (() => { n = store.usage (clean, out removed, out bytes); });
            if (!w.alive || !dialog.get_visible ()) return;
            label.label = recovery_usage (n);
            if (clean)
                notice (dialog, removed > 0 ? removed_recovery_files (removed, bytes) :
                    _ ("No unused recovery files found."));
        } catch (Error e) {
            if (w.alive && dialog.get_visible ()) label.label = e.message;
        } finally {
            if (clean && w.alive) dialog.sensitive = true;
        }
    }
    private async void move_store (SessionSaverWindow w, string path) {
        bool fresh = w.core.incompatible;
        try {
            yield w.core.move (path, (Xed.App) w.window.application);
            if (w.alive) notice (w.window, fresh ? _ ("New recovery store verified. The old folder is unchanged.") :
                _ ("Recovery store verified and moved."));
        } catch (Error e) { if (w.alive) notice (w.window, _ ("Recovery directory unchanged.\n%s").printf (e.message)); }
    }
    internal void manage_sessions (SessionSaverWindow w) {
        if (w.core.locked) { protection_dialog.begin (w, false); return; }
        var manager = new Manager (w);
        manager.display ();
    }

    internal class Manager : Object {
        private SessionSaverWindow w;
        private Settings p;
        private Gtk.Dialog dialog;
        private Gtk.Label summary;
        private Gtk.TreeStore rows;
        private Gtk.TreeView view;
        private bool open;
        private bool refreshing;
        private bool refresh_again;
        private bool rebuilding;
        private PreviewPane preview;
        private int grown;
        private Gee.ArrayList<Gtk.Button> actions = new Gee.ArrayList<Gtk.Button> ();
        private Gee.HashSet<string> owners = new Gee.HashSet<string> ();
        private Gee.HashSet<string> expanded = new Gee.HashSet<string> ();
        private Catalog data;
        private File home = File.new_for_path (Environment.get_home_dir ());
        private const int PREVIEW_HEIGHT = 230;
        private const int TITLE_BAR = 40;
        private enum Col { ID, TYPE, SAVED, TITLE, TABS, STATE, WEIGHT, DOC, TOGGLE, TOOLTIP, PAD, URI }

        private string field (Gtk.TreeIter iter, Col key) {
            string result;
            rows.get (iter, key, out result);
            return result;
        }
        private string selected_id () {
            var selection = view.get_selection ();
            if (selection.count_selected_rows () != 1) return "";
            Gtk.TreeIter iter;
            var paths = selection.get_selected_rows (null);
            if (!rows.get_iter (out iter, paths.data) || field (iter, Col.DOC) != "") return "";
            return field (iter, Col.ID);
        }
        private string row_key (Gtk.TreeIter iter) {
            string id = field (iter, Col.ID);
            return id == "" ? "/" + field (iter, Col.TYPE) : id + "/" + field (iter, Col.DOC);
        }
        private void add_location (Gee.ArrayList<string> paths, Gtk.TreeIter file) {
            string uri = field (file, Col.URI);
            if (uri == "") return;
            var safe = safe_location (uri);
            if (safe == null) return;
            // Preserve one line per file. Never copy credentials from a legacy URI.
            var path = safe.has_prefix ("file:///") ? File.new_for_uri (safe).get_path () : null;
            if (path != null && path.validate () && !path.contains ("\n") && !path.contains ("\r"))
                paths.add (path);
            else paths.add (safe);
        }
        private Gee.ArrayList<string> selected_locations () {
            var paths = new Gee.ArrayList<string> ();
            var selection = view.get_selection ();
            selection.selected_foreach ((model, path, iter) => {
                Gtk.TreeIter parent, child;
                if (rows.iter_parent (out parent, iter)) {
                    // A selected session already contributes all its children, even when collapsed.
                    if (!selection.iter_is_selected (parent)) add_location (paths, iter);
                } else if (rows.iter_children (out child, iter)) {
                    do { add_location (paths, child); } while (rows.iter_next (ref child));
                }
            });
            return paths;
        }
        private void copy_locations (Gee.ArrayList<string> paths) {
            if (paths.size == 0) return;
            view.get_clipboard (Gdk.SELECTION_CLIPBOARD).set_text (string.joinv ("\n", paths.to_array ()), -1);
        }
        private static void position_path_menu (Gtk.Menu menu, ref int x, ref int y, out bool push_in) {
            push_in = true;
            var tree = (Gtk.TreeView) menu.get_attach_widget ();
            Gtk.TreePath? path;
            tree.get_cursor (out path, null);
            if (path == null) return;
            Gdk.Rectangle cell;
            tree.get_cell_area (path, tree.get_column (Col.TITLE), out cell);
            tree.get_bin_window ().get_root_coords (cell.x, cell.y + cell.height, out x, out y);
        }
        private bool path_menu (uint button, uint32 time) {
            var paths = selected_locations ();
            var menu = new Gtk.Menu ();
            menu.attach_to_widget (view, null);
            var copy = new Gtk.MenuItem.with_label (dngettext (SCHEMA, "Copy Path", "Copy Paths", paths.size));
            copy.sensitive = paths.size > 0;
            copy.activate.connect (() => copy_locations (paths));
            menu.append (copy);
            menu.selection_done.connect ((shell) => shell.destroy ());
            menu.show_all ();
            // GTK 3.20 predates popup_at_rect. Anchor keyboard requests to the focused row.
            if (button == 0) menu.popup (null, null, position_path_menu, button, time);
            else menu.popup (null, null, null, button, time);
            return true;
        }
        private void update_actions () {
            var id = selected_id ();
            var s = data.lookup (id);
            bool active = id == w.auto_id;
            bool locked = owners.contains (id) || (active && s != null && !flag (s, "tracking_stopped"));
            actions[0].sensitive = actions[1].sensitive = actions[2].sensitive = s != null && !active;
            actions[3].sensitive = actions[5].sensitive = s != null && !locked;
            actions[4].sensitive = s != null && named (s);
        }
        private void update_preview () {
            PreviewTab[] tabs = {};
            if (preview.visible) view.get_selection ().selected_foreach ((model, path, iter) => {
                var s = data.lookup (field (iter, Col.ID));
                if (s == null) return;
                Gtk.TreeIter parent;
                string id = field (iter, Col.DOC);
                if (!rows.iter_parent (out parent, iter)) parent = iter;
                // Below its layout a row says only _ ("Unsaved changes").
                string label = field (parent, Col.TITLE);
                var layout = data.lookup (str (s, "current_session_id"));
                if (layout != null && !label.has_prefix (title (layout))) label = title (layout) + " · " + label;
                for (uint i = 0; i < docs (s).get_length (); i++) {
                    var d = docs (s).get_object_element (i);
                    // A session with a single tab previews that tab.
                    if (id == "" ? docs (s).get_length () > 1 : str (d, "document_id") != id) continue;
                    var tab = new PreviewTab (s, d, tab_name (d).make_valid (), label);
                    if (tabs.length == 0 || !tab.same (tabs[tabs.length - 1])) tabs += tab;
                }
            });
            preview.select (tabs, num (data.root, "generation"));
        }
        // Give the preview its own height where the screen has room, so the
        // list keeps its size. The rest comes out of the list.
        private int room (int height) {
            var parent = dialog.get_window () ?? w.window.get_window ();
            var screen = dialog.get_screen ();
            var area = screen.get_monitor_workarea (screen.get_monitor_at_window (parent));
            return int.max (0, int.min (PREVIEW_HEIGHT, area.height - TITLE_BAR - height));
        }
        private void show_preview (bool show) {
            if (show == preview.visible) return;
            int width, height;
            dialog.get_size (out width, out height);
            if (show) grown = room (height);
            preview.visible = show;
            dialog.resize (width, show ? height + grown : int.max (1, height - grown));
            update_preview ();
        }
        private static string tab_name (Json.Object d) {
            string uri = str (d, "source_uri");
            string name = str (d, "display_name");
            return uri == "" ? name : File.new_for_uri (uri).get_basename () ?? name;
        }
        private void toggle (Gtk.TreePath path) {
            if (view.is_row_expanded (path)) view.collapse_row (path);
            else view.expand_row (path, false);
        }
        private void remember (Gtk.TreeIter iter, bool show) {
            if (rebuilding) return;
            string id = field (iter, Col.ID);
            if (show) expanded.add (id);
            else expanded.remove (id);
            rows.set (iter, Col.TOGGLE, show ? "[−]" : "[+]");
        }
        public Manager (SessionSaverWindow owner) {
            w = owner;
            p = w.core.settings;
            data = w.core.catalog;
            dialog = new Gtk.Dialog.with_buttons (_ ("Manage Sessions"), w.window,
                Gtk.DialogFlags.MODAL | Gtk.DialogFlags.DESTROY_WITH_PARENT, _ ("Close"), Gtk.ResponseType.CLOSE);
            dialog.set_default_size (935, 605);
            var body = dialog.get_content_area ();
            body.margin = 14;
            body.spacing = 10;
            summary = new Gtk.Label ("");
            summary.xalign = 0;
            summary.ellipsize = Pango.EllipsizeMode.END;
            var top = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            top.pack_start (summary, true, true);
            var named_actions = new Gtk.Box (Gtk.Orientation.VERTICAL, 6);
            var save = new Gtk.Button.with_label (_ ("Save Session As…"));
            save.clicked.connect (() => w.save_named.begin (false));
            var update = new Gtk.Button.with_label (_ ("Update Named Session…"));
            update.clicked.connect (() => w.save_named.begin (true));
            named_actions.add (save);
            named_actions.add (update);
            top.pack_end (named_actions, false, false);
            body.pack_start (top, false, false);
            var filters = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 10);
            string[] flags = {"group", "only-current", "only-issues"};
            string[] names = {_ ("Group by Type"), _ ("Current Window only"), _ ("Unresolved only")};
            for (int i = 0; i < flags.length; i++) {
                var button = new Gtk.CheckButton.with_label (names[i]);
                p.bind (flags[i], button, "active", SettingsBindFlags.DEFAULT);
                button.notify["active"].connect (() => { Idle.add (() => { if (open) refresh (); return false; }); });
                filters.add (button);
            }
            var filter = new Gtk.ComboBoxText ();
            foreach (var name in new string[] {_ ("All"), C_ ("session type", "Named"), C_ ("session type", "Automatic"), _ ("Unresolved / Error"), _ ("Current Window")})
                filter.append_text (name);
            filter.active = p.get_int ("filter");
            filter.changed.connect (() => { p.set_int ("filter", filter.active); refresh (); });
            filters.pack_end (filter, false, false);
            body.pack_start (filters, false, false);
            rows = new Gtk.TreeStore (12, typeof (string), typeof (string), typeof (string), typeof (string),
                typeof (string), typeof (string), typeof (int), typeof (string), typeof (string), typeof (string),
                typeof (uint), typeof (string));
            view = new Gtk.TreeView.with_model (rows);
            view.get_selection ().mode = Gtk.SelectionMode.MULTIPLE;
            // GTK's multiple mode focuses the first row without selecting it on Tab.
            view.focus_in_event.connect (() => {
                Gtk.TreePath? path;
                view.get_cursor (out path, null);
                if (view.get_selection ().count_selected_rows () == 0 && rows.iter_n_children (null) > 0)
                    view.set_cursor (path ?? new Gtk.TreePath.first (), null, false);
                return false;
            });
            view.set_search_column (Col.TITLE);
            view.tooltip_column = Col.TOOLTIP;
            view.show_expanders = false;
            view.level_indentation = 18;
            view.row_expanded.connect ((iter, path) => remember (iter, true));
            view.row_collapsed.connect ((iter, path) => remember (iter, false));
            view.row_activated.connect ((path, column) => {
                if (column != view.get_column (0) && actions[0].sensitive) dialog.response (0);
            });
            var toggle_col = new Gtk.TreeViewColumn.with_attributes ("", new Gtk.CellRendererText (), "text", Col.TOGGLE);
            toggle_col.min_width = 38;
            view.append_column (toggle_col);
            view.popup_menu.connect (() => path_menu (0, Gtk.get_current_event_time ()));
            view.button_press_event.connect ((event) => {
                if (event.window != view.get_bin_window ()) return false;
                Gtk.TreePath path;
                unowned Gtk.TreeViewColumn col;
                if (!view.get_path_at_pos ((int) event.x, (int) event.y, out path, out col, null, null)) return false;
                if (event.triggers_context_menu ()) {
                    view.grab_focus ();
                    if (!view.get_selection ().path_is_selected (path)) view.set_cursor (path, null, false);
                    return path_menu (event.button, event.time);
                }
                if (event.button != 1 || col != toggle_col || path.get_depth () != 1) return false;
                if (event.type == Gdk.EventType.BUTTON_PRESS) {
                    view.grab_focus ();
                    view.set_cursor (path, null, false);
                    toggle (path);
                }
                return true;
            });
            view.key_press_event.connect ((event) => {
                Gtk.TreePath? path;
                view.get_cursor (out path, null);
                if (path == null) return false;
                switch (event.keyval) {
                    case Gdk.Key.Right: case Gdk.Key.plus: case Gdk.Key.KP_Add:
                        view.expand_row (path, false);
                        return true;
                    case Gdk.Key.Left: case Gdk.Key.minus: case Gdk.Key.KP_Subtract:
                        if (!view.collapse_row (path) && path.get_depth () > 1 && path.up ())
                            view.set_cursor (path, null, false);
                        return true;
                    case Gdk.Key.Return: case Gdk.Key.KP_Enter:
                        if (actions[0].sensitive) dialog.response (0);
                        return true;
                }
                return false;
            });
            string[] headers = {_ ("Type"), C_ ("session column", "Saved"), _ ("Session / File"), _ ("Tabs"), _ ("Status")};
            for (int i = 0; i < headers.length; i++) {
                int index = i;
                var cell = new Gtk.CellRendererText ();
                if (i == 2 || i == 0 || i == 4) cell.ellipsize = Pango.EllipsizeMode.MIDDLE;
                var col = new Gtk.TreeViewColumn.with_attributes (headers[i], cell, "text", i + 1, "weight", Col.WEIGHT);
                if (i == 2) col.add_attribute (cell, "xpad", Col.PAD);
                col.resizable = true;
                col.expand = i == 2;
                col.min_width = i == 0 ? 174 : (i == 4 ? 155 : 50);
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
            preview = new PreviewPane (w.core);
            preview.visible = p.get_boolean ("preview");
            if (preview.visible) {
                grown = room (605);
                dialog.set_default_size (935, 605 + grown);
            }
            var split = new Gtk.Paned (Gtk.Orientation.VERTICAL);
            split.pack1 (scroll, true, false);
            split.pack2 (preview, false, false);
            // GtkPaned visits its second child first. Keep Tab in reading order.
            var order = new List<Gtk.Widget> ();
            order.append (scroll);
            order.append (preview);
            split.set_focus_chain (order);
            body.pack_start (split, true, true);
            var ops = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
            string[] commands = {_ ("_Open"), _ ("Open in _New Window"), _ ("_Append"), _ ("_Rename"), _ ("_Update…"), _ ("_Delete")};
            for (int i = 0; i < commands.length; i++) {
                int index = i;
                var b = new Gtk.Button.with_mnemonic (commands[i]);
                actions.add (b);
                b.clicked.connect (() => dialog.response (index));
                ops.add (b);
            }
            var expand = new Gtk.Button.with_mnemonic (_ ("_Expand All"));
            var collapse = new Gtk.Button.with_mnemonic (_ ("_Collapse All"));
            expand.clicked.connect (() => view.expand_all ());
            collapse.clicked.connect (() => view.collapse_all ());
            var previews = new Gtk.ToggleButton.with_mnemonic (_ ("_Preview"));
            previews.tooltip_text = _ ("Show the unsaved text of the selected files and drafts");
            p.bind ("preview", previews, "active", SettingsBindFlags.DEFAULT);
            previews.toggled.connect (() => {
                show_preview (previews.active);
                // The arrow keys should move through the drafts next.
                view.grab_focus ();
            });
            ops.pack_end (collapse, false, false);
            ops.pack_end (expand, false, false);
            ops.pack_end (previews, false, false);
            body.pack_end (ops, false, false);
            view.get_selection ().changed.connect (() => {
                if (rebuilding) return;
                update_actions ();
                update_preview ();
            });
        }
        private void refresh () {
            if (!open) return;
            var last = data.latest (w.wid);
            var auto_set = data.lookup (w.auto_id);
            var from = data.lookup (w.opened);
            string last_text = last == null ? C_ ("last named save", "None") : title (data.lookup (str (last, "session_id"))) +
                "   " + stamp (num (last, "saved_at"));
            string recovery = auto_set == null ? _ ("Pending") : stamp (num (auto_set, "saved_at"));
            if (!p.get_boolean ("automatic")) recovery = _ ("Disabled");
            // Translators: tab count, unsaved count, last named save, recovery status.
            summary.label = _ ("Current window   ·   %s   ·   %s\nLast named save    %s\nAutomatic recovery    %s").printf (
                tab_count (w.window.get_documents ().length ()),
                unsaved_count (w.window.get_unsaved_documents ().length ()),
                last_text, w.core.problem ?? recovery) + (from == null ? "" : _ ("\nOpened from    %s").printf (title (from)));
            var current = data.lookup (w.current_session_id);
            summary.label += _ ("\nCurrent session    %s").printf (current == null ? _ ("None") : title (current));
            if (auto_set != null && count (auto_set, true) > 0)
                summary.label += "\n" + unresolved_count (count (auto_set, true));
            var list = new Listing (data, w.wid, w.current_session_id);
            list.filter = p.get_int ("filter");
            list.grouped = p.get_boolean ("group");
            list.current_only = p.get_boolean ("only-current");
            list.issues_only = p.get_boolean ("only-issues");
            list.order = p.get_int ("order");
            list.descending = p.get_boolean ("descending");
            for (int i = 0; i < 4; i++) {
                var column = view.get_column (i + 1);
                column.sort_indicator = i == list.order;
                column.sort_order = list.descending ? Gtk.SortType.DESCENDING : Gtk.SortType.ASCENDING;
            }
            var keep = new Gee.HashSet<string> ();
            var selection = view.get_selection ();
            Gtk.TreePath? cursor;
            view.get_cursor (out cursor, null);
            string focus = "";
            selection.selected_foreach ((model, path, iter) => {
                string key = row_key (iter);
                keep.add (key);
                if (cursor != null && cursor.compare (path) == 0) focus = key;
            });
            rebuilding = true;
            rows.clear ();
            cursor = null;
            var selected = new Gee.ArrayList<Gtk.TreePath> ();
            var paths = new Gee.ArrayList<Gtk.TreePath> ();
            int group = -1;
            string[] groups = {_ ("Unresolved / Error"), _ ("Current Window"), C_ ("session type", "Named"), C_ ("session type", "Automatic")};
            foreach (var block in list.blocks ()) {
                if (list.grouped && group != block.group) {
                    group = block.group;
                    Gtk.TreeIter heading;
                    rows.append (out heading, null);
                    rows.set (heading, Col.ID, "", Col.DOC, "", Col.TYPE, groups[group], Col.WEIGHT, 700);
                }
                add_row (list, block.lead, false);
                foreach (var s in block.pending) add_row (list, s, true);
                foreach (var s in block.clean) add_row (list, s, true);
            }
            rows.foreach ((model, path, iter) => {
                if (path.get_depth () == 1 && expanded.contains (field (iter, Col.ID))) paths.add (path.copy ());
                if (keep.is_empty) return false;
                string key = row_key (iter);
                if (keep.contains (key)) {
                    selected.add (path.copy ());
                    if (key == focus) cursor = path.copy ();
                }
                return false;
            });
            foreach (var path in paths) view.expand_row (path, false);
            // set_cursor clears other selections, so restore the remaining rows afterwards.
            if (!selected.is_empty) view.set_cursor (cursor ?? selected[0], null, false);
            foreach (var path in selected) selection.select_path (path);
            rebuilding = false;
            update_actions ();
            update_preview ();
        }

        private void add_row (Listing list, Json.Object s, bool linked) {
            string id = str (s, "session_id");
            string kind = named (s) ? C_ ("session type", "Named") : C_ ("session type", "Automatic");
            if (id == w.auto_id) kind += _ (" · This window");
            else if (owners.contains (id)) kind += _ ("\nIn use · %s").printf (str (s, "window_id").substring (0, 8));
            else if (list.associated (s)) kind += _ (" · Current");
            int pending = named (s) ? 0 : data.pending_count (s);
            string label = title (s);
            var layout = data.lookup (str (s, "current_session_id"));
            if (layout != null) {
                if (pending > 0) label = _ ("Unsaved changes") + (str (s, "name") == "" ? "" : " · " + label);
                if (!linked) label = title (layout) + " · " + label;
            }
            var status = new Gee.ArrayList<string> ();
            if (flag (s, "set_aside")) status.add (_ ("Set aside"));
            if (flag (s, "tracking_stopped")) status.add (_ ("Tracking stopped"));
            if (flag (s, "damaged")) status.add (_ ("Damaged"));
            int issues = count (s, true);
            if (issues > 0) status.add (unresolved_count (issues));
            if (pending > 0) status.add (unsaved_count (pending));
            var detail = string.joinv ("\n", status.to_array ());
            uint n = docs (s).get_length ();
            Gtk.TreeIter parent;
            rows.append (out parent, null);
            rows.set (parent, Col.ID, id, Col.DOC, "", Col.TYPE, kind, Col.TITLE, label,
                Col.PAD, linked ? 18u : 2u,
                Col.SAVED, stamp (num (s, "saved_at")), Col.TABS, n.to_string (), Col.STATE, detail,
                Col.TOGGLE, n == 0 ? "" : (expanded.contains (id) ? "[−]" : "[+]"), Col.WEIGHT, 400,
                Col.TOOLTIP, Markup.escape_text (label + "\n" + kind + "   " + detail + "\n" + title (s)));
            for (uint i = 0; i < n; i++) {
                var d = docs (s).get_object_element (i);
                string uri = str (d, "source_uri");
                string name = tab_name (d);
                string folder = "";
                string full = "";
                if (uri != "") {
                    var parent_dir = File.new_for_uri (uri).get_parent ();
                    if (parent_dir != null) {
                        full = parent_dir.get_parse_name ();
                        var relative = home.get_relative_path (parent_dir);
                        if (parent_dir.equal (home)) folder = "~";
                        else if (relative != null && relative.validate ()) folder = "~/" + relative;
                        else folder = full;
                    }
                }
                string state = str (d, "source_status");
                if (state == "available" || state == "none") state = "";
                else if (state != "") state = source_label (state);
                if (state == "" && flag (d, "detached") && !flag (d, "appended_copy")) state = _ ("Detached");
                if (flag (d, "reference_only")) state = _ ("Reference only\n") + state;
                if (uri == "") state = _ ("Draft\n") + state;
                else if (flag (d, "modified")) state = _ ("Unsaved\n") + state;
                if (flag (d, "appended_copy")) state = _ ("Appended copy\n") + state;
                string text = name + (folder == "" ? "" : "\n" + folder);
                string tip = name + (full == "" ? "" : "\n" + full) + "\n" + state;
                Gtk.TreeIter child;
                rows.append (out child, parent);
                rows.set (child, Col.ID, id, Col.DOC, str (d, "document_id"), Col.URI, uri, Col.TITLE, text,
                    Col.PAD, 34u, Col.STATE, state.strip (), Col.WEIGHT, 400, Col.TOOLTIP, Markup.escape_text (tip));
            }
        }
        private void updated () {
            if (num (w.core.catalog.root, "generation") >= num (data.root, "generation"))
                data = w.core.catalog;
            refresh ();
            reload.begin ();
        }
        private async void reload () {
            if (refreshing) { refresh_again = true; return; }
            refreshing = true;
            try {
                Catalog snapshot = null;
                var live = new Gee.HashSet<string> ();
                var excluded = w.core.exclusions ();
                yield w.core.run (() => {
                    var store = w.core.store;
                    snapshot = store.read ();
                    var mounts = store.mounts ();
                    foreach (var key in snapshot.sessions.get_members ()) {
                        var s = snapshot.lookup (key);
                        if (!named (s) && store.in_use (s)) live.add (key);
                        for (uint i = 0; i < docs (s).get_length (); i++) {
                            var d = docs (s).get_object_element (i);
                            try {
                                string uri = str (d, "source_uri");
                                if (flag (d, "reference_only")) {
                                    if (uri.has_prefix ("file:///")) {
                                        string state = reference_status (uri, excluded, mounts);
                                        d.set_string_member ("source_status", state);
                                    }
                                    continue;
                                }
                                string? draft = store.payload (d, "draft");
                                string? original = store.payload (d, "base");
                                string state;
                                if (uri == "") continue;
                                var source = mounts.inspect (uri, excluded, d);
                                if (!source.covered) state = "excluded";
                                else if (!source.available) state = source.unavailable_status;
                                else if (source.remote || source.network) continue; // Opening the manager must not poll remote servers.
                                else if (draft == null) state = file_status (File.new_for_uri (uri));
                                else {
                                    var disk = new Disk (d, excluded, mounts, store.limit);
                                    state = disk.compare (d, original, draft);
                                    if (state == "modified" || state == "clean") state = "available";
                                }
                                d.set_string_member ("source_status", state);
                            } catch (Error e) {
                                d.set_string_member ("source_status", "damaged");
                                s.set_boolean_member ("damaged", true);
                            }
                        }
                    }
                });
                if (open && num (snapshot.root, "generation") >= num (data.root, "generation")) {
                    owners = live;
                    data = snapshot;
                    refresh ();
                }
            } catch (Error e) { if (open) summary.label = e.message; }
            finally {
                refreshing = false;
                if (open && refresh_again) {
                    refresh_again = false;
                    reload.begin ();
                }
            }
        }
        private async void change (Json.Object selected, string? name) {
            try {
                Catalog c = null;
                yield w.core.run (() => { c = w.core.store.manage (selected, name); });
                w.core.publish (c);
            } catch (Error e) { if (open) { notice (dialog, e.message); reload.begin (); } }
        }
        public void display () {
            open = true;
            // GTK matches across keyboard groups. Insert also works without a Latin layout.
            var shortcuts = new Gtk.AccelGroup ();
            foreach (uint key in new uint[] { Gdk.Key.c, Gdk.Key.Insert }) {
                shortcuts.connect (key, Gdk.ModifierType.CONTROL_MASK, Gtk.AccelFlags.VISIBLE, () => {
                    if (!view.has_focus) return false;
                    copy_locations (selected_locations ());
                    return true;
                });
            }
            dialog.add_accel_group (shortcuts);
            FileMonitor? catalog_monitor = null;
            try {
                catalog_monitor = File.new_for_path (w.core.store.path + "/catalog.json").monitor_file (FileMonitorFlags.NONE);
                catalog_monitor.changed.connect (() => { if (open) reload.begin (); });
            } catch (Error e) { /* In-process updates still refresh this view. */ }
            w.core.refreshed.connect (updated);
            updated ();
            dialog.show_all ();
            while (w.alive) {
                int answer = dialog.run ();
                if (answer < 0) break;
                if (answer >= actions.size || !actions[answer].sensitive) continue;
                var s = data.lookup (selected_id ());
                if (s == null) { notice (dialog, _ ("Select a session first.")); continue; }
                if (answer <= 2) {
                    bool append = answer == 2;
                    if (!named (s) && str (s, "window_id") == w.wid) continue;
                    w.open_session.begin (s, append, answer == 1);
                    break;
                } else if (answer == 3) {
                    var name = request_name (dialog, _ ("Rename"), title (s));
                    if (name != null) change.begin (s, name);
                } else if (answer == 4) {
                    if (named (s)) w.save_named.begin (true, s);
                    else notice (dialog, _ ("Open the recovery set and use Save Session As to save a layout."));
                } else {
                    string question;
                    var layout = data.lookup (str (s, "current_session_id"));
                    // Translators: deleting a layout also discards its saved scratchpads.
                    if (named (s)) question = _ ("Delete the layout “%s” and its saved scratchpads? Automatic recovery sets will remain available.").printf (title (s));
                    else question = _ ("Delete %s").printf (owner_label (s)) +
                        (layout == null ? "" : _ ("\nFor “%s”").printf (title (layout))) +
                        _ ("\nThis discards this recovery set and its unsaved work. Other windows and layouts are unchanged.");
                    if (confirm (dialog, question)) change.begin (s, null);
                }
            }
            open = false;
            catalog_monitor?.cancel ();
            w.core.refreshed.disconnect (updated);
            dialog.remove_accel_group (shortcuts);
            dialog.destroy ();
        }
    }
}

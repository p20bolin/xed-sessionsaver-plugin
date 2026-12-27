// SPDX-FileCopyrightText: 2026 Peter Bolin
// SPDX-License-Identifier: GPL-3.0-only
namespace SessionSaverPlugin {
    // Rows refer to live tabs, never to a layout or the last checkpoint.
    // Only the copied record and plain values are inspected on the worker.
    internal class RevertItem : Object {
        public Tracked tab;
        private Json.Object token;
        public Json.Object info;
        private int revision;
        private bool verified;
        private int limit;
        private string hash;
        private string inode;
        private string device;
        public string label;
        public string action = _ ("Source unverified");
        public bool scratch;
        public bool enabled;
        public bool selected;
        public bool loaded;

        public RevertItem (Tracked t, int number) {
            tab = t;
            token = t.meta;
            limit = t.owner.core.store.limit;
            info = duplicate (token);
            revision = t.revision;
            string uri = str (info, "source_uri");
            label = uri == "" ? t.doc.get_short_name_for_display () : File.new_for_uri (uri).get_parse_name ();
            // Two appended versions may have the same pathname.
            label = _ ("Tab %d · %s").printf (number, flag (info, "appended_copy") ? _ ("Appended copy · %s").printf (label) : label);
            scratch = uri == "" && str (info, "origin") == "untitled" && t.doc.get_location () == null;
            if (t.opted_out || t.excluded) {
                action = _ ("Excluded from recovery");
            } else if (scratch) {
                enabled = true;
                action = _ ("Discard draft");
            } else {
                verified = uri != "" && info.has_member ("uncertain") &&
                    !flag (info, "uncertain") && t.original != null && str (info, "source_sha256") != "";
            }
        }

        public void inspect (string[] filters, Mounts mounts) {
            if (!verified) return;
            var disk = new Disk (info, filters, mounts, limit);
            if (!disk.allowed || disk.status != "available") {
                action = disk.allowed ? source_label (disk.status) : _ ("Excluded from recovery");
                return;
            }
            hash = disk.raw_hash;
            inode = disk.inode;
            device = disk.device;
            enabled = selected = true;
            action = hash != str (info, "source_sha256") || str (info, "source_status") == "conflict"
                ? _ ("Conflict · Use disk version") : _ ("Reload from disk");
        }

        public string verify (string[] filters, Mounts mounts, string? loaded = null) throws Error {
            // The original buffer's BOM setting may predate an external edit.
            // Learn the representation of the fresh native load just as probe()
            // does, without changing the record used to protect the old draft.
            var source = duplicate (info);
            source.remove_member ("bom_in_buffer");
            var disk = new Disk (source, filters, mounts, limit);
            if (!disk.allowed || disk.status != "available" || disk.text == null)
                throw new IOError.FAILED (source_label (disk.status));
            if (disk.raw_hash != hash || disk.inode != inode || disk.device != device)
                throw new IOError.BUSY (_ ("Source changed during review"));
            if (loaded != null && disk.bom) disk.establish (source, loaded);
            return disk.text;
        }

        public bool current (SessionSaverWindow owner) {
            if (tab.owner != owner || tab.doc == null || tab.meta != token || tab.revision != revision ||
                tab.checking || tab.pending_load || tab.probing || tab.excluded || tab.opted_out ||
                !tab.has_draft ()) return false;
            var state = tab.tab.get_state ();
            if (state != Xed.TabState.STATE_NORMAL && state != Xed.TabState.STATE_EXTERNALLY_MODIFIED_NOTIFICATION)
                return false;
            var location = tab.doc.get_location ();
            return scratch ? location == null : str (token, "source_uri") == str (info, "source_uri") &&
                (location == null || location.get_uri () == str (info, "source_uri"));
        }
    }

    private void revert_count (Gtk.Button button, Gee.List<RevertItem> rows) {
        int files = 0, drafts = 0;
        foreach (var row in rows) {
            if (!row.selected) continue;
            if (row.scratch) drafts++;
            else files++;
        }
        string label = dngettext (SCHEMA, "Revert %d File", "Revert %d Files", files).printf (files);
        if (drafts > 0) {
            string discard = dngettext (SCHEMA, "Discard %d Draft", "Discard %d Drafts", drafts).printf (drafts);
            label = files == 0 ? discard : _ ("%s and %s").printf (label, discard);
        }
        button.label = "_" + label;
        button.sensitive = files + drafts > 0;
    }

    internal bool confirm_revert (Gtk.Window parent, Gee.List<RevertItem> rows) {
        var reasons = new Gee.TreeSet<string> ();
        foreach (var row in rows) {
            if (row.enabled) { reasons.clear (); break; }
            reasons.add (row.action);
        }
        if (!reasons.is_empty) {
            notice (parent, _ ("None of the unsaved changes can be reverted here.\n\n%s").printf (string.joinv ("\n", reasons.to_array ())));
            return false;
        }
        var dialog = new Gtk.Dialog.with_buttons (_ ("Revert Unsaved Files"), parent,
            Gtk.DialogFlags.MODAL | Gtk.DialogFlags.DESTROY_WITH_PARENT, _ ("_Cancel"), Gtk.ResponseType.CANCEL);
        var confirm = (Gtk.Button) dialog.add_button (_ ("_Revert"), Gtk.ResponseType.ACCEPT);
        confirm.get_style_context ().add_class ("destructive-action");
        dialog.set_default_response (Gtk.ResponseType.CANCEL);
        var box = (Gtk.Box) dialog.get_content_area ();
        box.spacing = 12;
        box.border_width = 12;
        var warning = new Gtk.Label (_ ("You will lose the selected unsaved changes, including anything typed since resume.\n") +
                                     _ ("Reverted files stay open. Discarded drafts close."));
        warning.xalign = 0;
        box.pack_start (warning, false, false);

        var model = new Gtk.ListStore (5, typeof (bool), typeof (bool), typeof (string), typeof (string), typeof (string));
        foreach (var row in rows) {
            Gtk.TreeIter iter;
            model.append (out iter);
            model.set (iter, 0, row.selected, 1, row.enabled, 2, row.label, 3, row.action,
                       4, Markup.escape_text (row.label));
        }
        var view = new Gtk.TreeView.with_model (model);
        view.enable_search = false;
        var check = new Gtk.CellRendererToggle ();
        view.insert_column_with_attributes (-1, C_ ("selection column", "Revert"), check, "active", 0, "activatable", 1, "sensitive", 1);
        var path = new Gtk.CellRendererText ();
        path.ellipsize = Pango.EllipsizeMode.MIDDLE;
        path.xpad = 6;
        view.insert_column_with_attributes (-1, _ ("Working document"), path, "text", 2, "sensitive", 1);
        view.get_column (1).expand = true;
        view.insert_column_with_attributes (-1, _ ("Action"), new Gtk.CellRendererText (), "text", 3);
        view.tooltip_column = 4;
        check.toggled.connect ((s) => {
            Gtk.TreeIter iter;
            if (!model.get_iter_from_string (out iter, s)) return;
            var row = rows[int.parse (s)];
            if (!row.enabled) return;
            row.selected = !row.selected;
            model.set (iter, 0, row.selected);
            revert_count (confirm, rows);
            // Switching between Revert and Discard changes the mnemonic.
            // Refresh it before the next key, even when GTK's idle is delayed.
            dialog.keys_changed ();
        });
        var scroll = new Gtk.ScrolledWindow (null, null);
        scroll.set_size_request (640, 210);
        scroll.shadow_type = Gtk.ShadowType.IN;
        scroll.add (view);
        box.pack_start (scroll, true, true);
        revert_count (confirm, rows);
        dialog.show_all ();
        view.set_cursor (new Gtk.TreePath.first (), view.get_column (0), false);
        view.grab_focus ();
        bool accepted = dialog.run () == Gtk.ResponseType.ACCEPT && confirm.sensitive;
        dialog.destroy ();
        return accepted;
    }
}

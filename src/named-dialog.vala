// SPDX-FileCopyrightText: 2026 Peter Bolin
// SPDX-License-Identifier: GPL-3.0-only
namespace SessionSaverPlugin {
    internal enum LayoutChoice { CANCEL, ONLY, FILES, REVIEW, ENABLE }

    internal class LayoutReview : Object {
        public Gee.ArrayList<LayoutTab> tabs = new Gee.ArrayList<LayoutTab> ();
        public bool automatic;
        public int files;
        private int drafts;
        private int retained;
        private bool references;
        private Gee.ArrayList<string> warnings = new Gee.ArrayList<string> ();

        public LayoutReview (bool enabled) { automatic = enabled; }

        public void inspect (string[] filters, Mounts mounts) {
            foreach (var t in tabs) {
                t.classify (mounts, filters);
                if (t.kind != Coverage.OMITTED) retained++;
                if (t.dirty && t.sourced) files++;
                if (t.dirty && !t.sourced && t.kind == Coverage.COVERED) drafts++;
                if (t.kind == Coverage.REFERENCE) references = true;
                if (t.kind == Coverage.COVERED) continue;
                string message = t.kind == Coverage.REFERENCE ? _ ("Reference only") : _ ("Omitted from the layout");
                if (t.sourced && !t.opted_out && t.location == null) message += _ (" (unsafe location)");
                if (t.large) message += _ (" (over size limit)");
                message += " — " + t.label;
                if (t.dirty) message = _ ("%s. You’ll lose these edits if you close without saving.").printf (message);
                warnings.add (message);
            }
        }
        // A non-null set means Save Files and Session finished. Skip only
        // the copies closed by confirmed writes and compare all survivors.
        public bool same_coverage (LayoutReview other, Gee.Set<string>? saved_copies = null) {
            if (automatic != other.automatic || other.retained == 0) return false;
            int next = 0;
            foreach (var a in tabs) {
                if (saved_copies != null && saved_copies.contains (str (a.info, "document_id"))) continue;
                if (next >= other.tabs.size) return false;
                var b = other.tabs[next++];
                if (str (a.info, "document_id") != str (b.info, "document_id") ||
                    a.kind != b.kind || a.location != b.location || a.label != b.label ||
                    a.large != b.large || a.opted_out != b.opted_out ||
                    (a.dirty != b.dirty && !(saved_copies != null && a.sourced && !b.dirty))) return false;
            }
            return next == other.tabs.size;
        }
        public void verify (string[] filters, Mounts mounts) throws Error {
            foreach (var t in tabs) t.verify (mounts, filters);
        }
        private Gtk.Label line (string message) {
            var label = new Gtk.Label (message);
            label.xalign = 0;
            label.wrap = true;
            label.wrap_mode = Pango.WrapMode.WORD_CHAR;
            label.max_width_chars = 68;
            return label;
        }
        public LayoutChoice prompt (Gtk.Window parent, bool update, ref string name, bool name_taken, bool encrypted) {
            string title = update ? _ ("Update Named Session") : _ ("Save Session As");
            if (name_taken) title = _ ("Choose Another Session Name");
            var d = new Gtk.Dialog.with_buttons (title,
                parent, Gtk.DialogFlags.MODAL | Gtk.DialogFlags.DESTROY_WITH_PARENT,
                _ ("Cancel"), (int) LayoutChoice.CANCEL,
                _ ("Save _Files and Session"), (int) LayoutChoice.FILES,
                _ ("Save Session Onl_y"), (int) LayoutChoice.ONLY);
            var box = d.get_content_area ();
            box.margin = 16;
            box.spacing = 10;
            var entry = new Gtk.Entry ();
            entry.text = name;
            // Translators: replacing a named layout does not replace the files on disk.
            if (update) box.add (line (_ ("Replace the saved layout “%s”?").printf (name)));
            else box.add (entry);
            if (name_taken)
                box.add (line (_ ("“%s” is already in use. Choose another name or use Update in Manage Sessions.").printf (name)));
            string counts = dngettext (SCHEMA, "%d modified file", "%d modified files", files).printf (files) +
                "   ·   " + dngettext (SCHEMA, "%d untitled draft", "%d untitled drafts", drafts).printf (drafts);
            box.add (line (counts + "\n" +
                _ ("The layout keeps file locations and eligible untitled drafts.") +
                (automatic ? _ (" Covered file edits go into automatic recovery.") : _ (" Automatic recovery is off."))));
            if (!warnings.is_empty) {
                var scroll = new Gtk.ScrolledWindow (null, null);
                scroll.set_policy (Gtk.PolicyType.NEVER, Gtk.PolicyType.AUTOMATIC);
                scroll.set_size_request (460, int.min (170, warnings.size * 55));
                scroll.add (line (string.joinv ("\n", warnings.to_array ())));
                box.add (scroll);
            }
            if (references) {
                box.add (line (encrypted ? protected_notice () : privacy_notice ()));
                var link = new Gtk.LinkButton.with_label ("about:blank", _ ("E_xcluded directories"));
                link.use_underline = true;
                link.halign = Gtk.Align.START;
                link.activate_link.connect (() => {
                    d.response ((int) LayoutChoice.REVIEW);
                    return true;
                });
                box.add (link);
            }
            bool can_leave = automatic || files == 0;
            if (!can_leave) {
                box.add (line (_ ("Save modified files first or enable automatic recovery.")));
                var enable = new Gtk.Button.with_mnemonic (_ ("_Enable Automatic Recovery"));
                enable.clicked.connect (() => d.response ((int) LayoutChoice.ENABLE));
                box.add (enable);
            }
            if (retained == 0) box.add (line (_ ("No tabs can be included in this layout.")));
            entry.changed.connect (() => {
                bool valid = entry.text.strip () != "" && retained > 0;
                d.set_response_sensitive ((int) LayoutChoice.ONLY, valid && can_leave);
                d.set_response_sensitive ((int) LayoutChoice.FILES, valid);
            });
            entry.changed ();
            bool simple = can_leave && files == 0 && warnings.is_empty && !update;
            d.set_default_response ((int) (simple ? LayoutChoice.ONLY : LayoutChoice.CANCEL));
            entry.activates_default = simple;
            d.show_all ();
            int answer = d.run ();
            name = entry.text.strip ();
            d.destroy ();
            return answer < 0 ? LayoutChoice.CANCEL : (LayoutChoice) answer;
        }
    }
    internal unowned string protected_notice () { return _ ("Recovery data is encrypted. References can still appear in Xed’s recent files."); }
    internal unowned string privacy_notice () { return _ ("Paths and filenames are stored in plaintext. Exclude sensitive locations before saving."); }
}

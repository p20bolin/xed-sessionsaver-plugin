// SPDX-FileCopyrightText: 2026 Peter Bolin
// SPDX-License-Identifier: GPL-3.0-only
namespace SessionSaverPlugin {
    // One stored tab the manager can preview. A new checkpoint of the same
    // tab has another draft object, so it compares as a different draft.
    internal class PreviewTab : Object {
        public string session_id;
        public string document_id;
        public string name;
        public string session_label;
        private string draft;
        public PreviewTab (Json.Object s, Json.Object d, string name, string session_label) {
            session_id = str (s, "session_id");
            document_id = str (d, "document_id");
            draft = str (d, "draft_object");
            this.name = name;
            this.session_label = session_label;
        }
        public bool same (PreviewTab? other) {
            return other != null && session_id == other.session_id &&
                document_id == other.document_id && draft == other.draft;
        }
    }

    private class PreviewPage : Gtk.Box {
        public PreviewTab? tab;
        public bool pending;
        private Gtk.Label heading = new Gtk.Label ("");
        private Gtk.Label caption = new Gtk.Label ("");
        private Gtk.TextView view = new Gtk.TextView ();

        public PreviewPage () {
            Object (orientation: Gtk.Orientation.VERTICAL, spacing: 2);
            foreach (var label in new Gtk.Label[] {heading, caption}) {
                label.xalign = 0;
                label.ellipsize = Pango.EllipsizeMode.END;
                pack_start (label, false, false);
            }
            heading.mnemonic_widget = view;
            view.editable = false;
            // Without a cursor the arrow keys scroll. Text can still be selected.
            view.cursor_visible = false;
            view.monospace = true;
            view.wrap_mode = Gtk.WrapMode.WORD_CHAR;
            view.left_margin = view.right_margin = 6;
            var scroll = new Gtk.ScrolledWindow (null, null);
            scroll.shadow_type = Gtk.ShadowType.IN;
            scroll.add (view);
            pack_start (scroll, true, true);
        }
        private void head (int64 saved_at) {
            // An unnamed session with one tab carries that tab's name already.
            string source = tab.session_label == tab.name ? "" : tab.session_label;
            if (saved_at != 0) source += (source == "" ? "" : " · ") + stamp (saved_at);
            heading.set_markup ("<b>%s</b>   %s".printf (Markup.escape_text (tab.name), Markup.escape_text (source)));
            heading.tooltip_text = tab.name + "\n" + source;
        }
        public void clear () {
            tab = null;
            pending = false;
            view.buffer.text = "";
        }
        public void expect (PreviewTab next) {
            // The page can hold the only reference to a tab it reloads.
            tab = next;
            pending = true;
            view.buffer.text = "";
            head (0);
            caption.label = _ ("Loading…");
        }
        public void present (DraftPreview? result, string problem) {
            pending = false;
            var page = result == null ? null : result.page;
            string text = page == null ? "" : page.text;
            // Keep the scroll position when a second check changes nothing.
            if (view.buffer.text != text) view.buffer.text = text;
            caption.label = problem;
            if (result == null) return;
            head (result.saved_at);
            caption.label = result.note;
            if (page == null) return;
            string lines = dngettext (SCHEMA, "%d line", "%d lines", page.total).printf (page.total);
            if (page.text == "" && page.total == 1) lines = _ ("This draft is empty.");
            else if (page.first > 1 || page.last < page.total)
                lines = _ ("Lines %d to %d of %d").printf (page.first, page.last, page.total);
            if (page.skipped) lines = _ ("%s, near the first unsaved change").printf (lines);
            caption.label = result.note == "" ? lines : result.note + " " + lines;
        }
    }

    // Reads the selected drafts on the worker, one at a time. Moving quickly
    // through the list loads only the rows still selected when a read ends.
    internal class PreviewPane : Gtk.Box {
        private Coordinator core;
        private PreviewPage[] pages = {new PreviewPage (), new PreviewPage ()};
        private Gtk.Label hint = new Gtk.Label (_ ("Select a file or draft to see its unsaved text, or two to compare them."));
        private bool loading;
        private bool alive = true;
        private int64 generation;
        // Advances when a draft already shown or being read needs a new check.
        private int round;

        public PreviewPane (Coordinator core) {
            Object (orientation: Gtk.Orientation.HORIZONTAL, spacing: 10, homogeneous: true);
            this.core = core;
            // Hold this height without a page too, so the list above stays put.
            set_size_request (-1, 215);
            margin_top = 6;
            foreach (var page in pages) pack_start (page, true, true);
            hint.wrap = true;
            pack_start (hint, true, true);
            show_all ();
            no_show_all = true;
            select ({}, 0);
            core.settings.changed["exclude"].connect (rules_changed);
            destroy.connect (() => alive = false);
        }
        // Another Xed process can exclude a file while its text is on screen.
        private void rules_changed () {
            if (!alive) return;
            round++;
            foreach (var page in pages) if (page.tab != null) page.expect (page.tab);
            if (!loading) load.begin ();
        }
        public void select (PreviewTab[] tabs, int64 generation) {
            // A catalog can also withdraw a drive, share or remote folder.
            bool changed = this.generation != generation;
            this.generation = generation;
            if (changed) round++;
            int shown = tabs.length > pages.length ? 0 : tabs.length;
            hint.visible = shown == 0;
            for (int i = 0; i < pages.length; i++) {
                pages[i].visible = i < shown;
                if (i >= shown) pages[i].clear ();
                else if (!tabs[i].same (pages[i].tab)) pages[i].expect (tabs[i]);
                else if (changed) pages[i].pending = true;
            }
            if (!loading) load.begin ();
        }
        private PreviewPage? next () {
            foreach (var page in pages) if (page.pending) return page;
            return null;
        }
        private async void load () {
            loading = true;
            PreviewPage? page = null;
            while (alive && (page = next ()) != null) {
                var tab = page.tab;
                int started = round;
                var store = core.store;
                var excluded = core.exclusions ();
                DraftPreview? result = null;
                string problem = "";
                try {
                    yield core.run (() => { result = store.preview (tab.session_id, tab.document_id, excluded); });
                } catch (Error e) { problem = e.message; }
                if (alive && page.tab == tab && started == round) page.present (result, problem);
            }
            loading = false;
        }
    }
}

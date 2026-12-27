// SPDX-FileCopyrightText: 2021-2022 Nicola Tudino
// SPDX-FileCopyrightText: 2026 Peter Bolin
// SPDX-License-Identifier: GPL-3.0-only
// Based on SessionSaver and Restore Tabs. Modified since 2026 in this fork.

namespace SessionSaverPlugin {

    internal string contents (Xed.Document doc) {
        Gtk.TextIter start, end;
        doc.get_bounds (out start, out end);
        return doc.get_text (start, end, true);
    }
    // Xed 3.4.3's finish function takes the document AND the result.
    // The generated static async binding omits the document.
    [CCode (cname = "xed_commands_save_document_async", cheader_filename = "xed/xed-commands.h")]
    private extern void start_save (Xed.Document d, Xed.Window window, Cancellable? cancel,
                                    [CCode (scope = "async")] AsyncReadyCallback callback);
    [CCode (cname = "xed_commands_save_document_finish", cheader_filename = "xed/xed-commands.h")]
    private extern bool finish_save (Xed.Document d, AsyncResult result);

    internal class Tracked : Object {
        public weak SessionSaverWindow owner;
        public weak Xed.Document doc;
        public Json.Object meta;
        public string? original;
        public bool excluded;
        public bool opted_out;
        public bool probing;
        public bool pending_load;
        public bool paused;
        public bool checking;
        private bool passive_check;
        public bool placeholder;
        public bool reattaching;
        private bool stopped_autosave;
        private Gtk.InfoBar? bar;
        private Gtk.InfoBar? size_bar;
        private uint size_timer;
        private int measured_revision = -1;
        private int measured_limit;
        private bool too_large;
        private bool large_source;
        private uint probe_sequence;
        private FileMonitor? monitor;
        private uint retry_id;
        public int revision { get; private set; }
        private bool recovered;
        public bool native_save_failed { get; private set; }
        public bool saved_and_closed { get; private set; }
        private string? cached;
        private int cached_revision = -1;
        private string? saving;
        private int saving_revision;
        private bool detached { get { return flag (meta, "detached"); } }
        private bool protected_source { get { return str (meta, "protected_id") != ""; } }
        private bool appended { get { return flag (meta, "appended_copy"); } }
        public Xed.Tab tab { get { return Xed.Tab.get_from_document (doc); } }
        public Tracked (SessionSaverWindow w, Xed.Document d) {
            owner = w;
            doc = d;
            meta = document ("", doc.get_short_name_for_display ());
            connect_handlers ();
            if (doc.get_location () != null && tab.get_state () == Xed.TabState.STATE_NORMAL)
                establish (doc.get_modified () ? null : bounded_text ());
        }
        public void resume (SessionSaverWindow w) {
            owner = w;
            paused = false;
            revision++;
            cached = null;
            connect_handlers ();
            var file = doc.get_location ();
            if (file != null && (!doc.get_modified () || file.get_uri () != str (meta, "source_uri")))
                establish (doc.get_modified () ? null : bounded_text ());
            else if (detached) indicate (str (meta, "source_status"));
            else if (file != null || opted_out) probe.begin ();
            if (recovered) inhibit_autosave ();
            update_size ();
        }
        private void connect_handlers () {
            doc.loaded.connect (loaded);
            doc.save.connect (before_save);
            doc.saved.connect (saved);
            doc.changed.connect (edited);
            doc.modified_changed.connect (modified);
            tab.notify["autosave"].connect (autosave_changed);
        }
        public void detach_handlers () {
            paused = true;
            if (size_timer != 0) { Source.remove (size_timer); size_timer = 0; }
            if (size_bar != null) { size_bar.destroy (); size_bar = null; }
            stop_watch ();
            remove_bar ();
            if (doc != null) {
                doc.loaded.disconnect (loaded);
                doc.save.disconnect (before_save);
                doc.saved.disconnect (saved);
                doc.changed.disconnect (edited);
                doc.modified_changed.disconnect (modified);
                if (tab != null) tab.notify["autosave"].disconnect (autosave_changed);
                if (stopped_autosave && tab != null) tab.set_auto_save_enabled (true);
            }
            owner = null;
        }
        private void autosave_changed () {
            if (tab != null && (recovered || detached || protected_source)) inhibit_autosave ();
        }
        private void inhibit_autosave () {
            if (tab.get_auto_save_enabled ()) {
                stopped_autosave = true;
                tab.set_auto_save_enabled (false);
            }
        }
        private void modified () { if (owner != null) owner.changed (); }
        private void edited () {
            revision++;
            cached = null;
            placeholder = false;
            modified ();
            if (owner != null && size_timer == 0 &&
                (size_bar != null || doc.get_char_count () > owner.core.store.limit / 4)) {
                size_timer = Timeout.add (150, () => {
                    size_timer = 0;
                    if (owner != null && doc != null && !pending_load) update_size ();
                    return false;
                });
            }
        }
        public string text () {
            if (cached == null || cached_revision != revision) {
                cached = contents (doc);
                cached_revision = revision;
            }
            return cached;
        }
        // GTK offsets count characters. Sum line byte lengths only in the
        // ambiguous range, without allocating a second copy of the buffer.
        private bool large_buffer (int limit) {
            int chars = doc.get_char_count ();
            if (chars <= limit / 4) return false;
            if (chars > limit) return true;
            if (measured_revision != revision || measured_limit != limit) {
                int64 bytes = 0;
                Gtk.TextIter line;
                doc.get_start_iter (out line);
                do { bytes += line.get_bytes_in_line (); }
                while (bytes <= limit && line.forward_line ());
                measured_limit = limit;
                measured_revision = revision;
                too_large = bytes > limit;
            }
            return too_large;
        }
        private string? bounded_text () {
            return owner == null || large_buffer (owner.core.store.limit) ? null : text ();
        }
        public bool over_limit () {
            if (owner == null) return true;
            int limit = owner.core.store.limit;
            return large_source || num (meta, "source_size") > limit ||
                (original != null && original.length > limit) || large_buffer (limit);
        }
        private void update_size () {
            if (!over_limit ()) {
                if (size_bar != null) { size_bar.destroy (); size_bar = null; }
                return;
            }
            if (size_bar != null) return;
            size_bar = new Gtk.InfoBar ();
            size_bar.message_type = Gtk.MessageType.WARNING;
            var label = new Gtk.Label (_ ("Over size limit — edits not recovered"));
            label.tooltip_text = _ ("Save normally or use Save As. Recovery keeps the last eligible checkpoint.");
            size_bar.get_content_area ().add (label);
            tab.pack_start (size_bar, false, false);
            tab.reorder_child (size_bar, 0);
            size_bar.show_all ();
        }
        private void loaded () {
            // A successful Revert or external reload discards the old edits.
            // A recovery load instead continues the series in native_loaded().
            if (pending_load) return;
            establish (bounded_text ());
            meta.set_string_member ("draft_epoch", uuid ());
        }
        private void before_save () { saving = bounded_text (); saving_revision = revision; }
        private void saved () {
            if (detached) doc.set_short_name_for_display (null);
            establish (saving ?? (doc.get_modified () ? null : bounded_text ()));
            meta.set_string_member ("draft_epoch", uuid ());
            if (saving != null && saving_revision != revision) doc.set_modified (true);
            saving = null;
        }
        private void establish (string? loaded, Json.Object? expected = null) {
            var file = doc.get_location ();
            if (file == null || owner == null) return;
            stop_watch ();
            remove_bar ();
            recovered = false;
            large_source = false;
            placeholder = false;
            var previous = expected ?? meta;
            meta = document (file.get_uri (), file.get_basename () ?? doc.get_short_name_for_display ());
            meta.set_string_member ("document_id", str (previous, "document_id"));
            if (previous.has_member ("draft_epoch"))
                meta.set_string_member ("draft_epoch", str (previous, "draft_epoch"));
            if (str (previous, "source_uri") == file.get_uri ())
                SourceMount.copy_identity (previous, meta);
            if (stopped_autosave && !protected_source) {
                stopped_autosave = false;
                tab.set_auto_save_enabled (true);
            }
            var enc = doc.get_file ().get_encoding ();
            meta.set_string_member ("encoding", enc == null ? "UTF-8" : enc.get_charset ());
            meta.set_boolean_member ("implicit_newline", doc.implicit_trailing_newline);
            var nl = doc.get_file ().get_newline_type ();
            meta.set_string_member ("newline", nl == Gtk.SourceNewlineType.CR_LF ? "CRLF" :
                (nl == Gtk.SourceNewlineType.CR ? "CR" : "LF"));
            original = loaded;
            probe.begin ();
            owner.changed ();
        }
        public async void probe () {
            if (owner == null) return;
            uint sequence = ++probe_sequence;
            var initial = meta;
            var info = duplicate (meta);
            var store = owner.core.store;
            var filters = owner.core.exclusions ();
            int limit = owner.core.store.limit;
            if (!detached && original == null && doc.get_location () != null && !doc.get_modified ())
                original = bounded_text ();
            var loaded = original;
            probing = true;
            Disk disk = null;
            try {
                yield owner.core.run (() => { disk = new Disk (info, filters, store.mounts (), limit); });
                if (sequence != probe_sequence || meta != initial || owner == null || doc == null) return;
                excluded = !disk.allowed;
                large_source = disk.status == "over size limit" && !((disk.mount.remote || disk.mount.network) && detached);
                if (!detached && str (meta, "source_uri") != "" && !meta.has_member ("source_sha256") &&
                    disk.mount.available) disk.establish (meta, loaded);
                if (disk.mount.available && disk.mount.protected_id != "") {
                    disk.mount.remember (meta);
                    inhibit_autosave ();
                }
                if (disk.allowed && (disk.mount.blocked || ((disk.mount.remote || disk.mount.network) &&
                    disk.status != "available" && !large_source)) && !detached) mount_lost (initial, disk.mount.unavailable_status);
                else if (excluded || opted_out) show_bar (_ ("Excluded from recovery"), false);
                else if (detached && protected_source) indicate (str (meta, "source_status"));
                else if (!detached) {
                    remove_bar ();
                    if (!large_source && loaded != null && disk.text != loaded && doc.get_modified ()) retry.begin ();
                }
                update_size ();
                owner.changed ();
            } catch (Error e) { if (sequence == probe_sequence) excluded = true; }
            finally { if (sequence == probe_sequence && meta == initial) probing = false; }
        }
        public bool has_draft () {
            if (placeholder) return false;
            // A live detached buffer can still hold its unmodified base.
            // Keep recovered drafts even if GTK resets the modified flag.
            if (detached && recovered) return true;
            return doc.get_modified () && (original == null || over_limit () || original != text ());
        }
        public void capture (Snapshot snap) {
            var d = duplicate (meta);
            bool dirty = has_draft ();
            d.set_boolean_member ("modified", dirty);
            if (!detached) d.remove_member ("detached");
            if (str (d, "origin") == "untitled") d.set_string_member ("display_name", doc.get_short_name_for_display ());
            capture_position (d);
            foreach (var k in new string[] {"base_object","base_sha256","draft_object","draft_sha256"})
                d.remove_member (k);
            // A clean protected tab needs its loaded text while the disk is
            // away. Keep it as a base only, so it never counts as a draft.
            snap.add (d, (dirty || protected_source) ? original : null, dirty ? text () : null);
            if (owner.window.get_active_document () == doc)
                snap.record.set_string_member ("active_document_id", str (d, "document_id"));
        }
        private int mark_offset (Gtk.TextMark mark, Gtk.TextBuffer? replacement) {
            Gtk.TextIter pos;
            doc.get_iter_at_mark (out pos, mark);
            if (replacement == null) return pos.get_offset ();

            // Revert may shorten a line or remove it entirely. Keep the
            // character column on the same line, stopping before its delimiter.
            int line = pos.get_line ();
            if (line >= replacement.get_line_count ()) return replacement.get_char_count ();
            Gtk.TextIter end;
            replacement.get_iter_at_line (out end, line);
            int start = end.get_offset ();
            if (!end.ends_line ()) end.forward_to_line_end ();
            return start + int.min (pos.get_line_offset (), end.get_line_offset ());
        }
        public void capture_position (Json.Object d, Gtk.TextBuffer? replacement = null) {
            d.set_int_member ("cursor_offset", mark_offset (doc.get_insert (), replacement));
            d.set_int_member ("selection_bound", mark_offset (doc.get_selection_bound (), replacement));
        }
        private Gtk.TextIter restored_mark (int offset) {
            // Stored offsets can now fall inside a CRLF pair or a grapheme
            // if the file changed between a checkpoint and a native load.
            Gtk.TextIter pos;
            doc.get_iter_at_offset (out pos, offset);
            if (!pos.is_cursor_position ()) pos.backward_cursor_position ();
            return pos;
        }
        public void position (Json.Object d) {
            if (owner == null || !owner.core.settings.get_boolean ("positions")) return;
            var cursor = restored_mark ((int) num (d, "cursor_offset"));
            var bound = restored_mark ((int) num (d, "selection_bound"));
            doc.select_range (cursor, bound);
            tab.get_view ().scroll_to_mark (doc.get_insert (), 0, false, 0, 0);
        }
        public void apply (Json.Object d, string? draft, string? base_text, string state) {
            // Supersede any probe started for the native load. Its result
            // belongs to the previous metadata and will be ignored.
            probing = false;
            meta = duplicate (d);
            large_source = state == "over size limit" && str (d, "origin") != "remote" &&
                !str (d, "protected_id").has_prefix (NetworkShare.PREFIX);
            recovered = draft != null;
            if (recovered) inhibit_autosave ();
            pending_load = false;
            excluded = false;
            original = base_text;
            string? restored = draft ?? (protected_source ? base_text : null);
            if (restored != null) {
                doc.begin_not_undoable_action ();
                doc.set_text (restored);
                doc.end_not_undoable_action ();
                doc.set_modified (draft != null);
            }
            if (state != "none") {
                placeholder = restored == null;
                if (placeholder) {
                    doc.set_modified (false);
                    tab.get_view ().editable = false;
                    excluded = flag (d, "reference_only");
                }
                indicate (state);
            } else {
                meta.set_boolean_member ("detached", false);
                meta.set_string_member ("source_status", state);
                meta.remove_member ("source_missing_since");
            }
            position (d);
            update_size ();
            owner.changed ();
        }
        public void native_loaded (Json.Object d, string? draft, string? base_text) {
            pending_load = false;
            string? loaded = bounded_text ();
            establish (loaded, d);
            if (flag (d, "modified") && (draft == null || draft == loaded))
                meta.set_string_member ("draft_epoch", uuid ());
            if (draft != null && draft != loaded) {
                if (loaded != null && loaded == base_text) {
                    recovered = true;
                    inhibit_autosave ();
                    doc.set_text (draft);
                    doc.set_modified (true);
                } else {
                    // A second writer won the race between inspection and Xed's load.
                    apply (d, draft, base_text, "conflict");
                }
            }
            position (d);
        }
        public void stop_watch () {
            if (retry_id != 0) { Source.remove (retry_id); retry_id = 0; }
            if (monitor != null) { monitor.cancel (); monitor = null; }
        }
        private void watch () {
            if (monitor != null || owner == null || !str (meta, "source_uri").has_prefix ("file:///") ||
                str (meta, "protected_id").has_prefix (NetworkShare.PREFIX)) return;
            var f = File.new_for_uri (str (meta, "source_uri"));
            try {
                var parent = f.get_parent ();
                if (parent == null) return;
                monitor = parent.monitor_directory (FileMonitorFlags.WATCH_MOVES);
                monitor.changed.connect ((file, other, event) => {
                    if (!file.equal (f) && (other == null || !other.equal (f))) return;
                    if (retry_id != 0) Source.remove (retry_id);
                    retry_id = Timeout.add (250, () => { retry_id = 0; retry.begin (); return false; });
                });
            } catch (Error e) { /* Focus and save still recheck the source. */ }
        }
        private void remove_bar () {
            if (bar != null) { bar.destroy (); bar = null; }
        }
        private void show_bar (string message, bool actions) {
            remove_bar ();
            bar = new Gtk.InfoBar ();
            bar.message_type = Gtk.MessageType.WARNING;
            var label = new Gtk.Label (message);
            label.ellipsize = Pango.EllipsizeMode.MIDDLE;
            label.tooltip_text = message;
            var box = (Gtk.Box) bar.get_content_area ();
            box.pack_start (new Gtk.Image.from_icon_name ("dialog-warning", Gtk.IconSize.BUTTON), false, false);
            box.pack_start (label, true, true);
            if (actions) {
                var layout = box.get_parent () as Gtk.Box;
                if (layout != null) layout.orientation = Gtk.Orientation.VERTICAL;
                label.xalign = 0;
                string status = str (meta, "source_status");
                bar.add_button (appended ? _ ("_Review…") : status == "conflict" ? _ ("_Resolve…") :
                    (status == AddressChange.STATUS ? _ ("_Reconnect…") : status == "available" ? _ ("_Reattach…") : _ ("_Retry")), 1);
                if (!appended) bar.add_button (_ ("Locate Original…"), 2);
                bar.add_button (_ ("Save As…"), 3).sensitive = !placeholder;
                bar.add_button (_ ("Details"), 4);
                bar.response.connect ((id) => {
                    if (owner == null) return;
                    owner.window.set_active_tab (tab);
                    if (id == 1) retry.begin (appended, true);
                    if (id == 2) locate ();
                    if (id == 3 && !placeholder) owner.action ("FileSaveAs").activate ();
                    if (id == 4) notice (owner.window, message + _ ("\nOriginal location retained.\n") +
                        (original == null ? _ ("No base snapshot.") : _ ("The editing base is preserved.")));
                });
            }
            tab.pack_start (bar, false, false);
            tab.reorder_child (bar, 0);
            bar.show_all ();
        }
        internal void indicate (string status) {
            if (status == "unavailable" || status == "unreadable")
                owner.core.forget_remote (str (meta, "protected_id"));
            string label = source_label (status);
            if (appended)
                label = _ ("Appended copy") + (status == "available" ? "" : " · " + label);
            inhibit_autosave ();
            // Even Xed paths outside FileSave (such as the native Ctrl+W
            // confirmation) must not retain a writable conflicting location.
            if (doc.get_location () != null) doc.get_file ().set_location (null);
            meta.set_boolean_member ("detached", true);
            meta.set_string_member ("source_status", status);
            if (status == "missing" && !meta.has_member ("source_missing_since"))
                meta.set_string_member ("source_missing_since", new DateTime.now_utc ().format_iso8601 ());
            doc.set_short_name_for_display (str (meta, "display_name") + " [" + label + "]");
            show_bar (label + "\n" + File.new_for_uri (str (meta, "source_uri")).get_parse_name (), true);
            watch ();
            owner.changed ();
        }
        private void locate () {
            var chooser = new Gtk.FileChooserNative (_ ("Locate Original"), owner.window, Gtk.FileChooserAction.OPEN, _ ("Locate"), _ ("Cancel"));
            if (chooser.run () == Gtk.ResponseType.ACCEPT) retry.begin (false, true, chooser.get_uri ());
            chooser.destroy ();
        }
        public bool needs_mount_check () {
            if (owner == null || checking || probing || pending_load || reattaching || opted_out) return false;
            if (detached) {
                if (str (meta, "source_uri").has_prefix ("file:///")) retry.begin ();
                return false;
            }
            if (excluded) return false;
            return str (meta, "source_mount") != "";
        }
        public void mount_lost (Json.Object expected, string reason) {
            if (owner == null || doc == null || meta != expected || detached || pending_load) return;
            // A loaded document still has its text. Only apply() creates
            // read-only placeholders for entries restored without a buffer.
            if (!doc.get_modified () && original == null) original = bounded_text ();
            indicate (reason);
        }
        private async void save_native (bool wait, bool pinned = false) {
            if (!wait && !pinned) {
                Xed.commands_save_document (owner.window, doc);
                return;
            }
            var source = doc;
            if (wait) owner.window.set_active_tab (tab);
            start_save (source, owner.window, null, (obj, result) => {
                native_save_failed = !finish_save (source, result);
                save_native.callback ();
            });
            yield;
        }
        public async void retry (bool save = false, bool prompt = false, string? locate_uri = null,
                                 bool wait = false) {
            // An in-flight focus/monitor check must not swallow Ctrl+S.
            // Recheck against the live text after that worker has returned.
            while (owner != null && passive_check && (save || prompt)) {
                Timeout.add (25, retry.callback);
                yield;
            }
            if (owner == null || checking || reattaching) return;
            var store = owner.core.store;
            if (wait) native_save_failed = false;
            if (placeholder && flag (meta, "reference_only")) {
                yield retry_reference (locate_uri, prompt || save);
                return;
            }
            if (placeholder && (excluded || opted_out)) return;
            if (str (meta, "source_uri") == "" || excluded || opted_out || over_limit ()) {
                if (save) {
                    // Exclusion stops recovery. It does not make a missing
                    // mount safe to write to via Xed's native save action.
                    var source = duplicate (meta);
                    var uri = str (source, "source_uri");
                    if (MountGrant.managed (str (source, "protected_id"))) {
                        notice (owner.window, _ ("Recovery for this mount is inactive for this tab. Use Save As to keep a separate copy."));
                        return;
                    }
                    if (protected_source && !uri.has_prefix ("file:///")) {
                        var root = owner.core.catalog.root;
                        bool cleared = !root.has_member ("remote_folders") ||
                            !Remote.authorized (source, root.get_object_member ("remote_folders"));
                        notice (owner.window, cleared ?
                            _ ("The original Remote Folders selection is no longer active. Use Save As to keep your edits separately before closing this tab. Reopen the original file to save normally.") :
                            _ ("Remote recovery is unavailable for this tab. Use Save As to keep a separate copy."));
                        return;
                    }
                    if (uri.has_prefix ("file:///")) {
                        bool blocked = true;
                        try {
                            bool verify = !excluded && !opted_out && str (source, "source_sha256") != "";
                            yield owner.core.run (() => {
                                var mount = store.mounts ().inspect (uri, {}, source);
                                blocked = mount.blocked || (verify && (!mount.available || !Disk.matches_source (source)));
                            });
                        } catch (Error e) { /* Keep the tab open. */ }
                        if (owner == null || doc == null || str (meta, "source_uri") != uri) return;
                        if (blocked) {
                            notice (owner.window, _ ("Source unavailable or changed. Check the original or use Save As."));
                            return;
                        }
                    }
                    yield save_native (wait);
                }
                return;
            }
            checking = true;
            passive_check = !prompt && !save;
            var initial = meta;
            var d = duplicate (meta);
            Json.Object? previous_location = null;
            if (locate_uri != null && locate_uri != str (d, "source_uri")) {
                previous_location = duplicate (d);
                d.set_string_member ("source_uri", locate_uri);
                // A user-selected replacement gets a new mount identity only
                // after comparison and confirmation. Leave the live record intact.
                SourceMount.copy_identity (null, d);
            }
            var filters = owner.core.exclusions ();
            int limit = store.limit;
            var before = revision;
            string? draft = placeholder || (detached && !save && !has_draft ()) ? null : text ();
            Disk disk = null;
            try {
                yield owner.core.run (() => {
                    var mounts = store.mounts ();
                    if (previous_location != null && mounts.save_as_blocked (locate_uri, previous_location))
                        throw new IOError.FAILED (_ ("Cannot use that location. Check the original mount or choose another file."));
                    disk = new Disk (d, filters, mounts, limit);
                });
                if (owner == null || doc == null || initial != meta || before != revision) return;
                var offer = disk.mount.address_change;
                if (offer != null && previous_location == null && (prompt || save)) {
                    // Revoke the native destination before opening a nested
                    // dialog. Cancel must leave this working copy detached.
                    indicate (AddressChange.STATUS);
                    // Translators: share, mount point, previous address, new address.
                    string message = _ ("The server address changed for %s\nMounted at %s\n\nPrevious address  %s\nNew address  %s\n\nReconnect this share for all windows? Only continue if you trust the new address. Xed will check the file again before reattaching your draft.").printf (
                        NetworkShare.describe (offer.grant), offer.root, offer.previous, offer.current);
                    if (ask (owner.window, message, {_ ("Reconnect"), _ ("Cancel")}) != 0) return;
                    if (owner == null || doc == null || initial != meta || before != revision ||
                        store != owner.core.store || owner.core.moving) return;
                    var core = owner.core;
                    Catalog updated = null;
                    filters = core.exclusions ();
                    yield core.run (() => {
                        updated = store.reconnect_share (offer);
                        disk = new Disk (d, filters, store.mounts (), store.limit);
                    });
                    if (store == core.store) core.publish (updated);
                    if (owner == null || doc == null || initial != meta || before != revision ||
                        store != core.store || core.moving) return;
                    if (!has_draft ()) draft = null;
                }
                if (locate_uri != null) disk.mount.remember (d);
                string state = disk.compare (d, original, draft);
                if (!detached && locate_uri == null && (state == "modified" || state == "clean") &&
                    disk.mount.available) {
                    if (save && disk.mount.remote) {
                        if (state == "modified") {
                            yield write_checked (d, disk, draft, false);
                        } else if (state == "clean" && doc.get_modified ()) {
                            remote_saved (disk, draft);
                        }
                    } else if (save && protected_source) {
                        // Native Save updates GtkSourceFile's modification
                        // time, undo save point and Xed’s backup policy.
                        int fd = -1;
                        try {
                            yield owner.core.run (() => {
                                if (MountGrant.managed (str (d, "protected_id"))) store.read ();
                                fd = disk.pin_for_save (d, filters, store.mounts ());
                            });
                            if (owner == null || doc == null || initial != meta || before != revision ||
                                detached || doc.get_location () == null ||
                                doc.get_location ().get_uri () != str (d, "source_uri")) return;
                            yield save_native (wait, true);
                        } finally { if (fd >= 0) Posix.close (fd); }
                    } else if (save) yield save_native (wait);
                    return;
                }
                string previous = str (meta, "source_status");
                string status = state == "conflict" ? "conflict" : disk.status;
                if (locate_uri == null && (status != previous || !detached)) indicate (status);
                if (!prompt && !save) {
                    if (!appended && detached && (state == "clean" || (state == "available" && draft == null)))
                        owner.reattach (this, d, null, disk.text);
                    return;
                }
                var parent = owner.window;
                string path = File.new_for_uri (str (d, "source_uri")).get_parse_name ();
                if (disk.status != "available") {
                    if (!save && !prompt) return;
                    if (save && disk.can_recreate && draft != null) {
                        int answer = ask (parent, _ ("The original is missing.\n%s").printf (path),
                            {_ ("Recreate Original…"), _ ("Save As…"), _ ("Cancel")});
                        if (answer == 0 && confirm (parent, _ ("Create a new file at %s?").printf (path) +
                            (appended ? _ ("\nThe appended copy will close after saving.") : ""))) {
                            if (owner == null || before != revision || meta != initial) return;
                            yield write_checked (d, disk, draft, true);
                        } else if (answer == 1) {
                            if (wait && doc.get_location () == null) yield save_native (true);
                            else owner.action ("FileSaveAs").activate ();
                        }
                    } else if (draft != null && ask (parent, source_label (disk.status) + "\n" + path,
                        {_ ("Save As…"), _ ("Cancel")}) == 0) {
                        if (wait && doc.get_location () == null) yield save_native (true);
                        else owner.action ("FileSaveAs").activate ();
                    }
                    return;
                }
                if (appended && draft != null) {
                    string warning = state == "conflict" ?
                        _ ("The original changed independently. Replacing it will lose those changes.") :
                        _ ("Replacing the original can affect another open tab.");
                    int answer = ask (parent, _ ("Appended copy\n%s").printf (path) + "\n" + warning,
                        {_ ("Save As…"), _ ("Replace Original…"), _ ("Prepare Merge…"), _ ("Cancel")});
                    if (owner == null || before != revision || meta != initial) return;
                    if (answer == 0) {
                        owner.window.set_active_tab (tab);
                        if (wait) yield save_native (true);
                        else owner.action ("FileSaveAs").activate ();
                    } else if (answer == 1 && confirm (parent,
                        _ ("Replace the original and close the appended copy after saving?\n%s").printf (path))) {
                        if (owner == null || before != revision || meta != initial) return;
                        yield write_checked (d, disk, draft, false);
                    } else if (answer == 2) yield prepare_merge (d, disk, draft);
                } else if (state == "conflict" && draft != null) {
                    int answer = ask (parent, _ ("%s has changed since editing began.\nReplacing it may lose independent changes.").printf (path) + (original == null ? _ ("\nThe editing base is unavailable.") : ""),
                        {_ ("Use Disk Version"), _ ("Recover My Changes"), _ ("Prepare Merge…"), _ ("Decide Later")});
                    if (answer == 0 && confirm (parent, _ ("Discard this working draft and load the disk version?")))
                        owner.reattach (this, d, null, disk.text);
                    else if (answer == 1) {
                        owner.window.set_active_tab (tab);
                        if (save && confirm (parent, _ ("Replace the independently changed file with your draft?\n%s").printf (path)))
                            yield write_checked (d, disk, draft, false);
                    } else if (answer == 2) yield prepare_merge (d, disk, draft);
                } else if ((locate_uri == null && state != "modified") ||
                    confirm (parent, (disk.identity_changed ? _ ("File identity has changed.\n") : "") +
                    (state == "modified" ? _ ("Reattach %s with unsaved changes?") : _ ("Reattach %s as a clean file?")).printf (path)))
                    owner.reattach (this, d, state == "modified" ? draft : null, disk.text);
            } catch (Error e) { if (owner != null && (prompt || save)) notice (owner.window, e.message); }
            finally { passive_check = false; checking = false; }
        }
        private async void prepare_merge (Json.Object d, Disk disk, string draft) throws Error {
            var core = owner.core;
            var store = core.store;
            var loaded = original;
            MergeExport files = null;
            yield core.run (() => {
                files = new MergeExport (store, Environment.get_variable ("XDG_RUNTIME_DIR"),
                                         Environment.get_user_cache_dir ());
            });
            if (owner == null || core.store != store || core.moving) return;
            if (files.decrypted && !confirm (owner.window,
                _ ("Export readable copies here?\n%s\n\nThis location may be unencrypted. Anyone with access to your account can read the files.").printf (files.folder))) return;
            if (owner == null || core.store != store || core.moving) return;
            yield core.run (() => {
                if (store != core.store) throw new IOError.BUSY (_ ("Recovery storage changed. Try again."));
                files.save (d, loaded, draft, disk.text);
            });
            string message = _ ("When you finish merging, you can remove the unchanged copies.");
            try { AppInfo.launch_default_for_uri (File.new_for_path (files.folder).get_uri (), null); }
            catch (Error e) {
                if (!files.decrypted) throw e;
                message = _ ("Could not open the file manager. %s").printf (e.message);
            }
            if (files.decrypted && owner != null && ask (owner.window,
                message + "\n" + files.folder, {_ ("Remove Unchanged Copies"), _ ("Keep Files")}) == 0)
                yield core.run (() => files.cleanup ());
        }
        private async void retry_reference (string? location, bool prompt) {
            checking = true;
            var initial = meta;
            string uri = location ?? str (initial, "source_uri");
            var store = owner.core.store;
            var filters = owner.core.exclusions ();
            string state = "unavailable";
            try {
                yield owner.core.run (() => { state = reference_status (uri, filters, store.mounts ()); });
                if (owner == null || initial != meta) return;
                if (state == "available") {
                    var d = duplicate (meta);
                    d.set_string_member ("source_uri", uri);
                    owner.reattach (this, d, null, null);
                } else if (prompt) notice (owner.window, _ ("Cannot open the reference. Check the location and exclusions."));
            } catch (Error e) { if (owner != null && prompt) notice (owner.window, e.message); }
            finally { checking = false; }
        }
        // A checked GIO save bypasses Xed’s saved signal. Keep the existing
        // tab and its undo history, including during Save Files and Session.
        private void remote_saved (Disk verified, string draft) {
            original = draft;
            verified.establish (meta, draft);
            meta.set_string_member ("draft_epoch", uuid ());
            doc.set_modified (false);
            owner.changed ();
        }

        private async void write_checked (Json.Object d, Disk seen, string draft, bool create) throws Error {
            var store = owner.core.store;
            var filters = owner.core.exclusions ();
            var before = revision;
            var initial = meta;
            bool backup = new Settings ("org.x.editor.preferences.editor").get_boolean ("create-backup-copy");
            var core = owner.core;
            RemoteConsent? consent = null;
            if (seen.mount.remote) {
                consent = core.remote_consent (seen.mount.remote_consent_id);
                string scope = Remote.recursive (seen.mount.remote_consent_id) ?
                    _ ("Allow saves in this folder and all subfolders?") : _ ("Allow saves directly in this folder?");
                if (!consent.confirmed && !confirm (owner.window,
                    _ ("Check the connected account and location before saving.\n%s").printf (str (d, "source_uri")) + "\n\n" + scope + "\n" +
                    seen.mount.remote_tree + _ ("\nThis lasts until you reconnect or restart Xed."))) return;
                if (owner == null || doc == null || before != revision || meta != initial ||
                    core.store != store || owner.core != core) return;
            }
            Disk? verified = null;
            Work write = () => {
                string output = draft.replace ("\r\n", "\n").replace ("\r", "\n");
                if (flag (d, "implicit_newline")) output += "\n";
                if (str (d, "newline") == "CRLF") output = output.replace ("\n", "\r\n");
                if (str (d, "newline") == "CR") output = output.replace ("\n", "\r");
                if (flag (d, "bom") && !flag (d, "bom_in_buffer")) output = "\ufeff" + output;
                string charset = str (d, "encoding");
                size_t len;
                string converted = convert (output, -1, charset == "" ? "UTF-8" : charset, "UTF-8", null, out len);
                unowned uint8[] bytes = (uint8[]) converted;
                bytes.length = (int) len;
                // Recheck consent after a confirmation dialog.
                if (seen.mount.remote || MountGrant.managed (seen.mount.protected_id)) store.read ();
                seen.write_original (d, filters, bytes, create, store.mounts (), backup, consent?.guard);
                if (seen.mount.remote) {
                    verified = new Disk (d, filters, store.mounts (), store.limit);
                    if (consent.guard.is_cancelled () ||
                        verified.raw_hash != Checksum.compute_for_data (ChecksumType.SHA256, bytes))
                        throw new IOError.FAILED (_ ("Could not confirm the saved remote contents. Check the file and retry."));
                }
            };
            try {
                yield core.run (() => write ());
            } catch (IOError.CANT_CREATE_BACKUP e) {
                if (!seen.mount.remote || !backup) throw e;
                if (owner == null || before != revision || initial != meta || core.store != store ||
                    !confirm (owner.window, _ ("The remote service cannot create a backup. Save once without a backup?\n%s").printf (str (d, "source_uri")))) return;
                if (owner == null || before != revision || initial != meta || core.store != store) return;
                backup = false;
                yield core.run (() => write ());
            }
            if (consent != null) consent.confirmed = true;
            if (owner == null || before != revision || initial != meta) return;
            if (appended) {
                owner.window.close_tab (tab);
                // Only a checked write followed by our own tab removal
                // counts as success for a waiting named save.
                saved_and_closed = owner == null;
            } else if (verified != null && !detached && doc.get_location ()?.get_uri () == str (d, "source_uri"))
                remote_saved (verified, draft);
            else owner.reattach (this, d, null, draft);
        }
    }
}

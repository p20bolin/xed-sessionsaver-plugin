// SPDX-License-Identifier: GPL-3.0-only
// Based on SessionSaver and Restore Tabs, copyright 2021 Nicola Tudino.

namespace SessionSaverPlugin {

    [CCode (cname="G_MODULE_EXPORT peas_register_types")]
    [ModuleInit]
    public void peas_register_types (TypeModule module) {
        var engine = (Peas.ObjectModule) module;
        engine.register_extension_type (typeof (Xed.AppActivatable), typeof (SessionSaverApp));
        engine.register_extension_type (typeof (Xed.WindowActivatable), typeof (SessionSaverWindow));
        engine.register_extension_type (typeof (PeasGtk.Configurable), typeof (ConfigSessionSaver));
    }

    public class SessionSaverApp : Peas.ExtensionBase, Xed.AppActivatable {
        public Xed.App app { owned get; construct; }
        internal static Coordinator core;
        private ulong chooser_hook;
        public void activate () {
            if (core == null) core = new Coordinator (app);
            chooser_hook = Signal.add_emission_hook (Signal.lookup ("parent-set", typeof (Gtk.Widget)), 0,
                                                      guard_save_dialog);
        }
        public void deactivate () {
            if (chooser_hook != 0)
                Signal.remove_emission_hook (Signal.lookup ("parent-set", typeof (Gtk.Widget)), chooser_hook);
            chooser_hook = 0;
            core = null;
        }
    }

    internal class Hook : Object {
        public Gtk.Action action;
        public ulong native_id;
        public ulong ours;
        public Hook (Gtk.Action a, Xed.Window w) {
            action = a;
            native_id = SignalHandler.find (a, SignalMatchType.ID | SignalMatchType.DATA,
                Signal.lookup ("activate", typeof (Gtk.Action)), 0, null, null, w);
            if (native_id != 0) SignalHandler.block (action, native_id);
        }
        public void disconnect_hook () {
            if (ours != 0 && SignalHandler.is_connected (action, ours)) action.disconnect (ours);
            if (native_id != 0 && SignalHandler.is_connected (action, native_id))
                SignalHandler.unblock (action, native_id);
        }
    }

    // Kept on a live Xed window while the extension is disabled. A window
    // that closes while paused releases the same lease on finalization.
    internal class Parked : Object {
        public string wid;
        public string id;
        public string opened;
        public string current;
        public int64 generation;
        public Lease? lease;
    }

    public class SessionSaverWindow : Peas.ExtensionBase, Xed.WindowActivatable {
        public Xed.Window window { owned get; construct; }
        internal Coordinator core;
        internal string wid = uuid ();
        internal Lease? lease;
        internal string auto_id = uuid ();
        internal string opened = "";
        internal string current_session_id = "";
        private Cancellable? publishing_layout;
        private bool reviewing_layout;
        internal bool alive;
        private int64 generation;
        private int64 revision;
        private bool restoring;
        private bool writing;
        private bool named_pending;
        private bool closing;
        private bool closing_native;
        private bool startup;
        private bool suspended;
        private bool ready;
        private ulong init_handler;
        private bool alerted;
        private uint idle_timer;
        private uint max_timer;
        private uint merge;
        private uint removed_timer;
        private Gtk.ActionGroup menu;
        private Gee.ArrayList<Hook> hooks = new Gee.ArrayList<Hook> ();
        private Settings plugins;
        private Settings prefs;
        private uint loads;
        private UnixMountMonitor mount_monitor;
        private string? custom_title;

        internal Gtk.Action? action (string id) {
            foreach (var g in window.get_ui_manager ().get_action_groups ()) {
                var a = g.get_action (id);
                if (a != null) return a;
            }
            return null;
        }
        private Hook? intercept (string id) {
            var a = action (id);
            if (a == null) return null;
            var h = new Hook (a, window);
            if (h.native_id == 0) return null;
            hooks.add (h);
            return h;
        }
        private void add_menu (string id, string label, string? accel, owned ActionFunc clicked) {
            var a = new Gtk.Action (id, label, null, null);
            a.activate.connect (() => clicked ());
            menu.add_action_with_accel (a, accel);
            window.get_ui_manager ().add_ui (merge, "/MenuBar/ToolsMenu/ToolsOps_3",
                id, id, Gtk.UIManagerItemType.MENUITEM, false);
        }
        private delegate void ActionFunc ();
        public void activate () {
            if (SessionSaverApp.core == null) SessionSaverApp.core = new Coordinator ((Xed.App) window.application);
            core = SessionSaverApp.core;
            prefs = core.settings;
            plugins = new Settings ("org.x.editor.plugins");
            alive = true;
            var parked = window.steal_data<Parked> ("recovery-paused");
            if (parked != null) {
                wid = parked.wid;
                auto_id = parked.id;
                opened = parked.opened;
                current_session_id = parked.current;
                generation = parked.generation;
                lease = parked.lease;
            }
            startup = core.first && parked == null;
            core.first = false;
            window.set_data<SessionSaverWindow> ("sessionsaver-owner", this);
            var ui = window.get_ui_manager ();
            menu = new Gtk.ActionGroup ("SessionSaver");
            merge = ui.new_merge_id ();
            ui.insert_action_group (menu, -1);
            add_menu ("SaveSession", "Save Session As…", "<Control><Alt>s", () => save_named.begin (false));
            add_menu ("UpdateSession", "Update Named Session…", null, () => save_named.begin (true));
            add_menu ("ManageSessions", "Manage Sessions…", "<Control><Alt>m", () => manage_sessions (this));
            add_menu ("RecoveryPreferences", "Recovery Preferences…", null, () => preferences (this));
            add_menu ("ExcludeRecoveryTab", "Toggle Recovery for This Tab", null, toggle);
            var quit = intercept ("FileQuit");
            if (quit != null) quit.ours = quit.action.activate.connect (quit_requested);
            var save = intercept ("FileSave");
            if (save != null) save.ours = save.action.activate.connect (save_requested);
            var all = intercept ("FileSaveAll");
            if (all != null) all.ours = all.action.activate.connect (save_all);
            window.event.connect (on_event);
            window.tab_added.connect (added);
            window.tab_removed.connect (removed);
            window.tabs_reordered.connect (changed);
            window.focus_in_event.connect (focus);
            mount_monitor = UnixMountMonitor.get ();
            mount_monitor.mounts_changed.connect (check_mounts);
            mount_monitor.mountpoints_changed.connect (check_mounts);
            prefs.changed.connect (preference_changed);
            plugins.changed.connect (plugin_changed);
            foreach (var d in window.get_documents ()) added (Xed.Tab.get_from_document (d));
            plugin_changed ("active-plugins");
            if (core.ready) initialize ();
            else init_handler = core.initialized.connect (initialize);
        }
        private void plugin_changed (string key) {
            suspended = "restore-tabs" in plugins.get_strv ("active-plugins");
            if (suspended) {
                startup = false;
                Idle.add (() => {
                    if (alive) notice (window, "Recovery paused. Disable Restore Tabs before using SessionSaver & Recovery.");
                    return false;
                });
            } else changed ();
        }
        private void preference_changed (string key) {
            if (key == "automatic" || key == "exclude" || key == "directory")
                publishing_layout?.cancel ();
            core.store.retention = prefs.get_int ("retain");
            if (key == "exclude" || key == "directory") {
                foreach (var d in window.get_documents ()) tracked (d).probe.begin ();
            }
            if (key == "automatic" || key == "idle-seconds" || key == "max-seconds") {
                cancel_timers ();
                changed ();
            }
        }
        private void initialize () {
            Idle.add (() => {
                if (!alive) return false;
                ready = true;
                if (core.incompatible && core.store.version == 2) {
                    if (ask (window, core.problem, {"Choose Another Folder…", "Cancel"}) == 0)
                        preferences (this);
                    return false;
                }
                if (core.problem != null) notice (window, "Recovery failed. " + core.problem);
                else if (core.catalog.fallback) notice (window, "Damaged catalog. Using the previous generation.");
                if (startup && automatic () && prefs.get_boolean ("resume") && untouched ())
                    open_session.begin (null, false);
                else changed ();
                return false;
            });
        }
        private bool untouched () {
            var all = window.get_documents ();
            return all.length () == 1 && all.data.is_untouched () &&
                Xed.Tab.get_from_document (all.data).get_state () == Xed.TabState.STATE_NORMAL;
        }
        private bool automatic () {
            return alive && ready && !suspended && !core.incompatible && prefs.get_boolean ("automatic");
        }
        private bool focus (Gdk.EventFocus e) {
            check_mounts ();
            return false;
        }
        private void check_mounts () {
            if (alive && !restoring && !closing) verify_mounts.begin ();
        }
        // Share one table and device lookup per volume across the window.
        // The worker only sees copies. A Save As can supersede any result.
        private async void verify_mounts () {
            var tabs = new Gee.ArrayList<Tracked> ();
            var records = new Gee.ArrayList<Json.Object> ();
            var checks = new Gee.ArrayList<Json.Object> ();
            foreach (var d in window.get_documents ()) {
                var t = tracked (d);
                if (!t.needs_mount_check ()) continue;
                tabs.add (t);
                records.add (t.meta);
                checks.add (duplicate (t.meta));
            }
            if (checks.is_empty) return;
            var blocked = new Gee.ArrayList<int> ();
            try {
                yield core.run (() => {
                    var mounts = new Mounts ();
                    for (int i = 0; i < checks.size; i++) {
                        var d = checks[i];
                        if (mounts.inspect (str (d, "source_uri"), {}, d).blocked) blocked.add (i);
                    }
                });
                if (alive && !closing)
                    foreach (int i in blocked)
                        if (tabs[i].owner == this) tabs[i].mount_lost (records[i]);
            } catch (Error e) { /* Save always repeats the check. */ }
        }
        internal Tracked tracked (Xed.Document doc) {
            var t = doc.get_data<Tracked> ("recovery-document");
            if (t == null) {
                t = new Tracked (this, doc);
                doc.set_data<Tracked> ("recovery-document", t);
            }
            if (t.paused) t.resume (this);
            t.owner = this;
            return t;
        }
        private void added (Xed.Tab tab) { tracked (tab.get_document ()); changed (); }
        private void removed (Xed.Tab tab) {
            var t = tab.get_document ().get_data<Tracked> ("recovery-document");
            if (t != null && t.owner == this) {
                t.stop_watch ();
                t.owner = null;
            }
            changed ();
            if (!closing && removed_timer == 0) removed_timer = Idle.add (() => {
                removed_timer = 0;
                if (automatic () && !closing && !restoring) checkpoint.begin ();
                return false;
            });
        }
        private void toggle () {
            if (window.get_active_document () == null) return;
            var t = tracked (window.get_active_document ());
            t.opted_out = !t.opted_out;
            t.probe.begin ();
            changed ();
        }
        public void update_state () {}
        public void deactivate () {
            publishing_layout?.cancel ();
            alive = false;
            if (!closing && window.get_visible ()) {
                var parked = new Parked ();
                parked.id = auto_id;
                parked.wid = wid;
                parked.opened = opened;
                parked.current = current_session_id;
                parked.lease = lease;
                parked.generation = generation;
                window.set_data<Parked> ("recovery-paused", parked);
            }
            cancel_timers ();
            if (removed_timer != 0) Source.remove (removed_timer);
            if (init_handler != 0) core.disconnect (init_handler);
            foreach (var h in hooks) h.disconnect_hook ();
            hooks.clear ();
            window.event.disconnect (on_event);
            window.tab_added.disconnect (added);
            window.tab_removed.disconnect (removed);
            window.tabs_reordered.disconnect (changed);
            window.focus_in_event.disconnect (focus);
            mount_monitor.mounts_changed.disconnect (check_mounts);
            mount_monitor.mountpoints_changed.disconnect (check_mounts);
            prefs.changed.disconnect (preference_changed);
            plugins.changed.disconnect (plugin_changed);
            foreach (var d in window.get_documents ()) {
                tracked (d).detach_handlers ();
            }
            window.get_ui_manager ().remove_ui (merge);
            window.get_ui_manager ().remove_action_group (menu);
            menu = null;
            window.steal_data<SessionSaverWindow> ("sessionsaver-owner");
            lease = null;
        }
        private void cancel_timers () {
            if (idle_timer != 0) Source.remove (idle_timer);
            if (max_timer != 0) Source.remove (max_timer);
            idle_timer = max_timer = 0;
        }
        internal void changed () {
            publishing_layout?.cancel ();
            revision++;
            schedule_checkpoint ();
        }
        // Preserve the revision and any in-flight named save while waiting
        // for the writer or a document to be ready.
        private void schedule_checkpoint () {
            if (!automatic () || closing || restoring) return;
            if (idle_timer != 0) Source.remove (idle_timer);
            idle_timer = Timeout.add (prefs.get_int ("idle-seconds") * 1000, () => {
                idle_timer = 0;
                checkpoint.begin ();
                return false;
            });
            if (max_timer == 0) max_timer = Timeout.add (prefs.get_int ("max-seconds") * 1000, () => {
                max_timer = 0;
                checkpoint.begin ();
                return false;
            });
        }
        private bool busy (bool own_save = false) {
            if (!ready || !alive || core.moving || restoring || writing || (!own_save && named_pending) || loads != 0) return true;
            foreach (var d in window.get_documents ()) {
                var t = tracked (d);
                var state = t.tab.get_state ();
                if (t.probing || t.checking || t.pending_load ||
                    (state != Xed.TabState.STATE_NORMAL && state != Xed.TabState.STATE_EXTERNALLY_MODIFIED_NOTIFICATION))
                    return true;
            }
            return false;
        }
        private bool excluded_dirty () {
            foreach (var d in window.get_documents ()) {
                var t = tracked (d);
                if (d.get_modified () && (t.excluded || t.opted_out || t.over_limit ())) return true;
            }
            return false;
        }
        private Json.Object working_record () {
            var s = session (wid);
            s.set_string_member ("session_id", auto_id);
            if (custom_title != null) s.set_string_member ("name", custom_title);
            if (opened != "") s.set_string_member ("opened_from", opened);
            if (core.store.version == 2) {
                if (opened == "") s.set_null_member ("opened_from");
                s.set_string_member ("current_session_id", current_session_id);
                foreach (var key in new string[] {"set_aside", "announced", "tracking_stopped"})
                    s.set_boolean_member (key, false);
            }
            return s;
        }
        private Snapshot capture (string name, Json.Object? replace) throws Error {
            var s = name == "" ? working_record () : session (wid, name);
            if (replace != null) s.set_string_member ("session_id", str (replace, "session_id"));
            var snap = new Snapshot (s);
            foreach (var doc in window.get_documents ()) {
                var t = tracked (doc);
                if (t.excluded || t.opted_out || (doc.is_untouched () && !flag (t.meta, "detached"))) continue;
                if (t.over_limit ()) {
                    if (doc.get_modified ()) snap.keep_previous (t.meta);
                    continue;
                }
                if (doc.get_location () != null && str (t.meta, "source_uri") == "")
                    throw new IOError.PENDING ("Document has not finished loading.");
                t.capture (snap);
            }
            if (name != "" && docs (s).get_length () == 0) throw new IOError.FAILED ("No eligible documents.");
            return snap;
        }
        private async void persist (string name, Json.Object? replace) throws Error {
            var snap = capture (name, replace);
            if (name == "" && generation == 0 && docs (snap.record).get_length () == 0) return;
            // GTK can collapse the active selection when disabling the window.
            // Capture it first, then freeze edits before yielding to the worker.
            if (closing) window.sensitive = false;
            writing = true;
            int64 expected = name == "" ? generation : (replace == null ? 0 : num (replace, "generation"));
            var filters = core.exclusions ();
            var active = lease;
            var id = wid;
            bool final_view = closing;
            Catalog updated = null;
            try {
                yield core.run (() => {
                    var store = core.store;
                    if (active == null) {
                        store.read ();
                        active = store.claim (id);
                    }
                    var a = docs (snap.record);
                    var mounts = new Mounts ();
                    for (uint i = 0; i < a.get_length (); i++) {
                        var d = a.get_object_element (i);
                        string uri = str (d, "source_uri");
                        if (uri == "") continue;
                        var location = mounts.inspect (uri, filters, d);
                        if (!location.covered)
                            throw new IOError.PERMISSION_DENIED ("Recovery policy changed. Review the excluded locations.");
                        if (location.blocked) {
                            d.set_string_member ("source_status", "unavailable");
                            d.set_boolean_member ("detached", true);
                        } else location.remember (d);
                    }
                    updated = store.commit (snap, expected, final_view);
                });
                if (alive) lease = active;
                if (name == "") {
                    // A reference-only layout can retain an empty automatic
                    // record across a no-op checkpoint. Only absence resets it.
                    var committed = updated.lookup (auto_id);
                    generation = committed == null ? 0 : num (committed, "generation");
                }
                core.publish (updated);
                core.problem = null;
                alerted = false;
            } finally { writing = false; }
        }
        private async void checkpoint () {
            cancel_timers ();
            if (!automatic () || closing) return;
            if (busy ()) { schedule_checkpoint (); return; }
            try { yield persist ("", null); }
            catch (Error e) {
                core.problem = e.message;
                if (alive && !alerted) { alerted = true; notice (window, "Checkpoint failed. " + e.message); }
                if (alive) schedule_checkpoint ();
            }
        }
        internal async void save_named (bool update, Json.Object? selected = null) {
            if (core.store.version == 2) {
                yield save_layout (update, selected);
                return;
            }
            Json.Object? target = selected;
            if (suspended || busy ()) { notice (window, "Recovery is busy or paused. Please retry."); return; }
            if (update && target == null) {
                var last = core.catalog.latest (wid);
                if (last != null) target = core.catalog.lookup (str (last, "session_id"));
                else { manage_sessions (this); return; }
            }
            string? name = target == null ? request_name (window, "Save Session As", "") : str (target, "name");
            if (name == null || (target != null && !confirm (window, "Replace the named snapshot “" + name + "”?"))) return;
            // Both dialogs run a nested main loop. An idle checkpoint can
            // start while the user is typing or confirming a replacement.
            // Give the confirmed operation priority over another timer.
            named_pending = true;
            for (int i = 0; i < 100 && alive && writing; i++) {
                Timeout.add (25, save_named.callback);
                yield;
            }
            named_pending = false;
            if (!alive) return;
            if (suspended || closing || busy ()) {
                notice (window, "Session was not saved. Recovery is busy or paused. Please retry.");
                return;
            }
            try { yield persist (name, target); }
            catch (Error e) { if (alive) notice (window, e.message); }
        }
        private Gee.ArrayList<Tracked> layout_documents () throws Error {
            var result = new Gee.ArrayList<Tracked> ();
            foreach (var doc in window.get_documents ()) {
                var t = tracked (doc);
                if (doc.is_untouched () && !flag (t.meta, "detached")) continue;
                if (doc.get_location () != null && doc.get_location ().get_uri () != str (t.meta, "source_uri"))
                    throw new IOError.PENDING ("Wait for the file to finish loading or saving.");
                result.add (t);
            }
            return result;
        }

        private async LayoutReview review () throws Error {
            for (int i = 0; i < 100 && alive && busy (true); i++) {
                Timeout.add (25, review.callback);
                yield;
            }
            if (!alive || closing || suspended || core.incompatible || busy (true))
                throw new IOError.BUSY ("Recovery is busy or paused. Please retry.");
            var plan = new LayoutReview (automatic ());
            int64 before = revision;
            foreach (var t in layout_documents ()) {
                string label = str (t.meta, "source_uri") == "" ?
                    t.doc.get_short_name_for_display () : str (t.meta, "display_name");
                plan.tabs.add (new LayoutTab (t.meta, label,
                    !t.dirty_placeholder && (t.doc.get_modified () || flag (t.meta, "detached")),
                    t.opted_out, t.over_limit ()));
            }
            var filters = core.exclusions ();
            yield core.run (() => plan.inspect (filters));
            if (!alive || closing || suspended || before != revision || plan.automatic != automatic ())
                throw new IOError.BUSY ("The window changed. Review the layout again.");
            return plan;
        }

        private async bool save_sources (LayoutReview plan) throws Error {
            var all = layout_documents ();
            var active = window.get_active_tab ();
            for (int i = 0; i < all.size; i++) {
                var entry = plan.tabs[i];
                if (!entry.dirty || !entry.sourced) continue;
                var t = all[i];
                if (!alive || t.owner != this || t.doc == null || str (t.meta, "source_uri") != str (entry.info, "source_uri"))
                    return false;
                window.set_active_tab (t.tab);
                yield t.retry (true, true, null, true);
                if (!alive || t.owner != this || t.doc == null || t.native_save_failed || t.doc.get_modified () ||
                    flag (t.meta, "detached") || t.tab.get_state () != Xed.TabState.STATE_NORMAL)
                    return false;
            }
            if (active != null && active.get_parent () != null) window.set_active_tab (active);
            return true;
        }

        private async void publish_layout (LayoutReview plan, string name, Json.Object? target) throws Error {
            var s = session (wid, name);
            if (target != null) s.set_string_member ("session_id", str (target, "session_id"));
            var layout = new Snapshot (s);
            var working = new Snapshot (working_record ());
            var all = layout_documents ();
            if (all.size != plan.tabs.size) throw new IOError.BUSY ("Tabs changed during save.");
            for (int i = 0; i < all.size; i++) {
                var t = all[i];
                var entry = plan.tabs[i];
                if (str (entry.info, "document_id") != str (t.meta, "document_id"))
                    throw new IOError.BUSY ("Tabs changed during save.");
                if (entry.large && entry.dirty && !entry.opted_out &&
                    (!entry.sourced || entry.kind == Coverage.REFERENCE))
                    working.keep_previous (entry.info);
                if (entry.kind == Coverage.OMITTED) continue;
                if (entry.kind == Coverage.COVERED) {
                    if (entry.sourced && (t.excluded || t.opted_out))
                        throw new IOError.BUSY ("File coverage is still being checked. Please retry.");
                    t.capture (working);
                    var items = docs (working.record);
                    var captured = items.get_object_element (items.get_length () - 1);
                    SourceMount.copy_identity (entry.info, captured);
                    if (flag (entry.info, "detached")) {
                        captured.set_boolean_member ("detached", true);
                        captured.set_string_member ("source_status", str (entry.info, "source_status"));
                    }
                    entry.info = captured;
                    if (!entry.sourced) {
                        string key = str (captured, "document_id");
                        layout.add (duplicate (captured), null, working.payloads[key + "draft"]);
                    }
                }
                if (entry.sourced) layout.add (entry.reference (), null, null);
                if (t.doc == window.get_active_document ())
                    s.set_string_member ("active_document_id", str (entry.info, "document_id"));
            }

            var store = core.store;
            var held = lease;
            var id = wid;
            var expected = target == null ? 0 : num (target, "generation");
            var old_generation = generation;
            var filters = core.exclusions ();
            var guard = new Cancellable ();
            Catalog result = null;
            writing = true;
            publishing_layout = guard;
            // Keep focus and selection intact. Any concurrent edit cancels
            // this capture via changed(), also while waiting for the lock.
            try {
                yield core.run (() => {
                    if (held == null) held = store.claim (id);
                    result = store.commit_layout (layout, expected, plan.automatic ? working : null,
                        old_generation, held, () => {
                            guard.set_error_if_cancelled ();
                            plan.verify (filters);
                            guard.set_error_if_cancelled ();
                        });
                });
                if (alive) {
                    lease = held;
                    current_session_id = str (s, "session_id");
                    if (plan.automatic) generation = num (working.record, "generation");
                }
                core.publish (result);
                core.problem = null;
                alerted = false;
            } finally {
                publishing_layout = null;
                writing = false;
            }
        }

        private async void save_layout (bool update, Json.Object? selected) {
            if (reviewing_layout) return;
            reviewing_layout = true;
            try {
                var target = selected;
                if (update && target == null) {
                    yield core.refresh ();
                    target = core.catalog.lookup (current_session_id);
                }
                string name = target == null ? "" : str (target, "name");
                bool name_taken = false;
                while (alive) {
                    named_pending = false;
                    var shown = yield review ();
                    var choice = shown.prompt (window, target != null, ref name, name_taken);
                    name_taken = false;
                    if (!alive || choice == LayoutChoice.CANCEL) return;
                    if (choice == LayoutChoice.REVIEW) { preferences (this, true); continue; }
                    if (choice == LayoutChoice.ENABLE) { prefs.set_boolean ("automatic", true); continue; }
                    named_pending = true;
                    var checked_plan = yield review ();
                    if (!shown.same_coverage (checked_plan) || shown.files != checked_plan.files) continue;
                    if (choice == LayoutChoice.FILES && checked_plan.files > 0) {
                        if (!(yield save_sources (checked_plan))) {
                            if (alive) notice (window, "Layout unchanged. Finish or cancel outstanding file saves before retrying.");
                            return;
                        }
                        checked_plan = yield review ();
                        if (checked_plan.files != 0) throw new IOError.FAILED ("A source still has unsaved changes.");
                        if (!shown.same_coverage (checked_plan, true)) continue;
                    }
                    if (!checked_plan.automatic && checked_plan.files != 0) continue;
                    try {
                        yield publish_layout (checked_plan, name, target);
                        return;
                    } catch (IOError.EXISTS e) {
                        if (target != null) throw e;
                        name_taken = true;
                    } catch (IOError.BUSY e) {
                        yield core.refresh ();
                        if (!alive) return;
                        int answer = ask (window, e.message, {"Review Again", "Save Session As…", "Cancel"});
                        if (answer != 0 && answer != 1) return;
                        target = answer == 1 || target == null ? null : core.catalog.lookup (str (target, "session_id"));
                        name = target == null ? "" : str (target, "name");
                    }
                }
            } catch (Error e) { if (alive) notice (window, "Session was not saved. " + e.message); }
            finally { named_pending = false; reviewing_layout = false; }
        }

        private void save_requested () {
            var d = window.get_active_document ();
            if (d != null) tracked (d).retry.begin (true, true);
        }
        private async void save_every () {
            var copy = new Gee.ArrayList<Xed.Document> ();
            foreach (var d in window.get_documents ()) copy.add (d);
            foreach (var d in copy) {
                if (!alive) break;
                if (window.get_documents ().find (d) == null) continue;
                if (d.get_modified ()) yield tracked (d).retry (true, true);
            }
        }
        private void save_all () { save_every.begin (); }
        private void quit_requested () { if (!closing) exit_window.begin (); }
        private bool on_event (Gdk.Event event) {
            if (event.type != Gdk.EventType.DELETE) return false;
            if (closing_native || !prefs.get_boolean ("automatic") || suspended || core.incompatible) return false;
            quit_requested ();
            return true;
        }
        private void native_close () {
            closing_native = true;
            window.close ();
            Idle.add (() => { closing_native = false; return false; });
        }
        private async void exit_window () {
            if (suspended || !prefs.get_boolean ("automatic") || core.incompatible) { native_close (); return; }
            cancel_timers ();
            closing = true;
            for (int i = 0; i < 100 && alive && busy (); i++) {
                Timeout.add (25, exit_window.callback);
                yield;
            }
            if (!alive) return;
            if (busy () || excluded_dirty ()) {
                window.sensitive = true;
                closing = false;
                changed ();
                if (busy ()) notice (window, "Recovery is busy or a document needs attention. Finish the operation before closing.");
                else native_close ();
                return;
            }
            int64 final_revision = revision;
            try {
                yield persist ("", null);
                if (!alive) return;
                if (revision != final_revision || busy ()) throw new IOError.BUSY ("The window changed during the checkpoint.");
                window.close_all_tabs ();
                window.destroy ();
            } catch (Error e) {
                if (!alive) return;
                window.sensitive = true;
                closing = false;
                changed ();
                int choice = ask (window, "Could not preserve this window.\n" + e.message,
                                  {"Retry", "Save Normally", "Cancel"});
                if (choice == 0) quit_requested ();
                else if (choice == 1) native_close ();
            }
        }

        internal Tracked blank () { return tracked (window.create_tab (false).get_document ()); }
        private Tracked load_file (Json.Object d, string? draft, string? original, Tracked? old = null) {
            var file = File.new_for_uri (str (d, "source_uri"));
            unowned Gtk.SourceEncoding? enc = Gtk.SourceEncoding.get_from_charset (str (d, "encoding"));
            var tab = window.create_tab_from_location (file, enc, 0, false, false);
            var t = tracked (tab.get_document ());
            t.pending_load = true;
            loads++;
            int old_revision = old == null ? -1 : old.revision;
            ulong done = 0;
            ulong state = 0;
            state = tab.notify["state"].connect (() => {
                if (tab.get_state () != Xed.TabState.STATE_LOADING_ERROR &&
                    tab.get_state () != Xed.TabState.STATE_CLOSING) return;
                tab.disconnect (state);
                t.doc.disconnect (done);
                loads--;
                t.pending_load = false;
                if (old != null) return;
                // The source may have vanished between inspection and Xed's async load.
                Idle.add (() => {
                    if (alive) {
                        var copy = blank ();
                        copy.apply (d, draft, original, "unreadable");
                        window.set_active_tab (copy.tab);
                        if (t.owner == this && tab.get_state () == Xed.TabState.STATE_LOADING_ERROR)
                            window.close_tab (tab);
                    }
                    return false;
                });
            });
            done = t.doc.loaded.connect_after (() => {
                t.doc.disconnect (done);
                tab.disconnect (state);
                loads--;
                if (!alive || t.owner == null) { return; }
                t.native_loaded (d, draft, original);
                if (old != null && old.owner == this && old.revision == old_revision) {
                    window.set_active_tab (t.tab);
                    window.close_tab (old.tab);
                }
                changed ();
            });
            return t;
        }
        internal void reattach (Tracked old, Json.Object d, string? draft, string? original) {
            // Leave the detached version open until the replacement finishes loading.
            if (old.owner == this && old.doc.get_location () != null) old.doc.get_file ().set_location (null);
            load_file (d, draft, original, old);
        }
        private Tracked restore_tab (Json.Object d, Snapshot snap, Disk disk, bool copy) {
            string key = str (d, "document_id");
            string? draft = snap.payloads[key + "draft"];
            string? base_text = snap.payloads[key + "base"];
            if (copy) d.set_string_member ("document_id", uuid ());
            string state = disk.compare (d, base_text, draft);
            bool duplicate_tab = false;
            if (disk.status == "available") {
                foreach (var existing in ((Xed.App) window.application).get_documents ()) {
                    var f = existing.get_location ();
                    if (f == null || f.get_uri () != str (d, "source_uri")) continue;
                    if (draft == null && !existing.get_modified () && window.get_tab_from_location (f) != null)
                        return tracked (existing);
                    duplicate_tab = true;
                }
            }
            if (duplicate_tab) state = "conflict";
            else if (disk.status == "available" && flag (d, "detached")) state = "available";
            else if (state == "available" || state == "clean" || state == "modified")
                return load_file (d, draft, base_text);
            var t = blank ();
            t.apply (d, draft, base_text, state == "available" ? "unknown" : state);
            if (state == "conflict" || state == "available") {
                Idle.add (() => {
                    if (alive && t.owner != null) {
                        if (duplicate_tab) notice (window, "This source is already open. Both versions have been kept. Use Retry to resolve.");
                        else t.retry.begin (false, true);
                    }
                    return false;
                });
            }
            return t;
        }
        internal async void open_session (Json.Object? selected, bool append) {
            if (restoring || closing || suspended || writing || core.moving) return;
            restoring = true;
            bool auto_launch = selected == null;
            var starter = untouched () && !append ? window.get_active_tab () : null;
            var filters = core.exclusions ();
            var initial_id = wid;
            Lease? acquired = null;
            Snapshot? snap = null;
            bool damaged = false;
            var disks = new Gee.ArrayList<Disk> ();
            try {
                yield core.run (() => {
                    var store = core.store;
                    var c = store.read ();
                    var list = new Gee.ArrayList<Json.Object> ();
                    if (auto_launch) {
                        foreach (var key in c.sessions.get_members ()) {
                            var s = c.lookup (key);
                            if (!named (s) && docs (s).get_length () > 0) list.add (s);
                        }
                        list.sort ((a,b) => by_time (num (b, "saved_at"), num (a, "saved_at")));
                    } else list.add (selected);
                    foreach (var s in list) {
                        if (!named (s) && !append && str (s, "window_id") != initial_id) {
                            try { acquired = store.claim (str (s, "window_id")); }
                            catch (IOError.BUSY e) {
                                if (auto_launch) continue;
                                throw e;
                            }
                        }
                        snap = store.restore (str (s, "session_id"), out damaged);
                        var mounts = new Mounts ();
                        for (uint i = 0; i < docs (snap.record).get_length (); i++)
                            disks.add (new Disk (docs (snap.record).get_object_element (i), filters, mounts));
                        break;
                    }
                });
                if (!alive || snap == null || (auto_launch && (!untouched () || starter != window.get_active_tab ()))) return;
                if (damaged) notice (window, "Damaged recovery data. Opening a copy and keeping the saved session.\n" +
                    string.joinv ("\n", snap.recovery_notes.to_array ()));
                bool partial = false;
                foreach (var disk in disks) if (!disk.allowed) partial = true;
                if (partial) notice (window, "Excluded sources were skipped. The saved session has been retained.");
                var s = snap.record;
                bool copy = append || damaged || partial || named (s);
                if (!copy && acquired != null) {
                    lease = acquired;
                    wid = str (s, "window_id");
                    auto_id = str (s, "session_id");
                    generation = num (s, "generation");
                    custom_title = str (s, "name");
                    opened = str (s, "opened_from");
                    current_session_id = str (s, "current_session_id");
                } else if (!append && named (s)) {
                    opened = str (s, "session_id");
                    current_session_id = opened;
                }
                Tracked? active = null;
                for (int i = 0; i < disks.size; i++) {
                    if (!disks[i].allowed) continue;
                    var d = docs (s).get_object_element ((uint) i);
                    bool selected_doc = str (d, "document_id") == str (s, "active_document_id");
                    var t = restore_tab (d, snap, disks[i], copy);
                    if (active == null || selected_doc) active = t;
                }
                if (active != null) {
                    window.set_active_tab (active.tab);
                    if (starter != null && starter.get_document ().is_untouched () && starter != active.tab)
                        window.close_tab (starter);
                }
            } catch (Error e) { if (alive) notice (window, "Cannot open session. " + e.message); }
            finally { restoring = false; changed (); }
        }
    }
}

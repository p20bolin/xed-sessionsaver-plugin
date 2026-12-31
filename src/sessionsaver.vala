// SPDX-FileCopyrightText: 2021-2022 Nicola Tudino
// SPDX-FileCopyrightText: 2026 Peter Bolin
// SPDX-License-Identifier: GPL-3.0-only
// Based on SessionSaver and Restore Tabs. Modified since 2026 in this fork.

namespace SessionSaverPlugin {

    [CCode (cname = "SESSION_LOCALEDIR")]
    private extern const string LOCALEDIR;

    [CCode (cname="G_MODULE_EXPORT peas_register_types")]
    [ModuleInit]
    public void peas_register_types (TypeModule module) {
        var engine = (Peas.ObjectModule) module;
        // Bind only our own domain, before libpeas can construct preferences.
        string user_plugins = Path.build_filename (Environment.get_user_data_dir (), "xed", "plugins");
        string locales = File.new_for_path (engine.path).equal (File.new_for_path (user_plugins))
            ? Path.build_filename (user_plugins, "sessionsaver", "locale") : LOCALEDIR;
        Intl.bindtextdomain (SCHEMA, locales);
        Intl.bind_textdomain_codeset (SCHEMA, "UTF-8");
        engine.register_extension_type (typeof (Xed.AppActivatable), typeof (SessionSaverApp));
        engine.register_extension_type (typeof (Xed.WindowActivatable), typeof (SessionSaverWindow));
        engine.register_extension_type (typeof (PeasGtk.Configurable), typeof (ConfigSessionSaver));
    }

    public class SessionSaverApp : Peas.ExtensionBase, Xed.AppActivatable {
        public Xed.App app { owned get; construct; }
        internal static Coordinator core;
        private Lifecycle lifecycle;
        private ulong chooser_hook;
        private uint subscription;
        public void activate () {
            if (Posix.geteuid () == 0) return;
            if (core == null) core = new Coordinator (app);
            lifecycle = new Lifecycle (app);
            var bus = app.get_dbus_connection ();
            if (bus != null)
                subscription = bus.signal_subscribe (null, OWNER_BUS, "Present", OWNER_PATH, null,
                    DBusSignalFlags.NONE, (conn, sender, path, iface, signal_name, args) => {
                        if (!args.is_of_type (new VariantType ("(s)"))) return;
                        present_owner (app, args.get_child_value (0).get_string ());
                    });
            chooser_hook = Signal.add_emission_hook (Signal.lookup ("parent-set", typeof (Gtk.Widget)), 0,
                                                      guard_save_dialog);
        }
        public void deactivate () {
            lifecycle?.stop ();
            if (chooser_hook != 0)
                Signal.remove_emission_hook (Signal.lookup ("parent-set", typeof (Gtk.Widget)), chooser_hook);
            chooser_hook = 0;
            if (subscription != 0) app.get_dbus_connection ()?.signal_unsubscribe (subscription);
            subscription = 0;
            core?.stop_maintenance ();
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

    // Keep the stopped metadata, without a lease or text payloads. A quick
    // re-enable waits for the previous writer before reclaiming this set.
    internal class Parked : Object {
        public string wid;
        public string id;
        public string opened;
        public string current;
        public int64 generation;
        public Json.Object? stopped;
        public bool pending;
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
        private bool repeat_save_as;
        private enum RevertPhase { IDLE, REVIEWING, APPLYING, CHECKPOINTING, REQUESTED }
        private RevertPhase revert_phase = RevertPhase.IDLE;
        private bool reverting { get { return revert_phase == RevertPhase.APPLYING; } }
        internal bool alive;
        private int64 generation;
        private int64 revision;
        private bool restoring;
        private bool checkpoint_deferred;
        private bool writing;
        private bool forgetting_tab;
        private bool named_pending;
        private bool closing;
        private bool closing_native;
        private Cancellable? finalizing;
        private Parked? paused_state;
        private bool first_window;
        private bool startup;
        private Cancellable? announcing;
        private weak Xed.Tab? first_tab;
        private Gtk.InfoBar? summary_bar;
        private Cancellable? accepting;
        private bool accepting_launch;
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
            if (Posix.geteuid () == 0) {
                Idle.add (() => {
                    if (window.get_visible ()) notice (window, root_warning ());
                    return false;
                });
                return;
            }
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
                paused_state = parked;
            }
            first_window = core.first && parked == null;
            startup = first_window && core.plain;
            core.first = false;
            window.set_data<SessionSaverWindow> ("sessionsaver-owner", this);
            var ui = window.get_ui_manager ();
            // Xed's clipboard callback holds a window reference but borrows
            // the EditPaste group from the UI manager, which dies earlier.
            // Let even a delayed TARGETS reply find the group until finalize.
            foreach (var group in ui.get_action_groups ())
                if (group.get_action ("EditPaste") != null)
                    window.set_data<Gtk.ActionGroup> ("recovery-paste-group", group);
            menu = new Gtk.ActionGroup ("SessionSaver");
            merge = ui.new_merge_id ();
            ui.insert_action_group (menu, -1);
            add_menu ("SaveSession", _ ("Save Session As…"), "<Control><Alt>s", () => save_named.begin (false));
            add_menu ("UpdateSession", _ ("Update Named Session…"), null, () => save_named.begin (true));
            add_menu ("ManageSessions", _ ("Manage Sessions…"), "<Control><Alt>m", () => manage_sessions (this));
            // Translators: this action discards changes. Distinguish it from recovering work.
            add_menu ("RevertUnsaved", _ ("Revert Unsaved Files…"), "<Control><Alt>r", () => revert_unsaved.begin ());
            add_menu ("RecoveryPreferences", _ ("Recovery Preferences…"), "<Control><Alt>p", () => preferences (this));
            add_menu ("ExcludeRecoveryTab", _ ("Toggle Recovery for This Tab"), null, toggle);
            // GTK normally merges menu items and binds their accelerators
            // on idle. A large background tab can starve that idle for seconds.
            ui.ensure_update ();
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
            core.mount_policy_changed.connect (refresh_coverage);
            plugins.changed.connect (plugin_changed);
            foreach (var d in window.get_documents ()) added (Xed.Tab.get_from_document (d));
            plugin_changed ("active-plugins");
            if (core.ready) initialize ();
            else init_handler = core.initialized.connect (initialize);
        }
        private void plugin_changed (string key) {
            suspended = "restore-tabs" in plugins.get_strv ("active-plugins");
            if (suspended) {
                announcing?.cancel ();
                accepting?.cancel ();
                startup = false;
                Idle.add (() => {
                    // Translators: Restore Tabs is the other plugin's name in Xed.
                    if (alive) notice (window, _ ("Recovery paused. Disable Restore Tabs before using SessionSaver & Recovery."));
                    return false;
                });
            } else changed ();
        }
        internal void after_cleanup (Catalog catalog) {
            var current = catalog.lookup (auto_id);
            if (lease != null && current != null && str (current, "window_id") == wid)
                generation = num (current, "generation");
        }
        private void refresh_coverage () {
            preference_changed ("exclude");
        }
        private void preference_changed (string key) {
            if (key == "automatic" || key == "exclude" || key == "directory" || key == "document-mib") {
                publishing_layout?.cancel ();
                announcing?.cancel ();
                accepting?.cancel ();
                finalizing?.cancel ();
            }
            core.store.retention = prefs.get_int ("retain");
            // Opening another encrypted folder at startup also changes the
            // directory. A finished probe counts as a change, so probing the
            // blank tab could cancel the resume decision that follows.
            if ((key == "exclude" || key == "directory" || key == "document-mib") && !(startup && untouched ())) {
                foreach (var d in window.get_documents ()) tracked (d).probe.begin ();
            }
            if (key == "automatic") {
                cancel_timers ();
                if (!prefs.get_boolean ("automatic")) pause_tracking ();
                else reconcile.begin ();
            } else if (key == "idle-seconds" || key == "max-seconds") {
                cancel_timers ();
                changed ();
            }
        }
        private void initialize () {
            Idle.add (() => {
                if (!alive) return false;
                ready = true;
                if (core.locked) {
                    show_summary (_ ("Recovery is locked. Use Recovery Preferences to unlock. Save edits normally meanwhile."));
                    if (first_window && startup) protection_dialog.begin (this, true);
                    return false;
                }
                if (core.incompatible) {
                    if (ask (window, core.problem, {_ ("Choose Another Folder…"), _ ("Cancel")}) == 0)
                        preferences (this);
                    return false;
                }
                if (core.problem != null) notice (window, _ ("Recovery failed. %s").printf (core.problem));
                else if (core.catalog.fallback) notice (window, _ ("Damaged catalog. Using the previous generation."));
                if (paused_state != null && automatic ()) reconcile.begin ();
                else if (startup && automatic () && prefs.get_boolean ("resume") && untouched () && first_tab == window.get_active_tab ())
                    open_session.begin (null, false);
                else {
                    changed ();
                    if (first_window) launch_summary.begin (null);
                }
                return false;
            });
        }
        internal void unlocked (bool launch, bool switched) {
            if (!alive) return;
            // A disabled/re-enabled plugin may still have the previous
            // store's stopped identity. Never reclaim it in another store.
            if (switched && paused_state != null) {
                paused_state = null;
                wid = uuid ();
                auto_id = uuid ();
                opened = current_session_id = "";
                custom_title = null;
                generation = 0;
            }
            // A blank startup tab must stay idle until the resume decision.
            foreach (var d in window.get_documents ())
                if (d.get_location () != null) tracked (d).probe.begin ();
            show_summary ("");
            if (!launch) startup = false;
            initialize ();
        }
        private bool untouched () {
            var all = window.get_documents ();
            return all.length () == 1 && all.data.is_untouched () && !flag (tracked (all.data).meta, "detached") &&
                Xed.Tab.get_from_document (all.data).get_state () == Xed.TabState.STATE_NORMAL;
        }
        private bool automatic () {
            return alive && ready && !suspended && !core.blocked && prefs.get_boolean ("automatic");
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
            var blocked = new Gee.HashMap<int,string> ();
            try {
                yield core.run (() => {
                    var mounts = core.store.mounts ();
                    for (int i = 0; i < checks.size; i++) {
                        var d = checks[i];
                        var volume = mounts.inspect (str (d, "source_uri"), {}, d);
                        if (volume.blocked) blocked[i] = volume.unavailable_status;
                    }
                });
                if (alive && !closing)
                    foreach (int i in blocked.keys)
                        if (tabs[i].owner == this) tabs[i].mount_lost (records[i], blocked[i]);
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
        private void added (Xed.Tab tab) {
            if (startup) {
                if (first_tab != null) startup = false;
                else first_tab = tab;
            }
            tracked (tab.get_document ());
            changed ();
        }
        private void removed (Xed.Tab tab) {
            if (tab == first_tab) startup = false;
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
            if (forgetting_tab || closing || reverting || core.moving || (paused_state != null && paused_state.pending)) {
                notice (window, _ ("Recovery is busy. Retry the tab toggle when the current operation finishes."));
                return;
            }
            var t = tracked (window.get_active_document ());
            accepting?.cancel ();
            t.opted_out = !t.opted_out;
            changed ();
            if (t.opted_out && ready && !core.blocked)
                forget_tab.begin (str (t.meta, "document_id"));
            t.probe.begin ();
        }

        private async void forget_tab (string doc_id) {
            var app = window.application;
            app.hold ();
            forgetting_tab = true;
            string? incomplete = null;
            try {
                // A capture already in the FIFO must finish before we take
                // the generation and lease. New captures skip the tab.
                while (writing || core.moving) {
                    Timeout.add (20, forget_tab.callback);
                    yield;
                }
                var store = core.store;
                var id = auto_id;
                var owner = wid;
                var held = lease;
                var expected = generation;
                Catalog cleaned = null;
                yield core.run (() => {
                    cleaned = store.forget_tab (id, owner, doc_id, expected, held, out incomplete);
                });
                var row = cleaned.lookup (id);
                generation = row == null ? 0 : num (row, "generation");
                if (paused_state != null && !paused_state.pending) {
                    paused_state.generation = generation;
                    paused_state.stopped = row;
                }
                core.publish (cleaned);
            } catch (Error e) { incomplete = e.message; }
            finally {
                forgetting_tab = false;
                app.release ();
            }
            if (incomplete != null && alive)
                notice (window, _ ("This tab is excluded, but earlier recovery data may remain.\n%s").printf (incomplete));
        }
        public void update_state () {}
        public void deactivate () {
            if (!alive) return;
            announcing?.cancel ();
            publishing_layout?.cancel ();
            finalizing?.cancel ();
            accepting?.cancel ();
            // The plugin can be disabled from a second window during a reload.
            if (reverting && !window.in_destruction ()) window.sensitive = true;
            if (window.get_visible () && !window.in_destruction () && !closing_native) {
                if (automatic () && (!closing || finalizing != null)) pause_tracking ();
                if (paused_state == null) paused_state = park_identity ();
                window.set_data<Parked> ("recovery-paused", paused_state);
            }
            alive = false;
            if (summary_bar != null) { summary_bar.destroy (); summary_bar = null; }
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
            core.mount_policy_changed.disconnect (refresh_coverage);
            plugins.changed.disconnect (plugin_changed);
            foreach (var d in window.get_documents ()) {
                tracked (d).detach_handlers ();
            }
            window.get_ui_manager ().remove_ui (merge);
            window.get_ui_manager ().remove_action_group (menu);
            menu = null;
            window.steal_data<SessionSaverWindow> ("sessionsaver-owner");
            if (paused_state == null || !paused_state.pending) lease = null;
        }
        private void cancel_timers () {
            if (idle_timer != 0) Source.remove (idle_timer);
            if (max_timer != 0) Source.remove (max_timer);
            idle_timer = max_timer = 0;
        }
        internal void changed () {
            // Only an unsolicited startup restore can be superseded by typing.
            finalizing?.cancel ();
            if (accepting_launch) accepting?.cancel ();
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
        private bool busy (bool own_save = false, Gee.List<Tracked>? saved = null) {
            if (!ready || !alive || core.moving || restoring || reverting || writing || forgetting_tab ||
                (paused_state != null && paused_state.pending) ||
                (!own_save && named_pending) || loads != 0) return true;
            foreach (var d in window.get_documents ()) {
                var t = tracked (d);
                var state = t.tab.get_state ();
                if ((t.probing && (saved == null || !saved.contains (t))) || t.checking || t.pending_load ||
                    (state != Xed.TabState.STATE_NORMAL && state != Xed.TabState.STATE_EXTERNALLY_MODIFIED_NOTIFICATION))
                    return true;
            }
            return false;
        }
        private Gee.ArrayList<Tracked> dirty_tabs (bool uncovered) {
            var tabs = new Gee.ArrayList<Tracked> ();
            foreach (var d in window.get_documents ()) {
                var t = tracked (d);
                if (d.get_modified () && (!uncovered || t.excluded || t.opted_out || t.over_limit ()))
                    tabs.add (t);
            }
            return tabs;
        }
        private Json.Object working_record () {
            var s = session (wid);
            s.set_string_member ("session_id", auto_id);
            if (custom_title != null) s.set_string_member ("name", custom_title);
            if (opened != "") s.set_string_member ("opened_from", opened);
            else s.set_null_member ("opened_from");
            s.set_string_member ("current_session_id", current_session_id);
            foreach (var key in new string[] {"set_aside", "announced", "tracking_stopped"})
                s.set_boolean_member (key, false);
            return s;
        }
        private Snapshot capture () throws Error {
            var snap = new Snapshot (working_record ());
            foreach (var doc in window.get_documents ()) {
                var t = tracked (doc);
                if (t.opted_out || (doc.is_untouched () && !flag (t.meta, "detached"))) continue;
                if (t.excluded || t.over_limit ()) {
                    if (doc.get_modified ()) snap.keep_previous (t.meta);
                    continue;
                }
                if (doc.get_location () != null && str (t.meta, "source_uri") == "")
                    throw new IOError.PENDING (_ ("Document has not finished loading."));
                t.capture (snap);
            }
            return snap;
        }
        // Keep the parked state until a successful claim. This also covers
        // retries, an immediate quit and an immediate paired layout save.
        private async void reclaim (Json.Object working) throws Error {
            var p = paused_state;
            if (p == null || p.pending) return;
            var store = core.store;
            Lease? held = null;
            int64 expected = 0;
            writing = true;
            try {
                yield core.run (() => {
                    expected = store.reclaim (working, p.generation, p.stopped, out held);
                });
                if (!automatic () || paused_state != p || core.moving || core.store != store)
                    throw new IOError.CANCELLED (_ ("Recovery settings changed during reactivation."));
                lease = held;
                generation = expected;
                auto_id = str (working, "session_id");
                wid = str (working, "window_id");
                custom_title = str (working, "name");
                paused_state = null;
            } finally { writing = false; }
        }

        private async void persist (Snapshot snap, Checkpoint mode = Checkpoint.PERIODIC,
                                    Cancellable? guard = null) throws Error {
            if (paused_state != null && !paused_state.pending) yield reclaim (snap.record);
            if (generation == 0 && docs (snap.record).get_length () == 0) return;
            writing = true;
            int64 expected = generation;
            var filters = core.exclusions ();
            var active = lease;
            var id = wid;
            Catalog updated = null;
            try {
                yield core.run (() => {
                    var store = core.store;
                    if (active == null) {
                        store.read ();
                        active = store.claim (id);
                    }
                    var a = docs (snap.record);
                    var mounts = core.store.mounts ();
                    for (uint i = 0; i < a.get_length (); i++) {
                        var d = a.get_object_element (i);
                        string uri = str (d, "source_uri");
                        if (uri == "") continue;
                        var location = mounts.inspect (uri, filters, d);
                        if (!location.covered)
                            throw new IOError.PERMISSION_DENIED (_ ("Recovery policy changed. Review the excluded locations."));
                        if (location.blocked) {
                            d.set_string_member ("source_status", location.unavailable_status);
                            d.set_boolean_member ("detached", true);
                        } else location.remember (d);
                    }
                    updated = store.checkpoint (snap, expected, mode, guard);
                });
                if (alive || (paused_state != null && paused_state.pending)) lease = active;
                var committed = updated.lookup (auto_id);
                generation = committed == null ? 0 : num (committed, "generation");
                core.publish (updated);
                core.problem = null;
                alerted = false;
            } finally { writing = false; }
        }
        private Parked park_identity () {
            var p = new Parked ();
            p.id = auto_id;
            p.wid = wid;
            p.opened = opened;
            p.current = current_session_id;
            p.generation = generation;
            return p;
        }

        private void pause_tracking () {
            if (!ready || core.blocked || suspended || (paused_state != null && paused_state.pending)) return;
            var p = park_identity ();
            paused_state = p;
            p.pending = true;
            stop_tracking.begin (p);
        }

        private async void stop_tracking (Parked p) {
            // Capture before libpeas detaches the document handlers. Keep
            // the process running if the user immediately closes natively.
            var app = window.application;
            app.hold ();
            try {
                Snapshot? snap = null;
                if (!restoring && !reverting && loads == 0 && !core.moving) {
                    bool safe = true;
                    foreach (var d in window.get_documents ()) {
                        var t = tracked (d);
                        if (t.opted_out) continue;
                        if (t.probing || t.pending_load || t.tab.get_state () != Xed.TabState.STATE_NORMAL)
                            safe = false;
                    }
                    if (safe) snap = capture ();
                }
                while (writing || forgetting_tab) {
                    Timeout.add (20, stop_tracking.callback);
                    yield;
                }
                if (snap == null) throw new IOError.PENDING (_ ("A document or recovery operation was still busy."));
                // The buffers must be captured before deactivation, but a paired
                // save can finish and establish a new layout while we wait.
                snap.record.set_string_member ("current_session_id", current_session_id);
                snap.record.set_boolean_member ("tracking_stopped", true);
                yield persist (snap, Checkpoint.VIEW);
            } catch (Error e) {
                // A failed draft write must not turn a native discard into
                // a crash offer. Try to mark just the last good checkpoint.
                if (generation != 0 && lease != null) {
                    try {
                        var id = auto_id;
                        var expected = generation;
                        Catalog result = null;
                        yield core.run (() => { result = core.store.stop_previous (id, expected); });
                        var row = result.lookup (id);
                        if (row != null) generation = num (row, "generation");
                        core.publish (result);
                    } catch (Error ignored) { /* Even metadata could not be written. */ }
                }
                if (window.get_visible ())
                    notice (window, _ ("Could not checkpoint before stopping recovery. %s\nThe last checkpoint may still be offered. Check Manage Sessions.").printf (e.message));
            } finally {
                var last = core.catalog.lookup (p.id);
                if (last != null && num (last, "generation") == generation) p.stopped = last;
                lease = null;
                p.generation = generation;
                p.current = current_session_id;
                p.pending = false;
                app.release ();
            }
        }

        private async void reconcile () {
            var p = paused_state;
            while (automatic () && p != null && p.pending) {
                Timeout.add (20, reconcile.callback);
                yield;
            }
            if (!automatic () || paused_state != p) return;
            // Rebuild from the tabs that are still open. Native saves and
            // discards made while tracking was off supersede the old text.
            while (automatic () && !closing && busy ()) {
                Timeout.add (50, reconcile.callback);
                yield;
            }
            if (automatic () && !closing) yield checkpoint ();
        }

        internal async void end_session (Cancellable guard) {
            // A previous timer may be in the worker. Re-read the live
            // revision after it finishes, without creating a normal close.
            while (automatic () && !closing && !guard.is_cancelled ()) {
                if (busy ()) {
                    Timeout.add (20, end_session.callback);
                    yield;
                    continue;
                }
                int64 before = revision;
                try { yield persist (capture (), Checkpoint.VIEW, guard); }
                catch (Error e) { return; } // Never block termination on a dialog.
                if (revision == before) break;
            }
        }

        private async void checkpoint () {
            cancel_timers ();
            if (!automatic () || closing) return;
            if (restoring) {
                // A modal resume offer runs a nested main loop. A timer
                // can expire here while ordinary scheduling is suspended.
                checkpoint_deferred = true;
                return;
            }
            if (busy ()) { schedule_checkpoint (); return; }
            try { yield persist (capture ()); }
            catch (Error e) {
                core.problem = e.message;
                if (alive && !alerted) { alerted = true; notice (window, _ ("Checkpoint failed. %s").printf (e.message)); }
                if (alive) schedule_checkpoint ();
            }
        }
        private Gee.ArrayList<Tracked> layout_documents () throws Error {
            var result = new Gee.ArrayList<Tracked> ();
            foreach (var doc in window.get_documents ()) {
                var t = tracked (doc);
                if (doc.is_untouched () && !flag (t.meta, "detached")) continue;
                if (doc.get_location () != null && doc.get_location ().get_uri () != str (t.meta, "source_uri"))
                    throw new IOError.PENDING (_ ("Wait for the file to finish loading or saving."));
                result.add (t);
            }
            return result;
        }

        private async LayoutReview review () throws Error {
            for (int i = 0; i < 100 && alive && busy (true); i++) {
                Timeout.add (25, review.callback);
                yield;
            }
            if (!alive || closing || suspended || core.blocked || busy (true))
                throw new IOError.BUSY (_ ("Recovery is busy or paused. Please retry."));
            var plan = new LayoutReview (automatic ());
            int64 before = revision;
            foreach (var t in layout_documents ()) {
                string label = str (t.meta, "source_uri") == "" ?
                    t.doc.get_short_name_for_display () : str (t.meta, "display_name");
                plan.tabs.add (new LayoutTab (t.meta, label,
                    t.has_draft (),
                    t.opted_out, t.over_limit (), core.store.limit));
            }
            var filters = core.exclusions ();
            yield core.run (() => plan.inspect (filters, core.store.mounts ()));
            if (!alive || closing || suspended || before != revision || plan.automatic != automatic ())
                throw new IOError.BUSY (_ ("The window changed. Review the layout again."));
            return plan;
        }

        private async bool save_sources (LayoutReview plan, Gee.Set<string> saved_copies) throws Error {
            var all = layout_documents ();
            if (all.size != plan.tabs.size) return false;
            var active = window.get_active_tab ();
            for (int i = 0; i < all.size; i++) {
                var entry = plan.tabs[i];
                if (!entry.dirty || !entry.sourced) continue;
                var t = all[i];
                if (!alive || t.owner != this || t.doc == null ||
                    str (t.meta, "document_id") != str (entry.info, "document_id") ||
                    str (t.meta, "source_uri") != str (entry.info, "source_uri"))
                    return false;
                window.set_active_tab (t.tab);
                yield t.retry (true, true, null, true);
                if (alive && t.saved_and_closed) {
                    saved_copies.add (str (entry.info, "document_id"));
                    continue;
                }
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
            if (all.size != plan.tabs.size) throw new IOError.BUSY (_ ("Tabs changed during save."));
            for (int i = 0; i < all.size; i++) {
                var t = all[i];
                var entry = plan.tabs[i];
                if (str (entry.info, "document_id") != str (t.meta, "document_id"))
                    throw new IOError.BUSY (_ ("Tabs changed during save."));
                if (entry.dirty && !entry.opted_out && entry.kind != Coverage.COVERED)
                    working.keep_previous (entry.info);
                if (entry.kind == Coverage.OMITTED) continue;
                if (entry.kind == Coverage.COVERED) {
                    if (entry.sourced && (t.excluded || t.opted_out))
                        throw new IOError.BUSY (_ ("File coverage is still being checked. Please retry."));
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

            if (plan.automatic && paused_state != null) {
                int64 before = revision;
                yield reclaim (working.record);
                if (revision != before || !automatic ())
                    throw new IOError.BUSY (_ ("The window changed. Review the layout again."));
                s.set_string_member ("window_id", wid);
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
                            plan.verify (filters, store.mounts ());
                            guard.set_error_if_cancelled ();
                        });
                });
                if (alive || (paused_state != null && paused_state.pending)) {
                    if (plan.automatic) lease = held;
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

        internal async void save_named (bool update, Json.Object? selected = null) {
            if (reviewing_layout) {
                // A confirmed save can be waiting for an earlier checkpoint
                // or rechecking coverage before publication. Queue only a
                // fresh Save As, never an update or an earlier confirmation.
                if (!update && named_pending) repeat_save_as = true;
                return;
            }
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
                    repeat_save_as = false;
                    var shown = yield review ();
                    var choice = shown.prompt (window, target != null, ref name, name_taken, core.store.encrypted);
                    name_taken = false;
                    if (!alive || choice == LayoutChoice.CANCEL) return;
                    if (choice == LayoutChoice.REVIEW) { preferences (this, true); continue; }
                    if (choice == LayoutChoice.ENABLE) { prefs.set_boolean ("automatic", true); continue; }
                    named_pending = true;
                    var checked_plan = yield review ();
                    if (!shown.same_coverage (checked_plan) || shown.files != checked_plan.files) continue;
                    if (choice == LayoutChoice.FILES && checked_plan.files > 0) {
                        var saved_copies = new Gee.HashSet<string> ();
                        if (!(yield save_sources (checked_plan, saved_copies))) {
                            if (alive) notice (window, _ ("Layout unchanged. Finish or cancel outstanding file saves before retrying."));
                            return;
                        }
                        checked_plan = yield review ();
                        if (checked_plan.files != 0) throw new IOError.FAILED (_ ("A source still has unsaved changes."));
                        if (!shown.same_coverage (checked_plan, saved_copies)) continue;
                    }
                    if (!checked_plan.automatic && checked_plan.files != 0) continue;
                    try {
                        yield publish_layout (checked_plan, name, target);
                        if (repeat_save_as && alive && !closing && !suspended) {
                            target = null;
                            name = "";
                            continue;
                        }
                        return;
                    } catch (IOError.EXISTS e) {
                        if (target != null) throw e;
                        name_taken = true;
                    } catch (IOError.BUSY e) {
                        yield core.refresh ();
                        if (!alive) return;
                        int answer = ask (window, e.message, {_ ("Review Again"), _ ("Save Session As…"), _ ("Cancel")});
                        if (answer != 0 && answer != 1) return;
                        target = answer == 1 || target == null ? null : core.catalog.lookup (str (target, "session_id"));
                        name = target == null ? "" : str (target, "name");
                    }
                }
            } catch (Error e) { if (alive) notice (window, _ ("Session was not saved. %s").printf (e.message)); }
            finally { named_pending = false; reviewing_layout = false; repeat_save_as = false; }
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
        private void quit_requested () { if (!closing && !reverting) exit_window.begin (); }
        private bool on_event (Gdk.Event event) {
            if (event.type != Gdk.EventType.DELETE) return false;
            if (closing_native || !prefs.get_boolean ("automatic") || suspended || core.blocked) return false;
            quit_requested ();
            return true;
        }
        private void native_close () {
            closing_native = true;
            window.close ();
            Idle.add (() => { closing_native = false; return false; });
        }
        private void stay_open () {
            finalizing = null;
            closing = false;
            if (!alive) return;
            window.sensitive = true;
            window.get_active_view ()?.grab_focus ();
            changed ();
        }

        // Saving starts a new coverage probe, even when the path did not
        // change. Only those probes can extend the normal close grace period.
        private async bool wait_for_saved_checks (Gee.List<Tracked> saved) {
            int64 deadline = get_monotonic_time () + 2500 * TimeSpan.MILLISECOND;
            Gtk.MessageDialog? progress = null;
            bool canceled = false;
            try {
                while (automatic () && !canceled && busy ()) {
                    if (get_monotonic_time () >= deadline) {
                        if (busy (false, saved)) {
                            progress?.hide ();
                            notice (window, _ ("Files saved. Recovery is busy or a document needs attention. Try closing again when it is ready."));
                            return false;
                        }
                        if (progress == null) {
                            progress = new Gtk.MessageDialog (window, Gtk.DialogFlags.MODAL | Gtk.DialogFlags.DESTROY_WITH_PARENT,
                                Gtk.MessageType.INFO, Gtk.ButtonsType.NONE, _ ("Files saved. Checking recovery coverage before closing…"));
                            progress.title = _ ("Checking Recovery");
                            progress.add_button (_ ("_Keep Window Open"), Gtk.ResponseType.CANCEL);
                            progress.response.connect (() => { canceled = true; });
                            progress.show_all ();
                        }
                    }
                    Timeout.add (50, wait_for_saved_checks.callback);
                    yield;
                }
                return automatic () && !canceled;
            } finally { progress?.destroy (); }
        }

        // A native Save and Close would write directly via GtkSourceFile.
        // Save the selected rows first, including the remote version checks.
        // Let Xed finish the original close only after verifying the whole
        // window. Its NO response then discards just the unchecked edits.
        internal async void checked_close (Gtk.Dialog dialog, Gee.ArrayList<Tracked> tabs) {
            if (closing || reverting || restoring || core.moving || !window.sensitive) {
                dialog.response (Gtk.ResponseType.CANCEL);
                return;
            }
            closing = true;
            window.sensitive = false;
            bool saved = false;
            try {
                saved = yield save_listed (tabs, true);
            } finally {
                closing = false;
                if (!window.in_destruction ()) window.sensitive = true;
            }
            if (dialog.get_transient_for () != window) return;
            dialog.response (alive && saved ? Gtk.ResponseType.NO : Gtk.ResponseType.CANCEL);
            if (alive) changed ();
        }

        private async bool save_listed (Gee.ArrayList<Tracked> tabs, bool native_prompt = false) {
            var active = window.get_active_tab ();
            var originals = new Gee.ArrayList<Tracked> ();
            var versions = new Gee.ArrayList<int> ();
            foreach (var d in window.get_documents ()) {
                var t = tracked (d);
                originals.add (t);
                versions.add (t.revision);
            }
            foreach (var t in tabs) {
                int index = originals.index_of (t);
                if (!alive || (!native_prompt && !automatic ()) || t.owner != this || t.doc == null ||
                    !t.doc.get_modified () || index < 0 || versions[index] != t.revision) return false;
                if (native_prompt && (t.probing || t.checking || t.pending_load || t.reattaching)) {
                    notice (window, _ ("A file is still being checked. Try closing again when it is ready."));
                    return false;
                }
                window.set_active_tab (t.tab);
                yield t.retry (true, true, null, true);
                if (!alive || t.owner != this || t.doc == null || t.native_save_failed ||
                    t.doc.get_modified () || t.tab.get_state () != Xed.TabState.STATE_NORMAL) return false;
            }
            // Xed 3.4.3 clears notebook focus history before removing all
            // pages. A page switch during removal can leave a stale entry
            // for the next Ctrl+W. Remove the active page last on Close All.
            if (native_prompt && window.get_data<bool> ("xed-is-closing-all")) {
                var docs = window.get_documents ();
                if (docs != null) window.set_active_tab (Xed.Tab.get_from_document (docs.last ().data));
            } else if (active != null && active.get_parent () != null) window.set_active_tab (active);
            if (!native_prompt && !(yield wait_for_saved_checks (tabs))) return false;
            int index = 0;
            foreach (var d in window.get_documents ()) {
                if (index >= originals.size || originals[index].doc != d ||
                    originals[index].revision != versions[index]) return false;
                index++;
            }
            foreach (var t in tabs)
                if (t.owner != this || t.doc == null || t.doc.get_modified ()) return false;
            return index == originals.size && (native_prompt || dirty_tabs (true).is_empty);
        }

        private async void save_normally () {
            // Never delegate a failed checkpoint to a blanket discard dialog.
            foreach (var t in dirty_tabs (false)) {
                if (!alive || t.owner != this || t.doc == null) return;
                int answer = ask (window, _ ("Save “%s” to a file? The window will stay open.").printf (t.doc.get_short_name_for_display ()), {_ ("_Save"), _ ("S_kip"), _ ("_Cancel")});
                if (answer == 1) continue;
                if (answer != 0 || !alive || t.owner != this) return;
                window.set_active_tab (t.tab);
                yield t.retry (true, true, null, true);
                if (t.native_save_failed) return;
            }
        }

        private async void exit_window () {
            announcing?.cancel ();
            if (suspended || !prefs.get_boolean ("automatic") || core.blocked) { native_close (); return; }
            cancel_timers ();
            closing = true;
            for (int i = 0; i < 100 && alive && busy (); i++) {
                Timeout.add (25, exit_window.callback);
                yield;
            }
            if (!alive) return;
            if (busy () || !automatic ()) {
                stay_open ();
                notice (window, _ ("Recovery is busy or a document needs attention. Finish the operation before closing."));
                return;
            }
            try {
                var uncovered = dirty_tabs (true);
                var guard = new Cancellable ();
                finalizing = guard;
                // Capture before disabling the editor can collapse selections.
                var snap = capture ();
                window.sensitive = false;
                yield persist (snap, uncovered.is_empty ? Checkpoint.CLOSE : Checkpoint.VIEW, guard);
                if (!alive) return;
                guard.set_error_if_cancelled ();
                if (!uncovered.is_empty) {
                    var labels = new Gee.ArrayList<string> ();
                    foreach (var t in uncovered)
                        labels.add (t.doc.get_short_name_for_display ());
                    int choice = ask (window, _ ("Save changes to these documents outside recovery?\n\n%s\n\nClose without Saving discards only the changes listed here.").printf (string.joinv ("\n", labels.to_array ())),
                        {_ ("_Save"), _ ("Close _without Saving"), _ ("_Cancel")});
                    if (!alive) return;
                    if (choice != 0 && choice != 1) { stay_open (); return; }
                    guard.set_error_if_cancelled ();
                    if (choice == 0) {
                        finalizing = null;
                        window.sensitive = true;
                        if (!(yield save_listed (uncovered))) { stay_open (); return; }
                        guard = new Cancellable ();
                        finalizing = guard;
                        snap = capture ();
                        window.sensitive = false;
                        yield persist (snap, Checkpoint.CLOSE, guard);
                    } else if (generation != 0) {
                        var id = auto_id;
                        var expected = generation;
                        Catalog closed = null;
                        yield core.run (() => { closed = core.store.finish_close (id, expected, guard); });
                        var row = closed.lookup (id);
                        generation = row == null ? 0 : num (row, "generation");
                        core.publish (closed);
                    }
                }
                if (!alive) return;
                guard.set_error_if_cancelled ();
                if (busy () || !automatic ()) throw new IOError.BUSY (_ ("The window changed during the checkpoint."));
                finalizing = null;
                window.close_all_tabs ();
                // Drain queued display events before destruction. A new open
                // request can arrive in the meantime.
                window.get_display ().sync ();
                Idle.add (() => {
                    if (!alive) return false;
                    if (window.get_documents () == null) window.destroy ();
                    else stay_open ();
                    return false;
                }, Priority.LOW);
            } catch (Error e) {
                if (!alive) return;
                stay_open ();
                int choice = ask (window, _ ("Could not preserve this window.\n%s").printf (e.message),
                                  {_ ("Retry"), _ ("Save Normally"), _ ("Cancel")});
                if (choice == 0) quit_requested ();
                else if (choice == 1) yield save_normally ();
            }
        }

        private async void revert_one (RevertItem item) throws Error {
            var old = item.tab;
            if (!item.current (this) || old.reattaching)
                throw new IOError.BUSY (_ ("Working document changed during review"));
            if (item.scratch) {
                window.close_tab (old.tab);
                return;
            }

            // Stage a native load. Reverting the only working buffer in place
            // could destroy the draft on a failed or partial read.
            Tracked? candidate = null;
            old.reattaching = true;
            bool detached_here = false;
            try {
                var filters = core.exclusions ();
                yield core.run (() => { item.verify (filters, core.store.mounts ()); });
                if (!alive || !item.current (this))
                    throw new IOError.BUSY (_ ("Working document changed during review"));
                var d = item.info;
                d.set_boolean_member ("modified", true); // Retire the old draft series.
                // Avoid Xed's duplicate-file warning for our own replacement.
                if (old.doc.get_location () != null) {
                    old.doc.get_file ().set_location (null);
                    detached_here = true;
                }
                candidate = load_file (d, null, null, old, item);
                while (alive && candidate.owner == this && candidate.pending_load) {
                    Timeout.add (20, revert_one.callback);
                    yield;
                }
                if (!alive || !item.loaded || candidate.owner != this)
                    throw new IOError.FAILED (_ ("Xed could not reload the file"));
                var loaded = candidate.text ();
                string expected = "";
                filters = core.exclusions ();
                yield core.run (() => { expected = item.verify (filters, core.store.mounts (), loaded); });
                if (!alive || !item.current (this) || candidate.owner != this ||
                    candidate.tab.get_state () != Xed.TabState.STATE_NORMAL ||
                    candidate.doc.get_location ()?.get_uri () != str (d, "source_uri") ||
                    candidate.doc.get_modified () || candidate.text () != expected)
                    throw new IOError.BUSY (_ ("Working document or disk contents changed during reload"));
                old.capture_position (d, candidate.doc);
                candidate.native_loaded (d, null, expected);
                replace_position (old.tab, candidate.tab);
                candidate = null;
                window.close_tab (old.tab);
            } finally {
                old.reattaching = false;
                if (alive && candidate != null && candidate.owner == this && !candidate.doc.get_modified ())
                    window.close_tab (candidate.tab);
                if (alive && detached_here && old.owner == this && old.doc.get_location () == null)
                    old.indicate ("unknown");
            }
        }

        private async void wait_for_revert () throws Error {
            for (int i = 0; i < 100 && alive && busy (); i++) {
                Timeout.add (25, wait_for_revert.callback);
                yield;
            }
            if (!alive || closing || suspended || core.blocked || busy ())
                throw new IOError.BUSY (_ ("Recovery is busy or paused. Please retry."));
        }

        private async void revert_unsaved () {
            if (revert_phase != RevertPhase.IDLE) {
                // The view is editable again during the final checkpoint.
                // Coalesce requests there, never reuse a previous selection.
                if (revert_phase == RevertPhase.CHECKPOINTING) revert_phase = RevertPhase.REQUESTED;
                return;
            }
            do {
                revert_phase = RevertPhase.REVIEWING;
                yield review_revert ();
            } while (revert_phase == RevertPhase.REQUESTED && alive && !closing && !suspended);
            revert_phase = RevertPhase.IDLE;
        }

        private async void review_revert () {
            try {
                yield wait_for_revert ();
                var rows = new Gee.ArrayList<RevertItem> ();
                int number = 0;
                foreach (var doc in window.get_documents ()) {
                    number++;
                    var t = tracked (doc);
                    if (t.has_draft ()) rows.add (new RevertItem (t, number));
                }
                if (rows.is_empty) {
                    notice (window, _ ("There are no unsaved changes in this window."));
                    return;
                }
                var filters = core.exclusions ();
                yield core.run (() => {
                    var mounts = core.store.mounts ();
                    foreach (var item in rows) item.inspect (filters, mounts);
                });
                if (!alive || closing || !confirm_revert (window, rows)) return;
                yield wait_for_revert ();
                var failures = new Gee.ArrayList<string> ();
                revert_phase = RevertPhase.APPLYING;
                window.sensitive = false;
                try {
                    foreach (var item in rows) {
                        if (!alive) return;
                        if (!item.selected) continue;
                        try { yield revert_one (item); }
                        catch (Error e) { failures.add (item.label + " — " + e.message); }
                    }
                } finally {
                    revert_phase = RevertPhase.CHECKPOINTING;
                    if (alive) {
                        window.sensitive = true;
                        window.get_active_view ()?.grab_focus ();
                    }
                }
                // Wait for the new native bases before committing the window.
                yield reconcile ();
                if (alive && !failures.is_empty)
                    notice (window, _ ("These changes could not be reverted.\n%s").printf (string.joinv ("\n", failures.to_array ())));
            } catch (Error e) {
                if (alive && !closing) notice (window, e.message);
            }
        }

        internal Tracked blank () { return tracked (window.create_tab (false).get_document ()); }
        private Tracked load_file (Json.Object d, string? draft, string? original, Tracked? old = null,
                                   RevertItem? revert = null) {
            var file = File.new_for_uri (str (d, "source_uri"));
            string charset = str (d, "encoding");
            unowned Gtk.SourceEncoding? enc = charset == "" ? null : Gtk.SourceEncoding.get_from_charset (charset);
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
                if (revert != null) return; // The caller owns the temporary tab.
                if (old != null) old.reattaching = false;
                if (tab.get_state () == Xed.TabState.STATE_CLOSING) return;
                // The source may have vanished between inspection and Xed's async load.
                Idle.add (() => {
                    if (alive) {
                        if (old == null) {
                            var copy = blank ();
                            copy.apply (d, draft, original, "unreadable");
                            replace_position (tab, copy.tab);
                        }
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
                if (revert != null) {
                    revert.loaded = true;
                    t.pending_load = false;
                    return;
                }
                if (old != null) old.reattaching = false;
                if (!alive || t.owner == null) { return; }
                if (old != null && (old.owner != this || old.revision != old_revision ||
                    (draft == null && old.doc.get_modified () && original != null &&
                     (t.over_limit () || t.text () != original)))) {
                    // An edit or another disk change won the race. Leave the
                    // original detached tab intact until a fresh comparison.
                    t.pending_load = false;
                    window.close_tab (tab);
                    return;
                }
                t.native_loaded (d, draft, original);
                if (old != null && old.owner == this && old.revision == old_revision) {
                    replace_position (old.tab, t.tab);
                    window.close_tab (old.tab);
                }
                changed ();
            });
            return t;
        }
        private void replace_position (Xed.Tab old, Xed.Tab replacement) {
            var book = old.get_parent () as Xed.Notebook;
            if (book != null && replacement.get_parent () == book)
                book.reorder_tab (replacement, book.page_num (old));
            if (window.get_active_tab () == old) window.set_active_tab (replacement);
        }
        internal void reattach (Tracked old, Json.Object d, string? draft, string? original) {
            // Leave the detached version open until the replacement finishes loading.
            if (old.reattaching) return;
            old.reattaching = true;
            if (old.owner == this && old.doc.get_location () != null) old.doc.get_file ().set_location (null);
            load_file (d, draft, original, old);
        }
        private Tracked? restore_tab (RestoreEntry entry, bool append) {
            var d = entry.info;
            var uri = str (d, "source_uri");
            var state = entry.state;
            if (append && uri != "") {
                var source = File.new_for_uri (uri);
                bool shared = false;
                foreach (var doc in window.get_documents ()) {
                    var other = tracked (doc);
                    // Detached tabs retain their URI only in recovery metadata.
                    var location = doc.get_location ();
                    if (str (other.meta, "source_uri") != uri && (location == null || !location.equal (source)))
                        continue;
                    if (entry.draft == null) return null;
                    if (!other.placeholder && !other.pending_load && !other.probing && !other.over_limit () &&
                        same_draft (other.meta, other.original, other.text (), d, entry.original, entry.draft))
                        return null;
                    shared = true;
                }
                if (shared) d.set_boolean_member ("appended_copy", true);
            }
            // Keep both versions detached from each other across restarts,
            // even when the source happens to match the appended text.
            if (flag (d, "appended_copy") && entry.draft != null) {
                var copy = blank ();
                if (state == "clean" || state == "modified" || state == "returned") state = "available";
                copy.apply (d, entry.draft, entry.original, state);
                return copy;
            }
            // An open file in *another* window is handled by Xed itself.
            if (state == "available" || state == "clean" || state == "modified")
                return load_file (d, entry.draft, entry.original);
            var t = blank ();
            t.apply (d, entry.draft, entry.original, state == "returned" ? "available" : state);
            return t;
        }

        private Gtk.Box? summary_box () {
            Gtk.Widget? child = window.get_child ();
            if (child is Gtk.Overlay) child = ((Gtk.Overlay) child).get_child ();
            return child as Gtk.Box;
        }

        // A launch notice is independent of automatic resume. In particular
        // an explicit file request must never enter the restore path.
        private async void launch_summary (Json.Object? restored, string text = "", string? details = null,
                                           bool offer_revert = false) {
            var waiting = core.waiting;
            core.waiting = null;
            if (!automatic () || closing || summary_box () == null) return;
            if (waiting == null || !waiting.has_others (restored) || core.moving) {
                show_summary (text, details, offer_revert);
                return;
            }
            var store = core.store;
            var guard = new Cancellable ();
            announcing = guard;
            string message = text;
            try {
                Catalog updated = null;
                int windows = 0;
                yield core.run (() => { updated = store.announce (waiting, restored, guard, out windows); });
                if (store != core.store) return;
                core.publish (updated);
                if (windows > 0) {
                    if (message != "") message += "\n";
                    message += dngettext (SCHEMA, "%d other window has unsaved work.",
                        "%d other windows have unsaved work.", windows).printf (windows);
                }
            } catch (IOError.CANCELLED e) { /* Closing or changing recovery settings. */ }
              catch (Error e) {
                if (alive && !closing) notice (window, _ ("Could not check for other unsaved windows. %s").printf (e.message));
            } finally { announcing = null; }
            if (alive && !closing && message != "") show_summary (message, details, offer_revert);
        }

        internal void show_summary (string text, string? details = null, bool offer_revert = false) {
            if (summary_bar != null) { summary_bar.destroy (); summary_bar = null; }
            if (text == "") return;
            var box = summary_box ();
            if (box == null) return;
            var bar = new Gtk.InfoBar ();
            summary_bar = bar;
            bar.show_close_button = true;
            var label = new Gtk.Label (text);
            label.wrap = true;
            label.wrap_mode = Pango.WrapMode.WORD_CHAR;
            label.tooltip_text = text;
            label.xalign = 0;
            // GtkInfoBar gives every action the width of its widest button.
            // At the default window size three actions can squeeze the message
            // into one character per line and leave no room for the notebook.
            var content = (Gtk.Box) bar.get_content_area ();
            if (offer_revert || details != null) content.orientation = Gtk.Orientation.VERTICAL;
            content.pack_start (label, true, true);
            var actions = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
            content.pack_start (actions, false, false);
            var manage = new Gtk.Button.with_mnemonic (_ ("_Manage Sessions…"));
            manage.clicked.connect (() => manage_sessions (this));
            actions.pack_start (manage, false, false);
            if (offer_revert) {
                var revert = new Gtk.Button.with_mnemonic (_ ("Revert _Unsaved Files…"));
                revert.clicked.connect (() => revert_unsaved.begin ());
                actions.pack_start (revert, false, false);
            }
            if (details != null) {
                var more = new Gtk.Button.with_label (_ ("Details"));
                more.clicked.connect (() => notice (window, details));
                actions.pack_start (more, false, false);
            }
            bar.response.connect (() => {
                bar.destroy ();
                summary_bar = null;
                window.get_active_view ()?.grab_focus ();
            });
            box.pack_start (bar, false, false);
            box.reorder_child (bar, 2);
            bar.show_all ();
        }

        private void populate (RestorePlan plan, bool append, Xed.Tab? starter,
                               Json.Object? working, Lease? held) {
            var s = plan.snapshot.record;
            if (working != null) {
                paused_state = null;
                lease = held;
                wid = str (working, "window_id");
                auto_id = str (working, "session_id");
                generation = num (working, "generation");
                custom_title = str (working, "name");
                opened = str (working, "opened_from");
                current_session_id = str (working, "current_session_id");
            } else if (!append && named (s)) {
                current_session_id = opened = str (s, "session_id");
            }
            Tracked? active = null;
            foreach (var entry in plan.entries) {
                var t = restore_tab (entry, append);
                if (t == null) plan.duplicates++;
                else if (active == null || entry == plan.active) active = t;
            }
            if (active != null) {
                window.set_active_tab (active.tab);
                if (starter != null && starter.get_document ().is_untouched () && starter != active.tab)
                    window.close_tab (starter);
            }
            changed ();
        }

        internal async void open_session (Json.Object? selected, bool append, bool separate = false) {
            if (restoring || closing || suspended || core.moving || core.blocked ||
                (paused_state != null && paused_state.pending)) {
                if (selected != null && alive && !closing)
                    show_summary (_ ("Recovery is busy or paused. Retry the session request when ready."));
                return;
            }
            bool launch = selected == null;
            Json.Object? restored = null;
            var starter = !append && untouched () ? window.get_active_tab () : null;
            var store = core.store;
            string request = launch ? "" : str (selected, "session_id");
            Route? route = null;
            RestorePlan? plan = null;
            Lease? held = null;
            Catalog? updated = null;
            Snapshot? fresh = null;
            bool saved = false;
            int64 before = revision;
            var guard = new Cancellable ();
            accepting_launch = launch;
            accepting = guard;
            restoring = true;
            try {
                // A checkpoint can start while the manager is open. Hold
                // this request once, using the normal restore cancellation
                // and timer rules, rather than silently losing the action.
                int64 deadline = get_monotonic_time () + 2500 * TimeSpan.MILLISECOND;
                while ((writing || forgetting_tab) && alive && !guard.is_cancelled () && get_monotonic_time () < deadline) {
                    Timeout.add (25, open_session.callback);
                    yield;
                }
                if (!alive || closing || guard.is_cancelled ()) return;
                if (writing || forgetting_tab || core.moving || store != core.store || named_pending)
                    throw new IOError.BUSY (_ ("A checkpoint or update is still running. Retry from Manage Sessions."));
                Json.Object? target = selected;
                if (!append) {
                    yield core.run (() => { route = store.route (request); });
                    if (!alive || guard.is_cancelled () || route.target == null) return;
                    if (named (route.target)) include_local_owners (this, route);
                    if (!route.owners.is_empty) { activate_owner (this, route); return; }
                    if (route.pending != null) {
                        int choice = offer_work (window, route);
                        if (!alive || (choice != 0 && choice != 1)) return;
                        saved = choice == 1;
                    }
                    target = route.selected (saved);
                }
                var filters = core.exclusions ();
                yield core.run (() => { plan = new RestorePlan (store, target, filters, append); });
                if (!alive || closing || store != core.store || core.moving || suspended || guard.is_cancelled ()) return;
                if (launch && (!startup || !automatic () || !untouched () || starter != window.get_active_tab ())) return;
                if (!plan.snapshot.recovery_notes.is_empty)
                    notice (window, _ ("Damaged recovery data. Opening a copy and keeping the saved session.\n%s").printf (string.joinv ("\n", plan.snapshot.recovery_notes.to_array ())));
                if (!alive || guard.is_cancelled ()) return;
                if (plan.entries.is_empty) {
                    if (launch) restored = target;
                    else show_summary (plan.summary (), plan.details (), plan.edits + plan.drafts > 0);
                    return;
                }
                if (!append && !launch && (starter == null || !untouched () ||
                    starter != window.get_active_tab () || lease != null)) separate = true;
                if (plan.reserve) {
                    if (!named (target) && !automatic ())
                        throw new IOError.FAILED (_ ("Enable automatic recovery before resuming a working set."));
                    fresh = plan.partial;
                    if (named (target) && automatic ()) {
                        // Allocate independently of the blank caller. An edit
                        // during publication can force a separate destination.
                        fresh = new Snapshot (session (uuid ()));
                    }
                    yield core.run (() => { updated = store.accept (route, saved, fresh, out held, guard); });
                    accepting = null;
                    if (!alive || store != core.store) return;
                    core.publish (updated);
                }
                if (!alive || closing) return;
                if (starter != null && (before != revision || !untouched () || starter != window.get_active_tab ())) {
                    if (launch) return;
                    separate = true;
                }
                var dest = this;
                if (separate) {
                    var other = ((Xed.App) window.application).create_window (window.get_screen ());
                    other.show ();
                    dest = other.get_data<SessionSaverWindow> ("sessionsaver-owner");
                    starter = null;
                }
                Json.Object? working = null;
                if (held != null) working = updated.lookup (str (fresh == null ? target : fresh.record, "session_id"));
                dest.populate (plan, append, starter, working, held);
                if (launch) restored = target;
                else dest.show_summary (plan.summary (append), plan.details (), plan.edits + plan.drafts > 0);
            } catch (IOError.CANCELLED e) { /* Startup was superseded or recovery settings changed. */ }
              catch (Error e) { if (alive) notice (window, _ ("Cannot open session. %s").printf (e.message)); }
            finally {
                accepting = null;
                accepting_launch = false;
                restoring = false;
                if (launch) {
                    if (restored == null) launch_summary.begin (null);
                    else launch_summary.begin (restored, plan.summary (), plan.details (), plan.edits + plan.drafts > 0);
                }
                if (checkpoint_deferred) {
                    // Cancel and opening elsewhere can leave this window
                    // unchanged, with pre-existing edits still due on disk.
                    checkpoint_deferred = false;
                    checkpoint.begin ();
                } else if (before != revision) schedule_checkpoint ();
            }
        }
    }
}

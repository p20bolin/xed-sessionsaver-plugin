// SPDX-FileCopyrightText: 2021-2022 Nicola Tudino
// SPDX-FileCopyrightText: 2026 Peter Bolin
// SPDX-License-Identifier: GPL-3.0-only
// Based on SessionSaver and Restore Tabs. Modified since 2026 in this fork.

namespace SessionSaverPlugin {

    internal delegate void Work () throws Error;

    // A folder grant has a random ID and an exact desktop connection root.
    // Keep save consent in memory only. The worker checks the cancellation
    // token after its final read, including retries without a backup.
    internal class RemoteConsent : Object {
        public Cancellable guard = new Cancellable ();
        public bool confirmed;
    }

    // One FIFO for disk work. Only GTK-side continuations publish worker results.
    internal class Coordinator : Object {
        public Settings settings = new Settings (SCHEMA);
        public Store store;
        public Catalog catalog = new Catalog (2);
        public bool first;
        public bool plain;
        public WaitingNotice? waiting;
        public bool ready;
        public bool moving;
        public bool incompatible;
        public bool locked;
        public bool prompting;
        public bool blocked { get { return locked || incompatible; } }
        public string? problem;
        public signal void refreshed ();
        public signal void mount_policy_changed ();
        public signal void initialized ();
        private VolumeMonitor? monitor;
        private Gee.HashMap<string,RemoteConsent> consents = new Gee.HashMap<string,RemoteConsent> ();

        public RemoteConsent remote_consent (string id) {
            if (monitor == null) {
                monitor = VolumeMonitor.get ();
                monitor.mount_removed.connect (connection_changed);
                monitor.mount_added.connect (connection_changed);
            }
            if (!consents.has_key (id)) consents[id] = new RemoteConsent ();
            return consents[id];
        }
        private void connection_changed (GLib.Mount mount) {
            var root = mount.get_root ().get_uri ();
            if (!root.has_suffix ("/")) root += "/";
            forget_connection (root);
        }
        private void forget_connection (string root) {
            var entries = consents.map_iterator ();
            while (entries.next ()) {
                if (!Remote.matches (entries.get_key (), root)) continue;
                entries.get_value ().guard.cancel ();
                entries.unset ();
            }
        }
        public void forget_remote (string id) {
            var root = Remote.connection_root (id);
            if (root != null) forget_connection (root);
        }

        private bool busy;
        private uint maintenance_timer;
        private bool stopped;
        public void stop_maintenance () {
            stopped = true;
            if (maintenance_timer != 0) Source.remove (maintenance_timer);
            maintenance_timer = 0;
        }
        private void schedule_maintenance (uint delay = 3) {
            if (stopped) return;
            if (maintenance_timer != 0) Source.remove (maintenance_timer);
            maintenance_timer = Timeout.add_seconds (delay, () => {
                maintenance_timer = 0;
                // Let startup, saves and moves go first. The store enforces
                // the daily limit even when another process is also running.
                schedule_maintenance (busy || moving ? 60 : 3600);
                if (!busy && !moving && !blocked && problem == null && !catalog.fallback)
                    maintain.begin ();
                return false;
            });
        }
        private async void maintain () {
            var active = store;
            try { yield run (() => active.maintain (now ())); }
            catch (Error e) { /* A skipped pass must never interrupt recovery. */ }
        }
        private Gee.ArrayQueue<Job> pending = new Gee.ArrayQueue<Job> ();
        private class Job : Object {
            public SourceFunc resume;
            public Job (owned SourceFunc callback) { resume = (owned) callback; }
        }
        public async void run (owned Work job) throws Error {
            if (busy) {
                pending.offer (new Job (run.callback));
                yield;
            }
            busy = true;
            Error? failure = null;
            SourceFunc resume = run.callback;
            new Thread<void*> ("xed-recovery", () => {
                try { job (); } catch (Error e) { failure = e; }
                Idle.add ((owned) resume);
                return null;
            });
            yield;
            if (pending.is_empty) busy = false;
            else {
                var next = pending.poll ();
                Idle.add ((owned) next.resume);
            }
            if (failure != null) throw (owned) failure;
        }
        public Coordinator (Xed.App app) {
            var pinned = settings.get_string ("encrypted-directory");
            store = new Store (pinned == "" ? settings.get_string ("directory") : pinned, 2);
            store.require_encryption = pinned != "";
            store.policy = settings;
            store.retention = settings.get_int ("retain");
            first = app.get_main_windows () == null;
            uint8[] args;
            try {
                FileUtils.get_data ("/proc/self/cmdline", out args);
                int argc = 0;
                foreach (uint8 b in args) if (b == 0) argc++;
                Posix.Stat st;
                plain = Posix.fstat (0, out st) == 0 && argc == 1 && !Posix.S_ISFIFO (st.st_mode) && !Posix.S_ISREG (st.st_mode);
            } catch (Error e) { plain = false; }
            initialize.begin ();
        }
        private async void initialize () {
            bool fresh = first;
            Variant legacy = settings.get_value ("sessions");
            string[] uris = {};
            if (SettingsSchemaSource.get_default ().lookup (RESTORE_SCHEMA, true) != null)
                uris = new Settings (RESTORE_SCHEMA).get_strv ("uris");
            string pending_path = settings.get_string ("pending-encrypted-directory");
            if (pending_path != "") {
                // A crash after marking the source moved but before switching
                // preferences must select only the verified encrypted copy.
                bool completed = false;
                try {
                    yield run (() => {
                        private_dir (store.path);
                        private_dir (store.path + "/locks");
                        var guard = new Lease (store.path + "/locks/writer", true);
                        // A missing source volume is not evidence that the
                        // user wanted a new plaintext recovery folder.
                        completed = regular (store.path + "/moved") ||
                            (!regular (store.path + "/catalog.json") && !regular (store.path + "/catalog.previous.json"));
                    });
                    if (completed) {
                        store = new Store (pending_path, 2);
                        store.require_encryption = true;
                        store.policy = settings;
                        store.retention = settings.get_int ("retain");
                        select_encrypted (pending_path);
                    } else settings.set_string ("pending-encrypted-directory", "");
                } catch (Error e) {
                    store.require_encryption = true;
                    locked = true;
                    problem = e.message;
                    ready = true;
                    initialized ();
                    return;
                }
            }
            var excluded = exclusions ();
            try {
                Catalog c = null;
                yield run (() => {
                    if (store.needs_unlock ()) {
                        store.require_encryption = true;
                        if (!settings.get_boolean ("keyring")) return;
                        store.unlock (null);
                    }
                    if (fresh) c = store.read_startup (plain, out waiting);
                    else c = store.read ();
                    if (!flag (c.root, "imported"))
                        c = store.change ((data) => import_legacy (data, legacy, uris, excluded, null, store.limit));
                });
                if (c != null) publish (c);
            } catch (IOError.NOT_SUPPORTED e) {
                incompatible = !store.require_encryption;
                problem = e.message;
            } catch (Error e) { problem = e.message; }
            locked = store.require_encryption && !store.encrypted;
            ready = true;
            initialized ();
            schedule_maintenance ();
        }
        public string[] exclusions () {
            var list = settings.get_strv ("exclude");
            list += store.path;
            return list;
        }
        public void publish (Catalog c) {
            if (num (c.root, "generation") < num (catalog.root, "generation")) return;
            catalog = c;
            refreshed ();
        }
        public async void refresh () throws Error {
            Catalog c = null;
            yield run (() => { c = store.read (); });
            publish (c);
        }
        public async void unlock (string password, bool startup) throws Error {
            Catalog c = null;
            yield run (() => {
                store.unlock (password);
                if (startup) c = store.read_startup (plain, out waiting);
                else c = store.read ();
            });
            locked = false;
            problem = null;
            publish (c);
            schedule_maintenance ();
        }

        public async void choose_encrypted (string path, string password, bool existing, bool launch) throws Error {
            if (!locked || moving) throw new IOError.BUSY (_ ("Recovery changed. Please retry."));
            moving = true;
            try {
                Store fresh = null;
                Catalog result = null;
                WaitingNotice? notice = null;
                yield run (() => {
                    fresh = existing ? store.open_encrypted (path, password) : store.start_encrypted (path, password);
                    if (existing && launch) result = fresh.read_startup (plain, out notice);
                    else result = fresh.read ();
                });
                select_encrypted (path, true);
                store = fresh;
                problem = null;
                locked = false;
                waiting = notice;
                // Generations from different stores are unrelated.
                catalog = result;
                refreshed ();
                schedule_maintenance ();
            } finally { moving = false; }
        }

        private void select_encrypted (string path, bool reset_keyring = false) throws Error {
            var update = new Settings (SCHEMA);
            update.delay ();
            if ((reset_keyring && !update.set_boolean ("keyring", false)) ||
                !update.set_string ("encrypted-directory", path) ||
                !update.set_string ("directory", path) ||
                !update.set_string ("pending-encrypted-directory", ""))
                throw new IOError.FAILED (_ ("Cannot select the verified recovery folder. Restart Xed."));
            update.apply ();
            Settings.sync ();
        }

        public async void move (string path, Xed.App app, string? password = null) throws Error {
            if (locked) throw new IOError.PERMISSION_DENIED (_ ("Unlock recovery first."));
            if (moving) throw new IOError.BUSY (_ ("Recovery storage is moving."));
            moving = true;
            try {
                if (incompatible) {
                    // A trial folder is read-only to this build. Only switch
                    // after initializing and verifying a fresh destination.
                    var fresh = new Store (path, 2);
                    fresh.policy = settings;
                    fresh.retention = store.retention;
                    var old = store.path;
                    Variant saved = settings.get_value ("sessions");
                    string[] uris = {};
                    if (SettingsSchemaSource.get_default ().lookup (RESTORE_SCHEMA, true) != null)
                        uris = new Settings (RESTORE_SCHEMA).get_strv ("uris");
                    var filters = exclusions ();
                    filters += path;
                    Catalog result = null;
                    yield run (() => {
                        if (below (path, old) || below (old, path))
                            throw new IOError.INVALID_ARGUMENT (_ ("Choose a separate empty directory."));
                        private_dir (path);
                        if (Dir.open (path).read_name () != null)
                            throw new IOError.EXISTS (_ ("Choose an empty directory."));
                        fresh.change ((c) => {
                            if (c.root.has_member ("generation")) throw new IOError.EXISTS (_ ("Folder in use."));
                            import_legacy (c, saved, uris, filters, null, fresh.limit);
                        });
                        result = fresh.read ();
                    });
                    store = fresh;
                    problem = null;
                    incompatible = false;
                    settings.set_string ("directory", path);
                    Settings.sync ();
                    publish (result);
                    schedule_maintenance ();
                    return;
                }
                var ids = new Gee.ArrayList<string> ();
                var windows = new Gee.ArrayList<SessionSaverWindow> ();
                foreach (var window in app.get_main_windows ()) {
                    var w = window.get_data<SessionSaverWindow> ("sessionsaver-owner");
                    if (w == null || w.lease == null) continue;
                    windows.add (w);
                    ids.add (w.wid);
                }
                var locks = new Gee.ArrayList<Lease> ();
                Store dest = null;
                bool protect = password != null || store.encrypted;
                yield run (() => {
                    dest = store.migrate (path, ids, locks, password, () => {
                        // Record the handoff only once the destination has
                        // verified, while still holding both writer locks.
                        if (!protect) return;
                        if (!settings.is_writable ("directory") || !settings.is_writable ("encrypted-directory") ||
                            !settings.set_string ("pending-encrypted-directory", path))
                            throw new IOError.FAILED (_ ("Recovery preferences are not writable."));
                        Settings.sync ();
                    });
                });
                if (store == dest) return;
                store = dest;
                for (int i = 0; i < windows.size; i++) windows[i].lease = locks[i];
                if (protect) select_encrypted (path);
                else {
                    settings.set_string ("directory", path);
                    Settings.sync ();
                }
                problem = null;
                schedule_maintenance ();
            } finally { moving = false; }
        }
    }
}

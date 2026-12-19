// SPDX-License-Identifier: GPL-3.0-only
// Based on SessionSaver and Restore Tabs, copyright 2021 Nicola Tudino.

namespace SessionSaverPlugin {

    internal delegate void Work () throws Error;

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
        public string? problem;
        public signal void refreshed ();
        public signal void initialized ();
        private bool busy;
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
            store = new Store (settings.get_string ("directory"), 2);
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
            var excluded = exclusions ();
            try {
                Catalog c = null;
                yield run (() => {
                    if (fresh) c = store.read_startup (plain, out waiting);
                    else c = store.read ();
                    if (!flag (c.root, "imported"))
                        c = store.change ((data) => import_legacy (data, legacy, uris, excluded, null, store.limit));
                });
                publish (c);
            } catch (IOError.NOT_SUPPORTED e) {
                incompatible = true;
                problem = e.message;
            } catch (Error e) { problem = e.message; }
            ready = true;
            initialized ();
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
        public async void move (string path, Xed.App app) throws Error {
            if (moving) throw new IOError.BUSY ("Recovery storage is moving.");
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
                            throw new IOError.INVALID_ARGUMENT ("Choose a separate empty directory.");
                        private_dir (path);
                        if (Dir.open (path).read_name () != null)
                            throw new IOError.EXISTS ("Choose an empty directory.");
                        fresh.change ((c) => {
                            if (c.root.has_member ("generation")) throw new IOError.EXISTS ("Folder in use.");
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
                yield run (() => {
                    dest = store.migrate (path, ids, locks);
                });
                if (store == dest) return;
                store = dest;
                for (int i = 0; i < windows.size; i++) windows[i].lease = locks[i];
                settings.set_string ("directory", path);
                Settings.sync ();
                problem = null;
            } finally { moving = false; }
        }
    }
}

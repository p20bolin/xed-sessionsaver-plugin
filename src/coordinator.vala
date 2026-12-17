// SPDX-License-Identifier: GPL-3.0-only
// Based on SessionSaver and Restore Tabs, copyright 2021 Nicola Tudino.

namespace SessionSaverPlugin {

    internal delegate void Work () throws Error;

    // One FIFO for disk work. Only GTK-side continuations publish worker results.
    internal class Coordinator : Object {
        public Settings settings = new Settings (SCHEMA);
        public Store store;
        public Catalog catalog = new Catalog ();
        public bool first;
        public bool ready;
        public bool moving;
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
            store = new Store (settings.get_string ("directory"));
            store.retention = settings.get_int ("retain");
            uint8[] args;
            try {
                FileUtils.get_data ("/proc/self/cmdline", out args);
                int argc = 0;
                foreach (uint8 b in args) if (b == 0) argc++;
                Posix.Stat st;
                first = Posix.fstat (0, out st) == 0 && argc == 1 && app.get_main_windows () == null && !Posix.S_ISFIFO (st.st_mode) && !Posix.S_ISREG (st.st_mode);
            } catch (Error e) { first = false; }
            initialize.begin ();
        }
        private async void initialize () {
            Variant legacy = settings.get_value ("sessions");
            string[] uris = {};
            if (SettingsSchemaSource.get_default ().lookup (RESTORE_SCHEMA, true) != null)
                uris = new Settings (RESTORE_SCHEMA).get_strv ("uris");
            var excluded = exclusions ();
            try {
                Catalog c = null;
                yield run (() => {
                    c = store.read ();
                    if (!flag (c.root, "imported"))
                        c = store.change ((data) => import_legacy (data, legacy, uris, excluded));
                });
                publish (c);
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

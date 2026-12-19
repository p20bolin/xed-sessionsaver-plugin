// SPDX-License-Identifier: GPL-3.0-only
namespace SessionSaverPlugin {
    // One bounded attempt across the application. The window jobs share
    // the coordinator's disk queue. Late completions cannot answer twice.
    private class ShutdownBatch : Object {
        private Cancellable guard = new Cancellable ();
        private int pending;
        private uint deadline;
        public signal void finished ();

        public void start (Xed.App app, uint milliseconds) {
            deadline = Timeout.add (milliseconds, () => {
                deadline = 0;
                finish ();
                return false;
            }, Priority.HIGH);
            var windows = new Gee.ArrayList<SessionSaverWindow> ();
            foreach (var window in app.get_main_windows ()) {
                var w = window.get_data<SessionSaverWindow> ("sessionsaver-owner");
                if (w != null) windows.add (w);
            }
            pending = windows.size;
            if (pending == 0) finish ();
            foreach (var w in windows)
                w.end_session.begin (guard, (obj, result) => {
                    ((SessionSaverWindow) obj).end_session.end (result);
                    if (--pending == 0) finish ();
                });
        }
        public void cancel () {
            guard.cancel ();
            if (deadline != 0) Source.remove (deadline);
            deadline = 0;
        }
        private void finish () {
            if (guard.is_cancelled ()) return;
            cancel ();
            finished ();
        }
    }

    internal class Lifecycle : Object {
        private const string MANAGER = "org.gnome.SessionManager";
        private const string PATH = "/org/gnome/SessionManager";
        private const string CLIENT = "org.gnome.SessionManager.ClientPrivate";
        private Xed.App app;
        private DBusConnection? bus;
        private string? manager;
        private string? client;
        private uint watch;
        private uint subscription;
        private uint term;
        private bool ending;
        private ShutdownBatch? batch;

        public Lifecycle (Xed.App app) {
            this.app = app;
            // GLib dispatches on the main context, never inside a POSIX handler.
            term = Unix.signal_add (Posix.Signal.TERM, terminate, Priority.HIGH);
            app.query_end.connect (query_end);
            bus = app.get_dbus_connection ();
            // GTK only registers on startup if register-session is enabled.
            // Xed 3.4.3 uses GTK's logout inhibitor but does not register.
            if (bus != null && !app.register_session)
                watch = Bus.watch_name_on_connection (bus, MANAGER, BusNameWatcherFlags.NONE,
                    (conn, name, owner) => { register_client.begin (owner); },
                    () => { disconnect_client (); });
        }
        public void stop () {
            if (term != 0) Source.remove (term);
            app.query_end.disconnect (query_end);
            if (watch != 0) Bus.unwatch_name (watch);
            if (client != null) unregister (manager, client);
            disconnect_client ();
        }
        private void disconnect_client () {
            batch?.cancel ();
            batch = null;
            if (subscription != 0) bus.signal_unsubscribe (subscription);
            subscription = 0;
            manager = null;
            client = null;
            ending = false;
        }
        private void unregister (string owner, string path) {
            bus.call.begin (owner, PATH, MANAGER, "UnregisterClient", new Variant ("(o)", path),
                            null, DBusCallFlags.NO_AUTO_START, 1000);
        }
        private async void register_client (string owner) {
            manager = owner;
            try {
                var reply = yield bus.call (owner, PATH, MANAGER, "RegisterClient",
                    new Variant ("(ss)", "xed-sessionsaver", ""), new VariantType ("(o)"),
                    DBusCallFlags.NO_AUTO_START, 2000);
                string path = reply.get_child_value (0).get_string ();
                if (manager != owner) { unregister (owner, path); return; }
                client = path;
                subscription = bus.signal_subscribe (owner, CLIENT, null, path, null,
                    DBusSignalFlags.NONE, (conn, sender, object_path, iface, name, args) => {
                        if (manager != sender || client != object_path) return;
                        if (name == "CancelEndSession") {
                            ending = false;
                            batch?.cancel ();
                            batch = null;
                        } else if (name == "QueryEndSession" || name == "EndSession") {
                            ending = name == "EndSession";
                            flush (true);
                        } else if (name == "Stop" && ending) app.quit ();
                    });
            } catch (Error e) { /* No compatible session service. Timers and SIGTERM still apply. */ }
        }
        private void query_end () { flush (false); }
        private void flush (bool respond) {
            batch?.cancel ();
            batch = new ShutdownBatch ();
            batch.finished.connect (() => {
                batch = null;
                // Xed owns the inhibitor. Do not remove it or mark tabs clean.
                if (respond && client != null)
                    bus.call.begin (manager, client, CLIENT, "EndSessionResponse", new Variant ("(bs)", true, ""),
                                    null, DBusCallFlags.NO_AUTO_START, 1000);
            });
            batch.start (app, ending ? 1500 : 650);
        }
        private bool terminate () {
            term = 0;
            // Remove the one-shot source before restoring normal SIGTERM
            // delivery, including when there are no eligible windows.
            Idle.add (() => {
                var shutdown = new ShutdownBatch ();
                shutdown.finished.connect (() => { Posix.raise (Posix.Signal.TERM); });
                shutdown.start (app, 1800);
                return false;
            }, Priority.HIGH);
            return false;
        }
    }
}

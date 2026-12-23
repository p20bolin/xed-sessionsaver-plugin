// SPDX-FileCopyrightText: 2026 Peter Bolin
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

    // The two session managers a desktop can run. The calls and signals are
    // the same, under different names. GTK looks for the same two.
    private class SessionClient : Object {
        private Xed.App app;
        private DBusConnection bus;
        private bool xfce;
        private string service;
        private string path;
        private string iface;
        private string client_iface;
        private string? manager;
        private string? client;
        private uint watch;
        private uint subscription;
        private bool ending;
        private ShutdownBatch? batch;

        // Cinnamon, MATE and GNOME share the first set of names.
        public SessionClient (Xed.App app, DBusConnection bus, bool xfce) {
            this.app = app;
            this.bus = bus;
            this.xfce = xfce;
            service = xfce ? "org.xfce.SessionManager" : "org.gnome.SessionManager";
            path = xfce ? "/org/xfce/SessionManager" : "/org/gnome/SessionManager";
            iface = xfce ? "org.xfce.Session.Manager" : service;
            client_iface = xfce ? "org.xfce.Session.Client" : "org.gnome.SessionManager.ClientPrivate";
            watch = Bus.watch_name_on_connection (bus, service, BusNameWatcherFlags.NONE,
                (conn, name, owner) => { register_client.begin (owner); },
                () => { disconnect_client (); });
        }
        public void stop () {
            if (watch != 0) Bus.unwatch_name (watch);
            watch = 0;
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
        private void unregister (string owner, string client_path) {
            bus.call.begin (owner, path, iface, "UnregisterClient", new Variant ("(o)", client_path),
                            null, DBusCallFlags.NO_AUTO_START, 1000);
        }
        private async void register_client (string owner) {
            manager = owner;
            try {
                // Xfce 4.18 builds the client's object path from these strings
                // alone, so two Xed processes need different ones.
                var reply = yield bus.call (owner, path, iface, "RegisterClient",
                    new Variant ("(ss)", "xed-sessionsaver", xfce ? "-%d".printf (Posix.getpid ()) : ""),
                    new VariantType ("(o)"), DBusCallFlags.NO_AUTO_START, 2000);
                string client_path = reply.get_child_value (0).get_string ();
                if (manager != owner) { unregister (owner, client_path); return; }
                client = client_path;
                subscription = bus.signal_subscribe (owner, client_iface, null, client_path, null,
                    DBusSignalFlags.NONE, (conn, sender, object_path, iface, name, args) => {
                        if (manager != sender || client != object_path) return;
                        if (name == "CancelEndSession") {
                            ending = false;
                            batch?.cancel ();
                            batch = null;
                        } else if (name == "QueryEndSession" || name == "EndSession") {
                            ending = name == "EndSession";
                            flush ();
                        } else if (name == "Stop" && ending) app.quit ();
                    });
                if (xfce) never_restart ();
            } catch (Error e) { /* No compatible session service. Timers and SIGTERM still apply. */ }
        }
        // Xfce 4.18 keeps the command line of a registered client in a saved
        // session and runs it at the next login. It can name excluded documents,
        // and resuming work is this plugin's job.
        private void never_restart () {
            var hints = new VariantBuilder (new VariantType ("a{sv}"));
            hints.add ("{sv}", "RestartStyleHint", new Variant.byte (3)); // SmRestartNever
            bus.call.begin (manager, client, client_iface, "SetSmProperties", new Variant ("(a{sv})", hints),
                            null, DBusCallFlags.NO_AUTO_START, 1000);
        }
        private void flush () {
            batch?.cancel ();
            batch = new ShutdownBatch ();
            batch.finished.connect (() => {
                batch = null;
                // Xed owns the inhibitor. Do not remove it or mark tabs clean.
                if (client != null)
                    bus.call.begin (manager, client, client_iface, "EndSessionResponse", new Variant ("(bs)", true, ""),
                                    null, DBusCallFlags.NO_AUTO_START, 1000);
            });
            batch.start (app, ending ? 1500 : 650);
        }
    }

    internal class Lifecycle : Object {
        private Xed.App app;
        private SessionClient[] clients = {};
        private uint term;
        private ShutdownBatch? batch;

        public Lifecycle (Xed.App app) {
            this.app = app;
            // GLib dispatches on the main context, never inside a POSIX handler.
            term = Unix.signal_add (Posix.Signal.TERM, terminate, Priority.HIGH);
            app.query_end.connect (query_end);
            var bus = app.get_dbus_connection ();
            // GTK only registers on startup if register-session is enabled.
            // Xed 3.4.3 uses GTK's logout inhibitor but does not register.
            if (bus != null && !app.register_session)
                clients = { new SessionClient (app, bus, false), new SessionClient (app, bus, true) };
        }
        public void stop () {
            if (term != 0) Source.remove (term);
            app.query_end.disconnect (query_end);
            foreach (var client in clients) client.stop ();
            clients = {};
            batch?.cancel ();
            batch = null;
        }
        private void query_end () {
            batch?.cancel ();
            batch = new ShutdownBatch ();
            batch.finished.connect (() => { batch = null; });
            batch.start (app, 650);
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

// SPDX-FileCopyrightText: 2026 Peter Bolin
// SPDX-License-Identifier: GPL-3.0-only
namespace SessionSaverPlugin {
    [Compact]
    [CCode (cname="RecoveryKey", cheader_filename="src/protection.h", cprefix="recovery_key_", free_function="recovery_key_free")]
    internal class RecoveryKey {
        [CCode (cname="recovery_key_new")]
        public RecoveryKey () throws GLib.Error;
        public GLib.Bytes wrap (string password) throws GLib.Error;
        public static RecoveryKey unlock (GLib.Bytes header, string? password) throws GLib.Error;
        public GLib.Bytes seal (string name, string text) throws GLib.Error;
        public string open (string name, GLib.Bytes data) throws GLib.Error;
        public static void remember (GLib.Bytes header, string password) throws GLib.Error;
        public static void forget (GLib.Bytes header) throws GLib.Error;
    }
    [CCode (cname="recovery_wipe", cheader_filename="src/protection.h")]
    internal void wipe_password (string text);
}

// SPDX-FileCopyrightText: 2026 Peter Bolin
// SPDX-License-Identifier: GPL-3.0-only
namespace SessionSaverPlugin {
    // Cryptomator's Linux FUSE adapter has no stable filesystem UUID. The
    // mount ID is only for the selection dialog and the open descriptors.
    // Across unlocks we require a random ID stored inside the vault.
    internal class VaultMount : Object {
        public const string MARKER = ".xed-recovery-id";
        public const string OFFER = "new-vault:";
        public const string PREFIX = "vault:";

        public static bool supported (Mount.Entry entry) {
            string fs = entry.fs_type () ?? "";
            string owner = "user_id=" + ((uint) Posix.getuid ()).to_string ();
            return (fs == "fuse.fuse-nio-adapter" || fs == "fuse.cryptomator") &&
                entry.fs_root () == "/" && entry.mount_id () > 0 && !entry.network () &&
                owner in (entry.options () ?? "").split (",");
        }
        public static string offer (Mount.Entry entry) {
            return OFFER + entry.fs_type () + ":" + entry.mount_id ().to_string ();
        }
        public static int mount_id (int fd) throws Error {
            string info;
            FileUtils.get_contents ("/proc/self/fdinfo/%d".printf (fd), out info);
            foreach (var line in info.split ("\n"))
                if (line.has_prefix ("mnt_id:")) return int.parse (line.substring (7).strip ());
            return -1;
        }
        private static void verify (int fd, Mount.Entry entry) throws Error {
            if (mount_id (fd) != entry.mount_id ())
                throw new IOError.BUSY ("The vault mount changed. Unlock it and try again.");
        }
        // Called on the storage worker. Never create an ID while inspecting
        // a document, listing mounts, restoring or retrying a missing source.
        public static string identity (Mount.Entry entry, bool create = false) throws Error {
            int dir = Posix.open (entry.target (), Posix.O_RDONLY | Posix.O_DIRECTORY |
                                  Posix.O_NOFOLLOW | Posix.O_CLOEXEC);
            if (dir < 0) throw new IOError.FAILED ("Cannot open the unlocked vault.");
            int fd = -1;
            string? fresh = null;
            try {
                verify (dir, entry);
                int flags = Posix.O_CLOEXEC | Posix.O_NOFOLLOW | Posix.O_NONBLOCK;
                fd = Posix.openat (dir, MARKER, flags | Posix.O_RDONLY);
                if (fd < 0 && Posix.errno == Posix.ENOENT && create) {
                    fresh = uuid ();
                    fd = Posix.openat (dir, MARKER, flags | Posix.O_WRONLY | Posix.O_CREAT | Posix.O_EXCL, 0600);
                    if (fd < 0) throw new IOError.FAILED ("Cannot create the vault identifier.");
                    bool ok = Posix.write (fd, fresh.data, fresh.length) == fresh.length && Posix.fsync (fd) == 0;
                    int result = Posix.close (fd);
                    fd = -1;
                    if (!ok || result != 0) throw new IOError.FAILED ("Cannot save the vault identifier.");
                    fd = Posix.openat (dir, MARKER, flags | Posix.O_RDONLY);
                }
                if (fd < 0) throw new IOError.FAILED ("Cannot read the vault identifier.");
                verify (fd, entry);
                Posix.Stat st;
                uint8[] bytes = new uint8[37];
                if (Posix.fstat (fd, out st) != 0 || !Posix.S_ISREG (st.st_mode) || st.st_size != 36 ||
                    Posix.read (fd, bytes, 37) != 36 || !Uuid.string_is_valid ((string) bytes) ||
                    (fresh != null && (string) bytes != fresh))
                    throw new IOError.INVALID_DATA ("Invalid .xed-recovery-id. Expected a 36-character UUID " +
                                                    "with no trailing newline. The file was left in place.");
                return PREFIX + entry.fs_type () + ":" + (string) bytes;
            } finally {
                if (fd >= 0) Posix.close (fd);
                Posix.close (dir);
            }
        }
    }
}

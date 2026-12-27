// SPDX-FileCopyrightText: 2026 Peter Bolin
// SPDX-License-Identifier: GPL-3.0-only
namespace SessionSaverPlugin {
    internal Bytes private_bytes (string file) throws Error {
        if (!regular (file)) throw new IOError.NOT_FOUND (_ ("Recovery record is missing."));
        // Vala arrays have signed int lengths. Reject oversized input before
        // GLib allocates it or a gsize can be narrowed to an array length.
        Posix.Stat st;
        if (Posix.lstat (file, out st) != 0 || st.st_size > int.MAX ||
            (file.has_suffix ("/key.header") && st.st_size > 256))
            throw new IOError.INVALID_DATA (_ ("Invalid recovery record size."));
        uint8[] data;
        FileUtils.get_data (file, out data);
        return new Bytes.take ((owned) data);
    }

    internal void durable_bytes (string file, Bytes data) throws Error {
        regular (file);
        FileUtils.set_contents_full (file, (string) data.get_data (), (ssize_t) data.get_size (),
            FileSetContentsFlags.CONSISTENT | FileSetContentsFlags.DURABLE, 0600);
        if (!regular (file)) throw new IOError.FAILED (_ ("Cannot verify recovery file permissions."));
    }

    // The worker owns the key. The only serialized copy is password-wrapped.
    internal class Vault : Object {
        public Bytes header { get; private set; }
        private RecoveryKey key;

        public Vault.create (string password) throws Error {
            key = new RecoveryKey ();
            header = rewrap (password);
        }

        public Vault.unlock (Bytes header, string? password) throws Error {
            key = RecoveryKey.unlock (header, password);
            this.header = header;
        }

        public Bytes rewrap (string password) throws Error {
            var wrapped = key.wrap (password);
            var check = RecoveryKey.unlock (wrapped, password);
            // Verify the new wrapper against the existing data key before
            // making the replacement visible, even for an empty store.
            check.open ("verify", key.seal ("verify", "verified"));
            return wrapped;
        }

        public void write (string file, string text) throws Error {
            durable_bytes (file, key.seal (Path.get_basename (file), text));
        }

        public string read (string file) throws Error {
            return open_record (file, private_bytes (file));
        }

        public string open_record (string file, Bytes data) throws Error {
            return key.open (Path.get_basename (file), data);
        }
    }
}

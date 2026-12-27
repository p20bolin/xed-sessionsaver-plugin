// SPDX-FileCopyrightText: 2026 Peter Bolin
// SPDX-License-Identifier: GPL-3.0-only
namespace SessionSaverPlugin {
    // Plan one exact location before asking for consent. A failed write must
    // never silently retry somewhere other than the location the user saw.
    internal class MergeExport : Object {
        public string folder { get; private set; }
        public bool decrypted { get; private set; }
        private Gee.Map<string,string> hashes = new Gee.HashMap<string,string> ();
        private Posix.Stat created;

        public MergeExport (Store store, string? runtime, string cache) throws Error {
            decrypted = store.require_encryption;
            if (!decrypted) {
                folder = store.path + "/merge-" + uuid ();
                return;
            }
            string parent = Path.build_filename (cache, "xed", "merge");
            Posix.Stat st;
            if (runtime != null && Posix.lstat (runtime, out st) == 0 &&
                !below (runtime, store.path) && Posix.access (runtime, Posix.W_OK | Posix.X_OK) == 0) {
                try {
                    private_dir (runtime);
                    parent = runtime;
                } catch (Error e) { /* Use the cache if the runtime directory is unsafe. */ }
            }
            if (!Path.is_absolute (parent) || Filename.canonicalize (parent) != parent ||
                below (parent, store.path) || resolved_path (parent) != parent)
                throw new IOError.PERMISSION_DENIED (_ ("No safe merge location outside recovery storage."));
            folder = parent + "/xed-merge-" + uuid ();
        }

        private void write (string file, string contents) throws Error {
            durable (file, contents);
            if (decrypted) hashes[file] = digest (contents);
        }

        public void save (Json.Object doc, string? original, string draft, string? current) throws Error {
            private_dir (Path.get_dirname (folder));
            if (Posix.mkdir (folder, 0700) != 0 || Posix.lstat (folder, out created) != 0)
                throw new IOError.FAILED (_ ("Cannot create the merge folder at %s"), folder);
            private_dir (folder);
            string name = Path.get_basename (str (doc, "display_name"));
            if (name.length > 200 || name == "/") name = "document";
            string prefix = folder + "/" + name;
            try {
                if (original != null) write (prefix + ".base", original);
                write (prefix + ".recovered", draft);
                if (current != null) write (prefix + ".current", current);
            } catch (Error e) {
                if (decrypted) cleanup ();
                throw e;
            }
        }

        // The external editor may have saved a merge into one of these files.
        // Never recurse or remove a file whose original contents cannot be verified.
        public void cleanup () throws Error {
            Posix.Stat st;
            if (Posix.lstat (folder, out st) != 0 || !decrypted || st.st_dev != created.st_dev ||
                st.st_ino != created.st_ino || !Posix.S_ISDIR (st.st_mode))
                throw new IOError.FAILED (_ ("Cannot verify the merge folder. Check %s"), folder);
            private_dir (folder);
            foreach (var file in hashes.keys) {
                try {
                    if (!regular (file)) continue;
                    var data = private_bytes (file);
                    if (Checksum.compute_for_bytes (ChecksumType.SHA256, data) == hashes[file])
                        FileUtils.unlink (file);
                } catch (Error e) { /* Keep unverifiable files and report the folder below. */ }
            }
            if (Posix.rmdir (folder) != 0)
                throw new IOError.FAILED (_ ("Some files remain. Check for edits or other files in %s"), folder);
        }
    }
}

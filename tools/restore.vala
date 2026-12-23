// SPDX-FileCopyrightText: 2026 Peter Bolin
// SPDX-License-Identifier: GPL-3.0-only
using SessionSaverPlugin;

// Verify the original in place, without acquiring or creating any locks there.
// Keep fingerprints of the verified ciphertext across the confirmation prompt.
private class RestorePlan : Object {
    private string source;
    private string destination;
    private Posix.Stat original;
    private bool exists;
    private Vault vault;
    private Gee.Map<string,string> files = new Gee.HashMap<string,string> ();
    private Gee.Map<string,string> objects = new Gee.HashMap<string,string> ();
    public int warnings { get; private set; }
    public bool permissions_dropped { get; private set; }

    public RestorePlan (string source, string destination) throws Error {
        require_user (Posix.geteuid ());
        this.source = source;
        this.destination = destination;
        if (below (destination, source) || below (source, destination) ||
            resolved_path (source) != source || resolved_path (destination) != destination)
            throw new IOError.INVALID_ARGUMENT ("Use separate folders without symbolic links.");
        private_dir (source, false);
        if (!regular (source + "/moved"))
            throw new IOError.NOT_FOUND ("Retirement marker missing. Choose the old, moved-from folder.");
        var marker = private_bytes (source + "/moved");
        if (marker.compare (new Bytes ("incomplete".data)) == 0)
            throw new IOError.CLOSED ("This copy is incomplete. Use the original folder.");
        if (!regular (source + "/key.header"))
            throw new IOError.NOT_FOUND ("Missing key.header. Only encrypted stores can be restored.");
        if (!FileUtils.test (Path.get_dirname (destination), FileTest.IS_DIR))
            throw new IOError.NOT_FOUND ("Create the destination's parent folder first.");
        exists = Posix.lstat (destination, out original) == 0;
        check_destination ();
    }

    private void check_destination () throws Error {
        Posix.Stat st;
        bool present = Posix.lstat (destination, out st) == 0;
        if (present != exists || (!present && Posix.errno != Posix.ENOENT) ||
            (present && (st.st_dev != original.st_dev || st.st_ino != original.st_ino)) ||
            resolved_path (destination) != destination)
            throw new IOError.BUSY ("The destination changed. Check the folder and retry.");
        if (present) {
            private_dir (destination, false);
            if (Dir.open (destination).read_name () != null)
                throw new IOError.EXISTS ("Choose a new or empty private destination.");
        } else {
            // Check every existing parent. Only the last folder may be absent.
            try { private_dir (destination, false); }
            catch (IOError.NOT_FOUND e) { /* publish () creates it. */ }
        }
        if (Posix.access (present ? destination : Path.get_dirname (destination), Posix.W_OK | Posix.X_OK) != 0)
            throw new IOError.PERMISSION_DENIED ("Cannot write to the destination. Choose a folder you can write to.");
    }

    private static string fingerprint (Bytes data) {
        return Checksum.compute_for_bytes (ChecksumType.SHA256, data);
    }

    private void warn (string what, string reason) {
        stderr.printf ("Warning: %s: %s\n", what, reason);
        warnings++;
    }

    // A failing disk can refuse one record and still return the others.
    // Unsafe permissions and links stop the restore.
    private Bytes? read (string name, string? missing) throws Error {
        try {
            return private_bytes (source + "/" + name);
        } catch (IOError.PERMISSION_DENIED e) { throw e; }
        catch (IOError.NOT_FOUND e) {
            if (missing != null) warn (name, missing);
        } catch (Error e) {
            warn (name, "cannot be read");
        }
        return null;
    }

    private void catalog (string name) throws Error {
        var data = read (name, name == "catalog.json" ? "missing. Only the previous snapshot can be used." : null);
        if (data == null) return;
        Catalog c;
        try {
            c = Store.decode_catalog (vault.open_record (name, data), 2);
        } catch (IOError.NOT_SUPPORTED e) { throw e; }
        catch (Error e) {
            warn (name, "authentication or catalog validation failed. Skipping this catalog.");
            return;
        }
        files[name] = fingerprint (data);
        var refs = Store.references (c);
        foreach (var id in refs.keys) {
            if (!Uuid.string_is_valid (id))
                throw new IOError.INVALID_DATA ("Invalid recovery object ID.");
            if (objects.has_key (id) && objects[id] != refs[id])
                throw new IOError.INVALID_DATA ("Conflicting checksums for the same recovery object.");
            objects[id] = refs[id];
        }
    }

    private void check_source () throws Error {
        private_dir (source, false);
        if (FileUtils.test (source + "/objects", FileTest.EXISTS | FileTest.IS_SYMLINK))
            private_dir (source + "/objects", false);
    }

    public void verify (string password) throws Error {
        check_source ();
        var header = private_bytes (source + "/key.header");
        vault = new Vault.unlock (header, password);
        var marker = private_bytes (source + "/moved");
        try {
            if (!Path.is_absolute (vault.open_record ("moved", marker)))
                throw new IOError.INVALID_DATA ("Invalid destination.");
        } catch (IOError.INVALID_DATA e) {
            throw new IOError.INVALID_DATA ("Retirement marker authentication failed. Use a verified backup.");
        }
        files["moved"] = fingerprint (marker);
        files["key.header"] = fingerprint (header);
        catalog ("catalog.json");
        catalog ("catalog.previous.json");
        if (!files.has_key ("catalog.json") && !files.has_key ("catalog.previous.json"))
            throw new IOError.INVALID_DATA ("No usable catalog. Try another backup.");
        foreach (var id in objects.keys) {
            string name = "objects/" + id;
            var data = read (name, "missing");
            if (data == null) continue;
            try {
                if (digest (vault.open_record (name, data)) != objects[id]) {
                    warn (name, "checksum mismatch");
                    continue;
                }
            } catch (IOError.INVALID_DATA e) {
                warn (name, "authentication failed");
                continue;
            }
            files[name] = fingerprint (data);
        }
    }

    // Permissions withdrawn after the move must not return with the snapshot.
    // Any other catalog is copied unchanged, like every other record.
    private void copy (string name, Bytes data) throws Error {
        string file = destination + "/" + name;
        if (name.has_prefix ("catalog.")) {
            var c = Store.decode_catalog (vault.open_record (name, data), 2);
            if (Store.drop_permissions (c)) {
                string text = Store.serialize (c);
                vault.write (file, text);
                if (vault.read (file) != text)
                    throw new IOError.FAILED ("Could not verify the restored copy.");
                permissions_dropped = true;
                return;
            }
        }
        durable_bytes (file, data);
        if (private_bytes (file).compare (data) != 0)
            throw new IOError.FAILED ("Could not verify the restored copy.");
    }

    // Copy in place, as Xed does when it moves a store. Xed refuses the folder
    // while its marker says "incomplete", even after a crash or power loss.
    public void publish (string password) throws Error {
        check_destination ();
        check_source ();
        if (!exists) {
            // An explicit mode also clears a setgid bit inherited from the parent.
            if (Posix.mkdir (destination, 0700) != 0 || Posix.chmod (destination, 0700) != 0 ||
                Posix.lstat (destination, out original) != 0)
                throw new IOError.FAILED ("Cannot create the destination folder.");
        }
        try {
            private_dir (destination, false);
            durable (destination + "/moved", "incomplete");
            private_dir (destination + "/objects");
            foreach (var name in files.keys) {
                check_interrupted ();
                var data = private_bytes (source + "/" + name);
                if (fingerprint (data) != files[name])
                    throw new IOError.BUSY ("The old store changed. Check it and retry.");
                if (name != "moved") copy (name, data);
            }
            check_copy ();
            if (Posix.unlink (destination + "/moved") != 0)
                throw new IOError.FAILED ("Cannot finish the copy.");
            // Use Xed's exact open path, including fallback to the previous catalog.
            new Store (source, 2).open_encrypted (destination, password);
            check_interrupted ();
        } catch (Error e) {
            if (!discard ()) stderr.printf ("Check for leftover encrypted files in %s\n", destination);
            throw e;
        }
        // A new folder's own entry is stored in its parent.
        if (!sync_dir (destination) || (!exists && !sync_dir (Path.get_dirname (destination))))
            stderr.printf ("Warning: the copy exists but could not be synced. Keep the original.\n");
    }

    private static bool sync_dir (string path) {
        int fd = Posix.open (path, Posix.O_RDONLY | Posix.O_DIRECTORY | Posix.O_NOFOLLOW);
        bool synced = fd >= 0 && Posix.fsync (fd) == 0;
        if (fd >= 0) Posix.close (fd);
        return synced;
    }

    private void check_copy () throws Error {
        Posix.Stat st;
        if (Posix.lstat (destination, out st) != 0 || !Posix.S_ISDIR (st.st_mode) ||
            st.st_dev != original.st_dev || st.st_ino != original.st_ino)
            throw new IOError.BUSY ("The destination changed. Check the folder and retry.");
        foreach (var name in new string[] {"objects", "locks"}) {
            if (FileUtils.test (destination + "/" + name, FileTest.IS_SYMLINK))
                throw new IOError.BUSY ("Unsafe link in the destination.");
        }
    }

    // The destination was empty, so remove only the names written above. Xed
    // cannot open a store without its header. Remove that first and the marker last.
    private bool discard () {
        try { check_copy (); }
        catch (Error e) { return false; }
        Posix.unlink (destination + "/key.header");
        foreach (var name in files.keys)
            if (name != "moved") Posix.unlink (destination + "/" + name);
        Posix.unlink (destination + "/locks/writer");
        foreach (var name in new string[] {"objects", "locks", "staging"}) Posix.rmdir (destination + "/" + name);
        Posix.unlink (destination + "/moved");
        if (!exists) return Posix.rmdir (destination) == 0;
        try { return Dir.open (destination).read_name () == null; }
        catch (Error e) { return false; }
    }
}

// Signal handlers may only use atomic access.
private static int stopped = 0;

// Finish the current file, then let publish () remove the partial copy.
private void stop_copy (int signo) {
    AtomicInt.set (ref stopped, signo);
}

private void check_interrupted () throws Error {
    if (AtomicInt.get (ref stopped) != 0) throw new IOError.CANCELLED ("Interrupted. No copy was made.");
}

private static Posix.termios saved;

// Restore terminal echo even when the user cancels at the password prompt.
private void interrupted (int signo) {
    Posix.tcsetattr (0, Posix.TCSANOW, saved);
    Posix._exit (128 + signo);
}

private string prompt_password () throws Error {
    if (Posix.tcgetattr (0, out saved) != 0)
        throw new IOError.FAILED ("Run this command in an interactive terminal.");
    var hidden = saved;
    hidden.c_lflag &= ~Posix.ECHO;
    int[] signals = {Posix.Signal.INT, Posix.Signal.QUIT, Posix.Signal.TERM, Posix.Signal.HUP, Posix.Signal.TSTP};
    foreach (int signo in signals) Posix.signal (signo, interrupted);
    if (Posix.tcsetattr (0, Posix.TCSAFLUSH, hidden) != 0)
        throw new IOError.FAILED ("Cannot hide the password.");
    string? password;
    try {
        stderr.printf ("Password at the time of the move: ");
        password = stdin.read_line ();
    } finally {
        Posix.tcsetattr (0, Posix.TCSAFLUSH, saved);
        foreach (int signo in signals) Posix.signal (signo, Posix.SIG_DFL);
        stderr.printf ("\n");
    }
    if (password == null || password == "") throw new IOError.CANCELLED ("Cancelled.");
    return (owned) password;
}

int main (string[] args) {
    if (args.length != 3 || args[1] == "--help") {
        stdout.printf ("Usage: xed-recovery-restore OLD_FOLDER NEW_FOLDER\n" +
            "Restore a retired encrypted store into a new or empty private folder. Quit Xed first.\n");
        return args.length == 2 && args[1] == "--help" ? 0 : 2;
    }
    try {
        var plan = new RestorePlan (Filename.canonicalize (args[1]), Filename.canonicalize (args[2]));
        stderr.printf ("Quit all Xed processes first. This snapshot dates from the move. Later work is missing.\n");
        string password = prompt_password ();
        try {
            plan.verify (password);
            if (plan.warnings > 0) {
                stderr.printf ("Some drafts may be missing or older. Damaged or unreadable records will be skipped.\n" +
                    "Type RESTORE to make a partial copy, or press Enter to cancel: ");
                if (stdin.read_line () != "RESTORE") throw new IOError.CANCELLED ("Cancelled.");
            }
            foreach (int signo in new int[] {Posix.Signal.INT, Posix.Signal.QUIT, Posix.Signal.TERM, Posix.Signal.HUP})
                Posix.signal (signo, stop_copy);
            plan.publish (password);
        } finally { wipe_password (password); }
        stdout.printf ("%s The original and your settings are unchanged.\n" +
            "In Xed, choose Unlock Recovery → Open Existing Encrypted Folder… and select the copy.\n",
            plan.warnings > 0 ? "Partial copy restored." : "Verified copy restored.");
        if (plan.permissions_dropped)
            stdout.printf ("Permissions for drives, network shares and remote folders were not restored.\n" +
                "Approve the ones you still want in Recovery Preferences. Older drafts from them may need Save As.\n");
        return 0;
    } catch (Error e) {
        stderr.printf ("Restore stopped: %s\n", e.message);
        int signo = AtomicInt.get (ref stopped);
        return signo != 0 ? 128 + signo : 1;
    }
}

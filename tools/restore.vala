// SPDX-License-Identifier: GPL-3.0-only
using SessionSaverPlugin;

// Verify the original in place, without acquiring or creating any locks there.
// Keep fingerprints of the verified ciphertext across the confirmation prompt.
private class RestorePlan : Object {
    private string source;
    private string destination;
    private Posix.Stat original;
    private bool exists;
    private Gee.Map<string,string> files = new Gee.HashMap<string,string> ();
    private Gee.Map<string,string> objects = new Gee.HashMap<string,string> ();
    public int warnings { get; private set; }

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
        }
    }

    private static string fingerprint (Bytes data) {
        return Checksum.compute_for_bytes (ChecksumType.SHA256, data);
    }

    private void warn (string what, string reason) {
        stderr.printf ("Warning: %s: %s\n", what, reason);
        warnings++;
    }

    private void catalog (Vault vault, string name) throws Error {
        if (!regular (source + "/" + name)) {
            if (name == "catalog.json") warn (name, "missing. Only the previous snapshot can be used.");
            return;
        }
        var data = private_bytes (source + "/" + name);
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
        var vault = new Vault.unlock (header, password);
        var marker = private_bytes (source + "/moved");
        try {
            if (!Path.is_absolute (vault.open_record ("moved", marker)))
                throw new IOError.INVALID_DATA ("Invalid destination.");
        } catch (IOError.INVALID_DATA e) {
            throw new IOError.INVALID_DATA ("Retirement marker authentication failed. Use a verified backup.");
        }
        files["moved"] = fingerprint (marker);
        files["key.header"] = fingerprint (header);
        catalog (vault, "catalog.json");
        catalog (vault, "catalog.previous.json");
        if (!files.has_key ("catalog.json") && !files.has_key ("catalog.previous.json"))
            throw new IOError.INVALID_DATA ("No usable catalog. Try another backup.");
        foreach (var id in objects.keys) {
            string name = "objects/" + id;
            if (!regular (source + "/" + name)) {
                warn (name, "missing");
                continue;
            }
            var data = private_bytes (source + "/" + name);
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

    // A sibling staging directory keeps the destination unchanged on failure.
    // rename cannot replace a nonempty directory, even if another writer races.
    public void publish (string password) throws Error {
        check_destination ();
        check_source ();
        string stage = Path.build_filename (Path.get_dirname (destination), ".xed-restore-" + uuid ());
        Posix.Stat created;
        if (Posix.mkdir (stage, 0700) != 0)
            throw new IOError.FAILED ("Cannot create a private copy beside the destination.");
        if (Posix.lstat (stage, out created) != 0)
            throw new IOError.FAILED ("Cannot inspect the temporary folder.");
        try {
            private_dir (stage, false);
            durable (stage + "/moved", "incomplete");
            private_dir (stage + "/objects");
            foreach (var name in files.keys) {
                var data = private_bytes (source + "/" + name);
                if (fingerprint (data) != files[name])
                    throw new IOError.BUSY ("The old store changed. Check it and retry.");
                if (name == "moved") continue;
                durable_bytes (stage + "/" + name, data);
                if (private_bytes (stage + "/" + name).compare (data) != 0)
                    throw new IOError.FAILED ("Could not verify the restored copy.");
            }
            if (Posix.unlink (stage + "/moved") != 0)
                throw new IOError.FAILED ("Cannot finish the copy.");
            // Use Xed's exact open path, including fallback to the previous
            // catalog and its restrictions on older permissions.
            new Store (source, 2).open_encrypted (stage, password);
            check_destination ();
            check_stage (stage, created);
            if (FileUtils.rename (stage, destination) != 0)
                throw new IOError.FAILED ("Cannot publish the copy. Check the destination.");
        } catch (Error e) {
            check_stage (stage, created);
            foreach (var name in files.keys) Posix.unlink (stage + "/" + name);
            Posix.unlink (stage + "/locks/writer");
            foreach (var name in new string[] {"objects", "locks", "staging"}) Posix.rmdir (stage + "/" + name);
            if (Posix.rmdir (stage) != 0) stderr.printf ("Check for leftover encrypted files in %s\n", stage);
            throw e;
        }
        int fd = Posix.open (Path.get_dirname (destination), Posix.O_RDONLY | Posix.O_DIRECTORY | Posix.O_NOFOLLOW);
        bool synced = fd >= 0 && Posix.fsync (fd) == 0;
        if (fd >= 0) Posix.close (fd);
        if (!synced) stderr.printf ("Warning: the copy exists but could not be synced. Keep the original.\n");
    }

    private static void check_stage (string stage, Posix.Stat created) throws Error {
        Posix.Stat st;
        if (Posix.lstat (stage, out st) != 0 || !Posix.S_ISDIR (st.st_mode) ||
            st.st_dev != created.st_dev || st.st_ino != created.st_ino)
            throw new IOError.BUSY ("The temporary folder changed. Check the destination.");
        foreach (var name in new string[] {"objects", "locks"}) {
            if (FileUtils.test (stage + "/" + name, FileTest.IS_SYMLINK))
                throw new IOError.BUSY ("Unsafe link in temporary folder.");
        }
    }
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
                stderr.printf ("Some drafts may be missing or older. Damaged records will be skipped.\n" +
                    "Type RESTORE to make a partial copy, or press Enter to cancel: ");
                if (stdin.read_line () != "RESTORE") throw new IOError.CANCELLED ("Cancelled.");
            }
            plan.publish (password);
        } finally { wipe_password (password); }
        stdout.printf ("%s The original and your settings are unchanged.\n" +
            "In Xed, choose Unlock Recovery → Open Existing Encrypted Folder… and select the copy.\n",
            plan.warnings > 0 ? "Partial copy restored." : "Verified copy restored.");
        return 0;
    } catch (Error e) {
        stderr.printf ("Restore stopped: %s\n", e.message);
        return 1;
    }
}

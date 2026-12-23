// SPDX-FileCopyrightText: 2026 Peter Bolin
// SPDX-License-Identifier: GPL-3.0-only
using SessionSaverPlugin;

// Verify the original in place, without acquiring or creating any locks there.
// Keep fingerprints of the verified files across the confirmation prompts.
private class RestorePlan : Object {
    private string source;
    private string destination;
    private Posix.Stat original;
    private bool exists;
    private Vault? vault;
    public bool encrypted { get; private set; }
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
        encrypted = regular (source + "/key.header");
        if (!encrypted) {
            // A missing header alone is never evidence of plaintext. The old
            // folder records the absolute destination, even on first encryption.
            string path;
            try { path = plaintext (marker); }
            catch (IOError.INVALID_DATA e) {
                throw new IOError.INVALID_DATA ("Missing key.header or damaged retirement marker.");
            }
            if (!Path.is_absolute (path) || path == "/" || Filename.canonicalize (path) != path)
                throw new IOError.INVALID_DATA ("Invalid plaintext retirement marker.");
        }
        files["moved"] = fingerprint (marker);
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

    private static string plaintext (Bytes data) throws Error {
        size_t length = data.get_size ();
        if (length == 0) return "";
        unowned string text = (string) data.get_data ();
        // GBytes need not be terminated. Reject embedded NULs as well as
        // malformed UTF-8 before hashing, parsing or encrypting the text.
        if (!text.validate ((ssize_t) length))
            throw new IOError.INVALID_DATA ("Invalid plaintext record.");
        return text.substring (0, (long) length);
    }

    private string decode (string name, Bytes data) throws Error {
        if (!encrypted) return plaintext (data);
        return vault.open_record (name, data);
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
            c = Store.decode_catalog (decode (name, data), 2, !encrypted);
        } catch (IOError.NOT_SUPPORTED e) { throw e; }
        catch (Error e) {
            warn (name, "integrity or catalog validation failed. Skipping this catalog.");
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

    private Bytes check_source () throws Error {
        private_dir (source, false);
        var marker = private_bytes (source + "/moved");
        if (regular (source + "/key.header") != encrypted || fingerprint (marker) != files["moved"])
            throw new IOError.BUSY ("The old store changed. Check it and retry.");
        if (FileUtils.test (source + "/objects", FileTest.EXISTS | FileTest.IS_SYMLINK))
            private_dir (source + "/objects", false);
        return marker;
    }

    public void verify (string? password) throws Error {
        var marker = check_source ();
        if (encrypted) {
            if (password == null) throw new IOError.PERMISSION_DENIED ("Enter the original password.");
            var header = private_bytes (source + "/key.header");
            vault = new Vault.unlock (header, password);
            try {
                if (!Path.is_absolute (vault.open_record ("moved", marker)))
                    throw new IOError.INVALID_DATA ("Invalid destination.");
            } catch (IOError.INVALID_DATA e) {
                throw new IOError.INVALID_DATA ("Retirement marker authentication failed. Use a verified backup.");
            }
            files["key.header"] = fingerprint (header);
        }
        catalog ("catalog.json");
        catalog ("catalog.previous.json");
        if (!files.has_key ("catalog.json") && !files.has_key ("catalog.previous.json"))
            throw new IOError.INVALID_DATA ("No usable catalog. Try another backup.");
        foreach (var id in objects.keys) {
            string name = "objects/" + id;
            var data = read (name, "missing");
            if (data == null) continue;
            try {
                if (digest (decode (name, data)) != objects[id]) {
                    warn (name, "checksum mismatch");
                    continue;
                }
            } catch (IOError.INVALID_DATA e) {
                warn (name, encrypted ? "authentication failed" : "invalid plaintext");
                continue;
            }
            files[name] = fingerprint (data);
        }
    }

    // Permissions withdrawn after the move must not return with the snapshot.
    // When enabling encryption, seal each record before its first disk write.
    private void copy (string name, Bytes data, Vault? output) throws Error {
        string file = destination + "/" + name;
        string? replacement = null;
        if (name.has_prefix ("catalog.")) {
            var c = Store.decode_catalog (decode (name, data), 2, !encrypted);
            if (Store.drop_permissions (c)) {
                replacement = Store.serialize (c);
                permissions_dropped = true;
            }
        }
        if (output != null && (!encrypted || replacement != null)) {
            string text = replacement ?? plaintext (data);
            output.write (file, text);
            if (output.read (file) != text)
                throw new IOError.FAILED ("Could not verify the encrypted copy.");
            return;
        }
        var payload = replacement != null ? new Bytes (replacement.data) : data;
        durable_bytes (file, payload);
        if (private_bytes (file).compare (payload) != 0)
            throw new IOError.FAILED ("Could not verify the restored copy.");
    }

    // Copy in place, as Xed does when it moves a store. Xed refuses the folder
    // while its marker says "incomplete", even after a crash or power loss.
    public void publish (string? password) throws Error {
        check_destination ();
        check_source ();
        Vault? output = vault;
        if (!encrypted && password != null) output = new Vault.create (password);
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
            if (!encrypted && output != null) {
                durable_bytes (destination + "/key.header", output.header);
                if (output.header.compare (private_bytes (destination + "/key.header")) != 0)
                    throw new IOError.FAILED ("Could not verify the new encryption key.");
            }
            foreach (var name in files.keys) {
                check_interrupted ();
                if (name == "moved") continue;
                var data = private_bytes (source + "/" + name);
                if (fingerprint (data) != files[name])
                    throw new IOError.BUSY ("The old store changed. Check it and retry.");
                copy (name, data, output);
            }
            check_copy ();
            check_source ();
            if (!regular (destination + "/catalog.json") && !regular (destination + "/catalog.previous.json"))
                throw new IOError.INVALID_DATA ("The restored catalogs are missing.");
            if (Posix.unlink (destination + "/moved") != 0)
                throw new IOError.FAILED ("Cannot finish the copy.");
            // Use Xed's exact open path, including fallback to the previous catalog.
            if (output != null)
                new Store (source, 2).open_encrypted (destination, password);
            else
                new Store (destination, 2).read ();
            check_interrupted ();
        } catch (Error e) {
            if (!discard (output != null)) stderr.printf ("Check for leftover recovery files in %s\n", destination);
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

    // Keep an incomplete marker until all recovery data is gone.
    private bool discard (bool has_header) {
        try { check_copy (); }
        catch (Error e) { return false; }
        if (has_header && !remove_if_present ("key.header")) return false;
        foreach (var name in files.keys)
            if (name != "moved" && name != "key.header" && !remove_if_present (name)) return false;
        Posix.unlink (destination + "/locks/writer");
        foreach (var name in new string[] {"objects", "locks", "staging"}) Posix.rmdir (destination + "/" + name);
        Posix.unlink (destination + "/moved");
        if (!exists) return Posix.rmdir (destination) == 0;
        try { return Dir.open (destination).read_name () == null; }
        catch (Error e) { return false; }
    }

    private bool remove_if_present (string name) {
        return Posix.unlink (destination + "/" + name) == 0 || Posix.errno == Posix.ENOENT;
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

private string prompt_password (string prompt) throws Error {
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
        stderr.printf ("%s", prompt);
        password = stdin.read_line ();
    } finally {
        Posix.tcsetattr (0, Posix.TCSAFLUSH, saved);
        foreach (int signo in signals) Posix.signal (signo, Posix.SIG_DFL);
        stderr.printf ("\n");
    }
    if (password == null || password == "") throw new IOError.CANCELLED ("Cancelled.");
    return (owned) password;
}

private string? choose_output () throws Error {
    stderr.printf ("This snapshot is plaintext. Checksums detect damage but cannot prove its origin.\n" +
        "Type ENCRYPT to protect the copy with a new password, or PLAINTEXT to leave drafts and paths readable.\n" +
        "Output format (Enter cancels): ");
    string? choice = stdin.read_line ();
    if (choice == "PLAINTEXT") return null;
    if (choice != "ENCRYPT") throw new IOError.CANCELLED ("Cancelled.");
    string password = prompt_password ("New password: ");
    try {
        string repeat = prompt_password ("Repeat new password: ");
        bool match = password == repeat;
        wipe_password (repeat);
        if (!match) throw new IOError.INVALID_ARGUMENT ("Passwords did not match.");
        if (password.char_count () < 15) {
            stderr.printf ("This password is short. Type USE to keep it, or press Enter to cancel: ");
            if (stdin.read_line () != "USE") throw new IOError.CANCELLED ("Cancelled.");
        }
    } catch (Error e) {
        wipe_password (password);
        throw e;
    }
    return (owned) password;
}

int main (string[] args) {
    if (args.length != 3 || args[1] == "--help") {
        stdout.printf ("Usage: xed-recovery-restore OLD_FOLDER NEW_FOLDER\n" +
            "Restore a retired store into a new or empty private folder. Quit Xed first.\n" +
            "Plaintext snapshots can stay plaintext or be encrypted. Encrypted snapshots stay encrypted.\n");
        return args.length == 2 && args[1] == "--help" ? 0 : 2;
    }
    try {
        var plan = new RestorePlan (Filename.canonicalize (args[1]), Filename.canonicalize (args[2]));
        stderr.printf ("Quit all Xed processes first. This snapshot dates from the move. Later work is missing.\n");
        if (!Posix.isatty (0)) throw new IOError.FAILED ("Run this command in an interactive terminal.");
        string? password = plan.encrypted ? prompt_password ("Password at the time of the move: ") : null;
        try {
            plan.verify (password);
            if (plan.warnings > 0) {
                stderr.printf ("Some drafts may be missing or older. Damaged or unreadable records will be skipped.\n" +
                    "Type RESTORE to make a partial copy, or press Enter to cancel: ");
                if (stdin.read_line () != "RESTORE") throw new IOError.CANCELLED ("Cancelled.");
            }
            if (!plan.encrypted) password = choose_output ();
            foreach (int signo in new int[] {Posix.Signal.INT, Posix.Signal.QUIT, Posix.Signal.TERM, Posix.Signal.HUP})
                Posix.signal (signo, stop_copy);
            plan.publish (password);
        } finally { if (password != null) wipe_password (password); }
        stdout.printf ("%s The original and your settings are unchanged.\n",
            plan.warnings > 0 ? "Partial copy restored." : "Verified copy restored.");
        if (password != null)
            stdout.printf ("In Unlock Recovery, choose Open Existing Encrypted Folder… and select the copy.\n" +
                "If Xed currently uses plaintext recovery, see Open the restored copy in the recovery guide.\n");
        else
            stdout.printf ("This copy is unencrypted. Follow Open the restored copy in the recovery guide before starting Xed.\n");
        if (plan.permissions_dropped)
            stdout.printf ("Permissions for drives, network shares and remote folders were not restored.\n" +
                "Use Manage Sessions → Copy Path to find a draft’s saved location before using Save As.\n" +
                "Verify the drive or share independently before comparing files.\n");
        return 0;
    } catch (Error e) {
        stderr.printf ("Restore stopped: %s\n", e.message);
        int signo = AtomicInt.get (ref stopped);
        return signo != 0 ? 128 + signo : 1;
    }
}

// SPDX-FileCopyrightText: 2026 Peter Bolin
// SPDX-License-Identifier: GPL-3.0-only
using SessionSaverPlugin;

private void must_reject (Verify op) {
    try { op (); } catch (Error e) { return; }
    assert_not_reached ();
}

private void inspect_locked (string folder) throws Error {
    var dir = Dir.open (folder);
    string? name;
    while ((name = dir.read_name ()) != null) {
        string path = folder + "/" + name;
        if (FileUtils.test (path, FileTest.IS_DIR)) {
            inspect_locked (path);
            continue;
        }
        var content = private_bytes (path);
        if (content.get_size () == 0) continue; // lease
        // Hex keeps embedded zeroes in the search.
        var hex = new StringBuilder ();
        foreach (uint8 b in content.get_data ()) hex.append_printf ("%02x", b);
        foreach (var word in new string[] {"private", "original", "file://", "session_id",
                                          "named_save_history", "protected_mounts", "remote_folders", "example.org", "remote draft", "volume-a", "fuse-nio-adapter", "test vault", "private edit", "draft_object", "password"}) {
            var pattern = new StringBuilder ();
            foreach (uint8 b in word.data) pattern.append_printf ("%02x", b);
            assert (!hex.str.contains (pattern.str));
        }
    }
}

internal void protection_tests (string path) throws Error {
    string password = "test password 🔑";
    var ids = new Gee.ArrayList<string> ();
    var source = new Store (path, 2);
    string window = uuid ();
    var layout = new Snapshot (session (window, "private layout"));
    var scratch = document ("", "private note");
    scratch.set_boolean_member ("modified", true);
    layout.add (scratch, null, "private scratchpad");
    source.read ();
    {
        var lease = source.claim (window);
        source.commit_layout (layout, 0, null, 0, lease, () => {});
    }
    var first = make_snapshot (window, "", "private before");
    source.commit (first, 0);
    var id = str (first.record, "session_id");
    var doc = str (docs (first.record).get_object_element (0), "document_id");
    var second = make_snapshot (window, "", "private draft", id, doc);
    var c = source.commit (second, num (first.record, "generation"));
    var tab = docs (c.lookup (id)).get_object_element (0);
    var file = "/objects/" + str (tab, "draft_object");
    var locks = new Gee.ArrayList<Lease> ();

    // Fail mid-copy after publishing the encrypted header.
    durable (path + file, "corrupt");
    string partial = path + "-partial";
    must_reject (() => source.migrate (partial, ids, locks, password));
    assert (!regular (path + "/moved") && regular (partial + "/moved"));
    try {
        new Store (partial, 2).unlock (password);
        assert_not_reached ();
    } catch (IOError.CLOSED e) { assert (e.message.contains ("incomplete")); }
    try {
        source.migrate (partial, ids, locks, password);
        assert_not_reached ();
    } catch (IOError.EXISTS e) { assert (e.message.contains ("empty")); }
    inspect_locked (partial);
    durable (path + file, "private draft");
    string root = path + "-sealed";
    must_reject (() => source.migrate (path + "-aborted", ids, null, ""));
    assert (encode (source.read ().root) == encode (c.root));
    var sealed = source.migrate (root, ids, locks, password);
    assert (sealed.encrypted && regular (path + "/moved"));
    inspect_locked (root);
    var locked = new Store (root, 2);
    assert (locked.needs_unlock ());
    var unused = root + "/objects/" + uuid ();
    durable_bytes (unused, private_bytes (root + file));
    int64 after_grace = now () + 8 * TimeSpan.DAY;
    must_reject (() => locked.maintain (after_grace));
    must_reject (() => source.maintain (after_grace)); // retired store
    assert (regular (unused) && !regular (root + "/locks/maintenance"));
    must_reject (() => locked.read ());
    must_reject (() => locked.change ((data) => {}));
    must_reject (() => locked.unlock ("wrong"));
    must_reject (() => locked.read ());
    must_reject (() => locked.payload (tab, "draft"));
    locked.unlock (password);
    locked.maintain (after_grace);
    assert (!regular (unused) && regular (root + "/locks/maintenance"));
    assert (encode (locked.read ().root) == encode (c.root));
    assert (locked.payload (tab, "draft") == "private draft");
    assert (locked.payload (tab, "base") == "original");

    var before = private_bytes (root + file);
    var catalog = private_bytes (root + "/catalog.json");
    must_reject (() => locked.change_password ("bad", "replacement"));
    locked.change_password (password, "new password");
    assert (catalog.compare (private_bytes (root + "/catalog.json")) == 0);
    assert (before.compare (private_bytes (root + file)) == 0);
    must_reject (() => sealed.change ((data) => {})); // stale process
    var reopened = new Store (root, 2);
    must_reject (() => reopened.unlock (password));
    reopened.unlock ("new password");
    bool damaged;
    assert (locked.read ().events.get_length () == 1);
    var truncated = new Bytes.from_bytes (before, 0, before.get_size () - 1);
    durable_bytes (root + file, truncated);
    var fallback = reopened.restore (id, out damaged);
    assert (damaged && fallback.payloads[doc + "draft"] == "private before");
    durable_bytes (root + file, before);
    var previous = private_bytes (root + "/catalog.previous.json");
    durable_bytes (root + "/catalog.json", previous);
    assert (reopened.read ().fallback); // valid data in the wrong slot
    durable_bytes (root + "/catalog.previous.json", catalog);
    var damaged_store = new Store (root, 2);
    try {
        damaged_store.unlock ("new password");
        assert_not_reached ();
    } catch (IOError.INVALID_DATA e) { assert (e.message.contains ("key accepted")); }
    assert (!damaged_store.encrypted);
    var other = new Store (path + "-unavailable", 2);
    other.require_encryption = true;
    must_reject (() => other.open_encrypted (root, "new password"));
    try {
        other.open_encrypted (partial, password);
        assert_not_reached ();
    } catch (IOError.CLOSED e) { assert (e.message.contains ("incomplete")); }
    must_reject (() => other.open_encrypted (path + "-absent", password));
    assert (!FileUtils.test (path + "-absent", FileTest.EXISTS));
    private_dir (path + "-empty");
    must_reject (() => other.open_encrypted (path + "-empty", password));
    assert (!regular (path + "-empty/key.header") && !regular (path + "-empty/catalog.json"));
    must_reject (() => damaged_store.read ());
    durable_bytes (root + "/catalog.previous.json", previous);
    durable_bytes (root + "/catalog.json", catalog);
    var header = private_bytes (root + "/key.header");
    durable (root + "/key.header", "bad");
    must_reject (() => reopened.read ());
    must_reject (() => new Store (root, 2).unlock ("new password"));
    assert (FileUtils.unlink (root + "/key.header") == 0);
    var missing = new Store (root, 2);
    missing.require_encryption = true;
    must_reject (() => missing.change ((data) => {}));
    must_reject (() => missing.start_encrypted (root, "new password"));
    must_reject (() => missing.start_encrypted (root + "/child", "new password"));
    must_reject (() => missing.start_encrypted (path, "new password"));
    var fresh = missing.start_encrypted (path + "-new", "a new test passphrase");
    assert (fresh.encrypted && fresh.read ().sessions.get_size () == 0);
    assert (flag (fresh.read ().root, "imported"));
    assert (!regular (root + "/key.header") && !regular (root + "/moved"));
    assert (catalog.compare (private_bytes (root + "/catalog.json")) == 0);
    var again = new Store (fresh.path, 2);
    must_reject (() => again.unlock ("new password"));
    again.unlock ("a new test passphrase");
    assert (again.read ().events.get_length () == 0);
    inspect_locked (fresh.path);
    durable_bytes (root + "/key.header", header);
    var third = make_snapshot (window, "", "private latest", id, doc);
    reopened.commit (third, num (c.lookup (id), "generation"));
    assert (reopened.restore (id, out damaged).payloads[doc + "draft"] == "private latest" && !damaged);
    var moved = reopened.migrate (root + "-again", ids, locks);
    assert (moved.encrypted && moved.restore (id, out damaged).payloads[doc + "draft"] == "private latest");
    inspect_locked (root);
    inspect_locked (moved.path);
    var marker = private_bytes (root + "/moved");
    try {
        other.open_encrypted (root, "new password");
        assert_not_reached ();
    } catch (IOError.CLOSED e) {
        assert (e.message.contains ("retired") && !e.message.contains ("Restart"));
    }
    assert (marker.compare (private_bytes (root + "/moved")) == 0);
    must_reject (() => reopened.change ((data) => {})); // The old writer stays blocked.
    must_reject (() => other.open_encrypted (moved.path, "wrong password"));
    string alias = path + "-alias";
    assert (Posix.symlink (moved.path, alias) == 0);
    must_reject (() => other.open_encrypted (alias, "new password"));
    var selected = other.open_encrypted (moved.path, "new password");
    assert (selected.encrypted && selected.path == moved.path);
    assert (selected.restore (id, out damaged).payloads[doc + "draft"] == "private latest");
    assert (!FileUtils.test (other.path, FileTest.EXISTS));
    merge_export_tests (moved, path + "-exports");
    var key = new RecoveryKey ();
    var empty = key.seal ("draft", "");
    assert (key.open ("draft", empty) == "");
    assert (key.seal ("draft", "").compare (empty) != 0);
    must_reject (() => key.open ("other", empty));
    must_reject (() => new RecoveryKey ().open ("draft", empty));
}

private void merge_export_tests (Store store, string path) throws Error {
    string runtime = path + "/runtime";
    string cache = path + "/cache";
    private_dir (runtime);
    var doc = document ("", "private note");
    var files = new MergeExport (store, runtime, cache);
    assert (files.decrypted && below (files.folder, runtime));
    assert (!FileUtils.test (files.folder, FileTest.EXISTS));
    files.save (doc, "base", "draft", "disk");
    assert (regular (files.folder + "/private note.recovered"));
    files.cleanup ();
    assert (!FileUtils.test (files.folder, FileTest.EXISTS));
    assert (Posix.chmod (runtime, 0755) == 0);
    var fallback = new MergeExport (store, runtime, cache);
    assert (below (fallback.folder, cache) && !FileUtils.test (cache, FileTest.EXISTS));
    fallback.save (doc, null, "draft", "disk");
    string changed = fallback.folder + "/private note.recovered";
    string other = fallback.folder + "/notes";
    durable (changed, "user merge");
    durable (other, "unrelated");
    must_reject (() => fallback.cleanup ());
    assert (read_text (changed) == "user merge" && read_text (other) == "unrelated");
    assert (!regular (fallback.folder + "/private note.current"));
    must_reject (() => new MergeExport (store, null, store.path));
}

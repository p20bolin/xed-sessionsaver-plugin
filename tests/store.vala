// SPDX-FileCopyrightText: 2026 Peter Bolin
// SPDX-License-Identifier: GPL-3.0-only
using SessionSaverPlugin;

private Snapshot make_snapshot (string wid, string name, string draft, string? id = null, string? doc_id = null) {
    var s = session (wid, name);
    if (id != null) s.set_string_member ("session_id", id);
    var snap = new Snapshot (s);
    var path = Path.build_filename (Environment.get_tmp_dir (), wid, "test");
    var d = document (File.new_for_path (path).get_uri (), "test");
    if (doc_id != null) d.set_string_member ("document_id", doc_id);
    d.set_boolean_member ("modified", true);
    snap.add (d, "original", draft);
    return snap;
}
private void transactions (string path) throws Error {
    var store = new Store (path);
    var w = uuid ();
    var w2 = uuid ();
    store.read ();
    var lock1 = store.claim (w);
    bool refused = false;
    try { var lock2 = store.claim (w); } catch (IOError.BUSY e) { refused = true; }
    assert (refused);
    var a = make_snapshot (w, "A", "one");
    var b = make_snapshot (w, "B", "two");
    var other = make_snapshot (w2, "C", "three");
    var id = str (a.record, "session_id");
    store.commit (a, 0);
    new Store (path).commit (other, 0);
    store.commit (b, 0);
    var update = make_snapshot (w, "A", "next", id);
    var c = store.commit (update, num (a.record, "generation"));
    assert (c.events.get_length () == 4 && c.sessions.get_size () == 3);
    assert (str (c.latest (w), "session_id") == id);
    var auto_set = make_snapshot (w, "", "next");
    c = store.commit (auto_set, 0);
    assert (c.events.get_length () == 4 && str (c.latest (w), "session_id") == id);
    assert (str (docs (auto_set.record).get_object_element (0), "draft_object") ==
            str (docs (update.record).get_object_element (0), "draft_object"));
    bool stale = false;
    try { store.commit (make_snapshot (w2, "A", "lost", id), num (a.record, "generation")); }
    catch (IOError.BUSY e) { stale = true; }
    assert (stale && store.read ().events.get_length () == 4);
    c = store.manage (update.record, "Renamed");
    assert (str (c.lookup (id), "name") == "Renamed" && str (c.latest (w), "session_id") == id);
    c = store.manage (c.lookup (id), null);
    assert (str (c.latest (w), "session_id") == str (b.record, "session_id"));
    assert (c.events.get_length () == 2 && c.latest (w2) != null);
    assert (store.usage (true) > 0);
    var owners = new Gee.ArrayList<string> ();
    owners.add (w);
    var dest = store.migrate (path + "-moved", owners);
    assert (encode (dest.read ().root) == encode (c.root));
    assert (store.usage (false) == dest.usage (false));
}
private void window_lifecycle (string path) throws Error {
    var store = new Store (path, 2);
    string window = uuid ();
    var draft = make_snapshot (window, "", "pending");
    string id = str (draft.record, "session_id");
    var tab = docs (draft.record).get_object_element (0);
    string doc = str (tab, "document_id");
    store.checkpoint (draft, 0, Checkpoint.PERIODIC);
    var view = make_snapshot (window, "", "pending", id, doc);
    docs (view.record).get_object_element (0).set_int_member ("cursor_offset", 3);
    var row = store.checkpoint (view, num (draft.record, "generation"), Checkpoint.VIEW).lookup (id);
    assert (num (row, "closed_at") == 0 && num (docs (row).get_object_element (0), "cursor_offset") == 3);
    int64 generation = num (row, "generation");
    var canceled = new Cancellable ();
    canceled.cancel ();
    bool refused = false;
    try { store.finish_close (id, generation, canceled); }
    catch (IOError.CANCELLED e) { refused = true; }
    assert (refused && encode (store.read ().lookup (id)) == encode (row));

    var full = new PublicationStore (path, "full", 2);
    refused = false;
    try { full.finish_close (id, generation, new Cancellable ()); }
    catch (FileError.NOSPC e) { refused = true; }
    assert (refused && encode (store.read ().lookup (id)) == encode (row));
    var closed = store.finish_close (id, generation, new Cancellable ()).lookup (id);
    assert (num (closed, "closed_at") > 0 && num (closed, "saved_at") == num (row, "saved_at"));
    assert (str (docs (closed).get_object_element (0), "draft_object") == str (tab, "draft_object"));
    var stopped = store.stop_previous (id, num (closed, "generation")).lookup (id);
    assert (flag (stopped, "tracking_stopped") && num (stopped, "closed_at") == 0);
    assert (num (stopped, "saved_at") == num (row, "saved_at") && store.route ("").target == null);
    assert (store.payload (docs (stopped).get_object_element (0), "draft") == "pending");
    refused = false;
    try { store.finish_close (id, generation, new Cancellable ()); }
    catch (IOError.BUSY e) { refused = true; }
    assert (refused && encode (store.read ().lookup (id)) == encode (stopped));
}

private void reclaim_stopped (string path) throws Error {
    var store = new Store (path, 2);
    var peer = new Store (path, 2);
    string wid = uuid ();
    var paused = make_snapshot (wid, "", "original");
    string id = str (paused.record, "session_id");
    paused.record.set_boolean_member ("tracking_stopped", true);
    store.commit (paused, 0);
    int64 generation = num (paused.record, "generation");
    var renamed = peer.manage (paused.record, "Renamed").lookup (id);
    var local = make_snapshot (wid, "", "live", id);
    Lease? held;
    int64 expected = store.reclaim (local.record, generation, paused.record, out held);
    assert (expected == num (renamed, "generation") && str (local.record, "name") == "Renamed");
    assert (peer.in_use (renamed));
    rejected_delete (peer, renamed);
    held = null;

    // A second user resumed, edited and stopped the same window again.
    // Even without a live lease the old caller cannot replace those edits.
    Lease? owner;
    var active = peer.accept (peer.route (id), false, null, out owner).lookup (id);
    var newer = make_snapshot (wid, "", "independent", id);
    newer.record.set_boolean_member ("tracking_stopped", true);
    peer.commit (newer, num (active, "generation"));
    owner = null;
    assert (!store.in_use (newer.record));
    expected = store.reclaim (local.record, generation, paused.record, out held);
    assert (expected == 0 && str (local.record, "window_id") != wid);
    string copy = str (local.record, "session_id");
    assert (copy != id && str (local.record, "name") == "");
    var both = store.commit (local, expected);
    assert (store.payload (docs (both.lookup (id)).get_object_element (0), "draft") == "independent");
    assert (store.payload (docs (both.lookup (copy)).get_object_element (0), "draft") == "live");
    held = null;

    // Reusing a free window ID after deletion is safe only while no other
    // automatic row has since taken the same identity.
    peer.manage (both.lookup (id), null);
    var replacement = make_snapshot (wid, "", "replacement");
    peer.commit (replacement, 0);
    var later = make_snapshot (wid, "", "later", id);
    expected = store.reclaim (later.record, generation, paused.record, out held);
    assert (expected == 0 && str (later.record, "window_id") != wid);
    assert (str (later.record, "session_id") != id);
}

private void damage (string path) throws Error {
    var store = new Store (path);
    var wid = uuid ();
    var a = make_snapshot (wid, "", "good");
    string id = str (a.record, "session_id");
    store.commit (a, 0);
    var b = make_snapshot (wid, "", "break", id, str (docs (a.record).get_object_element (0), "document_id"));
    store.commit (b, num (a.record, "generation"));
    var d = docs (b.record).get_object_element (0);
    durable (path + "/objects/" + str (d, "draft_object"), "bad");
    bool fallback;
    var recovered = store.restore (id, out fallback);
    assert (fallback && recovered.payloads[str (docs (a.record).get_object_element (0), "document_id") + "draft"] == "good");
    durable (path + "/catalog.json", "{");
    assert (store.read ().fallback);
    var untouched = read_text (path + "/catalog.previous.json");
    var next = make_snapshot (wid, "", "fixed", id);
    store.commit (next, num (a.record, "generation"));
    assert (read_text (path + "/catalog.previous.json") == untouched);
    assert (!store.read ().fallback);
    string link = path + "/link";
    assert (Posix.symlink (path + "/objects", link) == 0);
    bool rejected = false;
    try { new Store (link).read (); } catch (IOError.PERMISSION_DENIED e) { rejected = true; }
    assert (rejected);
}
private string read_text (string path) throws Error {
    string text;
    FileUtils.get_contents (path, out text);
    return text;
}
private void decisions (string path, Mounts table) throws Error {
    var file = File.new_for_path (path + "/Å notes");
    durable (file.get_path (), "aaa\r\n");
    var d = document (file.get_uri (), "Å notes");
    d.set_boolean_member ("implicit_newline", true);
    var disk = new Disk (d, {}, table);
    disk.establish (d, "aaa");
    assert (disk.newline == "CRLF" && disk.compare (d, "aaa", "bbb") == "modified");
    assert (disk.compare (d, "abc", "aaa") == "clean");
    FileUtils.unlink (file.get_path ());
    disk = new Disk (d, {}, table);
    assert (disk.status == "missing" && disk.can_recreate);
    durable (file.get_path (), "ccc\r\n");
    disk = new Disk (d, {}, table);
    assert (disk.compare (d, "aaa", "bbb") == "conflict");
    var files = new MergeExport (new Store (path), null, path);
    files.save (d, "aaa", "bbb", disk.text);
    var folder = files.folder;
    assert (read_text (folder + "/Å notes.base") == "aaa");
    assert (read_text (folder + "/Å notes.recovered") == "bbb");
    assert (read_text (folder + "/Å notes.current") == "ccc");
    assert (!table.inspect (file.get_uri (), {path}).covered && !table.inspect ("sftp://example/file", {}).covered);
    var c = new Catalog ();
    var missing = File.new_for_path (path + "/unknown-file").get_uri ();
    Variant legacy = new Variant.parsed ("[['Legacy', '', %s]]", missing);
    import_legacy (c, legacy, {"", file.get_uri ()}, {}, table);
    import_legacy (c, legacy, {"", file.get_uri ()}, {}, table);
    assert (c.sessions.get_size () == 2 && c.events.get_length () == 0);
    string wid = uuid ();
    var a = make_snapshot (wid, "Alpha", "text");
    docs (a.record).get_object_element (0).set_string_member ("source_status","missing");
    c.put (a.record, 0);
    var list = new Listing (c, wid);
    assert (list.group (a.record) == 0);
    list.current_only = list.issues_only = true;
    foreach (int i in new int[] {0,1,3,4}) {
        list.filter = i;
        assert (list.includes (a.record));
    }
    list.filter = 2;
    assert (!list.includes (a.record));
    var b = make_snapshot (wid, "Bravo", "draft");
    list.grouped = false;
    list.order = 2;
    list.descending = false;
    assert (list.compare (a.record,b.record) < 0);
    list.descending = true;
    assert (list.compare (a.record,b.record) > 0);
    list.order = 3;
    assert (list.compare (a.record,b.record) == strcmp (str (a.record,"session_id"), str (b.record,"session_id")));
}
int main (string[] args) {
    try {
        if (args.length == 2 && args[1].has_prefix ("--retired-fixture")) {
            string root = DirUtils.make_tmp ("xed-restore-XXXXXX");
            string password = stdin.read_line ();
            bool first_encryption = args[1] == "--retired-fixture-pre-encryption";
            bool plain = first_encryption || args[1] == "--retired-fixture-plain";
            var source = plain ? new Store (root + "/old", 2) :
                new Store (root + "/unused", 2).start_encrypted (root + "/old", password);
            source.commit (make_snapshot (uuid (), "", "earlier version"), 0);
            source.commit (make_snapshot (uuid (), "", "later version"), 0);
            if (args[1] == "--retired-fixture-permissions") {
                // Two commits, so both catalogs hold the permissions.
                foreach (var grant in new string[] {"earlier-permission", "later-permission"}) {
                    source.change ((c) => {
                        foreach (var id in c.sessions.get_members ()) {
                            var d = docs (c.lookup (id)).get_object_element (0);
                            d.set_string_member ("source_uri", "file:///mnt/example-work/drafts/test");
                            d.set_string_member ("source_mount", "/mnt/example-work");
                            d.set_string_member ("source_relative_path", "drafts/test");
                            d.set_string_member ("protected_id", "network:example");
                        }
                        foreach (var key in new string[] {"protected_mounts", "share_addresses", "remote_folders"}) {
                            var grants = new Json.Object ();
                            grants.set_string_member ("/mnt/example-work", grant);
                            c.root.set_object_member (key, grants);
                        }
                    });
                }
            }
            source.migrate (root + "/new", new Gee.ArrayList<string> (), new Gee.ArrayList<Lease> (),
                            first_encryption ? password : null);
            stdout.printf ("%s\n", root);
            return 0;
        }
        if (args.length == 3 && args[1] == "--restored-state") {
            // Read the copy as Xed does. Look for permissions on disk, because
            // Xed hides those in a previous catalog when it falls back.
            string password = stdin.read_line ();
            var copy = new Store (args[2], 2);
            if (password != "") {
                var vault = new Vault.unlock (private_bytes (args[2] + "/key.header"), password);
                foreach (var name in new string[] {"/catalog.json", "/catalog.previous.json"}) {
                    if (!regular (args[2] + name)) continue;
                    string text = vault.read (args[2] + name);
                    if (text.contains ("-permission"))
                        stdout.printf ("permissions in %s\n", name);
                    var catalog = Store.decode_catalog (text, 2);
                    foreach (var id in catalog.sessions.get_members ()) {
                        var d = docs (catalog.lookup (id)).get_object_element (0);
                        if (str (d, "source_uri") == "file:///mnt/example-work/drafts/test" &&
                            str (d, "source_mount") == "/mnt/example-work" &&
                            str (d, "source_relative_path") == "drafts/test" &&
                            str (d, "protected_id") == "network:example")
                            stdout.printf ("source intact\n");
                    }
                }
                copy = new Store (args[2] + "-other", 2).open_encrypted (args[2], password);
            }
            var sessions = copy.read ().sessions;
            foreach (var id in sessions.get_members ()) {
                bool damaged;
                var tabs = docs (copy.restore (id, out damaged).record).get_length ();
                stdout.printf ("%u tab %s\n", tabs, damaged ? "damaged" : "intact");
            }
            return 0;
        }
        if (args.length == 3 && (args[1] == "--check-mount" || args[1] == "--check-gui")) {
            var uri = File.new_for_path (args[2]).get_uri ();
            if (!new Mounts ().inspect (uri, {}).available)
                throw new IOError.NOT_SUPPORTED ("Outside recovery coverage. Check %s", args[2]);
            // The GUI harness creates this private folder before installing
            // the plugin. Check its ancestors using the real store policy.
            if (args[1] == "--check-gui") private_dir (args[2]);
            return 0;
        }
        if (args.length == 4 && args[1] == "--publication-test")
            return publication_child (args[2], args[3]);
        string folder = DirUtils.make_tmp ("xed-recovery-XXXXXX");
        protection_tests (folder + "/protected");
        transactions (folder + "/storage");
        window_lifecycle (folder + "/lifecycle");
        reclaim_stopped (folder + "/reclaim");
        damage (folder + "/damage");
        draft_tests (folder + "/drafts");
        publication_tests (folder + "/publication");
        var local = local_test_mounts (folder);
        privacy_tests (folder + "/privacy", local);
        layout_tests (folder + "/layouts", local);
        routing_tests (folder + "/routes");
        manager_tests (folder + "/manager", local);
        preview_tests (folder + "/previews", local);
        decisions (folder, local);
        mounts (folder);
        vault_mounts (folder + "/vault-tests");
        remote_tests (folder + "/remote-tests");
        stdout.printf ("Recovery tests passed\n");
        return 0;
    } catch (Error e) { stderr.printf ("%s\n", e.message); return 1; }
}

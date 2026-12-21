// SPDX-License-Identifier: GPL-3.0-only
using SessionSaverPlugin;

internal void remote_tests (string path) throws Error {
    string root = "davs://tester@example.org/";
    string parent = root + "project/";
    string uri = parent + "file%20name";
    foreach (var scheme in new string[] {"sftp", "dav", "davs", "smb"}) {
        string folder = scheme + "://example.org:443/share/";
        assert (Remote.folder (folder + "text.txt") == folder);
        string account = scheme + "://user@example.org:443/share/";
        assert (Remote.folder (account + "text.txt") == account);
        assert (safe_location (account + "text.txt") == folder + "text.txt");
    }
    foreach (var bad in new string[] {"https://example.org/file", "dav://@example.org/file",
             "dav://user:@example.org/file", "smb://user;token@example.org/file",
             "sftp://user%3Asecret@example.org/file", "sftp://user%253Asecret@example.org/file",
             "sftp://user%0Ahost@example.org/file", "sftp://user%3Bkey@example.org/file",
             "dav://user:pass@user@example.org/file", "dav://user@example.org/file?key=value",
             "sftp://user:secret@example.org/file", uri + "?token=secret", uri + "#secret",
             parent + "../child", parent + "%2E%2E/child", parent + "/child", parent + "a%2Fb",
             parent + "a%5Cb", parent + "a%00b", parent + "a%0Ab", parent + "a;key=value", parent})
        assert (Remote.folder (bad) == null);

    foreach (string? tag in new string?[] {null, "", "*", "W/\"weak\""}) {
        try {
            Remote.replace (File.new_for_uri (uri), "test".data, tag, false);
            assert_not_reached ();
        } catch (IOError.NOT_SUPPORTED e) { assert (e.message.contains ("version tag")); }
    }
    var permissions = new Json.Object ();
    var id = Remote.grant (root);
    permissions.set_string_member (parent, id);
    assert (Remote.matches (id, root) && !Remote.matches (id, parent));
    assert (!Remote.matches (id, "davs://other@example.org/"));
    assert (!Remote.matches (id, "davs://example.org/"));
    var d = document (uri, "file name");
    var volume = new SourceMount ();
    volume.root = parent;
    volume.relative = "file%20name";
    volume.fs = "davs";
    volume.protected_id = id;
    volume.available = true;
    volume.remember (d);
    assert (str (d, "origin") == "remote" && Remote.authorized (d, permissions));
    var snap = new Snapshot (session (uuid ()));
    d.set_boolean_member ("modified", true);
    snap.add (d, "remote base", "remote draft");
    var empty = new Json.Object ();
    var plain = new Store (path, 2);
    must_reject (() => { plain.configure_remotes (empty, empty); });
    must_reject (() => { plain.commit (snap, 0); });
    var store = plain.start_encrypted (path + "-encrypted", "remote test phrase");
    must_reject (() => { store.commit (snap, 0); });
    // The storage suite uses the local VFS. Seed an existing encrypted
    // permission to exercise a disconnected desktop without contacting a server.
    store.change ((c) => { c.root.set_object_member ("remote_folders", permissions); });
    var table = store.mounts ();
    assert (table.registered.get_size () == 0);
    var offline = new Disk (d, {}, table);
    assert (offline.allowed && offline.status == "unavailable" && !offline.can_recreate);
    assert (!table.inspect (uri, {parent}, d).covered);
    assert (!table.inspect (uri, {"davs://example.org/project/"}, d).covered);
    assert (!table.inspect (uri, {}, null).covered);
    assert (table.save_as_blocked (uri, d));
    foreach (var changed in new string[] {parent + "other", parent + "nested/child",
                                          "davs://other@example.org/project/file%20name",
                                          "davs://example.org/project/file%20name",
                                          root + "project2/file%20name", uri + "?secret"}) {
        var altered = duplicate (d);
        altered.set_string_member ("source_uri", changed);
        assert (!table.inspect (changed, {}, altered).covered && !Remote.authorized (altered, permissions));
    }
    var tab = new LayoutTab (d, "file", true, false, false);
    tab.classify (table, {});
    var reference = tab.reference ();
    assert (tab.kind == Coverage.COVERED && flag (reference, "reference_only"));
    assert (reference.get_size () == 3 && str (reference, "source_uri") == safe_location (uri));
    assert (!encode (reference).contains ("tester"));
    store.commit (snap, 0);
    bool damaged;
    var restored = store.restore (str (snap.record, "session_id"), out damaged);
    var recovered = docs (restored.record).get_object_element (0);
    assert (str (recovered, "source_uri") == uri && Remote.authorized (recovered, store.mounts ().remotes));
    assert (!damaged && restored.payloads[str (d, "document_id") + "base"] == "remote base");
    assert (restored.payloads[str (d, "document_id") + "draft"] == "remote draft");
    must_reject (() => { store.configure_remotes (empty, empty); });
    store.configure_remotes (permissions, empty);
    assert (!store.mounts ().inspect (uri, {}, d).covered);
    must_reject (() => { store.commit (snap, num (snap.record, "generation")); });
    // Even a valid previous catalog must not restore withdrawn consent.
    durable (store.path + "/catalog.json", "damaged");
    assert (store.read ().fallback && store.mounts ().remotes.get_size () == 0);
    inspect_locked (store.path);
}

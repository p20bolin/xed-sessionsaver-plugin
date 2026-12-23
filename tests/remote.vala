// SPDX-FileCopyrightText: 2026 Peter Bolin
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
    // Bind the full path below a selected tree. Never walk past a share.
    string share = "smb://host/share/";
    var points = Remote.ancestors (share + "dir/child/", share);
    assert (points.length == 3 && points[0] == share + "dir/child/" && points[2] == share);
    assert (Remote.ancestors ("smb://host/share2/", share).length == 0);
    string child = parent + "sub/";
    string deep_uri = child + "other/file.txt";
    var deep = duplicate (d);
    deep.set_string_member ("source_uri", deep_uri);
    deep.set_string_member ("source_relative_path", "sub/other/file.txt");
    assert (Remote.authorized (deep, permissions));
    assert (Remote.scope (permissions, child, root) == parent);
    assert (Remote.scope (permissions, child, child) == null);
    foreach (var outside in new string[] {root + "project-private/", root + "Project/",
             "davs://tester@other.org/project/", "davs://tester@example.org:444/project/",
             "davs://other@example.org/project/", "davs://example.org/project/"})
        assert (Remote.scope (permissions, outside) == null);
    foreach (var bad in new string[] {"../file", "sub/./file", "sub/%2e%2e/file",
                                     "sub/a%2fb/file", "sub/a%5Cb/file", "sub//file"}) {
        var altered = duplicate (deep);
        altered.set_string_member ("source_uri", parent + bad);
        altered.set_string_member ("source_relative_path", bad);
        assert (!Remote.authorized (altered, permissions));
    }
    // Upgrades require opt-in and preserve direct drafts.
    var old = new Json.Object ();
    string legacy = "remote:" + uuid () + ":" + root;
    old.set_string_member (parent, legacy);
    var direct = duplicate (d);
    direct.set_string_member ("protected_id", legacy);
    assert (Remote.authorized (direct, old) && Remote.scope (old, child, root) == null);
    old.set_string_member (parent, Remote.expand (legacy));
    assert (Remote.authorized (direct, old) && Remote.scope (old, child, root) == parent);
    assert (!Remote.authorized (direct, permissions));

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
    var nested = table.inspect (deep_uri, {}, deep);
    assert (nested.covered && !nested.available && nested.remote_tree == parent &&
            nested.remote_consent_id == id && nested.relative == "sub/other/file.txt");
    assert (table.inspect (deep_uri, {parent + "sub-private/"}, deep).covered);
    foreach (var skip in new string[] {"davs://example.org/Project/SUB/",
                                     "davs://example.org/project/%53ub/", child})
        assert (!table.inspect (deep_uri, {skip}, deep).covered);
    assert (explicitly_excluded (parent + "%73uB/file.txt", {child}));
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
    // One outer grant controls existing nested drafts, including revocation.
    var both = duplicate (permissions);
    both.set_string_member (child, Remote.grant (root));
    store.change ((c) => { c.root.set_object_member ("remote_folders", both); });
    var earlier = duplicate (deep);
    earlier.set_string_member ("source_mount", child);
    earlier.set_string_member ("source_relative_path", "other/file.txt");
    earlier.set_string_member ("protected_id", str (both, child));
    store.configure_remotes (both, permissions);
    table = store.mounts ();
    assert (table.remotes.equal (both));
    nested = table.inspect (deep_uri, {}, earlier);
    assert (nested.covered && nested.remote_consent_id == id && nested.remote_tree == parent);
    assert (!table.inspect (deep_uri, {parent}, earlier).covered);
    assert (!table.inspect (deep_uri, {child}, earlier).covered);
    store.configure_remotes (both, empty);
    assert (!store.mounts ().inspect (deep_uri, {}, earlier).covered);
    assert (!Remote.authorized (earlier, permissions));
    assert (!store.mounts ().inspect (uri, {}, d).covered);
    must_reject (() => { store.commit (snap, num (snap.record, "generation")); });
    // Even a valid previous catalog must not restore withdrawn consent.
    durable (store.path + "/catalog.json", "damaged");
    assert (store.read ().fallback && store.mounts ().remotes.get_size () == 0);
    inspect_locked (store.path);
}

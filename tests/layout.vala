// SPDX-FileCopyrightText: 2026 Peter Bolin
// SPDX-License-Identifier: GPL-3.0-only
using SessionSaverPlugin;

private void reference_tests (string folder, Mounts mounts) throws Error {
    var raw = "sftp://user:password@EXAMPLE.org/project/file%20name?access_token=secret#token";
    var safe = "sftp://example.org/project/file%20name";
    assert (safe_location (raw) == safe);
    assert (safe_location ("mailto:user@example.org") == null);
    assert (safe_location ("https://host/key;token=xyz") == null);
    assert (safe_location ("https://host/key%3Btoken%3Dxyz") == null);
    assert (safe_location ("https://host/key%00value") == null);
    assert (safe_location ("file:///tmp/a?secret") == null);
    assert (explicitly_excluded (safe, {"sftp://example.org/project/"}));
    assert (explicitly_excluded (safe, {"sftp://other@example.org/pr%6Fject"}));
    assert (!explicitly_excluded (safe, {"sftp://example.org/proj"}));
    var encoded = "https://user:password@EXAMPLE.org/files//a%2fb/%3F%23%25%2B//?token=secret#fragment";
    var expected = "https://example.org/files//a%2Fb/%3F%23%25%2B//";
    var saved = new LayoutTab (document (encoded, "label"), "label", false, false, false);
    saved.classify (mounts, {});
    assert (saved.kind == Coverage.REFERENCE && str (saved.reference (), "source_uri") == expected);
    assert (safe_location (expected) == expected);
    assert (safe_location ("sftp://example.org/dir//double/x") == "sftp://example.org/dir//double/x");
    assert (safe_location ("https://example.org/files/a%2Fb") != safe_location ("https://example.org/files/a/b"));
    assert (explicitly_excluded (expected, {"https://example.org/files//a%2fb/"}));
    assert (explicitly_excluded (expected, {"https://example.org/files/a/b"}));
    assert (!explicitly_excluded (expected, {"https://example.org/files/a/bb"}));
    assert (explicitly_excluded ("https://example.org/private/../doc", {"https://example.org/private"}));
    var dir = folder + "/excluded";
    private_dir (dir);
    assert (Posix.symlink (dir, folder + "/alias") == 0);
    var local = File.new_for_path (folder + "/alias/lost").get_uri ();
    assert (explicitly_excluded (local, {dir}));
    assert (explicitly_excluded (File.new_for_path (dir + "/lost").get_uri (), {folder + "/alias"}));
    var c = new Catalog (2);
    var missing = File.new_for_path (folder + "/not-here").get_uri ();
    var legacy = new Variant.parsed ("[['Project', '', %s, %s, 'sftp://example.org/private/a', %s, %s]]",
                                     raw, local, missing, encoded);
    for (int i = 0; i < 2; i++) import_legacy (c, legacy, {raw, ""}, {dir, "sftp://example.org/private"}, mounts);
    assert (c.sessions.get_size () == 1 && c.events.get_length () == 0);
    var list = docs (c.lookup (c.sessions.get_members ().data));
    assert (list.get_length () == 3);
    var remote = list.get_object_element (0);
    assert (str (remote, "source_uri") == safe && flag (remote, "reference_only") && remote.get_size () == 3);
    var absent = list.get_object_element (1);
    assert (str (absent, "source_uri") == missing && str (absent, "source_status") == "missing");
    assert (str (list.get_object_element (2), "source_uri") == expected);
    // The test runner's own TMPDIR can contain words like "private" or "user".
    absent.remove_member ("source_uri");
    absent.remove_member ("source_relative_path");
    foreach (var secret in new string[] {"alias", "excluded", "private", "password", "secret", "user", "token", "fragment"})
        assert (!encode (c.root).contains (secret));

    var usb = folder + "/stick";
    private_dir (usb);
    durable (folder + "/fstab", boot_line (usb, "ext4", "defaults", "/dev/usb"));
    durable (folder + "/mountinfo", mount_line ("/", "ext4", "/dev/disk", 1) + mount_line (usb, "ext4", "/dev/usb"));
    var fixture = new TestMounts (folder);
    var d = document (File.new_for_path (usb + "/notes").get_uri (), "notes");
    d.set_string_member ("source_sha256", "not in a layout");
    var tab = new LayoutTab (d, "notes", true, false, false);
    tab.classify (fixture, {});
    assert (tab.kind == Coverage.REFERENCE && tab.reference ().get_size () == 3);
    var layout = session (uuid (), "Files");
    var reference = tab.reference ();
    docs (layout).add_object_element (reference);
    var listing = new Listing (c, uuid ());
    listing.issues_only = true;
    assert (count (layout, true) == 0 && !listing.includes (layout) && listing.group (layout) == 2);
    reference.set_string_member ("source_status", "unavailable");
    assert (count (layout, true) == 1 && listing.includes (layout) && listing.group (layout) == 0);
    bool blocked = false;
    try { tab.verify (fixture, {usb}); } catch (IOError.BUSY e) { blocked = true; }
    assert (blocked);
    d = document (missing, "notes");
    tab = new LayoutTab (d, "notes", true, false, true);
    tab.classify (mounts, {});
    assert (tab.kind == Coverage.REFERENCE && tab.reference ().get_size () == 3);
    tab = new LayoutTab (d, "notes", true, true, false);
    tab.classify (mounts, {});
    assert (tab.kind == Coverage.OMITTED);
    tab = new LayoutTab (document ("", "draft"), "draft", true, false, true);
    tab.classify (mounts, {});
    assert (tab.kind == Coverage.OMITTED);
}

private void reject_version (string path, int version) throws Error {
    var old = read_text (path + "/catalog.json");
    var previous = read_text (path + "/catalog.previous.json");
    bool rejected = false;
    try { new Store (path, version).change ((c) => { assert_not_reached (); }); }
    catch (IOError.NOT_SUPPORTED e) { rejected = true; }
    assert (rejected && old == read_text (path + "/catalog.json") &&
            previous == read_text (path + "/catalog.previous.json"));
}

private class LayoutFixture : Object {
    public string wid = uuid ();
    public string auto_id = uuid ();
    public string file_id = uuid ();
    public string note_id = uuid ();
    public int64 generation;
    public Store store;
    public Lease held;
    private Mounts mounts;
    public LayoutFixture (Store s, Mounts mounts) throws Error {
        store = s;
        this.mounts = mounts;
        store.read ();
        held = s.claim (wid);
    }
    public Catalog save (string name, string draft, Json.Object? target = null,
                         bool automatic = true, bool invalidate = false) throws Error {
        var layout = new Snapshot (session (wid, name));
        if (target != null) layout.record.set_string_member ("session_id", str (target, "session_id"));
        var work = make_snapshot (wid, "", draft, auto_id, file_id);
        var file = docs (work.record).get_object_element (0);
        file.set_boolean_member ("detached", true);
        file.set_string_member ("source_status", "missing");
        file.set_int_member ("cursor_offset", 3);
        var tab = new LayoutTab (file, "test", true, false, false);
        tab.classify (mounts, {});
        layout.add (tab.reference (), null, null);
        var note = document ("", "Scratchpad");
        note.set_boolean_member ("modified", true);
        note.set_string_member ("document_id", note_id);
        layout.add (note, null, "note-" + draft);
        work.add (duplicate (note), null, "note-" + draft);
        int checks = 0;
        var c = store.commit_layout (layout, target == null ? 0 : num (target, "generation"),
                                    automatic ? work : null, generation, held, () => {
            if (invalidate && ++checks == 2) throw new IOError.CANCELLED ("Revision changed.");
        });
        if (automatic) generation = num (work.record, "generation");
        return c;
    }
}

internal void layout_tests (string folder, Mounts mounts) throws Error {
    private_dir (folder);
    reference_tests (folder, mounts);
    var path = folder + "/v2";
    var store = new PublicationStore (path, "", 2);
    var w = new LayoutFixture (store, mounts);
    var c = w.save ("A", "one");
    string id = str (c.latest (w.wid), "session_id");
    var a = c.lookup (id);
    var auto_set = c.lookup (w.auto_id);
    assert (num (a, "generation") == num (auto_set, "generation"));
    assert (str (auto_set, "current_session_id") == id);
    foreach (var key in new string[] {"opened_from", "closed_at", "announced", "set_aside", "tracking_stopped"})
        assert (auto_set.has_member (key));
    var ref_file = docs (a).get_object_element (0);
    assert (num (ref_file, "cursor_offset") == 3 && str (ref_file, "source_status") == "missing");
    assert (!ref_file.has_member ("draft_object") && !ref_file.has_member ("base_object"));
    assert (store.payload (docs (auto_set).get_object_element (0), "draft") == "one");
    var original = encode (c.root);
    foreach (string failure in new string[] {"draft-full", "full", "changed"}) {
        store.mode = failure;
        bool rejected = false;
        try { w.save ("B", "failed", null, true, failure == "changed"); }
        catch (FileError.NOSPC e) { rejected = failure != "changed"; }
        catch (IOError.CANCELLED e) { rejected = failure == "changed"; }
        assert (rejected && encode (store.read ().root) == original);
    }
    store.mode = "";
    c = w.save ("B", "two");
    string b = str (c.latest (w.wid), "session_id");
    c = w.save ("A", "three", a);
    assert (c.events.get_length () == 3 && str (c.latest (w.wid), "session_id") == id);
    var updated = c.lookup (id);
    assert (!docs (updated).get_object_element (0).has_member ("previous_draft"));
    var prior_note = docs (updated).get_object_element (1).get_object_member ("previous_draft");
    assert (store.payload (prior_note, "draft") == "note-one");
    var other = new LayoutFixture (new Store (path, 2), mounts);
    bool stale = false;
    try { other.save ("A", "lost", a); } catch (IOError.BUSY e) { stale = true; }
    assert (stale && store.read ().events.get_length () == 3);
    c = other.save ("Other", "untracked", null, false);
    assert (c.lookup (other.auto_id) == null && c.latest (other.wid) != null);
    c = store.manage (updated, "Renamed");
    assert (str (c.lookup (w.auto_id), "current_session_id") == id);
    c = store.manage (c.lookup (id), null);
    assert (str (c.latest (w.wid), "session_id") == b);
    assert (str (c.lookup (w.auto_id), "current_session_id") == "");
    assert (store.payload (docs (c.lookup (w.auto_id)).get_object_element (0), "draft") == "three");
    reject_version (path, 1);

    var trial = new Store (folder + "/trial");
    var first = make_snapshot (uuid (), "", "old");
    trial.commit (first, 0);
    trial.change ((v) => { v.root.set_boolean_member ("imported", true); });
    reject_version (trial.path, 2);
    var next = make_snapshot (str (first.record, "window_id"), "", "new",
                              str (first.record, "session_id"),
                              str (docs (first.record).get_object_element (0), "document_id"));
    trial.commit (next, num (first.record, "generation"));
    reject_version (trial.path, 2);
    assert (trial.payload (docs (next.record).get_object_element (0).get_object_member ("previous_draft"), "draft") == "old");
}

// SPDX-FileCopyrightText: 2026 Peter Bolin
// SPDX-License-Identifier: GPL-3.0-only
using SessionSaverPlugin;

private Json.Object automatic_row (Catalog c, string name, string wid, bool dirty, int64 saved) throws Error {
    var row = session (wid);
    row.set_string_member ("current_session_id", name);
    var d = document ("file:///example.txt", "example.txt");
    d.set_boolean_member ("modified", dirty);
    docs (row).add_object_element (d);
    c.put (row, 0);
    row.set_int_member ("saved_at", saved);
    return row;
}

private void listing_tests () throws Error {
    assert (source_label ("damaged") == C_ ("stored document", "Damaged"));
    assert (source_label ("damaged") != source_label ("unknown"));
    var c = new Catalog (2);
    string wid = uuid ();
    var layout = session (uuid (), "Project");
    var file = document ("file:///input.txt", "input.txt");
    docs (layout).add_object_element (file);
    c.put (layout, 0);
    var another = session (wid, "Earlier");
    c.put (another, 0);
    string id = str (layout, "session_id");
    var older = automatic_row (c, id, uuid (), true, 100);
    older.set_boolean_member ("set_aside", true);
    var newer = automatic_row (c, id, wid, true, 200);
    var clean = automatic_row (c, id, uuid (), false, 300);
    var loose = automatic_row (c, "", uuid (), true, 400);
    var list = new Listing (c, wid, id);
    assert (list.associated (layout) && list.associated (another) && !list.associated (older));
    assert (list.group (loose) == 3);
    var missing = docs (older).get_object_element (0);
    missing.set_string_member ("source_status", "missing");
    var blocks = list.blocks ();
    assert (blocks.size == 3 && blocks[0].lead == layout && blocks[0].group == 0);
    assert (blocks[0].pending.size == 2 && blocks[0].pending[0] == newer && blocks[0].pending[1] == older);
    assert (blocks[0].clean.size == 1 && blocks[0].clean[0] == clean);
    assert (blocks[1].lead == another && blocks[2].lead == loose);
    list.filter = 1;
    assert (list.blocks ().size == 2 && list.blocks ()[0].pending.is_empty);
    list.filter = 2;
    assert (list.blocks ().size == 4 && list.includes (clean));
    list.filter = 3;
    assert (list.blocks ().size == 1 && list.blocks ()[0].lead == older);
    list.current_only = true;
    assert (list.blocks ().is_empty);
    missing.set_string_member ("source_status", "available");
    file.set_string_member ("source_status", "conflict");
    list.filter = 4;
    list.issues_only = true;
    assert (list.blocks ().size == 1 && list.blocks ()[0].lead == layout);
    list.issues_only = false;
    assert (list.blocks ().size == 2 && list.blocks ()[0].pending.size == 1);
    list.current_only = false;
    list.filter = 0;
    assert (list.blocks ()[0].pending.size == 2 && list.blocks ()[0].group == 0);
    file.set_string_member ("source_status", "available");
    assert (list.blocks ()[0].group == 1);
    layout.set_int_member ("saved_at", 1);
    another.set_int_member ("saved_at", 2);
    for (int order = 0; order < 4; order++) {
        list.order = order;
        foreach (bool desc in new bool[] {false, true}) {
            list.descending = desc;
            list.grouped = true;
            blocks = list.blocks ();
            int index = order == 0 ? (strcmp (id, str (another, "session_id")) > 0 ? 1 : 0) :
                ((order == 1) == desc ? 1 : 0);
            if (order == 0 && desc) index++;
            assert (blocks[index].lead == layout && blocks[index].pending[0] == newer);
            list.grouped = false;
            var flat = list.blocks ();
            assert (flat.size == 6);
            for (int i = 1; i < flat.size; i++)
                assert (list.compare (flat[i-1].lead, flat[i].lead) < 0);
        }
    }
    c.drop (id);
    list.grouped = true;
    assert (list.blocks ().size == 5 && list.group (older) == 3 && list.group (newer) == 1);
}

private Json.Object scratch (string text) {
    var d = document ("", "Unsaved Document");
    d.set_boolean_member ("modified", true);
    d.set_string_member ("draft_sha256", digest (text));
    d.set_string_member ("draft_object", digest (text));
    return d;
}

private string row_status (Catalog c, Json.Object s) {
    return string.joinv (", ", new Totals.of (c, s).labels ());
}

// A row counts what opening it brings back. Only the decision to offer a set
// leaves out drafts that its layout also holds.
private void status_counts () throws Error {
    var c = new Catalog (2);
    var layout = session (uuid (), "Project");
    docs (layout).add_object_element (document ("file:///input.txt", "input.txt"));
    docs (layout).add_object_element (scratch ("note"));
    c.put (layout, 0);
    var work = automatic_row (c, str (layout, "session_id"), uuid (), true, 100);
    docs (work).add_object_element (scratch ("note"));
    assert (row_status (c, layout) == "1 draft");
    assert (row_status (c, work) == "1 unsaved file, 1 draft" && c.pending_count (work) == 1);
    var tabs = docs (work);
    assert (tab_status (tabs.get_object_element (0), false) == "Unsaved");
    assert (tab_status (tabs.get_object_element (1), c.changed_drafts (work)[1]) == "Draft");

    // Both rows would say "1 draft" after an edit, so the count says more.
    tabs.remove_element (1);
    tabs.add_object_element (scratch ("longer note"));
    assert (row_status (c, work) == "1 unsaved file, 1 draft, changed" && c.pending_count (work) == 2);
    assert (c.changed_drafts (work)[1] && !c.changed_drafts (work)[0]);
    assert (tab_status (tabs.get_object_element (1), true) == "Draft\nChanged");
    tabs.add_object_element (scratch ("note"));
    assert (row_status (c, work) == "1 unsaved file, 2 drafts, 1 changed");
    // One stored copy covers one tab.
    tabs.add_object_element (scratch ("note"));
    assert (row_status (c, work) == "1 unsaved file, 3 drafts, 2 changed");

    // Without a layout there is nothing to differ from.
    c.drop (str (layout, "session_id"));
    assert (row_status (c, work) == "1 unsaved file, 3 drafts" && c.pending_count (work) == 4);
    assert (string.joinv (", ", new Totals ().labels ()) == "0 unsaved files");
}

// Recover "draft" for a file whose original text was "base".
private Json.Object edited (Snapshot snap, string path, Mounts table, bool lost = false) throws Error {
    durable (path, "base");
    var d = document (File.new_for_path (path).get_uri (), Path.get_basename (path));
    new Disk (d, {}, table).establish (d, "base");
    d.set_boolean_member ("modified", true);
    if (lost) {
        d.set_boolean_member ("detached", true);
        d.set_string_member ("source_status", "missing");
    }
    snap.add (d, "base", "draft");
    return d;
}

private void status_sources (string path, Mounts table) throws Error {
    private_dir (path);
    private_dir (path + "/private");
    var store = new Store (path + "/store", 2);
    store.read ();
    var snap = new Snapshot (session (uuid ()));
    string[] names = {"edited", "conflict", "missing", "matching", "returned", "rejoined", "private/file", "copy"};
    foreach (var name in names) edited (snap, path + "/" + name, table, name == "returned" || name == "rejoined");
    // A clean tab that lost its file opens normally once the file is back.
    var clean = document (File.new_for_path (path + "/edited").get_uri (), "clean");
    clean.set_boolean_member ("detached", true);
    clean.set_string_member ("source_status", "missing");
    snap.add (clean, null, null);
    var copy = docs (snap.record).get_object_element (7);
    copy.set_boolean_member ("appended_copy", true);
    copy.set_boolean_member ("detached", true);
    store.commit (snap, 0);
    var layout = new Snapshot (session (uuid (), "Places"));
    var place = new Json.Object ();
    place.set_string_member ("document_id", uuid ());
    place.set_string_member ("source_uri", File.new_for_path (path + "/private/file").get_uri ());
    place.set_boolean_member ("reference_only", true);
    layout.add (place, null, null);
    store.commit_layout (layout, 0, null, 0, store.claim (str (layout.record, "window_id")), () => {});

    durable (path + "/conflict", "other");
    assert (FileUtils.unlink (path + "/missing") == 0);
    foreach (var name in new string[] {"matching", "rejoined", "copy"}) durable (path + "/" + name, "draft");
    string before = read_text (store.path + "/catalog.json");
    var c = store.read ();
    check_sources (store, c, {path + "/private"}, table);
    var row = c.lookup (str (snap.record, "session_id"));
    string[] expected = {"Unsaved", "Unsaved\nConflict", "Unsaved\nSource missing", "", "Unsaved\nSource returned",
                         "", "Excluded", "Appended copy\nUnsaved", "Source returned"};
    assert (docs (row).get_length () == expected.length);
    for (uint i = 0; i < expected.length; i++) {
        string label = tab_status (docs (row).get_object_element (i), false);
        if (label != expected[i]) error ("Tab %u says “%s”, not “%s”", i, label, expected[i]);
    }
    // Edited, conflict, missing, returned and copy stay unsaved. All of them
    // except the first also need a decision.
    assert (row_status (c, row) == "5 unsaved files" && unresolved_tabs (row) == 4);
    var places = c.lookup (str (layout.record, "session_id"));
    assert (tab_status (docs (places).get_object_element (0), false) == "Reference only\nExcluded");
    assert (unresolved_tabs (places) == 0 && new Listing (c, uuid ()).group (places) == 2);

    // These are notes for the manager. What to offer and keep is unchanged.
    assert (before == read_text (store.path + "/catalog.json"));
    assert (c.pending_count (row) == 8);
    durable (store.path + "/objects/" + str (docs (row).get_object_element (0), "draft_object"), "broken");
    c = store.read ();
    check_sources (store, c, {}, table);
    row = c.lookup (str (snap.record, "session_id"));
    assert (flag (row, "damaged") && tab_status (docs (row).get_object_element (0), false) == "Unsaved\nDamaged");
}

internal void manager_tests (string path, Mounts table) throws Error {
    listing_tests ();
    status_counts ();
    status_sources (path, table);
    var a = document ("file:///shared.txt", "shared.txt");
    a.set_string_member ("source_sha256", digest ("original"));
    a.set_boolean_member ("uncertain", false);
    a.set_string_member ("encoding", "UTF-8");
    a.set_string_member ("newline", "LF");
    a.set_boolean_member ("implicit_newline", true);
    a.set_boolean_member ("bom", false);
    var b = duplicate (a);
    b.set_string_member ("document_id", uuid ());
    assert (same_draft (a, "original", "text", b, "original", "text"));
    assert (!same_draft (a, null, "text", b, null, "text"));
    assert (!same_draft (a, "original", "text", b, "new", "text"));
    assert (!same_draft (a, "original", "text", b, "original", "different"));
    foreach (string key in new string[] {"uncertain", "source_sha256", "encoding", "newline", "implicit_newline", "bom"}) {
        var unknown = duplicate (b);
        unknown.remove_member (key);
        assert (!same_draft (a, "original", "text", unknown, "original", "text"));
    }
    foreach (string key in new string[] {"uncertain", "bom", "bom_in_buffer"}) {
        var different = duplicate (b);
        different.set_boolean_member (key, true);
        assert (!same_draft (a, "original", "text", different, "original", "text"));
    }
}

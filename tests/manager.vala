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

internal void manager_tests () throws Error {
    listing_tests ();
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

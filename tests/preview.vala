// SPDX-FileCopyrightText: 2026 Peter Bolin
// SPDX-License-Identifier: GPL-3.0-only
using SessionSaverPlugin;

private string numbered (int count, int changed = 0, string text = "") {
    var lines = new StringBuilder ();
    for (int i = 1; i <= count; i++) {
        if (i > 1) lines.append_c ('\n');
        lines.append (i == changed ? text : "line %d".printf (i));
    }
    return lines.str;
}

private void check_page (Excerpt page, int first, int last, int total, string starts, string ends) {
    assert (page.first == first && page.last == last && page.total == total);
    assert (page.skipped == (first > 1));
    assert (page.text.has_prefix (starts) && page.text.has_suffix (ends) && page.text.validate ());
}

private void excerpt_tests () {
    check_page (new Excerpt (null, ""), 1, 1, 1, "", "");
    check_page (new Excerpt (null, "a\n"), 1, 2, 2, "a\n", "a\n");
    // Without a base, or without a change, start at the top.
    string original = numbered (1000);
    check_page (new Excerpt (null, original), 1, 200, 1000, "line 1\n", "\nline 200");
    check_page (new Excerpt (original, original), 1, 200, 1000, "line 1\n", "\nline 200");
    // Otherwise start three lines before the first change.
    check_page (new Excerpt (original, numbered (1000, 500, "new")), 497, 696, 1000,
                "line 497\nline 498\nline 499\nnew\nline 501\n", "\nline 696");
    check_page (new Excerpt (original, numbered (1000, 2, "new")), 1, 200, 1000, "line 1\nnew\n", "\nline 200");
    check_page (new Excerpt (original, original + "\nadded"), 997, 1001, 1001, "line 997\n", "\nadded");
    check_page (new Excerpt (original, numbered (900)), 897, 900, 900, "line 897\n", "\nline 900");
    check_page (new Excerpt (original, ""), 1, 1, 1, "", "");
    // Each kind of line ending counts once, and a page never splits CRLF.
    foreach (string end in new string[] {"\r\n", "\r"}) {
        string old = original.replace ("\n", end);
        check_page (new Excerpt (old, numbered (1000, 500, "new").replace ("\n", end)), 497, 696, 1000,
                    "line 497" + end + "line 498" + end, end + "line 696");
    }
    // One long line can hold a whole file. Show the change, not its start.
    string wide = string.nfill (100000, 'a');
    var page = new Excerpt (wide + "b", wide + "é" + wide);
    assert (page.skipped && page.first == 1 && page.last == 1 && page.total == 1);
    assert (page.text.length == Excerpt.MAX_BYTES && page.text.index_of ("é") == 200);
    // The size limit never cuts a character in half.
    var accents = new StringBuilder ("a");
    for (int i = 0; i < Excerpt.MAX_BYTES; i++) accents.append ("é");
    page = new Excerpt (null, accents.str);
    assert (page.text.length == Excerpt.MAX_BYTES - 1 && page.text.validate ());
    page = new Excerpt (accents.str + "x", accents.str + "y");
    assert (page.text.has_suffix ("éy") && page.text.validate ());
}

internal void preview_tests (string path, Mounts local) throws Error {
    excerpt_tests ();
    var store = new Store (path, 2);
    var w = new DraftWindow ();
    w.save (store, "first", "note");
    int64 saved = num (w.save (store, "second", "note"), "saved_at");
    string before = read_text (path + "/catalog.json");
    string previous = read_text (path + "/catalog.previous.json");

    // Another window may own the set. Reading takes neither its lease
    // nor a new generation.
    {
        var owner = store.claim (w.wid);
        var file = store.preview (w.id, w.file_id, {}, local);
        assert (file.page.text == "second" && file.saved_at == saved && file.note == "");
        assert (store.preview (w.id, w.note_id, {}, local).page.text == "note");
    }
    assert (before == read_text (path + "/catalog.json") && previous == read_text (path + "/catalog.previous.json"));

    // An excluded file keeps its stored draft, but no text leaves the store.
    var hidden = store.preview (w.id, w.file_id, {"/tmp"}, local);
    assert (hidden.page == null && hidden.note.contains ("Excluded"));
    assert (store.preview (w.id, w.note_id, {"/tmp"}, local).page.text == "note");

    // Encrypted drafts stay encrypted on disk.
    var sealed = store.migrate (path + "-sealed", new Gee.ArrayList<string> (), null, "test password");
    assert (sealed.preview (w.id, w.file_id, {}, local).page.text == "second");
    inspect_locked (path + "-sealed");
    var locked = new Store (path + "-sealed", 2);
    must_reject (() => locked.preview (w.id, w.file_id, {}, local));

    // Rows without text, and rows that have gone, say so.
    var place = new Json.Object ();
    place.set_string_member ("document_id", uuid ());
    place.set_string_member ("source_uri", "file:///media/usb/notes");
    place.set_boolean_member ("reference_only", true);
    string window = uuid ();
    var layout = new Snapshot (session (window, "layout"));
    layout.add (place, null, null);
    store.commit_layout (layout, 0, null, 0, store.claim (window), () => {});
    var reference = store.preview (str (layout.record, "session_id"), str (place, "document_id"), {}, local);
    assert (reference.page == null && reference.note.contains ("Only the location"));
    var damaged = new Store (path + "-damaged", 2);
    var x = new DraftWindow ();
    x.save (damaged, null, "only");
    var clean = damaged.preview (x.id, x.file_id, {}, local);
    assert (clean.page == null && clean.note.contains ("No unsaved text"));
    must_reject (() => damaged.preview (x.id, uuid (), {}, local));
    must_reject (() => damaged.preview (uuid (), x.file_id, {}, local));

    // Show the draft that a restore would fall back to, then neither.
    var y = new DraftWindow ();
    int64 first_save = num (y.save (damaged, "first", "note"), "saved_at");
    var tab = docs (y.save (damaged, "second", "note")).get_object_element (0);
    durable (damaged.path + "/objects/" + str (tab, "draft_object"), "broken");
    var earlier = damaged.preview (y.id, y.file_id, {}, local);
    assert (earlier.page.text == "first" && earlier.saved_at == first_save && earlier.note.contains ("earlier draft"));
    var prior = tab.get_object_member ("previous_draft");
    durable (damaged.path + "/objects/" + str (prior, "base_object"), "broken");
    var none = damaged.preview (y.id, y.file_id, {}, local);
    assert (none.page == null && none.note.contains ("damaged"));
    assert (damaged.preview (y.id, y.note_id, {}, local).page.text == "note");
}

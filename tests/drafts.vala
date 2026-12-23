// SPDX-FileCopyrightText: 2026 Peter Bolin
// SPDX-License-Identifier: GPL-3.0-only
using SessionSaverPlugin;

// Stable identities across captures, independent of order, content and name.
private class DraftWindow : Object {
    public string wid = uuid ();
    public string id = uuid ();
    public string file_id = uuid ();
    public string note_id = uuid ();
    public int64 generation;
    public string name = "";
    public string epoch = "";

    public Snapshot capture (string? text, string note, int cursor = 0) {
        var s = session (wid, name);
        s.set_string_member ("session_id", id);
        s.set_string_member ("active_document_id", cursor == 0 ? file_id : note_id);
        var snap = new Snapshot (s);
        var d = document ("file:///tmp/config", "config");
        d.set_string_member ("document_id", file_id);
        d.set_boolean_member ("modified", text != null);
        if (epoch != "") d.set_string_member ("draft_epoch", epoch);
        bool first = text == "first";
        d.set_string_member ("encoding", first ? "ISO-8859-1" : "UTF-8");
        d.set_string_member ("newline", first ? "CRLF" : "LF");
        d.set_string_member ("source_inode", first ? "123" : "456");
        d.set_int_member ("cursor_offset", cursor);
        d.set_int_member ("selection_bound", 0);
        snap.add (d, text == null ? null : (first ? "original" : "reloaded"), text);
        var scratch = document ("", "Untitled");
        scratch.set_string_member ("document_id", note_id);
        scratch.set_boolean_member ("modified", true);
        snap.add (scratch, null, note);
        return snap;
    }
    public Json.Object save (Store store, string? text, string note, int cursor = 0, bool closing = false) throws Error {
        var snap = capture (text, note, cursor);
        var c = store.commit (snap, generation, closing);
        generation = num (snap.record, "generation");
        assert (generation == num (c.lookup (id), "generation"));
        return snap.record;
    }
}

private void check_pair (Store store, DraftWindow w, string kind) throws Error {
    var s = store.read ().lookup (w.id);
    var tab = docs (s).get_object_element (0);
    var prior = tab.get_object_member ("previous_draft");
    assert (store.payload (prior, "base") == "original" && store.payload (prior, "draft") == "first");
    assert (!prior.has_member ("previous_draft"));
    string file = store.path + "/objects/" + str (tab, kind + "_object");
    durable (file, "bad checksum");
    bool damaged;
    var snap = store.restore (w.id, out damaged);
    assert (damaged && snap.recovery_notes.size == 1 && snap.recovery_notes[0].contains ("config"));
    var saved = new DateTime.from_unix_local (num (prior, "saved_at") / 1000000);
    assert (snap.recovery_notes[0].contains (saved.format ("%Y-%m-%d %H:%M:%S %Z")));
    assert (snap.payloads[w.file_id + "draft"] == "first" && snap.payloads[w.file_id + "base"] == "original");
    assert (snap.payloads[w.note_id + "draft"] == "newest β");
    var restored = docs (snap.record).get_object_element (0);
    assert (!restored.has_member ("saved_at") && !restored.has_member ("saved_generation"));
    assert (str (restored, "encoding") == "ISO-8859-1" && str (restored, "newline") == "CRLF");
    assert (str (restored, "source_inode") == "123");
    bool refused = false;
    try { store.migrate (store.path + "-invalid", new Gee.ArrayList<string> ()); }
    catch (IOError.INVALID_DATA e) { refused = true; }
    assert (refused && !FileUtils.test (store.path + "/moved", FileTest.EXISTS));
    // Even when both copies are damaged, preserve evidence and other tabs.
    durable (store.path + "/objects/" + str (prior, "draft_object"), "broken");
    var partial = store.restore (w.id, out damaged);
    assert (damaged && docs (partial.record).get_length () == 1 && partial.payloads[w.file_id + "base"] == null);
    assert (partial.payloads[w.note_id + "draft"] == "newest β");
    assert (docs (store.read ().lookup (w.id)).get_length () == 2);
}

internal void draft_tests (string path) throws Error {
    var store = new Store (path);
    var w = new DraftWindow ();
    var other = new DraftWindow ();
    int64 first_save = num (w.save (store, "first", "note α"), "saved_at");
    w.save (store, "second", "note α");
    int64 gen = w.generation;
    var manifest = read_text (path + "/catalog.json");
    var previous = read_text (path + "/catalog.previous.json");
    w.save (store, "second", "note α");
    w.save (store, "second", "note α", 2);
    assert (gen == w.generation && manifest == read_text (path + "/catalog.json"));
    assert (previous == read_text (path + "/catalog.previous.json"));
    var next = w.save (store, "second", "newest β", 2);
    assert (num (docs (next).get_object_element (0), "cursor_offset") == 2);
    var final_view = w.save (store, "second", "newest β", 3, true);
    assert (num (docs (final_view).get_object_element (0).get_object_member ("previous_draft"),
                 "saved_at") == first_save);
    assert (num (docs (final_view).get_object_element (0), "cursor_offset") == 3);
    assert (str (final_view, "active_document_id") == w.note_id);
    int64 saved = w.generation;
    w.save (store, "second", "newest β", 3, true);
    assert (saved == w.generation);
    other.save (store, "third", "unrelated");
    other.save (store, "fourth", "unrelated");
    store.usage (true);
    var moved = store.migrate (path + "-moved", new Gee.ArrayList<string> ());
    moved.usage (true);
    check_pair (store, w, "draft");
    check_pair (moved, w, "base");

    var clean = new Store (path + "-retire");
    var x = new DraftWindow ();
    x.save (clean, "first", "one");
    var dirty = x.save (clean, "second", "two");
    var old = docs (dirty).get_object_element (0).get_object_member ("previous_draft");
    var retired = x.save (clean, null, "two");
    assert (!docs (retired).get_object_element (0).has_member ("previous_draft"));
    clean.usage (true);
    assert (clean.payload (old, "draft") == "first"); // still in the previous catalog
    var edited = x.save (clean, "third", "two");
    assert (!docs (edited).get_object_element (0).has_member ("previous_draft"));
    assert (!FileUtils.test (clean.path + "/objects/" + str (old, "draft_object"), FileTest.EXISTS));
    x.epoch = uuid ();
    var after_save = x.save (clean, "fourth", "two");
    assert (!docs (after_save).get_object_element (0).has_member ("previous_draft"));

    var n = new DraftWindow ();
    n.name = "notes";
    n.save (clean, "first", "one");
    n.save (clean, "second", "two");
    var again = n.save (clean, "second", "two");
    assert (clean.read ().events.get_length () == 3);
    assert (!docs (again).get_object_element (0).has_member ("previous_draft"));
    var untitled = docs (again).get_object_element (1);
    assert (clean.payload (untitled.get_object_member ("previous_draft"), "draft") == "one");
    // Older trial records only identified the recovered generation.
    clean.change ((c) => {
        var tab = docs (c.lookup (n.id)).get_object_element (1);
        tab.get_object_member ("previous_draft").remove_member ("saved_at");
    });
    durable (clean.path + "/objects/" + str (untitled, "draft_object"), "bad");
    bool damaged;
    var restored = clean.restore (n.id, out damaged);
    assert (damaged && restored.payloads[n.note_id + "draft"] == "one");
    assert (restored.recovery_notes[0].contains ("(generation "));

    // A v1 named file has no per-document history. Use a still-available
    // matching tab in the old catalog without rolling back its neighbor.
    var legacy = new Store (path + "-v1");
    var v1 = new DraftWindow ();
    v1.name = "old";
    v1.save (legacy, "first", "one");
    var last = v1.save (legacy, "second", "two");
    var file = docs (last).get_object_element (0);
    durable (legacy.path + "/objects/" + str (file, "draft_object"), "broken");
    var copy = legacy.restore (v1.id, out damaged);
    assert (damaged && copy.payloads[v1.file_id + "draft"] == "first");
    assert (copy.payloads[v1.note_id + "draft"] == "two");

    // A damaged second draft must not displace the still-valid first
    // draft when a third is checkpointed by a live editing window.
    var live = new Store (path + "-live");
    var editor = new DraftWindow ();
    editor.save (live, "first", "note");
    var bad = docs (editor.save (live, "second", "note")).get_object_element (0);
    durable (live.path + "/objects/" + str (bad, "draft_object"), "broken");
    var third = docs (editor.save (live, "third", "note")).get_object_element (0);
    assert (live.payload (third.get_object_member ("previous_draft"), "draft") == "first");
}

// SPDX-License-Identifier: GPL-3.0-only
using SessionSaverPlugin;

// Keep the storage tests independent of GTK and the real mount table.
private Json.Object project_set (Store store, string name, string? text = null) throws Error {
    var row = session (uuid ());
    row.set_string_member ("current_session_id", name);
    var snap = new Snapshot (row);
    var doc = document (text == null ? "file:///project.txt" : "", "notes");
    doc.set_boolean_member ("modified", text != null);
    snap.add (doc, null, text);
    store.commit (snap, 0, true);
    return row;
}

private void reject_stale (Store store, Route old) throws Error {
    bool rejected = false;
    int64 generation = num (store.read ().root, "generation");
    try {
        Lease? unexpected;
        store.accept (old, true, new Snapshot (session (uuid ())), out unexpected);
    } catch (IOError.BUSY e) { rejected = true; }
    assert (rejected && generation == num (store.read ().root, "generation"));
}

internal void routing_tests (string path) throws Error {
    scratchpad_routing (path + "-notes");
    partial_routing (path + "-partial");
    var store = new Store (path, 2);
    var name = session ("", "Project");
    var other = session ("", "Project2");
    foreach (var s in new Json.Object[] {name, other})
        docs (s).add_object_element (document ("file:///project.txt", "project.txt"));
    string id = str (name, "session_id");
    store.change ((c) => { c.put (name, 0); c.put (other, 0); });
    assert (store.route (id).pending == null && store.route ("").target == null);

    var first = project_set (store, id, "older");
    var second = project_set (store, id, "newer");
    var clean = project_set (store, id);
    var aside = project_set (store, id, "set aside");
    var stopped = project_set (store, id, "stopped");
    var different = project_set (store, str (other, "session_id"), "other");
    string one = str (first, "session_id");
    string two = str (second, "session_id");
    string other_id = str (different, "session_id");
    store.change ((c) => {
        c.lookup (str (aside, "session_id")).set_boolean_member ("set_aside", true);
        c.lookup (str (stopped, "session_id")).set_boolean_member ("tracking_stopped", true);
        c.lookup (other_id).set_string_member ("opened_from", id);
        // Give the fixture deterministic checkpoint and closing times.
        foreach (var key in c.sessions.get_members ())
            if (!named (c.lookup (key))) c.lookup (key).set_null_member ("closed_at");
        c.lookup (other_id).set_int_member ("saved_at", 5);
        c.lookup (one).set_int_member ("saved_at", 10);
        c.lookup (two).set_int_member ("saved_at", 10);
        c.lookup (str (clean, "session_id")).set_int_member ("saved_at", 20);
    });
    assert (str (store.route (id).pending, "session_id") == (strcmp (one, two) < 0 ? one : two));
    store.change ((c) => c.lookup (two).set_int_member ("saved_at", 11));
    assert (str (store.route ("").target, "session_id") == str (clean, "session_id"));
    assert (str (store.route (str (other, "session_id")).pending, "session_id") == other_id);
    store.change ((c) => c.lookup (one).set_int_member ("closed_at", 25));
    assert (str (store.route ("").target, "session_id") == one);
    assert (str (store.route (id).pending, "session_id") == two);
    store.change ((c) => c.lookup (one).set_int_member ("closed_at", 2));
    assert (str (store.route ("").target, "session_id") == str (clean, "session_id"));
    var preview = store.route (id);
    assert (str (preview.pending, "session_id") == two);
    var peer = new Store (path, 2);
    {
        var live = peer.claim (str (first, "window_id"));
        assert (live.owns (path + "/locks/" + str (first, "window_id")));
        var priority = store.route (id);
        assert (priority.owners.size == 1 && priority.pending == null);
        assert (str (priority.owners[0], "session_id") == one);
        reject_stale (store, preview);
        var also_live = peer.claim (str (clean, "window_id"));
        assert (also_live.owns (path + "/locks/" + str (clean, "window_id")));
        assert (store.route (id).owners.size == 2);
        assert (str (store.route ("").target, "session_id") == two);
    }

    var fresh = session (uuid ());
    Lease? held;
    var c = store.accept (preview, true, new Snapshot (fresh), out held);
    string fresh_id = str (fresh, "session_id");
    assert (flag (c.lookup (two), "set_aside") && !flag (c.lookup (one), "set_aside"));
    assert (num (c.lookup (two), "saved_at") == 11 && c.events.get_length () == 0);
    assert (str (c.lookup (fresh_id), "opened_from") == id && peer.route (id).owners.size == 1);
    assert (str (peer.route (id).owners[0], "session_id") == fresh_id);
    held = null;
    assert (str (store.route (id).pending, "session_id") == one);
    store.change ((data) => {
        data.lookup (two).set_boolean_member ("announced", true);
        data.lookup (two).set_boolean_member ("tracking_stopped", true);
    });
    c = store.accept (store.route (two), false, null, out held);
    var resumed = c.lookup (two);
    foreach (var key in new string[] {"set_aside", "tracking_stopped", "announced"})
        assert (!flag (resumed, key));
    assert (held != null && num (resumed, "closed_at") == 0 && num (resumed, "saved_at") == 11);
    assert (store.payload (docs (resumed).get_object_element (0), "draft") == "newer");
    assert (peer.route (two).owners.size == 1);
    rejected_delete (peer, resumed);
    held = null;
    preview = store.route (id);
    store.manage (name, "Renamed");
    reject_stale (store, preview);
    assert (str (store.route (id).pending, "session_id") == two);

    // Canceling an activation or failing publication must not put work
    // aside or leave an owner that suppresses future offers.
    var canceled = new Cancellable ();
    canceled.cancel ();
    bool failed = false;
    try { store.accept (store.route (id), true, new Snapshot (session (uuid ())), out held, canceled); }
    catch (IOError.CANCELLED e) { failed = true; }
    assert (failed && !flag (store.read ().lookup (two), "set_aside"));
    var full = new PublicationStore (path, "full", 2);
    failed = false;
    try { full.accept (store.route (id), true, new Snapshot (session (uuid ())), out held); }
    catch (FileError.NOSPC e) { failed = true; }
    assert (failed && str (store.route (id).pending, "session_id") == two);
}

private void partial_routing (string path) throws Error {
    var store = new Store (path, 2);
    var name = session ("", "Project");
    docs (name).add_object_element (document ("file:///project.txt", "project.txt"));
    store.change ((c) => c.put (name, 0));
    string id = str (name, "session_id");
    var original = project_set (store, id, "keep");
    string old_id = str (original, "session_id");
    var preview = store.route (id);
    var copy = new Snapshot (session (uuid ()));
    string copy_id = str (copy.record, "session_id");
    var tab = document ("", "recovered");
    tab.set_boolean_member ("modified", true);
    copy.add (tab, null, "keep");
    Lease? held;
    var full = new PublicationStore (path, "full", 2);
    bool failed = false;
    try { full.accept (preview, false, copy, out held); }
    catch (FileError.NOSPC e) { failed = true; }
    assert (failed && store.read ().lookup (copy_id) == null);
    assert (str (store.route (id).pending, "session_id") == old_id);

    var c = store.accept (preview, false, copy, out held);
    assert (held != null && flag (c.lookup (old_id), "set_aside"));
    assert (num (c.lookup (old_id), "saved_at") == num (original, "saved_at"));
    assert (str (store.route (id).owners[0], "session_id") == copy_id);
    assert (str (store.route (old_id).target, "session_id") == old_id);
    assert (c.events.get_length () == 0);
    held = null;
    // Simulate process loss before the first periodic checkpoint.
    assert (str (store.route (id).pending, "session_id") == copy_id);
    foreach (string key in new string[] {old_id, copy_id})
        assert (store.payload (docs (store.read ().lookup (key)).get_object_element (0), "draft") == "keep");
}

private void scratchpad_routing (string path) throws Error {
    var store = new Store (path, 2);
    store.read ();
    var layout = new Snapshot (session (uuid (), "Notes"));
    var note = document ("", "Original scratchpad");
    note.set_boolean_member ("modified", true);
    layout.add (note, null, "saved");
    string id = str (layout.record, "session_id");
    var held = store.claim (str (layout.record, "window_id"));
    store.commit_layout (layout, 0, null, 0, held, () => {});
    var matching = project_set (store, id, "saved");
    assert (store.route (id).pending == null && count (matching) == 1);
    var c = store.read ();
    var tab = docs (matching).get_object_element (0);
    assert (str (tab, "document_id") != str (note, "document_id"));
    assert (c.pending_count (matching) == 0);

    // Compare one-to-one and only against untitled copies of this name.
    var extra = duplicate (tab);
    extra.set_string_member ("document_id", uuid ());
    docs (matching).add_object_element (extra);
    assert (c.pending_count (matching) == 1);
    docs (matching).remove_element (1);
    tab.set_string_member ("source_uri", "file:///sourced");
    assert (c.pending_count (matching) == 1);
    tab.set_string_member ("source_uri", "");
    c.drop (id);
    assert (c.pending_count (matching) == 1);

    var changed = project_set (store, id, "different");
    var aside = project_set (store, id, "saved");
    string aside_id = str (aside, "session_id");
    store.change ((data) => data.lookup (aside_id).set_boolean_member ("set_aside", true));
    store.retention = 1;
    var latest = project_set (store, id, "saved");
    var after = store.read ();
    assert (after.lookup (str (matching, "session_id")) == null);
    assert (after.lookup (str (latest, "session_id")) != null && after.lookup (aside_id) != null);
    var route = store.route (id);
    assert (route.pending_edits == 1 && str (route.pending, "session_id") == str (changed, "session_id"));
}

private void rejected_delete (Store peer, Json.Object entry) throws Error {
    bool denied = false;
    try { peer.manage (entry, null); }
    catch (IOError.BUSY e) { denied = true; }
    assert (denied);
}

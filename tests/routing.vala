// SPDX-FileCopyrightText: 2026 Peter Bolin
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
    waiting_tests (path + "-waiting");
    waiting_without_resume (path + "-no-resume");
    scratchpad_routing (path + "-notes");
    partial_routing (path + "-partial");
    unnamed_partial (path + "-unnamed");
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

private void waiting_tests (string path) throws Error {
    var store = new PublicationStore (path, "", 2);
    var peer = new Store (path, 2);
    var ids = new Gee.HashMap<string,string> ();
    foreach (var note in new string[] {"idle", "boundary", "older", "later", "aside", "stopped",
                                       "already", "owned", "reference", "changed", "gone"})
        ids[note] = str (project_set (store, "", note), "session_id");
    var clean = project_set (store, "");
    string clean_id = str (clean, "session_id");
    int64 reference = 10 * TimeSpan.DAY;
    var initial = store.change ((c) => {
        foreach (var id in c.sessions.get_members ()) {
            c.lookup (id).set_int_member ("saved_at", 1);
            c.lookup (id).set_null_member ("closed_at");
        }
        c.lookup (ids["boundary"]).set_int_member ("closed_at", reference - 3 * TimeSpan.DAY);
        c.lookup (ids["older"]).set_int_member ("closed_at", reference - 3 * TimeSpan.DAY - 1);
        c.lookup (ids["later"]).set_int_member ("closed_at", reference + 1);
        c.lookup (ids["aside"]).set_boolean_member ("set_aside", true);
        c.lookup (ids["stopped"]).set_boolean_member ("tracking_stopped", true);
        c.lookup (ids["already"]).set_boolean_member ("announced", true);
        c.lookup (ids["reference"]).set_int_member ("saved_at", reference);
        c.lookup (ids["reference"]).set_int_member ("closed_at", reference + TimeSpan.DAY * 2);
    });
    var preview = store.route ("");
    assert (str (preview.target, "session_id") == ids["reference"]);
    WaitingNotice plain, explicit;
    store.read_startup (true, out plain);
    store.read_startup (false, out explicit);
    // Change availability and ownership after preview. A window that
    // first appears during startup belongs to a future launch.
    var held = peer.claim (str (initial.lookup (ids["owned"]), "window_id"));
    peer.change ((c) => {
        c.lookup (ids["changed"]).set_boolean_member ("tracking_stopped", true);
        c.drop (ids["gone"]);
    });
    Lease? resumed;
    store.accept (preview, false, null, out resumed);
    string recent = str (project_set (peer, "", "new"), "session_id");
    var before = peer.change ((c) => c.lookup (recent).set_null_member ("closed_at"));
    assert (num (before.lookup (ids["reference"]), "closed_at") == 0);
    var guard = new Cancellable ();
    int windows = 0;
    bool failed = false;
    store.mode = "full";
    try { store.announce (plain, preview.target, guard, out windows); }
    catch (FileError.NOSPC e) { failed = true; }
    store.mode = "";
    assert (failed && encode (before.root) == encode (peer.read ().root));
    var cancelled = new Cancellable ();
    cancelled.cancel ();
    failed = false;
    try { store.announce (plain, preview.target, cancelled, out windows); }
    catch (IOError.CANCELLED e) { failed = true; }
    assert (failed && encode (before.root) == encode (peer.read ().root));

    var after = store.announce (plain, preview.target, guard, out windows);
    assert (windows == 3 && num (after.root, "generation") == num (before.root, "generation") + 1);
    foreach (var id in new string[] {ids["idle"], ids["boundary"], ids["later"]}) {
        var row = after.lookup (id);
        assert (flag (row, "announced") && !flag (row, "set_aside"));
        assert (num (row, "saved_at") == 1 && num (row, "closed_at") == num (before.lookup (id), "closed_at"));
        assert (row.get_array_member ("documents").equal (docs (before.lookup (id))));
    }
    foreach (var id in new string[] {ids["older"], ids["aside"], ids["stopped"], ids["already"], ids["owned"], ids["reference"], ids["changed"], recent, clean_id})
        assert (after.lookup (id).equal (before.lookup (id)));
    int writes = store.writes;
    store.announce (plain, preview.target, guard, out windows);
    assert (windows == 0 && writes == store.writes);
    peer.announce (explicit, null, guard, out windows);
    assert (windows == 0);
    assert (held != null && resumed != null);
    held = null;
    // An explicit launch should count every unclaimed crash, irrespective
    // of age, but leave normally closed work eligible for a plain launch.
    WaitingNotice files;
    store.read_startup (false, out files);
    var other = peer.announce (files, null, guard, out windows);
    assert (windows == 2 && flag (other.lookup (recent), "announced") && flag (other.lookup (ids["owned"]), "announced"));
    assert (!flag (other.lookup (ids["older"]), "announced") && !flag (other.lookup (ids["reference"]), "announced"));
    // Resuming clears the mark. Release the lease without a normal close.
    Lease? again;
    var reset = store.accept (store.route (ids["idle"]), false, null, out again);
    assert (!flag (reset.lookup (ids["idle"]), "announced"));
    again = null;
    store.read_startup (false, out files);
    after = peer.announce (files, null, guard, out windows);
    assert (windows == 1 && flag (after.lookup (ids["idle"]), "announced"));
}

private void waiting_without_resume (string path) throws Error {
    var store = new Store (path, 2);
    var peer = new Store (path, 2);
    var ids = new Gee.HashMap<string,string> ();
    foreach (var note in new string[] {"boundary", "older", "claimed"})
        ids[note] = str (project_set (store, "", note), "session_id");
    // A clean set can define the cutoff without being a notice candidate.
    string clean = str (project_set (store, ""), "session_id");
    int64 reference = 10 * TimeSpan.DAY;
    store.change ((c) => {
        foreach (var id in c.sessions.get_members ()) {
            var s = c.lookup (id);
            s.set_int_member ("saved_at", id == clean ? reference : 1);
            s.set_int_member ("closed_at", id == clean ? reference : reference - 3 * TimeSpan.DAY);
        }
        c.lookup (ids["older"]).set_int_member ("closed_at", reference - 3 * TimeSpan.DAY - 1);
    });
    WaitingNotice waiting;
    var initial = store.read_startup (true, out waiting);
    // A later close must neither enter the count nor move the cutoff.
    var held = peer.claim (str (initial.lookup (ids["claimed"]), "window_id"));
    string later = str (project_set (peer, "", "new"), "session_id");
    assert (str (store.route ("").target, "session_id") == later);
    int windows;
    var after = store.announce (waiting, null, new Cancellable (), out windows);
    assert (held != null && windows == 1 && flag (after.lookup (ids["boundary"]), "announced"));
    foreach (var id in new string[] {ids["older"], ids["claimed"], clean, later})
        assert (!flag (after.lookup (id), "announced"));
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

private void unnamed_partial (string path) throws Error {
    var store = new PublicationStore (path, "", 2);
    var original = new Snapshot (session (uuid ()));
    var copy = new Snapshot (session (uuid ()));
    foreach (var text in new string[] {"keep", "skipped"}) {
        var tab = document ("", text);
        tab.set_boolean_member ("modified", true);
        original.add (tab, null, text);
        if (text == "keep") {
            var kept = duplicate (tab);
            kept.set_string_member ("document_id", uuid ());
            copy.add (kept, null, text);
        }
    }
    var before = store.commit (original, 0, true);
    string id = str (original.record, "session_id");
    var preview = store.route ("");
    Lease? held;
    bool failed = false;
    store.mode = "full";
    try { store.accept (preview, false, copy, out held); }
    catch (FileError.NOSPC e) { failed = true; }
    assert (failed && encode (store.read ().root) == encode (before.root));
    store.mode = "";
    var c = store.accept (preview, false, copy, out held);
    assert (held != null && flag (c.lookup (id), "set_aside"));
    assert (store.route ("").target == null && c.events.get_length () == 0);
    held = null;
    assert (str (store.route ("").target, "session_id") == str (copy.record, "session_id"));
    // Opening the original directly must still recover the omitted draft.
    c = store.accept (store.route (id), false, null, out held);
    assert (held != null && !flag (c.lookup (id), "set_aside"));
    assert (store.payload (docs (c.lookup (id)).get_object_element (1), "draft") == "skipped");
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
    WaitingNotice waiting;
    var c = store.read_startup (true, out waiting);
    var tab = docs (matching).get_object_element (0);
    assert (str (tab, "document_id") != str (note, "document_id"));
    assert (c.pending_count (matching) == 0);
    assert (!waiting.has_others (null));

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
    assert (string.joinv (" · ", route.totals.labels ()) == "1 draft, changed" && str (route.pending, "session_id") == str (changed, "session_id"));
}

private void rejected_delete (Store peer, Json.Object entry) throws Error {
    bool denied = false;
    try { peer.manage (entry, null); }
    catch (IOError.BUSY e) { denied = true; }
    assert (denied);
}

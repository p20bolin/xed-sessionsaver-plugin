// SPDX-FileCopyrightText: 2026 Peter Bolin
// SPDX-License-Identifier: GPL-3.0-only
using SessionSaverPlugin;

// Run the real commit path with deterministic failure points. Only the
// disposable store-tests executable has this subclass or child entry point.
private class PublicationStore : Store {
    public string mode;
    public Subprocess? cleaner;
    public int writes;
    public PublicationStore (string folder, string action, int version = 1) {
        base (folder, version);
        mode = action;
    }
    protected override void publish_file (string file, string data) throws Error {
        writes++;
        bool object_file = file.has_prefix (path + "/objects/");
        if (mode == "draft-full" && object_file)
            throw new FileError.NOSPC ("No space left for a draft.");
        if (mode == "full" && file == path + "/catalog.json")
            throw new FileError.NOSPC ("No space left in test store.");
        base.publish_file (file, data);
        if ((mode == "object" && object_file) ||
            (mode == "catalog" && file == path + "/catalog.previous.json"))
            Posix._exit (42);
        if (mode == "race" && object_file && cleaner == null) {
            cleaner = new Subprocess (SubprocessFlags.STDOUT_PIPE, "/proc/self/exe",
                                      "--publication-test", path, "cleanup");
            var stream = new DataInputStream (cleaner.get_stdout_pipe ());
            assert (stream.read_line () == "locked");
        }
    }
}

internal int publication_child (string folder, string action) throws Error {
    var store = new PublicationStore (folder, action);
    if (action == "cleanup") {
        try {
            new Lease (folder + "/locks/writer");
            return 1; // An object was visible without the writer lock.
        } catch (IOError.BUSY e) {
            stdout.printf ("locked\n");
            stdout.flush ();
        }
        store.usage (true);
        return 0;
    }
    if (action != "object" && action != "catalog") return 1;
    var c = store.read ();
    var old = c.lookup (c.sessions.get_members ().data);
    var w = new DraftWindow ();
    w.wid = str (old, "window_id");
    w.id = str (old, "session_id");
    w.generation = num (old, "generation");
    w.file_id = str (docs (old).get_object_element (0), "document_id");
    w.note_id = str (docs (old).get_object_element (1), "document_id");
    w.save (store, "interrupted-" + action, "notes");
    return 1;
}

internal void publication_tests (string folder) throws Error {
    var store = new PublicationStore (folder, "");
    var w = new DraftWindow ();
    w.save (store, "first", "notes");
    w.save (store, "second", "notes");
    int writes = store.writes;
    w.save (store, "second", "notes", 3);
    assert (writes == store.writes);
    var original = read_text (folder + "/catalog.json");
    foreach (var mode in new string[] {"object", "catalog"}) {
        var child = new Subprocess (SubprocessFlags.NONE, "/proc/self/exe", "--publication-test", folder, mode);
        child.wait ();
        assert (child.get_if_exited () && child.get_exit_status () == 42);
        assert (read_text (folder + "/catalog.json") == original);
        store.usage (true);
        bool damaged;
        var snap = store.restore (w.id, out damaged);
        assert (!damaged && snap.payloads[w.file_id + "draft"] == "second");
    }
    store.mode = "full";
    bool refused = false;
    try { w.save (store, "third", "notes"); } catch (FileError.NOSPC e) { refused = true; }
    assert (refused && read_text (folder + "/catalog.json") == original);
    store.mode = "race";
    var saved = w.save (store, "third", "notes");
    assert (store.cleaner != null && store.cleaner.wait_check ());
    var tab = docs (saved).get_object_element (0);
    assert (store.payload (tab, "draft") == "third");
    assert (store.payload (tab.get_object_member ("previous_draft"), "draft") == "second");
    durable (folder + "/catalog.json", "{");
    refused = false;
    try { store.usage (true); } catch (IOError.INVALID_DATA e) { refused = true; }
    assert (refused);
    var c = store.read ();
    assert (c.fallback);
    var prior = docs (c.lookup (w.id)).get_object_element (0);
    assert (store.payload (prior, "draft") == "second");
    assert (store.payload (prior.get_object_member ("previous_draft"), "draft") == "first");
    assert (store.payload (tab, "draft") == "third");
}

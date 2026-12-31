// SPDX-FileCopyrightText: 2026 Peter Bolin
// SPDX-License-Identifier: GPL-3.0-only
using SessionSaverPlugin;

// Test the actual store entry points without running Xed with privileges.
private class PrivacyStore : Store {
    public bool root;
    public string? interrupt;
    public bool after;
    public Verify? before_batch;
    public PrivacyStore (string folder) { base (folder, 2); }
    protected override void remove_old_files (Gee.List<string> candidates, int64 cutoff) throws Error {
        if (before_batch != null) before_batch ();
        base.remove_old_files (candidates, cutoff);
    }
    protected override Posix.uid_t effective_uid () {
        return root ? (Posix.uid_t) 0 : Posix.geteuid ();
    }
    protected override void publish_file (string file, string text) throws Error {
        if (file != interrupt || after) base.publish_file (file, text);
        if (file == interrupt) throw new IOError.FAILED ("Simulated interruption.");
    }
}

private void private_modes (string path) throws Error {
    var store = new PrivacyStore (path);
    store.root = true;
    var ids = new Gee.ArrayList<string> ();
    int rejected = 0;
    try { store.read (); } catch (IOError.PERMISSION_DENIED e) { rejected++; }
    try { store.claim (uuid ()); } catch (IOError.PERMISSION_DENIED e) { rejected++; }
    try { store.migrate (path + "-copy", ids); } catch (IOError.PERMISSION_DENIED e) { rejected++; }
    try { store.usage (true); } catch (IOError.PERMISSION_DENIED e) { rejected++; }
    assert (rejected == 4 && !FileUtils.test (path, FileTest.EXISTS) &&
            !FileUtils.test (path + "-copy", FileTest.EXISTS));
    store.root = false;
    store.read ();
    assert (Posix.symlink (path, path + "-alias") == 0);
    rejected = 0;
    try { new Store (path + "-alias/sub").read (); } catch (IOError.PERMISSION_DENIED e) { rejected++; }
    foreach (int mode in new int[] {0755, 0705, 0500}) {
        assert (Posix.chmod (path, mode) == 0);
        try { store.read (); } catch (IOError.PERMISSION_DENIED e) { rejected++; }
    }
    assert (rejected == 4 && Posix.chmod (path, 0700) == 0);
    string lock = path + "/locks/writer";
    // Simulate effective file modes, including permission masks exposed
    // by filesystems that do not implement Unix per-file modes.
    foreach (int mode in new int[] {0777, 0644, 0660, 0400, 0700}) {
        assert (Posix.chmod (lock, mode) == 0);
        bool denied = false;
        try { store.read (); } catch (Error e) { denied = true; }
        assert (denied);
    }
    assert (Posix.chmod (lock, 0600) == 0);
    assert (Posix.link (lock, path + "/second-link") == 0);
    bool unsafe = false;
    try { store.read (); } catch (Error e) { unsafe = true; }
    assert (unsafe);
}

private void limit_boundaries (string path, Mounts mounts) throws Error {
    var d = document (File.new_for_path (path).get_uri (), "test");
    foreach (int limit in new int[] {LAYOUT_LIMIT, 1024 * 1024}) {
        foreach (int delta in new int[] {-1, 0, 1}) {
            FileUtils.set_contents (path, string.nfill (limit + delta, 'a'));
            var disk = new Disk (d, {}, mounts, limit);
            var tab = new LayoutTab (d, "test", false, false, false, limit);
            tab.classify (mounts, {});
            assert (disk.size == limit + delta);
            if (delta <= 0) {
                assert (disk.status == "available" && disk.text.length == limit + delta);
                assert (tab.kind == Coverage.COVERED);
                if (delta == 0) {
                    var tracked = duplicate (d);
                    disk.establish (tracked, disk.text);
                    assert (new Disk (tracked, {}, mounts, limit - 1).raw_hash == "");
                    assert (Disk.matches_source (tracked));
                    FileUtils.set_contents (path, string.nfill (limit - 1, 'a') + "b");
                    assert (!Disk.matches_source (tracked));
                }
            } else {
                assert (disk.status == "over size limit" && disk.text == null && disk.raw_hash == "");
                assert (tab.kind == Coverage.REFERENCE && tab.reference ().get_size () == 3);
            }
        }
    }
}

private void transfer_checks (string path) throws Error {
    var store = new PrivacyStore (path);
    var wid = uuid ();
    var first = make_snapshot (wid, "", "draft one");
    var initial = store.commit (first, 0);
    var id = str (first.record, "session_id");
    var docid = str (docs (first.record).get_object_element (0), "document_id");
    var second = make_snapshot (wid, "", "draft two", id, docid);
    var last = store.commit (second, num (initial.lookup (id), "generation"));
    var owner = store.claim (wid);
    var ids = new Gee.ArrayList<string> ();
    ids.add (wid);
    var locks = new Gee.ArrayList<Lease> ();
    string dest = path + "-failed";
    store.interrupt = dest + "/catalog.json";
    bool interrupted = false;
    try { store.migrate (dest, ids, locks); } catch (IOError.FAILED e) { interrupted = true; }
    assert (interrupted && locks.is_empty && !regular (path + "/moved"));
    assert (encode (store.read ().root) == encode (last.root) && store.in_use (last.lookup (id)));
    var moved = store.migrate (path + "-ok", ids, locks);
    assert (locks.size == 1 && moved.in_use (last.lookup (id)));
    assert (read_text (path + "/moved") == moved.path);
    assert (read_text (path + "/catalog.previous.json") == read_text (moved.path + "/catalog.previous.json"));
    var d = docs (moved.read ().lookup (id)).get_object_element (0);
    assert (moved.payload (d, "draft") == "draft two");
    assert (moved.payload (d.get_object_member ("previous_draft"), "draft") == "draft one");
    assert (owner.owns (path + "/locks/" + wid));
}

private void forget_one_tab (string path) throws Error {
    var store = new PrivacyStore (path);
    var wid = uuid ();
    var owner = store.claim (wid);
    var first = make_snapshot (wid, "", "private");
    var id = str (first.record, "session_id");
    var d = docs (first.record).get_object_element (0);
    var tab = str (d, "document_id");
    var uri = str (d, "source_uri");
    // The same path can appear twice after Append, and the layout has
    // its own reference to the very same document ID.
    var sibling = document (uri, "other copy");
    sibling.set_boolean_member ("modified", true);
    first.add (sibling, "original", "shared");
    first.record.set_string_member ("active_document_id", tab);
    first.record.set_string_member ("preview_name", "private");
    var layout = new Snapshot (session (wid, "Layout"));
    var lid = str (layout.record, "session_id");
    var reference = document (uri, "test");
    reference.set_string_member ("document_id", tab);
    layout.add (reference, null, null);
    var saved = store.commit_layout (layout, 0, first, 0, owner, () => {});
    var expected = num (saved.lookup (id), "generation");
    string object_path = path + "/objects/" + str (d, "draft_object");
    var other = make_snapshot (uuid (), "", "shared", null, tab);
    store.commit (other, 0); // Force the private version into both catalogs.
    string? warning;
    bool rejected = false;
    try { store.forget_tab (id, wid, tab, expected, null, out warning); }
    catch (IOError.BUSY e) { rejected = true; }
    assert (rejected);
    rejected = false;
    try { store.forget_tab (id, wid, tab, expected + 1, owner, out warning); }
    catch (IOError.BUSY e) { rejected = true; }
    assert (rejected && regular (object_path));

    store.interrupt = path + "/catalog.json";
    var partial = store.forget_tab (id, wid, tab, expected, owner, out warning);
    assert (warning != null && regular (object_path) && docs (partial.lookup (id)).get_length () == 2);
    store.interrupt = null;
    var cleaned = store.forget_tab (id, wid, tab, expected, owner, out warning);
    var row = cleaned.lookup (id);
    assert (warning == null && !regular (object_path) && !row.has_member ("preview_name"));
    assert (docs (row).get_length () == 1 && str (row, "active_document_id") == str (sibling, "document_id"));
    assert (store.payload (docs (row).get_object_element (0), "draft") == "shared");
    assert (store.payload (docs (row).get_object_element (0), "base") == "original");
    assert (encode (cleaned.lookup (lid)) == encode (saved.lookup (lid)) && cleaned.events.get_length () == 1);
    assert (docs (cleaned.lookup (str (other.record, "session_id"))).get_length () == 1);
    assert (!read_text (path + "/catalog.previous.json").contains (str (d, "draft_object")));
    rejected = false;
    try { store.commit (make_snapshot (wid, "", "private", id, tab), expected); }
    catch (IOError.BUSY e) { rejected = true; }
    assert (rejected);
}

private void remove_records (string path) throws Error {
    var store = new PrivacyStore (path);
    var mine = new Gee.ArrayList<Lease> ();
    var wid = uuid ();
    var first = make_snapshot (wid, "", "private draft");
    string id = str (first.record, "session_id");
    var d = docs (first.record).get_object_element (0);
    string docid = str (d, "document_id");
    var files = new string[] {Path.build_filename (Environment.get_tmp_dir (), wid)};
    var original = store.commit (first, 0);
    // Reuse a content object in an unrelated, retained session.
    var other = make_snapshot (uuid (), "", "shared");
    store.commit (other, 0);
    var preview = store.review_exclusions (files, mine);
    assert (preview.files.size == 1 && preview.draft_count == 1);
    var next = make_snapshot (wid, "", "shared", id, docid);
    var updated = store.commit (next, num (original.lookup (id), "generation"));
    bool stale = false;
    try { store.review_exclusions (files, mine, preview); } catch (IOError.BUSY e) { stale = true; }
    assert (stale && encode (store.read ().root) == encode (updated.root));
    preview = store.review_exclusions (files, mine);
    assert (preview.sessions.size == 1 && preview.draft_count == 2);
    Lease? foreign = store.claim (wid);
    stale = false;
    try { store.review_exclusions (files, mine, preview); } catch (IOError.BUSY e) { stale = true; }
    assert (stale);
    var blocked = store.review_exclusions (files, mine);
    assert (blocked.blocked.size == 1);
    store.review_exclusions (files, mine, blocked);
    assert (store.read ().lookup (id) != null && foreign.owns (path + "/locks/" + wid));
    foreign = null;

    // Stop after the previous catalog, then after the current catalog
    // but before object collection. Each restart must be safe to retry.
    store.interrupt = path + "/catalog.json";
    foreach (bool after in new bool[] {false, true}) {
        store.after = after;
        preview = store.review_exclusions (files, mine);
        bool failed = false;
        try { store.review_exclusions (files, mine, preview); } catch (IOError.FAILED e) { failed = true; }
        assert (failed && (store.read ().lookup (id) == null) == after);
        assert (!read_text (path + "/catalog.previous.json").contains (wid));
    }
    store.interrupt = null;
    preview = store.review_exclusions (files, mine);
    assert (preview.sessions.is_empty);
    string object_path = path + "/objects/" + str (d, "draft_object");
    assert (regular (object_path));
    var cleaned = store.review_exclusions (files, mine, preview);
    assert (cleaned.removed_files == 1 && cleaned.removed_bytes == "private draft".length);
    assert (cleaned.remaining_bytes == store.usage (false));
    assert (!regular (object_path) && !read_text (path + "/catalog.json").contains (wid));
    var empty = store.review_exclusions (files, mine, preview);
    assert (empty.removed_files == 0 && empty.removed_bytes == 0);
    // The standalone button must report the deleted copies separately
    // from the storage total that stays visible in preferences.
    durable (path + "/objects/" + uuid (), "one");
    durable (path + "/objects/" + uuid (), "two");
    int count;
    int64 bytes;
    assert (store.usage (false, out count, out bytes) == empty.remaining_bytes + 6);
    assert (count == 0 && bytes == 0);
    assert (store.usage (true, out count, out bytes) == empty.remaining_bytes);
    assert (count == 2 && bytes == 6);
    assert (store.usage (true, out count, out bytes) == empty.remaining_bytes);
    assert (count == 0 && bytes == 0);
    var remaining = store.read ().lookup (str (other.record, "session_id"));
    assert (store.payload (docs (remaining).get_object_element (0), "draft") == "shared");

    // A previous-only session must be discoverable, including via its
    // last known resolved location when the lexical alias is long gone.
    var hidden = make_snapshot (wid, "", "previous only");
    var meta = docs (hidden.record).get_object_element (0);
    meta.set_string_member ("source_mount", "/");
    meta.set_string_member ("source_relative_path", "old-disk/private/config");
    store.commit (hidden, 0);
    store.manage (hidden.record, null);
    string[] rules = {"/old-disk/private"};
    preview = store.review_exclusions (rules, mine);
    assert (preview.draft_count == 1);
    var orphan = path + "/objects/" + uuid ();
    durable (orphan, "unrelated");
    cleaned = store.review_exclusions (rules, mine, preview);
    assert (cleaned.removed_files == 2 && cleaned.removed_bytes == "previous only".length + "unrelated".length);
    assert (!regular (orphan));
    assert (!read_text (path + "/catalog.previous.json").contains ("old-disk"));
    assert (!regular (path + "/objects/" + str (meta, "draft_object")));
}

private int64 modified_us (string path) {
    Posix.Stat st;
    assert (Posix.lstat (path, out st) == 0);
    return (int64) st.st_mtim.tv_sec * TimeSpan.SECOND + st.st_mtim.tv_nsec / 1000;
}

private void automatic_cleanup (string path) throws Error {
    var store = new Store (path, 2);
    var w = new DraftWindow ();
    w.save (store, "first", "one");
    w.save (store, "second", "two");
    w.save (store, "third", "three");
    var objects = path + "/objects/";
    var old = objects + uuid ();
    var young = objects + uuid ();
    var stamp = path + "/locks/maintenance";
    durable (old, "interrupted");
    durable (young, "recent");
    // Choose the exact seven-day boundary without sleeping or changing
    // the system clock. All referenced bases and drafts are old enough.
    int64 at = modified_us (old) + 7 * TimeSpan.DAY;
    File.new_for_path (young).set_attribute_uint64 (FileAttribute.TIME_MODIFIED,
        (uint64) (at / TimeSpan.SECOND - 60), FileQueryInfoFlags.NONE);
    var current = path + "/catalog.json";
    var previous = path + "/catalog.previous.json";
    var primary = read_text (current);
    var backup = read_text (previous);
    foreach (var file in new string[] {current, previous}) {
        var original = read_text (file);
        durable (file, "{");
        must_reject (() => store.maintain (at));
        durable (file, encode (Store.decode_catalog (original, 2).root));
        must_reject (() => store.maintain (at)); // missing checksum
        assert (FileUtils.unlink (file) == 0);
        store.maintain (at);
        assert (regular (old) && !regular (stamp));
        durable (file, original);
    }
    {
        var busy = new Lease (path + "/locks/writer");
        must_reject (() => store.maintain (at));
        assert (regular (old) && !regular (stamp));
    }
    var linked = objects + uuid ();
    assert (Posix.symlink (young, linked) == 0);
    store.maintain (at);
    assert (!regular (old) && regular (young) && regular (stamp));
    assert (FileUtils.test (linked, FileTest.IS_SYMLINK));
    assert (FileUtils.unlink (linked) == 0);
    assert (primary == read_text (current) && backup == read_text (previous));
    foreach (var text in new string[] {primary, backup})
        foreach (var id in Store.references (Store.decode_catalog (text, 2)).keys)
            assert (regular (objects + id));

    // A second instance must respect the first pass but manual cleanup
    // still acts immediately, including on a recently written object.
    var another = new Store (path, 2);
    durable (old, "missed");
    File.new_for_path (old).set_attribute_uint64 (FileAttribute.TIME_MODIFIED, 1, FileQueryInfoFlags.NONE);
    // Correcting a fast clock must neither trigger a second pass immediately
    // nor leave cleanup suspended until the old date catches up.
    File.new_for_path (stamp).set_attribute_uint64 (FileAttribute.TIME_MODIFIED,
        (uint64) (at / TimeSpan.SECOND), FileQueryInfoFlags.NONE);
    another.maintain (now ());
    assert (regular (old) && modified_us (stamp) < at - TimeSpan.DAY);
    int64 next = modified_us (stamp) + TimeSpan.DAY;
    another.maintain (next - 1);
    assert (regular (old));
    another.maintain (next);
    assert (!regular (old) && regular (young));
    another.usage (true);
    assert (!regular (young));
}

private void maintenance_batch (string path) throws Error {
    var store = new PrivacyStore (path);
    var other = new Store (path, 2);
    var w = new DraftWindow ();
    w.save (store, "first", "one");
    w.save (store, "second", "two");
    var objects = path + "/objects/";
    var adopted = uuid ();
    var obsolete = uuid ();
    durable (objects + adopted, "two");
    durable (objects + obsolete, "unused");
    // Interleave a publication deterministically after enumeration and
    // before the batch reacquires the writer lock. The text hash stays valid.
    store.before_batch = () => {
        other.change ((c) => {
            var note = docs (c.lookup (w.id)).get_object_element (1);
            note.set_string_member ("draft_object", adopted);
        });
    };
    store.maintain (now () + 8 * TimeSpan.DAY);
    var saved = other.read ();
    var note = docs (saved.lookup (w.id)).get_object_element (1);
    assert (str (note, "draft_object") == adopted && other.payload (note, "draft") == "two");
    assert (!regular (objects + obsolete));
}

private void queued_policy (string path) throws Error {
    var store = new PrivacyStore (path);
    var prefs = new Settings.with_backend ("com.github.tudo75.xed-sessionsaver-plugin",
        SettingsBackend.memory_settings_backend_new ());
    store.policy = prefs;
    var wid = uuid ();
    string[] rules = {Path.build_filename (Environment.get_tmp_dir (), wid)};
    var queued = make_snapshot (wid, "", "queued");
    var saved = make_snapshot (wid, "", "was saved");
    var active = store.commit (saved, 0);
    var mine = new Gee.ArrayList<Lease> ();
    var review = store.review_exclusions (rules, mine);
    bool stale = false;
    try { store.review_exclusions (rules, mine, review); } catch (IOError.BUSY e) { stale = true; }
    assert (stale && encode (store.read ().root) == encode (active.root));
    assert (prefs.set_strv ("exclude", rules));
    store.review_exclusions (rules, mine, review);
    // The queued snapshot targets a new session. Its generation still
    // matches even though the exclusion and cleanup have taken effect.
    stale = false;
    try { store.commit (queued, 0); } catch (IOError.BUSY e) { stale = true; }
    assert (stale && store.read ().sessions.get_size () == 0);
    assert (Dir.open (path + "/objects").read_name () == null);
    assert (prefs.set_int ("document-mib", 1));
    var large = make_snapshot (uuid (), "", string.nfill (1024 * 1024 + 1, 'x'));
    stale = false;
    try { store.commit (large, 0); } catch (IOError.BUSY e) { stale = true; }
    assert (stale && store.read ().sessions.get_size () == 0);
}

internal void privacy_tests (string path, Mounts mounts) throws Error {
    private_modes (path + "-modes");
    limit_boundaries (path + "-limit", mounts);
    transfer_checks (path + "-move");
    forget_one_tab (path + "-tab");
    remove_records (path + "-cleanup");
    automatic_cleanup (path + "-maintenance");
    maintenance_batch (path + "-batch");
    queued_policy (path + "-policy");
}

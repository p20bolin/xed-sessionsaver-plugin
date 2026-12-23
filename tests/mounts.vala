// SPDX-FileCopyrightText: 2026 Peter Bolin
// SPDX-License-Identifier: GPL-3.0-only
using SessionSaverPlugin;

private string escaped_mount (string path) {
    return path.replace (" ", "\\040");
}
private string mount_line (string path, string type, string source, int n = 2) {
    return "%d 1 8:%d / %s rw - %s %s rw\n".printf (n, n, escaped_mount (path), type, source);
}
private string boot_line (string path, string fs, string options, string device = "UUID=volume-a") {
    return "%s %s %s %s 0 2\n".printf (device, escaped_mount (path), fs, options);
}
// File contents live in TMPDIR, which may itself be a separate tmpfs.
// Model a covered disk for tests that exercise local document behavior.
private TestMounts local_test_mounts (string folder) throws Error {
    var dir = folder + "/local-mounts";
    private_dir (dir);
    durable (dir + "/fstab", boot_line ("/", "ext4", "defaults"));
    durable (dir + "/mountinfo", mount_line ("/", "ext4", "/dev/disk", 1));
    return new TestMounts (dir);
}
private void mount_tables (string folder, string dir, string uri, string root, string local) throws Error {
    string tab = folder + "/fstab";
    string info = folder + "/mountinfo";
    string system_uri = File.new_for_path (folder + "/system").get_uri ();
    var plain = document (system_uri, "system");
    var prior = document (uri, "config");
    prior.set_string_member ("source_mount", dir);
    prior.set_string_member ("source_relative_path", "config");
    var no_live = new TestMounts (folder);
    assert (no_live.inspect (system_uri, {}).blocked && no_live.save_as_blocked (system_uri, plain));
    durable (info, local);
    var no_boot = new TestMounts (folder);
    assert (no_boot.inspect (system_uri, {}).available && !no_boot.save_as_blocked (system_uri, plain));
    var extra = no_boot.inspect (uri, {});
    assert (!extra.covered && !extra.blocked && !no_boot.save_as_blocked (uri, plain));
    assert (no_boot.inspect (uri, {}, prior).blocked && no_boot.save_as_blocked (uri, prior));
    durable (tab, boot_line (dir, "auto", "defaults"));
    assert (FileUtils.chmod (tab, 0000) == 0);
    if (Posix.access (tab, Posix.R_OK) != 0) {
        var denied = new TestMounts (folder);
        assert (denied.inspect (system_uri, {}).available && !denied.save_as_blocked (system_uri, plain));
        assert (!denied.inspect (uri, {}).covered && !denied.save_as_blocked (uri, plain));
    }
    assert (FileUtils.chmod (tab, 0600) == 0);
    durable (info, root + mount_line (dir + "/", "ext4", "/dev/disk"));
    assert (new TestMounts (folder).inspect (uri, {}, prior).available);
    durable (info, local);
    foreach (var point in new string[] {dir + "/", dir + "//", folder + "//work files"}) {
        durable (tab, boot_line (point, "auto", "defaults,nofail"));
        var mounted = new TestMounts (folder);
        var m = mounted.inspect (uri, {}, prior);
        assert (m.available && m.root == dir && m.relative == "config");
        assert (!mounted.save_as_blocked (uri + "-copy", prior));
        durable (info, root);
        var absent = new TestMounts (folder);
        assert (absent.inspect (uri, {}).blocked && absent.save_as_blocked (uri, plain));
        durable (info, local);
    }
    durable (info, root);
    durable (tab, boot_line (dir, "auto", "noauto,nofail"));
    var manual = new TestMounts (folder);
    var bare = manual.inspect (uri, {});
    assert (!bare.covered && !bare.blocked && !manual.save_as_blocked (uri, plain));
    assert (manual.inspect (uri, {}, prior).blocked && manual.save_as_blocked (uri, prior));
    assert (manual.save_as_blocked (uri + "-new", plain));
    durable (tab, boot_line (folder, "auto", "nofail") + boot_line (dir, "auto", "noauto"));
    assert (new TestMounts (folder).inspect (uri, {}).blocked);
}
private void mapped_disks (string folder, string dir, string uri, string root) throws Error {
    string devices = folder + "/devices";
    foreach (var node in new string[] {"dm-0/slaves", "dm-1/slaves", "dm-0/dm", "dm-1/dm", "fixed/slaves", "fixed/part1",
                                      "usb/part1", "removable"})
        private_dir (devices + "/" + node);
    durable (folder + "/fstab", boot_line (dir, "auto", "defaults"));
    durable (folder + "/mountinfo", root + mount_line (dir, "ext4", "/dev/dm-0"));
    durable (devices + "/dm-0/dm/uuid", "LVM-outer");
    durable (devices + "/dm-1/dm/uuid", "LVM-inner");
    // A mapped internal disk remains covered. A second, USB-backed leg of
    // the same logical volume disqualifies the entire filesystem.
    assert (Posix.symlink ("../../dm-1", devices + "/dm-0/slaves/dm-1") == 0);
    assert (Posix.symlink ("../../fixed/part1", devices + "/dm-1/slaves/internal") == 0);
    assert (new TestMounts (folder).inspect (uri, {}).available);
    shared_container (folder, dir, uri, devices);
    durable (folder + "/mountinfo", root + mount_line (dir, "ext4", "/dev/dm-0"));
    encrypted_disks (folder, dir, uri, root, devices);
    string link = devices + "/dm-1/slaves/extra";
    // Unknown mapper types exclude extra data volumes but do not turn
    // a fixed root or home into removable media. Still inspect the legs.
    durable (devices + "/dm-1/dm/uuid", "mpath-test");
    var unknown = new TestMounts (folder);
    assert (!unknown.inspect (uri, {}).covered && unknown.candidates ().get_size () == 0);
    foreach (string point in new string[] {"/", "/home"}) {
        durable (folder + "/mountinfo", mount_line (point, "ext4", "/dev/dm-0"));
        string system_uri = File.new_for_path (Path.build_filename (point, "test-file")).get_uri ();
        assert (new TestMounts (folder).inspect (system_uri, {}).available);
        assert (Posix.symlink ("../../usb/part1", link) == 0);
        assert (!new TestMounts (folder).inspect (system_uri, {}).covered);
        assert (FileUtils.unlink (link) == 0);
    }
    durable (folder + "/mountinfo", root + mount_line (dir, "ext4", "/dev/dm-0"));
    durable (devices + "/dm-1/dm/uuid", "LVM-inner");
    foreach (var node in new string[] {"usb/part1", "removable", "gone"}) {
        assert (Posix.symlink ("../../" + node, link) == 0);
        var m = new TestMounts (folder).inspect (uri, {});
        assert (!m.covered && !m.blocked);
        assert (FileUtils.unlink (link) == 0);
    }
}
private void shared_container (string folder, string dir, string uri, string devices) throws Error {
    // Separate root and data LVs on dm-1. The second crypt mapping has
    // the same label and physical backing but is a distinct live device.
    foreach (var node in new string[] {"dm-2/dm", "dm-2/slaves", "dm-3/dm", "dm-3/slaves"})
        private_dir (devices + "/" + node);
    durable (devices + "/dm-2/dm/uuid", "LVM-system");
    durable (devices + "/dm-1/dm/uuid", "CRYPT-test");
    durable (devices + "/dm-3/dm/uuid", "CRYPT-test");
    string system_link = devices + "/dm-2/slaves/container";
    assert (Posix.symlink ("../../dm-1", system_link) == 0);
    assert (Posix.symlink ("../../fixed/part1", devices + "/dm-3/slaves/internal") == 0);
    durable (folder + "/mountinfo", mount_line ("/", "ext4", "/dev/dm-2", 1) +
        mount_line (dir, "ext4", "/dev/dm-0"));
    var shared = new TestMounts (folder);
    var m = shared.inspect (uri, {});
    assert (m.covered && m.available && !m.blocked && m.protected_id == "");
    assert (!shared.candidates ().has_member (dir) && !shared.inspect (uri, {dir}).covered);
    string extra = devices + "/dm-0/slaves/extra";
    foreach (var leg in new string[] {"dm-3", "fixed/part1", "usb/part1"}) {
        assert (Posix.symlink ("../../" + leg, extra) == 0);
        var mixed = new TestMounts (folder);
        assert (!mixed.inspect (uri, {}).covered);
        assert (mixed.candidates ().has_member (dir) == (leg != "usb/part1"));
        assert (FileUtils.unlink (extra) == 0);
    }
    durable (devices + "/dm-0/dm/uuid", "CRYPT-nested");
    assert (new TestMounts (folder).candidates ().has_member (dir));
    durable (devices + "/dm-0/dm/uuid", "LVM-outer");
    assert (FileUtils.unlink (system_link) == 0);
    assert (Posix.symlink ("../../dm-3", system_link) == 0);
    var separate = new TestMounts (folder);
    assert (!separate.inspect (uri, {}).covered && separate.candidates ().has_member (dir));
    // A registration made before the shared-container policy still owns
    // its cached drafts. Changing the root must not bypass its checks.
    var enrolled = separate.candidates ();
    assert (FileUtils.unlink (system_link) == 0);
    assert (Posix.symlink ("../../dm-1", system_link) == 0);
    shared = new TestMounts (folder);
    shared.registered = enrolled;
    var previous = shared.inspect (uri, {});
    assert (previous.available && previous.protected_id == str (enrolled, dir));
    enrolled.set_string_member (dir, "other");
    assert (shared.inspect (uri, {}).blocked);
    durable (devices + "/dm-1/dm/uuid", "LVM-inner");
}
private void encrypted_disks (string folder, string dir, string uri, string root, string devices) throws Error {
    string info = folder + "/mountinfo";
    string live = root + mount_line (dir, "ext4", "/dev/dm-0");
    string outer = devices + "/dm-0/dm/uuid";
    string inner = devices + "/dm-1/dm/uuid";
    var empty = new Json.Object ();
    assert (new TestMounts (folder).candidates ().get_size () == 0);
    // dm-crypt above or below LVM must require the same consent.
    foreach (string layer in new string[] {outer, inner}) {
        durable (layer, "CRYPT-LUKS2-test");
        var disks = new TestMounts (folder);
        var mount = disks.inspect (uri, {});
        assert (!mount.covered && !mount.blocked && !mount.available);
        assert (disks.candidates ().has_member (dir));
        var ref_tab = new LayoutTab (document (uri, "config"), "config", true, false, false);
        ref_tab.classify (disks, {});
        assert (ref_tab.kind == Coverage.REFERENCE);
        durable (layer, "LVM-test");
    }
    durable (inner, "CRYPT-LUKS2-test");
    var table = new TestMounts (folder);
    var choices = table.candidates ();
    var plain = new Store (folder + "/local", 2);
    var sealed = plain.start_encrypted (folder + "/sealed", "disposable test phrase");
    bool denied = false;
    try { plain.configure_mounts (empty, choices, table); }
    catch (IOError.PERMISSION_DENIED e) { denied = true; }
    assert (denied);
    sealed.configure_mounts (empty, choices, table);
    var reopened = new Store (sealed.path, 2);
    reopened.unlock ("disposable test phrase");
    table.registered = reopened.mounts ().registered;
    assert (table.registered.equal (choices));
    var record = document (uri, "config");
    var disk = new Disk (record, {}, table);
    assert (disk.allowed && disk.status == "available");
    disk.establish (record, "base");
    assert (str (record, "protected_id") != "" && str (record, "origin") == "protected");
    assert (!new Disk (record, {dir}, table).allowed);
    string wid = uuid ();
    var clean = new Snapshot (session (wid));
    var id = str (clean.record, "session_id");
    var key = str (record, "document_id");
    clean.add (duplicate (record), "base", null);
    denied = false;
    try { plain.commit (clean, 0); }
    catch (IOError.PERMISSION_DENIED e) { denied = true; }
    assert (denied && !regular (plain.path + "/catalog.json"));
    var first = reopened.commit (clean, 0);
    assert (first.pending_count (first.lookup (id)) == 0);
    durable (info, root);
    var absent = new TestMounts (folder);
    absent.registered = choices;
    bool damaged;
    var copy = reopened.restore (id, out damaged);
    assert (!damaged && copy.payloads[key + "base"] == "base" && !copy.payloads.has_key (key + "draft"));
    var offline = new Disk (record, {}, absent);
    assert (offline.allowed && offline.status == "unavailable" && !offline.can_recreate);
    assert (absent.save_as_blocked (uri + "-copy", record));
    var edited = new Snapshot (duplicate (clean.record));
    edited.record.set_array_member ("documents", new Json.Array ());
    record.set_boolean_member ("modified", true);
    edited.add (record, "base", "private edit");
    reopened.commit (edited, num (clean.record, "generation"));
    copy = reopened.restore (id, out damaged);
    assert (!damaged && copy.payloads[key + "draft"] == "private edit" && copy.payloads[key + "base"] == "base");
    inspect_locked (sealed.path);
    // Both unsupported mapper stacks must keep a permitted cache usable
    // without reading the replacement or extending permission to new tabs.
    durable (folder + "/fstab", boot_line (dir, "auto", "defaults", "/dev/mapper/data"));
    foreach (bool stacked in new bool[] {false, true}) {
        durable (inner, stacked ? "CRYPT-LUKS2-test" : "unknown-test");
        durable (info, stacked ? mount_line ("/", "ext4", "/dev/dm-0", 1) +
            mount_line (dir, "ecryptfs", escaped_mount (dir + "/.Private")) : live);
        var unsupported = new TestMounts (folder);
        assert (!unsupported.inspect (uri, {}, record).covered);
        unsupported.registered = choices;
        var cached = new Disk (record, {}, unsupported);
        assert (cached.allowed && cached.mount.blocked && cached.status == "unavailable");
        assert (cached.text == null && !cached.can_recreate && unsupported.save_as_blocked (uri, record));
        assert (!unsupported.inspect (uri, {}).covered);
        assert (!unsupported.inspect (uri, {dir}, record).covered);
    }
    durable (folder + "/fstab", boot_line (dir, "auto", "defaults"));
    foreach (var mismatch in new string[] {root + mount_line (dir, "ext4", "/dev/other"),
            root + mount_line (dir, "ext4", "/dev/disk"),
            root + mount_line (dir, "ext4", "/dev/dm-0").replace (" / ", " /other ")}) {
        durable (info, mismatch);
        var wrong = new TestMounts (folder);
        wrong.registered = choices;
        assert (wrong.save_as_blocked (uri + "-copy", record));
        assert (new Disk (record, {}, wrong).text == null);
        denied = false;
        try { Posix.close (disk.pin_for_save (record, {}, wrong)); }
        catch (IOError.BUSY e) { denied = true; }
        assert (denied);
        denied = false;
        try { disk.write_original (record, {}, "wrong".data, false, wrong); }
        catch (IOError.BUSY e) { denied = true; }
        assert (denied && read_text (dir + "/config") == "base");
    }
    durable (info, live);
    assert (new Disk (record, {}, table).compare (record, "base", "private edit") == "modified");
    Posix.close (disk.pin_for_save (record, {}, table));
    durable (dir + "/config", "external");
    denied = false;
    try { Posix.close (disk.pin_for_save (record, {}, table)); }
    catch (IOError.BUSY e) { denied = true; }
    assert (denied);
    assert (new Disk (record, {}, table).compare (record, "base", "private edit") == "conflict");
    durable (dir + "/config", "base");
    sealed.configure_mounts (choices, empty, table);
    var revoked = new TestMounts (folder).inspect (uri, {}, record);
    assert (!revoked.covered && !revoked.blocked && !revoked.available);
    durable (info, root);
    assert (new TestMounts (folder).inspect (uri, {}, record).blocked);
    durable (info, live);
    denied = false;
    try { reopened.commit (edited, num (edited.record, "generation")); }
    catch (IOError.PERMISSION_DENIED e) { denied = true; }
    assert (denied && !reopened.mounts ().registered.has_member (dir));
    // The preceding generation still has consent. A corrupt primary
    // cannot silently opt a revoked disk back into recovery.
    durable (sealed.path + "/catalog.json", "damaged");
    var fallback = new Store (sealed.path, 2);
    fallback.unlock ("disposable test phrase");
    assert (fallback.read ().fallback && !fallback.mounts ().registered.has_member (dir));
    durable (inner, "LVM-test");
}

private void removable_media (string folder, string dir, string uri, string root) throws Error {
    string info = folder + "/mountinfo";
    string tab = folder + "/fstab";
    string live = root + mount_line (dir, "ext4", "/dev/usb");
    durable (tab, "");
    durable (info, live);
    var table = new TestMounts (folder);
    var empty = new Json.Object ();
    var offers = table.candidates (MountGroup.REMOVABLE);
    assert (offers.get_size () == 1 && table.candidates ().get_size () == 0);
    assert (!table.inspect (uri, {}).covered && !table.inspect (uri, {}).blocked);
    var d = document (uri, "config");
    var layout = new LayoutTab (d, "config", false, false, false);
    layout.classify (table, {});
    assert (layout.kind == Coverage.REFERENCE && flag (layout.reference (), "reference_only"));
    var plain = new Store (folder + "/media-local", 2);
    must_reject (() => { plain.configure_mounts (empty, offers, table, false, MountGroup.REMOVABLE); });
    var store = plain.start_encrypted (folder + "/media-sealed", "disposable media phrase");
    must_reject (() => { store.configure_mounts (empty, offers, table); });
    // Reject stale selection on a different device with a cloned filesystem.
    durable (info, live.replace ("/dev/usb", "/dev/usb-clone"));
    must_reject (() => { store.configure_mounts (empty, offers, new TestMounts (folder), false, MountGroup.REMOVABLE); });
    durable (info, live);
    // Simulate a concurrent registration in the other preference group.
    var other = new Json.Object ();
    other.set_string_member (folder + "/separate", "fixed:ext4:/");
    store.change ((c) => { c.root.set_object_member ("protected_mounts", other); });
    store.configure_mounts (empty, offers, table, false, MountGroup.REMOVABLE);
    var granted = store.mounts ().registrations (MountGroup.REMOVABLE);
    assert (store.mounts ().registrations (MountGroup.PROTECTED).equal (other));
    store.configure_mounts (other, empty, table);
    assert (store.mounts ().registered.equal (granted));
    table.registered = granted;
    assert (table.candidates (MountGroup.REMOVABLE).equal (granted));
    assert (MountGrant.describe (str (offers, dir)) == "usb");
    assert (MountGrant.describe (str (granted, dir)) == "usb");
    assert (MountGrant.describe ("removable:bad") == "");
    var disk = new Disk (d, {}, table);
    assert (disk.status == "available" && disk.allowed);
    disk.establish (d, "base");
    assert (str (d, "protected_id").has_prefix (MountGrant.REMOVABLE));
    assert (!table.inspect (uri, {dir}, d).covered);
    string private_uri = File.new_for_path (dir + "/private/file").get_uri ();
    var hidden = new LayoutTab (document (private_uri, "file"), "file", false, false, false);
    hidden.classify (table, {dir + "/PRIVATE"});
    assert (hidden.kind == Coverage.OMITTED);
    assert (!table.inspect (private_uri, {dir + "/PRIVATE"}).covered);
    assert (table.inspect (private_uri, {dir + "/PRIV"}).covered);
    assert (table.save_as_blocked (uri, d) && !table.save_as_blocked (uri + "-copy", d));
    // Different spellings can name one live file on exFAT. Simulate
    // that identity on the case-sensitive fixture with a hard link.
    string alias = dir + "/CONFIG";
    string alternate = File.new_for_path (alias).get_uri ();
    assert (Posix.link (dir + "/config", alias) == 0);
    assert (table.save_as_blocked (alternate, d));
    var detached = duplicate (d);
    detached.set_boolean_member ("detached", true);
    detached.set_string_member ("source_device", "0");
    detached.set_string_member ("source_inode", "0");
    assert (table.save_as_blocked (alternate, detached));
    assert (FileUtils.unlink (alias) == 0);
    durable (alias, "base");
    assert (!table.save_as_blocked (alternate, detached));
    layout = new LayoutTab (d, "config", true, false, false);
    layout.classify (table, {});
    var reference = layout.reference ();
    assert (layout.kind == Coverage.COVERED && !reference.has_member ("base_object") &&
            !reference.has_member ("draft_object"));
    var snap = new Snapshot (session (uuid ()));
    snap.add (d, "base", null);
    store.commit (snap, 0);
    foreach (var replacement in new string[] {root, live.replace ("/dev/usb", "/dev/usb-clone"),
             live.replace ("/dev/usb", "/dev/usb-new"), live.replace ("/dev/usb", "/dev/usb-no-id"),
             live.replace ("/dev/usb", "/dev/disk"), live.replace (" ext4 /dev/usb", " exfat /dev/usb"),
             live.replace ("8:2 / ", "8:2 /other ")}) {
        durable (info, replacement);
        var wrong = new TestMounts (folder);
        wrong.registered = granted;
        var offline = new Disk (d, {}, wrong);
        assert (offline.status == "unavailable" && offline.allowed && !offline.can_recreate);
        assert (!wrong.inspect (uri, {}).covered && wrong.save_as_blocked (uri + "-copy", d));
        must_reject (() => { disk.write_original (d, {}, "wrong".data, false, wrong); });
    }
    durable (info, live);
    foreach (var option in new string[] {"noauto", "_netdev"}) {
        durable (tab, boot_line (dir, "auto", option, "UUID=usb"));
        assert (new TestMounts (folder).candidates (MountGroup.REMOVABLE).has_member (dir) == (option == "noauto"));
    }
    // A registered noauto parent cannot cover the bare directory of
    // an absent child mount, even if it contains an unrelated file.
    string child = dir + "/inner";
    private_dir (child);
    durable (child + "/under.txt", "underlying");
    string under = File.new_for_path (child + "/under.txt").get_uri ();
    foreach (var options in new string[] {"defaults,nofail", "noauto"}) {
        durable (tab, boot_line (dir, "auto", "noauto", "UUID=usb") +
                      boot_line (child, "auto", options));
        var absent = new TestMounts (folder);
        absent.registered = granted;
        assert (absent.inspect (uri, {}, d).available);
        var bare = absent.inspect (under, {});
        assert (bare.blocked && !bare.covered && !bare.available);
        assert (absent.save_as_blocked (under, d) && absent.save_as_blocked (under + "-copy", d));
        assert (!absent.save_as_blocked (uri + "-copy", d));
        var prior = document (under, "under.txt");
        table.inspect (under, {}).remember (prior);
        var offline = new Disk (prior, {}, absent);
        assert (offline.allowed && offline.status == "unavailable" && offline.text == null);
    }
    durable (tab, boot_line (dir, "auto", "noauto", "UUID=usb") + boot_line (child, "auto", "defaults"));
    durable (info, live + mount_line (child, "ext4", "/dev/disk", 3));
    var present = new TestMounts (folder);
    present.registered = granted;
    var nested = present.inspect (under, {});
    assert (nested.available && nested.root == child && nested.protected_id == "");
    assert (!present.save_as_blocked (under + "-copy", d));
    durable (info, live);
    durable (tab, boot_line (dir, "auto", "defaults", "UUID=something-else"));
    assert (!new TestMounts (folder).candidates (MountGroup.REMOVABLE).has_member (dir));
    durable (tab, "");
    store.configure_mounts (granted, empty, table, false, MountGroup.REMOVABLE);
    table.registered = store.mounts ().registered;
    assert (!table.inspect (uri, {}, d).covered && table.inspect (uri, {}, d).blocked);
    must_reject (() => { store.commit (snap, num (snap.record, "generation")); });
    store.configure_mounts (empty, offers, table, false, MountGroup.REMOVABLE);
    table.registered = store.mounts ().registered;
    assert (!table.inspect (uri, {}, d).covered && table.inspect (uri, {}, d).blocked);
    assert (table.inspect (uri, {}).available);
    must_reject (() => { store.configure_mounts (granted, empty, table, false, MountGroup.REMOVABLE); });
    inspect_locked (store.path);
    durable (store.path + "/catalog.json", "damaged");
    assert (store.read ().fallback && store.mounts ().registered.get_size () == 0);
}

internal void mounts (string folder) throws Error {
    string dir = folder + "/work files";
    private_dir (dir);
    string path = dir + "/config";
    string uri = File.new_for_path (path).get_uri ();
    string tab = folder + "/fstab";
    string info = folder + "/mountinfo";
    string root = mount_line ("/", "ext4", "/dev/disk", 1);
    string local = root + mount_line (dir, "ext4", "/dev/disk");
    string boot = boot_line (dir, "auto", "defaults,nofail");
    durable (path, "base");
    mount_tables (folder, dir, uri, root, local);
    mapped_disks (folder, dir, uri, root);
    removable_media (folder, dir, uri, root);
    network_mounts (folder, dir, uri, root);
    durable (tab, boot);
    foreach (string fs in new string[] {"ext2","ext3","ext4","btrfs","xfs","zfs","f2fs","ntfs3","vfat","exfat"}) {
        durable (info, root + mount_line (dir, fs, "/dev/disk"));
        var m = new TestMounts (folder).inspect (uri, {});
        assert (m.available && m.covered && m.root == dir && m.relative == "config" && m.fs == fs);
    }
    durable (tab, boot_line (dir, "auto", "nofail", "UUID=NTFS-ID"));
    durable (info, root + mount_line (dir, "fuseblk", "/dev/ntfs"));
    assert (new TestMounts (folder).inspect (uri, {}).available);
    foreach (string fs in new string[] {"fuse.sshfs","fuseblk","cifs","nfs4","davfs","fuse"}) {
        durable (info, root + mount_line (dir, fs, "/dev/anonymous"));
        assert (!new TestMounts (folder).inspect (uri, {}).covered);
    }
    durable (info, root + mount_line (dir, "ext4", "/dev/usb"));
    durable (tab, boot_line (dir, "auto", "auto", "UUID=usb"));
    assert (!new TestMounts (folder).inspect (uri, {}).covered);
    durable (info, local);
    foreach (string opt in new string[] {"noauto,nofail","rw,_netdev"}) {
        durable (tab, boot_line (dir, "auto", opt));
        assert (!new TestMounts (folder).inspect (uri, {}).covered);
    }
    durable (tab, "# systemd-only\n");
    assert (!new TestMounts (folder).inspect (uri, {}).covered);
    durable (tab, boot);
    string alias = folder + "/alias";
    assert (Posix.symlink (dir, alias) == 0);
    string link = File.new_for_path (alias + "/not-there").get_uri ();
    assert (!new TestMounts (folder).inspect (link, {dir}).covered);
    assert (!new TestMounts (folder).inspect (uri, {alias}).covered);
    assert (new TestMounts (folder).inspect (uri, {dir + "-other"}).covered);
    string nested = dir + "/nested";
    string inner = File.new_for_path (nested + "/file").get_uri ();
    durable (tab, boot + boot_line (nested, "auto", "nofail"));
    assert (new TestMounts (folder).inspect (inner, {}).blocked);
    durable (info, local + mount_line (nested, "fuse.sshfs", "sshfs", 3));
    assert (!new TestMounts (folder).inspect (inner, {}).covered);

    // An abandoned nofail directory can be writable and contain another file.
    durable (tab, boot);
    durable (info, local);
    var d = document (uri, "config");
    var disk = new Disk (d, {}, new TestMounts (folder));
    disk.establish (d, "base");
    assert (str (d, "filesystem_uuid") == "volume-a");
    var store = new Store (folder + "/trial");
    var s = session (uuid ());
    var snap = new Snapshot (s);
    d.set_boolean_member ("modified", true);
    snap.add (d, "base", "edited");
    store.commit (snap, 0);
    durable (info, root);
    string id = str (s, "session_id");
    for (int i = 0; i < 2; i++) {
        bool damaged;
        var loaded = store.restore (id, out damaged);
        var saved = docs (loaded.record).get_object_element (0);
        var offline = new Disk (saved, {}, new TestMounts (folder));
        assert (!damaged && offline.allowed && !offline.can_recreate && offline.status == "unavailable");
        assert (offline.text == null && loaded.payloads[str (saved,"document_id") + "base"] == "base");
        assert (loaded.payloads[str (saved,"document_id") + "draft"] == "edited");
        assert (!new Disk (saved, {dir}, new TestMounts (folder)).allowed);
        if (i == 0) FileUtils.unlink (path);
    }
    var absent = new TestMounts (folder);
    assert (!absent.inspect (uri, {}).covered);
    assert (absent.save_as_blocked (uri, d) && absent.save_as_blocked (uri + "-copy", d));
    assert (!absent.save_as_blocked (File.new_for_path (folder + "/elsewhere").get_uri (), d));
    durable (info, root + mount_line (dir, "ext4", "/dev/other"));
    assert (!new Disk (d, {}, new TestMounts (folder)).can_recreate);
    durable (tab, boot_line (dir, "auto", "defaults", "UUID=volume-b"));
    durable (path, "base");
    var check = document (uri, "config");
    SourceMount.copy_identity (d, check);
    var wrong = new Disk (check, {}, new TestMounts (folder));
    assert (wrong.status == "unavailable" && wrong.text == null && wrong.allowed);
    assert (new TestMounts (folder).save_as_blocked (uri, d));
    assert (new TestMounts (folder).save_as_blocked (uri + "-copy", d));
    durable (info, root + mount_line (dir, "ext4", "/dev/renumbered", 7));
    durable (tab, boot);
    d.set_string_member ("source_device", "99");
    d.set_string_member ("source_inode", "88");
    disk = new Disk (d, {}, new TestMounts (folder));
    assert (disk.compare (d, "base", "edited") == "modified");
    FileUtils.unlink (path);
    var missing = new Disk (d, {}, new TestMounts (folder));
    assert (missing.can_recreate);
    durable (info, root);
    bool refused = false;
    try { missing.write_original (d, {}, "edited".data, true, new TestMounts (folder)); }
    catch (IOError.BUSY e) { refused = true; }
    assert (refused && !FileUtils.test (path, FileTest.EXISTS));
    durable (info, local);
    missing.write_original (d, {}, "base".data, true, new TestMounts (folder));
    assert (read_text (path) == "base");
    refused = false;
    try { missing.write_original (d, {}, "edited".data, true, new TestMounts (folder)); }
    catch (IOError.BUSY e) { refused = true; }
    assert (refused && read_text (path) == "base");

    // A stacked login home often has no UUID of its own.
    foreach (string device in new string[] {"/dev/disk","/dev/anonymous"}) {
        durable (tab, boot_line (dir, "ecryptfs", "defaults", escaped_mount (dir + "/.Private")));
        durable (info, mount_line ("/", "ext4", device, 1) +
            mount_line (dir, "ecryptfs", escaped_mount (dir + "/.Private")));
        var home = document (uri, "config");
        disk = new Disk (home, {}, new TestMounts (folder));
        disk.establish (home, "base");
        assert (disk.status == "available" && flag (home, "identity_unverifiable") == (device == "/dev/anonymous"));
        assert (str (home, "backing_uuid") == (device == "/dev/disk" ? "volume-a" : ""));
        assert (disk.compare (home, "base", "edits") == "modified");
        durable (path, "external");
        disk = new Disk (home, {}, new TestMounts (folder));
        assert (disk.compare (home, "base", "edits") == "conflict");
        FileUtils.unlink (path);
        var recreate = new Disk (home, {}, new TestMounts (folder));
        assert (recreate.can_recreate);
        recreate.write_original (home, {}, "base".data, true, new TestMounts (folder));
        var fresh = new Disk (home, {}, new TestMounts (folder));
        bool backup = device == "/dev/anonymous";
        fresh.write_original (home, {}, "saved".data, false, new TestMounts (folder), backup);
        assert (read_text (path) == "saved");
        assert (regular (path + "~") == backup);
        if (backup) assert (read_text (path + "~") == "base");
        durable (path, "base");
        if (device == "/dev/disk") {
            durable (info, mount_line ("/", "ext4", "/dev/other", 1) +
                mount_line (dir, "ecryptfs", escaped_mount (dir + "/.Private")));
            assert (new Disk (home, {}, new TestMounts (folder)).status == "unavailable");
        }
    }
}

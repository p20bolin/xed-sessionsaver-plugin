// SPDX-License-Identifier: GPL-3.0-only
using SessionSaverPlugin;

// Exercise the real libmount parsers against disposable tables. Only the
// hardware lookup is simulated, so none of these tests need root or real disks.
private class TestMounts : Mounts {
    public TestMounts (string folder) {
        base (folder + "/fstab", folder + "/mountinfo");
    }
    internal override VolumeInfo? device_info (Mount.Entry entry) {
        switch (entry.source ()) {
            case "/dev/disk": case "/dev/renumbered": return new VolumeInfo ("volume-a", "ext4");
            case "/dev/other": return new VolumeInfo ("volume-b", "ext4");
            case "/dev/usb": return new VolumeInfo ("usb", "ext4", true);
            case "/dev/ntfs": return new VolumeInfo ("ntfs-id", "ntfs");
            case "/dev/anonymous": return new VolumeInfo ();
            default: return null;
        }
    }
}
private string escaped_mount (string path) {
    return path.replace (" ", "\\040");
}
private string mount_line (string path, string type, string source, int n = 2) {
    return "%d 1 8:%d / %s rw - %s %s rw\n".printf (n, n, escaped_mount (path), type, source);
}
private string boot_line (string path, string fs, string options, string device = "UUID=volume-a") {
    return "%s %s %s %s 0 2\n".printf (device, escaped_mount (path), fs, options);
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
    durable (tab, boot);
    durable (path, "base");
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
        fresh.write_original (home, {}, "saved".data, false, new TestMounts (folder));
        assert (read_text (path) == "saved");
        durable (path, "base");
        if (device == "/dev/disk") {
            durable (info, mount_line ("/", "ext4", "/dev/other", 1) +
                mount_line (dir, "ecryptfs", escaped_mount (dir + "/.Private")));
            assert (new Disk (home, {}, new TestMounts (folder)).status == "unavailable");
        }
    }
}

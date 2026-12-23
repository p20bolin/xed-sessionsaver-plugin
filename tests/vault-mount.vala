// SPDX-FileCopyrightText: 2026 Peter Bolin
// SPDX-License-Identifier: GPL-3.0-only
using SessionSaverPlugin;

internal void vault_mounts (string folder) throws Error {
    string point = folder + "/test vault";
    private_dir (point);
    int fd = Posix.open (point, Posix.O_DIRECTORY | Posix.O_RDONLY);
    int mid = VaultMount.mount_id (fd);
    Posix.close (fd);
    string owner = "user_id=" + ((uint) Posix.getuid ()).to_string ();
    string root = mount_line ("/", "ext4", "/dev/disk", 1);
    string live = root + "%d 1 0:45 / %s rw - fuse.fuse-nio-adapter fuse-nio-adapter rw,%s\n".printf (
        mid, escaped_mount (point), owner);
    string info = folder + "/mountinfo";
    string marker = point + "/" + VaultMount.MARKER;
    string uri = File.new_for_path (point + "/config").get_uri ();
    durable (point + "/config", "base");
    var empty = new Json.Object ();
    var plain = new Store (folder + "/store", 2);
    var sealed = plain.start_encrypted (folder + "/sealed", "temporary vault test");
    foreach (var other in new string[] {live.replace (owner, "user_id=99999999"),
            live.replace ("fuse.fuse-nio-adapter", "fuse.sshfs"), live.replace ("0:45 / ", "0:45 /sub ")}) {
        durable (info, other);
        assert (new TestMounts (folder).candidates ().get_size () == 0);
    }
    durable (info, live);
    var table = new TestMounts (folder);
    var offers = table.candidates ();
    assert (str (offers, point).has_prefix (VaultMount.OFFER));
    assert (!table.inspect (uri, {}).covered && !table.inspect (uri, {}).blocked);
    must_reject (() => { plain.configure_mounts (empty, offers, table, true); });
    must_reject (() => { sealed.configure_mounts (empty, offers, table); });
    durable (info, root);
    must_reject (() => { sealed.configure_mounts (empty, offers, new TestMounts (folder), true); });
    durable (info, live.replace ("%d 1 0:45".printf (mid), "9999999 1 0:45"));
    var stale = new TestMounts (folder);
    must_reject (() => { sealed.configure_mounts (empty, offers, stale, true); });
    must_reject (() => { sealed.configure_mounts (empty, stale.candidates (), stale, true); });
    assert (!regular (marker));
    durable (info, live);
    foreach (string invalid in new string[] {"unrelated", uuid () + "\n"}) {
        durable (marker, invalid);
        must_reject (() => { sealed.configure_mounts (empty, offers, table, true); });
        assert (read_text (marker) == invalid && FileUtils.unlink (marker) == 0);
    }
    sealed.configure_mounts (empty, offers, table, true);
    var registered = sealed.mounts ().registered;
    table.registered = registered;
    string token = read_text (marker);
    assert (Uuid.string_is_valid (token) && str (registered, point).has_suffix (token));
    var d = document (uri, "config");
    var disk = new Disk (d, {}, table);
    assert (disk.allowed && disk.text == "base");
    disk.establish (d, "base");
    assert (str (d, "protected_id") == str (registered, point));
    assert (!table.inspect (uri, {point}, d).covered);
    assert (table.save_as_blocked (File.new_for_path (marker).get_uri (), d));
    assert (FileUtils.unlink (marker) == 0);
    foreach (string replacement in new string[] {"absent", "wrong", "link"}) {
        if (replacement == "wrong") durable (marker, uuid ());
        if (replacement == "link") {
            durable (folder + "/copied-id", token);
            assert (Posix.symlink (folder + "/copied-id", marker) == 0);
        }
        var offline = new Disk (d, {}, table);
        assert (offline.allowed && offline.text == null && offline.mount.blocked && !offline.can_recreate);
        assert (table.save_as_blocked (uri + "-new", d) && !table.inspect (uri, {}).covered);
        must_reject (() => { Posix.close (disk.pin_for_save (d, {}, table)); });
        if (replacement == "absent") assert (!regular (marker));
        else assert (FileUtils.unlink (marker) == 0);
    }
    durable (marker, token);
    assert (table.inspect (uri, {}, d).available);
    durable (info, root);
    var missing = new TestMounts (folder);
    missing.registered = registered;
    assert (missing.inspect (uri, {}, d).blocked && missing.save_as_blocked (uri + "-new", d));
    sealed.configure_mounts (registered, empty, missing);
    missing.registered = sealed.mounts ().registered;
    assert (!missing.inspect (uri, {}, d).covered && read_text (marker) == token);
    inspect_locked (sealed.path);
}

// SPDX-FileCopyrightText: 2026 Peter Bolin
// SPDX-License-Identifier: GPL-3.0-only
using SessionSaverPlugin;

// The manager learns from the mount table alone that a share is back. It must
// not read the file, so it cannot report the conflict that is there.
private void reconnected_share (Store store, string id, Mounts table) throws Error {
    foreach (string last in new string[] {"unavailable", AddressChange.STATUS, "conflict"}) {
        var c = store.read ();
        var tab = docs (c.lookup (id)).get_object_element (0);
        tab.set_string_member ("source_status", last);
        tab.set_boolean_member ("detached", true);
        check_sources (store, c, {}, table);
        string label = last == "conflict" ? "Conflict" : "Source returned";
        assert (tab_status (tab, false) == label);
        assert (unresolved_tabs (c.lookup (id)) == (last == "conflict" ? 1 : 0));
        tab.set_boolean_member ("modified", true);
        assert (tab_status (tab, false) == "Unsaved\n" + label && unresolved_tabs (c.lookup (id)) == 1);
    }
}

internal void network_mounts (string folder, string point, string uri, string root) throws Error {
    string info = folder + "/mountinfo";
    string tab = folder + "/fstab";
    var kind = MountGroup.NETWORK;
    int fd = Posix.open (point, Posix.O_DIRECTORY | Posix.O_RDONLY);
    int mid = VaultMount.mount_id (fd);
    Posix.close (fd);
    string prefix = "%d 1 0:43 / %s rw - ".printf (mid, escaped_mount (point));
    string smb = "cifs //files/team rw,username=tester,domain=lab,port=445,password=ignored";
    string live = root + prefix + smb + "\n";
    var empty = new Json.Object ();
    durable (tab, boot_line (point, "cifs", "_netdev,noauto", "//files/team"));
    foreach (string invalid in new string[] {"cifs //files rw", "smb3 //user:pass@files/team rw",
             "cifs //files/team rw,multiuser", "cifs //files/../team rw", "nfs /dev/disk rw",
             "nfs4 files:/team?password=secret rw", "fuse.sshfs files:/team rw"}) {
        durable (info, root + prefix + invalid + "\n");
        assert (new TestMounts (folder).candidates (kind).get_size () == 0);
    }
    var plain = new Store (folder + "/net-local", 2);
    var store = plain.start_encrypted (folder + "/net-sealed", "disposable share phrase");
    foreach (string source in new string[] {smb, "smb3 //files/team rw,username=tester",
             "nfs4 files:/export/team rw,sec=sys", "nfs [::1]:/ rw"}) {
        durable (info, root + prefix + source + "\n");
        var table = new TestMounts (folder);
        var choices = table.candidates (kind);
        assert (choices.get_size () == 1 && table.candidates ().get_size () == 0 &&
                table.candidates (MountGroup.REMOVABLE).get_size () == 0);
        assert (!table.inspect (uri, {}).covered && !table.inspect (uri, {}).blocked);
        assert (!encode (choices).contains ("tester") && !encode (choices).contains ("ignored"));
        assert (NetworkShare.describe (str (choices, point)) == source.split (" ")[1]);
        must_reject (() => { plain.configure_mounts (empty, choices, table, false, kind); });
        must_reject (() => { store.configure_mounts (empty, choices, table, false, MountGroup.REMOVABLE); });
        store.configure_mounts (empty, choices, table, false, kind);
        var grants = store.mounts ().registrations (kind);
        table.registered = grants;
        var doc = document (uri, "config");
        var disk = new Disk (doc, {}, table);
        assert (disk.allowed && disk.mount.network && disk.text == "base");
        disk.establish (doc, "base");
        assert (str (doc, "origin") == "protected" && table.candidates (kind).equal (grants));
        assert (table.save_as_blocked (uri, doc) && !table.save_as_blocked (uri + "-copy", doc));
        assert (!table.inspect (uri, {point}, doc).covered);
        assert (!table.inspect (uri, {point + "/CONFIG"}, doc).covered);
        assert (table.inspect (uri, {point + "/other"}, doc).covered);
        // A direct file reached without following a symlink can still be
        // private when a directory exclusion points at it through a link.
        string dir = point + "/private";
        private_dir (dir);
        durable (dir + "/notes", "private");
        string alias = point + "/alias";
        assert (Posix.symlink ("private", alias) == 0);
        var location = File.new_for_path (dir + "/notes").get_uri ();
        var notes = document (location, "notes");
        // Also check the reverse direction. The document itself can be a
        // link, including in an older reference-only plaintext layout.
        string shortcut = point + "/link.txt";
        assert (Posix.symlink ("private/notes", shortcut) == 0);
        string shortcut_uri = File.new_for_path (shortcut).get_uri ();
        foreach (var view in new Mounts[] {new TestMounts (folder), table}) {
            var linked = new LayoutTab (document (shortcut_uri, "link.txt"), "link.txt", false, false, false);
            linked.classify (view, {dir});
            assert (linked.kind == Coverage.OMITTED);
            assert (explicitly_excluded (shortcut_uri, {dir}, view));
            assert (explicitly_excluded (shortcut_uri, {alias}, view));
            assert (explicitly_excluded (File.new_for_path (alias + "/notes").get_uri (), {dir}, view));
            assert (!explicitly_excluded (uri, {dir}, view));
        }
        assert (Posix.unlink (shortcut) == 0);
        assert (Posix.symlink ("missing-link-target", shortcut) == 0);
        var broken = new TestMounts (folder);
        assert (explicitly_excluded (shortcut_uri, {dir}, broken) && broken.unresolved_rules);
        assert (Posix.unlink (shortcut) == 0);
        assert (!new Disk (notes, {alias}, table).allowed);
        assert (explicitly_excluded (location, {alias}, table));
        var hidden = new LayoutTab (notes, "notes", true, false, false);
        hidden.classify (table, {alias});
        assert (hidden.kind == Coverage.OMITTED);
        var checked_doc = duplicate (doc);
        var unrelated = new Disk (checked_doc, {alias}, table);
        assert (unrelated.allowed && unrelated.status == "available");
        unrelated.establish (checked_doc, "base");
        assert (str (checked_doc, "share_rules") != "");
        assert (Posix.unlink (alias) == 0);
        // New inspections must pick up a retargeted exclusion.
        assert (Posix.symlink (".", alias) == 0);
        var changed = new TestMounts (folder);
        changed.registered = grants;
        assert (!new Disk (checked_doc, {alias}, changed).allowed);
        assert (Posix.unlink (alias) == 0);
        // An unresolvable link cannot grant new coverage. Keep a
        // previously checked copy detached under the same rules only.
        assert (Posix.symlink ("missing-target", alias) == 0);
        var unavailable = new TestMounts (folder);
        unavailable.registered = grants;
        var offline = new Disk (checked_doc, {alias}, unavailable);
        assert (offline.allowed && offline.status == "unavailable" && unavailable.unresolved_rules);
        assert (!new Disk (document (uri, "config"), {alias}, unavailable).allowed);
        assert (!new Disk (checked_doc, {alias, point + "/new"}, unavailable).allowed);
        assert (Posix.unlink (alias) == 0);
        // Keeping the file itself open during a native save can prevent
        // the SMB client from replacing it. Pin the parent instead.
        int pin = disk.pin_for_save (doc, {}, table);
        Posix.Stat pinned;
        assert (Posix.fstat (pin, out pinned) == 0 && Posix.S_ISDIR (pinned.st_mode));
        Posix.close (pin);
        string link = point + "/indirect";
        assert (Posix.symlink ("config", link) == 0);
        var indirect = document (File.new_for_path (link).get_uri (), "indirect");
        assert (!new Disk (indirect, {}, table).allowed);
        assert (Posix.unlink (link) == 0);
        var layout = new LayoutTab (doc, "config", true, false, false);
        layout.classify (table, {});
        assert (layout.kind == Coverage.COVERED && !layout.reference ().has_member ("base_object"));
        var snap = new Snapshot (session (uuid ()));
        snap.add (doc, "base", null);
        store.commit (snap, 0);
        reconnected_share (store, str (snap.record, "session_id"), table);
        foreach (string replacement in new string[] {root, root + prefix + source.replace ("team", "wrong") + "\n",
                 root + prefix + source.replace ("files", "other") + "\n", root + mount_line (point, "ext4", "/dev/disk"),
                 root + prefix.replace ("0:43 / ", "0:43 /elsewhere ") + source + "\n",
                 root + prefix + source + ",port=999\n",
                 root + prefix + source + ",addr=192.0.2.22\n",
                 root + prefix + source + ",prefixpath=other\n"}) {
            if (replacement == root + prefix + source + "\n") continue;
            durable (info, replacement);
            var wrong = new TestMounts (folder);
            wrong.registered = grants;
            var cached = new Disk (doc, {}, wrong);
            assert (cached.allowed && cached.status == "unavailable" && !cached.can_recreate && cached.text == null);
            assert (!wrong.inspect (uri, {}).covered && wrong.save_as_blocked (uri + "-copy", doc));
            must_reject (() => { disk.write_original (doc, {}, "wrong".data, false, wrong); });
        }
        // A stale mount table must not allow reading the exposed file.
        durable (info, root + prefix.replace (mid.to_string () + " 1 ", "999999 1 ") + source + "\n");
        var stale = new TestMounts (folder);
        stale.registered = grants;
        assert (new Disk (doc, {}, stale).status == "unavailable");
        must_reject (() => { disk.pin_for_save (doc, {}, stale); });
        assert (!new Disk (document (uri, "config"), {}, stale).allowed);
        assert (FileUtils.chmod (point + "/config", 0000) == 0);
        if (Posix.access (point + "/config", Posix.R_OK) != 0)
            assert (new Disk (doc, {}, table).status == "unreadable");
        assert (FileUtils.chmod (point + "/config", 0600) == 0);
        store.configure_mounts (grants, empty, table, false, kind);
        table.registered = store.mounts ().registered;
        assert (!table.inspect (uri, {}, doc).covered && table.inspect (uri, {}, doc).blocked);
        must_reject (() => { store.commit (snap, num (snap.record, "generation")); });
    }
    // Address consent updates the selected destination without replacing
    // the grant. Recheck the complete proposal under the writer lock.
    foreach (var src in new string[] {smb, "nfs4 files:/srv/team rw,sec=sys"}) {
        string first = root + prefix + src + ",addr=192.0.2.10\n";
        string next = first.replace ("192.0.2.10", "192.0.2.11");
        durable (info, first);
        var table = new TestMounts (folder);
        store.configure_mounts (empty, table.candidates (kind), table, false, kind);
        var grants = store.mounts ().registrations (kind);
        table.registered = grants;
        table.addresses = store.mounts ().addresses;
        var doc = document (uri, "config");
        var base_disk = new Disk (doc, {}, table);
        base_disk.establish (doc, "base");
        durable (info, next);
        var moved = new TestMounts (folder);
        moved.registered = grants;
        moved.addresses = table.addresses;
        var waiting = new Disk (doc, {}, moved);
        var offer = waiting.mount.address_change;
        assert (waiting.allowed && waiting.status == AddressChange.STATUS && waiting.text == null);
        assert (offer != null && offer.previous == "192.0.2.10" && offer.current == "192.0.2.11");
        assert (!moved.inspect (uri, {}).covered && moved.save_as_blocked (uri + "-copy", doc));
        must_reject (() => { base_disk.pin_for_save (doc, {}, moved); });
        foreach (var different in new string[] {next.replace ("files", "other"),
                 next.replace ("team", "different"), next.replace ("0:43 / ", "0:43 /other "),
                 next.replace (",addr=", ",port=123,addr="), next.replace (",addr=", ",cruid=7,addr="),
                 next.replace ("tester", "other"), next.replace ("sec=sys", "sec=krb5"),
                 next.replace ("192.0.2.11", "unknown"), next.replace (",addr=192.0.2.11", "")}) {
            if (different == next) continue;
            durable (info, different);
            var wrong = new TestMounts (folder);
            wrong.registered = grants;
            wrong.addresses = table.addresses;
            var denied = new Disk (doc, {}, wrong);
            assert (denied.status == "unavailable" && denied.mount.address_change == null);
            must_reject (() => { store.reconnect_share (offer, wrong); });
        }
        durable (info, next.replace ("192.0.2.11", "192.0.2.12"));
        must_reject (() => { store.reconnect_share (offer, new TestMounts (folder)); });
        durable (info, next);
        store.reconnect_share (offer, new TestMounts (folder));
        must_reject (() => { store.reconnect_share (offer, new TestMounts (folder)); });
        store.read ();
        moved.addresses = store.mounts ().addresses;
        assert (new Disk (doc, {}, moved).text == "base" && moved.candidates (kind).equal (grants));
        table.addresses = moved.addresses;
        assert (new Disk (doc, {}, table).status == AddressChange.STATUS);
        store.configure_mounts (grants, empty, moved, false, kind);
        assert (store.mounts ().addresses.get_size () == 0);
        must_reject (() => { store.reconnect_share (offer, moved); });
    }
    durable (info, live);
    var offered = new TestMounts (folder).candidates (kind);
    durable (info, live.replace ("username=tester", "username=other"));
    must_reject (() => { store.configure_mounts (empty, offered, new TestMounts (folder), false, kind); });
    inspect_locked (store.path);
}

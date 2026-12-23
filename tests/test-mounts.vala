// SPDX-FileCopyrightText: 2026 Peter Bolin
// SPDX-License-Identifier: GPL-3.0-only
using SessionSaverPlugin;

// Exercise the real libmount parsers against disposable tables. Only the
// hardware lookup is simulated, so none of these tests need root or real disks.
private class TestMounts : Mounts {
    private string sysfs;
    public TestMounts (string folder) {
        base (folder + "/fstab", folder + "/mountinfo");
        sysfs = folder + "/devices";
    }
    internal override string? backing_disk (string path, VolumeInfo volume) {
        // Stand in for GUdev's partition-to-disk and bus lookup only.
        if (path == sysfs + "/usb/part1" || path == sysfs + "/removable") {
            volume.mark_removable ("reader-1");
            return Path.get_dirname (path) == sysfs ? path : sysfs + "/usb";
        }
        if (path == sysfs + "/fixed/part1") return sysfs + "/fixed";
        return path;
    }
    internal override VolumeInfo? device_info (Mount.Entry entry) {
        switch (entry.source ()) {
            case "/dev/dm-0": case "/dev/dm-2":
                var volume = new VolumeInfo (entry.source () == "/dev/dm-0" ? "volume-a" : "system", "ext4");
                volume.unverified = !scan_backing (sysfs + "/" + Path.get_basename (entry.source ()),
                                                   new Gee.HashSet<string> (), volume);
                if (volume.unverified) volume.removable = true;
                return volume;
            case "/dev/disk": case "/dev/renumbered": return new VolumeInfo ("volume-a", "ext4");
            case "/dev/other": return new VolumeInfo ("volume-b", "ext4");
            case "/dev/usb": case "/dev/usb-clone": case "/dev/usb-new": case "/dev/usb-no-id":
                var media = new VolumeInfo (entry.source () == "/dev/usb-no-id" ? "" :
                    entry.source () == "/dev/usb-new" ? "other" : "usb", "ext4");
                media.mark_removable (entry.source () == "/dev/usb-clone" ? "reader-2" : "reader-1");
                media.leaves = 1;
                return media;
            case "/dev/ntfs": return new VolumeInfo ("ntfs-id", "ntfs");
            case "/dev/anonymous": return new VolumeInfo ();
            default: return null;
        }
    }
}

// SPDX-FileCopyrightText: 2026 Peter Bolin
// SPDX-License-Identifier: GPL-3.0-only
[CCode (cheader_filename = "pwd.h")]
namespace Account {
    [CCode (cname = "struct passwd", has_type_id = false)]
    public struct Entry {
        public unowned string pw_dir;
    }
    [CCode (cname = "getpwuid_r")]
    public int lookup (Posix.uid_t uid, out Entry entry, uint8* buffer, size_t size, out Entry* result);
}

// libmount handles octal escapes and the different fstab and mountinfo layouts.
[CCode (cheader_filename = "libmount/libmount.h")]
namespace Mount {
    [Compact]
    [CCode (cname = "struct libmnt_iter", free_function = "mnt_free_iter")]
    public class Iterator {
        [CCode (cname = "mnt_new_iter")]
        public Iterator (int direction = 0);
    }
    [Compact]
    [CCode (cname = "struct libmnt_table", free_function = "mnt_free_table")]
    public class Table {
        [CCode (cname = "mnt_new_table_from_file")]
        public static Table? read (string file);
        [CCode (cname = "mnt_table_next_fs")]
        public int next (Iterator iter, out unowned Entry entry);
        [CCode (cname = "mnt_table_find_target")]
        public unowned Entry? find (string target, int direction = 1);
    }
    [Compact]
    [CCode (cname = "struct libmnt_fs", free_function = "mnt_unref_fs")]
    public class Entry {
        [CCode (cname = "mnt_fs_get_source")]
        public unowned string? source ();
        [CCode (cname = "mnt_fs_get_root")]
        public unowned string? fs_root ();
        [CCode (cname = "mnt_fs_get_target")]
        public unowned string target ();
        [CCode (cname = "mnt_fs_set_target")]
        public int set_target (string target);
        [CCode (cname = "mnt_fs_get_fstype")]
        public unowned string? fs_type ();
        [CCode (cname = "mnt_fs_get_options")]
        public unowned string? options ();
        [CCode (cname = "mnt_fs_get_id")]
        public int mount_id ();
        [CCode (cname = "mnt_fs_get_devno")]
        public Posix.dev_t devno ();
        [CCode (cname = "mnt_fs_is_netfs")]
        public bool network ();
    }
}

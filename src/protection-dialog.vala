// SPDX-FileCopyrightText: 2026 Peter Bolin
// SPDX-License-Identifier: GPL-3.0-only
namespace SessionSaverPlugin {
    internal async void mount_dialog (SessionSaverWindow w, bool remote, MountGroup kind) {
        bool removable = kind == MountGroup.REMOVABLE;
        bool network = kind == MountGroup.NETWORK;
        var core = w.core;
        var store = core.store;
        if (core.blocked || core.prompting || core.moving || !store.encrypted) return;
        core.prompting = true;
        try {
            var parents = new Gee.TreeSet<string> ();
            if (remote) {
                foreach (var doc in w.window.get_documents ()) {
                    var location = doc.get_location ();
                    if (location == null || w.tracked (doc).pending_load ||
                        Xed.Tab.get_from_document (doc).get_state () != Xed.TabState.STATE_NORMAL) continue;
                    var parent = Remote.folder (location.get_uri ());
                    if (parent != null) parents.add (parent);
                }
            }
            Json.Object current = null;
            Json.Object choices = null;
            var changed_addresses = new Gee.HashSet<string> ();
            yield core.run (() => {
                if (store.read ().fallback)
                    throw new IOError.INVALID_DATA (_ ("Repair the damaged catalog before registering volumes."));
                var table = store.mounts ();
                if (remote) {
                    current = table.remotes;
                    choices = new Json.Object ();
                    foreach (var point in current.get_members ()) parents.add (point);
                    foreach (var point in parents) {
                        var root = Remote.connection (point);
                        if (root == null) continue;
                        foreach (var ancestor in Remote.ancestors (point, root)) {
                            var id = str (current, ancestor);
                            choices.set_string_member (ancestor, Remote.matches (id, root) ? id : root);
                        }
                    }
                } else {
                    current = table.registrations (kind);
                    choices = table.candidates (kind);
                    if (network)
                        foreach (var point in current.get_members ())
                            if (table.address_change (point) != null) changed_addresses.add (point);
                }
            });
            if (!w.alive || store != core.store || core.moving) return;
            var dialog = new Gtk.Dialog.with_buttons (remote ? _ ("Remote Folders") :
                network ? _ ("Network Shares") : removable ? _ ("Removable Drives") : _ ("Protected Mounts"), w.window,
                Gtk.DialogFlags.MODAL | Gtk.DialogFlags.DESTROY_WITH_PARENT,
                _ ("Cancel"), Gtk.ResponseType.CANCEL, _ ("_Apply"), Gtk.ResponseType.APPLY);
            var box = dialog.get_content_area ();
            box.margin = 16;
            box.spacing = 12;
            var info = new Gtk.Label (remote ?
                _ ("Select a trusted folder or share. Encrypted recovery caches files opened in that folder and all subfolders, including clean files. Exclusions and size limits apply. Confirm once per tree on the first save and again after reconnecting. Clearing a tree stops caching in all its subfolders. Earlier copies may remain.") :
                network ? _ ("Select trusted SMB or NFS shares mounted at local paths. Verify the server and mount point. Xed keeps encrypted copies of eligible files you open, including clean files and edits, on this computer after disconnecting. Exclusions and size limits apply. Save edits before unchecking a share. Earlier records remain until removed.") :
                removable ? _ ("Select trusted USB and removable drives. Xed keeps encrypted copies of every eligible file you open, including clean files and edits, in this computer’s recovery folder. Ejecting or unchecking a drive leaves copies there until the records are removed. Exclusions and size limits apply. Save edits before unchecking a drive.") :
                _ ("Select separate encrypted disks or unlocked FUSE vaults for offline editing. Volumes sharing the system container already have ordinary recovery. Clean files and edits are cached in this encrypted store. Exclusions and size limits apply. Clearing a selection stops caching. Earlier copies can remain."));
            info.wrap = true;
            info.max_width_chars = 58;
            box.add (info);
            var list = new Gtk.Box (Gtk.Orientation.VERTICAL, 6);
            var scroll = new Gtk.ScrolledWindow (null, null);
            scroll.set_policy (Gtk.PolicyType.NEVER, Gtk.PolicyType.AUTOMATIC);
            scroll.set_size_request (480, 155);
            scroll.add (list);
            box.add (scroll);
            var toggles = new Gee.TreeMap<string,Gtk.CheckButton> ();
            var expansions = new Gee.TreeMap<string,Gtk.CheckButton> ();
            var visible = duplicate (current);
            // Present the narrowest choice first. Hide descendants already
            // governed by one tree, including any inherited document IDs.
            var roots = new Gee.TreeSet<string> ((a, b) => remote ? strcmp (b, a) : strcmp (a, b));
            foreach (var point in current.get_members ()) roots.add (point);
            foreach (var point in choices.get_members ()) roots.add (point);
            foreach (var point in roots) {
                bool enabled = current.has_member (point);
                if (remote) {
                    var root = enabled ? Remote.connection_root (str (current, point)) : str (choices, point);
                    var tree = Remote.scope (current, point, root);
                    if (tree != null && tree != point) {
                        if (enabled) visible.remove_member (point);
                        continue;
                    }
                }
                bool missing = enabled && str (choices, point) != str (current, point);
                var button = new Gtk.CheckButton ();
                string id = str (enabled ? current : choices, point);
                bool vault = id.has_prefix (VaultMount.OFFER) || id.has_prefix (VaultMount.PREFIX);
                string description = point;
                if (removable) description += " · " + MountGrant.describe (id);
                if (network) description += " · " + NetworkShare.describe (id);
                var label = new Gtk.Label ((vault ? _ ("Vault · ") : "") + description +
                    (changed_addresses.contains (point) ? _ (" (server address changed)") :
                     missing ? _ (" (unavailable or changed)") : ""));
                label.xalign = 0;
                label.wrap = true;
                label.wrap_mode = Pango.WrapMode.WORD_CHAR;
                label.max_width_chars = 52;
                button.add (label);
                button.active = enabled;
                button.tooltip_text = (removable || network) ? description : remote ? point : vault ? point + _ ("\nUses .xed-recovery-id inside this vault") : point + "\n" + id;
                list.add (button);
                toggles[point] = button;
                if (remote && enabled && !Remote.recursive (id)) {
                    var expand = new Gtk.CheckButton.with_label (_ ("Include subfolders for this earlier selection"));
                    expand.margin_start = 24;
                    button.bind_property ("active", expand, "sensitive", BindingFlags.SYNC_CREATE);
                    expansions[point] = expand;
                    list.add (expand);
                }
            }
            if (roots.is_empty) list.add (new Gtk.Label (remote ?
                _ ("Open a WebDAV, SFTP or SMB file. The address may include a user name, but no password.") :
                network ? _ ("Mount an SMB or NFS share first. For desktop URIs use Remote Folders.") :
                removable ? _ ("Connect a USB or removable drive with a filesystem ID.") :
                _ ("No eligible disks or unlocked vaults detected.")));
            dialog.show_all ();
            int response = dialog.run ();
            var selected = new Json.Object ();
            if (response == Gtk.ResponseType.APPLY) {
                foreach (var point in toggles.keys) {
                    if (!toggles[point].active) continue;
                    string id = str (current.has_member (point) ? current : choices, point);
                    if (expansions.has_key (point) && expansions[point].active) id = Remote.expand (id);
                    selected.set_string_member (point, id);
                }
            }
            dialog.destroy ();
            if (!w.alive || response != Gtk.ResponseType.APPLY || selected.equal (visible) ||
                core.moving || core.store != store) return;
            var vaults = new Gee.ArrayList<string> ();
            foreach (var point in selected.get_members ())
                if (str (selected, point).has_prefix (VaultMount.OFFER)) vaults.add (point);
            if (!vaults.is_empty && !confirm (w.window,
                _ ("Register these unlocked vaults?\n\n%s\n\nCheck that each path is the intended vault. Xed will read or create .xed-recovery-id inside each vault to recognize it after unlocking. This random identifier can sync with the vault and stays there if you stop caching.").printf (
                    string.joinv ("\n", vaults.to_array ())))) return;
            if (!w.alive || core.store != store || core.moving) return;
            Catalog updated = null;
            yield core.run (() => {
                updated = remote ? store.configure_remotes (current, selected) :
                    store.configure_mounts (current, selected, null, !vaults.is_empty, kind);
            });
            if (store == core.store) {
                core.publish (updated);
                core.mount_policy_changed ();
            }
        } catch (Error e) {
            if (w.alive) notice (w.window, e.message);
        } finally { core.prompting = false; }
    }

    private Gtk.Entry password_field (Gtk.Box box, string hint) {
        var entry = new Gtk.Entry ();
        entry.visibility = false;
        entry.input_purpose = Gtk.InputPurpose.PASSWORD;
        entry.activates_default = true;
        var row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
        var label = new Gtk.Label (hint);
        label.xalign = 0;
        label.width_chars = 19;
        label.mnemonic_widget = entry;
        row.add (label);
        row.pack_start (entry, true, true);
        box.add (row);
        entry.bind_property ("visible", row, "visible", BindingFlags.SYNC_CREATE);
        return entry;
    }

    internal async void protection_dialog (SessionSaverWindow w, bool launch) {
        var core = w.core;
        if (!w.alive || !core.ready || core.prompting || core.moving || core.incompatible) return;
        core.prompting = true;
        var app = (Xed.App) w.window.application;
        app.hold ();
        bool unlocking = core.locked;
        bool creating = !unlocking && !core.store.encrypted;
        bool remembered = core.settings.get_boolean ("keyring");
        string title = unlocking ? _ ("Unlock Recovery") : creating ? _ ("Encrypt Recovery") : _ ("Password and Keyring");
        var dialog = new Gtk.Dialog.with_buttons (title, w.window,
            Gtk.DialogFlags.MODAL | Gtk.DialogFlags.DESTROY_WITH_PARENT,
            _ ("Cancel"), Gtk.ResponseType.CANCEL, unlocking ? _ ("_Unlock") : creating ? _ ("_Encrypt") : _ ("_Apply"), Gtk.ResponseType.OK);
        bool starting = false;
        bool opening = false;
        dialog.resizable = false;
        dialog.set_default_response (Gtk.ResponseType.OK);
        var box = dialog.get_content_area ();
        box.margin = 16;
        box.spacing = 8;
        var info = new Gtk.Label (unlocking ?
            _ ("Enter the recovery password. Cancel leaves recovery paused and normal saving available.") :
            creating ? _ ("Choose a separate empty private folder and a strong password. Losing the password can make recovery impossible. Your old folder remains a readable plaintext backup. Deleting it cannot guarantee secure erasure.") :
            _ ("Enter your current password to change it or enable automatic unlock. An unlocked desktop keyring lets applications in your session unlock recovery without this password. Turn off automatic unlock before changing the password."));
        info.wrap = true;
        info.xalign = 0;
        info.max_width_chars = 56;
        box.add (info);
        var location = new Gtk.Label (core.store.path);
        location.ellipsize = Pango.EllipsizeMode.MIDDLE;
        location.tooltip_text = core.store.path;
        location.selectable = true;
        location.max_width_chars = 56;
        location.xalign = 0;
        box.add (location);
        var fields = new Gtk.Box (Gtk.Orientation.VERTICAL, 4);
        var heading = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
        var label = new Gtk.Label.with_mnemonic (_ ("New encrypted _folder"));
        label.xalign = 0;
        heading.pack_start (label, true, true);
        var browse = new Gtk.Button.with_mnemonic (_ ("_Browse…"));
        heading.add (browse);
        fields.add (heading);
        var folder = new Gtk.Entry ();
        label.mnemonic_widget = folder;
        fields.add (folder);
        box.add (fields);
        if (creating) folder.text = core.store.path + "-encrypted";
        browse.clicked.connect (() => {
            var chooser = new Gtk.FileChooserNative (opening ? _ ("Open Encrypted Recovery Folder") : _ ("Select an Empty Private Folder"),
                dialog, Gtk.FileChooserAction.SELECT_FOLDER, _ ("Choose"), _ ("Cancel"));
            chooser.local_only = true;
            if (chooser.run () == Gtk.ResponseType.ACCEPT) folder.text = chooser.get_filename ();
            chooser.destroy ();
        });
        var current = password_field (box, unlocking ? _ ("Folder password") : _ ("Current password"));
        var next = password_field (box, _ ("New password"));
        var check = password_field (box, _ ("Repeat new password"));
        var keyring = new Gtk.CheckButton.with_mnemonic (_ ("_Unlock automatically with the desktop keyring"));
        keyring.active = remembered;
        box.add (keyring);
        var status = new Gtk.Label (unlocking && remembered ? _ ("Keyring unlock failed. Try your password.") : "");
        status.max_width_chars = 56;
        status.wrap = true;
        status.wrap_mode = Pango.WrapMode.WORD_CHAR;
        box.add (status);
        var choices = new Gtk.Box (Gtk.Orientation.VERTICAL, 4);
        var open = new Gtk.Button.with_mnemonic (_ ("_Open Existing Encrypted Folder…"));
        var start = new Gtk.Button.with_mnemonic (_ ("Start _New Encrypted Folder…"));
        open.clicked.connect (() => dialog.response (102));
        start.clicked.connect (() => dialog.response (101));
        choices.add (open);
        choices.add (start);
        box.add (choices);
        box.show_all ();
        location.visible = choices.visible = unlocking;
        fields.visible = creating;
        current.visible = !creating;
        next.visible = check.visible = !unlocking && (creating || !remembered);
        keyring.visible = !creating && !unlocking;
        dialog.show ();
        if (creating) next.grab_focus ();
        else current.grab_focus ();
        while (w.alive) {
            int response = dialog.run ();
            if ((response == 101 || response == 102) && unlocking && !opening) {
                opening = response == 102;
                starting = creating = !opening;
                unlocking = opening;
                choices.visible = false;
                current.text = "";
                current.visible = opening;
                dialog.title = opening ? _ ("Open Encrypted Recovery") : _ ("Start New Encrypted Recovery");
                ((Gtk.Button) dialog.get_widget_for_response (Gtk.ResponseType.OK)).label = opening ? _ ("_Open") : _ ("_Create");
                info.label = (opening ?
                    _ ("Choose an existing encrypted folder and enter its password. Sessions stay separate.") :
                    _ ("Choose a separate empty folder and a strong new password. This starts with no saved sessions.")) +
                    _ (" Automatic unlock will turn off. The locked folder below and its keyring entry stay untouched.");
                status.label = "";
                label.label = opening ? _ ("Existing encrypted _folder") : _ ("New encrypted _folder");
                folder.placeholder_text = _ ("Absolute path to recovery folder");
                fields.visible = true;
                next.visible = check.visible = starting;
                folder.grab_focus ();
                continue;
            }
            if (response != Gtk.ResponseType.OK) break;
            bool enable = keyring.active;
            bool toggle = !unlocking && !creating && enable != remembered;
            if ((!creating && !(toggle && !enable) && current.text == "") ||
                (!unlocking && (next.text != check.text || (!toggle && next.text == "") ||
                                (toggle && next.text != "")))) {
                status.label = _ ("Check the password fields. Change the keyring setting separately.");
                continue;
            }
            if ((creating || opening) && !Path.is_absolute (folder.text.strip ())) {
                status.label = _ ("Enter an absolute path to a recovery folder.");
                continue;
            }
            if (!unlocking && !toggle && next.text.char_count () < 15 &&
                ask (dialog, _ ("This password is short and may be easy to guess. Consider a unique passphrase of at least 15 characters."),
                     {_ ("Use _Anyway"), _ ("Choose Another Password")}) != 0) {
                next.grab_focus ();
                next.select_region (0, -1);
                continue;
            }
            string password = current.text;
            string replacement = next.text;
            string destination = folder.text.strip ();
            current.text = next.text = check.text = "";
            dialog.sensitive = false;
            status.label = _ ("Checking recovery data…");
            try {
                if (starting || opening) {
                    yield core.choose_encrypted (destination, opening ? password : replacement, opening, launch);
                } else if (unlocking) {
                    yield core.unlock (password, launch);
                } else if (creating) {
                    yield core.move (destination, app, replacement);
                } else if (toggle) {
                    if (!core.settings.is_writable ("keyring"))
                        throw new IOError.FAILED (_ ("The keyring preference is read-only."));
                    if (!enable) core.settings.set_boolean ("keyring", false);
                    try { yield core.run (() => core.store.keyring (enable, password)); }
                    catch (Error e) {
                        if (enable) throw e;
                        if (w.alive) notice (dialog, _ ("Automatic unlock is off. Check the desktop keyring for an Xed recovery entry and remove it manually if needed. %s").printf (e.message));
                    }
                    if (enable) core.settings.set_boolean ("keyring", true);
                    Settings.sync ();
                } else {
                    yield core.run (() => core.store.change_password (password, replacement));
                }
                break;
            } catch (Error e) {
                if (!w.alive) break;
                status.label = e.message;
                dialog.sensitive = true;
                if (creating) next.grab_focus ();
                else current.grab_focus ();
            } finally {
                wipe_password (password);
                wipe_password (replacement);
            }
        }
        dialog.destroy ();
        core.prompting = false;
        if ((unlocking || starting) && !core.locked) {
            foreach (var child in app.get_main_windows ()) {
                var owner = child.get_data<SessionSaverWindow> ("sessionsaver-owner");
                if (owner != null) owner.unlocked (launch && !starting, starting || opening);
            }
        } else if (w.alive && creating && core.store.encrypted) {
            notice (w.window, _ ("Encrypted recovery verified. The previous folder still contains plaintext. Verify recovery after restarting before retiring that backup."));
        }
        app.release ();
    }
}

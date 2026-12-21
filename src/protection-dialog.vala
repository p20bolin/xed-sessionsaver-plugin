// SPDX-License-Identifier: GPL-3.0-only
namespace SessionSaverPlugin {
    private Gtk.Entry password_field (Gtk.Box box, string hint) {
        var entry = new Gtk.Entry ();
        entry.visibility = false;
        entry.input_purpose = Gtk.InputPurpose.PASSWORD;
        entry.placeholder_text = hint;
        entry.activates_default = true;
        box.add (entry);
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
        string title = unlocking ? "Unlock Recovery" : creating ? "Encrypt Recovery" : "Password and Keyring";
        var dialog = new Gtk.Dialog.with_buttons (title, w.window,
            Gtk.DialogFlags.MODAL | Gtk.DialogFlags.DESTROY_WITH_PARENT,
            "Cancel", Gtk.ResponseType.CANCEL, unlocking ? "_Unlock" : creating ? "_Encrypt" : "_Apply", Gtk.ResponseType.OK);
        dialog.set_default_response (Gtk.ResponseType.OK);
        var box = dialog.get_content_area ();
        box.margin = 16;
        box.spacing = 10;
        var info = new Gtk.Label (unlocking ?
            "Enter the recovery password. Cancel leaves recovery paused and normal saving available." :
            creating ? "Choose a separate empty private folder and a strong password. Losing the password can make recovery impossible. Your old folder remains a readable plaintext backup. Deleting it cannot guarantee secure erasure." :
            "Enter your current password to change it or enable automatic unlock. An unlocked desktop keyring lets applications in your session unlock recovery without this password. Turn off automatic unlock before changing the password.");
        info.wrap = true;
        info.max_width_chars = 56;
        box.add (info);
        var folder = new Gtk.Entry ();
        if (creating) {
            folder.text = core.store.path + "-encrypted";
            box.add (folder);
        }
        var current = password_field (box, "Current password");
        var next = password_field (box, "New password");
        var check = password_field (box, "Repeat new password");
        var keyring = new Gtk.CheckButton.with_mnemonic ("_Unlock automatically with the desktop keyring");
        keyring.active = remembered;
        box.add (keyring);
        var status = new Gtk.Label (unlocking && remembered ? "Keyring unlock failed. Try your password." : "");
        status.max_width_chars = 56;
        status.wrap = true;
        box.add (status);
        dialog.show_all ();
        current.visible = !creating;
        next.visible = check.visible = !unlocking && (creating || !remembered);
        keyring.visible = !creating && !unlocking;
        if (creating) next.grab_focus ();
        else current.grab_focus ();
        while (w.alive && dialog.run () == Gtk.ResponseType.OK) {
            bool enable = keyring.active;
            bool toggle = !unlocking && !creating && enable != remembered;
            if ((!creating && !(toggle && !enable) && current.text == "") ||
                (!unlocking && (next.text != check.text || (!toggle && next.text == "") ||
                                (toggle && next.text != "")))) {
                status.label = "Check the password fields. Change the keyring setting separately.";
                continue;
            }
            string password = current.text;
            string replacement = next.text;
            string destination = folder.text.strip ();
            current.text = next.text = check.text = "";
            dialog.sensitive = false;
            status.label = "Checking recovery data…";
            try {
                if (unlocking) {
                    yield core.unlock (password, launch);
                } else if (creating) {
                    yield core.move (destination, app, replacement);
                } else if (toggle) {
                    if (!core.settings.is_writable ("keyring"))
                        throw new IOError.FAILED ("The keyring preference is read-only.");
                    if (!enable) core.settings.set_boolean ("keyring", false);
                    try { yield core.run (() => core.store.keyring (enable, password)); }
                    catch (Error e) {
                        if (enable) throw e;
                        if (w.alive) notice (dialog, "Automatic unlock is off. Check the desktop keyring for an Xed recovery entry and remove it manually if needed. " + e.message);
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
        if (unlocking && !core.locked) {
            foreach (var child in app.get_main_windows ()) {
                var owner = child.get_data<SessionSaverWindow> ("sessionsaver-owner");
                if (owner != null) owner.unlocked (launch);
            }
        } else if (w.alive && creating && core.store.encrypted) {
            notice (w.window, "Encrypted recovery verified. The previous folder still contains plaintext. Verify recovery after restarting before retiring that backup.");
        }
        app.release ();
    }
}

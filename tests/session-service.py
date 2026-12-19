"""Minimal Cinnamon session protocol fixture on the GUI runner's private bus."""
import os
from pathlib import Path
import sys

import dbus
import dbus.service
from dbus.mainloop.glib import DBusGMainLoop
from gi.repository import GLib

MANAGER = 'org.gnome.SessionManager'
CLIENT = MANAGER + '.ClientPrivate'
PATH = '/org/gnome/SessionManager'
CLIENT_PATH = PATH + '/Client1'


class Manager(dbus.service.Object):
    cookie = 0

    @dbus.service.method(MANAGER, in_signature='ss', out_signature='o')
    def RegisterClient(self, name, startup):
        print('registered', name, flush=True)
        return CLIENT_PATH

    @dbus.service.method(MANAGER, in_signature='o')
    def UnregisterClient(self, path):
        print('unregistered', path, flush=True)

    @dbus.service.method(MANAGER, in_signature='susu', out_signature='u')
    def Inhibit(self, app, window, reason, flags):
        self.cookie += 1
        print('inhibit', self.cookie, flags, reason, flush=True)
        return self.cookie

    @dbus.service.method(MANAGER, in_signature='u')
    def Uninhibit(self, cookie):
        print('uninhibit', cookie, flush=True)


class Client(dbus.service.Object):
    @dbus.service.method(CLIENT, in_signature='bs')
    def EndSessionResponse(self, ok, reason):
        print('response', bool(ok), flush=True)

    @dbus.service.signal(CLIENT, signature='u')
    def QueryEndSession(self, flags):
        pass

    @dbus.service.signal(CLIENT, signature='u')
    def EndSession(self, flags):
        pass

    @dbus.service.signal(CLIENT, signature='')
    def CancelEndSession(self):
        pass


def command(source, condition):
    name = sys.stdin.readline().strip()
    if name == 'query':
        client.QueryEndSession(0)
    elif name == 'cancel':
        client.CancelEndSession()
    elif name == 'end':
        client.EndSession(1)
    else:
        loop.quit()
        return False
    print(name, flush=True)
    return True


if __name__ == '__main__':
    assert Path.cwd().parent == Path(__file__).resolve().parents[1] / 'build/gui'
    assert Path(os.environ['XDG_DATA_HOME']).parent == Path.cwd()
    DBusGMainLoop(set_as_default=True)
    bus = dbus.SessionBus()
    name = dbus.service.BusName(MANAGER, bus, do_not_queue=True)
    manager = Manager(name, PATH)
    client = Client(name, CLIENT_PATH)
    loop = GLib.MainLoop()
    GLib.io_add_watch(sys.stdin, GLib.IO_IN | GLib.IO_HUP, command)
    print('ready', flush=True)
    loop.run()

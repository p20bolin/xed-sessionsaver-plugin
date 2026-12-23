# SPDX-FileCopyrightText: 2026 Peter Bolin
# SPDX-License-Identifier: GPL-3.0-only
"""Disposable, loopback-only WebDAV server for the private GVfs session."""
from contextlib import contextmanager
from hashlib import sha256
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from threading import Thread
from urllib.parse import urlsplit


class Handler(BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'

    def log_message(self, *_):
        pass

    def reply(self, status, body=b'', mime='text/plain'):
        self.send_response(status)
        self.send_header('Content-Type', mime)
        self.send_header('Content-Length', str(len(body)))
        self.send_header('Connection', 'close')
        self.send_header('DAV', '1')
        self.send_header('Allow', 'OPTIONS, PROPFIND, GET, HEAD, PUT')
        self.send_header('ETag', self.server.tag)
        self.end_headers()
        if self.command != 'HEAD':
            if self.command == 'GET' and status == 200 and self.server.interrupt_read:
                # The client has already seen the full size and valid version tag.
                # Close the connection halfway through the response.
                self.server.interrupted = True
                self.wfile.write(body[:len(body) // 2])
                self.close_connection = True
                return
            self.wfile.write(body)

    def allowed(self):
        if self.server.denied:
            self.reply(403)
            return False
        if urlsplit(self.path).path != self.server.path:
            self.reply(404)
            return False
        return True

    def do_OPTIONS(self):
        self.reply(200)

    def do_PROPFIND(self):
        self.rfile.read(int(self.headers.get('Content-Length', 0)))
        path = urlsplit(self.path).path
        if path == '/' or self.server.path.startswith(path.rstrip('/') + '/'):
            content = '<D:collection/>'
        elif self.allowed():
            content = ''
        else:
            return
        body = f"""<?xml version="1.0" encoding="utf-8"?>
<D:multistatus xmlns:D="DAV:"><D:response><D:href>{path}</D:href>
<D:propstat><D:prop><D:resourcetype>{content}</D:resourcetype>
<D:getcontentlength>{len(self.server.data)}</D:getcontentlength>
<D:getcontenttype>text/plain</D:getcontenttype>
<D:getlastmodified>Mon, 03 Apr 2023 12:00:00 GMT</D:getlastmodified>
<D:getetag>{self.server.tag}</D:getetag>
</D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat>
</D:response></D:multistatus>"""
        self.reply(207, body.encode(), 'application/xml')

    def do_GET(self):
        if self.allowed():
            self.reply(200, self.server.data)

    do_HEAD = do_GET

    def do_PUT(self):
        data = self.rfile.read(int(self.headers.get('Content-Length', 0)))
        if not self.allowed():
            return
        if self.server.race:
            self.server.data = b'late edit\n'
            self.server.race = False
        # Ordinary DAV servers accept unconditional PUT. Record even
        # unsuccessful attempts so a native close save cannot go unnoticed.
        match = self.headers.get('If-Match')
        self.server.attempts.append(match)
        if match is not None and match != self.server.tag:
            self.reply(412)
            return
        self.server.writes.append(data)
        self.server.data = data
        self.reply(204)


class WebDAV(ThreadingHTTPServer):
    path = '/project/notes.txt'
    data = b'base text\n'
    denied = False
    interrupt_read = False
    interrupted = False
    race = False

    @property
    def tag(self):
        return '"' + sha256(self.data).hexdigest() + '"'


@contextmanager
def server():
    with WebDAV(('127.0.0.1', 0), Handler) as dav:
        dav.writes = []
        dav.attempts = []
        dav.root = f'dav://127.0.0.1:{dav.server_port}/'
        dav.uri = dav.root + dav.path.lstrip('/')
        worker = Thread(target=dav.serve_forever, daemon=True)
        worker.start()
        try:
            yield dav
        finally:
            dav.shutdown()
            worker.join()

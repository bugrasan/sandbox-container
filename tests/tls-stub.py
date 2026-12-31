#!/usr/bin/env python3
"""TLS server for tests/live/proxy-image.bats and ca.bats.

Usage: tls-stub.py <port>:<certificate>:<key>...
Prints one JSON line per request that it gets: port, path, and headers.
"""

import json
import ssl
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        record = {
            "port": self.server.server_port,
            "path": self.path,
            "headers": self.headers.items(),
        }
        print(json.dumps(record), flush=True)
        body = b"stub answer\n"
        self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    # claude sends POST; the body does not matter, as the connection ends here
    def do_POST(self):
        self.close_connection = True
        self.do_GET()

    def log_message(self, *_args):
        pass


for arg in sys.argv[1:]:
    port, cert, key = arg.split(":")
    server = ThreadingHTTPServer(("0.0.0.0", int(port)), Handler)
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(cert, key)
    server.socket = context.wrap_socket(server.socket, server_side=True)
    threading.Thread(target=server.serve_forever).start()
print("ready", flush=True)

#!/usr/bin/env python3
"""TLS server for proxy-image.bats, squid-conf.bats, and ca.bats in tests/live/.

Usage: tls-stub.py <port>:<certificate>:<key>...
Prints one JSON line per request that it gets: port, path, and headers.
A request for a WebSocket gets the answer 101, then each line comes back with
"echo " before it, without the frames of the protocol.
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
        if self.headers.get("Upgrade", "").lower() == "websocket":
            self.wfile.write(
                b"HTTP/1.1 101 Switching Protocols\r\n"
                b"Upgrade: websocket\r\nConnection: Upgrade\r\n\r\n"
            )
            for line in self.rfile:
                self.wfile.write(b"echo " + line)
            self.close_connection = True
            return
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

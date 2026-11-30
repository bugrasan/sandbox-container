"""Mock of the GitHub App API for tests/broker.bats (TST-01).

Usage: mock-github-api.py PORT LOGFILE [PORTFILE]
PORT 0 picks a free port; PORTFILE receives the chosen port.

Log lines: GET <path>, JWT <jwt>, ISS <iss>, BODY <json>,
MINT ghs_<n>, REVOKE <token>
"""
import base64
import http.server
import json
import sys

log = open(sys.argv[2], "a")
count = [0]


def note(line):
    log.write(line + "\n")
    log.flush()


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def bearer(self):
        return self.headers.get("Authorization", "").split(" ")[-1]

    def note_jwt(self):
        jwt = self.bearer()
        note("JWT " + jwt)
        payload = jwt.split(".")[1]
        payload += "=" * (-len(payload) % 4)
        claims = json.loads(base64.urlsafe_b64decode(payload))
        note("ISS " + str(claims.get("iss")))

    def reply(self, code, obj=None):
        body = json.dumps(obj).encode() if obj is not None else b""
        self.send_response(code)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        note("GET " + self.path)
        self.note_jwt()
        self.reply(200, [{"id": 42, "account": {"login": "acme"},
                          "repository_selection": "selected"}])

    def do_POST(self):
        body = self.rfile.read(int(self.headers["Content-Length"]))
        self.note_jwt()
        note("BODY " + body.decode())
        count[0] += 1
        note("MINT ghs_%d" % count[0])
        self.reply(201, {"token": "ghs_%d" % count[0]})

    def do_DELETE(self):
        note("REVOKE " + self.bearer())
        self.reply(204)


server = http.server.ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])),
                                         Handler)
if len(sys.argv) > 3:
    with open(sys.argv[3], "w") as f:
        f.write(str(server.server_address[1]))
server.serve_forever()

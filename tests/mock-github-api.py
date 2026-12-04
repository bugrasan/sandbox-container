"""Mock of the GitHub App API for tests/broker.bats (TST-01, TST-06).

Usage: mock-github-api.py [options] PORT LOGFILE [PORTFILE]
PORT 0 picks a free port; PORTFILE receives the chosen port.

Options (all optional):
  --cert FILE --key FILE   serve HTTPS with this certificate and key
  --repos LIST             comma-separated owner/name of the installation
                           (default acme/my-repo; an empty value means none)
  --max-per-page N         cap of per_page on listings (default 100)
  --token-life SECONDS     token life for expires_at (default 3600)
  --token-pad LENGTH       pad minted tokens with "x" to this length
  --installation-perms JSON  permissions of the installation, answered by
                           GET /app/installations/<id> (default: contents,
                           pull_requests, issues write; actions, checks,
                           statuses, metadata read)

Paths work with and without the /api/v3 prefix (GitHub Enterprise style).
JWT routes (/app/...): GET /app/installations, GET /app/installations/<id>
(permissions, suspended_at; --suspended sets a timestamp), POST
/app/installations/<id>/access_tokens, mint -> ghs_<n>.
Token routes (any non-revoked minted token authorizes; others get 401):
GET /installation/repositories?per_page=&page= (Link header, total_count),
GET /repos/<owner>/<repo> (404 when not in the installation),
DELETE /installation/token (revoke).
Control routes (POST, no authorization):
  /_control/fail-mint        mints fail; JSON {"status": N, "body": X}
                             optional (500, {"message": "mint failed"});
                             a string body is sent as is, text/html
  /_control/mint-ok          mints work again
  /_control/hold-mint        later mints wait (at most 60 s) before they answer
  /_control/release-mint     waiting and later mints proceed
  /_control/token-life       body: whole seconds for later mints
  /_control/repo-status      JSON {"repo": "o/r", "status": 401 | "drop"}
                             forces the status of GET /repos/o/r; "drop"
                             closes the connection with no response;
                             "status": null removes the rule

Log lines: GET <path>, JWT <jwt>, ISS <iss>, BODY <json>, UA <agent>,
MINT ghs_<n>, MINTFAIL <status>, REVOKE <token>,
API <status> <token> <path> (token routes), CONTROL <path> <body>
"""
import argparse
import base64
import http.server
import json
import socketserver
import ssl
import sys
import threading
import time
import urllib.parse

parser = argparse.ArgumentParser()
parser.add_argument("port", type=int)
parser.add_argument("logfile")
parser.add_argument("portfile", nargs="?")
parser.add_argument("--cert")
parser.add_argument("--key")
parser.add_argument("--repos", default="acme/my-repo")
parser.add_argument("--suspended", action="store_true")
parser.add_argument("--max-per-page", type=int, default=100)
parser.add_argument("--token-life", type=int, default=3600)
parser.add_argument("--token-pad", type=int, default=0)
parser.add_argument("--installation-perms", default=json.dumps({
    "contents": "write", "pull_requests": "write", "issues": "write",
    "actions": "read", "checks": "read", "statuses": "read",
    "metadata": "read"}))
args = parser.parse_args()

log = open(args.logfile, "a")
lock = threading.Lock()
# Cleared by /_control/hold-mint; a mint waits for it, bounded so that a
# forgotten release cannot hang a mint forever
mint_gate = threading.Event()
mint_gate.set()
count = [0]
valid = set()
repos = [r for r in args.repos.split(",") if r]
state = {"fail_mint": None, "fail_body": None, "life": args.token_life, "repo_status": {}}
tls = None
if args.cert:
    tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    tls.load_cert_chain(args.cert, args.key)


def note(line):
    with lock:
        log.write(line + "\n")
        log.flush()


class Handler(http.server.BaseHTTPRequestHandler):
    def setup(self):
        # Handshake in the handler thread, so a silent client cannot block
        # the accept loop
        if tls:
            self.request = tls.wrap_socket(self.request, server_side=True)
        super().setup()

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

    def reply(self, code, obj=None, headers=()):
        if isinstance(obj, str):
            body = obj.encode()
            headers = list(headers) + [("Content-Type", "text/html")]
        else:
            body = json.dumps(obj).encode() if obj is not None else b""
        self.send_response(code)
        self.send_header("Content-Length", str(len(body)))
        for k, v in headers:
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(body)

    def route(self):
        url = urllib.parse.urlsplit(self.path)
        path = url.path
        if path.startswith("/api/v3/"):
            path = path[len("/api/v3"):]
        return path, urllib.parse.parse_qs(url.query)

    def token_auth(self, path):
        token = self.bearer()
        ok = token in valid
        note("UA " + self.headers.get("User-Agent", ""))
        if not ok:
            note("API 401 %s %s" % (token, path))
            self.reply(401, {"message": "Bad credentials"})
        return ok, token

    def do_GET(self):
        note("GET " + self.path)
        path, query = self.route()
        if path.startswith("/installation/repositories"):
            self.list_repositories(path, query)
        elif path.startswith("/repos/"):
            self.get_repository(path)
        elif path.startswith("/app/installations/"):
            self.note_jwt()
            self.reply(200, {"id": int(path.rsplit("/", 1)[1]),
                             "permissions": json.loads(
                                 args.installation_perms),
                             "suspended_at": "2026-01-01T00:00:00Z"
                             if args.suspended else None})
        else:
            self.note_jwt()
            self.reply(200, [{"id": 42, "account": {"login": "acme"},
                              "repository_selection": "selected"}])

    def list_repositories(self, path, query):
        ok, token = self.token_auth(path)
        if not ok:
            return
        per = min(int(query.get("per_page", ["30"])[0]), args.max_per_page)
        page = int(query.get("page", ["1"])[0])
        chunk = repos[(page - 1) * per:page * per]
        links = []
        if page * per < len(repos):
            scheme = "https" if tls else "http"
            prefix = "/api/v3" if self.path.startswith("/api/v3/") else ""
            links.append('<%s://%s%s%s?per_page=%d&page=%d>; rel="next"' % (
                scheme, self.headers["Host"], prefix, path, per, page + 1))
        note("API 200 %s %s" % (token, self.path))
        self.reply(200, {"total_count": len(repos),
                         "repository_selection": "selected",
                         "repositories": [
                             {"full_name": r, "name": r.split("/")[1]}
                             for r in chunk]},
                   [("Link", ", ".join(links))] if links else [])

    def get_repository(self, path):
        full = path[len("/repos/"):]
        rule = state["repo_status"].get(full)
        if rule == "drop":
            note("API drop - %s" % path)
            self.close_connection = True
            return
        ok, token = self.token_auth(path)
        if not ok:
            return
        if rule is not None:
            note("API %d %s %s" % (rule, token, self.path))
            self.reply(rule, {"message": "forced"})
        elif full in repos:
            note("API 200 %s %s" % (token, self.path))
            self.reply(200, {"full_name": full})
        else:
            note("API 404 %s %s" % (token, self.path))
            self.reply(404, {"message": "Not Found"})

    def do_POST(self):
        body = self.rfile.read(int(self.headers.get("Content-Length", 0)))
        path, _ = self.route()
        if path.startswith("/_control/"):
            self.control(path, body.decode())
            return
        self.note_jwt()
        note("BODY " + body.decode())
        if state["fail_mint"]:
            note("MINTFAIL %d" % state["fail_mint"])
            body = state["fail_body"]
            self.reply(state["fail_mint"],
                       {"message": "mint failed"} if body is None else body)
            return
        mint_gate.wait(60)
        with lock:
            count[0] += 1
            n = count[0]
        token = "ghs_%d" % n
        token += "x" * max(0, args.token_pad - len(token))
        valid.add(token)
        note("MINT " + token)
        expires = time.strftime("%Y-%m-%dT%H:%M:%SZ",
                                time.gmtime(time.time() + state["life"]))
        self.reply(201, {"token": token, "expires_at": expires})

    def control(self, path, body):
        note("CONTROL %s %s" % (path, body))
        if path == "/_control/fail-mint":
            opts = json.loads(body) if body else {}
            state["fail_mint"] = opts.get("status", 500)
            state["fail_body"] = opts.get("body")
        elif path == "/_control/mint-ok":
            state["fail_mint"] = None
            state["fail_body"] = None
        elif path == "/_control/hold-mint":
            mint_gate.clear()
        elif path == "/_control/release-mint":
            mint_gate.set()
        elif path == "/_control/token-life":
            state["life"] = int(body)
        elif path == "/_control/repo-status":
            rule = json.loads(body)
            if rule.get("status") is None:
                state["repo_status"].pop(rule["repo"], None)
            else:
                state["repo_status"][rule["repo"]] = rule["status"]
        else:
            self.reply(404)
            return
        self.reply(204)

    def do_DELETE(self):
        token = self.bearer()
        note("REVOKE " + token)
        valid.discard(token)
        self.reply(204)


class Server(http.server.ThreadingHTTPServer):
    # HTTPServer.server_bind calls socket.getfqdn(), which can take 35 s
    # on macOS runners (BUG-06); the name is not needed here
    def server_bind(self):
        socketserver.TCPServer.server_bind(self)
        host, port = self.server_address[:2]
        self.server_name = host
        self.server_port = port

    def handle_error(self, request, client_address):
        # Failed handshakes and dropped connections are expected
        pass


server = Server(("127.0.0.1", args.port), Handler)
if args.portfile:
    with open(args.portfile, "w") as f:
        f.write(str(server.server_address[1]))
server.serve_forever()

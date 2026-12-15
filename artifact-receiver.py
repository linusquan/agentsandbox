#!/usr/bin/env python3
"""Tiny artifact receiver for kagent lab.

Agent does:  wget --post-file=f (or curl -X PUT) -H "Authorization: Bearer placeholder" --data-binary @f \
               http://host.docker.internal:8788/<agent-name>/<filename>
The egress gateway replaces the placeholder with an Actor JWT whose
sub = actor/<atespace>/session-<session-id>. We take the session id from the
token (agent cannot fake it) and write to test/<agent>/<session-id>/<filename>.

LAB ONLY: decodes the JWT without verifying the signature. Production must
verify iss/signature (JWKS at the ate idp), aud and exp.
"""
import base64, json, os, re, time
from http.server import BaseHTTPRequestHandler, HTTPServer

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "test")
AUDIENCE = "host-artifacts"
SAFE = re.compile(r"^[A-Za-z0-9._-]{1,128}$")

def claims(auth):
    if not auth.startswith("Bearer "):
        return None
    try:
        payload = auth[7:].split(".")[1]
        payload += "=" * (-len(payload) % 4)
        return json.loads(base64.urlsafe_b64decode(payload))
    except Exception:
        return None

class H(BaseHTTPRequestHandler):
    def do_PUT(self):
        c = claims(self.headers.get("Authorization", ""))
        if not c:
            return self.reply(401, "missing or bad token (placeholder not replaced?)")
        aud = c.get("aud"); aud = aud if isinstance(aud, list) else [aud]
        if AUDIENCE not in aud or c.get("exp", 0) < time.time():
            return self.reply(403, "wrong audience or expired")
        m = re.match(r"^actor/[^/]+/session-([0-9a-f-]+)$", c.get("sub", ""))
        parts = self.path.strip("/").split("/")
        if not m or len(parts) != 2 or not all(SAFE.match(p) for p in parts):
            return self.reply(400, "expected PUT /<agent>/<filename>")
        agent, name = parts
        d = os.path.join(ROOT, agent, m.group(1)); os.makedirs(d, exist_ok=True)
        n = int(self.headers.get("Content-Length", 0))
        data = self.rfile.read(n)
        if not n or len(data) != n:
            return self.reply(400, f"body incomplete: got {len(data)} of {n} bytes")
        with open(os.path.join(d, name), "wb") as f:
            f.write(data)
        self.reply(201, f"saved test/{agent}/{m.group(1)}/{name} ({n} bytes)")
    do_POST = do_PUT  # BusyBox wget can only POST (--post-file)

    def reply(self, code, msg):
        self.send_response(code); self.end_headers(); self.wfile.write((msg + "\n").encode())
        print(code, self.path, msg, flush=True)

if __name__ == "__main__":
    print(f"listening on :8788, writing under {ROOT}", flush=True)
    HTTPServer(("0.0.0.0", 8788), H).serve_forever()

"""Sign the live Xero suite in to the AU demo company.

Uses the Xero development app but keeps a separate login, which also covers pay
runs and payslips. Saves nothing unless Xero confirms one AU demo company.
"""
import base64
import http.server
import json
import os
import secrets
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

SCOPES = "offline_access payroll.employees payroll.payruns payroll.payslip payroll.settings payroll.timesheets accounting.settings.read"
OUT = os.environ["XERO_LIVE_LOGIN_FILE"]
CID, SECRET, REDIRECT = (os.environ.get(k) or sys.exit("missing " + k) for k in ("XERO_CLIENT_ID", "XERO_CLIENT_SECRET", "XERO_REDIRECT_URI"))
target = urllib.parse.urlsplit(REDIRECT)
if target.hostname != "localhost" or target.port != 7999: sys.exit("REFUSING: unexpected redirect address")
state, result = secrets.token_urlsafe(32), {}

class Handler(http.server.BaseHTTPRequestHandler):
    timeout = 10
    def do_GET(self):
        url = urllib.parse.urlsplit(self.path); q = urllib.parse.parse_qs(url.query)
        if url.path != target.path or not secrets.compare_digest(q.get("state", [""])[0], state): return self.send_error(404)
        result.update({k: q[k][0] for k in ("code", "error") if k in q})
        body = b"Received. You can close this tab; the result is in the terminal."
        self.send_response(200); self.send_header("Content-Type", "text/plain"); self.send_header("Content-Length", str(len(body))); self.end_headers(); self.wfile.write(body)
    def log_message(self, *a): pass

def get(url, token, tenant=None):
    h = {"Authorization": "Bearer " + token, "Accept": "application/json"}
    if tenant: h["Xero-tenant-id"] = tenant
    return json.load(urllib.request.urlopen(urllib.request.Request(url, headers=h), timeout=30))

server = http.server.HTTPServer(("127.0.0.1", 7999), Handler); server.timeout = 1
print("OPEN https://login.xero.com/identity/connect/authorize?" + urllib.parse.urlencode({"response_type": "code", "client_id": CID, "redirect_uri": REDIRECT, "scope": SCOPES, "state": state}, quote_via=urllib.parse.quote), flush=True)
end = time.monotonic() + 60 * float(sys.argv[1] if len(sys.argv) > 1 else 25)
while not result and time.monotonic() < end: server.handle_request()
server.server_close()
if "code" not in result: sys.exit("no approval received: " + result.get("error", "timed out"))
req = urllib.request.Request("https://identity.xero.com/connect/token", urllib.parse.urlencode({"grant_type": "authorization_code", "code": result["code"], "redirect_uri": REDIRECT}).encode(), {"Authorization": "Basic " + base64.b64encode((CID + ":" + SECRET).encode()).decode()})
try: token = json.load(urllib.request.urlopen(req, timeout=30))
except urllib.error.HTTPError as e: sys.exit("token exchange failed: HTTP %d" % e.code)
demo = []
for c in get("https://api.xero.com/connections", token["access_token"]):
    if "demo company" not in (c.get("tenantName") or "").lower(): continue
    o = get("https://api.xero.com/api.xro/2.0/Organisation", token["access_token"], c["tenantId"])["Organisations"][0]
    if o.get("IsDemoCompany") is True and o.get("CountryCode") == "AU": demo.append(c)
if len(demo) != 1: sys.exit("REFUSING: expected one AU demo company, found %d; login not saved" % len(demo))
missing = set(SCOPES.split()) - set(token.get("scope", "").split())
fd = os.open(OUT, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
with os.fdopen(fd, "w") as f: json.dump({"tenantId": demo[0]["tenantId"], "refresh_token": token["refresh_token"], "access_token": token["access_token"], "expires_at": time.time() + token["expires_in"], "scope": token.get("scope")}, f)
print("SAVED login for", demo[0]["tenantName"], "| missing permissions:", sorted(missing) or "none", flush=True)

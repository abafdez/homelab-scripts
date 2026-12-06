"""Tiny fake of the deSEC API, enough to exercise the desec-token web page offline.

    python3 mock_desec.py PORT [RETRY_AFTER]

Serves http://127.0.0.1:PORT/api/v1/... with:
  - tokens: list, create, read, PATCH, delete, logout; perm_manage_tokens and
    "restricted tokens can't manage tokens" enforced
  - RRset policies: list, create (default policy first, no duplicates),
    PATCH, delete; deSEC's priority matching for writes
  - auto_policy: refused next to a permissive default, creates a deny
    default when there is none
  - RRsets: list a domain's (seeded with a few host names), read one,
    create one or several (bulk, all-or-nothing), bulk
    PATCH with records [] to delete, delete one
  - CORS headers like deSEC's (any origin), so the web page can use it too
  - rate limiting: the 2nd RRset write answers 429 with Retry-After
    RETRY_AFTER seconds (default 1), so the client's waiting is exercised

All secrets below are fake and only valid against this mock.
"""
import json, sys, uuid, datetime, re
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

RETRY_AFTER = sys.argv[2] if len(sys.argv) > 2 else "1"
def rr(sub, ty, *recs): return {(sub, ty): {"subname": sub, "type": ty, "ttl": 3600, "records": list(recs)}}
S = {"domains": {"acme.example.org": {**rr("nas", "A", "192.0.2.10"), **rr("www", "CNAME", "nas.acme.example.org.")},
                 "example.dedyn.io": {**rr("router", "A", "192.0.2.20"), **rr("router", "AAAA", "2001:db8::20")}},
     "tokens": {}, "writes": 0}

def now():
    return datetime.datetime.now(datetime.timezone.utc).isoformat()

def mk(name, secret, manage=False, **kw):
    t = dict(id=str(uuid.uuid4()), created=now(), name=name, token=secret, perm_manage_tokens=manage,
             perm_create_domain=False, perm_delete_domain=False, allowed_subnets=["0.0.0.0/0", "::/0"],
             max_age=None, max_unused_period=None, last_used=None, is_valid=True, mfa=None,
             auto_policy=False, user_override=None, owner="someone@example.com", policies=[])
    t.update(kw); S["tokens"][t["id"]] = t; return t

mk("setup-admin", "ADMINadmin1234567890abcdefgh", manage=True)
mk("scoped", "SCOPEDscoped34567890abcdefg")
mk("risky", "RISKYrisky234567890abcdefghi", perm_manage_tokens=True)
mk("other", "OTHERother234567890abcdefghi")

pub = lambda t: {k: v for k, v in t.items() if k not in ("token", "policies")}
is_default = lambda p: p["domain"] is None and p["subname"] is None and p["type"] is None

def allowed(t, d, s, ty):
    if not t["policies"]: return True
    for key in [(d,s,ty),(d,s,None),(d,None,ty),(d,None,None),(None,s,ty),(None,s,None),(None,None,ty),(None,None,None)]:
        for p in t["policies"]:
            if (p["domain"], p["subname"], p["type"]) == key: return p["perm_write"]
    return False

class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def out(self, code, obj=None, hdr=None):
        b = b"" if obj is None else json.dumps(obj).encode()
        self.send_response(code)
        for k, v in (hdr or {}).items(): self.send_header(k, v)
        self.cors()
        self.send_header("Content-Type", "application/json"); self.send_header("Content-Length", str(len(b)))
        self.end_headers(); self.wfile.write(b)
    def cors(self):                 # what desec.io sends: any origin, no cookies
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Allow-Headers", "accept, authorization, content-type")
        self.send_header("Access-Control-Allow-Methods", "DELETE, GET, OPTIONS, PATCH, POST, PUT")
    def do_OPTIONS(self):           # the browser's preflight
        self.send_response(200); self.cors(); self.send_header("Content-Length", "0"); self.end_headers()
    def auth(self):
        h = self.headers.get("Authorization", "")
        for t in S["tokens"].values():
            if h == "Token " + t["token"]:
                t["last_used"] = now(); return t
        return None
    def body(self):
        n = int(self.headers.get("Content-Length") or 0); return json.loads(self.rfile.read(n) or b"null")
    def throttled(self):
        S["writes"] += 1
        return S["writes"] == 2
    def handle_any(self, m):
        if "/api/v1" not in self.path: return self.out(404)
        t = self.auth()
        if not t: return self.out(401, {"detail": "Invalid token."})
        p = self.path.split("/api/v1", 1)[1]
        if p == "/auth/logout/" and m == "POST":
            del S["tokens"][t["id"]]; return self.out(204)
        if p == "/domains/" and m == "GET":
            return self.out(200, [{"name": d, "minimum_ttl": 3600} for d in S["domains"]])
        g = re.fullmatch(r"/domains/([^/]+)/", p)
        if g and m == "GET":
            return self.out(200, {"name": g[1], "minimum_ttl": 3600}) if g[1] in S["domains"] else self.out(404)
        g = re.fullmatch(r"/domains/([^/]+)/rrsets/", p)
        if g and m == "GET":
            return self.out(200, list(S["domains"][g[1]].values())) if g[1] in S["domains"] else self.out(404)
        if g and m in ("POST", "PATCH"):
            if g[1] not in S["domains"]: return self.out(404)
            d = S["domains"][g[1]]; b = self.body(); items = b if isinstance(b, list) else [b]
            if self.throttled():
                return self.out(429, {"detail": f"Request was throttled. Expected available in {RETRY_AFTER} seconds."},
                                {"Retry-After": RETRY_AFTER})
            if not all(allowed(t, g[1], x["subname"], x["type"]) for x in items):
                return self.out(403, {"detail": "Insufficient token permissions."})
            if m == "POST":
                if any((x["subname"], x["type"]) in d for x in items): return self.out(400, {"detail": "exists"})
                for x in items: d[(x["subname"], x["type"])] = x
                return self.out(201, b)
            for x in items:   # PATCH: records [] deletes, else upsert
                if x.get("records") == []: d.pop((x["subname"], x["type"]), None)
                else: d[(x["subname"], x["type"])] = x
            return self.out(200, [x for x in items if x.get("records")])
        g = re.fullmatch(r"/domains/([^/]+)/rrsets/([^/]*)/([^/]+)/", p)
        if g:
            d = S["domains"][g[1]]; sub = "" if g[2] == "@" else g[2]; key = (sub, g[3])
            if m == "GET": return self.out(200, d[key]) if key in d else self.out(404, {"detail": "Not found."})
            if m == "DELETE":
                if self.throttled():
                    return self.out(429, {"detail": f"Request was throttled. Expected available in {RETRY_AFTER} seconds."},
                                    {"Retry-After": RETRY_AFTER})
                if not allowed(t, g[1], sub, g[3]): return self.out(403)
                d.pop(key, None); return self.out(204)
        if p.startswith("/auth/tokens/") and not (t["perm_manage_tokens"] and not t["policies"]):
            return self.out(403, {"detail": "You do not have permission to perform this action."})
        if p == "/auth/tokens/":
            if m == "GET": return self.out(200, [pub(x) for x in S["tokens"].values()])
            if m == "POST":
                b = self.body()
                n = mk(b.get("name", ""), "NEW" + uuid.uuid4().hex[:25], **{k: v for k, v in b.items() if k != "name"})
                if n["auto_policy"]: n["policies"].append(dict(id=str(uuid.uuid4()), domain=None, subname=None, type=None, perm_write=False))
                r = pub(n); r["token"] = n["token"]; return self.out(201, r)
        g = re.fullmatch(r"/auth/tokens/([^/]+)/", p)
        if g:
            x = S["tokens"].get(g[1])
            if not x: return self.out(204 if m == "DELETE" else 404)
            if m == "GET": return self.out(200, pub(x))
            if m == "PATCH":
                b = self.body()
                if b.get("auto_policy"):
                    if any(is_default(q) and q["perm_write"] for q in x["policies"]):
                        return self.out(400, {"detail": "permissive default policy exists"})
                    if not any(is_default(q) for q in x["policies"]):
                        x["policies"].append(dict(id=str(uuid.uuid4()), domain=None, subname=None, type=None, perm_write=False))
                x.update(b); return self.out(200, pub(x))
            if m == "DELETE": del S["tokens"][g[1]]; return self.out(204)
        g = re.fullmatch(r"/auth/tokens/([^/]+)/policies/rrsets/(?:([^/]+)/)?", p)
        if g:
            x = S["tokens"][g[1]]; pols = x["policies"]
            if g[2] is None and m == "GET": return self.out(200, pols)
            if g[2] is None and m == "POST":
                b = self.body(); b.setdefault("perm_write", False)
                if not is_default(b) and not any(is_default(q) for q in pols):
                    return self.out(400, {"detail": "default policy first"})
                if any((q["domain"], q["subname"], q["type"]) == (b["domain"], b["subname"], b["type"]) for q in pols):
                    return self.out(400, {"detail": "duplicate policy"})
                b["id"] = str(uuid.uuid4()); pols.append(b); return self.out(201, b)
            q = next((q for q in pols if q["id"] == g[2]), None)
            if q is None: return self.out(404)
            if m == "PATCH": q.update(self.body()); return self.out(200, q)
            if m == "DELETE": pols.remove(q); return self.out(204)
        return self.out(404, {"detail": f"mock: no route {m} {p}"})
    def do_GET(self): self.handle_any("GET")
    def do_POST(self): self.handle_any("POST")
    def do_PATCH(self): self.handle_any("PATCH")
    def do_DELETE(self): self.handle_any("DELETE")
    def do_PUT(self): self.handle_any("PUT")

ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()

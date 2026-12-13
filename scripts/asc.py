#!/usr/bin/env python3
"""Minimal App Store Connect API client for releases.

Reads ~/.appstoreconnect/config (ASC_KEY_ID, ASC_ISSUER_ID) and the key from
~/.appstoreconnect/private_keys/AuthKey_<KEY_ID>.p8. Never prints the key or the token.

Usage: scripts/asc.py GET /v1/apps 'filter[bundleId]=com.lacavatech.softphone'
       scripts/asc.py PATCH /v1/builds/ID < body.json
"""
import base64, json, os, sys, time, urllib.error, urllib.parse, urllib.request
from pathlib import Path
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.asymmetric.utils import decode_dss_signature

BASE = "https://api.appstoreconnect.apple.com"
_home = Path.home() / ".appstoreconnect"


def _config():
    conf = dict(line.split("=", 1) for line in (_home / "config").read_text().split() if "=" in line)
    return conf["ASC_KEY_ID"], conf["ASC_ISSUER_ID"]


def _b64(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def token() -> str:
    key_id, issuer = _config()
    key = serialization.load_pem_private_key((_home / "private_keys" / f"AuthKey_{key_id}.p8").read_bytes(), None)
    now = int(time.time())
    head = _b64(json.dumps({"alg": "ES256", "kid": key_id, "typ": "JWT"}).encode())
    body = _b64(json.dumps({"iss": issuer, "iat": now, "exp": now + 1200, "aud": "appstoreconnect-v1"}).encode())
    r, s = decode_dss_signature(key.sign(f"{head}.{body}".encode(), ec.ECDSA(hashes.SHA256())))
    return f"{head}.{body}.{_b64(r.to_bytes(32, 'big') + s.to_bytes(32, 'big'))}"


def call(method: str, path: str, body=None, query: str = ""):
    url = BASE + path + (("?" + query) if query else "")
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(url, data=data, method=method, headers={
        "Authorization": f"Bearer {token()}", "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req) as resp:
            raw = resp.read()
            return resp.status, (json.loads(raw) if raw else None)
    except urllib.error.HTTPError as e:
        raw = e.read()
        return e.code, (json.loads(raw) if raw else None)


if __name__ == "__main__":
    method, path = sys.argv[1], sys.argv[2]
    query = "&".join(sys.argv[3:])
    body = json.load(sys.stdin) if method in ("POST", "PATCH") else None
    status, result = call(method, path, body, query)
    print(json.dumps({"status": status, "body": result}, indent=1))
    sys.exit(0 if status < 400 else 1)

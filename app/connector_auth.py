"""The connector's own credential (docs/connector-api.md). A separate service on this machine calls /api/connector/*
for the owner's assistant; it never sees the app's token and the app's token never works here.

`TALLY_CONNECTOR_TOKEN` (at least 32 characters, different from `TALLY_TOKEN`) is accepted only:
  - on /api/connector/* (anywhere else it is refused outright, even on a server with no app token),
  - from a loopback address, with a loopback Host header,
  - without any Tailscale identity header or proxy forwarding header: Tailscale Serve proxies the tailnet to this
    same loopback port and adds those, so a request that came through it can't use the credential.
Without the variable (or with an unusable value) every /api/connector/* path is 404, whatever the request carries."""
from __future__ import annotations
import hmac
import ipaddress
import os
from typing import Optional
from fastapi import Request
from fastapi.responses import JSONResponse

PREFIX = "/api/connector"
MIN_LENGTH = 32
_FORWARDING = {"forwarded", "x-forwarded-for", "x-forwarded-host", "x-forwarded-proto", "x-forwarded-port",
               "x-real-ip", "via"}
_LOOPBACK_HOSTS = {"127.0.0.1", "localhost", "::1"}


def token() -> Optional[str]:
    """The connector's credential, or None when it's unset or unusable (too short, or the app's own token)."""
    t = os.environ.get("TALLY_CONNECTOR_TOKEN", "").strip()
    main = os.environ.get("TALLY_TOKEN", "").strip()
    if len(t) < MIN_LENGTH or (main and hmac.compare_digest(t.encode(), main.encode())):
        return None
    return t


def is_connector(request: Request) -> bool:
    path = request.scope.get("path", "")
    return path == PREFIX or path.startswith(PREFIX + "/")


def _bearer(request: Request) -> Optional[bytes]:
    """The credential of an `Authorization: Bearer ...` header, the scheme matched in any case (RFC 9110), so
    `bearer <connector token>` is refused outside the connector like `Bearer` is."""
    scheme, _, rest = request.headers.get("authorization", "").strip().partition(" ")
    return rest.strip().encode() if scheme.lower() == "bearer" and rest.strip() else None


def _loopback_addr(request: Request) -> bool:
    host = request.client.host if request.client else ""
    try:
        addr = ipaddress.ip_address(host)
        return (getattr(addr, "ipv4_mapped", None) or addr).is_loopback
    except ValueError:
        return False


def _loopback_host(request: Request) -> bool:
    host = request.headers.get("host", "").strip().lower()
    if host.startswith("["):  # [::1]:8000
        name = host[1:host.find("]")] if "]" in host else ""
    else:
        name = host.rsplit(":", 1)[0] if host.count(":") == 1 else host
    return name in _LOOPBACK_HOSTS


def _proxied(request: Request) -> bool:
    return any(k.startswith("tailscale-") or k in _FORWARDING for k in request.headers.keys())


def _no(status: int, msg: str) -> JSONResponse:
    return JSONResponse({"detail": {"errors": [msg]}}, status_code=status, headers={"Cache-Control": "no-store"})


def refuse(request: Request) -> Optional[JSONResponse]:
    """For /api/connector/* only: None when the request may go on, else the refusal."""
    t = token()
    if t is None:
        return JSONResponse({"detail": "Not Found"}, status_code=404)
    if not _loopback_addr(request) or not _loopback_host(request) or _proxied(request):
        return _no(403, "The connector is reachable only on this machine.")
    got = _bearer(request)
    if got is None or not hmac.compare_digest(got, t.encode()):
        return _no(401, "bad or missing connector token")
    return None


def foreign(request: Request) -> Optional[JSONResponse]:
    """For every other path: the connector's credential is refused here, even where no app token is set."""
    t = token()
    got = _bearer(request)
    if t is not None and got is not None and hmac.compare_digest(got, t.encode()):
        return _no(403, "That credential works only for the connector.")
    return None

"""Login for the API, the same two layers as Hearth. (1) A bearer token (`TALLY_TOKEN`, from the unit's environment
file). (2) When `TALLY_OWNER` is set, the `Tailscale-User-Login` header that Tailscale Serve adds must match it, so
the token alone isn't enough from someone else's device; Serve strips any copy a client sends. With no token
configured (tests, a local copy) the API stays open.

A request that passed the token check is marked `request.state.app_login = True`; nothing else sets it (not Plaid's
webhook, not a server without a token), so per-request bookkeeping for the app (app_seen) can rely on it."""
from __future__ import annotations
import hmac
import os
from fastapi import Request
from fastapi.responses import JSONResponse


def refuse(request: Request) -> JSONResponse | None:
    token = os.environ.get("TALLY_TOKEN", "").strip()
    if request.method == "POST" and request.url.path.startswith("/api/bank/webhook/"):
        return None  # Plaid's webhook: checked by its own secret path and Plaid's signature (api_bank.webhook)
    if not token:
        return None
    got = request.headers.get("authorization", "")
    if not got.startswith("Bearer ") or not hmac.compare_digest(got[7:].strip().encode(), token.encode()):
        return JSONResponse({"detail": "bad or missing token"}, status_code=401)
    owner = os.environ.get("TALLY_OWNER", "").strip()
    if owner and request.headers.get("tailscale-user-login", "") != owner:
        return JSONResponse({"detail": "not the owner's tailnet login"}, status_code=403)
    request.state.app_login = True
    return None


def app_login(request: Request) -> bool:
    """Whether this request was let in by the app's own token (see the module docstring)."""
    return getattr(request.state, "app_login", False) is True

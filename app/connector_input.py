"""Input rules shared by every /api/connector/* route (docs/connector-api.md, "Conventions"): small JSON bodies, no
unknown fields, one-line visible text, and the hourly request limit."""
from __future__ import annotations
import json
import unicodedata
from typing import Annotated, Any, Optional
from fastapi import Depends, HTTPException, Request

from . import connector_log as log
from .api import Con
from .inputs import bad
from .untrusted_text import BLANKS, REFUSED, ZWJ, emoji_selector, selector  # noqa: F401 (re-exported)

MAX_BODY = 8 * 1024
async def _json(request: Request) -> dict:
    """A small JSON object, read with a hard cap (bodies carry text, so it's never in a URL or an access log)."""
    if request.headers.get("content-type", "").split(";")[0].strip().lower() != "application/json":
        raise HTTPException(415, {"errors": ["Send the request as JSON (Content-Type: application/json)."]})
    size = request.headers.get("content-length")
    if size is not None and (not size.isdigit() or int(size) > MAX_BODY):
        raise HTTPException(413, {"errors": ["The request is too large."]})
    buf = bytearray()
    async for chunk in request.stream():
        buf += chunk
        if len(buf) > MAX_BODY:
            raise HTTPException(413, {"errors": ["The request is too large."]})
    try:
        b = json.loads(buf or b"{}")
    except ValueError:
        bad("The request wasn't valid JSON.")
    if not isinstance(b, dict):
        bad("The request should be a JSON object.")
    return b


Body = Annotated[dict, Depends(_json)]


def only(b: dict, allowed: set[str]) -> None:
    extra = sorted(set(b) - allowed)
    if extra:
        bad(f"Unknown field: {extra[0][:40]}.")


def _emoji_joiner(v: str, i: int) -> bool:
    """A zero-width joiner inside an emoji sequence (between a symbol, a skin tone or a variation selector and
    another symbol) is the one invisible character allowed back."""
    return (0 < i < len(v) - 1 and unicodedata.category(v[i - 1]) in ("So", "Sk", "Mn")
            and unicodedata.category(v[i + 1]) == "So")


def _hidden(v: str, i: int) -> bool:
    ch = v[i]
    if unicodedata.category(ch) in REFUSED:
        return not (ch == ZWJ and _emoji_joiner(v, i))
    return ch in BLANKS or (selector(ch) and not emoji_selector(v, i))


def visible(v: str) -> bool:
    return not any(_hidden(v, i) for i in range(len(v)))


def text(v: Any, what: str, limit: int, required: bool = False) -> Optional[str]:
    """One line of visible text: NFC-normalized, whitespace runs (newlines and tabs included) collapsed to one
    space, then refused when any character is in REFUSED (but an emoji's joiner), is a blank (BLANKS) or is a
    variation selector that doesn't follow a symbol."""
    if v is None and not required:
        return None
    if not isinstance(v, str):
        bad(f"{what} must be text.")
    v = " ".join(unicodedata.normalize("NFC", v).split())
    if not visible(v):
        bad(f"{what} has characters that can't go in a name.")
    if len(v) > limit:
        bad(f"{what} is too long (at most {limit} characters).")
    if required and not v:
        bad(f"{what} is empty.")
    return v or None


def metered(con: Con) -> None:
    """Router dependency: every connector request counts toward REQUESTS_PER_HOUR (stored in the ledger, so a
    restart doesn't reset it). Runs only after connector_auth let the request in."""
    wait = log.hit(con)
    if wait:
        raise HTTPException(429, {"errors": [f"That's the limit of {log.REQUESTS_PER_HOUR} connector requests an "
                                             "hour. Try again later."]}, headers={"Retry-After": str(wait)})

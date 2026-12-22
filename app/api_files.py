"""JSON API — receipt images. Files live in data/receipts/ (mirrored by scripts/backup-x1.sh);
the transaction row stores only the file name. The client downsizes photos before upload.
Recently Deleted retains receipt files until the entry expires or is forgotten. sweep() removes unused files."""
from __future__ import annotations
import os
import re
import time
import uuid
from pathlib import Path
from typing import Optional
from fastapi import APIRouter, File, HTTPException, Request, UploadFile
from fastapi.responses import FileResponse, JSONResponse, Response
from .api import Con
from .entries import check_revision, wire_row

router = APIRouter(prefix="/api")
RECEIPTS = Path(os.environ.get("TALLY_RECEIPTS", "data/receipts"))
EXT = {"image/jpeg": "jpg", "image/png": "png", "image/webp": "webp", "image/heic": "heic", "application/pdf": "pdf"}
SAFE = re.compile(r"^[\w-]+\.[a-z0-9]{2,5}$")
MAX_BYTES = 12 * 1024 * 1024
GRACE = 24 * 3600
_swept = 0.0
HEIF_BRANDS = {b"heic", b"heix", b"heim", b"heis", b"hevc", b"hevx", b"hevm", b"hevs", b"mif1", b"msf1"}


UPLOADS = re.compile(r"^/api/(transactions/\d+/receipt|accounts/\d+/art)$")
FORM_SLACK = 64 * 1024  # the multipart wrapping around the file


def oversize(request: Request) -> Optional[JSONResponse]:
    """A 413 for an upload whose Content-Length is already past the cap, before Starlette spools the whole body to
    disk to parse the form. The route still checks the file itself (and a body sent without a length)."""
    if request.method not in ("POST", "PUT") or not UPLOADS.match(request.url.path):
        return None
    try:
        size = int(request.headers.get("content-length", ""))
    except ValueError:
        return None
    if size <= MAX_BYTES + FORM_SLACK:
        return None
    return JSONResponse({"detail": {"errors": ["That file is over 12 MB."]}}, status_code=413,
                        headers={"Connection": "close"})


def sniff(data: bytes) -> Optional[str]:
    """The file's real type from its first bytes, or None for anything that isn't one of the allowed types."""
    if data.startswith(b"\xff\xd8\xff"):
        return "image/jpeg"
    if data.startswith(b"\x89PNG\r\n\x1a\n"):
        return "image/png"
    if data[:4] == b"RIFF" and data[8:12] == b"WEBP":
        return "image/webp"
    if data[4:8] == b"ftyp" and data[8:12] in HEIF_BRANDS:  # ISO media box; the major brand says HEIF, not video
        return "image/heic"
    if data.startswith(b"%PDF-"):
        return "application/pdf"
    return None


def remove_receipt(name: str) -> None:
    if name and SAFE.match(name):
        try:
            (RECEIPTS / name).unlink()
        except FileNotFoundError:
            pass


def has_receipt(name: Optional[str]) -> bool:
    return bool(name and SAFE.match(name) and (RECEIPTS / name).is_file())


def orphaned(names: list[str]) -> None:
    """Mark files whose entry was just deleted: the sweep's grace period counts from now, not from the upload."""
    for name in names:
        if has_receipt(name):
            os.utime(RECEIPTS / name)


def sweep(con, grace: int = GRACE, every: int = 3600) -> int:
    """Delete receipt files no entry points at, once they've sat unused for `grace` seconds. Runs during maintenance,
    at most once per `every` seconds per process."""
    global _swept
    now = time.time()
    if now - _swept < every or not RECEIPTS.is_dir():
        return 0
    _swept = now
    used = {r[0] for r in con.execute("SELECT receipt FROM transactions WHERE receipt IS NOT NULL")}
    used |= {r[0] for r in con.execute("SELECT value FROM settings WHERE key LIKE 'card_art:%'") if r[0]}  # card pictures
    # Entries in Recently deleted keep their file until they're purged, so restoring one brings its receipt back.
    used |= {r[0] for r in con.execute("SELECT json_extract(row, '$.receipt') FROM deleted") if r[0]}
    n = 0
    for p in RECEIPTS.iterdir():
        if SAFE.match(p.name) and p.name not in used and p.stat().st_mtime < now - grace:
            p.unlink(missing_ok=True)
            n += 1
    return n


@router.get("/receipts")
def gallery(con: Con, response: Response):
    """Include older entries outside the phone's cache without sending amounts, notes or image data."""
    response.headers["Cache-Control"] = "private, no-store"
    return [dict(row) for row in con.execute(
        "SELECT id, date, what, receipt FROM transactions WHERE receipt IS NOT NULL ORDER BY date DESC, id DESC"
    ) if row["receipt"] and SAFE.fullmatch(row["receipt"])]


def _locked_entry(con, txn_id: int, expected_revision: Optional[str]):
    # Serialize with delete and check the snapshot the user confirmed, including the old attachment.
    con.execute("BEGIN IMMEDIATE")
    row = con.execute("SELECT * FROM transactions WHERE id=?", (txn_id,)).fetchone()
    if expected_revision is not None:
        if not row:
            raise HTTPException(404, {"errors": ["This transaction no longer exists."]})
        check_revision({"expected_revision": expected_revision}, wire_row(row))
    return row


@router.post("/transactions/{txn_id}/receipt")
def upload_receipt(txn_id: int, con: Con, file: UploadFile = File(...), expected_revision: Optional[str] = None):
    ext = EXT.get(file.content_type or "")
    if not ext:
        raise HTTPException(422, {"errors": ["Use a JPEG, PNG, WebP, HEIC or PDF."]})
    data = file.file.read(MAX_BYTES + 1)  # no more than the cap into memory
    row = _locked_entry(con, txn_id, expected_revision)
    if not row:
        raise HTTPException(404)
    if len(data) > MAX_BYTES:
        raise HTTPException(413, {"errors": ["That file is over 12 MB."]})
    if sniff(data) != file.content_type:
        raise HTTPException(422, {"errors": ["That file isn't the image or PDF it says it is."]})
    RECEIPTS.mkdir(parents=True, exist_ok=True)
    name = f"{txn_id}-{uuid.uuid4().hex}.{ext}"
    try:
        (RECEIPTS / name).write_bytes(data)
        con.execute("UPDATE transactions SET receipt=? WHERE id=?", (name, txn_id))
        con.commit()
    except Exception:
        con.rollback()
        remove_receipt(name)
        raise
    if row["receipt"]:  # only once the row points at the new file
        remove_receipt(row["receipt"])
    return {"receipt": name}


@router.delete("/transactions/{txn_id}/receipt", status_code=204)
def delete_receipt(txn_id: int, con: Con, expected_revision: Optional[str] = None):
    row = _locked_entry(con, txn_id, expected_revision)
    if row and row["receipt"]:
        con.execute("UPDATE transactions SET receipt=NULL WHERE id=?", (txn_id,))
        con.commit()
        remove_receipt(row["receipt"])
    return Response(status_code=204)


@router.get("/receipts/{name}")
def get_receipt(name: str):
    if not has_receipt(name):
        raise HTTPException(404)
    # The type comes from the file's extension, which the upload picked from its declared type once the bytes
    # matched it; nosniff keeps a
    # browser from reading a file labelled as an image as anything else.
    return FileResponse(RECEIPTS / name, headers={"Cache-Control": "private, max-age=31536000, immutable",
                                                  "X-Content-Type-Options": "nosniff"})


# ---------- card art: a picture of the real card, for an account's card on Accounts ----------
ART = ("image/jpeg", "image/png", "image/webp", "image/heic")


def _art_name(con, aid: int) -> Optional[str]:
    row = con.execute("SELECT value FROM settings WHERE key=?", (f"card_art:{aid}",)).fetchone()
    name = row[0] if row else None
    return name if name and SAFE.match(name) and (RECEIPTS / name).is_file() else None


@router.put("/accounts/{aid}/art")
def upload_art(aid: int, con: Con, file: UploadFile = File(...)):
    """A photo or image of the account's card, shown as its card on Accounts. Kept with the receipts."""
    from .db import set_setting
    if not con.execute("SELECT 1 FROM accounts WHERE id=?", (aid,)).fetchone():
        raise HTTPException(404)
    if file.content_type not in ART:
        raise HTTPException(422, {"errors": ["Use a JPEG, PNG, WebP or HEIC image."]})
    data = file.file.read(MAX_BYTES + 1)
    if len(data) > MAX_BYTES:
        raise HTTPException(413, {"errors": ["That image is over 12 MB."]})
    if sniff(data) != file.content_type:
        raise HTTPException(422, {"errors": ["That file isn't the image it says it is."]})
    old = _art_name(con, aid)
    RECEIPTS.mkdir(parents=True, exist_ok=True)
    name = f"card-{uuid.uuid4().hex[:12]}.{EXT[file.content_type]}"
    (RECEIPTS / name).write_bytes(data)
    set_setting(con, f"card_art:{aid}", name)
    con.commit()
    if old:
        remove_receipt(old)
    return {"art": name}


@router.delete("/accounts/{aid}/art", status_code=204)
def delete_art(aid: int, con: Con):
    from .db import set_setting
    if old := _art_name(con, aid):
        remove_receipt(old)
    set_setting(con, f"card_art:{aid}", "")
    con.commit()
    return Response(status_code=204)

"""Ask, the in-app assistant (/api/assistant/*). A question is a job the app polls (assistant.py); answers and the
change cards they carry are kept per conversation (assistant_store.py). Applying a card goes through the same code
as the app's own edits and returns `before` for Undo.

A server without the CLI or its sign-in answers /status with `ready: false` and refuses /chat with 501; nothing else
in Tally depends on Ask."""
from __future__ import annotations
from fastapi import APIRouter, Header, HTTPException
from fastapi.responses import StreamingResponse
from . import assistant, assistant_cite as cite, assistant_store as store, db
from .api import Body, Con
from .inputs import bad, text, whole

router = APIRouter(prefix="/api/assistant")
MAX_MESSAGE = 4000


def _finish(job: assistant.Job, final: str) -> None:
    """Stores a finished job's answer and its cards (the job thread calls this, on its own connection)."""
    con = db.connect()
    try:
        with job.lock:
            words = job.text()
            error = job.error or ("Stopped." if final == "stopped" and not words else None)
            work, proposals, session = job.work.record(), list(job.proposals), job.session
        mid = store.add(con, job.conversation_id, "assistant", words, error, work)
        store.propose(con, job.conversation_id, mid, proposals)
        if session:
            con.execute("UPDATE assistant_conversations SET session=? WHERE id=?", (session, job.conversation_id))
        con.commit()
        with job.lock:
            job.message_id = mid
    finally:
        con.close()


assistant.finish = _finish


@router.get("/status")
def status():
    """{"ready", "reason"}: whether Ask can run here, and why not in words the app shows."""
    why = assistant.unready()
    return {"ready": why is None, "reason": why, "busy": assistant.busy() is not None}


@router.post("/chat")
def chat(b: Body, con: Con):
    """Body: {"conversation_id"?: str, "message": str, "cited"?: [entry id, ...]}. Starts the answer and returns
    {"job", "conversation_id", "message"}; poll GET /jobs/{id} for the text so far. 409 while another answer is
    still being written. `cited`: the entries the question is about (at most 20, each still in the ledger); the
    question is stored with them and the model reads them itself (assistant_cite.py)."""
    message = text(b.get("message"), "Message", MAX_MESSAGE)
    if not message:
        bad("Type a question.")
    cited = cite.snapshot(con, cite.parse(b.get("cited")))
    if why := assistant.unready():
        raise HTTPException(501, {"errors": [why]})
    if assistant.busy():
        raise HTTPException(409, {"errors": ["Ask is still answering. Wait for it, or stop it."]})
    cid = b.get("conversation_id")
    if cid is not None and not isinstance(cid, str):
        bad("conversation_id must be text.")
    session, earlier = None, ""
    if cid:
        conv = store.find(con, cid)
        session, earlier = conv["session"], store.transcript(con, cid)
    else:
        title = " ".join(message.split())
        cid = store.create(con, title if len(title) <= 60 else title[:57].rstrip() + "…")
    mid = store.add(con, cid, "user", message, cited=cited)
    prompt = cite.preamble([e["id"] for e in cited]) + message
    fallback = f"Earlier in this conversation:\n\n{earlier}\n\nNow: {prompt}" if earlier else prompt
    job = assistant.start(cid, prompt, session, fallback, commit=con.commit)
    if job is None:  # another one started in between
        con.rollback()
        raise HTTPException(409, {"errors": ["Ask is still answering. Wait for it, or stop it."]})
    return {"job": job.view(), "conversation_id": cid,
            "message": {"id": mid, "role": "user", "text": message, "error": None, "proposals": [], "work": None,
                        "cited": cited, "created_at": store.now()}}


@router.get("/jobs/{job_id}")
def job(job_id: str, after: str = "0"):
    """The answer so far: {"status": running | done | error | stopped, "text", "tool", "proposals", "error",
    "message_id", "events", "seq", "elapsed_ms"}. `events` is the work log (assistant_events.py); with `?after=<seq>`
    only the events that changed since that seq, so a poll every quarter second stays small. Polling keeps it
    going; one nobody polls for 30 s is stopped."""
    since = whole(after, "after")
    j = assistant.get(job_id)
    if j is None:
        raise HTTPException(404, {"errors": ["That answer is gone."]})
    return j.view(max(0, since))


@router.get("/jobs/{job_id}/stream")
def stream(job_id: str, last_event_id: int = Header(0, ge=0)):
    """Replay SSE events after Last-Event-ID, then stream live until the stored answer or an error."""
    job = assistant.get(job_id)
    if job is None:
        raise HTTPException(404, {"errors": ["That answer is gone."]})
    return StreamingResponse(job.stream(last_event_id), media_type="text/event-stream",
                             headers={"Cache-Control": "no-cache", "X-Accel-Buffering": "no"})


@router.post("/jobs/{job_id}/stop")
def stop(job_id: str):
    j = assistant.get(job_id)
    if j is None:
        raise HTTPException(404, {"errors": ["That answer is gone."]})
    assistant.cancel(j)
    return {"ok": True}


@router.get("/conversations")
def conversations(con: Con):
    return store.listing(con)


@router.get("/conversations/{cid}")
def conversation(cid: str, con: Con):
    """Its messages with their cards, and `job`: the answer being written for it right now, if any."""
    out = store.conversation(con, cid)
    j = assistant.busy()
    return {**out, "job": j.view() if j is not None and j.conversation_id == cid else None}


@router.delete("/conversations/{cid}")
def delete(cid: str, con: Con):
    """Deleted at once (no confirm); POST /conversations/{id}/restore within a day is its Undo."""
    store.remove(con, cid)
    return {"ok": True}


@router.post("/conversations/{cid}/restore")
def restore(cid: str, con: Con):
    store.remove(con, cid, back=True)
    return {"ok": True}


def _ids(b: dict) -> tuple[str, str]:
    cid, pid = b.get("conversation_id"), b.get("proposal_id")
    if not isinstance(cid, str) or not isinstance(pid, str) or not cid or not pid:
        bad("Which suggestion?")
    return cid, pid


@router.post("/apply")
def apply(b: Body, con: Con):
    """Body: {"conversation_id", "proposal_id"}. Makes the change, checked again against the ledger as it is now.
    Returns {"count", "before", "proposal"}; POST /undo with the same body puts it back."""
    return store.apply(con, *_ids(b))


@router.post("/undo")
def undo(b: Body, con: Con):
    return store.undo(con, *_ids(b))

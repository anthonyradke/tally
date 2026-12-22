"""FastAPI app: the JSON API (api*.py) and CSV exports. The iPhone app in ios/ is the only client.
The web apps were retired: Jinja + HTMX on 2026-09-18, the React PWA on 2026-09-24 (see git history).
Run: uvicorn app.main:app --host 127.0.0.1 --port 8000"""
from __future__ import annotations
import asyncio, contextlib, csv, decimal, io, logging, sqlite3
from datetime import date
from fastapi import Depends, FastAPI, Request
from fastapi.responses import JSONResponse, StreamingResponse
from . import app_seen, assistant, auth, connector_auth, db, recurring, service, tally_events
from .api import Con, router as api_router
from .api_ops import router as ops_router
from .api_admin import router as admin_router
from .api_assistant import router as assistant_router
from .api_connector import router as connector_router
from .api_connector_fix import router as connector_fix
from .api_connector_updates import router as connector_updates
from .api_bank import _on, inbox, hook as bank_hook, router as bank_router, sync_loop
from .api_logos import cards as cards_router, router as logos_router
from .api_names import cleanup, router as names_router
from .api_planning import router as planning_router
from .api_wallet import router as wallet_router
from .api_goals import router as goals_router
from .api_insights import router as insights_router
from .api_rules import router as rules_router
from .api_setup import router as setup_router
from .api_deleted import purge, router as deleted_router
from .api_files import oversize, sweep, router as files_router
from .api_recurring import router as recurring_router
from .engine import month_of


def _maintain():
    with contextlib.closing(db.connect()) as con:
        recurring.generate(con, date.today())
        purge(con)
        sweep(con)


async def _maintenance(wake: asyncio.Event):
    """Run on startup and hourly. Coalesce bursts of writes into one pass per minute."""
    while True:
        wake.clear()
        try:
            await asyncio.to_thread(_maintain)
        except Exception:
            logging.getLogger(__name__).exception("ledger maintenance failed")
        await asyncio.sleep(60)
        with contextlib.suppress(TimeoutError):
            await asyncio.wait_for(wake.wait(), 3540)


@contextlib.asynccontextmanager
async def _lifespan(app):
    app.state.maintenance = asyncio.Event()
    maintenance = asyncio.create_task(_maintenance(app.state.maintenance))
    task = asyncio.create_task(sync_loop())  # returns at once on a server without Plaid keys
    events = asyncio.create_task(tally_events.loop())  # the alert feed's events file, every 30 minutes
    try:
        yield
    finally:
        app.state.maintenance = None
        maintenance.cancel()
        task.cancel()
        events.cancel()
        await asyncio.gather(task, events, maintenance, return_exceptions=True)
        await asyncio.to_thread(assistant.shutdown)


class _NoQuery(logging.Filter):
    """Uvicorn's access log keeps method, path and status but not the query string: Activity's search text (`?q=`)
    and the merchant names in `/api/logo?...` don't belong in journald."""

    def filter(self, record: logging.LogRecord) -> bool:
        a = record.args
        if isinstance(a, tuple) and len(a) >= 3 and isinstance(a[2], str):
            path = a[2].split("?", 1)[0]
            if path.startswith("/api/bank/webhook/"):
                path = "/api/bank/webhook/[redacted]"
            if path.startswith("/api/logo/") and path not in ("/api/logo/color", "/api/logo/show"):
                path = "/api/logo/[redacted]"
            record.args = (*a[:2], path, *a[3:])
        return True


logging.getLogger("uvicorn.access").addFilter(_NoQuery())


app = FastAPI(title="Tally", docs_url=None, redoc_url=None, openapi_url=None, lifespan=_lifespan)


@app.middleware("http")
async def _login(request: Request, call_next):
    if connector_auth.is_connector(request):  # its own credential and nothing else (connector_auth)
        return connector_auth.refuse(request) or await call_next(request)
    refused = connector_auth.foreign(request) or auth.refuse(request) or oversize(request)
    if refused:
        return refused
    got = app_seen.headers(request) if auth.app_login(request) else None
    if got is not None:  # which phone build asked, for build reminders; only after the app's own token passed
        await asyncio.to_thread(app_seen.note, *got)  # file I/O off the event loop
    response = await call_next(request)
    wake = getattr(request.app.state, "maintenance", None)
    if wake and request.method in {"POST", "PUT", "PATCH", "DELETE"} and response.status_code < 400:
        wake.set()
    return response


for r in (api_router, ops_router, admin_router, recurring_router, files_router, deleted_router, bank_router,
          setup_router, logos_router, bank_hook, cards_router, names_router, rules_router, assistant_router,
          planning_router, wallet_router, goals_router, insights_router, connector_router, connector_fix, connector_updates):
    app.include_router(r)


# Same app credentials and bank availability checks as the original routes.
app.get("/api/checkin", dependencies=[Depends(_on)])(inbox)
app.get("/api/cleanup")(cleanup)


@app.exception_handler(OverflowError)
@app.exception_handler(decimal.InvalidOperation)
async def _too_big(request: Request, exc: Exception):
    """A number past what SQLite or Decimal holds (an id of 2^63, a 30-digit amount) is a bad request, not a 500."""
    return JSONResponse({"detail": {"errors": ["That number is too large."]}}, status_code=422)


@app.exception_handler(sqlite3.OperationalError)
async def _too_many(request: Request, exc: sqlite3.OperationalError):
    if "too many SQL variables" in str(exc):
        return JSONResponse({"detail": {"errors": ["Too many entries at once."]}}, status_code=422)
    if "database is locked" in str(exc):  # another write held it past the timeout: worth trying again shortly
        return JSONResponse({"detail": {"errors": ["Tally is busy saving something else. Try again in a moment."]}},
                            status_code=503, headers={"Retry-After": "2"})
    raise exc


# ---------- export ----------
def _cell(v):
    """Text a spreadsheet would run as a formula (=, +, -, @, tab, CR at the start) gets a leading apostrophe."""
    return "'" + v if isinstance(v, str) and v[:1] in ("=", "+", "-", "@", "\t", "\r") else v


def _csv(rows, name):
    buf = io.StringIO()
    buf.write("\ufeff")  # a BOM, so Excel reads the file as UTF-8 (accented names came out garbled)
    csv.writer(buf).writerows([[_cell(v) for v in row] for row in rows])
    return StreamingResponse(iter([buf.getvalue()]), media_type="text/csv; charset=utf-8",
                             headers={"Content-Disposition": f"attachment; filename={name}"})


@app.get("/export/log.csv")
def export_log(con: Con):
    st = service.load(con)
    rows = [["Date", "What it was", "Category", "From account", "To account", "Amount", "Month", "Type", "Status"]]
    for t in sorted(st.txns, key=lambda t: (t.date, t.id)):
        c = st.cat[t.category_id]
        rows.append([t.date, t.what, c.name, st.acct[t.from_id].name if t.from_id else "",
                     st.acct[t.to_id].name if t.to_id else "", t.amount / 100, month_of(t.date), c.type,
                     "Scheduled" if t.date > st.today else "Posted"])
    return _csv(rows, "log.csv")


@app.get("/export/months.csv")
def export_months(con: Con):
    st = service.load(con)
    head = ["Month", "Money in"] + [c.name for c in st.categories if c.type == "Spending"] + \
           ["TOTAL SPENT", "Loan payments", "Saving", "LEFT OVER"] + [a.name for a in st.accounts] + \
           ["TOTAL CASH", "TOTAL INVESTED", "NET WORTH"]
    rows = [head]
    for r in st.rows:
        rows.append([r.month, r.money_in / 100] +
                    [r.by_category.get(c.id, 0) / 100 for c in st.categories if c.type == "Spending"] +
                    [r.spent / 100, r.loan / 100, r.saving / 100, (r.money_in - r.spent) / 100] +
                    [r.balances[a.id] / 100 for a in st.accounts] +
                    [r.cash / 100, r.invested / 100, r.net_worth / 100])
    return _csv(rows, "months.csv")


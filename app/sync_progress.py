"""Count completed connections for the duration of a manual bank refresh."""
from contextlib import contextmanager
from contextvars import ContextVar
from threading import Lock
from uuid import UUID

_request: ContextVar[UUID | None] = ContextVar("sync_request", default=None)
_active: dict[UUID, tuple[int, int]] = {}
_lock = Lock()


@contextmanager
def track(key: UUID | None):
    token = _request.set(key)
    try:
        yield
    finally:
        _request.reset(token)
        if key is not None:
            with _lock:
                _active.pop(key, None)


def report(done: int, total: int):
    if (key := _request.get()) is not None:
        with _lock:
            _active[key] = (done, total)


def snapshot(key: UUID) -> dict:
    with _lock:
        done, total = _active.get(key, (0, 0))
    return {"done": done, "total": total}

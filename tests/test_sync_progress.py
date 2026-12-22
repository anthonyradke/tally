from uuid import uuid4

import pytest

from app import sync_progress


def test_progress_lifetime_and_separation():
    first, second = uuid4(), uuid4()
    empty = {"done": 0, "total": 0}
    with pytest.raises(RuntimeError), sync_progress.track(first):
        sync_progress.report(1, 2)
        with sync_progress.track(second):
            sync_progress.report(2, 3)
            assert sync_progress.snapshot(first) == {"done": 1, "total": 2}
            assert sync_progress.snapshot(second) == {"done": 2, "total": 3}
        assert sync_progress.snapshot(second) == empty
        raise RuntimeError
    assert sync_progress.snapshot(first) == empty

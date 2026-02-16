"""Thread-safe in-memory materialized view of the mbta-commutes compacted
topic. The hydrator thread writes (upsert/delete as messages arrive); the
alert-matcher thread reads a snapshot per alert. A plain dict behind a lock is
plenty here - commute counts are small (one per rider per saved commute) and
writes are infrequent.
"""

from __future__ import annotations

import threading

from .models import Commute


class CommuteCache:
    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._by_id: dict[str, Commute] = {}

    def upsert(self, commute: Commute) -> None:
        with self._lock:
            self._by_id[commute.id] = commute

    def delete(self, commute_id: str) -> None:
        with self._lock:
            self._by_id.pop(commute_id, None)

    def snapshot(self) -> list[Commute]:
        """A point-in-time copy, so the matcher can iterate without holding the
        lock or racing a concurrent hydrator write."""
        with self._lock:
            return list(self._by_id.values())

    def __len__(self) -> int:
        with self._lock:
            return len(self._by_id)

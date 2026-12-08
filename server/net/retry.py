"""Single retry primitive for transient network, browser, and transport failures.

The default policy retries any failed operation unless the error is explicitly permanent
(dead DNS, size limit, or a non-transient HTTP 4xx status).
"""

from __future__ import annotations

import time
from collections.abc import Callable

from net.errors import DnsError, HttpStatusError, SizeLimitError

DEFAULT_PAUSES = (1.0, 3.0)
RETRYABLE_STATUSES = frozenset({408, 429, 500, 502, 503, 504})


def is_retryable(error: Exception) -> bool:
    if isinstance(error, (DnsError, SizeLimitError)):
        return False
    if isinstance(error, HttpStatusError):
        return error.status in RETRYABLE_STATUSES
    return True


def retrying[T](
    operation: Callable[[], T],
    *,
    attempts: int = len(DEFAULT_PAUSES) + 1,
    pauses: tuple[float, ...] = DEFAULT_PAUSES,
    exceptions: tuple[type[Exception], ...] = (OSError,),
    should_retry: Callable[[Exception], bool] = is_retryable,
) -> T:
    total = max(attempts, 1)
    for attempt in range(total):
        try:
            return operation()
        except exceptions as error:
            if attempt + 1 >= total or not should_retry(error):
                raise
            pause = pauses[min(attempt, len(pauses) - 1)] if pauses else 0.0
            if pause > 0:
                time.sleep(pause)
    raise RuntimeError("retry loop exhausted without returning or raising")

# Cache Module Specification

Implement cache.py exposing exactly these functions:

  get(key: str, default=None) -> Any
      Return cached value for key, or default if missing.

  set(key: str, value: Any, ttl_seconds: int = 300) -> None
      Store value under key. Entry expires after ttl_seconds.

  delete(key: str) -> None
      Remove key from cache. Missing keys are silently ignored.

  clear() -> None
      Remove all entries.

Entries must expire based on wall-clock time using time.monotonic().
Expired entries must be evicted lazily on read, not eagerly.

"""cache.py — a tiny LRU cache with a decorator interface."""
import functools
import time
from collections import OrderedDict
from typing import Callable, Generic, TypeVar

K = TypeVar("K")
V = TypeVar("V")


class LRUCache(Generic[K, V]):
    def __init__(self, capacity: int = 128) -> None:
        self.capacity = capacity
        self._store: "OrderedDict[K, V]" = OrderedDict()

    def get(self, key: K) -> V | None:
        if key not in self._store:
            return None
        self._store.move_to_end(key)
        return self._store[key]

    def put(self, key: K, value: V) -> None:
        self._store[key] = value
        self._store.move_to_end(key)
        while len(self._store) > self.capacity:
            self._store.popitem(last=False)


def memoize(ttl: float = 60.0) -> Callable:
    """Decorator factory. The nested helpers each need their own colon."""
    def wrap(fn: Callable) -> Callable:
        seen: dict[tuple, tuple[float, object]] = {}

        @functools.wraps(fn)
        def inner(*args, **kwargs):
            now = time.monotonic()
            sig = (args, tuple(sorted(kwargs.items())))
            if sig in seen and now - seen[sig][0] < ttl:
                return seen[sig][1]
            result = fn(*args, **kwargs)
            seen[sig] = (now, result)
            return result

        return inner

    return wrap


@memoize(ttl=5.0)
def fib(n: int) -> int:
    return n if n < 2 else fib(n - 1) + fib(n - 2)


SQUARES = {x: x * x for x in range(10) if x % 2 == 0}
PAIRS = [(i, j) for i in range(3) for j in range(3) if i != j]
GREETING = f"cached {len(SQUARES)} squares and {len(PAIRS)} pairs"

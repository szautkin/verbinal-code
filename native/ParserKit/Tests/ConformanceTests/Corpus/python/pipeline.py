"""pipeline.py — a small ETL-style module.

This module docstring is a triple-quoted string holding apostrophes (don't,
won't), a lone : colon, and unbalanced ) ] } delimiters that are plain prose.
"""
from __future__ import annotations

import re
from dataclasses import dataclass, field
from typing import Iterable


PATTERN = re.compile(r"^(?P<key>\w+)\s*=\s*(?P<value>.+)$")


@dataclass
class Record:
    key: str
    value: str
    tags: list[str] = field(default_factory=list)


def parse(line: str) -> Record | None:
    m = PATTERN.match(line)
    if m is None:
        return None
    return Record(key=m["key"], value=m["value"].strip())


def render(records: Iterable[Record]) -> str:
    parts = []
    for rec in records:
        # f-string with a nested same-quote f-string (PEP 701) and an escaped
        # brace; none of this must read as an unbalanced delimiter.
        label = f"{rec.key}={f"{rec.value!r}"} tags={{{len(rec.tags)}}}"
        parts.append(label)
    return "\n".join(parts)


def classify(token: str) -> str:
    # match/case are soft keywords; `case` headers still need their colon.
    match token:
        case "{" | "}" | "(" | ")":
            return "bracket"
        case s if s.isdigit():
            return "number"
        case _:
            return "word"


async def gather_lines(source) -> list[Record]:
    out: list[Record] = []
    async for raw in source:
        if (rec := parse(raw)) is not None:
            out.append(rec)
    return out


CONFIG = {
    "retries": 3,
    "paths": ["in", "out"],
    "nested": {"a": (1, 2), "b": [3, 4]},
}

# An explicit line continuation joining an expression across lines:
TOTAL = CONFIG["retries"] \
    + len(CONFIG["paths"])

MULTILINE = """
SELECT *
FROM events
WHERE note = 'it''s fine' AND depth < (3 + 1) AND label IN ['a', 'b'
"""

"""What the store remembers of a log's bytes, and how two files are told to be the same text so far.

A source keeps the sha1 of the first 4,096 bytes it read (`head_hash`) and of the 256 bytes just before its cursor (`tail_hash`), and for a Claude log a SHA-256 over every
byte it read (`read_hash`). A file at the same path that still has both is the
file the store read, grown; a different file at that path does not. The same two windows say whether a file at ANOTHER path is the same log: a copy of it (the account switch: a
session's log is copied into another Claude config folder and resumed there), the copy grown, or the original grown after the copy was made (`copies.py`).
"""

from __future__ import annotations

import hashlib
from pathlib import Path

HEAD_BYTES = 4096
TAIL_BYTES = 256
BLOCK = 1 << 20   # `read_hash` chains the hashes of blocks of this size, so a log that grew is not hashed from its start again


def head_hash(path: Path, consumed: int) -> str:
    """sha1 of the first min(4096, <consumed>) bytes of a file: the part of its head the store has already read, so a file that only
    grew keeps its hash and a different file at the same path does not."""
    length = min(HEAD_BYTES, consumed)
    if length <= 0:
        return ""
    try:
        with open(path, "rb") as handle:
            data = handle.read(length)
    except OSError:
        return ""
    return hashlib.sha1(data).hexdigest()


def tail_hash(path: Path, cursor: int) -> str:
    """sha1 of up to 256 bytes ending at <cursor>: a file rewritten in place (same inode, same head, longer than before) changes it."""
    if cursor <= 0:
        return ""
    try:
        with open(path, "rb") as handle:
            start = max(0, cursor - TAIL_BYTES)
            handle.seek(start)
            return hashlib.sha1(handle.read(cursor - start)).hexdigest()
    except OSError:
        return ""


def read_hash(path: Path, length: int, earlier: str | None = None) -> str | None:
    """A SHA-256 over every one of the first <length> bytes of a file, as `length:chain:digest`: <chain> runs over the whole blocks, <digest> over the chain and what follows
    them. With <earlier>, the value of a shorter start of the same bytes, the blocks its chain covers are not read again. None when the file is shorter or cannot be read."""
    done, chain = 0, b""
    if earlier:
        was, chain_hex, _ = earlier.split(":")
        if int(was) <= length:
            done, chain = int(was) // BLOCK * BLOCK, bytes.fromhex(chain_hex)
    try:
        with open(path, "rb") as handle:
            handle.seek(done)
            while length - done >= BLOCK:
                data = handle.read(BLOCK)
                if len(data) != BLOCK:
                    return None
                chain, done = hashlib.sha256(chain + data).digest(), done + BLOCK
            rest = handle.read(length - done)
    except OSError:
        return None
    if len(rest) != length - done:
        return None
    return f"{length}:{chain.hex()}:{hashlib.sha256(chain + rest).hexdigest()}"


def same_start(first: Path, second: Path, length: int) -> bool:
    """Whether the first <length> bytes of two files read the same, as far as the store looks: their heads and the 256 bytes before <length> are equal (the store's own test of a
    grown file, applied between two paths). False for a length of 0 and for a file that cannot be read."""
    if length <= 0:
        return False
    head = head_hash(first, length)
    tail = tail_hash(first, length)
    return bool(head) and bool(tail) and head == head_hash(second, length) and tail == tail_hash(second, length)

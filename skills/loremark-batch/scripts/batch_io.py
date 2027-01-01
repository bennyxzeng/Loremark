"""Strict JSON parsing and local batch file operations."""

import fcntl
import hashlib
import json
import os
import tempfile
from contextlib import contextmanager
from pathlib import Path


def single_object(text):
    def unique(items):
        obj = dict(items)
        if len(items) != len(obj):
            raise ValueError("Duplicate JSON key")
        return obj

    def invalid(_):
        raise ValueError("Invalid JSON constant")

    value = json.loads(text, object_pairs_hook=unique, parse_constant=invalid)
    if not isinstance(value, dict):
        raise ValueError("Expected a single JSON object")
    return value


def digest(data):
    return hashlib.sha256(data).hexdigest()


def safe(path):
    if path.is_symlink() or path.resolve() != path:
        raise ValueError(f"Unexpected symlink at {path}")
    return path


def load(path):
    return single_object(safe(path).read_text(encoding="utf-8"))


def save(path, data):
    safe(path)
    if not isinstance(data, bytes):
        data = json.dumps(data, ensure_ascii=False).encode()
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as file:
        try:
            file.write(data)
            file.flush()
            os.fsync(file.fileno())
            os.replace(file.name, path)
        finally:
            Path(file.name).unlink(missing_ok=True)


@contextmanager
def lock(directory, *, name):
    with safe(directory / name).open("a") as file:
        try:
            fcntl.flock(file, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise ValueError(f"Another batch is active at {directory}.") from None
        yield

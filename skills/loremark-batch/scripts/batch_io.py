"""Strict JSON parsing and local batch file operations."""

import fcntl
import hashlib
import json
import os
import tempfile
from contextlib import contextmanager
from functools import partial
from pathlib import Path

import claude_print
import subscription_cli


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
def lock(directory, *, name='.batch-v3.lock'):
    with safe(directory / name).open("a") as file:
        try:
            fcntl.flock(file, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise ValueError(f"Another batch is active at {directory}.") from None
        yield


def provider_options(args, previous):
    model = args.model or previous.get("model")
    effort = args.effort or previous.get("effort")
    if args.provider == "claude":
        model, effort = model or claude_print.MODEL, effort or claude_print.EFFORT
        if (model, effort) != (claude_print.MODEL, claude_print.EFFORT):
            raise ValueError("Claude requires Claude Opus 5.6 at high effort.")
    else:
        model, effort = subscription_cli.options(args.provider, model, effort)
    return model, effort


def client(args, pin):
    model, effort = pin["model"], pin["effort"]
    if args.provider == "claude":
        claude_print.preflight(subscription_checked=args.subscription_checked)
        return partial(claude_print.ask, model=model, effort=effort)
    return subscription_cli.SubscriptionCLI(args.provider, model, effort,
        subscription_checked=args.subscription_checked).ask

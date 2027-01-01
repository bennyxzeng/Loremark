"""One isolated Claude, Codex or Antigravity subscription turn per V5 request."""

import math
import re
import time
from datetime import datetime

import claude_print
from subscription_cli import SubscriptionCLI, UsageWarning, options

NEON_MODEL = "gemini-4-neon"
NEON_SLUG = NEON_MODEL + "-high"
LABELS = {"claude": "Claude", "codex": "Codex", "antigravity": "Antigravity"}
USAGE_CHECKS = {"claude": "Claude usage and overage settings",
                "codex": "Codex /status and overage settings", "antigravity": "agy usage"}


def model_settings(provider, model, effort):
    if provider == "claude":
        if model not in (None, claude_print.MODEL) or effort != claude_print.EFFORT:
            raise ValueError("V5 Claude requires Claude Opus 5.6 high.")
        return claude_print.MODEL, claude_print.EFFORT
    if provider == "antigravity":
        if model not in (None, NEON_MODEL, NEON_SLUG) or effort != "high":
            raise ValueError("V5 Antigravity requires Gemini Neon high.")
        return NEON_MODEL, effort
    if provider != "codex" or model in (NEON_MODEL, NEON_SLUG, claude_print.MODEL):
        raise ValueError("Expected a Codex model ID.")
    return options(provider, model, effort)


def prepare(provider, request, schema, previous=None, *, reserve):
    if provider == "claude":
        # Match the Opus comparison, counting the full correction each time.
        return request, schema, len(request.encode()) + len(schema.encode()) + 8192 + reserve
    if provider == "codex" or schema is None:
        body, output_schema = request, schema
    else:
        body = "严格依下列 JSON Schema 输出一个 JSON 对象。不要添加 Markdown 或说明。\n"
        body += schema + "\n" + request
        output_schema = None
    estimate = len(body.encode())
    if previous is not None:
        prefix, measured = previous
        if not body.startswith(prefix + "\n"):
            raise ValueError("Changed CLI correction prefix.")
        # An exact previously measured prefix plus at most one token per
        # additional UTF-8 byte and a margin for the join.
        estimate = min(estimate, measured + len(body[len(prefix):].encode()) + 4096)
    # Neither CLI enforces the API output cap. Account for the schema file
    # even on corrections, then reserve for the CLI envelope and generation.
    estimate += len((output_schema or "").encode()) + 24576 + 30000
    return body, output_schema, estimate


def client(args):
    if args.provider == "claude":
        claude_print.preflight(subscription_checked=args.subscription_checked)
        return claude_print
    cli = SubscriptionCLI(args.provider, args.model, args.effort, subscription_checked=args.subscription_checked)
    if args.provider == "antigravity" and cli.slug != NEON_SLUG:
        raise RuntimeError("Gemini Neon high is unavailable. Check agy models.")
    return cli


def quota_ready(cli, wait):
    """Wait only for a known short reset, before creating a pending request."""
    if not wait:
        return min(cli.gemini_quota().values()) >= 0.02
    limits, resets = cli.gemini_quota(with_resets=True)
    low = {window for window, left in limits.items() if left < 0.02}
    if not low:
        return True
    if low != {"5h"}:
        return False
    stamp = resets.get("5h")
    if not isinstance(stamp, str):
        return False
    try:
        reset = datetime.fromisoformat(stamp.replace("Z", "+00:00"))
        if reset.tzinfo is None:
            return False
        seconds = reset.timestamp() - time.time()
    except (ValueError, OverflowError, OSError):
        return False
    if not 0 < seconds <= 5 * 3600:
        return False
    print(f"Waiting for Gemini 5h reset at {reset.isoformat()} before sending.", flush=True)
    time.sleep(seconds + 5)
    # The quoted time is only a hint. Recheck the account, binary and all
    # limits once, even if the machine slept past the scheduled reset.
    current = cli.gemini_quota()
    if not limits.keys() <= current.keys():
        raise RuntimeError("Gemini quota windows changed. Check agy usage before resuming.")
    return min(current.values()) >= 0.02


def ask(cli, body, output_schema, *, reserve):
    try:
        if cli is claude_print:
            return cli.ask(body, model=cli.MODEL, effort=cli.EFFORT, timeout=1500,
                           schema=output_schema, max_output_tokens=reserve)
        if output_schema is not None:
            return cli.ask(body, schema=output_schema, timeout=1800)
        return cli.ask(body, timeout=1200)
    except (UsageWarning, claude_print.UsageWarning) as warning:
        # Save a complete answer before pausing. A subsequent explicitly
        # authorized run can reuse the receipt without sending it again.
        return warning.answer, dict(warning.metadata, quota_warning=True)


def usage(args, metadata, *, gemini_slug=NEON_SLUG):
    expected = gemini_slug if args.provider == "antigravity" else args.model
    field = "model" if args.provider == "claude" else "requested_model"
    if (metadata.get(field) != expected or metadata.get("effort") != args.effort
            or type(metadata.get("num_turns")) is not int or metadata["num_turns"] != 1
            or type(metadata.get("quota_warning", False)) is not bool):
        raise ValueError("Unexpected CLI model, effort, turn count or quota warning.")
    raw = metadata["usage"]
    if args.provider == "claude":
        # Claude reports uncached input, cache reads and cache writes separately.
        uncached, cached, written, output = (raw.get(key) for key in (
            "input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens", "output_tokens"))
        price = metadata.get("total_cost_usd")
        if (any(type(n) is not int or n < 0 for n in (uncached, cached, written, output))
                or type(price) not in (float, int) or not math.isfinite(price) or price < 0):
            raise ValueError("Invalid Claude usage or CLI price estimate.")
        incoming = uncached + cached + written
        return dict(input_tokens=incoming, cached_input_tokens=cached, cache_write_input_tokens=written,
                    output_tokens=output, total_tokens=incoming + output)
    if args.provider == "codex":
        return raw
    # The CLI includes cache reads and thinking in its input/output counts.
    counts = {key: raw[key] for key in ("input_tokens", "output_tokens", "total_tokens")}
    counts["cached_input_tokens"] = raw.get("cache_read_tokens", raw.get("cached_input_tokens"))
    if "thinking_tokens" in raw:
        counts["reasoning_output_tokens"] = raw["thinking_tokens"]
    return counts


def neon_content(text):
    # Only unwrap a single outer fence. The caller still parses exactly one
    # JSON object, rejecting duplicate keys, prose and trailing objects.
    match = re.fullmatch(r"```(?:json)?\s*(\{.*\})\s*```", text.strip(), re.S)
    return match[1] if match else text

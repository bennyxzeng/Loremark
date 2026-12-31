"""One isolated Antigravity turn per V5 request. Never invoke CLI schema retries."""

import re

from subscription_cli import SubscriptionCLI, UsageWarning

MODEL = "gemini-4-neon"
SLUG = MODEL + "-high"


def prepare(request, schema, previous=None):
    # agy does not expose an output token cap. Reserve space for reasoning
    # and the CLI envelope, then check the actual single-turn receipt.
    body = "严格依下列 JSON Schema 输出一个 JSON 对象。不要添加 Markdown 或说明。\n"
    body += schema + "\n" + request
    estimate = len(body.encode())
    if previous is not None:
        prefix, measured = previous
        if not body.startswith(prefix + "\n"):
            raise ValueError("Changed Neon correction prefix.")
        # An exact previously measured prefix plus at most one token per
        # additional UTF-8 byte and a margin for the join.
        estimate = min(estimate, measured + len(body[len(prefix):].encode()) + 4096)
    return body, estimate + 24576 + 30000


def client(checked):
    cli = SubscriptionCLI("antigravity", MODEL, "high", subscription_checked=checked)
    if cli.slug != SLUG:
        raise RuntimeError("Gemini Neon high is unavailable. Check agy models.")
    return cli


def ask(cli, body):
    try:
        return cli.ask(body, timeout=1200)
    except UsageWarning as warning:
        # Save a complete answer before pausing. A subsequent explicitly
        # authorized run can reuse the receipt without sending it again.
        return warning.answer, dict(warning.metadata, quota_warning=True)


def usage(metadata):
    if (metadata.get("requested_model") != SLUG or metadata.get("effort") != "high"
            or type(metadata.get("num_turns")) is not int or metadata["num_turns"] != 1):
        raise ValueError("Unexpected Neon model, effort or turn count.")
    raw = metadata["usage"]
    # The CLI includes cache reads and thinking in its input/output counts.
    counts = {key: raw[key] for key in ("input_tokens", "output_tokens", "total_tokens")}
    counts["cached_input_tokens"] = raw.get("cache_read_tokens", raw.get("cached_input_tokens"))
    if "thinking_tokens" in raw:
        counts["reasoning_output_tokens"] = raw["thinking_tokens"]
    return counts


def content(text):
    # Only unwrap a single outer fence. The caller still parses exactly one
    # JSON object, rejecting duplicate keys, prose and trailing objects.
    match = re.fullmatch(r"```(?:json)?\s*(\{.*\})\s*```", text.strip(), re.S)
    return match[1] if match else text

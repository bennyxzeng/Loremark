"""Single-turn Claude Code transport for a personal claude.ai subscription.

The operator must check remaining plan usage. The CLI's auth status identifies
a subscription but cannot prevent overage charges if Usage credits are enabled.
"""

from __future__ import annotations

import json
import math
import os
import re
import shutil
import subprocess
import tempfile
from pathlib import Path

from output_limit import check_length
from subscription_cli import NotSubmitted

MODEL = "claude-opus-5-6"
EFFORT = "high"
READER_MODELS = (MODEL, "claude-sonnet-5-6", "claude-sonnet-5-5")
READER_EFFORTS = ("low", "medium", "high")
_confirmed = None


class UsageWarning(RuntimeError):
    """A verified reply arrived with a warning. Preserve it before stopping."""

    def __init__(self, answer, metadata):
        super().__init__("Claude reported a usage, fast mode or fallback warning. "
                         "Check remaining plan usage before resuming.")
        self.answer = answer
        self.metadata = metadata


def _binary():
    # Prefer the native installation to a project wrapper on PATH. Resolve
    # the versioned symlink once so the two subprocesses use the same build.
    native = Path.home() / ".local/bin/claude"
    path = native if native.is_file() else shutil.which("claude")
    if not path or not os.access(path, os.X_OK):
        raise RuntimeError("Install the official Claude Code CLI first.")
    return str(Path(path).resolve())


def _environment():
    # Never forward the host's keys, shell setup, custom endpoints, or proxies.
    if any(name.startswith(("ANTHROPIC_", "CLAUDE_CODE_USE_", "CLAUDE_CODE_OAUTH_",
                            "CLAUDE_CODE_API_", "CLAUDE_CODE_SESSION_ACCESS_TOKEN",
                            "CLAUDE_CONFIG_DIR")) for name in os.environ):
        raise RuntimeError("Remove Claude authentication and provider overrides first.")
    return {
        "HOME": str(Path.home()), "PATH": os.defpath,
        # Claude Code on macOS uses USER to locate its Keychain entry.
        **({"USER": os.environ["USER"]} if "USER" in os.environ else {}),
        "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1",
        "CLAUDE_CODE_DISABLE_OFFICIAL_MARKETPLACE_AUTOINSTALL": "1",
        "CLAUDE_CODE_DISABLE_AUTO_MEMORY": "1",
        "CLAUDE_CODE_DISABLE_CLAUDE_MDS": "1",
        "CLAUDE_CODE_DISABLE_TERMINAL_TITLE": "1",
        "CLAUDE_CODE_DISABLE_FAST_MODE": "1",
        "CLAUDE_CODE_DISABLE_ULTRATHINK": "1",
        "CLAUDE_CODE_DISABLE_REFUSAL_FALLBACK": "1",
        "CLAUDE_CODE_DISABLE_NONSTREAMING_FALLBACK": "1",
        "CLAUDE_CODE_NONSTREAMING_TIMEOUT_RETRIES": "0",
        "CLAUDE_CODE_MAX_RETRIES": "0",
    }


def _run(binary, args, *, timeout, prompt="", schema=None, max_output_tokens=None):
    # --bare would disable subscription login. Apply identical isolation to
    # auth and print so user/project config can't change the provider.
    command = [binary, "--safe-mode", "--restricted", "--setting-sources", "",
               "--strict-mcp-config", *args]
    stage = "claude -p" if prompt else "claude auth status"
    env = _environment()
    if max_output_tokens is not None:
        env["CLAUDE_CODE_MAX_OUTPUT_TOKENS"] = str(max_output_tokens)
    try:
        with tempfile.TemporaryDirectory(prefix="loremark-claude-") as cwd:
            result = subprocess.run(
                command, cwd=cwd, env=env, input=prompt.encode("utf-8"),
                capture_output=True, timeout=timeout,
            )
        if result.returncode and schema is None:
            raise RuntimeError(f"{stage} failed (exit {result.returncode}).")
        data = json.loads(result.stdout)
        if schema is not None:
            data = _structured(data)
            if result.returncode and "answer" not in data:
                raise RuntimeError(f"{stage} failed (exit {result.returncode}).")
        if not isinstance(data, dict):
            raise ValueError
        if prompt and re.search(rb"usage credits|overage|rate.limit|usage limit|extra usage",
                                result.stderr or b"", re.I):
            data["_stderr_usage_warning"] = True
        return data
    except subprocess.TimeoutExpired:
        raise RuntimeError(f"{stage} timed out. Check usage before resuming.") from None
    except OSError:
        raise RuntimeError(f"Could not run {stage}.") from None
    except (ValueError, RecursionError, LookupError, TypeError):
        raise RuntimeError(f"{stage} returned invalid JSON.") from None


def _structured(events):
    """Fold a verbose reply into its result, with the submitted answer attached.

    The CLI offers the schema as a StructuredOutput tool and checks the call
    locally. It drops an answer that fails, then exits with an error. The call
    was still spent, so recover those bytes for the caller to save and reject.
    """
    data = dict(events[-1])
    blocks = [block for event in events if event["type"] == "assistant"
              for block in event["message"]["content"]]
    answers = []
    for block in blocks:
        if block["type"] == "tool_use":
            sent = block["input"]
            # The CLI wraps input that isn't JSON, such as a truncated answer.
            answers.append(sent["__unparsedToolInput"]["raw"] if "__unparsedToolInput" in sent
                           else json.dumps(sent, ensure_ascii=False, separators=(",", ":")))
    answers = answers or [block["text"] for block in blocks if block["type"] == "text"]
    outcome = data.get("subtype"), data.get("is_error"), data.get("terminal_reason")
    if len(answers) == 1 and outcome in (("success", False, "completed"),
                                         ("error_max_turns", True, "max_turns")):
        data["answer"] = answers[0]
    for event in events:
        limit = event.get("rate_limit_info")
        if limit and (limit["status"] != "allowed" or limit.get("isUsingOverage")):
            data["rate_limit_info"] = limit
    return data


def _identity(binary):
    status = _run(binary, ["auth", "status", "--json"], timeout=30)
    plan = status.get("subscriptionType")
    email, org = status.get("email"), status.get("orgId")
    if (status.get("loggedIn") is not True
            or status.get("authMethod") != "claude.ai"
            or status.get("apiProvider") != "firstParty"
            or status.get("apiKeySource") or status.get("apiKeyHelper")
            or plan not in ("pro", "max", "ultra")
            or not all(isinstance(x, str) and x.strip() for x in (email, org))):
        raise RuntimeError("Claude Code requires a personal claude.ai subscription login.")
    return os.getpid(), binary, email, org, plan


def preflight(*, subscription_checked: bool = False) -> dict:
    """Bind a fresh user confirmation to this process, CLI build and login."""
    global _confirmed
    _confirmed = None
    if subscription_checked is not True:
        raise RuntimeError("Check remaining plan usage at https://claude.ai/settings/usage "
                           "before using --subscription-checked. This cannot prevent overages.")
    _confirmed = _identity(_binary())
    return {"authMethod": "claude.ai", "apiProvider": "firstParty",
            "subscriptionType": _confirmed[-1]}


def ask(prompt: str, *, model: str, effort: str, timeout: int, schema: str | None = None,
        max_output_tokens: int | None = None) -> tuple[str, dict]:
    """Submit exactly one request. Neither CLI output nor prompts go to logs.

    With a schema the answer may still break it. The caller must check it.
    """
    if model != MODEL or effort != EFFORT:
        raise RuntimeError("Only Claude Opus 5.6 at high effort is supported.")
    return ask_reader(prompt, model=model, effort=effort, timeout=timeout,
                      schema=schema, max_output_tokens=max_output_tokens)


def ask_reader(prompt: str, *, model: str, effort: str, timeout: int, schema: str | None,
               max_output_tokens: int | None) -> tuple[str, dict]:
    """Shared transport with extra model choices for the reader experiments."""
    if _confirmed is None:
        raise RuntimeError("Run subscription preflight first.")
    if model not in READER_MODELS or effort not in READER_EFFORTS:
        raise RuntimeError("Unsupported Claude reader model or effort.")
    if not isinstance(prompt, str) or not prompt.strip() or type(timeout) is not int or timeout <= 0:
        raise RuntimeError("Provide a nonempty prompt and positive timeout in seconds.")
    if max_output_tokens is not None and (type(max_output_tokens) is not int or max_output_tokens <= 0):
        raise RuntimeError("Provide a positive output token limit.")
    try:
        binary = _binary()
        current = _identity(binary)
    except (OSError, RuntimeError, ValueError) as error:
        raise NotSubmitted("Claude identity check failed. Repeat preflight.") from error
    if _confirmed != current:
        raise NotSubmitted("Claude login or installation changed. Repeat preflight.")
    data = _run(binary, [
        "-p", "--input-format", "text", "--output-format", "json",
        "--model", model, "--effort", effort, "--max-turns", "1",
        "--no-session-persistence", "--disable-slash-commands", "--no-chrome",
        "--tools", "", "--permission-mode", "dontAsk", "--permission-prompts", "none",
        "--settings", json.dumps({"disableAllHooks": True, "availableModels": [model]}),
        # --max-turns 1 also stops the CLI from asking again after a mismatch.
        *(["--json-schema", schema, "--verbose"] if schema is not None else []),
    ], timeout=timeout, prompt=prompt, schema=schema, max_output_tokens=max_output_tokens)
    # Only a verbose reply includes the separate rate-limit event.
    # Stop on visible warnings. This cannot pre-empt charges on the current call.
    answer = data.get("result" if schema is None else "answer")
    check_length(data, answer)
    usage = data.get("usage")
    if not isinstance(usage, dict):
        raise RuntimeError("Missing Claude usage.")
    if schema is None:
        completed = (data.get("subtype") == "success" and data.get("is_error") is False
                     and data.get("stop_reason") == "end_turn" and data.get("num_turns") == 1
                     and data.get("terminal_reason", "completed") == "completed")
    else:
        # _structured has checked the outcome. The CLI counts the submission as
        # a second turn, still within one request.
        completed = data.get("stop_reason") in ("tool_use", "end_turn") and data.get("num_turns") == 2
    if (data.get("type") != "result" or not completed or data.get("permission_denials")
            or not isinstance(answer, str) or not answer.strip()):
        raise RuntimeError("Claude did not complete one successful text turn.")
    models = data.get("modelUsage")
    if (not isinstance(models, dict) or list(models) != [model]
            or not isinstance(models[model], dict)
            or models[model].get("provider") != "firstParty"
            or models[model].get("canonicalModel") != model):
        raise RuntimeError("Unexpected Claude model or provider. Stopping.")
    counts = {key: usage[key] for key in ("input_tokens", "output_tokens",
              "cache_creation_input_tokens", "cache_read_input_tokens") if key in usage}
    duration, cost = data.get("duration_ms"), data.get("total_cost_usd")
    if (not {"input_tokens", "output_tokens"} <= counts.keys()
            or any(type(n) is not int or n < 0 for n in (*counts.values(), duration))
            or type(cost) not in (int, float) or not math.isfinite(cost) or cost < 0):
        raise RuntimeError("Invalid Claude usage summary.")
    if usage.get("speed") in ("standard", "fast"):
        counts["speed"] = usage["speed"]
    # total_cost_usd is the CLI's price estimate, not an account charge.
    metadata = dict(model=model, effort=effort, usage=counts, total_cost_usd=cost,
                    stop_reason=data["stop_reason"], num_turns=1, duration_ms=duration)
    for source in (data, usage):
        if (source.get("fast_mode_state", "off") != "off"
                or source.get("speed", "standard") != "standard"
                or any(source.get(key) for key in (
                    "_stderr_usage_warning", "usage_credits", "usageCredits", "overage",
                    "isUsingOverage", "extra_usage", "rate_limit_info", "rate_limit_event",
                    "fallback_credit"))):
            raise UsageWarning(answer, metadata)
    return answer, metadata

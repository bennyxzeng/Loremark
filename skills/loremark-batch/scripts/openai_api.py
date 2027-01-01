"""One paid Responses request. Running this file only checks local key configuration."""

import http.client
import json
import os
import re
import sys
from pathlib import Path

from batch_io import single_object
from output_limit import OutputLimit

ENV_FILE = Path(__file__).resolve().parents[3] / ".env"


def api_key():
    # Do not source shell code, export secrets to child processes or load other settings.
    key = os.environ.get("OPENAI_API_KEY", "").strip()
    if not key and ENV_FILE.is_file():
        if ENV_FILE.is_symlink():
            raise ValueError("Refusing to read a symlinked .env")
        values = re.findall(r"^[ \t]*(?:export[ \t]+)?OPENAI_API_KEY[ \t]*=(.*)$",
                            ENV_FILE.read_text(encoding="utf-8-sig"), re.MULTILINE)
        if len(values) > 1:
            raise ValueError("Duplicate OPENAI_API_KEY in .env")
        if values:
            key = re.split(r"\s+#", values[0], maxsplit=1)[0].strip()
            if len(key) >= 2 and key[0] in "'\"" and key[-1] == key[0]:
                key = key[1:-1]
    if not re.fullmatch(r"[A-Za-z0-9_.-]+", key):
        raise ValueError("Set OPENAI_API_KEY in the environment or repository .env (one line).")
    return key


def options(model, effort):
    if not isinstance(model, str) or not re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9._-]{0,127}", model):
        raise ValueError("Supply --model with an OpenAI model ID.")
    if effort not in (None, "none", "minimal", "low", "medium", "high", "xhigh", "max", "ultra"):
        raise ValueError("Unsupported OpenAI --effort.")
    return model, effort


def _post(body, key, timeout):
    # A fixed HTTPS destination, no redirects or automatic retries. Error bodies
    # and exception strings can contain private inputs or credentials.
    conn = http.client.HTTPSConnection("api.openai.com", timeout=timeout)
    try:
        conn.request("POST", "/v1/responses", body, {
            "Authorization": f"Bearer {key}", "Content-Type": "application/json"})
        response = conn.getresponse()
        if response.status != 200:
            raise RuntimeError(f"OpenAI HTTP {response.status}. Check API usage. No automatic retry.")
        return single_object(response.read().decode()), response.getheader("x-request-id")
    except (OSError, http.client.HTTPException, ValueError):
        raise RuntimeError("OpenAI network or response error. Check API usage. No automatic retry.") from None
    finally:
        conn.close()


def _metadata(data, request_id):
    usage = data.get("usage") or {}
    counts = {name: usage.get(name) for name in ("input_tokens", "output_tokens", "total_tokens")}
    inputs = usage.get("input_tokens_details") or {}
    counts["cached_input_tokens"] = inputs.get("cached_tokens")
    counts["cache_write_input_tokens"] = inputs.get("cache_write_tokens")
    writes = inputs.get("cache_write_tokens_details") or {}
    counts["cache_write_30m_tokens"] = writes.get("ttl_30m_tokens")
    counts["cache_write_12h_tokens"] = writes.get("ttl_12h_tokens")
    counts["reasoning_output_tokens"] = (usage.get("output_tokens_details") or {}).get("reasoning_tokens")
    metadata = {"usage": {k: v for k, v in counts.items() if type(v) is int}}
    for name, value in (("request_id", request_id), ("response_id", data.get("id")), ("model", data.get("model"))):
        if isinstance(value, str) and re.fullmatch(r"[A-Za-z0-9._-]{1,200}", value):
            metadata[name] = value
    return metadata


class ResponseStopped(RuntimeError):
    """The provider returned a known non-answer with allowlisted metadata."""

    def __init__(self, reason, metadata):
        super().__init__("OpenAI refused the request. No automatic retry." if reason == "refusal"
                         else "Incomplete or unexpected OpenAI response. No automatic retry.")
        self.reason = reason
        self.metadata = metadata


class OpenAI:
    def __init__(self, model, effort, *, disable_implicit_cache=False):
        self.model, self.effort = options(model, effort)
        self.disable_implicit_cache = disable_implicit_cache
        self.key = api_key()

    def ask(self, request, *, timeout, schema, max_output_tokens):
        # V5 has always sent this format name. Keep the wire request stable
        # across resumes. The caller supplies the actual passage schema.
        body = dict(model=self.model, input=request, store=False, truncation="disabled",
                    max_output_tokens=max_output_tokens,
                    text={"format": dict(type="json_schema", name="LoremarkV4", strict=True,
                                         schema=single_object(schema))})
        if self.effort:
            body["reasoning"] = {"effort": self.effort}
        if self.disable_implicit_cache:
            # String inputs contain no explicit breakpoints. Do not write a
            # one-use passage to the prompt cache just to replace it next turn.
            body["prompt_cache_options"] = {"mode": "explicit"}
        data, request_id = _post(json.dumps(body, ensure_ascii=False).encode(), self.key, timeout)
        try:
            metadata = _metadata(data, request_id)
            messages = [item for item in data.get("output", []) if item["type"] != "reasoning"]
            parts = [part for item in messages for part in item.get("content", [])]
            texts = [p["text"] for p in parts if p["type"] == "output_text"]
            text = "".join(texts)
            if self.key in text or self.key in json.dumps(metadata):
                raise RuntimeError("OpenAI response contained credentials. Stopped without saving it.")
            if (data.get("incomplete_details") or {}).get("reason") == "max_output_tokens":
                raise OutputLimit(text, metadata=metadata)
            if any(p["type"] == "refusal" for p in parts):
                raise ResponseStopped("refusal", metadata)
            if (data.get("status") != "completed" or data.get("error") or data.get("incomplete_details")
                    or len(messages) != 1 or messages[0]["type"] != "message"
                    or messages[0].get("role") != "assistant" or messages[0].get("status") != "completed"
                    or len(parts) != 1 or not text.strip()):
                raise ResponseStopped("incomplete", metadata)
            return text, metadata
        except (AttributeError, KeyError, TypeError):
            raise RuntimeError("Malformed OpenAI response. No automatic retry.") from None


if __name__ == "__main__":
    try:
        api_key()
    except (OSError, ValueError):
        sys.exit("Check OPENAI_API_KEY in the environment or repository .env. Nothing sent.")
    print("OPENAI_API_KEY configured locally. Nothing sent. API access and balance not checked.")

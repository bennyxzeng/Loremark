---
name: loremark-batch
description: Run or resume a Loremark EPUB Story Map through an explicitly requested Claude Code, Codex or Antigravity CLI, or the OpenAI API for LAMS V4 or V5. Use for CLI 批处理、命令行续跑、单章批处理对照, including claude -p, codex exec and agy -p. For ordinary analysis in the current chat, use loremark-analyze.
---

# Loremark Batch

Work from the Loremark checkout. Run `flutter pub get` if dependencies are missing. Use `skills/loremark-batch/scripts/batch.py` for 2.x serial CLI runs. For an explicit Series V3 request or a V3 series directory, use the [Series V3 workflow](#series-v3) below. For a new LAMS V5 series with Claude Code, Codex CLI, the OpenAI API or Gemini Neon high, use [Series V5](#series-v5). For an explicit V4 batch or V4 work directory, use [Series V4](#series-v4). Do not dispatch desktop readers, run the desktop coordinator separately, or paste chapter text into the main conversation.

## Identify the run

- For V5 status or inspection, use the V5 replay and inspection instructions below. For 2.x status, inspection or packaging alone, go directly to [offline checks and packaging](../../tool/story_update/README.md#查看进度和打包). These operations need no model login or calls.
- Use this workflow when the user requests CLI execution, a V4 or V5 API run or continuation of an existing batch. A client or model name alone is ambiguous. For ordinary analysis in this chat or a desktop continuation, use [loremark-analyze](../loremark-analyze/SKILL.md). Resolve conflicting instructions before sending text.
- Check the intended EPUB, scope, volume order and existing work. A batch has `batch.json`, a provider journal or `trial.json`. Both workflows can have `progress.json`. With only desktop progress, leave that directory intact. A model comparison can use its committed history as a read-only trial source.
- For 2.x use a new, separate directory under ignored `.scratch/loremark-analyze/` for each volume, model or trial. V3 stores several volumes under a single series root. Keep the original EPUB and complete store. A lone `story_model.json` cannot resume a run.

## Before sending text

Confirm the selected service is authorized to receive the chapter and prior history. Never switch providers automatically. Keep API credentials out of commands, logs and chat.

- **OpenAI API (V4 and V5)** requires explicit paid API authorization, scope and a call budget. Follow the [V5 guide](../../tool/story_v5/README.md) or [V4 guide](../../tool/story_v4/README.md#openai-api). Check local configuration with `python3 skills/loremark-batch/scripts/openai_api.py`, never read or print the key yourself. Use `--provider=openai --api-billing-checked` only after confirming API billing and budget. Do not infer this permission from Codex access or a GPT model name.
- **Subscription CLIs** use the [CLI batch guide](../../tool/story_update/README.md#cli-批处理) to check login, available allowance and overage settings. Pass `--subscription-checked` only after verification. It cannot prevent paid overages. Leave account settings unchanged.

For paid or subscription calls always pass `--provider`. For a new run or trial, set `model_args` in Bash or zsh for the selected provider only.

| Provider | Model arguments |
| --- | --- |
| `openai` (V4 and V5) | `model_args=(--model "$model")`, add `--effort` only when requested and supported |
| `claude` | `model_args=()` uses the fixed Claude Opus 5.6 at high effort |
| `codex` | `model_args=(--model "$model" --effort "$effort")` using a model available to the account |
| `antigravity` | `model_args=(--model "$model" --effort "$effort")` using a compatible pair from `agy models` |

Use the requested model and effort. If effort is unspecified, V5 defaults to `high`. Earlier versions use the model suffix or default to `medium` for Codex and Antigravity. For missing provider or model information, check the current request and saved settings first. Resolve any remaining ambiguity before dispatch.

## Series V5

Set `effort` to the requested reasoning effort (default `high`). For a new LAMS series using Claude Opus 5.6 high, Codex CLI, the OpenAI API with GPT-6.2 Sol or Antigravity with Gemini Neon high, prefer [the V5 workflow](../../tool/story_v5/README.md) unless the user selected an earlier version. Keep existing work on its original version. List the book with `dart tool/story_v5/chapters.dart --epub="$epub"`. Add `--volume=v1 --out="$inputs"` and optionally `--sections=003,004` to export the selected text. Use the EPUB extractor for all input text. Export just the authorized chapters into an empty private directory under `.scratch/loremark-v5/`, checking titles, coverage and volume numbering. All selected volumes are processed in numeric order. A new continuation takes `--base=PREVIOUS_WORK/story.json` and only later chapters. V5 performs no separate volume briefing.

Set `batch=skills/loremark-batch/scripts/batch_v5.py`. Run only the authorized provider below. Keep separate work directories even when Codex and the API use the same model.

For Claude Code, check `claude auth status`, [plan usage](https://claude.ai/settings/usage) and overage settings first. Use a personal claude.ai subscription. V5 runs one isolated `claude -p` request per passage or correction, fixed to Opus 5.6 high with a 20,000 token output limit. A warning on a verified reply saves it and stops. Recheck the account before resuming. The report's `cli_list_usd` is a CLI price estimate. Report actual subscription charges separately if known. Leave old experimental `contract.json` directories intact.

```sh
python3 "$batch" run "$work" --inputs="$inputs" --provider=claude --subscription-checked \
  --max-calls="$limit"
python3 "$batch" replay "$work" --report
```

For Codex CLI, verify ChatGPT login with `codex login status`, check `/status` and overage settings, and specify an available model ID. The batch passes the V5 schema to one isolated `codex exec` turn per passage or correction. It checks estimated and actual token usage without a server-side output cap. A warning on a complete reply saves it and stops. Recheck the subscription before resuming. Do not switch to API billing.

```sh
python3 "$batch" run "$work" --inputs="$inputs" --provider=codex --subscription-checked \
  --model="$model" --effort="$effort" --max-calls="$limit"
python3 "$batch" replay "$work" --report
```

Use the following command only with separate authorization for the OpenAI API.

```sh
python3 "$batch" run "$work" --inputs="$inputs" --provider=openai --api-billing-checked \
  --model=gpt-6.2-sol --effort="$effort" --max-calls="$limit" --max-usd="$budget"
python3 "$batch" replay "$work" --report
```

For an authorized Antigravity run, check `agy login --status`, `agy models` and `agy usage` first. Use a separate work directory for each provider. The CLI adapter uses the Google subscription, requests no extra credits and verifies a single no-tool turn per request. It checks a conservative estimate plus actual input and output after each response. The CLI has no verified server-side output cap. Disclose this limit when relevant.

```sh
python3 "$batch" run "$work" --inputs="$inputs" --provider=antigravity --subscription-checked \
  --model=gemini-4-neon --effort=high --max-calls="$limit"
python3 "$batch" replay "$work" --report
```

For long Neon runs, `--wait-for-5h-reset` lets the running process wait for a known five-hour quota reset before a new request. It rechecks the account and all limits once after the wait. A low weekly allowance, missing reset time or warning on a reply still pauses the batch.

On a planned pause, repeat the same run command within the remaining authorization. The call limit applies per invocation. If a subscription warning paused the run, recheck quota first. A new OpenAI API work directory needs an explicit dollar limit, and a resumed run inherits the last limit unless changed explicitly. The dollar estimate is cumulative per work directory. Count all directories against the user's total budget. One fully received invalid draft may trigger a separately metered correction. Never resubmit an unknown call, change an existing reply or silently switch models. Only run replay after completion.

Use the replay report's `sections` for chapter totals including corrections. Report the single-call peak `max_request_tokens` separately from `total_tokens`. For the OpenAI API use `usd_standard_estimate` for comparisons and `usd_upper_estimate` for budget tracking. Both are estimates.

Check both actual receipt totals and paragraph-bounded views with `tool/story_v5/inspect.dart`. Cards and identity groups include only completed passages. For a long character history, use `--card=E1` and page with `--card=E1:OFFSET` at the same reading position until `next` is null. Each page is bounded to 13,000 bytes. The plain ID exports the entire visible card and may be very large. Even the first literal label on a new ID can give away an identity before it is revealed. Use `inspect.dart STORY SECTION PARAGRAPH --window` to retrieve bounded evidence offline, excluding every annotation from an unfinished passage. For an exact cutoff, `--prefix=NEW_DIR` exports completed history and at most one pending excerpt offline. The optional [prefix run](../../tool/story_v5/README.md#读到片中时) uses the same model protocol and a separate budget. It can continue at the next paragraph of the same chapter. Never splice its newly assigned IDs into the original archive. Report corrections, semantic gaps, delayed visibility and paid prefix calls separately from mechanical completion.

## Series V4

Use [the V4 guide](../../tool/story_v4/README.md) and `skills/loremark-batch/scripts/batch_v4.py`. The batch reads chapter files, not an EPUB, so cut them from the user's book first. Never hand-write or convert chapter text yourself. Set `billing=--subscription-checked` for subscription clients or `billing=--api-billing-checked` for the paid API. On resume use the same provider and billing flag with the original work directory and a fresh call limit. Omit model arguments on resume.

```sh
dart tool/story_v4/chapters.dart --epub="$epub"   # list section numbers
dart tool/story_v4/chapters.dart --epub="$epub" --volume=v1 --sections=003,004 --out="$inputs"
python3 skills/loremark-batch/scripts/batch_v4.py run "$work" --chapter="$inputs/v1.section-003.json" \
  --archive="$archive" --window-tokens="$window" --provider="$provider" "$billing" "${model_args[@]}" \
  --max-calls=2 --pause-on-large-gap
```

Keep `$inputs` and `$work` in new directories under ignored `.scratch/loremark-v4/`. Match the user's chapter to the listed title, since section numbers can differ from printed chapter numbers. Pass `--chapter` once per chapter in reading order. Omit `--archive` only for the first chapter of a new series. Otherwise use the latest file in the previous run's `archives/`, plus `--memory` after a volume briefing. Start a new `$work` after any prompt or rule change.

Default to **one approved volume**. Confirm the actual available window for the provider and model, pass `--window-tokens`, and scope each invocation with `--max-calls`, counting each draft and its optional single review. If the user is running the model, export the private request and wait for their reply. Never launch the client on their behalf in that workflow.

- Stop and tell the user before proceeding on a 3B failure, `suspect_large_gap`, `long_section_red` or `oversized_review`. Inspect the original request and audit plan. Only after confirmation use the specific chapter's acceptance option. A hard limit, rejection, truncation, unknown outcome or failed checksum has no override. Never automatically retry, split, drop questions or switch models. Preserve inputs, handoffs, work files and receipts. After checking quota, resume a saved valid reply without a new call. Resolve unknown charges before explicitly restarting from a clean baseline.
- Record each gap as a false positive, a missed initial retrieval, or a structural gap. Include the evidence and impact in the review. Keep whole-chapter B off pending the multi-book trial. Log yellow warnings, token observations, trimming, long summaries and extra appointments without stopping.
- Only after verifying the intended volume is complete, request the separate briefing within the approved budget. The batch command below reuses the pinned provider, writes `$work/memory.json` and automatically runs the local report in `$work/volume-report.json`. To recover, repeat `briefing` after checking usage. For manual handoffs or the next-volume preview, **always run the local report** with the corresponding paths. Compare coverage with the intended chapters. Include the optional next opener if available. Summarize replay, outstanding failures, costs, missing counts, review changes, warnings and preview conflicts to the user. Stop at the volume boundary and wait for approval before starting another volume.

```sh
# Separate model call, only for an approved volume handoff
python3 skills/loremark-batch/scripts/batch_v4.py briefing "$work" --provider="$provider" "$billing" --max-calls=1

# Offline check, add --next-chapter="$next" for a preview
dart tool/story_v4/series_bundle.dart volume-report --work="$work" --volume="$volume" \
  --archive="$archive" --memory="$memory" --briefing-dir="$briefing_dir"
```

## Series V3

Use the [offline V3 guide](../../tool/story_v3/README.md) to inspect or initialize the series and register the authorized volumes in order. Check `status` and the target IDs before sending text. The series root has `series.json`. Keep the series, batch working directory and any comparison copies separate under ignored `.scratch/loremark-v3/`. The model, authorization and usage checks above apply. Scope the run with `--max-calls`, including chapter drafts, independent reconciliation packets, retries and volume briefings.

```sh
batch=skills/loremark-batch/scripts/batch_v3.py
common=(--root="$root" --provider="$provider" --subscription-checked --max-calls="$limit")
python3 "$batch" run "$work" "${model_args[@]}" "${common[@]}"
# On a later invocation, resume with the same work directory and series.
python3 "$batch" resume "$work" "${common[@]}"
```

Choose one invocation at a time. The default retrieves relevant background without a byte cap. Set `--budget-bytes` only for a deliberate experiment on a new batch. Preserve failed bundles for inspection and check the journal before requesting another model call. Recheck `dart tool/story_v3/cli.dart status --root="$root" --json` and use `replay` to verify saved results. Report actual coverage, model settings, usage and any incomplete stage. V3 is CLI-only. Skip 2.x selection, packing and mobile import.

## Run one 2.x operation

Set `work`, `provider`, `limit` and the relevant paths. Count selections and repairs against the requested call budget. Run only one command below per invocation.

```sh
batch=skills/loremark-batch/scripts/batch.py
common=(--provider "$provider" --subscription-checked --max-calls "$limit")

# New volume
python3 "$batch" run "$work" --epub "$epub" "${model_args[@]}" "${common[@]}"

# Resume the same volume or trial
python3 "$batch" resume "$work" "${common[@]}"

# Compare one already committed chapter in a fresh directory
python3 "$batch" trial "$work" --source "$source_work" --epub "$epub" \
  --section "$section" "${model_args[@]}" "${common[@]}"
```

- **Run** defaults to main text. Check chapter classifications and respect the user's cutoff with `--through`, `--from`, `--sections` or `--skip`. For sequels append `--previous "$previous_store" --previous-epub "$previous_epub"`. AI selection is the default. Use `--attributes=all` for a requested expansion or `--full` for explicit full carryover only.
- **Resume** uses the original provider from `batch.json` after matching it to the authorized service. Leave model and effort pinned. For a legacy Claude batch without this file, verify its Claude journal or trial history. A missing pin for Codex or Antigravity requires recovery before continuing.
- **Trial** uses the source work directory containing `store/`. Keep comparisons separate and vary only the requested settings. Use `--attributes=all` only for a compatible selected sequel.

## Verify and report

`Paused` and `Complete` both exit successfully. On pause, report progress and respect the original call limit. On errors or usage warnings, retain drafts and follow [recovery instructions](../../tool/story_update/README.md#日志和恢复). Recheck usage before another invocation. Never submit an empty answer to bypass validation.

On completion, check the requested IDs with `offline.dart status`. Deliver a requested standalone ZIP only after `pack` returns `verified: true`. A series store requires the complete 2.1 directory with `seed.json` and cannot be imported on mobile. Report provider, requested model and effort, observed token usage, scope, exclusions, selection counts, warnings, output paths and remaining work without spoilers. Keep books, logs and generated artifacts private and out of Git.

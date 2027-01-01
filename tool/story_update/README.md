# 离线分析、打包与跨卷更新

在项目根目录使用 `offline.dart`。它不读取 API 密钥，也不发送请求。原有的 `run.dart` 仍用于 2.x 单本书的联网更新。用 GPT API 测试系列记忆时，请走 [LAMS V5 批处理](../story_v5/README.md#openai-api)。请把原书、模型和测试包留在 Git 忽略的本地目录，测试包里有整章原文。

## 选择分析方式

| 需要做的事 | 使用的技能 | 谁阅读章节 |
| --- | --- | --- |
| 在当前会话逐章分析、续卷或续跑 | [`$loremark-analyze`](../../skills/loremark-analyze/SKILL.md) | 当前助手及其子代理 |
| 用指定 CLI 批处理、续跑或做单章对照 | [`$loremark-batch`](../../skills/loremark-batch/SKILL.md) | 指定的 Claude Code、Codex 或 Antigravity CLI |
| 只查进度、检查存档或打包 | [本地命令](#查看进度和打包) | 无需调用模型 |

一般的分析请求默认在当前会话处理。只提到产品名或模型名时，不自动启动外部 CLI。已有任务沿用原方式。两种任务都可能有 `progress.json`，另有 `batch.json`、`trial.json` 或服务日志（`claude.jsonl`、`codex.jsonl`、`antigravity.jsonl`）的目录属于批处理。两个入口会检查目录，防止用错方式续跑。

## 用当前助手分析

在仓库根目录运行过 `flutter pub get` 后，可以直接让有文件读写和终端权限的助手使用 [loremark-analyze](../../skills/loremark-analyze/SKILL.md)，试试下面的指令。

> 请按 `skills/loremark-analyze/SKILL.md` 分析这本 EPUB 的正篇。已有进度就接着做，最后给我可导入的 Story Map ZIP。

把 EPUB 的路径一并告诉助手。支持子代理的客户端里，主对话只负责对接范围、运行 CLI 和验收，每章派一个全新上下文的子代理单独阅读 `request.txt` 并写出 `answer.json`，与 App 逐章隔离更新一致（不支持子代理时则回退到当前会话逐章执行）。分析使用当前助手自身的额度和数据处理方式。使用云端助手时，它读取的章节会进入云端会话。默认工作目录 `.scratch/loremark-analyze/` 已加入 Git 忽略列表。

### 连续分析与换会话

在仓库根目录为每卷指定独立的 `work`。用 `start` 确定范围，默认取正篇。续卷在 `start` 后加上一卷的 `--previous=上一卷的store目录 --previous-epub=上一卷.epub`。只想测试已有章节可以直接用[单章对照](#单章对照)。

```sh
coord=skills/loremark-analyze/scripts/coordinator.py
work=.scratch/loremark-analyze/new-book
python3 "$coord" start "$work" --epub=my-book.epub --through=section-004
# 每次仅在当前 task 已读完、答案写好且预检通过后推进一步
python3 "$coord" step "$work"
# 中断或换会话后，核对磁盘状态并取得待处理任务
python3 "$coord" resume "$work"
```

`task` 提供请求路径、答案路径、页数和展示模式。一个任务只能交给一个独立阅读者，可以同时读取该任务的多页。默认用紧凑视图，想看完整格式可在 `start` 传 `--original`。两者不改变磁盘请求。用 `step` 验收当前答案并准备下一份任务，收到 `complete` 后核对覆盖。若已经返回 `committed` 而下一步失败，先用 `resume` 恢复。工作目录里的 `CHECKPOINT.md` 记录进度，`run.jsonl` 保留历次警告和错误。记录内容可能包含原文，请留在本机。

## CLI 批处理

请让助手读取 [loremark-batch](../../skills/loremark-batch/SKILL.md)，或直接从仓库根目录运行 `skills/loremark-batch/scripts/batch.py`。

> 请按 `skills/loremark-batch/SKILL.md` 用 Codex CLI 分析这本 EPUB 的正篇，模型用 gpt-6.2-sol，思考强度 medium。核对套餐余量后最多调用一次，汇报进度。

需要 macOS 或 Linux、Python 3.10+ 和相应的官方 CLI。每章把完整请求经标准输入发给指定服务，返回一个 JSON 对象，在本地校验、提交后才导出下一章。跨卷精选单独占一次调用。每次启动使用独立临时目录和新会话，不复用桌面会话。**章节原文和前情会发送给所选服务。** 请确认有权发送，并检查该服务的会话保留设置。

| 服务 | 参数 | 登录和用量检查 |
| --- | --- | --- |
| Claude Code | `--provider claude`，固定 `claude-opus-5-6` 和 `high` | `claude auth status`、[Claude 用量](https://claude.ai/settings/usage) |
| Codex | `--provider codex --model gpt-6.2-sol --effort medium` | `codex login status` 应显示 ChatGPT，在 Codex 中用 `/status` 查看余量 |
| Antigravity | `--provider antigravity`（也可写 `agy`），例如 `--model gemini-4-neon --effort high` | `agy login --status` 应显示 Google OAuth，用 `agy usage` 和 `agy models` 检查额度与可用模型 |

新建 Codex 和 Antigravity 任务时需指定模型。根据账号实际可用的 ID 和强度填写，未指定强度时默认 `medium`。Antigravity 也接受完整 ID，例如 `--model gemini-4-neon-high`，此时沿用 ID 中的强度。与 `--effort` 冲突会停止。Codex 的 JSONL 通常不回报实际模型和强度，日志中的请求参数来自本次命令。

先核对登录、余量和超额设置，再传 `--subscription-checked`。脚本会检查登录、拒绝常见 API Key 和服务商覆盖配置，每次请求前再次检查 CLI 和登录方式。Codex 的状态命令不提供具体账号，脚本无法识别两个 ChatGPT 账号之间的切换。**该参数只表示你已核对，不能保证零额外费用。** [Claude](https://support.claude.com/en/articles/12429409-manage-usage-credits-for-paid-claude-plans) 和 [Codex](https://help.openai.com/en/articles/12642688-chatgpt-rate-card-for-plus-pro-and-business) 可能消耗已启用的额外额度。Antigravity 仅为本次会话设置 [`useG1Credits=false`](https://antigravity.google/docs/plans/)。余量不足或不确定时请停止。

### 启动和续跑

以下命令分别演示不同服务，每组用独立的新目录。首次可限制为一次调用。看到 `Paused` 表示已到本次上限，`Complete` 表示完成所选范围。每次续跑前重新核对额度。

```sh
batch=skills/loremark-batch/scripts/batch.py
# Claude Code
work=.scratch/loremark-analyze/my-series/v1
python3 "$batch" run "$work" --epub=my-volume-1.epub --provider claude --subscription-checked --max-calls 1
python3 "$batch" resume "$work" --provider claude --subscription-checked --max-calls 2

# Codex
cx=.scratch/loremark-analyze/codex-v1
python3 "$batch" run "$cx" --epub=my-volume-1.epub --provider codex \
  --model gpt-6.2-sol --effort medium --subscription-checked --max-calls 1
python3 "$batch" resume "$cx" --provider codex --subscription-checked --max-calls 1

# Antigravity
ag=.scratch/loremark-analyze/agy-v1
python3 "$batch" run "$ag" --epub=my-volume-1.epub --provider antigravity \
  --model gemini-4-neon --effort high --subscription-checked --max-calls 1
python3 "$batch" resume "$ag" --provider antigravity --subscription-checked --max-calls 1
```

`batch.py` 的所有子命令都要传 `--provider`。续跑时指定原服务，脚本会沿用 `batch.json` 里的模型和强度。切换配置请用新的工作目录。同目录并发续跑会被拒绝。桌面端同时使用同一账号会共享额度。

旧路径 `skills/loremark-analyze/scripts/claude_batch.py` 保留为兼容入口，原命令省略服务时仍默认 Claude。早期 Claude 批次可凭原来的 `claude.jsonl` 或 `trial.json` 识别。请用 `batch.py resume 工作目录 --provider claude` 加上额度参数续跑。

### 工具限制和统计

- Claude Code 关闭工具、插件配置、会话持久化和项目指令，每次限制为一轮。
- [Codex](https://learn.chatgpt.com/docs/non-interactive-mode) 用 `exec --json --ephemeral` 和只读沙盒。忽略用户配置，关闭命令、搜索、子代理、记忆、插件、应用、钩子、浏览器和图像等功能，省去技能目录。仅接受一轮中的单条最终答复。
- [Antigravity](https://antigravity.google/docs/cli/headless/) 每个进程只从标准输入接收一条 `stream-json` 用户消息。用[专用阅读代理](https://antigravity.google/docs/subagents/)请求空工具列表，开启沙盒、严格权限，禁止文件读写、命令、URL 和 MCP 操作，关闭斜杠命令。1.6.4 启动时仍会列出工具，无法保证工具说明不占上下文，也不保证无本地会话记录。
- 新增的两条路径会检查返回事件，发现工具、子代理、额外轮次或不完整回复即停止，不提交该轮结果。事件检查发生在调用之后，无法撤销已发生的操作或用量。用 `--max-calls` 限制脚本发出的请求次数，精选和修复也计数。各 CLI 内部的重试或辅助请求由客户端控制。
- 本机核对版本为 Claude Code 2.1.358、Codex 0.180.0-alpha.5.1、Antigravity 1.6.4。版本不支持所需参数或返回格式变化时，请检查客户端版本和报错。

### 跨卷和单章对照

以下示例使用 Claude。改用其他服务做 `run` 或 `trial` 时，把 `--provider claude` 换成上表对应的服务、模型和强度参数。

一次跑完整卷可省略 `--max-calls`。在 `run` 时可选用调度器的 `--from`、`--through`、`--sections`、`--skip` 或 `--original`。续卷可沿用精选并加上所有有效属性，省略 `--attributes=all` 则使用默认精选。首次提交后继承模式固定。

```sh
python3 "$batch" run .scratch/loremark-analyze/my-series/v2 --provider claude --epub=my-volume-2.epub \
  --previous="$work/store" --previous-epub=my-volume-1.epub --attributes=all \
  --subscription-checked --max-calls 2
```

只复测一章时，`trial` 自动执行[单章对照](#单章对照)中的重放、导出、模型调用和提交。原卷只读，结果分别保存在新目录。两组之间请先核对余量。

```sh
src=.scratch/loremark-analyze/my-series/v3
python3 "$batch" trial "$src-A" --provider claude --source="$src" --epub=my-volume-3.epub \
  --section=section-004 --subscription-checked --max-calls 1
python3 "$batch" trial "$src-B" --provider claude --source="$src" --epub=my-volume-3.epub \
  --section=section-004 --attributes=all --subscription-checked --max-calls 1
```

### 日志和恢复

- `claude.jsonl`、`codex.jsonl` 或 `antigravity.jsonl` 记录用量、耗时、校验和进度。Claude 的总 token 加上缓存读写，`total_cost_usd` 是标价估算。Codex 用输入加输出，Antigravity 优先用返回的总量，避免重复加缓存和思考 token。实际扣费以账号为准。请求、回答、日志和草稿可能含原文，请留在本地。
- 默认不重试。校验失败后在原 `resume` 命令加 `--repairs 1 --max-calls 1` 可让模型根据错误修一次。非 JSON 回复需先检查对应的 `服务名-draft-*.txt`，把修正后的单个 JSON 对象保存为同目录的 `answer.json`。续跑会优先检查已有答案，其次是最新草稿。
- 超时（默认 1800 秒，可用 `--timeout` 调整）、登录检查失败、CLI 报错或检测到额度警告都会停止。确认原因和余量后再续跑。若未收到完整回复，续跑可能需要重新发送该章。不要同时用其他工具写同一目录。

## 查看进度和打包

把 `epub`、`work` 和 `store` 换成实际路径。以下示例假定模型放在工作目录里的 `store/`。

```sh
epub="my-book.epub"
work=".scratch/loremark-analyze/my-book"
store="$work/store"
dart run tool/story_update/offline.dart status --epub="$epub" --store="$store" --json
```

`status` 不写入文件。空目录或尚未创建的目录从零开始，有模型时会校验历史和 EPUB。章节进度只统计本卷，修订号、实体和记录总数包含继承的前情。实体按 ID 计数，记录包含已失效的历史记录。

- `kind` 保留应用分类。`main_text` 从正文中排除空节和按标题识别的 `bonus`，例如特典和番外。核对标题后仍可按 ID 选取其他章节。
- `processed` 已写入，`pending` 可以继续，`empty` 没有正文，`blocked` 无法可靠提取。`skipped` 位于已写入进度之前，需要另建模型才能补回。
- `next_section_id` 是下一节待处理或受阻的正篇。遇到 `next_blocked: true` 时先检查原因。末尾没有下一节，仍可能有跳过的章节。

逐章完成下文的 `export` 和 `apply` 后，选择一个位于 store 和 runs 目录外的新 ZIP 路径。

```sh
dart run tool/story_update/offline.dart pack --json \
  --epub="$epub" --store="$store" --output="$work/Story Map.zip"
```

`pack` 复用 App 的打包和导入校验，核对 EPUB、完整修订历史与最新模型哈希。它允许打包部分进度，拒绝覆盖已有文件和打包 2.1 系列模型。用同一份 EPUB 在 **Story Map → ⋯ → Load from file…** 导入，操作会替换这本书当前的地图。ZIP 包含章节原文和已有的运行资料，请妥善保管。

### 脚本调用

所有子命令支持 `--json`。单独读取标准输出中的一个 JSON 对象，Dart 自身可能向标准错误写启动信息。成功返回退出码 0 和 `ok: true`，失败返回退出码 1、`ok: false` 和 `error`。保留 `warnings` 和 `issues`，后者包含严重度、错误代码、路径及说明。回填后先看是否为 `status: committed`，带警告的成功结果也已写入，不要重复回填。

## 离线章节请求

单本书和系列的每一章都使用[离线更新提示词](update_story_offline_v1.txt)。`export` 把 `PRIOR_STORY_MODEL.records` 按类别写成七张表。每行按自己的表头读取，`null` 和嵌套列表各占一格。回答仍按输出 Schema 提交带 `payload` 和 `evidence` 的对象。

- **旧章引文采用方案 A**。更新第 3 章时，第 1、2 章的记录和变更都省略引文。本卷的失效记录、变更理由、旧称和疑点解答仍可作参考。只有 `current.active_record_ids` 里的记录能作为变更目标。
- **当章正文和引文校验保持完整**。新增事实和变更都须引用当章原文。助手逐章核对旧疑点，证据充分时提交 `resolve`。写属性时先检查已有标签，区分持续状态与一次性事件。
- **更新工具后重新导出待回填请求**。旧版请求和新提示词不匹配时，使用新的空目录重新导出、作答。已提交的章节可直接续跑。若要从头比较新版和旧版，给每卷指定新的工作目录和 store，续卷接同一轮生成的上一卷。

这些调整仅用于离线分析。完整引文仍保存在本地存档中，Ask 和 App 的联网章节请求保持原样。

## 准备第一卷

已经有对应的第一卷完整 store 时直接使用。只有 `story_model.json` 的只读副本缺少原文、修订和校验资料，无法接续。

如果只有合订本的完整 store，可以按顺序重放它开头的几章。下例取前两次修订，对应分卷版的 `section-002` 和 `section-003`。把 `$OMNIBUS_STORE` 设为合订本的 store 目录。工具逐段核对文字和段落 ID，转换证据的章节编号，按原来的引文检查设置重放，并逐次比对实体、记录、变化和当前状态。目标目录须为空或不存在。

```sh
dart run tool/story_update/replay_prefix.dart "$OMNIBUS_STORE" \
  终将成为你/epubs/1523_volume_01.epub .scratch/series/v1 \
  section-002 section-003
```

没有已有模型时也可以从单本书开始。按下节的方式逐章导出和回填，第一卷省略两个 `--previous` 相关参数。

## 开始第二卷

先看目录。每次明确选择一章，工具不会自动加入后记或特典。选择靠后的章节会跳过之前尚未加入的内容。章节分类仅供参考。

```sh
dart run tool/story_update/offline.dart list --epub=终将成为你/epubs/1523_volume_02.epub
```

确认书和卷序后，在第二卷**第一章**同时指定上一卷的 store 和 EPUB。两本书的 EPUB 语言标签须存在且一致。上一卷正文可能不全时会提示，仍可继续。

### 技能默认在开卷时让 AI 精选一次前情

使用 `loremark-analyze` 跨卷更新时，直接说「接着第一卷分析第二卷」即可。技能默认在导出新卷首章前做一次 AI 精选，后续章节复用结果。续跑已建图的卷时沿用开卷时的选择。

助手只看前卷已建图的有效记录、实体和来源章节。请求里没有新卷的书名或正文，也没有旧卷引文。使用云端助手时，前卷的已知剧情会进入云端会话。

开卷请求第 2 版将 `ACTIVE_HISTORY.records` 中的全部有效候选分为七张表。每行按本表的 `columns` 读取，空值占一格，列表也占一格。版本和提示词都参与生成 `selection_id`。旧版待回填请求需另选空目录重新导出并作答，已提交的存档可直接续跑。

```sh
cli=tool/story_update/offline.dart
selection=.scratch/series/my-selection-v2
chapter=.scratch/series/selected-chapter-002
books=(--previous=.scratch/series/v1 --previous-epub=终将成为你/epubs/1523_volume_01.epub
       --epub=终将成为你/epubs/1523_volume_02.epub --store=.scratch/series/v2-selected)
dart run "$cli" select --json "${books[@]}" --bundle="$selection"
```

把精选目录的 `request.txt` 单独交给新会话，让它按文件中的格式将结果写到同目录的 `answer.json`。AI 只返回请求标识和 ID 列表，选出核心实体、关键属性、关系和事件。`key_uncertainty_ids` 仍为必填列表，填 `[]` 即可。新开卷精选自动保留全部活跃疑点、有效名称、别名和身份关联，以及核心实体和已确认同一身份成员的有效属性。已提交首章的卷继续沿用原精选范围。相同 ID 去重，类别错误、记录失效、来源或目标变更都会阻止导出。

```sh
opening=("${books[@]}" --selection="$selection" --section=section-002 --bundle="$chapter")
dart run "$cli" export --json "${opening[@]}"
# 再把首章目录的 request.txt 交给另一个新会话，生成首章的 answer.json
dart run "$cli" apply --json "${opening[@]}" --answer="$chapter/answer.json"
```

首章导出结果中的 `candidate_count` 和 `selected_count` 分别是有效候选数和最终携带数。首章失败可复用精选目录重试，修改精选范围后须重新导出首章。首章提交成功才固定到 `seed.json`，之后 `status` 可查精选标识和开卷时的记录数。后续章节省略 `--selection` 和两个 `--previous` 参数。已被本卷替换、撤回或解答的旧记录会从请求中移除。

默认由 AI 点选非核心实体的属性。[精选提示词](../../assets/story_update/select_story_facts_v1.txt)引导助手为可能返场的人物、组织和地点保留能区分身份的线索。未选中的记录仍可通过 `inspect` 和离线 Ask 查询，下一卷也可以重新选中。

### 实验选项 · 补回全部有效属性

沿用同一份精选答案，在新卷首章的 `export` 和 `apply` 上都加 `--attributes=all`，同时保留 `--selection`。不要给 `select` 或后续章节加这个参数。这样人物、组织、地点都带入前卷全部仍有效的属性，事件和关系仍由 AI 精选。它不会复活已失效的记录，也不会改动已开卷的存档。比较同一章的两种输入可使用下文的[单章对照](#单章对照)。

### 可选的全量继承

对技能说「接着第一卷分析第二卷，这次全量继承」，即可跳过 AI 精选，每章携带前卷全部有效记录。直接运行 CLI 时，省略 `select` 步骤和 `--selection` 参数即可全量继承。

```sh
dart run tool/story_update/offline.dart export \
  --previous=.scratch/series/v1 --previous-epub=终将成为你/epubs/1523_volume_01.epub \
  --epub=终将成为你/epubs/1523_volume_02.epub --store=.scratch/series/v2 \
  --section=section-002 --bundle=.scratch/series/blind
```

让当前助手读取 `blind/request.txt`，其中包含指令、输出 JSON Schema、前情和当前章节。将单个 JSON 对象写到 `blind/answer.json`，不要加 Markdown 或外层包装。保留原始请求和 `manifest.json`。做盲测时，另外开一个没有对照答案的窗口，只给它 `request.txt`。

```sh
dart run tool/story_update/offline.dart apply \
  --previous=.scratch/series/v1 --previous-epub=终将成为你/epubs/1523_volume_01.epub \
  --epub=终将成为你/epubs/1523_volume_02.epub --store=.scratch/series/v2 \
  --section=section-002 --bundle=.scratch/series/blind \
  --answer=.scratch/series/blind/answer.json
```

回填会重新构造请求，核对原书、上下文、基线、提示词和格式，再执行应用的引文修复、严格引文检查、引用与历史校验。回答有错时，按终端报告修正回答文件，再次执行 `apply`。请求过期时应重新导出到新目录。校验通过只说明结构和引用满足规则，人物判断、事实含义和遗漏仍需对照原文检查。

首章写入成功后，第二卷的后续章节只传本卷的 `--epub`、`--store`、`--section`、新的 `--bundle`，回填时再加 `--answer`。第三卷首次更新时将第二卷指定为上一卷。每卷都可以在上一卷被移走后继续使用。

## 单章对照

用 `experiment.dart` 从一次历史分析中取出目标章开始时的进度，在独立目录导出新请求。适合检验新的提示词、阅读方式或前卷属性范围。源目录保留原有 `store/`（含修订、原文输入、提交来源和系列的 `seed.json`），使用精选的卷还需保留原 `selection/` 或调度器 `progress.json` 所指的精选目录。提供与当时一致的本卷 EPUB。无需让模型重读前文或重新做开卷精选。

工具只重放本卷目标章之前已提交的变更，校验结果与原章前快照一致后才导出。建议从使用默认精选的卷做对照。若原卷用的是全属性模式，历史变更可能依赖只在该模式可见的记录，普通精选组遇到这种情况会停止。源卷的精选请求、存档或试验参数发生变化时，请重新导出。

下面比较旧精选和补回全部有效属性。把前三个变量换成实际路径及**已分析过**的目标章，在仓库根目录的 Bash 或 zsh 中执行。每轮都创建新目录。普通单本或首卷的阅读对照省略 `--attributes=all`。

```sh
source_work=.scratch/loremark-analyze/my-series/v3
epub=my-volume-3.epub
section=section-004
run=$(mktemp -d .scratch/loremark-analyze/trial.XXXXXX)
common=(--json --source="$source_work" --epub="$epub" --section="$section")
experiment=tool/story_update/experiment.dart
helper=skills/loremark-analyze/scripts/bundle_helper.py
dart run "$experiment" export "${common[@]}" --output="$run/A"
dart run "$experiment" export "${common[@]}" --output="$run/B" --attributes=all
```

每组给一个独立的新会话。两组使用相同的模型、推理强度、提示词和阅读模式。只给子代理本组的 `request.txt`、目标 `answer.json` 路径、只读助手、页数和阅读规则。不要传入组别含义、历史答案、检查案例或后文。以下以 A 组为例。

```sh
bundle="$run/A/bundles/$section"
python3 "$helper" plan "$bundle/request.txt" --compact
python3 "$helper" read "$bundle/request.txt" --page=1 --compact
# 按相同设置读完 1 到 pages 的全部页面，核对页首和页尾，再生成 answer.json
python3 "$helper" check "$bundle/request.txt" "$bundle/answer.json"
dart run "$experiment" apply "${common[@]}" --output="$run/A"
```

B 组使用 `$run/B/bundles/$section`，通过预检后执行 `dart run "$experiment" apply "${common[@]}" --output="$run/B" --attributes=all`。导出和提交必须使用同一组参数。每组只在自己的实验目录提交一次。若要比较阅读方式，两组导出时都用相同的属性设置，只有一组在 `plan` 和所有 `read` 上省略 `--compact`。

等各组都完成后再复核。区分逐字重复、合理补充、漏更新、错误覆盖与事实遗漏。分别记录请求字符、展示字节、工具轮数、模型实际用量和警告。客户端没有提供的指标注明缺失，字符数不能代替 token。单章对照只检验固定起点的效果。要测连续影响，请用同组上章提交后的实验 store 继续逐章导出。

## 核对结果

```sh
dart run tool/story_update/offline.dart inspect --store=.scratch/series/v2 \
  --previous=.scratch/series/v1 --at=v1.section-003 --entity=c018
dart run tool/story_update/offline.dart inspect --store=.scratch/series/v2 --entity=c018
dart run tool/ask/run.dart --epub=终将成为你/epubs/1523_volume_02.epub \
  --store=.scratch/series/v2 --through=section-002 \
  --tool=get_entity --args='{"entity_id":"c018"}'
```

省略 `--entity` 会列出该时点已知的实体。省略 `--at` 会查到最新一章。`inspect --previous` 可对比上一卷是否已变，已保存的前情始终不自动刷新。若要更换前情，另建目标 store 重新更新本卷。系列模型只支持 Ask 的离线 `--tool` 查询。旧卷可以按章节回查事实，本卷还可按段落限制进度。

## 存储和成本

- 单本仍是 2.0。系列卷使用 2.1，当前应用界面不支持。移动模型时复制整个 store，包括 `seed.json`。不要只复制 `story_model.json`。
- 每卷的 `seed.json` 存放之前各卷的完整事实、变化、引文和来源，无需原 EPUB，未复制旧卷整章原文。旧章节用 `v1.`、`v2.` 等前缀区分，原始 href 仅用作来源信息。修订号跨卷连续，本卷的快照链在本卷开始。读取时校验前情哈希并拼合，写入时只保存本卷新增部分和全局当前状态。
- 更新请求保留本卷历史，省略旧章引文。前卷只保留有效记录、来源章节和实体，省略已失效记录和变化过程。启用精选后，开卷时仍需让助手看一次前卷全部有效记录，每章只附带精选范围内仍有效的前情。CLI 本身不调用 AI。

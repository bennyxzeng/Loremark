# Ask V5 本地试问与重放

在仓库根目录运行。Dart 按读点裁剪资料、执行查书操作和核对引文。Python 负责题目拆分、订阅 CLI、额度、保全和重放。每次模型调用都是独立的单轮请求，只发送当轮提示、问题、允许的历史和证据。不会给模型项目读取、联网、执行命令或自行调用其他工具的权限。

## 准备书目

用 [V5 建档工具](../story_v5/README.md) 生成的本地 `story.json`，或按阅读顺序列出的 `chapters` 原文输入。将书目保存到 `.scratch/loremark-v5/ask/sources.json`。以下是占位路径，可换成绝对路径或相对书目所在目录的路径。

```json
{
  "sample": {
    "story": "sample/story.json",
    "epub": "sample/vol-{volume}.epub",
    "xhtml": "EPUB/{section}.xhtml"
  },
  "raw": {
    "chapters": ["raw/v1.section-002.json", "raw/v2.section-002.json"],
    "volumes": [1, 2]
  }
}
```

- 每个键标识一套作品及版本。请先核实卷序、正文对应关系和阅读授权。`volumes` 默认允许从第一卷到本次读点卷，读点卷只到明确给出的完整段末。用整数列表限制卷范围时须包含当前卷。
- `chapters` 采用 V5 导出的章节 JSON。与 `story` 一起提供时只追加档案之后的新章，避免段号重叠。
- `epub` 与 `xhtml` 可一起省略。`{volume}` 取卷号，`{section}` 取 `section-002` 这样的字符串。原书未提供或页窗无法核准时使用已读原段。
- 工作目录含原文、原问、原答、逐次提示及用量，请使用单独的私有目录，保留原书和输入文件以供重放。不要把工作目录放入建档目录或提交进版本库。

## 先核对账户，再运行

Claude 用个人 Claude Code 订阅。先自行确认剩余额度及超额计费设置，CLI 回执中的标价不能当作实际扣费。Gemini 用 Antigravity 的 `agy`，可用 `agy models` 和 `agy usage` 查看。生成时禁用额外积分，任一额度窗口低于 2% 时暂停。固定选择以下模型和 `low`、`medium` 或 `high`，不自动切换。省略 `--effort` 时 Gemini 和 GPT 用 `medium`，Claude 用 `high`。Gemini 会检查所选档位是否在本机目录中。

- `claude-opus-5-6`、`claude-sonnet-5-6`、`claude-sonnet-5-5`
- `gemini-4-neon`、`gemini-helium`
- `gpt-` 开头的完整模型 ID 走 Codex CLI 的 ChatGPT 订阅。先用 `/status` 核对模型、额度和超额设置。指定当前订阅可用的模型与强度。只接受 ChatGPT 登录，不使用 API 密钥。

下面的 `run` 会实际发送作品片段。先选择允许发送的资料和这次运行的新请求上限。可用 `--dart=/path/to/dart` 指定 SDK。

```sh
ask=tool/ask_v5/run.py
root=.scratch/loremark-v5/ask
python3 "$ask" run "$root/one" --sources "$root/sources.json" \
  --book sample --section v1.section-002 --at p0008 --question '这句话是谁说的？' \
  --model gemini-4-neon --effort medium --subscription-checked --max-calls 7
```

### Codex 逐次试问

在上例中换一个工作目录，指定已确认的 GPT 模型，使用 `--max-calls 1`。每次只发送一条新请求，等待命令退出并检查 `status.json`。如果状态为 `paused` 且原因为 `Reached --max-calls.`，再按原命令续跑，同一问查书后的下一次回答也这样执行。出现额度警告、结果不明或 `stopped` 时先停下核实。

每次调用使用临时会话。一个进程按顺序完成请求、保存回执、核对结果、执行本地查书，再准备下一次调用。同一个仓库工作区中的所有 Ask V5 GPT 批次还共用一把进程锁，其他目录启动的第二个批次会在登录检查前退出。锁不覆盖独立启动的 Codex、其他工作区或建档程序，请勿同时运行。离线重放不启动 CLI。

`--persona A` 是默认的温润版本。`--persona B` 用较活泼的口吻。`--persona none` 完全省去人格模板、角色设定、语气和共读话术，只保留取证协议与所选答题规则。若只需最基本的原文、查书、作答与引用协议，可用 `--persona none --protocol pilot`。可选 `--pinyin FILE` 加载 [生成的拼音表](make_pinyin.py)，只从已读材料提取候选。比较不同模型、强度、人格或拼音开关时使用不同的工作目录。

默认的 `--protocol grounded` 要求模型核查说话人、动作时序、条件和称谓，明确把查找交给阅读器。遇到 CLI 自行调用工具的事件仍立即停机。新批次固定本次使用的人格、取证规则和附加指引的文件摘要。

复现实验可选以下取证指引。续跑须与清单里的模型、强度和协议一致。

| 协议 | 用途 |
|---|---|
| `pilot` | 最初试点。旧试点清单没有协议时，续跑也须指定此项 |
| `focused` | 第一轮公开集，强调优先回答当前疑问和控制篇幅 |
| `careful` | 核对信息来源、判断条件和故事顺序 |
| `guided` | 沿用 `careful`，每次可查书时再次说明只返回 JSON |
| `grounded` | 使用上述默认规则及每次查书时的格式提醒 |

加 `--review` 可在本轮第一次答复后，请同一模型根据现有原段再核对一次。程序先剔除草稿里无效的引用，然后附上草稿和已核准段号对应的原文。空间不足时省略重复原文。复核只接受定稿，不能再查书。每轮至多多用一次请求，仍受 7 次总上限及上下文预算约束。`result.json` 的 `review.status` 会记为 `reviewed` 或 `skipped_limit`。前者可在 `review.draft` 查看初稿，后者直接沿用首次答复。追问只继承实际返回给读者的答复。模型复核仍可能漏掉或引入错误。

## 本机公开题库

如果本机已有 `LAMS/v5/benchmarks/ask_eval_public.json` 及书目中对应的 `86`、`yaga` 两套输入，可以指定题号。程序只选当前问句和定位信息。题目编号、问法标签、评分参考、后续问句均不进入模型请求。每组自动按顺序提问，追问只继承本组同一问法的实际问答。没有专门噪声版追问时沿用标准追问。

```sh
python3 "$ask" run "$root/pilot" --sources "$root/sources.json" \
  --cases RY-05,R86-08:n,R86-18:n,RY-10 --model gemini-4-neon \
  --effort high --persona A --subscription-checked --max-calls 35
```

`--cases` 中普通题号用标准版，后缀 `:n` 选对应噪声版。也可选择整套 `standard`、`noisy` 或 `all`。代码只读取公开文件。公开题库和书籍均不随仓库分发。

## 核对结果、暂停恢复与离线重放

```sh
python3 "$ask" replay "$root/pilot"
```

中途停止的批次可用 `replay "$root/pilot" --through R86-08.noisy.1` 从头验到指定的完整回答。终点使用该轮目录名。结果会标明核对过的请求数和日志总数。此操作不改批次状态，也不会确认终点之后的请求。省略 `--through` 仍需整批完成。

- `manifest.json` 保存配置、文件摘要和提问顺序。`journal.json` 在每次发送前登记请求摘要。`status.json` 记录最近一次运行的状态、停止原因和本次新请求数。
- 每问有单独的目录，如 `R86-08.noisy.1`。`request-N.json` 是该次完整提示和预估。`receipt-N.json` 保留原答、回执、用时及可用的额度记录。`result.json` 中的 `answer` 为核对标记后的答复，`citations` 为原段，`tools` 为查书轨迹，`calls` 为逐次用量。引用通过定位检查后仍需人工核对是否支持对应结论。
- 每问最多 7 次请求，最后一次只允许作答。单次上下文上限为 100,000 tokens。Claude 计入 schema、8,192 余量和 10,000 生成上限。Gemini 和 Codex 预留 24,576 及 30,000 生成空间，Codex 另计输出 schema，后续同前缀可沿用实收输入加增量估算。生成预留不能替代服务端硬限制。回执会复核单轮模型标识、用量与上限。
- `Paused` 表示达到本次新请求上限或遇到额度限制。核对额度后，原样重跑 `run` 可接着进行，`--max-calls` 只计这一次新增的请求。已保存回执会先在本地重新处理。若 CLI 返回了完整答复并附额度警告，先存答复再暂停。
- `Stopped` 时先检查本地记录。缺失回执、截断、解析错误、模型或材料变化均会停机。不要删除待确认记录或把结果不明的请求当作未发送。仅在 CLI 明确确认尚未启动生成时，程序才会撤销那次登记。
- `replay` 不启动订阅 CLI，也不读取账户或发模型请求。使用原代码和输入逐次重算并核对请求、工具结果、引文和答复。重放时资料变更、回执损坏或试验未完成均会报错。

若一份完整回执含两个逐字相同的查找对象，解析器仍先停机。人工检查该回执，确认只有一次相同的查找意图后，可以在原命令上加 `--confirm-echo 回执内的sha256`。仅对已保存且核验通过的这份回执提取一次查找，原答保持不变。确认摘要随日志与结果保存，重放可独立复核。两个对象不一致、额外结构、回答正文、缺失或截断回执均不适用。

若完整回执中的一个查找对象结尾多出单个无关字符，可人工核实后加 `--confirm-lookup 回执内的sha256`。仅接受完整、无回答正文的查找对象和单个多余字符。其余异常不适用。

若完整回执直接返回了带段号的纯文本答复，人工核对整份内容后可在原命令上加 `--confirm-text 回执内的sha256`。仅将全文作为答复交给原有的引文核对流程。不会从中挑选句子、提取动作或代写内容。缺少段号、混有 JSON 或代码块时拒绝。以上确认都只用于指定的已有回执，恢复后会继续运行尚未发送的后续问题。

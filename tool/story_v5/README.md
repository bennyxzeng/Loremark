# LAMS V5 · 按阅读进度建立系列档案

实验入口为 [batch_v5.py](../../skills/loremark-batch/scripts/batch_v5.py)，在仓库根目录运行。支持 Claude Code 的个人订阅、Codex CLI 的 ChatGPT 订阅、OpenAI Responses API 的 `gpt-6.2-sol` 和 Antigravity CLI 的 Gemini Neon high。推理强度默认为 `high`。使用与手机端共用的 EPUB 段落提取器，独立建库。生成的系列档案可供 [Ask V5 后端](../ask_v5/README.md) 在指定读点查书和回答。手机端仍使用原有流程。

## 先用离线样例查看阅读边界

[《潮汐钟》](../../test/fixtures/story_v5/tide.json) 是一篇为回归测试编写的短篇，分成 14 个微型卷、51 段。样例保留了一次 Sol high 建档的实际结果。以下命令不需要密钥，不会发送请求。

```sh
sample=test/fixtures/story_v5/tide.json
dart tool/story_v5/inspect.dart "$sample" v14.section-001 p0004 --window
dart tool/story_v5/inspect.dart "$sample" v14.section-001 p0004 --scene=v1.section-001/p0001
dart tool/story_v5/inspect.dart "$sample" v14.section-001 p0005 E2
dart tool/story_v5/inspect.dart "$sample" v14.section-001 p0006 E2
```

先看旧线索能否定位第一卷，再比较最后两张人物卡。回到 p0004，已显示的新身份关系应再次消失。样例用于校验程序行为，语义仍需核对原文。例如末段只说找到办法，场景却把实施情况未知写成尚未实施。微型卷的长度也不足以代表长篇连载。

## 从 EPUB 开始

先用 [chapters.dart](chapters.dart) 查看目录，确定要处理哪些卷和章节。每个系列用一个全新的输入目录，按实际卷次填 `v1`、`v2` 等。默认导出提取器判定的正文，请核对输出中的标题、未选章节、图片和提取备注。也可用 `--sections=002,003` 指定章节。输入目录中的 JSON 文件均须为章节文件，名称与卷章编号一致。形如 `v1.section-001.json.txt` 的错误扩展名会在付费前报错。对应章节旁的 `.json.lock` 可以保留。只发送希望纳入本次分析的文件。

```sh
umask 077
mkdir -p .scratch/loremark-v5
project=$(mktemp -d .scratch/loremark-v5/book.XXXXXX)
batch=skills/loremark-batch/scripts/batch_v5.py
dart tool/story_v5/chapters.dart --epub="$epub1"
dart tool/story_v5/chapters.dart --epub="$epub1" --volume=v1 --out="$project/inputs"
dart tool/story_v5/chapters.dart --epub="$epub2" --volume=v2 --out="$project/inputs"
```

章节文件保留原来的 `schema_version: "4.0"`，确保已有 V5 批次校验输入时哈希一致。V5 档案仍使用 `version: 5`。已有 V5 章节文件和档案无需转换。

只运行获准接收这些原文的入口。每个批次使用独立工作目录，即使 Codex CLI 和 API 选用同一模型也要分开。续跑时重复原来的 `run` 命令，保持输入、服务、模型与推理强度一致。`--max-calls` 限制本次执行的新调用次数，正文片和额外纠正分别计数。

### Claude Code CLI · 个人订阅

先用 `claude auth status` 确认登录个人 claude.ai 订阅，核对[订阅余量和超额设置](https://claude.ai/settings/usage)，确认授权把选定原文和前情发送给 Claude。模型固定为 `claude-opus-5-6`，推理强度为 `high`，两项都可省略。

```sh
python3 "$batch" run "$project/work" --inputs="$project/inputs" \
  --provider=claude --subscription-checked --max-calls=20
```

每次发送前复查登录和客户端，拒绝 API Key、第三方服务和认证覆盖配置。通过标准输入把请求传给隔离的 `claude -p`，禁用常规工具和会话持久化，使用 `--json-schema` 和 `--max-turns 1`。Claude CLI 将结构化提交另记一轮，批处理按一次生成计数。V5 本地校验需要的纠正会另外占一次调用。

沿用 Opus 对照实验的预检方式，每次按完整请求和 Schema 的 UTF-8 字节数加 8,192 余量与 20,000 输出预留估算，纠正也计入全部原答和错误提示。只为生成进程设置 `CLAUDE_CODE_MAX_OUTPUT_TOKENS=20000`，收到答复后再次核对。预估或实收超过 100,000、实收超过预估、输出超过 20,000、截断或回执不完整时停止。

收到附带额度或速度告警的完整答复后会保存并停下。先确认余量和超额设置，再用原命令续跑。程序不自动放行额外消费，也无法阻止账户已启用的超额扣费。CLI 不接受 `--max-usd`、`--api-billing-checked` 或 Gemini 的等待参数。

旧对照脚本使用 `contract.json` 和 `received.json`，保留原目录和原校验脚本。正式批次使用新目录中的 `batch.json` 和 `reply.json`，支持下方的 `replay --report`。不要在旧实验目录里直接续跑。

### Codex CLI · ChatGPT 订阅

先用 `codex login status` 确认 ChatGPT 登录，在 Codex 中用 `/status` 核对可用额度，并检查账户的超额消费设置。明确指定订阅可用的 `--model`。下面以 Sol high 为例，授权范围应覆盖原文和检索出的前情。

```sh
python3 "$batch" run "$project/work" --inputs="$project/inputs" \
  --provider=codex --subscription-checked --model=gpt-6.2-sol \
  --effort=high --max-calls=20
```

每片串行启动一次 `codex exec --json --ephemeral`。在临时目录中通过标准输入传正文和前情，通过 `--output-schema` 单独传 V5 Schema。使用只读沙盒，关闭工具和子代理，只接收单轮的唯一最终答复。日志中的模型和推理强度是请求参数，CLI 未必返回服务端实际设置。

程序在发送前检查登录方式和客户端，拒绝 API Key 登录、常见密钥或服务地址覆盖、`--api-billing-checked` 及 `--max-usd`。不会读取仓库的 API 密钥或回退到 API。登录状态无法识别两个 ChatGPT 账号之间的切换。`--subscription-checked` 表示已人工核对余量与超额设置，不能阻止账户已启用的额外消费。收到附带额度警告的完整答复时先保存再停止。重新核对后用原命令续跑，复用已保存的答复。Codex 不使用 Gemini 的自动配额检查和等待选项。

### OpenAI API

```sh
python3 skills/loremark-batch/scripts/openai_api.py
```

这条命令只检查环境变量或仓库根目录 `.env` 中是否配置了 `OPENAI_API_KEY`，不会测试权限和余额。使用 API 会将原文和选中的前情发送给 OpenAI，按项目计费。确认授权、额度和范围后再运行。以下示例最多发起 20 个新请求，当前工作目录预算为 5 美元。

```sh
python3 "$batch" run "$project/work" --inputs="$project/inputs" \
  --provider=openai --api-billing-checked --model=gpt-6.2-sol --effort=high \
  --max-calls=20 --max-usd=5
```

- `Paused` 表示在新请求前达到限制。再次运行同一条命令即可续跑，调用上限按本次执行计算，金额上限按工作目录累计，已成功保存的答复会重新校验并复用。金额不足时只在已有授权内调整预算。
- V5 的正文和前情逐次变化，下一片不会接着同一 API 会话发送。新建 Sol 批次用 [explicit 模式](https://developers.openai.com/api/docs/guides/prompt-caching)，不设置缓存断点，避免把整片一次性正文写入缓存。`batch.json` 记录此设置，旧批次恢复时保留原来的默认策略。程序仍按保守单价留足预算。缓存不参与本地记忆或断点恢复。
- `--max-usd` 指定当前工作目录的累计美元上限，须大于 0 且不超过 100。首次运行或旧目录未保存上限时必须明确指定。续跑时省略此参数会沿用最近一次保存的上限，只有显式传入新金额才会调整。根据 [Sol 标准短上下文价格](https://developers.openai.com/api/docs/models/gpt-6.2-sol)对输入统一按每百万 2.50 美元估算，输出含推理按每百万 10 美元估算。发送前为本次输入和全部输出预留费用。折扣、附加费、其他目录的消费和赠金余额以账户为准。变更服务或计费时先核实单价。
- `Complete` 后得到 `work/story.json`。保留完整工作目录，原文、模型原答、提示、回执与错误记录都属私有数据。只拿走最终文件可查询或接下一卷，不能验证整个批次的模型回执。
- 需要接新卷时，在新的输入目录中只放后续章节，用新的工作目录执行 `run`，额外传入 `--base="$project/work/story.json"`。程序固定并校验前卷副本，恢复编号、场景和记忆。新输入须晚于已有末章，或从同章紧接着的下一段继续。调用计数和金额仅针对新工作目录。请自行核实同一作品、卷序和遗漏章节。
- 答复的 `at` 和 `end` 使用原段号，如 `p0008`。如果模型照用了前情中的出处格式 `v1.section-002/p0008` 或片段编号格式 `v1.section-002.p0008`，仅当卷章精确相同才去掉前缀。仍须处在本片内，并逐字核对称呼和引文。原答保持不变。
- 发生拒答、截断、用量缺失、网络结果不明、回执损坏或二次校验失败时停机。检查对应 `calls/<片段>/` 和可能存在的 `engine-error.json`。服务端返回可识别的拒答、截断或未完成响应时，`stopped.json` 保留原因、已返回的用量和请求标识，不采纳部分答案。网络结果不明时可能只有 `request.json`。两种情况均不会自动重发。不要删除未决调用标记或改写原答。先核对服务端用量，确认失败原因。修改提示词、检索算法或模型后应使用新的工作目录，旧批次须用原代码回放。

### Antigravity CLI · Gemini Neon high

用 `agy login --status`、`agy models` 和 `agy usage` 在本机确认 Google 订阅、模型与可用额度。确认授权的章节和调用次数后运行。这里的 `work` 须为空，或是同一批次之前留下的目录。与 Sol 对照时请为两者各建一个工作目录。

```sh
python3 "$batch" run "$project/work" --inputs="$project/inputs" \
  --provider=antigravity --subscription-checked --model=gemini-4-neon \
  --effort=high --max-calls=20
```

每片只创建一个临时、无工具的阅读会话，走已登录的 CLI。只把选中的正文和前情送往 Google。每次调用关闭额外积分选项，保持账户设置。提示开头附上与 Sol 一致的 JSON Schema，由本地程序校验。不能传 OpenAI 的计费选项或 `--max-usd`。

每次新发正文或纠正前用 `agy usage --json` 检查 Gemini 配额。任一周期剩余不足 2% 时先暂停，留出单轮余量。这是本地保护值，不能保证服务商一定接受请求。无法读取配额时也会在发送前停下。若 CLI 随完整答复返回用量提示，先保存回答再暂停。核对配额恢复后可用原命令续跑。只执行离线回放无需查询账户。

长跑可以在上述 `run` 命令加 `--wait-for-5h-reset`。仅当五小时配额单独不足、订阅明确给出未来五小时内的恢复时间时，当前进程等到该时间再加五秒，重新核对登录、客户端和全部配额。每个待发请求最多等一次。复查仍不足、周额度不足或时间不明时暂停。等待不计调用，不建立待发记录，不重试结果不明的请求，也不提高 `--max-calls`。保持进程运行，退出后可用原命令续跑。默认行为仍是暂停。

### 订阅 CLI 的用量和恢复

运行中如遇 CLI 更新或可检测的登录状态改变，发送前的身份检查会中止本批。程序只清理本次已确定未发出的标记。核对安装与登录后可用原命令继续。生成命令启动后遇到错误，仍保留标记，结果不明时不自动重发。

Codex 和 Neon 没有在服务端强制执行本地输出预留。发送前按正文、前情、提示及 Schema 的 UTF-8 字节数估算，另留 24,576 给 CLI 包装和 30,000 给生成。纠正时，完全相同的前缀还可按已知输入加新增字节和 4,096 余量估算，Codex 始终另计 Schema 文件字节数。预估超过 100,000 即停止。每个回答都检查模型参数、单轮、输入、含思考的输出和总量。实收超出预估或 100,000 会停止入库。需要在发送时设定生成上限的批次应选用支持此参数的服务。

## 离线检查和读取

```sh
python3 "$batch" replay "$project/work" --report
story="$project/work/story.json"
dart tool/story_v5/inspect.dart "$story" v2.section-002 p0020
dart tool/story_v5/inspect.dart "$story" v2.section-002 p0020 E1
dart tool/story_v5/inspect.dart "$story" v2.section-002 p0020 --card=E1
dart tool/story_v5/inspect.dart "$story" v2.section-002 p0020 --source
dart tool/story_v5/inspect.dart "$story" v2.section-002 p0020 --window
```

使用实际卷、章节、段号和人物编号。回放按顺序重算请求、核对输入和回执哈希、重新生成档案并逐字节比较，完全离线。回放通过只能证明可复现。

`--report` 分别列出整批 `total`、每卷 `volumes`、每章 `sections` 和单次请求 `requests`。例如查 `sections["v2.section-003"]` 可以看到这一章所有正文片与额外纠正的合计。续建只统计当前工作目录。

- `calls` 等于正文片数 `passages` 加自动纠正次数 `corrections`。`total_tokens` 含缓存输入和推理输出。缺少推理细分时报告空值。
- `max_request_tokens` 是单次输入加输出的实收峰值。OpenAI API 的 `max_preflight_bound` 含完整输出预留。订阅 CLI 的 `max_preflight_estimate` 是估算，另报 `quota_warnings`。整章累计用量可以高于单次窗口。
- Claude 的 `input_tokens` 合计普通输入、缓存读取和缓存写入。报告中的 `cached_input_tokens` 和 `cache_write_input_tokens` 已包含在该合计里。`cli_list_usd` 来自 Claude CLI 的标价，仅供对照，实际扣款以订阅账户为准。
- OpenAI API 的 `usd_standard_estimate` 按每百万 tokens 的普通输入 2 美元、缓存读取 0.10 美元、30 分钟写入 2.50 美元、含推理输出 10 美元估算。读取和写入都包含在输入里。[缓存计量规则](https://developers.openai.com/api/docs/guides/prompt-caching)有示例。若回执提供写入量，报告列出 `cache_write_input_tokens` 和提供此项的 `calls_with_write_counts`。缺写入量的请求按普通输入计未命中部分，会低估发生写入的费用。V5 不要求 12 小时存留。若回执显示长期写入，程序停止以核查价格。`usd_upper_estimate` 将全部输入按 30 分钟写入计算。两项都包括纠正，以实际账单为准。

`inspect` 默认返回截至指定段的可见称呼、同一身份关联、场景和变化。提供实体编号时仅返回该身份组的记录。`--source` 读取该章截至该段的原文。身份、旧称、角色认知和故事时间要分开看。人物卡按阅读顺序列出有时期和来源的变化，后读到的回忆不会覆盖先前读到的后事。

## 逐页查看人物卡

直接给 `E1` 会导出完整的已读人物卡，大小随卷数增长。用 `--card=E1` 查看最近的一页，输出的 JSON 最多 13,000 个 UTF-8 字节。分页完全在本机进行，不会修改档案或增加建档调用。

- `records` 按正文位置从新到旧排列，场景按末段排序，其他记录按出处排序。每行的 `table` 标明来自哪一张表。倒叙依然保留原来的时期和时序。
- `next` 为下一页起点。例如返回 28 时，下一次用 `--card=E1:28`。返回 `null` 表示已到最早的记录。翻页时沿用同一份档案、同一个阅读位置和编号。这样可以保留已经揭晓的身份连接。改变阅读进度后从第一页重新查。
- 极长的单条记录若连空页也放不下，只返回标有 `source_only` 的出处，避免截断句意。用 `--scene=卷章/段号` 读原场景，或用完整导出查看模型原记录。普通场景行的段号可用 `start`，其余行用 `at`。

完整导出用于本地查阅。若将来把选中的页面或原段交给模型，还需要按整个请求计算预算。

## 读到片中时

`--window` 离线返回 `background` 与 `paragraphs`。前者从读完的片中检索，最多 13,000 字节。后者只含当前片开头到指定段的原文，最多 14,000 字节。片中不会使用本片的任何模型标注，包括提前标在某段的身份判断。若指定段恰好位于片末，`passage_complete` 为真，此时可以看到本片的场景、人物与变化。检索重复原句时只查更早的片段，避免当前正文把旧出处挤掉。它给将来的 Ask 提供带出处的阅读材料，无须额外的模型调用。选出的旧场可能漏掉重要证据，仍可按原段号回查。

前情中每个场景和变化的第一项都是 `卷章/段号`。原样传给 `--scene` 可以打开对应场景的原文。保留当前阅读进度作为前两个位置参数，程序会拒绝打开未读完片段的场景。返回的段落字典最多 14,000 字节。相比之下，`--source` 导出该章截至进度的全部已读段落，可能很大。

人物卡的 `names`、`links` 和 `changes` 也有出处。把任一已显示记录的 `section` 和 `at` 拼成 `卷章/段号` 即可回查。比如某人只在照片里被提及，参与者名单和卡片概括可能都没有记下发型。片中先看 `--window` 里的已读原文，片末可从姓名出处用 `--scene` 找到描述。姓名相同的两个人要分别核对。这个入口提供材料，仍需问答端判断哪一段与问题有关。

```sh
dart tool/story_v5/inspect.dart "$story" v2.section-002 p0020 --scene=v1.section-002/p0008
```

普通离线投影到片末才展示本片的全部标注，包括名字和身份连接。即使看到原文中已经出现的姓名，系统为它新建第二张同名人物卡也可能提前暴露冒名情节。需要一张恰好写到当前段的人物卡时，可在新目录中生成独立副本。以下第一步完全离线，丢弃看过后文的整份答复，包括本片的身份关联。若恰在片末，直接得到 `story.json`。否则得到之前的 `base.json` 和 `inputs/` 中本片已读的原段。这个小文件也可以直接用作回查材料。

```sh
cut="$project/at-v2-002-p0020"
dart tool/story_v5/inspect.dart "$story" v2.section-002 p0020 --prefix="$cut"
```

只有确实需要即时概括且已授权付费时，才运行下面这步。用同一协议重读这部分，正常一次，校验失败最多再纠正一次。整本批处理不会自动为每段做这件事。

```sh
if [ -d "$cut/inputs" ]; then
  python3 "$batch" run "$cut/work" --base="$cut/base.json" --inputs="$cut/inputs" \
    --provider=openai --api-billing-checked --max-calls=2 --max-usd=1
  dart tool/story_v5/inspect.dart "$cut/work/story.json" v2.section-002 p0020
fi
```

不要把副本的记录拼回整书档案。两次抽取可能分配不同的新编号，也可能对同一句话做出不同判断。请在副本里重新查找新人物。继续阅读时仍以整书档案为准。

## 实现边界

1. [切分](../../lib/story_v5/passage.dart)按段号顺序打包，编码后的正文每次最多 14,000 字节，优先利用分隔符。段号保持不变，正文不截断。单段过大、缺段、空章会在首个请求前报错。
2. [召回](../../lib/story_v5/memory.dart)只看已提交记录。名册、近期场景、相关旧场景、人物变化和上段末尾共用不超过 13,000 字节的背景。名册先为每个入选对象装入至多八个本片命中的称呼与首称，其余位置可补旧别名。若这轮匹配和首称超过八项，全表另共享 400 字节补缺，仍在 13,000 字节内。旧场景按概括里的相邻字对匹配，用两个字各自出现过的场景数降低常用词的权重。正文重现一个至少两字、只属于同一编号组的称呼时，如果此人过去只参与过一场，就提高那场的匹配分。正文命中的多字称呼经规范化后，如果只对应两个已知身份组且双方都在名册中，就优先选取两者之间提到该称呼的最新一条「身份职责」记录。每对最多优先一条，不区分主客方向或别名顺序。优先记录先用其他部分的空余字节，仍受前情总上限约束。身份仍需正文确认。遇到原句复现时，最多优先选取一个命中原段的旧场景，仅传概括和位置。即便双方都出场，关系仍参与筛选。没有递归展开、全系列名单或额外卷末摘要请求。
3. [生成和校验](engine.dart)每片一次。程序按 UTF-8 字节保守估计完整输入和 Schema，另加 4,096 余量与 20,000 输出预留，总数不得超过 100,000。OpenAI API 客户端禁用自动截断，按回执再查实际用量。三种订阅 CLI 另做上文所述的预检和实收核对。只有完整答复被本地格式、引用或范围校验拒绝时，允许携原答和错误单独纠正一次，同样受限并单独计量。该界限约束单次上下文，本地存储、检索耗时、全书请求数与总费用仍可随书长增长。
4. [记录和回退](../../lib/story_v5/ledger.dart)由程序分配稳定编号并推导连续场景范围。模型只提交称呼、身份连接、场景和重要变化。证据段标明出处。整片读完之前，任何看过本片后文的模型判断都不能对读者生效。回退时从已完成的片重建身份组。片中仍可查看前情、旧人物卡和已读原文。原始档案含后文，不得直接用于面向读者的界面或问答。程序无法单凭逐字命中证明身份、情节和因果正确。
5. 场景保留人物、起止段与概括。影响剧情的数字要连同对象记录。普通物品数量、服饰、陈设、原话等由未来的 Ask 在读者边界内回查原段。当前只提供导航和原文接口。

## 旧版归档

V3 和 V4 的源码、提示词、命令行指南与测试保存在提交 `757a58c`（本地标签 `archive/lams-v3-v4`）。如需复查旧版，在独立工作树中查看对应版本的指南，保留原始批次目录。回放特定批次时以当时的代码版本为准。V5 不能直接续跑 V3 或 V4 存档。

```sh
git worktree add --detach ../Loremark-lams-archive 757a58c
```

## 回归测试

```sh
flutter test --no-pub test/story_v5
python3 -m unittest discover -s test/story_v5 -p '*_test.py'
dart analyze lib/story_v5 tool/story_v5 test/story_v5
```

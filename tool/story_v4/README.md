# V4 本地故事时间轴、人物卡与章节背景

新建系列可使用 [LAMS V5](../story_v5/README.md)。下文说明 V4 实验协议和历史批次的回放方法。

`timeline.dart` 用手写事件验证故事时间、段落可见性和人物卡。`series_bundle.dart` 导出章前背景和初稿请求，试合并模拟回答，并按卷导出和提交交接。`chapters.dart` 从 EPUB 取出章节原文，见[从 EPUB 取章节](#从-epub-取章节)。下文的 Dart 命令在本地运行，不调用模型，也无需 V3 旧档。除 `chapters.dart` 外只接受 `schema_version: "4.0"` 的输入。

## 运行示例

在仓库根目录执行。示例使用[虚构的四章故事](../../test/fixtures/story_v4/timeline.json)，原文和事件都在文件中。

```sh
cli=tool/story_v4/timeline.dart
work=$(mktemp -d)
archive="$work/timeline.json"
dart "$cli" build --input=test/fixtures/story_v4/timeline.json --out="$archive"
dart "$cli" inspect --input="$archive" --entity=c001 --at=v2.section-001:p0001
dart "$cli" inspect --input="$archive" --entity=c001 --at=v2.section-001:p0002
dart "$cli" inspect --input="$archive" --entity=c001 --history
dart "$cli" replay --input="$archive"
flutter test --no-pub test/story_v4
```

| 阅读位置 | 小岚的职务 | 小岚的安危 |
| --- | --- | --- |
| 第一卷 002 第 2 段 | 船长 [远洋] | 未知（风暴） [远洋] |
| 第二卷 001 第 1 段 | 船长 [远洋]、领航员 [船厂] | 未知（风暴） [远洋]、存活 [船厂] |
| 第二卷 001 第 2 段 | 船长 [远洋] | 未知（风暴） [远洋] |
| 第二卷 002 第 1 段 | 船长 [远洋] | 未知（风暴） [远洋] |
| 第二卷 002 第 2 段 | 船长 [远洋] | 存活 [远洋] |

第二卷 001 第 2 段才确认船厂在远洋之前。回退一段会恢复并列状态。第二卷 002 开头梦中的学徒经历只在历史中可查。

- `build` 逐章校验，在全部通过后写入一个新文件，保留原始章节、带稳定 ID 的追加日志和校验值。输出路径已存在时拒绝覆盖。归档含原文，请放在私有目录。
- `inspect` 只返回指定位置已知的事实。省略段号表示章末，省略 `--at` 表示最后一章末。省略 `--entity` 查询整个快照。指定实体时，`card` 现场计算只读 `display_name`（优先当前活跃主名，主名未揭晓前取最早可见别名，未出场为 `null`），`card.state_slots` 逐项标注 `era_id` 和 `era_label`。加 `--history` 查看全部已读记录及原文依据，包含已失效记录、回忆和非现实经历。
- `replay` 用归档内的原始章节重新合并，比较完整日志和最终快照。回放一致只说明结果可重复。原文是否支持所填含义仍需单独核查。

## 输入和复核

每章有 `section_id`、段号到原文的 `paragraphs` 和 `draft`。各表可省略，行字段见 [series_validation.dart](../../lib/story_v4/series_validation.dart)。除实体行外，每条记录用 `evidence` 给出一到两组段号与连续短引。默认明文断言，转述要标说话人。新实体需在整章提供主名和辨识标签，章中允许先凭更早可见的 `aliases` 露面，待主名揭晓后再自动切换。该实体的其他记录如果写出了尚未揭晓的主名，会等主名揭晓后再显示。场次 `hooks` 和关系 `label` 中的晚出别名同样处理，其余文字中的晚出别名仍送复核改写。

1. 新时期在 `eras` 中使用本章临时名、非剧透短标签和证据。系统分配 `e001` 等编号，编号只用于引用。已知时期用稳定 ID 复用。补充先后依据时，仅写时期 ID、`after` 或 `before` 数组和本章证据。顺叙章可写 `eras: []`。
2. 第一段主线需要明确时期。首章只有一个新时期时可自动选定。后续章节默认继承上一章的章级 `era_id`。场次覆盖章默认，记录可覆盖场次。仅 `current` 事实自动继承章默认 `era_id`；`flashback`、`hypothetical`、`future`、`unknown` 在自身和所在场次均未指定时期时保持 `era_id: null`。按引文所在段落匹配场次，存在相互矛盾的归属时应拆分或明确标注。回忆用 `temporal_context: "flashback"`，梦境和假设用 `"hypothetical"`。普通倒叙章节仍用 `"current"` 表示该时期确实发生的事。
3. 每个身份组、状态格、说话人分别比较时期。同一时期按阅读位置推进，先后未明时保留多个值。明确的生死悬念直接写入 `vital_status`。确认脱险后再写存活。身份合并须有明文 `identity_links` 和 `reveal_paragraph_id`。
4. 命令退出码 2 表示需要复核，查看输出的 `review`。成环边、逆序替换、弱证据覆盖和同段冲突需要修正输入。同章同一时期内，后段安危更新可能影响前段约定时，会列出 `related_open`。用有依据的 `resolve` 关闭场次或 `retract` 撤销目标、约定。确认保留时，把返回的 `key` 放入该章与 `draft` 同级的 `keep_open` 数组。修正后重新建档。程序不会因一人遇险直接关闭整场。

## 10-2 章前请求与离线校验

接着上例运行。这里从完整归档取第二卷 002 的原文，并且只用此前章节组装背景。模型输入看不到这一章的手写答案或之后的日志。

```sh
bundle=tool/story_v4/series_bundle.dart
dart "$bundle" export --archive="$archive" --section=v2.section-002 --out="$work/rescue"
dart "$bundle" check --archive="$archive" --section=v2.section-002 --out="$work/rescue" --answer=test/fixtures/story_v4/rescue_answer.json
```

- `request.txt` 是完整提示词、回答表头、紧凑背景与本章全部段落。示例的出场卡显示远洋船长和未知（风暴）。模拟回答中的梦境只进历史，第二段确认获救才把安危改回存活。
- `schema.json` 是本章回答的 JSON Schema。回答的每行写成带字段名的对象，示例见 [rescue_answer.json](../../test/fixtures/story_v4/rescue_answer.json)。字段表、Schema 和解码器共用 [chapterColumns](../../lib/story_v4/compact_codec.dart)。章前背景仍是按位置排列的紧凑数组。各家接收 Schema 的方式见[回答格式](#回答格式)。按 [初稿说明](../../assets/story_v4/update_chapter_v4.txt) 记录实体、身份、状态、核心特征、关系和自然场次。生死悬念直接更新 `vital_status`。
- `manifest.json` 仅供本地诊断。含实际可引用的 `visible_ids`、候选来源和评分、显示表或省略理由、失效提要依据、降载顺序、各表及完整请求的 UTF-8 字节。行大小不含分隔符，卡上标签属于卡的一部分，计算总量用 `selected_bytes`。不要把清单作为模型输入。
- `export` 要求新的输出目录。文件含小说原文和档案，请用私有目录。`check` 用同一套参数重建请求并比对这三个文件，再根据重新算出的权限和原文试合并。校验通过返回章节日志校验值，需复核返回退出码 2，格式、权限或窗口错误返回 1。不会向原归档追加章节或调用模型。

也可以用 `--chapter=NEXT.json` 代替 `--section`，直接给出下一章原文。首章可省略 `--archive`。例如在上面的四章之后读新一卷。

```json
{"schema_version":"4.0","section_id":"v3.section-001","paragraphs":{"p0001":"小岚收起了海图。"}}
```

### 从 EPUB 取章节

不要手写或临时转换上面的章节文件。先列出目录，再按卷号取出需要的章节。

```sh
chapters=tool/story_v4/chapters.dart
dart "$chapters" --epub="$epub"
dart "$chapters" --epub="$epub" --volume=v1 --sections=003,004 --out="$inputs"
```

- 第一条命令只列目录，标出正文、特典、插图和无法读取的章节。第二条写出 `v1.section-003.json` 等文件，返回路径、段数、正文字节，以及略去的图片和取文提示。
- 省略 `--sections` 时取本卷全部正篇，跳过插图、后记和特典。章节号以目录为准，可能与纸书章号不同。
- 取文规则与 V3 相同，段号也一致。文件含小说原文，请放在 `.scratch/` 下的私有目录。
- 重复执行时保留相同的文件。目标位置已有不同内容时报错，整批都不写入。

### 提要和关键经历的输入

`--memory=HANDOFFS.json` 可选。建议使用下文 10-3 的交接归档。普通章导出与校验也兼容以下 10-2 手写夹具，按卷末请求校验后仅用于测试。以下示例可用于读第二卷 001，第二卷后续章节中依据失效会撤掉整条提要。

```json
{
  "schema_version": "4.0",
  "handoffs": [{
    "section_id": "v1.section-002",
    "macro_situation": [],
    "core_cast_anchors": [
      {"text":"小岚是远洋船长。","supporting_record_ids":["f000005"]},
      {"text":"风暴后小岚下落不明。","supporting_record_ids":["f000006"]}
    ],
    "active_commitments": [],
    "key_experiences": []
  }]
}
```

只接受已读卷末位置的交接。提要取上一卷，按当前有效记录、场次关闭和身份变化筛选，依据留在本地。普通章无需标注关键经历。只为直接出场人物挑选，每个身份组最多 3 条，已展示的场次或状态不重复发。需要统一复核及提交时请使用下文 10-4 的 `advance`。

### 召回和大小控制

1. 仅在章前快照建索引。全量列出已知时期，保留上一章场次，跨卷开头只带上一卷最后两场收尾戏。卷内列最近两章的状态变更和身份信息。明确点名的实体有完整出场卡和带时期的状态，间接提及和相似姓名只给名册。所属组织只追一步，不沿成员关系继续展开。
2. [StoryIndex.search](../../lib/story_v4/story_matching.dart) 对已读场次摘要、钩子和关系用双字词块做 IDF 排序。姓名本身不计事件分，具体词、同场人物组合和钩子可提高排名。历史场次和单方事件关系各取最多 5 条，本卷近三章相关的未完场次、单方新关系单独考虑。命中的旧场次可带出对应的历史状态。词面完全不同的呼应仍可能漏掉。
3. `--soft-bytes=45000` 是暂定的背景观察线，允许调整。超过时先把一般历史检索从 5 条减到 2 条并收起额外经历，再移除跨卷旧未完场次，最后收起单方次要关系。每步重算名册和权限。仅剩必要内容时允许超过软线。
4. `--max-request-bytes=N` 可给完整请求另设硬上限。模型集成可通过 [chapterRequest](../../lib/story_v4/chapter_request.dart) 的 `fitsWindow` 加做分词检查。降载后仍放不下就停止导出，不截断正文。

用 `flutter test --no-pub --dart-define=SAVE_V4_CALIBRATION=true test/story_v4/context_calibration_test.dart` 复测 14 卷合成压力样本，逐卷数据写入本地 `.scratch/loremark-v3/context-v4-calibration.json`。

## 10-3 卷末交接与长期记忆

接着上例，用[第一卷](../../test/fixtures/story_v4/briefing_v1.json)和[第二卷](../../test/fixtures/story_v4/briefing_v2.json)的模拟回答走完两次交接。每份新归档都带上旧版本，不覆盖已有文件。以下操作不调用模型。

```sh
bundle=tool/story_v4/series_bundle.dart
fixtures=test/fixtures/story_v4
dart "$bundle" export-briefing --archive="$archive" --volume=v1 --out="$work/end1"
dart "$bundle" commit-briefing --archive="$archive" --volume=v1 --out="$work/end1" --answer="$fixtures/briefing_v1.json" --save="$work/m1.json"
dart "$bundle" export-briefing --archive="$archive" --volume=v2 --memory="$work/m1.json" --out="$work/end2"
dart "$bundle" commit-briefing --archive="$archive" --volume=v2 --memory="$work/m1.json" --out="$work/end2" --answer="$fixtures/briefing_v2.json" --save="$work/m2.json"
dart "$bundle" export --archive="$archive" --memory="$work/m2.json" --section=v2.section-002 --out="$work/before-rescue"
dart "$cli" inspect --input="$archive" --memory="$work/m2.json" --at=v1.section-002:p0001 --entity=c001
dart "$cli" inspect --input="$archive" --memory="$work/m2.json" --at=v1.section-002:p0002 --entity=c001
dart "$cli" inspect --input="$archive" --memory="$work/m2.json" --at=v2.section-002:p0002
dart "$cli" replay --input="$archive" --memory="$work/m2.json"
```

- 第一卷 002 第 1 段已知小岚是船长。第 2 段才读到卷末，人物卡上的 `key_experiences` 才显示这次任职。第二卷 002 章前仍显示未知（风暴）。读完该章后，`effective_briefing` 里保留职务，安危改为已获救。用 `m1.json` 看同一位置，可以看到旧安危条已撤下。
- 交接时指定已处理完的卷。程序以归档中该卷最后一章的最后一段为界。`coverage` 只列出实际处理的章，不能证明整本书已读完。`manifest.json` 记录原文、章节日志与前序交接的基线哈希、可引用 ID 和 UTF-8 字节。补读遗漏章节或修改已读原文后需从受影响的卷重建，追加后卷不影响已交接部分。
- `request.txt` 和 `schema.json` 用于一次卷末整理。[提示词](../../assets/story_v4/update_briefing_v4.txt)后面只有上卷原提要、本卷增量、场次清单和主要角色状态卡。旧条目中的 `invalid` 将失效依据指向替代记录，空数组表示没有直接替代。历史场次和历次关键经历不会递归展开。
- 三板块条目各带至少一个有效依据。正文按 Dart `runes` 合计不超过 3,000 字。超过 1,800 字、30 条或单条超过 3 个依据会记录在 `stats.observations`，不截断。关键经历只存人物和记录 ID，不计入字数。卷内由程序按段重建，任一依据失效就撤下整条，旧版本原样保留。
- `commit-briefing` 用相同参数重建并核对导出内容。格式、权限、字数、基线或明显安危矛盾出错时立即退出，自动重试 0 次。导出目录保留请求，`rejected-*/answer.raw` 和 `error.json` 保留原答与原因。安危检查只识别部分明确措辞，不能代替语义复核。
- `replay` 从原文和章稿重新合并，逐卷重建增量输入、校验回答，比较交接前后有效提要、依据、经历及时间轴快照的哈希。结果相同只表明回放一致。

### 补标和配角回归

补标的旧场次若未在上卷有效依据中列出，可在导出和提交时都给出 `--backfill=f000123,f000456`。这只授权用已读、有效的旧场次 ID 标记经历，不提供旧戏正文或新的提要依据。人物必须在本次请求里可见并参与过该场戏。标记在补标卷末才生效，跨身份展示还需等到身份揭晓。原场次仍按原段落可见。

普通章优先选同场或词块相关的经历。未命中时，对仅有 1～3 场戏且本卷最近三章未出场的配角，最多带出两场旧戏。对有更多场戏的角色，暂以本卷和上一个已处理卷都未出场为久别，最多选两条已标经历。前情核心人物不强行补满。降载时这些额外经历可移除。上述回归判定是本地启发式规则，实际效果还需多卷样本核对。

用 `flutter test --no-pub --dart-define=SAVE_V4_CALIBRATION=true test/story_v4/briefing_test.dart` 复测 14 卷合成场景。首卷建立档案，从第二卷起逐卷新增同名配角，交接字节写入 `.scratch/loremark-v3/briefing-v4-calibration.json`。正文中的同名候选仍可并列，旧提要里的重名不会带出所有人的状态卡。

## 10-4 章节审计、一次复核和断点恢复

### 手动运行

接着上面的两卷交接示例执行。示例使用[修灯塔的原文](../../test/fixtures/story_v4/review_chapter.json)、[初稿](../../test/fixtures/story_v4/review_draft.json)和[复核回答](../../test/fixtures/story_v4/review_answer.json)，可以全程离线验证。

```sh
args=(--archive="$archive" --memory="$work/m2.json" --chapter="$fixtures/review_chapter.json" --out="$work/repair" --save="$work/extended.json")
dart "$bundle" advance "${args[@]}"
dart "$bundle" advance "${args[@]}" --answer="$fixtures/review_draft.json"
dart "$bundle" advance "${args[@]}" --review="$fixtures/review_answer.json"
dart "$bundle" advance "${args[@]}"
dart "$cli" inspect --input="$work/extended.json" --memory="$work/m2.json" --at=v3.section-001:p0001 --entity=c001
dart "$cli" inspect --input="$work/extended.json" --memory="$work/m2.json" --at=v3.section-001:p0002 --entity=c001
dart "$cli" replay --input="$work/extended.json" --memory="$work/m2.json"
dart "$cli" rebuild --input="$work/extended.json" --memory="$work/m2.json" --out="$work/rebuilt.json"
cmp "$work/extended.json" "$work/rebuilt.json"
```

第一段，小岚答应修灯塔，这场戏仍为 `ongoing`。第二段执行了有原文依据的 `resolve`，原场次变为 `closed`。回退时看不到任务已完成。最后一次 `advance` 只核验已提交结果。示例回放 5 章和 2 份交接，新归档与原归档逐字节一致。

实际操作时先准备只含 `schema_version`、`section_id`、`paragraphs` 的新章。首章可省略 `--archive` 和 `--memory`。以后只向已提交前缀追加，指定的交接必须通过 10-3 归档校验。每章用新的工作目录和输出文件。保留原文、基线、工作目录及完整命令参数，按返回的 `next` 继续。

| next | 下一步 |
| --- | --- |
| `draft` | 发送工作目录的 `request.txt`，把原答交给 `--answer=FILE`。 |
| `review` | 发送 `review/request.txt`，整包一次回答并交给 `--review=FILE`。 |
| `paused` | 查看 `audit_plan.json` 的大缺口告警。人工核实后，可去掉 `--pause-on-large-gap` 再运行。 |
| `done` | 新时间轴已发布，下一章可将此文件作为 `--archive`。 |

每次回填可带上导出时返回的 `--stage-sha256=HASH`。恢复时原样重跑 `advance`，省略回答参数即可。程序在锁内重读原文和归档，重新计算请求、逐题权限、计划和最终稿。输入、基线、提示词、前序答复或已保存的计划发生变化都会停止。请求及权限见各阶段的 `request.txt` 和 `manifest.json`，原始字节和校验值见 `reply/`。拒收时保留现场，检查 `stopped.json`。不自动重试，也不把未通过的初稿提交。工作目录含原文，须私密保存。

### 审计边界

- 路径 A 只需初稿。A+ 把所有待裁决事项合在一次复核内。同一章最多两次调用，只发布一次新归档。卷末交接另计。初稿沿用 10-2 的表头，无需申请补充资料。
- 复核只读各题授权段的并集。[回答约定](../../assets/story_v4/update_review_v4.txt)要求每题恰好一行。程序指定待处理的记录和动作，回答只能提供本题授权的本章引文、受限的中性改写或空参数。旧戏可通过 `associate` 留下场次之间的引用，`inspect` 返回的 `scene_links` 在本场结束且关联证据可见后才出现。旧档引文不能代替本章依据。
- 死亡、身份合并、直接兑现或目标变更只核对同一或更晚时期、涉及相同主体的有效事项。名称与组织简称命中只发起比对。成环边和逆序变更先隔离，复核必须确认撤销。未决高风险冲突、无有效增量或超出 `--max-request-bytes` 会停止。
- 冷库搜索在章前快照上逐场复用 10-2 的词块排序。筛除已展示、已出题和弱匹配，按旧记录去重，最多取两条。暂以至少 3 条新增高相关旧档、涉及至少 2 个本章场次和 2 个参与主体触发 `suspect_large_gap`。命中及过滤理由写入 `audit_plan.json`，不进入读者档案。阈值和简称、任务匹配规则仍需更多书目校准。
- `final/chapter.json` 是可离线回放的已验章节。新章使用 `review_version: 4`（启用非 `current` 默认不继承主线时期、新实体可先凭更早别名露面，以及改写同步更新引文）。已有的版本 1、2、3 仍按原合并规则回放。没有版本号的手写时间轴按现行规则合并，规则变动前生成的手写归档若回放不一致，用原输入重新 `build`。重建时指定 `--memory` 会逐卷重验交接及其投影。归档和交接继续单独保存。

### 批处理

[batch_v4.py](../../skills/loremark-batch/scripts/batch_v4.py) 使用相同的 `advance`。先[从 EPUB 取章节](#从-epub-取章节)，每次运行按阅读顺序传入同一卷的一个或多个 `--chapter`，需要时指定上一份 `--archive` 和 `--memory`。卷末可用 `briefing` 单独交接，或手动执行 10-3。下列命令会发送原文给指定服务，只在已授权、核对账户与额度后使用。

```sh
batch=skills/loremark-batch/scripts/batch_v4.py
python3 "$batch" run "$private_run" --chapter="$next" --archive="$archive" --memory="$work/m2.json" --provider=claude --subscription-checked --max-calls=1 --pause-on-large-gap
python3 "$batch" resume "$private_run" --provider=claude --subscription-checked --max-calls=1
```

`--max-calls` 限制本次执行的新调用次数，初稿和复核分别计数。也支持 `codex`、`antigravity`，首次执行指定 `--model`。批处理固定输入、模型、运行参数和各阶段哈希，日志在 `journal.jsonl`，答复在 `calls/`，工作包在 `bundles/`，新归档在 `archives/`。收到额度告警后先检查用量，明确恢复时复用原答。调用结果未知时停止，恢复也不会重发。大缺口暂停后，检查该章计划，确认可继续时在恢复命令加 `--accept-large-gap=v3.section-001`，只放行指定章。

以下回归命令不调用模型。

```sh
flutter test --no-pub test/story_v4
python3 test/story_v4/batch_v4_test.py
python3 test/story_v3/batch_v3_test.py
dart analyze lib/story_v4 tool/story_v4 test/story_v4
```

### OpenAI API

用 [OpenAI 平台](https://platform.openai.com/api-keys) 的项目密钥直连 Responses API。只在明确同意把原文和检索出的背景发送给 OpenAI，并核对项目计费和预算后运行。它与 Codex 订阅分开计费。此入口与 Claude 共用 V4 工作包、审计和恢复流程。旧的 `tool/story_update/run.dart` 和手机端仍使用各自的配置。

1. 在仓库根目录新建 `.env`（已有文件就直接编辑，可参考 [.env.example](../../.env.example)）。单独一行填 `OPENAI_API_KEY=你的密钥`，在 macOS 上运行 `chmod 600 .env`。不要把密钥发到聊天、写进命令或提交到 Git。
2. 运行 `python3 skills/loremark-batch/scripts/openai_api.py`。只检查本地能否读取配置，不联网，不验证有效性、权限或余额。非空环境变量优先，其次读取仓库的 `.env`。脚本不执行文件内容、不向环境注入变量。订阅 CLI 不读取这个文件，无需 `source`。
3. [从 EPUB 取章节](#从-epub-取章节)，为这次测试选新的私有目录。把 `model` 设为账户可用且支持[结构化输出](https://developers.openai.com/api/docs/guides/structured-outputs)的模型 ID，`window` 设为核实过的窗口。若要指定推理强度，在首次运行加模型支持的 `--effort`，省略则不发送该参数。

下面示例从新系列首章开始。每次只运行一条 Python 命令。第一条最多调用一次，只有暂停并确认可以继续时才运行第二条。接续其他卷时在 `run` 增加 `--archive` 和 `--memory`。

```sh
batch=skills/loremark-batch/scripts/batch_v4.py
private_run=.scratch/loremark-v4/gpt-v1
python3 "$batch" run "$private_run" --chapter="$inputs/v1.section-003.json" \
  --provider=openai --api-billing-checked --model="$model" --window-tokens="$window" --max-calls=1
python3 "$batch" resume "$private_run" --provider=openai --api-billing-checked --max-calls=1
```

`--api-billing-checked` 仅表示已核对费用。`--max-calls` 是本次调用次数上限，不是金额或累计预算。请求固定发往 `https://api.openai.com/v1/responses`，设置 `store=false`、`truncation=disabled`，用各阶段输出预留值限制 `max_output_tokens`（含推理）。拒答、截断、网络异常或缺失用量时停机，先查 API 用量和本地收据，不能假定失败免费。不要通过新建批次自动重发。

### 批处理卷末交接

先按原目录核对本卷所有目标章节。**单章试跑完成不代表整卷完成。** `run` 和 `resume` 不会自动发送卷末请求。确认要做交接，且本卷所有章节都来自这个批次，再单独执行以下命令。订阅 CLI 使用相同命令，换回原来的 `--provider` 和 `--subscription-checked`。

```sh
python3 "$batch" briefing "$private_run" --provider=openai --api-billing-checked --max-calls=1
```

- 复用 `batch.json` 固定的模型、窗口和上一卷记忆。交接输出默认预留 16000 tokens，可在首次 `run` 指定 `--briefing-reserve`。本卷本地交接包保存在 `briefing/`，调用凭据在 `calls/末章编号/briefing/`。
- 交接提交后生成 `memory.json`，自动执行离线回放与体检，写出 `volume-report.json`。下一卷新建批次，传入本卷末章的 `archives/末章编号.json` 和本次的 `memory.json`。有下卷开头时另做[预览](#卷末体检和下一卷预览)。
- 若回填前中断，核对用量后再次执行 `briefing`。已有完整答复会复用，已提交则只复查。调用结果不明、截断、已拒收或文件校验不符时停止。需要手动补标旧戏或合并来自不同工作目录的章节时，使用 10-3 的手动交接流程，避免为同一卷重复调用。

## 10-5 防剧透和语义复核

沿用上面的 `advance` 和批处理入口。`check` 使用同一套审计规则，有疑点时返回整份题单。初稿和复核提示词均有更新，已按旧提示词导出的工作目录不能混用新版答复。

- [本地扫描](../../lib/story_v4/spoiler_scan.dart)核对认人标签、场次摘要、关系描述、状态、核心特征、时期名中的晚出姓名、别名、更名和合并前串名。较晚出现死亡、失联或身份合并时，同一人更早的非原话标签及以其命名的时期名也送复核，由模型判断意译是否超前。普通词语与后文或后段草稿相同不算剧透，程序不比对。除人名以外的提前概括，例如前场摘要预告后场事件，只靠初稿提示词约束。除上述写出本人晚出主名的记录外，文字异常不会推迟整条早段记录。
- 所有题合用一份 A+。每道 `premature_text` 题授权原引文段及 `through` 附近（均严格 `<= through`）的原文。场次摘要题授权该场起止段内的全部原文，改写时才能保住前半场要点。其他题可有更晚的段落。改写会同步更新该行引文。新引文早于原引文时保留原来最后一处引文，内容不会比改写前更早显示。优先截取本题原文，也可以用有引文支持的中性短语。`forbidden` 只列晚出名称，为空的语义提醒可以 `keep`。无独立价值的行可以 `drop`，依赖失效、回填越权、复扫仍有晚出名称或出现新争议时立即停机，保留原答，自动重试 0 次。
- `vital_status` 只接受存活、死亡、未知及可选的括号短注。死亡和身份合并均要求明文证据。死亡后出现存活时，`vital_reversal` 要求引用争议证据段确认或删除错误的新状态。倒叙仍受时期先后约束。
- 章前安危未知的人物在同时期或更晚时期实际出场、且未更新安危时，`vital_status_recheck` 只授权该场内称呼附近的段落。明确脱险或确认死亡才能补状态。仍在抢救可保留未知。没有称呼锚点时只允许保留。回忆、他人提起和更早时期的出场不触发。
- 只有同一主体发生死亡、身份合并、具体任务变化或直接兑现、破裂才核对相关未完事项。约定用 `retract` 撤回，场次用 `resolve` 关闭。已关闭的场次仍能凭旧线索检索，单凭词块命中只可关联。
- 交接回答的 `key_experiences` 仍只填两个 ID。存档由程序补记 `tagged_at`，同一身份组不能重复补标。展示取原记录、补标卷末与相关身份揭晓中最晚的位置。未标注的配角兜底旧戏放在普通场次中，保留原摘要。

复核回答示例中，第一题把标签改成中性文字，第二题根据在场证据补回存活。实际题号、动作和引文范围以工作包为准。

```json
{"decisions":[
  {"id":"i1","action":"rewrite_neutral","text":"按下按钮的水手","evidence":[{"paragraph_id":"p0003","quote":"按下按钮"}]},
  {"id":"i2","action":"update_vital","text":"存活","evidence":[{"paragraph_id":"p0014","quote":"小岚平安归来"}]}
]}
```

[逐段复核用例](../../test/story_v4/semantic_review_test.dart)、[补标回放](../../test/story_v4/experience_boundary_test.dart)和[模拟批处理](../../test/story_v4/batch_v4_test.py)均使用虚构资料。离线校验能检查授权范围、词面和确定的状态冲突，无法保证发现所有同义改写，也无法证明模型对引文含义的判断正确。

## 10-6 实体与状态边界

- `affiliation` 记录主力单位，`role_or_title` 记录通用头衔。国籍和兼任等用 `hierarchy`。每段结算后，同一说话人、人物和组织只能有一条活跃隶属关系，按已揭晓的身份组检查。换岗用 `supersede`，兼任同组织多职时合写标签。调离时单独撤销旧关系，不能跨组织或跨说话人替换。
- `audit_plan.json` 的 `warnings` 记录初稿中单人活跃隶属超过 4 条的峰值和首次达到该值的段号。`hierarchy_over_four` 不触发复核或暂停。章前仅双方直接出场时提供隶属记录，主归属仍能带出组织状态。`inspect --entity` 可查全量活跃关系。
- [离线用例](../../test/story_v4/entity_state_test.dart)覆盖主体换壳、发现遗物、物件召回、角色误判与阅读回退。主体和载体、正式任命和口头旧称、角色是否知情依赖原文语义，由初稿和复核提示词约束。程序校验实体类别、状态格、引文、说话人和时间边界。工作目录绑定提示词，升级时需为未提交的旧请求重新导出。
- [名称匹配](../../lib/story_v4/name_matching.dart)在当前快照内按类别和已知身份统计尾段。组织和地点的 3～5 字保序缩写、至少两字的唯一尾段只作候选。编号支持紧邻数字的至少两个拉丁字母，`FOB一三` 与 `FOB13` 同号，`FOB15` 和 `FOB130` 均隔离。人物不按编号匹配，单字和无姓泛称不触发精确认人或撞名。带上下文的单字称呼最多进入候选名册。
- A+ 名称题给出候选双方的辨识资料。主名或代号相同时，章前名册会并列展示已明示的时期、所属、标签和安危，不授权修改隐藏的状态记录。选 `keep` 后，程序用两条称呼记录定位最终实体，向章节日志追加 `distinct_pairs`。该标记从本题最后一个授权段与双方称呼可见段中最晚者起可见。以后只跳过同一身份对的重复碰撞，第三位同名者仍要复核。
- 若已能在新建组织或地点首次出现时确认旧档简称或编号异写，可在本题允许时选 `remap`，如 `{"id":"i1","action":"remap","text":null,"evidence":[{"paragraph_id":"p0002","quote":"先技研负责测试"}]}`。程序保留目标主名和辨识标签，新增别名并重定向本章引用，重新验证时间、状态和冲突。人物身份或较晚段落才揭晓的联系仍用 `link`，揭晓前可单独查两份档案。见[混合裁决和归档回放测试](../../test/story_v4/name_review_test.dart)。

## 回答格式

初稿、A+ 复核和卷末交接各有一份 `schema.json`，定义见 [answer_schema.dart](../../lib/story_v4/answer_schema.dart)。三份都只用各家严格模式共有的写法，即字段全部必填的对象、数组、枚举和可空文字。引文长度、条数、去重、段号和安危规则由本地校验。Schema 不含章号，各章相同，便于复用提示缓存。

| 批处理入口 | 传法 | 实际约束 |
| --- | --- | --- |
| OpenAI API | `text.format` 的 `json_schema` 和 `strict: true` | 由 OpenAI 按 Schema 约束输出 |
| Codex | `--output-schema` | 由 OpenAI 按 Schema 约束输出 |
| Claude Code | `--json-schema` | 模型按 Schema 提交一次回答，CLI 在本地核对，不保证一次写对 |
| Antigravity | 不传 | 只靠提示词。`agy --json-schema` 不约束模型，还会自动追问并重复计费 |

各入口的回答都要再过本地解码。漏写或多写字段时停机，`stopped.json` 写明表、行号和字段名，原答保存在 `reply/answer.raw`，不自动重试。Claude Code 拒收的回答也会取回保存。改为对象格式之前导出的工作目录不能继续回填，须新建目录。已提交的归档不受影响，仍可回放。

## 10-7 发送前检查

按所选账户和模型核实实际窗口，导出和回填沿用同一组参数。用 `--provider`、`--model` 和 `--window-tokens` 记录本次配置。默认 160000 是本地预算假设，无法探测账户实际窗口。初稿、复核、交接分别用 `--draft-reserve=32000`、`--review-reserve=12000`、`--briefing-reserve=16000` 预留输出和思考。完整请求加上 `schema.json` 按 `--tokens-per-byte=0.60` 向上取整，须放进扣除预留再扣 `--buffer-percent=15` 的空间。估算仅用于发送前检查。超出窗口或另设的字节上限会停止，不能用放行参数绕过。

正文按各段原始 UTF-8 字节合计，超过 100000 B 提醒，超过 150000 B 或估算达到安全输入线的 90% 为红牌。A+ 超过 20 题或 40000 B 报警。Python 批处理在红牌、超大复核和大缺口时默认暂停。人工核查后在 resume 中分别按章给出 `--accept-long-section=SECTION`、`--accept-oversized-review=SECTION` 或 `--accept-large-gap=SECTION`。手工导出时检查返回的 window 与 warnings。输出截断保留现场并停机，不自动重试。旧版未完成的工作包缺少窗口配置，勿混用新版回填或重复发送已计费请求。

若有多个服务或模型，可以把核实过的参数统一放到私有 JSON 文件，Dart 和批处理均支持 `--window-profiles=FILE`。按 provider 和 model 精确取值，找不到、重复指定同一项或批次续跑时文件发生变化均停止。下面的数值只演示格式。

```json
{"codex":{"example-model":{"window-tokens":128000,"draft-reserve":30000,"tokens-per-byte":0.6}}}
```

### 费用和校准数据

批处理的 response 按调用记录四笔互斥计数，committed 记录每章汇总以及各阶段告警。Claude 的 input_tokens 已排除缓存，其他客户端从输入减去缓存读写，输出已包含思考。同一份答复在恢复时只记复用。单章或单次调用超过 100000 时标出 `token_observation_exceeded` 和估计主因。先看输出是否达到 20000，再看复核包大小、背景和正文大小，不据此停机。

手动运行时，回填初稿、复核或交接各自可加 `--usage=counts.json`，每次只写本次调用的四项实际值。例如下方模拟数据合计 95000。缺少准确计数时省略此参数。交接结果的费用收据与工作包放在一起，不改写时间轴或交接历史。

```json
{"uncached_input_tokens":50000,"cache_write_tokens":5000,"cache_read_tokens":20000,"output_tokens":20000}
```

`audit_plan.json` 的 trimming 记录被降载移除的 ID 和原因，以及其中实际进入冷库复核题的 ID。未入选或重复命中不计。quote_corrections 只记录普通初稿证据中同段唯一匹配的空白和引号差异，至少 6 字，保存原文连续片段。姓名、身份、安危、时期、变更和复核证据仍逐字核验。禁止移段、模糊改字或提前揭晓。

### 卷末体检和下一卷预览

每卷用独立私有目录。手动运行 `advance` 时将每章工作包放在 `$work/bundles/$section_id`，与 Python 批处理一致。交接单独在 `$work/briefing` 导出并回填，其他路径传 `--briefing-dir=DIR`。使用本卷最后一章发布的时间轴和本卷交接后的记忆文件。若没有下一卷原文，省略最后一项。

```sh
dart tool/story_v4/series_bundle.dart volume-report --volume=v1 --work="$work" \
  --archive="$archive" --memory="$memory" --next-chapter="$next"
```

- 全程只读。重放全库与所有交接，核对工作包、计划、答复、费用收据和批处理的提交记录。发现哈希错误、未处理的拒收或停机现场、批次覆盖不符或预览红牌时返回非零。coverage 只证明已处理的章节，仍需核对原目录。保留原始私有文件，勿把含正文的工作包提交到仓库。
- chapters 按章列出正文、候选和实际背景、初稿与复核字节、四笔用量和削减后再次入选的记录。known_tokens 只统计有凭据的部分，cost_complete 为 false 时全卷 total_tokens 为 null。review_categories 按未完事项、名称碰撞、冷库、时序、防剧透与安危分组。共用一次复核的费用只能按包内题数均摊估计，change_rate 按非 keep 决定计算，不能证明决定正确。
- preview 只组装下一卷章前请求，不写入原文或推进阅读位置。按已揭晓身份、状态格和说话人检查出现在背景中的并列现值。时序未定也可能导致值不同，标红后需人工核查，程序不会擅自排序。另列失效提要及背景是否同时超过 45000 B 和本卷峰值的两倍。自由文本含义与缺失事实仍需抽查。
- 真实验证须逐步确认额度和样本。先监督 3～5 个难章，再用新库对照《86》前两卷与《终将成为你》。记录每次大缺口的章节、涉及主体和场次、被削及捞回 ID、A+ 能否修复，人工归入误报、前召回遗漏或结构性大缺口。积累约 20～30 章、排除前两类后才评估。结构性缺口低于 3% 或 30 章内至多一次时保留 A/A+。达到 5% 或连续两卷出现严重错档，还要离线对照证明确能修好且成本可接受，才考虑整章 B。每卷体检后汇报，下一卷另行授权。

### 离线复测

[三组短篇夹具](../../test/story_v4/genre_books_test.dart)按章模拟校园告白、纪念馆疑案和五城复活。[体检回归](../../test/story_v4/volume_report_test.dart)包含不可比时期的并列状态、同卷软告警及 14 卷逐次交接、回放和逐字节重建。以下命令可将两条压力曲线另存，不覆盖旧实验。

```sh
calibration=$(mktemp -d)
flutter test --no-pub --dart-define=SAVE_V4_CALIBRATION=true \
  --dart-define=V4_CALIBRATION_DIR="$calibration" test/story_v4
python3 test/story_v4/batch_v4_test.py
```

背景曲线在无软线时测量。另外故意把软线压到 1 B，逐卷核对被削 ID 与实际进入复核的冷库 ID 的交集。这个极端样本只检查计数，不用来决定 45000 B 是否合适。

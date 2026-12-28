# Series V3 离线建图

V3 用一个目录保存一个系列。单本书只需登记第一卷。当前只供本地开发和验证，手机端和旧版 Ask 仍使用原有格式。请新建目录并保留原有存档。V3 没有手机端导入包，也不读取 2.x 存档。

在 Loremark 仓库根目录执行以下命令。Dart 操作均在本地完成，不会自动调用模型。先准备好项目依赖。工作目录含原文、模型输入输出和引文，保存在 Git 忽略的 `.scratch/loremark-v3/` 下。

## 选择章节

以下例子只取两章，以实际目录编号为准。先用 `list` 确认标题、正文、特典和无法读取的章节。

```sh
epub=/path/to/book.epub
cli=tool/story_v3/cli.dart
mkdir -p .scratch/loremark-v3
work=$(mktemp -d .scratch/loremark-v3/trial.XXXXXX)
root="$work/series"
dart "$cli" list --epub="$epub"
dart "$cli" init --root="$root" --title="系列试读" --language=zh
dart "$cli" add-volume --root="$root" --epub="$epub" --sections=002,003
dart "$cli" status --root="$root"
```

不带章节筛选时默认选正篇，`--include-bonus` 可加入特典。`--through=003` 把本卷的分析范围固定到第 003 节，`--sections` 按目录顺序指定唯一的章节列表。**这两种方式都改变本卷的目标范围**，节选到末尾就会进入交接。若只希望暂停在某处，登记完整目标并在提交一章后停下。检查 `coverage` 中省略的正篇与特典。

## 指定 CLI 串行执行

先用上面的命令登记目标，再选择手动回填或指定 CLI 批处理。核对登录方式、额度和额外用量设置，参见 [CLI 批处理说明](../story_update/README.md#cli-批处理)。下例以已授权的 Claude Code 为例，`--subscription-checked` 表示已核对，不能阻止账号使用额外额度。

```sh
batch=skills/loremark-batch/scripts/batch_v3.py
python3 "$batch" run "$work/batch" --root="$root" --provider=claude --subscription-checked --max-calls=1
# 暂停后按需续跑，仍使用原工作目录和系列
python3 "$batch" resume "$work/batch" --root="$root" --provider=claude --subscription-checked --max-calls=1
```

每次只执行所需的一条命令。调用上限按实际模型请求计数，章节初稿、每个独立复核包和卷末交接都各占一次。到达上限时可能尚未完成当前章节。其他服务的模型参数见 [loremark-batch](../../skills/loremark-batch/SKILL.md#before-sending-text)。用量日志与命令行估价不能证明账户实际扣费。

批处理目录和系列目录应相互独立。工作目录的 `batch.json` 固定服务、模型、强度、系列和章节范围，`progress.json` 标明暂停位置，`journal.jsonl` 的 `response` 行记录实际返回的字节和用量。添加新卷或做另一组预算试验时使用新的批处理目录。续跑如果收到提醒，先核实账号和用量。已完整保存的有效答案会复用。

只有在确认需要重新生成后才用 `resume --retry`。检查当前目录下的 `rejected.json` 和调用记录，区分校验失败与调用结果未知。单个复核包响应异常时可只重做该包，无法归因于某个包的最终合并错误会重做整个待提交动作。旧结果保存在 `rejected/`。如要手动修正，请在独立请求目录操作并保留原始记录，手动提交后需按新基线启动新批次。

## 手动完成一章

1. 查看 `status` 中的 `next`。当值为 `chapter` 时，在新目录导出一个章节请求。

   ```sh
   bundle="$work/v1-002"
   dart "$cli" export-chapter --root="$root" --bundle="$bundle"
   ```

2. 把该目录的 `request.txt` 单独交给分析模型。按请求内的列顺序，把单个 JSON 对象保存到同目录的 `draft_answer.json`。引文只能来自本章指定段落。

   ```sh
   dart "$cli" audit-draft --root="$root" --bundle="$bundle"
   ```

3. 查看 `audit.json` 的 `packets`。空列表可直接提交。有争议时，全章合成一份 `reconcile-001/request.txt`，在独立会话中一次发送，将回答保存为同目录的 `answer.json`。不按字符数拆包。每个编号恰好回答一次，只用该项 `paragraph_ids` 允许的引文。没有本地字符上限仍可能超出模型窗口，出错后先核对原始回答和用量。

   ```sh
   dart "$cli" apply-chapter --root="$root" --bundle="$bundle"
   dart "$cli" status --root="$root"
   ```

4. 默认不设背景字节上限。对照实验可从同一未变的章前状态导出多个目录，在 `export-chapter` 添加 `--budget-bytes=60000` 等参数。比较实际背景字节、可见记录和正文哈希。向同一系列提交其中一份后，其他旧请求将失效。想让各组独立提交时，先把静止的完整系列目录复制到各组私有目录，分别导出。

已提交的 V3 修订按各自的合并规则回放。升级后尚未提交的旧请求如出现 `Missing or stale`，保留原目录，重新导出并审计。新旧复核包的证据范围可能不同，不要直接复制旧复核答案。

## 引文纠偏、时序与复核统计

`export-chapter` 和批处理 `run` 都支持 `--quote-moved=on|off` 与 `--quote-snapped=on|off`，默认均为 `on`。前者允许相邻段纠偏，后者允许近似文字。同一处既移段又改字需同时开启。设置记录在 `manifest.json` 和 `batch.json` 的 `quote_repair`。审计、提交与续跑沿用原设置，改变设置要新建请求或批次。

- 初稿沿用同段空白和引号归一化。额外纠偏要求原段存在、至少 12 个字符，逐字移段须全章唯一。近似匹配在原段及相邻段比较，最多改动 10% 且不超过 2 字，拒绝多处并列最佳匹配、跨场和提前展示。只处理普通状态格、特征、场次、疑点和独立关系。姓名、身份揭晓、变更以及涉及揭晓的敏感行保留严格校验。
- `draft_answer.json` 保存原稿，`audit.json.diagnostics` 和归档的 `merge.json.diagnostics` 可查 `quote_repair`。核对 `local_id`、`evidence_index`、`from_paragraph_id`、`paragraph_id`、`from`、`to`、`distance` 与 `moved`、`snapped`。纠正后的引文用于生成复核包与计算可见段落。复核答案只准引用该题授权段落，复核和回放均不开启近似纠偏。
- `relationship_change` 默认保留旧关系并独立新增。另有明文证据才可在同一包中单独撤旧。孤立的同对象跨说话人误替换只忽略替换指令，仍执行完整合并校验。跨卷旧格的 `chronology` 复核可保留旧值、用 `past` 另存较早经历，或凭更晚变化的明文证据提交变更。每题以 `actions` 为准。
- 章节请求只展示本卷最近两章的变更并省略 `update_clue`。冷疑点也携带最新线索。完整历史仍用于提要失效检查和卷末交接。导出指标 `weak_name_mentions`、`corroborated_weak_mentions`、`last_known_vital_ids` 帮助检查单字、泛称和早期存活记录。
- 通过合并校验后，请求目录及其归档生成 `topical.json`。按 `issues` 核对胜出候选的内容匹配分、模型决定和最终动作。`thresholds` 的 3、4、5 分仅模拟筛选已展开的 `related_open`，逐档统计题数、包数、请求 UTF-8 字节和会漏掉的有效改动目标 `missed_targets`。实际复核保留全部争议，统计不会增加模型调用。模拟字节数不能预测模型回答或实际用量。

**Stretch goal**　近似文字可能改变句意。若出现误修，先用 `--quote-snapped=off` 关闭字面模糊匹配，再评估对具体差异中的否定、极性和状态词增加守卫。当前未实现该语义检查。

## 交接、续跑与核验

当 `next` 为 `briefing` 时，导出卷末请求。把 `request.txt` 的回答存成同目录的 `answer.json`，再执行回填。

```sh
handoff="$work/v1-end"
dart "$cli" export-briefing --root="$root" --bundle="$handoff"
# 在这里生成并保存 answer.json
dart "$cli" apply-briefing --root="$root" --bundle="$handoff"
dart "$cli" status --root="$root"
dart "$cli" replay --root="$root"
dart "$cli" inspect --root="$root" --at=v1.section-002:p0001
```

下一卷继续用同一 `root` 执行 `add-volume`。当 `next` 为 `done` 时，核对已登记列表、各卷目标和实际提交的章节，以及交接是否完成。`inspect` 可加 `--entity=c001`。进度回退时应只能看到当时已知的内容。回放只能验证可重现性，仍需抽查事实与原文是否一致。

中断后先查 `status`。已提交的章节不要重复发送。未提交时保留请求清单、初稿和复核结果。变更了初稿或基线就用新目录重新导出和审计，避免混用旧包。目录索引损坏时可执行 `rebuild`，原文或提交记录校验失败时要从可信副本恢复。不要手改 `series.json` 或历史快照。

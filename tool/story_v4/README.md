# V4 本地故事时间轴与人物卡

本工具对应 10-1。用手写章节事件验证故事时间、段落可见性和人物卡。所有命令在本地运行，只接受 `schema_version: "4.0"` 的时间轴输入和归档。无需旧存档、模型或 EPUB。此处使用的具名 JSON 行供离线测试，模型输出协议、章节背景召回和卷末交接另行设计。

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
| 第一卷 002 第 2 段 | 船长 [远洋] | 下落不明（风暴） [远洋] |
| 第二卷 001 第 1 段 | 船长 [远洋]、领航员 [船厂] | 下落不明（风暴） [远洋]、存活 [船厂] |
| 第二卷 001 第 2 段 | 船长 [远洋] | 下落不明（风暴） [远洋] |
| 第二卷 002 第 1 段 | 船长 [远洋] | 下落不明（风暴） [远洋] |
| 第二卷 002 第 2 段 | 船长 [远洋] | 存活 [远洋] |

第二卷 001 第 2 段才确认船厂在远洋之前。回退一段会恢复并列状态。第二卷 002 开头梦中的学徒经历只在历史中可查。

- `build` 逐章校验，在全部通过后写入一个新文件，保留原始章节、带稳定 ID 的追加日志和校验值。输出路径已存在时拒绝覆盖。归档含原文，请放在私有目录。
- `inspect` 只返回指定位置已知的事实。省略段号表示章末，省略 `--at` 表示最后一章末。省略 `--entity` 查询整个快照。指定实体时，`card.state_slots` 逐项标注 `era_id` 和 `era_label`。加 `--history` 查看全部已读记录及原文依据，包含已失效记录、回忆和非现实经历。
- `replay` 用归档内的原始章节重新合并，比较完整日志和最终快照。回放一致只说明结果可重复。原文是否支持所填含义仍需单独核查。

## 输入和复核

每章有 `section_id`、段号到原文的 `paragraphs` 和 `draft`。各表可省略，行字段见 [series_validation.dart](../../lib/story_v4/series_validation.dart)。除实体行外，每条记录用 `evidence` 给出一到两组段号与连续短引。默认明文断言，转述要标说话人。新实体需提供主名和辨识标签。

1. 新时期在 `eras` 中使用本章临时名、非剧透短标签和证据。系统分配 `e001` 等编号，编号只用于引用。已知时期用稳定 ID 复用。补充先后依据时，仅写时期 ID、`after` 或 `before` 数组和本章证据。顺叙章可写 `eras: []`。
2. 第一段主线需要明确时期。首章只有一个新时期时可自动选定。后续章节默认继承上一章的章级 `era_id`。场次覆盖章默认，记录可覆盖场次。按引文所在段落匹配场次，存在相互矛盾的归属时应拆分或明确标注。回忆用 `temporal_context: "flashback"`，梦境和假设用 `"hypothetical"`。普通倒叙章节仍用 `"current"` 表示该时期确实发生的事。
3. 每个身份组、状态格、说话人分别比较时期。同一时期按阅读位置推进，先后未明时保留多个值。明确的生死悬念直接写入 `vital_status`。确认脱险后再写存活。身份合并须有明文 `identity_links` 和 `reveal_paragraph_id`。
4. 命令退出码 2 表示需要复核，查看输出的 `review`。成环边、逆序替换、弱证据覆盖和同段冲突需要修正输入。同章同一时期内，后段安危更新可能影响前段约定时，会列出 `related_open`。用有依据的 `resolve` 关闭场次或 `retract` 撤销目标、约定。确认保留时，把返回的 `key` 放入该章与 `draft` 同级的 `keep_open` 数组。修正后重新建档。程序不会因一人遇险直接关闭整场。

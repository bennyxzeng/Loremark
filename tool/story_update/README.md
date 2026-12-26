# 跨卷更新与离线验证

在项目根目录使用 `offline.dart`。它不读取 API 密钥，也不发送请求。原有的 `run.dart` 仍用于单本书的联网更新。请把原书、模型和测试包留在 Git 忽略的本地目录，测试包里有整章原文。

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

```sh
dart run tool/story_update/offline.dart export \
  --previous=.scratch/series/v1 --previous-epub=终将成为你/epubs/1523_volume_01.epub \
  --epub=终将成为你/epubs/1523_volume_02.epub --store=.scratch/series/v2 \
  --section=section-002 --bundle=.scratch/series/blind
```

只把 `blind/request.txt` 交给一个没有对照答案的新窗口。它包含指令、输出 JSON Schema、前情和当前章节。让另一个窗口将完整的单个 JSON 对象写到 `answer.json`，不要加 Markdown 或外层包装。把文件放到 `blind/` 下，保留原始请求和 `manifest.json`。

```sh
dart run tool/story_update/offline.dart apply \
  --previous=.scratch/series/v1 --previous-epub=终将成为你/epubs/1523_volume_01.epub \
  --epub=终将成为你/epubs/1523_volume_02.epub --store=.scratch/series/v2 \
  --section=section-002 --bundle=.scratch/series/blind \
  --answer=.scratch/series/blind/answer.json
```

回填会重新构造请求，核对原书、上下文、基线、提示词和格式，再执行应用的引文修复、严格引文检查、引用与历史校验。回答有错时，按终端报告修正回答文件，再次执行 `apply`。请求过期时应重新导出到新目录。校验通过只说明结构和引用满足规则，人物判断、事实含义和遗漏仍需对照原文检查。

首章写入成功后，第二卷的后续章节只传本卷的 `--epub`、`--store`、`--section`、新的 `--bundle`，回填时再加 `--answer`。第三卷首次更新时将第二卷指定为上一卷。每卷都可以在上一卷被移走后继续使用。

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
- 更新请求保留本卷历史。旧卷只保留有效记录、来源章节和实体，省略旧引文、已失效记录和变化过程。输入仍随有效事实数量增长。`freezePreviousVolume(select: ...)` 预留在开卷时选取记录的接口，默认不筛选重点，也不调用 AI。

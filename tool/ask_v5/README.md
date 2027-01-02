# Ask V5 后端

给定作品、允许阅读的卷、当前完整段末和读者问题，后端生成一轮隔离的阅读请求。每次模型可以要求本机查书或直接作答。与移动端 Ask 分开运行，使用 [V5 系列档案](../story_v5/README.md) 或按序导出的章节原文。

- [模型实测与离线重放](RUN.md) 介绍书目、CLI、人格、请求上限、回执和续跑。
- [近音提示实验](NOISE.md) 说明如何加一份通用字音表以及如何做成对比较。默认关闭。

## 不调用模型，先用三条消息试一次

在已安装项目依赖的仓库根目录运行。示例使用仓库内的原创短篇[《潮汐钟》](../../test/fixtures/story_v5/tide.json)。后两条是手写的模拟模型回执。命令只输出最后一条结果，去掉 `| tail -1` 可以看到每次请求。

```sh
dart tool/ask_v5/serve.dart <<'JSONL' | tail -1
{"start":{"story":"test/fixtures/story_v5/tide.json","volumes":[1,2,3,4,5,6,7,8,9,10,11,12,13,14],"section":"v14.section-001","at":"p0004","question":"唐素怎么会知道琥珀蝉？","persona":"none"}}
{"reply":{"answer":"","actions":[{"find_text":["琥珀蝉"],"volume":1}]}}
{"reply":{"answer":"第一卷的修钟匠教过许禾把蝉倒过来朝亮处看。[v1.section-001/p0002] 唐素也说出了这个细节，但这里还没点明身份。[v14.section-001/p0004]","actions":[]}}
JSONL
```

预期看到 `status` 为 `answered`，两段原文分别来自第一卷和第十四卷。第十四卷第 5 段在当前读点之外。这里没提供 EPUB，`coverage.page` 为 `paragraph_only`。

## 对接自己的调用端

[serve.dart](serve.dart) 是本地 JSON Lines 进程。每输入一行 UTF-8 JSON，就输出一行。此接口面向受信任的本地主程序。只有它可以发送 `start` 并指定文件、已读卷次、读点和历史。模型只能返回 `reply` 内的对象，不能自行发送顶层消息。不要把进程直接暴露给远程请求。

1. 主程序发送 `start`。提供 `story` 或 `chapters`、`volumes`、`section`、`at`、`question`。可同时给出当前卷 `epub` 与 `xhtml`，也可传入 `history`、`persona`、`protocol`、`review` 和 `pinyin`。新 `start` 会取代当前问答。
2. 收到 `prompt`，将其交给一次隔离的模型请求。返回 `{"reply":模型对象}`。需要查书时 `answer` 为空串，`actions` 含一至三个动作。一次可并列多个查找范围。作答时 `actions` 是空数组。若 `final_only` 为真，只能作答。每问最多七次模型请求，含可选的定稿复核。
3. 返回下一份 `prompt` 时重复上一步。收到 `result` 后，只将其中的 `history_entry` 追加到本组可信历史，追问用一条新的 `start`。切换书、试验配置或问法时清空历史。收到 `error` 时当轮已终止，保留记录再排查。
4. `result.answer` 保留通过定位校验的标记。`citations` 保存对应原文，`removed` 和 `warnings` 列出异常，`tools` 记录每次查找。`coverage` 区分原文读点、已发布标注和可能的未标注段落。段号有效只说明该段确实交给了模型。人物、因果和措辞是否有依据还要对照原文判断。

## 读点和取证

- [AskSnapshot](../../lib/ask_v5/snapshot.dart) 先按照许可与读点建立只读视图。当前片中已读的原文能查，整片完成后才给出标注。页窗向前取约 2,500 个 UTF-16 单元，保留完整段落，并限制编码后大小。找不到 EPUB 或对不齐时改用档案原段。历史遇到来源、范围或读点不符就从该处截断。
- [AskTurn](../../lib/ask_v5/turn.dart) 组织读者问题、历史、故事线索、附近原段和当前问答的查找结果，控制回合、提示大小与最终回复。
- [Evidence](../../lib/ask_v5/evidence.dart) 用 `find_text` 找原文或用 `read_ranges` 展开段落和场景。只接受本问实际交付的段号。上一篇答复、档案摘要、近音提示和未返回的命中都不具备引用资格。
- [run.py](run.py) 管理订阅 CLI、请求预检和逐次回执。不同实验分目录存放，模型只接触当前请求。离线重放逐次重算输入和本机操作，无需模型登录。

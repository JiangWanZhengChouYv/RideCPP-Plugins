# RideCPP Plugins

[RideCPP](https://github.com/JiangWanZhengChouYv/RideCPP) 的插件注册表、文档和示例。

**写插件看 [`PLUGINS.md`](PLUGINS.md)。**

---

## 这个仓库是什么

| 目录 | 内容 |
|---|---|
| `plugins/<id>/plugin.json` | 插件注册申请 —— 市场里的插件都从这里来 |
| `plugins.json` | 生成的索引，RideCPP 读它 |
| `scripts/` | 生成索引、校验下载的脚本 |
| `examples/` | 可以直接编译的插件源码 |

应用本身（含插件运行时 `PluginCore` / `PluginUI`）在
[RideCPP](https://github.com/JiangWanZhengChouYv/RideCPP) 主仓库。

---

## 提一个插件

1. Fork 本仓库
2. 新建 `plugins/<你的插件 id>/plugin.json`
3. 跑 `python3 scripts/build-plugin-index.py --write`
4. 把 `plugin.json` 和 `plugins.json` 一起提交
5. 提 PR

CI 会校验：id 格式、目录名与 id 一致、版本号、HTTPS 下载地址、SHA-256、
压缩包里真的有 `<entry>.dylib` 且导出了入口符号。

合并后用户在 **设置 → 插件 → 插件市场** 里就能看到并安装。

**不要手改 `plugins.json`** —— 它由脚本从 `plugins/` 生成，手改会被判为不一致。

---

## 插件能力

插件是链接进 RideCPP 进程的 Swift 代码，**不是沙箱**。它可以读文档、改颜色、
画背景、往窗口里加视图，也可以读写文件、起子进程。

这点必须清楚：**审查是唯一的边界**。只装你信任的来源。

---

## 现有插件

| 插件 | 说明 |
|---|---|
| `com.ridecpp.midnight` | 一套完整的深色配色（21 个颜色） |

---

## 索引发布在哪

`plugins.json` 由 CI 挂到本仓库的 `plugin-index` Release 上，RideCPP 通过
Releases API 找它，取不到再退回仓库文件。

# 写一个 RideCPP 插件

插件是一个编译好的 `.dylib`，导出两个 C 函数：一个说明自己提供什么，一个执行命令。
它跑在 RideCPP 进程内，因此**能做任何主程序能做的事** —— 这也是下面安全条款存在的原因。

---

## 插件能做什么

插件是**链接进 RideCPP 进程的普通 Swift 代码**。理论上和主程序权限相同，
下面这些是已实测确认能做的：

| 能力 | 怎么用 |
|---|---|
| 加菜单命令，读写文档 | `ridecpp_plugin_command` |
| 换整个配色（21 个颜色） | `theme` 字段 |
| 换壁纸 / 画背景 | `ridecpp_plugin_ui` 拿 `backdrop` 图层 |
| 加任意视图（面板、按钮、浮层） | `ridecpp_plugin_ui` 拿 `window` / `scrollView` / `textView` |
| 改窗口属性、遍历视图树 | 同上，拿到的是真对象 |
| **读写任意文件、起子进程、联网** | ⚠️ 不需要接口，`import` 就行 |

**没有沙箱。** 这是实测结论：一个插件即使不声明任何接口，也能 `import AppKit`
拿到 `NSApplication.shared`、写文件、起子进程。上面那些接口只是让常见工作
**变方便**并有明确生命周期，不是**变成可能**。

唯一的边界是**发布前的 PR 审查**。只装你信任的来源。

---

## 最小可用插件

一个文件 `main.swift`：

```swift
import Foundation

private func copyOut(_ text: String) -> UnsafePointer<CChar>? {
    let buffer = UnsafeMutablePointer<CChar>.allocate(capacity: text.utf8.count + 1)
    _ = text.withCString { strcpy(buffer, $0) }
    return UnsafePointer(buffer)
}

@_cdecl("ridecpp_plugin_entry")
public func entry() -> UnsafePointer<CChar>? {
    copyOut(#"{"abi":1,"commands":[{"id":"upper","title":"转为大写"}]}"#)
}

@_cdecl("ridecpp_plugin_command")
public func run(_ input: UnsafePointer<CChar>?) -> UnsafePointer<CChar>? {
    guard let input,
          let data = String(cString: input).data(using: .utf8),
          let request = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let text = request["text"] as? String else {
        return copyOut(#"{"action":"none"}"#)
    }
    let object: [String: Any] = ["action": "replace", "text": text.uppercased()]
    let json = (try? JSONSerialization.data(withJSONObject: object))
        .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    return copyOut(json)
}
```

编译：

```bash
xcrun swiftc -emit-library -module-name upper -O main.swift -o upper.dylib
```

写 `plugin.json`：

```json
{
  "id": "com.example.upper",
  "name": "转为大写",
  "version": "1.0.0",
  "author": "你的名字",
  "description": "把整个文档转成大写。",
  "entry": "upper",
  "capabilities": ["command"]
}
```

放进插件目录：

```bash
mkdir -p ~/Library/Application\ Support/RideCPP/Plugins/com.example.upper
cp upper.dylib plugin.json ~/Library/Application\ Support/RideCPP/Plugins/com.example.upper/
```

重启 RideCPP，菜单栏的「插件」里会出现「转为大写」。

> 试用版（`/Applications/RideCpp-Test.app`）读的是
> `~/Library/Application Support/RideCpp-Test/Plugins`，两者互不干扰。

---

## 入口一：`ridecpp_plugin_entry`

无参数，返回一段 JSON 描述插件：

```json
{
  "abi": { "entry": 1 },
  "commands": [
    { "id": "upper", "title": "转为大写" }
  ]
}
```

| 字段 | 必填 | 说明 |
|---|---|---|
| `abi` | 是 | 接口版本，见下一节 |
| `commands` | 否 | 命令列表。纯主题类插件可以不给，或给空数组 |
| `commands[].id` | 是 | 插件内唯一，建议用短横线小写 |
| `commands[].title` | 是 | 菜单上显示的文字 |
| `commands[].shortcut` | 否 | 预留给快捷键功能，目前不生效 |
| `theme` | 否 | 配色，见「配色」一节 |

---

## 版本：一个接口一个版本

三个接口**各自独立版本**，只声明自己实现的那些：

```json
{ "abi": { "entry": 1, "command": 1, "ui": 1 } }
```

| 接口 | 版本 | 要导出什么 | 能做什么 |
|---|---|---|---|
| `entry` | 1 | `ridecpp_plugin_entry` | **必须**。返回本文描述的 JSON |
| `command` | 1 | `ridecpp_plugin_command` | 执行命令，改文档 |
| `ui` | 1 | `ridecpp_plugin_ui` | 拿到真实视图，换壁纸 / 加自定义界面 |

规则：

- **不声明就是不用**。只写 `{"abi": {"entry": 1, "theme": ...}}` 的插件不会被要求导出命令符号
- **声明了就必须导出**。声明 `command` 却没有 `ridecpp_plugin_command` → 加载时拒绝；
  声明 `ui` 却没有 `ridecpp_plugin_ui` → 同样拒绝。不会等到你点菜单才报错
- **某个接口版本过高 → 只拒那个接口**。比如声明 `ui: 99`，命令照常工作，
  只有 UI 被跳过并报明原因
- **旧格式 `{"abi": 1}` 仍然有效**，等价于 `entry: 1, command: 1`。
  它**不包含 `ui`** —— 否则所有老插件会因为缺 UI 符号而失效

---

## 配色：改编辑器的颜色

在 `ridecpp_plugin_entry` 的回复里加一个 `theme` 对象，就能改编辑器所有颜色：

```json
{
  "abi": 1,
  "theme": {
    "background": "#1E1E1E",
    "plain": "#D4D4D4",
    "keyword": "#C586C0",
    "string": "#CE9178",
    "comment": "#6A9955"
  }
}
```

**用 `#RRGGBB` 格式。** 只支持这一种：`#RGB`、带透明度的 8 位写法、颜色名字
都会被判为非法。

### 配色只覆盖颜色

配色接口只管**颜色**。想加面板、换壁纸、往窗口里塞视图，用下一个接口
（`ridecpp_plugin_ui`），它能拿到真实的 `NSWindow` / `NSTextView`。

### 可用的颜色名

| 名字 | 用途 |
|---|---|
| `background` | 编辑器背景 |
| `plain` | 普通文字 / 标识符 |
| `selection` | 选中背景 |
| `currentLine` | 当前行高亮 |
| `cursor` | 光标 |
| `keyword` `type` `number` `string` `comment` `preprocessor` `punctuation` | 语法着色 |
| `inlayHint` | 灰字标签（`name:` 那种） |
| `findMatch` `findCurrentMatch` | 查找命中 / 当前命中 |
| `errorText` `warningText` | 错误 / 警告文字色 |
| `lineNumber` `lineNumberActive` | 行号 / 当前行号 |
| `lineNumberBackground` `lineNumberSeparator` | 行号栏背景 / 分隔线 |

**只写要改的**。没写的用内置颜色，所以一个只有三行的小主题也能用。

### 校验规则

- **一个颜色写错，整个 `theme` 都不生效** —— 不会只用对的那部分。
  混着用会让界面一半是插件的色、一半是默认色，而且你没法判断错在哪
- **不认识的颜色名会被忽略**，其余照常生效。这样针对新版本写的主题在旧版本上
  也能用
- **没写 `theme` 的插件行为完全不变**。老插件不需要任何修改

### 最小可编译示例

一个只有配色的插件，不需要命令：

```swift
import Foundation

private func copyOut(_ text: String) -> UnsafePointer<CChar>? {
    let buffer = UnsafeMutablePointer<CChar>.allocate(capacity: text.utf8.count + 1)
    _ = text.withCString { strcpy(buffer, $0) }
    return UnsafePointer(buffer)
}

@_cdecl("ridecpp_plugin_entry")
public func entry() -> UnsafePointer<CChar>? {
    copyOut("""
    {
      "abi": 1,
      "theme": {
        "background": "#1E1E1E",
        "plain": "#D4D4D4",
        "keyword": "#C586C0",
        "string": "#CE9178",
        "comment": "#6A9955"
      }
    }
    """)
}
```

```bash
xcrun swiftc -emit-library -module-name midnight -O theme.swift -o midnight.dylib
```

> 没有 `commands`，所以**不需要**导出 `ridecpp_plugin_command`。

装上后在 **设置 → 插件** 里点「应用配色」。同一时间只能有一个配色生效 ——
它们是完整调色板，叠两个会得到谁都没想到的混合色。

### 全部可用的颜色名（21 个）

不提供的会退回内置颜色，所以**只写想改的**也可以；但全给出来才是一套完整主题。

| 颜色名 | 作用 |
|---|---|
| `background` | 编辑区背景 |
| `plain` | 普通代码文字 |
| `selection` | 选区背景 |
| `currentLine` | 当前行高亮 |
| `cursor` | 光标 |
| `keyword` | 关键字 `int` `for` `return` |
| `type` | 类型 `std::string` `vector` |
| `number` | 数字字面量 |
| `string` | 字符串 `"abc"` |
| `comment` | 注释 |
| `preprocessor` | `#include` 这类预处理行 |
| `punctuation` | 括号、分号、运算符 |
| `inlayHint` | 灰色标签（`name:` / `: int`） |
| `findMatch` | 查找匹配 |
| `findCurrentMatch` | 当前查找项 |
| `errorText` | 错误文字 |
| `warningText` | 警告文字 |
| `lineNumber` | 行号 |
| `lineNumberActive` | 当前行行号 |
| `lineNumberBackground` | 行号栏背景 |
| `lineNumberSeparator` | 行号栏分隔线 |

格式**只能是** `#RRGGBB`。简写 `#FFF`、带透明度 `#RRGGBBAA`、颜色名 `red` 都会被拒绝 ——
整个 theme 一起拒绝，不会只应用一半（那样你没法判断是哪个值写错了）。

---

## 热重载

改了插件的 `.dylib` 之后，不用重启整个应用：**设置 → 插件 → 重载**。

宿主把库复制到临时目录再加载（同一个路径 `dlopen` 会返回旧镜像，新代码不会生效），
所以每次重载会多映射一份，几 MB 内存。旧的不会被卸载 —— Swift 的 dylib 卸载不安全。

开发插件时的典型循环：

```bash
xcrun swiftc -emit-library -module-name myplugin -O main.swift -o myplugin.dylib
# 然后在设置页点「重载」
```

---

## 入口二：`ridecpp_plugin_command`

接收一段 JSON，返回一段 JSON。

### 你收到的

```json
{
  "command": "upper",
  "text": "整个文档的内容",
  "caret": 42,
  "selectionLength": 0,
  "fileName": "HomeWork.cpp"
}
```

| 字段 | 含义 |
|---|---|
| `command` | 用户点了哪个命令（对应 `commands[].id`） |
| `text` | 整个文档 |
| `caret` | 光标位置（UTF-16 偏移） |
| `selectionLength` | 选中长度，`0` 表示没有选区 |
| `fileName` | 文件名，不含路径 |

**主程序只会给你这些。**

但这**不是沙箱** —— 插件跑在 RideCPP 进程内，是普通的 Swift 代码，技术上可以用
`FileManager`、`URLSession`、`Process`。下面「插件里写什么能用」列的不是被禁止的
操作，而是**不该做的**操作：做了不会报错，但审查时会被拒，而且用户安装时默认你
是安全的。

### 你要返回的

| 返回 | 效果 |
|---|---|
| `{"action":"replace","text":"新内容"}` | 整个文档被替换（一次撤销可回退） |
| `{"action":"message","text":"提示文字"}` | 不改文本，只在状态栏显示一条消息 |
| `{"action":"none"}` | 什么都不做 |

**未知的 `action` 会被拒绝**，不会静默无操作 —— 那样会让针对新版本写的插件看起来「能用但没效果」。

---

## 入口三：`ridecpp_plugin_ui` —— 画自己的界面

声明 `{"abi": {"entry": 1, "ui": 1}}` 并导出这个符号，就能在编辑器旁边放自己的界面。

**三个条件缺一不可**：`abi` 里写 `"ui": 1`、导出 `ridecpp_plugin_ui`、
把视图加到 **`panelHost`** 里。

### `panelHost` 是唯一该放界面的地方

宿主在编辑器右侧留了一条空间，通过 `panelHost` 交给插件。编辑器会让出宽度
给你，你自己的界面就在这块里。

**千万不要**把视图加到 `window.contentView` 或 `scrollView` 上 —— 那两个是编辑器
自己的视图，动它们会让**代码直接不显示**（变成空白），而且 `⌘Z` `⌘F` 全部失效。
这不是理论风险，是真实发生过的 bug。

| 指针 | 是什么 | 能不能加子视图 |
|---|---|---|
| `panelHost` | 编辑器右侧留出的空视图 | ✅ **只有这个** |
| `window` | 编辑器所在窗口 | ❌ 会破坏布局 |
| `scrollView` | 编辑器的滚动视图 | ❌ 代码会消失 |
| `textView` | 文本视图本身 | ❌ 同上 |
| `backdrop` | 文字下方的背景图层 | 只用来画背景，不要加控件 |

### 完整示例

```swift
import AppKit

@_cdecl("ridecpp_plugin_entry")
public func entry() -> UnsafePointer<CChar>? {
    let json = #"{"abi":{"entry":1,"ui":1}}"#
    let buffer = UnsafeMutablePointer<CChar>.allocate(capacity: json.utf8.count + 1)
    _ = json.withCString { strcpy(buffer, $0) }
    return UnsafePointer(buffer)
}

/// 宿主传进来的上下文。**字段顺序即 ABI**，不要改动，也不要删字段。
struct PluginUIContext {
    var window: UnsafeMutableRawPointer?      // NSWindow
    var scrollView: UnsafeMutableRawPointer?  // NSScrollView
    var textView: UnsafeMutableRawPointer?    // NSTextView
    var backdrop: UnsafeMutableRawPointer?    // 文字下方的背景图层
    var panelHost: UnsafeMutableRawPointer?   // 编辑器右侧留出的空视图
    var version: Int                          // 接口版本
}

private var panel: NSView?
private var observer: NSObjectProtocol?

@_cdecl("ridecpp_plugin_ui")
public func ui(_ raw: UnsafeRawPointer?) -> Int32 {
    guard let raw else { return 0 }
    let context = raw.assumingMemoryBound(to: PluginUIContext.self).pointee
    guard let hostPointer = context.panelHost,
          let textPointer = context.textView else { return 0 }

    let host = Unmanaged<NSView>.fromOpaque(hostPointer).takeUnretainedValue()
    let textView = Unmanaged<NSTextView>.fromOpaque(textPointer).takeUnretainedValue()

    let label = NSTextField(labelWithString: "行数：0")
    label.frame = host.bounds
    label.autoresizingMask = [.width, .height]
    host.addSubview(label)
    panel = label

    // 内容变化时更新。宿主每次编辑都会发这个通知。
    observer = NotificationCenter.default.addObserver(
        forName: NSText.didChangeNotification, object: textView, queue: .main) { _ in
        let lines = textView.string.components(separatedBy: "\n").count
        label.stringValue = "行数：\(lines)"
    }

    return 1   // 非 0 = 挂上了
}

@_cdecl("ridecpp_plugin_ui_teardown")
public func teardown() {
    if let observer { NotificationCenter.default.removeObserver(observer) }
    panel?.removeFromSuperview()
}
```

### 多文档与进程清理

[推演的入口](examples/trace/main.swift)示范了按 `ObjectIdentifier(textView)` 保留独立会话。切换标签可能换掉外层容器。再次收到相同编辑器的挂载请求时，把已有面板移到新的 `panelHost`，同步路径和尺寸，避免重复订阅编辑通知。

支持文档生命周期通知的宿主通过 `NotificationCenter.default` 在主线程发送以下通知。两者的 `object` 都是对应的文本视图。

- `RideCPP.pluginEditorDidAttach` 在每次成功挂载后发送，`userInfo["pluginID"]` 指明插件。插件可在 UI 入口注册观察者，收到自己的挂载通知后启用按文档关闭的清理逻辑。
- `RideCPP.pluginEditorWillClose` 在确认关闭后、移除编辑器前发送。只应结束对应编辑器的任务、移除监听和面板。切换标签不会发送此通知。

旧宿主可能不发通知。管理子进程的插件应准备备用清理机制。全局 `ridecpp_plugin_ui_teardown` 仍需释放所有会话，详见[推演示例](examples/trace/README.md)。

### 尺寸和折叠

**宿主管尺寸，插件填满就行。** 不要自己设固定宽高 —— 用户可以拖动边界调整宽度，
也可以折叠整个面板（`⌥⌘0`）。把子视图的 `frame` 设成 `host.bounds` 并加
`.width/.height` 的 autoresizing，宽度变化时就会跟着走。

### 常见错误

| 现象 | 原因 |
|---|---|
| 编辑器变成空白，代码不见 | 视图加到了 `window` 或 `scrollView` 上 |
| 面板区域在，但里面什么都没有 | 忘了 `host.addSubview(...)`，或视图尺寸是 0 |
| 面板不出来 | `abi` 里没写 `"ui": 1`，或没导出 `ridecpp_plugin_ui` |
| 装了插件要重开文件才生效 | 宿主会自动重挂，这是宿主的 bug 不是你的 |
| `⌘Z` `⌘F` 突然全部失效 | 你的控件抢了键盘焦点，见下 |

### 不要抢键盘焦点

面板里的控件**必须不参与焦点**。一个可选中的文本或输入框会让焦点离开编辑器，
之后所有 `⌘` 快捷键都会失效（并发出「咚」的一声）。

```swift
label.isSelectable = false     // 只读显示，别让人选
label.isEditable = false
// 或者更彻底：整个面板不参与命中测试
override func hitTest(_ point: NSPoint) -> NSView? { nil }
```

需要输入框的插件（比如搜索面板）应当在用户点进来后把焦点**还回编辑器**，
或者明确接受「用户正在面板里打字」这个状态。

---

## 内存规则

返回的字符串由**插件**分配，RideCPP 会立刻复制走，但**不会释放**。

所以：申请了就不用管，泄漏一点比让主程序读到已释放的内存便宜得多。
反过来，**不要返回指向栈上或临时变量的指针** —— 那个内存函数返回时就没了。

```swift
// 正确：堆上分配，函数返回后仍然有效
let buffer = UnsafeMutablePointer<CChar>.allocate(capacity: n)
```

---

## 插件能做什么，不能做什么

**技术上没有限制。** 插件是链接进程里的普通 Swift 代码，`import AppKit` 之后
`NSApplication.shared` 就是整个 IDE。实测确认能做到：

- 读写任意文件、起子进程、联网
- 遍历视图树、改窗口属性、加任意界面
- 直接改文档文本（不用走命令接口）

**限制只有一条：发布前的 PR 审查。** 市场里的插件都经过人工看代码。
自己本机放的插件不受任何限制 —— 但那就等于在跑别人给的任意代码，装之前想清楚。

### 写面板时的自我约束

审查会拦下这些，也请你不要写：

| 别做 | 原因 |
|---|---|
| `exit()` / `abort()` | 直接杀掉 IDE |
| 主线程上长时间循环 | 卡死整个界面 |
| 偷偷联网 | 用户不知道你的插件在传什么 |
| 改别人的文件 | 用户不理解一个「格式化」插件为什么碰 `~/Documents` |

要联网或读文件的插件，在 PR 里说明理由 —— 可能被接受，但需要单独审查。

---

## 发布到插件市场

市场是一个 GitHub Release 加一份**只由 CI 生成**的索引。

### 步骤

1. 把 `plugin.json` 和 `<entry>.dylib` 打成一个 zip

   ```bash
   zip plugin.zip plugin.json upper.dylib
   shasum -a 256 plugin.zip
   ```

2. 传到 GitHub Release，拿到直链（**必须 https**）

3. Fork RideCPP 仓库，新建 `plugins/<你的 id>/plugin.json`：

   ```json
   {
     "id": "com.example.upper",
     "name": "转为大写",
     "version": "1.0.0",
     "author": "你的名字",
     "description": "把整个文档转成大写。",
     "entry": "upper",
     "repository": "https://github.com/you/ridecpp-upper",
     "download": {
       "url": "https://github.com/you/ridecpp-upper/releases/download/v1.0.0/plugin.zip",
       "sha256": "上一步算出来的校验和"
     },
     "capabilities": ["command"]
   }
   ```

4. 提 PR

### CI 会检查什么

| 检查 | 说明 |
|---|---|
| 目录名 == `id` | 不一致会拒绝（改 id 不改目录会静默产生孤儿条目） |
| `version` 是 `主.次.修订` | `1.0` 或 `v1` 不行 |
| `download.url` 是 https | 明文 http 会被中间人换包 |
| `sha256` 是 64 位十六进制 | 且下载后实际核对 |
| zip 里真的有 `<entry>.dylib` | 校验和只能证明「是这份字节」，不能证明「能用」 |
| dylib 里真的导出 `ridecpp_plugin_entry` | 缺了装上也加载不了 |

`plugins.json` **不要手改** —— 它由 CI 从 `plugins/` 生成，手改会被判为过期并拒绝。

### 更新插件

改你自己目录下的 `plugin.json`（版本号、下载地址、sha256），再提 PR。
不要新建目录，同一个 `id` 只能有一个。

---

## 排查

插件没出现在菜单里，先看 **设置 → 插件**：

| 显示 | 含义 |
|---|---|
| 红字「加载失败，已自动关闭：…」 | 加载时出错，具体原因就写在那行 |
| 正常显示但没有命令 | `entry` 返回的 `commands` 是空的 |
| 根本没列出来 | 目录名、`plugin.json` 位置或 JSON 格式有问题 |

**加载失败的插件会被自动关闭**，不会每次启动都崩 —— 修好后重新打开开关就行。

常见原因：

- `entry` 字段和实际文件名对不上（`entry: "upper"` 要求文件叫 `upper.dylib`）
- 少了 `@_cdecl`，符号名不对
- 声明了命令但没导出 `ridecpp_plugin_command`

---

## 完整示例

仓库里有可编译的完整例子：

```
examples/midnight/    换配色主题
examples/spacetime/   在编辑器旁边放一个分析面板
```

```bash
cd examples/spacetime && ./build.sh
```

`spacetime` 就是「怎么写面板插件」的参考实现 —— 它用 `panelHost`，
监听文本变化，并且不抢键盘焦点。

---

## 协议版本

**每个接口有各自的版本号**：

| 接口 | 当前版本 | 加版本会怎样 |
|---|---|---|
| `entry` | 1 | 描述格式不兼容 |
| `command` | 1 | 命令交换格式不兼容 |
| `ui` | 1 | UI 入口能力版本 |

描述符中的 `ui` 表示入口能力。运行时的上下文版本由 `PluginUIContext.version` 单独提供。版本 2 引入了 `panelHost`，版本 3 在 `version` 后追加了 `documentPath: UnsafePointer<CChar>?`。先确认上下文版本至少为 3 再读取路径，并在回调返回前复制字符串。

**版本不匹配直接拒绝加载**，不会「尽力兼容」—— 字段偏移读错比不加载危险得多。

旧的扁平写法 `{"abi": 1}` 仍然有效，等价于 `entry: 1, command: 1`，**不含 ui**。

# Clipy 原生菜单搜索功能设计文档

> 版本：v1.0（2026-11-26）
> 状态：设计定稿，待实现
> 适用仓库：Clipy fork（develop 分支，commit 于 2026-11-26 克隆）

---

## 1. 背景与目标

### 1.1 背景

Clipy 是 macOS 上的剪贴板扩展工具。官方 release 版不支持对剪贴板历史的文字搜索——历史菜单只能通过方向键或数字快捷键逐条翻找，这是其 GitHub issue 区多年未实现的请求。

上游 develop 分支已实现一套搜索方案（设置项 `showsSearchBar`，默认关闭），但方案为**自绘菜单窗口**（本地 Swift Package `AlternativeMenu`）：弹出菜单时整个原生 `NSMenu` 被替换为自绘窗口，顶部嵌 SwiftUI 搜索栏。观感与原生菜单存在差异，且改动面大。

### 1.2 本设计目标

在**原生 NSMenu** 顶部（"历史" section header 之上）内嵌一个 `NSSearchField` 搜索框，保持原生菜单观感与交互习惯，实现：

- 唤起面板后**直接打字即搜索**，无需先点击搜索框
- 输入实时过滤历史记录与片段
- 保持 Clipy 原有键盘习惯（空态数字快捷键、底部操作项等）

### 1.3 设计决策记录

| 决策点 | 结论 | 说明 |
|---|---|---|
| 实现路线 | 原生菜单内嵌搜索框 | 不采用上游自绘方案（AlternativeMenu） |
| 搜索范围 | 所有弹出菜单，始终同时搜历史 + 片段 | 主菜单 / 历史菜单 / 片段菜单 / 片段文件夹菜单 |
| 过滤行为 | 只留匹配项 + 底部操作项保留 | 清空搜索词恢复完整菜单 |
| 数字键归属 | 空态走原快捷键；输入态进搜索框 | 状态由搜索框是否为空天然决定 |
| 结果上限 | 历史 10 条 + 片段 10 条 | 超出显示提示 |
| 分组标题 | 去掉"历史" section header | 搜索框即历史区视觉锚点；"片断" header 保留；仅在搜索框开启时生效，关闭时保持现状 |
| 设置项 | 复用 `showsSearchBar`，语义改为原生内嵌搜索 | 设置文案不变；上游自绘代码保留不引用 |

---

## 2. 功能设计

### 2.1 交互总览

```
唤起 Clipy 面板（快捷键 / 菜单栏点击）
  → 面板弹出，搜索框自动获得焦点
  → 用户直接打字
      → 每个可打印字符进入搜索框
      → 输入变化 → 防抖 150ms → 后台查询 → 菜单实时重建为过滤结果
  → ↑↓ 在结果中移动高亮 → Enter 粘贴
  → Esc：有词时清空恢复完整菜单；无词时关闭面板
```

### 2.2 搜索框位置与样式

| 项 | 设计 |
|---|---|
| 位置 | 菜单第 0 项（"历史" section header 之上，即菜单栏面板顶部） |
| 控件 | `NSSearchField`（自定义子类，见 3.3） |
| 尺寸 | 高约 24pt，左右边距 10pt，占满菜单宽度 |
| 占位符 | "搜索"（复用现有本地化 `Text(.search)`） |
| 出现范围 | 主菜单、历史菜单、片段菜单、片段文件夹菜单 |

### 2.3 输入与实时过滤

- 面板弹出后搜索框**立即聚焦**，可打印字符（字母、数字、符号、中文 IME 输入）直接进入搜索框
- 每次输入变化触发过滤，**防抖 150ms** 后在后台线程查询（SQLite 本地查询，不阻塞菜单 tracking 循环）
- 搜索为**子串 / 分词匹配**，大小写不敏感（复用上游 `normalizeSearchText` 归一化）
- 搜索范围为**全量**：无论在哪个菜单，同时搜剪贴板历史与片段

### 2.4 键盘行为表

| 按键 | 搜索框为空 | 搜索框有内容 |
|---|---|---|
| 可打印字符 / 中文输入 | 进入搜索框，触发过滤 | 进入搜索框，触发过滤 |
| 数字 1–9 | **走原快捷键**：直接粘贴对应历史项 | 进入搜索框，触发过滤 |
| ↑ / ↓ | 菜单高亮移动（系统默认） | 从搜索框转出，在过滤结果中移动高亮 |
| Enter | —（无输入无行为） | 粘贴高亮项；无高亮时粘贴第一条结果 |
| Esc | 关闭面板（系统默认） | 清空搜索词，恢复完整菜单 |
| ⌘, 等修饰键组合 | 不拦截，正常走菜单快捷键 | 不拦截，正常走菜单快捷键 |

### 2.5 数字键双态规则（关键交互）

状态完全跟随搜索框内容，**无额外状态变量**：

```
按键 → menu → 搜索框 performKeyEquivalent：
  ├─ 搜索框为空 + 数字键 → 返回 false
  │    → 事件落回 menu → 匹配历史项数字快捷键 → 直接粘贴（保留 Clipy 原习惯）
  ├─ 搜索框有内容 + 任意字符 → 返回 true → 输入进搜索框 → 实时过滤
  └─ 清空搜索框（Esc / 清除按钮）→ 自动回到空态 → 数字键恢复快捷键
```

边界情况：空态按下没有对应历史项的数字（如历史仅 5 条时按 7），menu 匹配不到 item，无动作。

### 2.6 过滤态菜单结构

有搜索词时，菜单重建为：

```
┌──────────────────────────────┐
│ [🔍 搜索词            ×]     │  ← 搜索框，带清除按钮
│ 1. (HTML) Clipy               │  ← 匹配的历史项，从 1 重新编号（无"历史"标题）
│ 2. Clipy-                     │
│ 片断                          │  ← "片断" header 保留，匹配项显示所属文件夹标题
│ 3. [常用信息] 手机号           │
│ ──────────────────────────── │
│ 清除历史                      │  ← 底部操作项保留
│ 编辑片断…                     │
│ 设置…                  ⌘,    │
│ 退出 Clipy                    │
└──────────────────────────────┘
```

- 匹配项**从 1 重新编号**，数字快捷键可直接选结果
- 无历史匹配 / 无片段匹配时对应 section 整体不显示
- 全部无结果时显示占位文案（复用上游 `noSearchResults` 本地化字符串）
- 超过上限显示提示（历史 10 条 + 片段 10 条）

### 2.7 搜索范围与匹配规则

| 内容类型 | 匹配字段 | 说明 |
|---|---|---|
| 纯文本历史 | 文本内容 | 子串匹配 |
| HTML 历史 | 提取后的纯文本 | 与菜单标题、tooltip 一致 |
| 图片历史 | 无文字内容 | 不参与文字匹配（仅当类型名可匹配时出现） |
| 文件历史 | 文件路径 / 文件名 | 子串匹配 |
| 片段 | 片段标题 + 内容 | 同时返回所属文件夹标题用于展示 |

### 2.8 结果上限

- 历史 10 条、片段 10 条（超出部分不显示，菜单保持精简）
- 达到上限时不做特殊提示（与上游行为对齐，结果按排序自然截断）

### 2.9 设置项

- 复用现有开关 `showsSearchBar`（设置 > 菜单 > "在快捷菜单中显示搜索栏"），**语义变更**为"原生菜单内嵌搜索框"，默认关闭不变
- 上游自绘方案代码（`AlternaiveSearchMenu` / `AlternativeMenuBuilder` / `AlternativeMenuSearchBar` / `AlternativeMenu` 包）**保留不删除、不引用**，便于日后对照或恢复

---

## 3. 软件实现设计

### 3.1 架构与数据流

```
MenuManager (弹出入口)
    └─ NSMenuBuilder.makeMainMenu / makeHistoryMenu / makeSnippetMenu / makeSnippetFolderMenu
           └─ 第 0 项: SearchFieldMenuItem (view = MenuSearchField: NSSearchField)
                  │  performKeyEquivalent 拦截可打印字符（数字键按空态/输入态分流）
                  │  onChange（防抖 150ms）
                  ▼
           后台线程: pasteboardHistoryRepository.searchHistoryDetails(...)
                     snippetRepository.searchSnippets(...)        ← 复用上游现成实现
                  ▼
           回主线程: 重建菜单 items（匹配项重新编号 + 底部操作项）
                  ▼
           menu.highlightItem / performActionForItem ← ↑↓ / Enter 键盘导航
```

### 3.2 模块划分

| 类别 | 文件 / 模块 | 变更 |
|---|---|---|
| 新增 | `Sources/Menus/Components/MenuSearchField.swift` | `NSSearchField` 子类：字符拦截、自动聚焦、↑↓/Enter/Esc 按键语义 |
| 新增 | `Sources/Menus/MenuSearchCoordinator.swift` | 每菜单搜索上下文：items 快照、150ms 防抖、后台搜索、过滤态菜单重建 |
| 修改 | `Sources/Menus/NSMenuBuilder.swift` | 各 `make*Menu` 在第 0 项插入搜索框 item；`showsSearchBar` 开启时不加"历史" header |
| 修改 | `Sources/Managers/MenuManager.swift` | 移除自绘菜单分流；`updateMenus` 注册三个菜单到 coordinator；监听 `showsSearchBar` 开关变化 |
| 修改 | `Clipy.xcodeproj/project.pbxproj` | 注册两个新源文件（传统 group 结构，非同步组） |
| 复用 | `Sources/Repositories/PasteboardHistoryRepository.swift` | `searchHistoryDetails(query:sortsByCreatedAt:includesThumbnailAsset:limit:)` |
| 复用 | `Sources/Repositories/SnippetRepository.swift` | `searchSnippets(query:folderID:limit:)` → 返回含 `folderTitle` |
| 复用 | `Sources/Menus/NSMenuBuilder.swift` 既有方法 | `makeClipMenuItem` / `makeSnippetMenuItem(snippet, folderTitle:...)` |
| 复用 | 本地化字符串 | `Text(.search)` / `noSearchResults` 等 |
| 不动 | `AlternaiveSearchMenu.swift` / `AlternativeMenuBuilder.swift` / `AlternativeMenuSearchBar.swift` / `Packages/AlternativeMenu` | 保留不引用 |

### 3.3 关键技术机制

#### 3.3.1 NSMenu 模态 tracking 与键盘事件流

NSMenu 弹出后进入模态 tracking 循环，键盘事件默认不会流向 menu item 内嵌 view。AppKit 的事件分派顺序：

```
keydown → NSMenu tracking
  → ① 询问当前 first responder（我们的搜索框）performKeyEquivalent
      → 返回 true：事件终止（字符进搜索框）
      → 返回 false：② menu 自身匹配 item keyEquivalent（数字快捷键、⌘, 等）
```

这决定了实现策略：**拦截逻辑全部做在搜索框子类内**，不侵入 NSMenu tracking 机制本身，原生菜单的滚动、子菜单、修饰键快捷键均不受影响。

#### 3.3.2 MenuSearchField 子类职责

| 职责 | 实现方式 |
|---|---|
| 可打印字符拦截 | 重写 `performKeyEquivalent(_:)`，可打印字符返回 `true`（输入进 field） |
| 数字键双态 | `text.isEmpty` 时对数字返回 `false`（落回 menu 走快捷键），否则返回 `true` |
| 自动聚焦 | `menuWillOpen` 时机 + `DispatchQueue.main.async` 将 field 设为 `window.firstResponder` |
| ↑↓ 导航 | 重写 `moveUp:` / `moveDown:`：计算下一个可选中 item，调 `menu.highlightItem(_:)` |
| Enter 粘贴 | 重写 `insertNewline:`：对高亮项调 `menu.performActionForItem(at:)`（无高亮取第一条结果） |
| Esc 双语义 | 重写 `cancelOperation:`：有词清空并重建菜单，无词不拦截（走系统关闭面板） |
| 焦点保持 | 菜单重建 items 后重新聚焦 field，保持输入连续性 |

#### 3.3.3 菜单动态重建

- 菜单处于 tracking 状态时允许增删 items（系统 Help 菜单即此模式）
- 重建策略：保留底部操作项的 NSMenuItem 实例引用，仅增删/替换历史与片段区的 items，降低闪烁与滚动位置重置概率
- 重建后如焦点丢失，立即重新聚焦搜索框

#### 3.3.4 异步搜索与防抖

- 输入变化 → 150ms 防抖 → `Task` 切后台线程执行两个 Repository 查询 → 回主线程更新 items
- 新输入到来时取消上一个搜索 Task（`Task.cancel()`），避免过期结果覆盖
- 空查询：直接恢复初始完整菜单，不发起查询

### 3.4 设置项变更

```swift
// AppStorageValues.swift — 语义注释更新，key 不变（已有用户设置不丢失）
static var showsSearchBar: Self {
    Self[.appStorage(AppStorageKeys.showsSearchBar.rawValue), default: false]
}
```

`MenuManager.popUpMenu` 分流逻辑：

```
showsSearchBar == false → popUp(原生菜单)（现状行为）
showsSearchBar == true  → popUp(原生菜单 + 内嵌搜索框)（新行为，替代 AlternaiveSearchMenu）
```

### 3.5 边界情况与风险

| # | 风险 | 应对 |
|---|---|---|
| 1 | tracking 中重建 items 可能闪烁 / 滚动位置重置 | 保留底部 items 实例、只增删结果区；实测后如仍明显再优化 |
| 2 | 中文 IME 组合输入在菜单模态循环内的行为 | 系统 Help 菜单支持 IME，理论可行；阶段 1 优先实测 |
| 3 | 子菜单弹出时父菜单搜索框失焦 | 属预期；片段文件夹子菜单内不再嵌搜索框 |
| 4 | 搜索结果里片段文件夹标题过长 | 沿用 `makeSnippetMenuItem` 现有截断逻辑 |
| 5 | 历史含大量图片项时搜索匹配无文本 | 图片项不参与文字匹配，自然不出现 |
| 6 | 构建环境要求 macOS 26 + Xcode 27 | 需本机对应 Xcode；菜单 UI 以手动验证为主 |

### 3.6 验证方式

- 菜单 UI 无自动化 UI 测试，以手动场景清单验证：
  1. 空态数字键粘贴对应历史项；输入态数字进搜索框
  2. 中文 / 英文 / 符号输入均触发过滤；清空恢复完整菜单
  3. ↑↓ 高亮、Enter 粘贴（含无高亮取第一条）、Esc 双语义
  4. 四类菜单（主 / 历史 / 片段 / 片段文件夹）均可用
  5. 设置开关关闭时行为与现状完全一致
  6. 无结果占位、上限截断
  7. IME 组合输入正常

---

## 4. 实施步骤

| 阶段 | 内容 | 验证 |
|---|---|---|
| 1 | 搜索框内嵌 + 自动聚焦 + 字符输入（不接过滤） | 最大风险点（tracking 事件流）先行验证 |
| 2 | 接 Repository 搜索 + 过滤态菜单动态重建 | 输入即过滤 |
| 3 | 键盘导航（↑↓ / Enter / Esc）+ 边界情况 | 2.4 键盘行为表全量过一遍 |
| 4 | `showsSearchBar` 接线 + 本地化 + 收尾 | 3.6 验证清单 |

## 5. 原型图

交互原型见 `docs/search-prototype.html`（浏览器打开），展示"初始完整菜单"与"输入过滤态"两个状态的视觉与结构对照。
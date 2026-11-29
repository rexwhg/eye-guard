# EyeGuard 👁

原生 macOS 菜单栏 **用眼守护**工具：20-20-20 远眺、起身拉伸提醒、屏幕时长统计与「用眼负荷百分比」。

单个 Swift 文件 + AppKit，**零第三方依赖、不联网、不上传任何数据、没有订阅和付费墙**。

```
 ● 62%        ← 菜单栏：今日屏幕时长占额度百分比，绿 / 橙 / 红
```

## 功能

### 1. 用眼负荷百分比（菜单栏常驻）

- 菜单栏直接显示今日屏幕时长占「每日额度」的百分比，并按阈值换色：
  | 百分比 | 颜色 | 含义 |
  |---|---|---|
  | `< 60%` | 🟢 绿 | 轻松 |
  | `60% – 85%` | 🟠 橙 | 偏多 |
  | `≥ 85%` | 🔴 红 | 过量 |
- 额度可设 6 / 8 / 10 / 12 小时，默认 8 小时。
- 鼠标悬停菜单栏图标 → 精确到分钟的今日屏幕时长。

### 2. 两级休息提醒

| 层级 | 默认 | 作用 |
|---|---|---|
| 微休息（远眺） | 每 20 分钟 / 20 秒 | 看 6 米外的东西，松开睫状肌 |
| 长休息（起身） | 每 45 分钟 / 5 分钟 | 全屏遮罩 + 分步拉伸指引，真的站起来 |

- 全屏遮罩：深色背景、大号倒计时、进度条，`Esc` 或按钮可跳过。
- 长休息遮罩每 25 秒自动切换一条拉伸指令（颈部侧拉 / 肩胛骨后收 / 站起转身 / 手腕伸展 / 远眺 / 髋屈肌 / 4-7-8 呼吸 / 眼球转动），共 8 条循环。
- 「5 分钟后再提醒」按钮：开会时顺手推后。

### 3. 空闲检测

离开键盘鼠标超过 3 分钟视为「已经休息过」，自动不累计屏幕时长、并把两级计时器重置——
回到工位不会一坐下就被糊一脸遮罩。

### 4. 屏幕时长统计

- 按天累计（只记总时长，不记录任何窗口标题 / 内容 / 键击）。
- 菜单里 7 日 sparkline + 日均。
- 「打开统计面板」：近 14 天柱状图，柱子按负荷上色，虚线为每日额度参考线，附本周合计与日均。
- 数据存在 `~/Library/Application Support/EyeGuard/stats.json`，纯本地 JSON，可随时删。

### 5. 其他

- `⌘B` 立即远眺，`⌘L` 立即起身，`⌘P` 暂停，`⌘R` 重置本轮，`⌘S` 统计面板。
- 所有间隔 / 时长 / 额度都在菜单里改，写 `UserDefaults`，重启保留。
- 菜单栏应用（`LSUIElement`），不占 Dock。

## 安装

### dmg

从 [Releases](../../releases) 下载 `EyeGuard-1.0.0.dmg`，双击挂载，把 EyeGuard 拖进 Applications。

首次打开会被 Gatekeeper 拦（ad-hoc 签名，未公证）：

```bash
xattr -dr com.apple.quarantine /Applications/EyeGuard.app
```

### 从源码构建

需要 Xcode Command Line Tools（`xcode-select --install`）。

```bash
git clone https://github.com/RexWHuang/eye-guard.git
cd eye-guard
./build.sh                 # 产出 dist/EyeGuard.app 与 dist/EyeGuard-1.0.0.dmg
open dist/EyeGuard.app
```

只想要可执行文件、不要 .app：

```bash
swiftc -O -o EyeGuard EyeGuard.swift -framework AppKit && ./EyeGuard
```

### 开机自启

系统设置 → 通用 → 登录项 → `+` 选 EyeGuard.app。或：

```bash
osascript -e 'tell application "System Events" to make login item at end with properties {path:"/Applications/EyeGuard.app", hidden:false}'
```

## 自检 / 演示

```bash
EYEGUARD_DEMO=rest EYEGUARD_DEMO_SEC=8 ./dist/EyeGuard.app/Contents/MacOS/EyeGuard   # 2 秒后弹 8 秒长休息遮罩
EYEGUARD_DEMO=micro ./dist/EyeGuard.app/Contents/MacOS/EyeGuard                       # 微休息遮罩
EYEGUARD_DEMO_STATS=1 ./dist/EyeGuard.app/Contents/MacOS/EyeGuard                     # 直接打开统计面板
```

## 实现要点

- `NSStatusItem` + `attributedTitle` 做彩色百分比（`NSColor` 直接进菜单栏）。
- `NSWindow(level: .screenSaver)` 做全屏遮罩，`canBecomeKey` + `keyDown` 处理 Esc。
- 空闲判定用 `CGEventSource.secondsSinceLastEventType(.combinedSessionState, …)`，不申请任何额外权限。
- 统计每 15 秒落盘一次；退出时强制 flush。
- 图标由 `make-icon.swift` 用 AppKit 现画（`NSBezierPath` 眼睛 + 渐变底），不依赖设计素材。

## 隐私

没有网络代码，没有第三方 SDK，没有账号。唯一的写盘是 `~/Library/Application Support/EyeGuard/stats.json` 和 `UserDefaults`。

## 与商业同类产品的关系

功能思路来自 20-20-20 规则（美国验光协会）与市面常见的用眼健康 App 的公开功能点，
代码 100% 原创，不含任何第三方软件的代码、资源或授权逻辑。

## License

MIT

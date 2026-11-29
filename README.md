# EyeGuard 👁

原生 macOS 菜单栏 **用眼守护**：短休（20-20-20 远眺）+ 长休（起身拉伸）**独立配置**，屏幕时长统计与「用眼负荷百分比」。

单个 Swift 文件 + AppKit。**零第三方依赖、不联网、不上传数据、没有订阅**。
空闲时实测 **0.0% CPU / 12–15 MB 内存 / 3 线程**（`./bench.sh` 可复现）。

```
 ● 62%        ← 菜单栏：今日屏幕时长占额度百分比，绿 / 橙 / 红
```

## 短休 / 长休 独立配置

两级计时器各自独立，互不干扰；长休结束后自动把短休也重置。

| | 短休（远眺） | 长休（起身） |
|---|---|---|
| 默认 | 每 20 分钟 / **50 秒** | 每 45 分钟 / 5 分钟 |
| 作用 | 看 6 米外，松开睫状肌 | 全屏遮罩 + 分步拉伸，真的站起来 |
| 遮罩 | 大号倒计时 + 进度条 | 同上 + 每 25 秒切换一条拉伸指令 |
| 开关 | 可单独关闭 | 可单独关闭 |
| 可调间隔 | 15 / 20 / 25 / 30 / 45 分钟 | 30 / 45 / 60 / 90 分钟 |
| 可调时长 | 30 / 45 / **50** / 60 / 90 秒 | 3 / 5 / 10 分钟 |

### 一键方案（同时设定短休 + 长休）

| 方案 | 短休 | 长休 |
|---|---|---|
| 20-20-20 经典（20 秒） | 20 分 / 20 秒 | 45 分 / 5 分 |
| 20-20-20 · 一分钟版 | 20 分 / 50 秒 | 45 分 / 5 分 |
| 番茄 25 / 5 | 25 分 / 45 秒 | 25 分 / 5 分 |
| 45 / 5 久坐友好 | 45 分 / 50 秒 | 45 分 / 5 分 |
| 90 / 10 深度工作 | 45 分 / 50 秒 | 90 分 / 10 分 |

## 长休：八条拉伸全部过一遍

长休不是「随机提醒一句」，而是**带着你按顺序走完全部 8 条**：整段时间按各条的权重等比分配，
一条不漏，遮罩上显示「第 3 / 共 8 条 · 本条约 31 秒」。

内置 8 条（全部起身完成，幅度比短休大）：

| # | 动作 | 重点 |
|---|---|---|
| 1 | 颈部 + 肩绕环 | 肩颈预热 |
| 2 | 站姿体侧伸展 | 腰侧 / 肋骨 |
| 3 | 开胸扩肩 | 胸椎、圆肩 |
| 4 | **髋屈肌弓步** | 久坐最紧的髋前侧 |
| 5 | **站姿腿后侧** | 大腿后侧、下背 |
| 6 | **大腿前侧 + 小腿提踵** | 股四头、小腿 |
| 7 | 臀肌 4 字拉伸 | 臀部 / 梨状肌 |
| 8 | 深蹲 + 远眺收尾 | 收尾动一下 + 眼睛回到远景 |

时长换算（默认长休 5 分钟）：31 / 31 / 31 / 44 / 44 / 38 / 44 / 37 秒；改成 10 分钟则每条约 60–90 秒。
`←` `→` 可手动前后跳，跳过的部分会把剩余时间重新均分给后面几条，仍然走完全部。

## 界面与交互

- **菜单栏**：7.5pt 矢量状态点 + 等宽数字 + 弱化 `%` 建立层级；暂停 / 休息态用 SF Symbols 图标切换语义，无 emoji 噪音。悬停提示只显示已启用的提醒项。
- **菜单**：收拢为「状态概览 / 休息控制 / 统计导出 / 休息方案 / 提示方式 / 高级设置 / 退出」7 组，数值用制表位右对齐；低频参数、拉伸 JSON、重置收进「高级设置」，子菜单标题直接显示当前值（如「短休间隔　20 分钟」）。
- **全屏遮罩**：`NSVisualEffectView` 毛玻璃 + 深浅色自动适配；环形矢量倒计时（`CAShapeLayer`，1 Hz 只改 `strokeEnd`，无每帧重绘）；长休拉伸做成卡片，带「第 n / 共 m 条」胶囊与淡入淡出切条；进出场整体淡入淡出；支持 `Esc` / `空格` / `←` `→` 键盘操作。
- **统计面板**：卡片化布局（标题状态胶囊 + 3 栏 KPI + 图表卡片）；Y 轴整小时刻度与网格、额度虚线内联标签、今日柱描边高亮、hover 日期气泡（`NSTrackingArea`，零轮询）、空数据态文案；原地无闪烁刷新。
- **HUD 温和浮窗**：368×112 系统通知风格毛玻璃，SF Symbol 徽标，正文两行截断，滑入淡出。
- **深浅色**：所有颜色走 `NSColor(name:dynamicProvider:)` 动态色板，切外观实时刷新图层，不写死只适合深色的值。
- **可访问性**：状态栏、遮罩标题/环形倒计时/拉伸卡片/按钮、HUD、图表均补中文 `accessibilityLabel`。

## 休息提示方式（三档）

| 方式 | 行为 |
|---|---|
| 全屏遮罩（强制） | 默认。所有显示器一起盖住，必须按 Esc 才能跳过 |
| 通知中心（温和） | 只发系统通知 / 右上角 HUD 浮窗，不抢屏幕、不打断会议 |
| 混合：短休通知 + 长休全屏 | 20 分钟那次只轻推一下，45 分钟那次认真起来 |

温和模式点击通知的「现在休息」可随时升级成全屏引导；未授权通知权限时自动回退到内置 HUD 浮窗（零权限依赖）。

## 拉伸指令（可编辑 JSON）

首次启动自动生成 `~/Library/Application Support/EyeGuard/steps.json`，改完保存即生效（菜单里也有「重新加载 / 恢复内置默认」）：

```json
{
  "version": 1,
  "steps": [
    {
      "title": "颈部侧拉",
      "detail": "头慢慢倒向一侧肩膀，感受对侧脖子被拉开，另一侧肩膀往下沉，保持 15 秒换边。",
      "seconds": 25
    }
  ]
}
```

- `title` / `detail` 必填，`seconds` 是**权重**：各条按权重等比瓜分整段长休时长（默认 25，最小 5），因此总时长变了也不用改文件。
- 数组顺序即播放顺序，**每条都会走到**（想跳过某条就把它从数组里删掉）。
- JSON 写坏时自动回退到内置 8 条，并在菜单里显示解析错误原因，不会静默失效。
- `version: 1` 的老默认文件（内容与内置完全一致）会自动升级到 `version: 2`；你自己改过的一律不动。

## 多显示器

长休遮罩会同时覆盖**所有**显示器（每块屏独立窗口，`level = .screenSaver`），主屏放按钮，副屏只放倒计时与拉伸指令。

## 用眼负荷百分比

菜单栏常驻显示今日屏幕时长占「每日额度」的比例，按阈值换色：

| 百分比 | 颜色 | 含义 |
|---|---|---|
| `< 60%` | 🟢 绿 | 轻松 |
| `60% – 85%` | 🟠 橙 | 偏多 |
| `≥ 85%` | 🔴 红 | 过量 |

额度可选 6 / 8 / 10 / 12 小时，默认 8 小时。悬停图标看精确时长与两级倒计时。

## 屏幕时长统计

- 按天累计，只记总时长（不记录窗口标题、内容、键击）。
- 菜单内：近 7 天 sparkline + 日均。
- 统计面板（`⌘S`）：近 14 天柱状图，柱子按负荷上色，虚线为每日额度参考线，附本周合计与日均。
- **导出 CSV**（`⌘E`）：`date,seconds,hours,percent_of_budget,level`，一次导出全部历史，导出后在 Finder 中定位。
- 数据在 `~/Library/Application Support/EyeGuard/stats.json`，纯本地 JSON，随时可删。

## 低功耗设计

| 手段 | 做法 |
|---|---|
| 降采样 | 常态 **5 秒一次**采样（0.2 Hz），只在距下次休息 < 60 秒时升到 1 秒，避免误点 |
| 单次定时器链 | `Timer(repeats:false)` 每次重新排程，带 `tolerance = 20%`，交给系统合并唤醒 |
| 墙钟增量 | 用 `Date()` 差值累加，不靠 tick 计数；App Nap 降频也不会让计时变慢 |
| 睡眠停摆 | `screensDidSleep` / `willSleep` / 锁屏 → 定时器直接销毁；唤醒后重置并恢复 |
| 按需重绘 | 菜单栏只在**百分比数值或颜色档位变化**时重设 `attributedTitle`（缓存 key 比对） |
| 菜单延迟渲染 | 菜单文本在 `menuWillOpen` 才刷新，后台不做无用字符串拼接 |
| 遮罩即定时器 | 唯一的 1 Hz 定时器只在遮罩存活期间存在，结束立刻 `invalidate` |
| 无权限轮询 | 空闲判定用 `CGEventSource.secondsSinceLastEventType`，不需要辅助功能授权 |
| 无网络 | 没有 URLSession，没有 SDK，不申请任何网络 entitlement |
| JSON 热加载 | `steps.json` 只在打开菜单 / 开始休息时比一次 mtime，无文件监听、无轮询 |
| 动画只在必要时 | 淡入淡出仅在遮罩进出场与拉伸切条时触发（`NSAnimationContext`），不跑常驻动画；环形进度 1 Hz 改 `strokeEnd`，无 `CVDisplayLink` |

实测（macOS，Apple Silicon，静置 60 秒）：

```
PID    %CPU  MEM   POWER   线程
43786  0.0   10M   0.0     3
```

## 安装

### dmg

从 [Releases](../../releases) 下载最新 `EyeGuard-x.y.z.dmg`，双击挂载，拖进 Applications。

未公证（ad-hoc 签名），首次打开若被拦：

```bash
xattr -dr com.apple.quarantine /Applications/EyeGuard.app
```

### 源码构建

需要 Xcode Command Line Tools（`xcode-select --install`）。

```bash
git clone https://github.com/rexwhg/eye-guard.git
cd eye-guard
./build.sh                 # → dist/EyeGuard.app 与 dist/EyeGuard-x.y.z.dmg
open dist/EyeGuard.app
```

只要可执行文件：

```bash
swiftc -O -o EyeGuard EyeGuard.swift -framework AppKit && ./EyeGuard
```

### 开机自启

系统设置 → 通用 → 登录项 → `+` 选 EyeGuard.app。

## 快捷键

| 键 | 动作 |
|---|---|
| `⌘B` | 立即远眺（短休） |
| `⌘L` | 立即起身拉伸（长休） |
| `⌘P` | 暂停 / 继续 |
| `⌘R` | 重置本轮计时 |
| `⌘S` | 统计面板 |
| `⌘E` | 导出 CSV |
| `空格` | 遮罩内：长休「5 分钟后再提醒」/ 短休跳过 |
| `←` `→` | 遮罩内手动切换上一条 / 下一条拉伸指令 |
| `Esc` | 跳过当前遮罩 |

## 自检 / 演示

```bash
EYEGUARD_DEMO=rest  EYEGUARD_DEMO_SEC=8 ./dist/EyeGuard.app/Contents/MacOS/EyeGuard  # 2 秒后弹 8 秒长休遮罩
EYEGUARD_DEMO=micro ./dist/EyeGuard.app/Contents/MacOS/EyeGuard                      # 短休遮罩
EYEGUARD_DEMO_STATS=1 ./dist/EyeGuard.app/Contents/MacOS/EyeGuard                    # 直接开统计面板
EYEGUARD_DEMO=gentle ./dist/EyeGuard.app/Contents/MacOS/EyeGuard                     # 温和模式（通知 / HUD）
EYEGUARD_DEMO_CSV=/tmp/eg.csv ./dist/EyeGuard.app/Contents/MacOS/EyeGuard            # 直接导出 CSV
EYEGUARD_DUMP_SCHEDULE=300 ./dist/EyeGuard.app/Contents/MacOS/EyeGuard               # 打印 300 秒长休的指令分配表
```

## 实现要点

- `NSStatusItem` + `attributedTitle` 做彩色百分比。
- `NSWindow(level: .screenSaver)` 全屏遮罩，`canBecomeKey` + `keyDown` 处理 `Esc`。
- 图标由 `make-icon.swift` 用 `NSBezierPath` 现画（渐变底 + 眼睛），不依赖设计素材。
- 统计每累计 30 秒落盘一次，退出 / 睡眠前强制 flush。

## 隐私

没有网络代码，没有第三方 SDK，没有账号。唯一写盘：`stats.json` 与 `UserDefaults`。

## 与商业同类产品的关系

功能思路来自 20-20-20 规则（美国验光协会）与同类用眼健康 App 的**公开功能点**，
代码 100% 原创，不含任何第三方软件的代码、资源或授权校验逻辑。

## License

MIT

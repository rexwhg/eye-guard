import AppKit
import Foundation

// ============================================================
//  EyeGuard — 原生 macOS 用眼守护（20-20-20 + 起身拉伸 + 屏幕时长统计）
//  零依赖 / 不联网 / 无订阅
// ============================================================

// MARK: - 设置

enum Settings {
    private static let d = UserDefaults.standard
    /// 微休息（远眺）间隔，分钟
    static var microIntervalMin: Int {
        get { d.object(forKey: "microIntervalMin") as? Int ?? 20 }
        set { d.set(newValue, forKey: "microIntervalMin") }
    }
    /// 微休息时长，秒
    static var microBreakSec: Int {
        get { d.object(forKey: "microBreakSec") as? Int ?? 20 }
        set { d.set(newValue, forKey: "microBreakSec") }
    }
    /// 长休息（起身拉伸）间隔，分钟
    static var restIntervalMin: Int {
        get { d.object(forKey: "restIntervalMin") as? Int ?? 45 }
        set { d.set(newValue, forKey: "restIntervalMin") }
    }
    /// 长休息时长，秒
    static var restBreakSec: Int {
        get { d.object(forKey: "restBreakSec") as? Int ?? 300 }
        set { d.set(newValue, forKey: "restBreakSec") }
    }
    /// 每日屏幕时长额度，小时（用于百分比与红黄绿）
    static var dailyBudgetHours: Int {
        get { d.object(forKey: "dailyBudgetHours") as? Int ?? 8 }
        set { d.set(newValue, forKey: "dailyBudgetHours") }
    }
    /// 离开键盘多少秒算“已休息”
    static var idleResetSec: Int {
        get { d.object(forKey: "idleResetSec") as? Int ?? 180 }
        set { d.set(newValue, forKey: "idleResetSec") }
    }
}

// MARK: - 工具

func fmtClock(_ s: Int) -> String {
    let s = max(0, s)
    return String(format: "%02d:%02d", s / 60, s % 60)
}

func fmtDuration(_ s: Int) -> String {
    if s < 60 { return "\(s)秒" }
    let h = s / 3600, m = (s % 3600) / 60
    if h == 0 { return "\(m)分钟" }
    return m == 0 ? "\(h)小时" : "\(h)小时\(m)分"
}

/// 用眼负荷配色：<60% 绿、60-85% 橙、>=85% 红
func loadColor(_ ratio: Double) -> NSColor {
    switch ratio {
    case ..<0.6: return NSColor(calibratedRed: 0.20, green: 0.78, blue: 0.45, alpha: 1)
    case ..<0.85: return NSColor(calibratedRed: 1.00, green: 0.62, blue: 0.04, alpha: 1)
    default: return NSColor(calibratedRed: 1.00, green: 0.27, blue: 0.23, alpha: 1)
    }
}

func loadLabel(_ ratio: Double) -> String {
    switch ratio {
    case ..<0.6: return "轻松"
    case ..<0.85: return "偏多"
    default: return "过量"
    }
}

let sparkChars = ["▁", "▂", "▃", "▄", "▅", "▆", "▇", "█"]

func sparkline(_ values: [Int]) -> String {
    guard let mx = values.max(), mx > 0 else {
        return String(repeating: sparkChars[0], count: values.count)
    }
    return values.map { v -> String in
        let idx = min(sparkChars.count - 1, Int(Double(v) / Double(mx) * Double(sparkChars.count - 1)))
        return sparkChars[idx]
    }.joined()
}

// MARK: - 屏幕时长统计（本地 JSON，按天）

final class StatsStore {
    static let shared = StatsStore()

    private var daily: [String: Int] = [:]
    private var dirty = 0
    private let dir: URL
    private let file: URL
    private static let dayFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private init() {
        let fm = FileManager.default
        dir = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("EyeGuard", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        file = dir.appendingPathComponent("stats.json")
        if let data = try? Data(contentsOf: file),
           let obj = try? JSONDecoder().decode([String: Int].self, from: data) {
            daily = obj
        }
    }

    static func key(_ date: Date = Date()) -> String { dayFmt.string(from: date) }

    var today: Int { daily[Self.key()] ?? 0 }

    func addSecond() {
        daily[Self.key(), default: 0] += 1
        dirty += 1
        if dirty >= 15 { save() }
    }

    func save() {
        dirty = 0
        if let data = try? JSONEncoder().encode(daily) {
            try? data.write(to: file, options: .atomic)
        }
    }

    func resetToday() {
        daily[Self.key()] = 0
        save()
    }

    /// 最近 n 天（含今天），按日期升序
    func recent(_ n: Int) -> [(date: String, seconds: Int)] {
        var out: [(String, Int)] = []
        let cal = Calendar.current
        for i in stride(from: n - 1, through: 0, by: -1) {
            guard let day = cal.date(byAdding: .day, value: -i, to: Date()) else { continue }
            let k = Self.key(day)
            out.append((k, daily[k] ?? 0))
        }
        return out
    }

    /// 本周（近 7 天）合计
    var weekTotal: Int { recent(7).reduce(0) { $0 + $1.seconds } }
}

// MARK: - 空闲检测

enum SystemState {
    static func idleSeconds() -> TimeInterval {
        guard let any = CGEventType(rawValue: ~0) else { return 0 }
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: any)
    }
}

// MARK: - 休息遮罩

enum BreakKind {
    case micro
    case rest
}

enum BreakResult {
    case finished
    case skipped
    case postponed
}

let stretchSteps: [(String, String)] = [
    ("颈部侧拉", "头慢慢倒向一侧肩膀，感受对侧脖子被拉开，另一侧肩膀往下沉，保持 15 秒换边。"),
    ("肩胛骨后收", "双手放在大腿上，肩胛骨像夹住一支笔一样往中间收，挺胸，保持 10 秒，重复 5 次。"),
    ("站起转身", "站起来，双手叉腰，身体向左转到底停 5 秒，再向右转到底，各做 5 次。"),
    ("手腕伸展", "手臂前伸、掌心朝外，另一只手把指尖往身体方向带，保持 20 秒换手。"),
    ("远眺 20 英尺", "走到窗边，找 6 米以外的一个点盯住，不眨眼地看 20 秒，让睫状肌彻底松开。"),
    ("髋屈肌拉伸", "单膝跪地成弓步，重心前移，感受后腿髋部前侧拉伸，保持 20 秒换腿。"),
    ("深呼吸 4-7-8", "吸气 4 秒、憋 7 秒、呼气 8 秒，做 4 轮，顺手把肩膀耸一下再放下。"),
    ("眼球转动", "闭眼，眼球顺时针转 5 圈、逆时针 5 圈，动作要慢，转完轻轻按压眼眶。"),
]

final class OverlayWindow: NSWindow {
    var onEscape: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onEscape?() } else { super.keyDown(with: event) }
    }
}

final class BreakOverlay {
    private var window: OverlayWindow?
    private var timer: Timer?
    private var remaining = 0
    private var total = 0
    private var countLabel: NSTextField?
    private var bar: NSProgressIndicator?
    private var stepTitle: NSTextField?
    private var stepDetail: NSTextField?
    private var stepIndex = 0
    private var stepTicks = 0
    private var onFinish: ((BreakResult) -> Void)?
    private var kind: BreakKind = .micro

    var isShowing: Bool { window != nil }

    func show(kind: BreakKind, seconds: Int, intervalTitle: String, onFinish: @escaping (BreakResult) -> Void) {
        guard window == nil, let screen = NSScreen.main else { return }
        self.kind = kind
        self.onFinish = onFinish
        total = max(1, seconds)
        remaining = total
        stepIndex = 0
        stepTicks = 0

        let f = screen.frame
        let w = OverlayWindow(contentRect: f, styleMask: .borderless, backing: .buffered, defer: false)
        w.level = .screenSaver
        w.isOpaque = false
        w.hasShadow = false
        w.backgroundColor = NSColor(calibratedRed: 0.05, green: 0.07, blue: 0.10, alpha: 0.97)
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        w.onEscape = { [weak self] in self?.finish(.skipped) }

        let root = NSView(frame: f)

        let head = NSTextField(labelWithString: kind == .micro ? "放松眼睛" : "起来动一下")
        head.font = .systemFont(ofSize: 58, weight: .light)
        head.textColor = .white
        head.alignment = .center
        head.frame = NSRect(x: 0, y: f.height * 0.66, width: f.width, height: 76)

        let sub = NSTextField(labelWithString: kind == .micro
            ? "看向 6 米以外，20 秒就够"
            : "已经连续用眼 \(intervalTitle)，建议休息 \(fmtDuration(seconds))")
        sub.font = .systemFont(ofSize: 19)
        sub.textColor = NSColor(white: 0.70, alpha: 1)
        sub.alignment = .center
        sub.frame = NSRect(x: 0, y: f.height * 0.66 - 34, width: f.width, height: 26)

        let count = NSTextField(labelWithString: fmtClock(remaining))
        count.font = .monospacedDigitSystemFont(ofSize: 88, weight: .thin)
        count.textColor = NSColor(calibratedRed: 0.42, green: 0.88, blue: 0.76, alpha: 1)
        count.alignment = .center
        count.frame = NSRect(x: 0, y: f.height * 0.46, width: f.width, height: 110)
        countLabel = count

        let p = NSProgressIndicator(frame: NSRect(x: f.width * 0.30, y: f.height * 0.44, width: f.width * 0.40, height: 6))
        p.style = .bar
        p.isIndeterminate = false
        p.minValue = 0
        p.maxValue = Double(total)
        p.doubleValue = Double(remaining)
        p.controlSize = .small
        bar = p

        root.addSubview(head)
        root.addSubview(sub)
        root.addSubview(count)
        root.addSubview(p)

        if kind == .rest {
            let st = NSTextField(labelWithString: stretchSteps[0].0)
            st.font = .systemFont(ofSize: 26, weight: .medium)
            st.textColor = NSColor(calibratedRed: 1.0, green: 0.79, blue: 0.32, alpha: 1)
            st.alignment = .center
            st.frame = NSRect(x: f.width * 0.1, y: f.height * 0.30, width: f.width * 0.8, height: 34)
            stepTitle = st

            let sd = NSTextField(labelWithString: stretchSteps[0].1)
            sd.font = .systemFont(ofSize: 17)
            sd.textColor = NSColor(white: 0.82, alpha: 1)
            sd.alignment = .center
            sd.lineBreakMode = .byWordWrapping
            sd.maximumNumberOfLines = 3
            sd.frame = NSRect(x: f.width * 0.15, y: f.height * 0.30 - 74, width: f.width * 0.7, height: 66)
            stepDetail = sd

            root.addSubview(st)
            root.addSubview(sd)
        }

        let skip = NSButton(title: "跳过（Esc）", target: self, action: #selector(skipTapped))
        skip.bezelStyle = .rounded
        skip.font = .systemFont(ofSize: 14)
        skip.frame = NSRect(x: f.width / 2 - 190, y: 76, width: 150, height: 32)
        root.addSubview(skip)

        if kind == .rest {
            let later = NSButton(title: "5 分钟后再提醒", target: self, action: #selector(postponeTapped))
            later.bezelStyle = .rounded
            later.font = .systemFont(ofSize: 14)
            later.frame = NSRect(x: f.width / 2 + 40, y: 76, width: 150, height: 32)
            root.addSubview(later)
        }

        w.contentView = root
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        window = w

        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t

        NSSound(named: kind == .micro ? "Purr" : "Submarine")?.play()
    }

    private func tick() {
        remaining -= 1
        countLabel?.stringValue = fmtClock(remaining)
        bar?.doubleValue = Double(max(0, remaining))

        if kind == .rest {
            stepTicks += 1
            if stepTicks % 25 == 0 {
                stepIndex = (stepIndex + 1) % stretchSteps.count
                stepTitle?.stringValue = stretchSteps[stepIndex].0
                stepDetail?.stringValue = stretchSteps[stepIndex].1
            }
        }

        if remaining <= 0 { finish(.finished) }
    }

    @objc private func skipTapped() { finish(.skipped) }
    @objc private func postponeTapped() { finish(.postponed) }

    func finish(_ result: BreakResult) {
        guard window != nil else { return }
        timer?.invalidate(); timer = nil
        window?.orderOut(nil)
        window = nil
        countLabel = nil
        bar = nil
        stepTitle = nil
        stepDetail = nil
        let cb = onFinish
        onFinish = nil
        cb?(result)
    }
}

// MARK: - 统计面板

final class ChartView: NSView {
    var data: [(date: String, seconds: Int)] = []
    var budget: Int = 8 * 3600

    override func draw(_ dirtyRect: NSRect) {
        NSColor.clear.setFill()
        dirtyRect.fill()
        guard !data.isEmpty else { return }

        let left: CGFloat = 34, right: CGFloat = 12, top: CGFloat = 18, bottom: CGFloat = 30
        let chartW = bounds.width - left - right
        let chartH = bounds.height - top - bottom
        let peak = max(data.map { $0.seconds }.max() ?? 0, budget, 600)
        let n = data.count
        let gap: CGFloat = 6
        let barW = max(6, (chartW - gap * CGFloat(n - 1)) / CGFloat(n))

        // 额度参考线
        let budgetY = bounds.height - bottom - CGFloat(Double(budget) / Double(peak)) * chartH
        let dash = NSBezierPath()
        dash.move(to: NSPoint(x: left, y: budgetY))
        dash.line(to: NSPoint(x: bounds.width - right, y: budgetY))
        dash.lineWidth = 1
        dash.setLineDash([4, 4], count: 2, phase: 0)
        NSColor.secondaryLabelColor.withAlphaComponent(0.45).setStroke()
        dash.stroke()

        let labelAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .regular),
            .foregroundColor: NSColor.secondaryLabelColor,
        ]

        for (i, item) in data.enumerated() {
            let ratio = Double(item.seconds) / Double(budget)
            let h = CGFloat(Double(item.seconds) / Double(peak)) * chartH
            let x = left + CGFloat(i) * (barW + gap)
            let y = bounds.height - bottom - h

            if item.seconds > 0 {
                let path = NSBezierPath(roundedRect: NSRect(x: x, y: y, width: barW, height: max(2, h)),
                                        xRadius: min(3, barW / 2), yRadius: min(3, barW / 2))
                loadColor(ratio).withAlphaComponent(0.88).setFill()
                path.fill()
            }

            // 日期
            let day = String(item.date.suffix(5))
            let s = NSAttributedString(string: day, attributes: labelAttrs)
            let sz = s.size()
            s.draw(at: NSPoint(x: x + (barW - sz.width) / 2, y: 14))

            // 小时数
            if item.seconds > 0 {
                let hours = String(format: "%.1f", Double(item.seconds) / 3600)
                let hs = NSAttributedString(string: hours, attributes: labelAttrs)
                let hsz = hs.size()
                hs.draw(at: NSPoint(x: x + (barW - hsz.width) / 2, y: max(0, y - 12)))
            }
        }
    }
}

final class StatsWindowController {
    private var window: NSWindow?

    func show() {
        if let w = window {
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 400),
                         styleMask: [.titled, .closable, .miniaturizable],
                         backing: .buffered, defer: false)
        w.title = "EyeGuard · 屏幕时长"
        w.center()
        w.isReleasedWhenClosed = false

        let root = NSView(frame: NSRect(x: 0, y: 0, width: 620, height: 400))
        let budget = Settings.dailyBudgetHours * 3600
        let today = StatsStore.shared.today
        let ratio = Double(today) / Double(budget)

        let title = NSTextField(labelWithString: "今日 \(fmtDuration(today))  ·  \(Int(ratio * 100))% 额度（\(loadLabel(ratio))）")
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        title.textColor = loadColor(ratio)
        title.frame = NSRect(x: 20, y: 352, width: 580, height: 24)
        root.addSubview(title)

        let sub = NSTextField(labelWithString: "近 14 天（虚线 = 每日 \(Settings.dailyBudgetHours) 小时额度）　本周合计 \(fmtDuration(StatsStore.shared.weekTotal))　日均 \(fmtDuration(StatsStore.shared.weekTotal / 7))")
        sub.font = .systemFont(ofSize: 12)
        sub.textColor = .secondaryLabelColor
        sub.frame = NSRect(x: 20, y: 330, width: 580, height: 18)
        root.addSubview(sub)

        let chart = ChartView(frame: NSRect(x: 8, y: 24, width: 604, height: 296))
        chart.data = StatsStore.shared.recent(14)
        chart.budget = budget
        root.addSubview(chart)

        w.contentView = root
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        window = w
    }

    func refreshIfOpen() {
        guard let w = window, w.isVisible else { return }
        w.close()
        window = nil
        show()
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var microRemaining = 0
    private var restRemaining = 0
    private var continuous = 0
    private var paused = false
    private var idleStreak = 0

    private let overlay = BreakOverlay()
    private let statsWindow = StatsWindowController()
    private let stats = StatsStore.shared

    private var headerItem: NSMenuItem!
    private var microItem: NSMenuItem!
    private var restItem: NSMenuItem!
    private var streakItem: NSMenuItem!
    private var pauseItem: NSMenuItem!
    private var sparkItem: NSMenuItem!
    private var presetItems: [NSMenuItem] = []

    func applicationDidFinishLaunching(_ note: Notification) {
        NSApp.setActivationPolicy(.accessory)
        resetTimers()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        buildMenu()

        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        render()
        setupDemoHooks()
    }

    // MARK: 演示 / 自检钩子（ENV: EYEGUARD_DEMO=micro|rest, EYEGUARD_DEMO_SEC, EYEGUARD_DEMO_STATS）
    private func setupDemoHooks() {
        let env = ProcessInfo.processInfo.environment
        if let demo = env["EYEGUARD_DEMO"] {
            let secs = Int(env["EYEGUARD_DEMO_SEC"] ?? "") ?? 6
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self else { return }
                let kind: BreakKind = demo == "micro" ? .micro : .rest
                self.overlay.show(kind: kind, seconds: secs, intervalTitle: "\(Settings.restIntervalMin)分钟") { _ in
                    self.render()
                }
            }
        }
        if env["EYEGUARD_DEMO_STATS"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                self?.statsWindow.show()
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        stats.save()
    }

    private func resetTimers() {
        microRemaining = Settings.microIntervalMin * 60
        restRemaining = Settings.restIntervalMin * 60
        continuous = 0
    }

    // MARK: 菜单

    private func buildMenu() {
        let menu = NSMenu()

        headerItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        headerItem.isEnabled = false
        menu.addItem(headerItem)

        sparkItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        sparkItem.isEnabled = false
        sparkItem.attributedTitle = NSAttributedString(string: "", attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
            .foregroundColor: NSColor.secondaryLabelColor,
        ])
        menu.addItem(sparkItem)
        menu.addItem(.separator())

        microItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        microItem.isEnabled = false
        menu.addItem(microItem)

        restItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        restItem.isEnabled = false
        menu.addItem(restItem)

        streakItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        streakItem.isEnabled = false
        menu.addItem(streakItem)
        menu.addItem(.separator())

        menu.addItem(action("立即远眺 20 秒", #selector(microNow), "b"))
        menu.addItem(action("立即起身拉伸", #selector(restNow), "l"))
        pauseItem = action("暂停计时", #selector(togglePause), "p")
        menu.addItem(pauseItem)
        menu.addItem(action("重置本轮计时", #selector(resetRound), "r"))
        menu.addItem(action("打开统计面板…", #selector(openStats), "s"))
        menu.addItem(action("重置今日统计", #selector(resetToday), ""))
        menu.addItem(.separator())

        // 微休息间隔
        let m1 = NSMenuItem(title: "远眺间隔", action: nil, keyEquivalent: "")
        m1.submenu = presetMenu([20, 25, 30, 45], unit: "分钟", action: #selector(setMicroInterval(_:)), group: "microInt")
        menu.addItem(m1)

        // 微休息时长
        let m2 = NSMenuItem(title: "远眺时长", action: nil, keyEquivalent: "")
        m2.submenu = presetMenu([20, 30, 40, 60], unit: "秒", action: #selector(setMicroBreak(_:)), group: "microSec")
        menu.addItem(m2)

        // 长休息间隔
        let m3 = NSMenuItem(title: "起身间隔", action: nil, keyEquivalent: "")
        m3.submenu = presetMenu([45, 60, 90], unit: "分钟", action: #selector(setRestInterval(_:)), group: "restInt")
        menu.addItem(m3)

        // 长休息时长
        let m4 = NSMenuItem(title: "起身时长", action: nil, keyEquivalent: "")
        m4.submenu = presetMenu([180, 300, 600], unit: "秒", action: #selector(setRestBreak(_:)), group: "restSec")
        menu.addItem(m4)

        // 每日额度
        let m5 = NSMenuItem(title: "每日屏幕额度", action: nil, keyEquivalent: "")
        m5.submenu = presetMenu([6, 8, 10, 12], unit: "小时", action: #selector(setBudget(_:)), group: "budget")
        menu.addItem(m5)

        menu.addItem(.separator())
        menu.addItem(action("退出 EyeGuard", #selector(quit), "q"))

        statusItem.menu = menu
        refreshStates()
    }

    private func action(_ title: String, _ sel: Selector, _ key: String) -> NSMenuItem {
        let it = NSMenuItem(title: title, action: sel, keyEquivalent: key)
        it.target = self
        return it
    }

    private func presetMenu(_ values: [Int], unit: String, action sel: Selector, group: String) -> NSMenu {
        let m = NSMenu()
        for v in values {
            let it = NSMenuItem(title: "\(v) \(unit)", action: sel, keyEquivalent: "")
            it.tag = v
            it.target = self
            it.representedObject = group
            m.addItem(it)
            presetItems.append(it)
        }
        return m
    }

    private func refreshStates() {
        let current: [String: Int] = [
            "microInt": Settings.microIntervalMin,
            "microSec": Settings.microBreakSec,
            "restInt": Settings.restIntervalMin,
            "restSec": Settings.restBreakSec,
            "budget": Settings.dailyBudgetHours,
        ]
        for it in presetItems {
            guard let group = it.representedObject as? String else { continue }
            it.state = (it.tag == current[group]) ? .on : .off
        }
        pauseItem?.title = paused ? "继续计时" : "暂停计时"
    }

    // MARK: 主循环

    private func tick() {
        let idle = SystemState.idleSeconds()

        if overlay.isShowing {
            render()
            return
        }

        if idle > Double(Settings.idleResetSec) {
            // 人不在：不累计屏幕时长，视为一次休息
            idleStreak += 1
            if idleStreak == 3 {
                continuous = 0
                microRemaining = Settings.microIntervalMin * 60
                restRemaining = Settings.restIntervalMin * 60
            }
            render()
            return
        }
        idleStreak = 0

        guard !paused else { render(); return }

        stats.addSecond()
        continuous += 1
        microRemaining -= 1
        restRemaining -= 1

        if restRemaining <= 0 {
            fireBreak(.rest)
            return
        }
        if microRemaining <= 0 {
            fireBreak(.micro)
            return
        }
        render()
    }

    private func fireBreak(_ kind: BreakKind) {
        let intervalTitle = kind == .micro
            ? fmtDuration(Settings.microIntervalMin * 60)
            : fmtDuration(Settings.restIntervalMin * 60)
        let secs = kind == .micro ? Settings.microBreakSec : Settings.restBreakSec

        overlay.show(kind: kind, seconds: secs, intervalTitle: intervalTitle) { [weak self] result in
            guard let self else { return }
            switch (kind, result) {
            case (.micro, _):
                self.microRemaining = Settings.microIntervalMin * 60
            case (.rest, .postponed):
                self.restRemaining = 300
            case (.rest, _):
                self.restRemaining = Settings.restIntervalMin * 60
                self.continuous = 0
                self.microRemaining = Settings.microIntervalMin * 60
            }
            self.statsWindow.refreshIfOpen()
            self.render()
        }
        render()
    }

    private func render() {
        let budget = max(1, Settings.dailyBudgetHours * 3600)
        let ratio = Double(stats.today) / Double(budget)
        let pct = Int(ratio * 100)

        // 菜单栏：百分比 + 负荷配色
        let bar: String
        if overlay.isShowing {
            bar = "⏸ 休息中"
        } else if paused {
            bar = "⏸ \(pct)%"
        } else {
            bar = "● \(pct)%"
        }
        statusItem.button?.attributedTitle = NSAttributedString(string: bar, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: overlay.isShowing || paused ? NSColor.secondaryLabelColor : loadColor(ratio),
        ])
        statusItem.button?.toolTip = "今日屏幕 \(fmtDuration(stats.today)) / 额度 \(Settings.dailyBudgetHours) 小时（\(pct)%）"

        headerItem.title = "今日 \(fmtDuration(stats.today)) · 额度 \(Int(ratio * 100))% · \(loadLabel(ratio))"
        headerItem.attributedTitle = NSAttributedString(string: headerItem.title, attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: loadColor(ratio),
        ])

        let week = stats.recent(7)
        sparkItem.attributedTitle = NSAttributedString(
            string: "近 7 天 " + sparkline(week.map { $0.seconds }) + "  日均 " + fmtDuration(stats.weekTotal / 7),
            attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
                .foregroundColor: NSColor.secondaryLabelColor,
            ])

        microItem.title = "距离远眺　\(fmtClock(microRemaining))（每 \(Settings.microIntervalMin) 分钟 / \(Settings.microBreakSec) 秒）"
        restItem.title = "距离起身　\(fmtClock(restRemaining))（每 \(Settings.restIntervalMin) 分钟 / \(fmtDuration(Settings.restBreakSec))）"
        streakItem.title = "已连续用眼 \(fmtDuration(continuous)) · 今日按 \(pct)% 计"
    }

    // MARK: 动作

    @objc private func microNow() { fireBreak(.micro) }
    @objc private func restNow() { fireBreak(.rest) }

    @objc private func togglePause() {
        paused.toggle()
        refreshStates()
        render()
    }

    @objc private func resetRound() {
        resetTimers()
        paused = false
        refreshStates()
        render()
    }

    @objc private func openStats() {
        statsWindow.show()
    }

    @objc private func resetToday() {
        stats.resetToday()
        statsWindow.refreshIfOpen()
        render()
    }

    @objc private func setMicroInterval(_ s: NSMenuItem) {
        Settings.microIntervalMin = s.tag
        microRemaining = s.tag * 60
        refreshStates(); render()
    }

    @objc private func setMicroBreak(_ s: NSMenuItem) {
        Settings.microBreakSec = s.tag
        refreshStates(); render()
    }

    @objc private func setRestInterval(_ s: NSMenuItem) {
        Settings.restIntervalMin = s.tag
        restRemaining = s.tag * 60
        refreshStates(); render()
    }

    @objc private func setRestBreak(_ s: NSMenuItem) {
        Settings.restBreakSec = s.tag
        refreshStates(); render()
    }

    @objc private func setBudget(_ s: NSMenuItem) {
        Settings.dailyBudgetHours = s.tag
        refreshStates(); render()
    }

    @objc private func quit() {
        stats.save()
        NSApp.terminate(nil)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()

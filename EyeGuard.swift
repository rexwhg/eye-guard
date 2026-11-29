import AppKit
import Foundation

// ============================================================
//  EyeGuard — 原生 macOS 用眼守护
//  短休（远眺 20-20-20） + 长休（起身拉伸） 独立配置
//  低功耗设计：自适应采样 / wall-clock 增量 / 睡眠停摆 / 按需重绘
//  零依赖 · 不联网 · 无订阅
// ============================================================

// MARK: - 设置

/// 一套「短休 + 长休」方案
struct Scheme {
    let name: String
    let microMin: Int      // 短休间隔（分钟）
    let microSec: Int      // 短休时长（秒）
    let restMin: Int       // 长休间隔（分钟）
    let restSec: Int       // 长休时长（秒）
}

let schemes: [Scheme] = [
    Scheme(name: "20-20-20 经典", microMin: 20, microSec: 20, restMin: 45, restSec: 300),
    Scheme(name: "番茄 25 / 5", microMin: 25, microSec: 20, restMin: 25, restSec: 300),
    Scheme(name: "45 / 5 久坐友好", microMin: 45, microSec: 30, restMin: 45, restSec: 300),
    Scheme(name: "90 / 10 深度工作", microMin: 45, microSec: 20, restMin: 90, restSec: 600),
]

enum Settings {
    private static let d = UserDefaults.standard

    static var microOn: Bool {
        get { d.object(forKey: "microOn") as? Bool ?? true }
        set { d.set(newValue, forKey: "microOn") }
    }
    static var restOn: Bool {
        get { d.object(forKey: "restOn") as? Bool ?? true }
        set { d.set(newValue, forKey: "restOn") }
    }
    static var microIntervalMin: Int {
        get { d.object(forKey: "microIntervalMin") as? Int ?? 20 }
        set { d.set(newValue, forKey: "microIntervalMin") }
    }
    static var microBreakSec: Int {
        get { d.object(forKey: "microBreakSec") as? Int ?? 20 }
        set { d.set(newValue, forKey: "microBreakSec") }
    }
    static var restIntervalMin: Int {
        get { d.object(forKey: "restIntervalMin") as? Int ?? 45 }
        set { d.set(newValue, forKey: "restIntervalMin") }
    }
    static var restBreakSec: Int {
        get { d.object(forKey: "restBreakSec") as? Int ?? 300 }
        set { d.set(newValue, forKey: "restBreakSec") }
    }
    static var dailyBudgetHours: Int {
        get { d.object(forKey: "dailyBudgetHours") as? Int ?? 8 }
        set { d.set(newValue, forKey: "dailyBudgetHours") }
    }
    static var idleResetSec: Int {
        get { d.object(forKey: "idleResetSec") as? Int ?? 180 }
        set { d.set(newValue, forKey: "idleResetSec") }
    }

    static func apply(_ s: Scheme) {
        microIntervalMin = s.microMin
        microBreakSec = s.microSec
        restIntervalMin = s.restMin
        restBreakSec = s.restSec
    }

    static func matches(_ s: Scheme) -> Bool {
        microIntervalMin == s.microMin && microBreakSec == s.microSec
            && restIntervalMin == s.restMin && restBreakSec == s.restSec
    }
}

// MARK: - 小工具

func fmtClock(_ s: Double) -> String {
    let v = max(0, Int(s.rounded()))
    return String(format: "%02d:%02d", v / 60, v % 60)
}

func fmtDuration(_ s: Int) -> String {
    if s < 60 { return "\(s)秒" }
    let h = s / 3600, m = (s % 3600) / 60
    if h == 0 { return "\(m)分钟" }
    return m == 0 ? "\(h)小时" : "\(h)小时\(m)分"
}

/// 用眼负荷：<60% 绿、60–85% 橙、>=85% 红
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
    return values.map { v in
        sparkChars[min(sparkChars.count - 1, Int(Double(v) / Double(mx) * Double(sparkChars.count - 1)))]
    }.joined()
}

// MARK: - 屏幕时长统计（本地 JSON）

final class StatsStore {
    static let shared = StatsStore()

    private var daily: [String: Int] = [:]
    private var carry: Double = 0      // 不足 1 秒的余量
    private var dirty = 0
    private let file: URL
    private static let dayFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private init() {
        let fm = FileManager.default
        let dir = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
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

    /// 批量累加（低功耗关键：每 5 秒才写一次，而不是每秒）
    func add(seconds dt: Double) {
        carry += dt
        let whole = Int(carry)
        guard whole > 0 else { return }
        carry -= Double(whole)
        daily[Self.key(), default: 0] += whole
        dirty += whole
        if dirty >= 30 { save() }
    }

    func save() {
        dirty = 0
        if let data = try? JSONEncoder().encode(daily) {
            try? data.write(to: file, options: .atomic)
        }
    }

    func resetToday() {
        daily[Self.key()] = 0
        carry = 0
        save()
    }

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

    var weekTotal: Int { recent(7).reduce(0) { $0 + $1.seconds } }
}

// MARK: - 空闲检测（无权限、无轮询）

enum SystemState {
    static func idleSeconds() -> TimeInterval {
        guard let any = CGEventType(rawValue: ~0) else { return 0 }
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: any)
    }
}

// MARK: - 休息遮罩

enum BreakKind { case micro, rest }

enum BreakResult { case finished, skipped, postponed }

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

/// 只在遮罩显示期间才开启 1 秒定时器，平时不占任何 CPU
final class BreakOverlay {
    private var window: OverlayWindow?
    private var timer: Timer?
    private var remaining: Double = 0
    private var total: Double = 1
    private var lastShownSecond = -1
    private var countLabel: NSTextField?
    private var bar: NSProgressIndicator?
    private var stepTitle: NSTextField?
    private var stepDetail: NSTextField?
    private var stepIndex = 0
    private var onFinish: ((BreakResult) -> Void)?
    private var kind: BreakKind = .micro

    var isShowing: Bool { window != nil }

    func show(kind: BreakKind, seconds: Int, subtitle: String, onFinish: @escaping (BreakResult) -> Void) {
        guard window == nil, let screen = NSScreen.main else { return }
        self.kind = kind
        self.onFinish = onFinish
        total = Double(max(1, seconds))
        remaining = total
        lastShownSecond = Int(remaining)
        stepIndex = 0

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

        let sub = NSTextField(labelWithString: subtitle)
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

        let p = NSProgressIndicator(frame: NSRect(x: f.width * 0.30, y: f.height * 0.44,
                                                  width: f.width * 0.40, height: 6))
        p.style = .bar
        p.isIndeterminate = false
        p.minValue = 0
        p.maxValue = total
        p.doubleValue = remaining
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

        // 唯一的 1 Hz 定时器，且仅在遮罩存活期间存在
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        t.tolerance = 0.15
        RunLoop.main.add(t, forMode: .common)
        timer = t

        NSSound(named: kind == .micro ? "Purr" : "Submarine")?.play()
    }

    private func tick() {
        remaining -= 1
        let sec = Int(max(0, remaining))
        if sec != lastShownSecond {
            lastShownSecond = sec
            countLabel?.stringValue = fmtClock(remaining)
            bar?.doubleValue = max(0, remaining)
        }

        if kind == .rest {
            let elapsed = Int(total - remaining)
            if elapsed > 0 && elapsed % 25 == 0 {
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

            let day = String(item.date.suffix(5))
            let s = NSAttributedString(string: day, attributes: labelAttrs)
            let sz = s.size()
            s.draw(at: NSPoint(x: x + (barW - sz.width) / 2, y: 14))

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

        let title = NSTextField(labelWithString:
            "今日 \(fmtDuration(today))  ·  \(Int(ratio * 100))% 额度（\(loadLabel(ratio))）")
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        title.textColor = loadColor(ratio)
        title.frame = NSRect(x: 20, y: 352, width: 580, height: 24)
        root.addSubview(title)

        let sub = NSTextField(labelWithString:
            "近 14 天（虚线 = 每日 \(Settings.dailyBudgetHours) 小时额度）　本周合计 \(fmtDuration(StatsStore.shared.weekTotal))　日均 \(fmtDuration(StatsStore.shared.weekTotal / 7))")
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

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    // 计时状态（用 Double 承载秒，采样频率可变而不丢精度）
    private var microLeft: Double = 0
    private var restLeft: Double = 0
    private var continuous: Double = 0

    private var paused = false
    private var idleHandled = false
    private var lastSample = Date()

    private var sampleTimer: Timer?
    private var asleep = false

    private let overlay = BreakOverlay()
    private let statsWindow = StatsWindowController()
    private let stats = StatsStore.shared

    private var statusItem: NSStatusItem!
    private var menu: NSMenu!
    private var headerItem: NSMenuItem!
    private var microItem: NSMenuItem!
    private var restItem: NSMenuItem!
    private var streakItem: NSMenuItem!
    private var pauseItem: NSMenuItem!
    private var microToggle: NSMenuItem!
    private var restToggle: NSMenuItem!
    private var sparkItem: NSMenuItem!
    private var presetItems: [NSMenuItem] = []
    private var schemeItems: [NSMenuItem] = []

    /// 菜单栏缓存：只有内容变化才重绘
    private var lastBarKey = ""

    func applicationDidFinishLaunching(_ note: Notification) {
        NSApp.setActivationPolicy(.accessory)
        resetRound()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        buildMenu()

        registerSleepObservers()

        lastSample = Date()
        scheduleSample()
        renderStatusBar(force: true)

        setupDemoHooks()
    }

    func applicationWillTerminate(_ note: Notification) {
        stats.save()
    }

    // MARK: 计时

    private func resetRound() {
        microLeft = Double(Settings.microIntervalMin * 60)
        restLeft = Double(Settings.restIntervalMin * 60)
        continuous = 0
    }

    /// 下一次采样的间隔：平时 5 秒（省电），临近提醒时降到 1 秒（不误点）
    /// 用单次定时器链 + tolerance，交给系统合并唤醒，避免 1 Hz 常驻占用
    private func scheduleSample() {
        sampleTimer?.invalidate()
        guard !asleep, !overlay.isShowing else { return }

        var gap = Double.infinity
        if Settings.microOn { gap = min(gap, microLeft) }
        if Settings.restOn { gap = min(gap, restLeft) }

        let interval: Double = gap < 60 ? 1.0 : 5.0
        let t = Timer(timeInterval: interval, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.sample()
            self.scheduleSample()
        }
        t.tolerance = interval * 0.2
        RunLoop.main.add(t, forMode: .common)
        sampleTimer = t
    }

    private func sample() {
        let now = Date()
        // 用墙钟差值累计，App Nap / 定时器漂移都不会导致计时变慢
        let dt = min(max(now.timeIntervalSince(lastSample), 0), 30)
        lastSample = now

        if overlay.isShowing { return }

        let idle = SystemState.idleSeconds()
        if idle > Double(Settings.idleResetSec) {
            // 人不在 = 已经休息过：不累计，且把两轮计时都重置
            if !idleHandled {
                idleHandled = true
                resetRound()
                renderStatusBar()
            }
            return
        }
        idleHandled = false

        guard !paused else { return }

        stats.add(seconds: dt)
        continuous += dt

        if Settings.restOn {
            restLeft -= dt
            if restLeft <= 0 { fireBreak(.rest); return }
        }
        if Settings.microOn {
            microLeft -= dt
            if microLeft <= 0 { fireBreak(.micro); return }
        }
        renderStatusBar()
    }

    // MARK: 睡眠 / 锁屏

    private func registerSleepObservers() {
        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.willSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification] {
            nc.addObserver(self, selector: #selector(systemSleeping), name: name, object: nil)
        }
        for name in [NSWorkspace.screensDidWakeNotification,
                     NSWorkspace.didWakeNotification,
                     NSWorkspace.sessionDidBecomeActiveNotification] {
            nc.addObserver(self, selector: #selector(systemWoke), name: name, object: nil)
        }
    }

    @objc private func systemSleeping() {
        asleep = true
        sampleTimer?.invalidate()
        sampleTimer = nil
        stats.save()
    }

    @objc private func systemWoke() {
        guard asleep else { return }
        asleep = false
        resetRound()
        lastSample = Date()
        scheduleSample()
        renderStatusBar(force: true)
    }

    // MARK: 菜单

    private func buildMenu() {
        menu = NSMenu()
        menu.delegate = self

        headerItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        headerItem.isEnabled = false
        menu.addItem(headerItem)

        sparkItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        sparkItem.isEnabled = false
        menu.addItem(sparkItem)
        menu.addItem(.separator())

        microItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        microItem.isEnabled = true
        microItem.target = self
        microItem.action = #selector(microNow)
        menu.addItem(microItem)

        restItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        restItem.isEnabled = true
        restItem.target = self
        restItem.action = #selector(restNow)
        menu.addItem(restItem)

        streakItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        streakItem.isEnabled = false
        menu.addItem(streakItem)
        menu.addItem(.separator())

        menu.addItem(action("打开统计面板…", #selector(openStats), "s"))
        menu.addItem(action("重置今日统计", #selector(resetToday), ""))
        menu.addItem(.separator())

        // 方案
        let schemeRoot = NSMenuItem(title: "方案（短休 + 长休）", action: nil, keyEquivalent: "")
        let schemeMenu = NSMenu()
        for (i, s) in schemes.enumerated() {
            let it = NSMenuItem(title: "\(s.name)　\(s.microMin)分/\(s.microSec)秒 + \(s.restMin)分/\(fmtDuration(s.restSec))",
                                action: #selector(pickScheme(_:)), keyEquivalent: "")
            it.tag = i
            it.target = self
            schemeMenu.addItem(it)
            schemeItems.append(it)
        }
        schemeRoot.submenu = schemeMenu
        menu.addItem(schemeRoot)

        // 开关
        microToggle = action("启用短休（远眺）", #selector(toggleMicro), "")
        restToggle = action("启用长休（起身）", #selector(toggleRest), "")
        menu.addItem(microToggle)
        menu.addItem(restToggle)

        // 细调
        let s1 = NSMenuItem(title: "短休间隔", action: nil, keyEquivalent: "")
        s1.submenu = presetMenu([15, 20, 25, 30, 45], unit: "分钟", action: #selector(setMicroInterval(_:)), group: "microInt")
        menu.addItem(s1)

        let s2 = NSMenuItem(title: "短休时长", action: nil, keyEquivalent: "")
        s2.submenu = presetMenu([20, 30, 40, 60], unit: "秒", action: #selector(setMicroBreak(_:)), group: "microSec")
        menu.addItem(s2)

        let s3 = NSMenuItem(title: "长休间隔", action: nil, keyEquivalent: "")
        s3.submenu = presetMenu([30, 45, 60, 90], unit: "分钟", action: #selector(setRestInterval(_:)), group: "restInt")
        menu.addItem(s3)

        let s4 = NSMenuItem(title: "长休时长", action: nil, keyEquivalent: "")
        s4.submenu = presetMenu([180, 300, 600], unit: "秒", action: #selector(setRestBreak(_:)), group: "restSec")
        menu.addItem(s4)

        let s5 = NSMenuItem(title: "每日屏幕额度", action: nil, keyEquivalent: "")
        s5.submenu = presetMenu([6, 8, 10, 12], unit: "小时", action: #selector(setBudget(_:)), group: "budget")
        menu.addItem(s5)

        menu.addItem(.separator())
        pauseItem = action("暂停计时", #selector(togglePause), "p")
        menu.addItem(pauseItem)
        menu.addItem(action("重置本轮计时", #selector(resetRoundAction), "r"))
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
            guard let g = it.representedObject as? String else { continue }
            it.state = (it.tag == current[g]) ? .on : .off
        }
        for (i, it) in schemeItems.enumerated() {
            it.state = Settings.matches(schemes[i]) ? .on : .off
        }
        microToggle?.state = Settings.microOn ? .on : .off
        restToggle?.state = Settings.restOn ? .on : .off
        pauseItem?.title = paused ? "继续计时" : "暂停计时"
        refreshMenuText()
    }

    /// 菜单文本只在打开菜单时刷新 —— 平时不做无用渲染
    private func refreshMenuText() {
        guard menu != nil else { return }
        let budget = max(1, Settings.dailyBudgetHours * 3600)
        let ratio = Double(stats.today) / Double(budget)

        headerItem.attributedTitle = NSAttributedString(
            string: "今日 \(fmtDuration(stats.today)) · 额度 \(Int(ratio * 100))% · \(loadLabel(ratio))",
            attributes: [
                .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
                .foregroundColor: loadColor(ratio),
            ])

        let week = stats.recent(7)
        sparkItem.attributedTitle = NSAttributedString(
            string: "近 7 天 " + sparkline(week.map { $0.seconds }) + "　日均 " + fmtDuration(stats.weekTotal / 7),
            attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
                .foregroundColor: NSColor.secondaryLabelColor,
            ])

        if Settings.microOn {
            microItem.title = "远眺　还剩 \(fmtClock(microLeft))　（每 \(Settings.microIntervalMin) 分 / \(Settings.microBreakSec) 秒，点此立即远眺）"
        } else {
            microItem.title = "远眺　已关闭"
        }
        if Settings.restOn {
            restItem.title = "起身　还剩 \(fmtClock(restLeft))　（每 \(Settings.restIntervalMin) 分 / \(fmtDuration(Settings.restBreakSec))，点此立即拉伸）"
        } else {
            restItem.title = "起身　已关闭"
        }
        streakItem.title = "已连续用眼 \(fmtDuration(Int(continuous)))"
    }

    func menuWillOpen(_ menu: NSMenu) {
        refreshMenuText()
    }

    // MARK: 渲染

    private func renderStatusBar(force: Bool = false) {
        let budget = max(1, Settings.dailyBudgetHours * 3600)
        let ratio = Double(stats.today) / Double(budget)
        let pct = Int(ratio * 100)

        let text: String
        let color: NSColor
        if overlay.isShowing {
            text = "🌿 休息中"
            color = NSColor.secondaryLabelColor
        } else if paused {
            text = "⏸ \(pct)%"
            color = NSColor.secondaryLabelColor
        } else {
            text = "● \(pct)%"
            color = loadColor(ratio)
        }

        // 键包含颜色档位，避免阈值切换时漏刷
        let key = "\(text)|\(Int(ratio * 100))|\(ratio < 0.6 ? 0 : (ratio < 0.85 ? 1 : 2))"
        guard force || key != lastBarKey else { return }
        lastBarKey = key

        statusItem.button?.attributedTitle = NSAttributedString(string: text, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: color,
        ])
        statusItem.button?.toolTip =
            "今日屏幕 \(fmtDuration(stats.today)) / \(Settings.dailyBudgetHours) 小时（\(pct)%）\n"
            + "远眺还剩 \(fmtClock(microLeft)) · 起身还剩 \(fmtClock(restLeft))"
    }

    // MARK: 触发休息

    private func fireBreak(_ kind: BreakKind) {
        let secs = kind == .micro ? Settings.microBreakSec : Settings.restBreakSec
        let subtitle = kind == .micro
            ? "看向 6 米以外，\(secs) 秒就够"
            : "已经连续用眼 \(Settings.restIntervalMin) 分钟，建议起身 \(fmtDuration(secs))"

        sampleTimer?.invalidate()
        sampleTimer = nil

        overlay.show(kind: kind, seconds: secs, subtitle: subtitle) { [weak self] result in
            guard let self else { return }
            switch (kind, result) {
            case (.micro, _):
                self.microLeft = Double(Settings.microIntervalMin * 60)
            case (.rest, .postponed):
                self.restLeft = 300
            case (.rest, _):
                self.restLeft = Double(Settings.restIntervalMin * 60)
                self.continuous = 0
                self.microLeft = Double(Settings.microIntervalMin * 60)
            }
            self.statsWindow.refreshIfOpen()
            self.lastSample = Date()
            self.renderStatusBar(force: true)
            self.scheduleSample()
        }
        lastBarKey = ""
        renderStatusBar(force: true)
    }

    // MARK: 动作

    @objc private func microNow() { fireBreak(.micro) }
    @objc private func restNow() { fireBreak(.rest) }

    @objc private func togglePause() {
        paused.toggle()
        refreshStates()
        renderStatusBar(force: true)
    }

    @objc private func resetRoundAction() {
        resetRound()
        paused = false
        refreshStates()
        renderStatusBar(force: true)
    }

    @objc private func toggleMicro() {
        Settings.microOn.toggle()
        if Settings.microOn { microLeft = Double(Settings.microIntervalMin * 60) }
        refreshStates()
        scheduleSample()
    }

    @objc private func toggleRest() {
        Settings.restOn.toggle()
        if Settings.restOn { restLeft = Double(Settings.restIntervalMin * 60) }
        refreshStates()
        scheduleSample()
    }

    @objc private func pickScheme(_ sender: NSMenuItem) {
        guard schemes.indices.contains(sender.tag) else { return }
        Settings.apply(schemes[sender.tag])
        resetRound()
        refreshStates()
        scheduleSample()
        renderStatusBar(force: true)
    }

    @objc private func openStats() { statsWindow.show() }

    @objc private func resetToday() {
        stats.resetToday()
        statsWindow.refreshIfOpen()
        renderStatusBar(force: true)
    }

    @objc private func setMicroInterval(_ s: NSMenuItem) {
        Settings.microIntervalMin = s.tag
        microLeft = Double(s.tag * 60)
        refreshStates(); scheduleSample(); renderStatusBar(force: true)
    }

    @objc private func setMicroBreak(_ s: NSMenuItem) {
        Settings.microBreakSec = s.tag
        refreshStates(); renderStatusBar(force: true)
    }

    @objc private func setRestInterval(_ s: NSMenuItem) {
        Settings.restIntervalMin = s.tag
        restLeft = Double(s.tag * 60)
        refreshStates(); scheduleSample(); renderStatusBar(force: true)
    }

    @objc private func setRestBreak(_ s: NSMenuItem) {
        Settings.restBreakSec = s.tag
        refreshStates(); renderStatusBar(force: true)
    }

    @objc private func setBudget(_ s: NSMenuItem) {
        Settings.dailyBudgetHours = s.tag
        refreshStates(); renderStatusBar(force: true)
    }

    @objc private func quit() {
        stats.save()
        NSApp.terminate(nil)
    }

    // MARK: 演示 / 自检（ENV 钩子）

    private func setupDemoHooks() {
        let env = ProcessInfo.processInfo.environment
        if let demo = env["EYEGUARD_DEMO"] {
            let secs = Int(env["EYEGUARD_DEMO_SEC"] ?? "") ?? 6
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self else { return }
                let kind: BreakKind = demo == "micro" ? .micro : .rest
                self.overlay.show(kind: kind, seconds: secs,
                                  subtitle: "自检模式：\(secs) 秒后自动结束") { _ in
                    self.lastSample = Date()
                    self.renderStatusBar(force: true)
                    self.scheduleSample()
                }
            }
        }
        if env["EYEGUARD_DEMO_STATS"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                self?.statsWindow.show()
            }
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()

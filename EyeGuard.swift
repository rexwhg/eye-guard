import AppKit
import Foundation
import UniformTypeIdentifiers
import UserNotifications

// ============================================================
//  EyeGuard — 原生 macOS 用眼守护
//  短休（远眺）+ 长休（起身）独立配置 · 拉伸指令可编辑 JSON
//  全屏遮罩 / 通知中心温和模式 · 多显示器覆盖 · 屏幕时长统计 + CSV 导出
//  低功耗：自适应采样 / wall-clock 增量 / 睡眠停摆 / 按需重绘
//  零依赖 · 不联网 · 无订阅
// ============================================================

// MARK: - 方案

struct Scheme {
    let name: String
    let microMin: Int
    let microSec: Int
    let restMin: Int
    let restSec: Int
}

let schemes: [Scheme] = [
    Scheme(name: "20-20-20 经典", microMin: 20, microSec: 20, restMin: 45, restSec: 300),
    Scheme(name: "番茄 25 / 5", microMin: 25, microSec: 20, restMin: 25, restSec: 300),
    Scheme(name: "45 / 5 久坐友好", microMin: 45, microSec: 30, restMin: 45, restSec: 300),
    Scheme(name: "90 / 10 深度工作", microMin: 45, microSec: 20, restMin: 90, restSec: 600),
]

// MARK: - 休息提示方式

enum BreakStyle: String {
    case overlay   // 全屏遮罩（强制）
    case gentle    // 通知中心（温和，不抢屏）
    case mixed     // 短休通知 + 长休全屏
}

// MARK: - 设置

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
    static var breakStyle: BreakStyle {
        get { BreakStyle(rawValue: d.string(forKey: "breakStyle") ?? "") ?? .overlay }
        set { d.set(newValue.rawValue, forKey: "breakStyle") }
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

func loadTag(_ ratio: Double) -> String {
    switch ratio {
    case ..<0.6: return "green"
    case ..<0.85: return "orange"
    default: return "red"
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

/// 应用数据目录：~/Library/Application Support/EyeGuard
func appSupportDir() -> URL {
    let fm = FileManager.default
    let dir = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("EyeGuard", isDirectory: true)
    try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

// MARK: - 屏幕时长统计

final class StatsStore {
    static let shared = StatsStore()

    private var daily: [String: Int] = [:]
    private var carry: Double = 0
    private var dirty = 0
    private let file: URL
    private static let dayFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private init() {
        file = appSupportDir().appendingPathComponent("stats.json")
        if let data = try? Data(contentsOf: file),
           let obj = try? JSONDecoder().decode([String: Int].self, from: data) {
            daily = obj
        }
    }

    static func key(_ date: Date = Date()) -> String { dayFmt.string(from: date) }

    var today: Int { daily[Self.key()] ?? 0 }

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

    /// 全部历史，日期升序
    func allDays() -> [(date: String, seconds: Int)] {
        daily.map { ($0.key, $0.value) }.sorted { $0.0 < $1.0 }
    }

    /// CSV：日期、秒、小时、占额度百分比、负荷档位
    func csv(budgetSeconds: Int) -> String {
        var lines = ["date,seconds,hours,percent_of_budget,level"]
        for row in allDays() {
            let ratio = Double(row.seconds) / Double(max(1, budgetSeconds))
            lines.append(String(
                format: "%@,%d,%.2f,%.1f,%@",
                row.date, row.seconds, Double(row.seconds) / 3600, ratio * 100, loadTag(ratio)))
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

// MARK: - 空闲检测

enum SystemState {
    static func idleSeconds() -> TimeInterval {
        guard let any = CGEventType(rawValue: ~0) else { return 0 }
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: any)
    }
}

// MARK: - 拉伸指令（可编辑 JSON）

struct StretchStep: Codable {
    var title: String
    var detail: String
    var seconds: Int?      // 该条指令展示多久，默认 25 秒
}

struct StepsFile: Codable {
    var version: Int?
    var steps: [StretchStep]
}

final class StepsStore {
    static let shared = StepsStore()

    private(set) var steps: [StretchStep] = []
    private(set) var lastError: String?
    private(set) var loadedMtime: Date?
    let file: URL

    static let fallback: [StretchStep] = [
        StretchStep(title: "颈部侧拉", detail: "头慢慢倒向一侧肩膀，感受对侧脖子被拉开，另一侧肩膀往下沉，保持 15 秒换边。", seconds: 25),
        StretchStep(title: "肩胛骨后收", detail: "双手放在大腿上，肩胛骨像夹住一支笔一样往中间收，挺胸，保持 10 秒，重复 5 次。", seconds: 25),
        StretchStep(title: "站起转身", detail: "站起来，双手叉腰，身体向左转到底停 5 秒，再向右转到底，各做 5 次。", seconds: 25),
        StretchStep(title: "手腕伸展", detail: "手臂前伸、掌心朝外，另一只手把指尖往身体方向带，保持 20 秒换手。", seconds: 25),
        StretchStep(title: "远眺 20 英尺", detail: "走到窗边，找 6 米以外的一个点盯住，不眨眼地看 20 秒，让睫状肌彻底松开。", seconds: 25),
        StretchStep(title: "髋屈肌拉伸", detail: "单膝跪地成弓步，重心前移，感受后腿髋部前侧拉伸，保持 20 秒换腿。", seconds: 25),
        StretchStep(title: "深呼吸 4-7-8", detail: "吸气 4 秒、憋 7 秒、呼气 8 秒，做 4 轮，顺手把肩膀耸一下再放下。", seconds: 25),
        StretchStep(title: "眼球转动", detail: "闭眼，眼球顺时针转 5 圈、逆时针 5 圈，动作要慢，转完轻轻按压眼眶。", seconds: 25),
    ]

    private init() {
        file = appSupportDir().appendingPathComponent("steps.json")
        if !FileManager.default.fileExists(atPath: file.path) {
            writeDefaults()
        }
        reload(force: true)
    }

    private func writeDefaults() {
        let payload = StepsFile(version: 1, steps: Self.fallback)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        if let data = try? enc.encode(payload) {
            try? data.write(to: file, options: .atomic)
        }
    }

    /// 用户手动恢复默认
    @discardableResult
    func resetToDefaults() -> Bool {
        writeDefaults()
        return reload(force: true)
    }

    /// 热加载：文件没变就跳过，几乎零成本
    @discardableResult
    func reloadIfChanged() -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: file.path),
              let m = attrs[.modificationDate] as? Date else { return false }
        if let loaded = loadedMtime, loaded == m { return false }
        return reload(force: true)
    }

    @discardableResult
    func reload(force: Bool) -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: file.path),
              let mtime = attrs[.modificationDate] as? Date else {
            steps = Self.fallback
            lastError = "读不到 steps.json，已用内置指令"
            return false
        }
        guard let data = try? Data(contentsOf: file) else {
            steps = Self.fallback
            lastError = "steps.json 无法读取，已用内置指令"
            return false
        }
        do {
            let decoded = try JSONDecoder().decode(StepsFile.self, from: data)
            let cleaned = decoded.steps.filter { !$0.title.trimmingCharacters(in: .whitespaces).isEmpty }
            if cleaned.isEmpty {
                steps = Self.fallback
                lastError = "steps 数组为空，已用内置指令"
                return false
            }
            steps = cleaned
            lastError = nil
            loadedMtime = mtime
            return true
        } catch {
            steps = Self.fallback
            lastError = "JSON 解析失败：\(error.localizedDescription)"
            return false
        }
    }

    func step(_ i: Int) -> StretchStep {
        guard !steps.isEmpty else { return Self.fallback[0] }
        return steps[i % steps.count]
    }

    func duration(_ i: Int) -> Int {
        max(5, step(i).seconds ?? 25)
    }
}

// MARK: - 休息遮罩（支持所有显示器）

enum BreakKind { case micro, rest }
enum BreakResult { case finished, skipped, postponed }

final class OverlayWindow: NSWindow {
    var onEscape: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onEscape?() } else { super.keyDown(with: event) }
    }
}

final class BreakOverlay {
    private var windows: [OverlayWindow] = []
    private var timer: Timer?
    private var remaining: Double = 0
    private var total: Double = 1
    private var lastShownSecond = -1
    private var countLabels: [NSTextField] = []
    private var bars: [NSProgressIndicator] = []
    private var stepTitles: [NSTextField] = []
    private var stepDetails: [NSTextField] = []
    private var stepIndex = 0
    private var stepElapsed = 0
    private var onFinish: ((BreakResult) -> Void)?
    private var kind: BreakKind = .micro

    var isShowing: Bool { !windows.isEmpty }

    func show(kind: BreakKind, seconds: Int, subtitle: String, onFinish: @escaping (BreakResult) -> Void) {
        guard windows.isEmpty else { return }
        self.kind = kind
        self.onFinish = onFinish
        total = Double(max(1, seconds))
        remaining = total
        lastShownSecond = Int(remaining)
        stepIndex = 0
        stepElapsed = 0

        StepsStore.shared.reloadIfChanged()

        let screens = NSScreen.screens.isEmpty ? (NSScreen.main.map { [$0] } ?? []) : NSScreen.screens
        for (idx, screen) in screens.enumerated() {
            build(on: screen, primary: idx == 0, subtitle: subtitle)
        }
        guard !windows.isEmpty else { onFinish(.skipped); return }

        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        t.tolerance = 0.15
        RunLoop.main.add(t, forMode: .common)
        timer = t

        NSSound(named: kind == .micro ? "Purr" : "Submarine")?.play()
    }

    private func build(on screen: NSScreen, primary: Bool, subtitle: String) {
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
        countLabels.append(count)

        let p = NSProgressIndicator(frame: NSRect(x: f.width * 0.30, y: f.height * 0.44,
                                                  width: f.width * 0.40, height: 6))
        p.style = .bar
        p.isIndeterminate = false
        p.minValue = 0
        p.maxValue = total
        p.doubleValue = remaining
        p.controlSize = .small
        bars.append(p)

        root.addSubview(head)
        root.addSubview(sub)
        root.addSubview(count)
        root.addSubview(p)

        if kind == .rest, let s = Optional(StepsStore.shared.step(0)) {
            let st = NSTextField(labelWithString: s.title)
            st.font = .systemFont(ofSize: 26, weight: .medium)
            st.textColor = NSColor(calibratedRed: 1.0, green: 0.79, blue: 0.32, alpha: 1)
            st.alignment = .center
            st.frame = NSRect(x: f.width * 0.1, y: f.height * 0.30, width: f.width * 0.8, height: 34)
            stepTitles.append(st)

            let sd = NSTextField(labelWithString: s.detail)
            sd.font = .systemFont(ofSize: 17)
            sd.textColor = NSColor(white: 0.82, alpha: 1)
            sd.alignment = .center
            sd.lineBreakMode = .byWordWrapping
            sd.maximumNumberOfLines = 3
            sd.frame = NSRect(x: f.width * 0.15, y: f.height * 0.30 - 74, width: f.width * 0.7, height: 66)
            stepDetails.append(sd)

            root.addSubview(st)
            root.addSubview(sd)
        }

        if primary {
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
        }

        w.contentView = root
        w.orderFrontRegardless()
        if primary {
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        } else {
            w.orderFrontRegardless()
        }
        windows.append(w)
    }

    private func tick() {
        remaining -= 1
        let sec = Int(max(0, remaining))
        if sec != lastShownSecond {
            lastShownSecond = sec
            let text = fmtClock(remaining)
            for l in countLabels { l.stringValue = text }
            for b in bars { b.doubleValue = max(0, remaining) }
        }

        if kind == .rest {
            stepElapsed += 1
            if stepElapsed >= StepsStore.shared.duration(stepIndex) {
                stepElapsed = 0
                stepIndex += 1
                let s = StepsStore.shared.step(stepIndex)
                for t in stepTitles { t.stringValue = s.title }
                for d in stepDetails { d.stringValue = s.detail }
            }
        }

        if remaining <= 0 { finish(.finished) }
    }

    @objc private func skipTapped() { finish(.skipped) }
    @objc private func postponeTapped() { finish(.postponed) }

    func finish(_ result: BreakResult) {
        guard !windows.isEmpty else { return }
        timer?.invalidate(); timer = nil
        for w in windows { w.orderOut(nil) }
        windows.removeAll()
        countLabels.removeAll()
        bars.removeAll()
        stepTitles.removeAll()
        stepDetails.removeAll()
        let cb = onFinish
        onFinish = nil
        cb?(result)
    }
}

// MARK: - 温和模式：通知中心 + HUD 兜底

final class HUDBanner: NSObject {
    private var panel: NSPanel?
    private var closeTimer: Timer?
    private var onOpen: (() -> Void)?

    var isVisible: Bool { panel != nil }

    func show(title: String, body: String, onOpen: @escaping () -> Void) {
        close()
        self.onOpen = onOpen
        guard let screen = NSScreen.main else { return }
        let size = NSSize(width: 400, height: 112)
        let vf = screen.visibleFrame
        let origin = NSPoint(x: vf.maxX - size.width - 16, y: vf.maxY - size.height - 8)

        let p = NSPanel(contentRect: NSRect(origin: origin, size: size),
                        styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        p.level = .statusBar
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.isFloatingPanel = true
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]

        let bg = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        bg.material = .hudWindow
        bg.state = .active
        bg.blendingMode = .behindWindow
        bg.wantsLayer = true
        bg.layer?.cornerRadius = 14
        bg.layer?.masksToBounds = true

        let icon = NSTextField(labelWithString: "👁")
        icon.font = .systemFont(ofSize: 24)
        icon.frame = NSRect(x: 14, y: size.height - 44, width: 34, height: 28)
        bg.addSubview(icon)

        let t = NSTextField(labelWithString: title)
        t.font = .systemFont(ofSize: 13, weight: .semibold)
        t.frame = NSRect(x: 50, y: size.height - 40, width: size.width - 64, height: 18)
        bg.addSubview(t)

        let b = NSTextField(labelWithString: body)
        b.font = .systemFont(ofSize: 11)
        b.textColor = .secondaryLabelColor
        b.lineBreakMode = .byTruncatingTail
        b.frame = NSRect(x: 50, y: size.height - 60, width: size.width - 64, height: 16)
        bg.addSubview(b)

        let go = NSButton(title: "现在休息", target: self, action: #selector(openTapped))
        go.bezelStyle = .rounded
        go.controlSize = .small
        go.frame = NSRect(x: 50, y: 12, width: 92, height: 24)
        bg.addSubview(go)

        let no = NSButton(title: "忽略", target: self, action: #selector(closeTapped))
        no.bezelStyle = .rounded
        no.controlSize = .small
        no.frame = NSRect(x: 148, y: 12, width: 62, height: 24)
        bg.addSubview(no)

        p.contentView = bg
        p.orderFrontRegardless()
        panel = p

        let timer = Timer(timeInterval: 12, repeats: false) { [weak self] _ in self?.close() }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        closeTimer = timer
    }

    @objc private func openTapped() {
        let cb = onOpen
        close()
        cb?()
    }

    @objc private func closeTapped() { close() }

    func close() {
        closeTimer?.invalidate(); closeTimer = nil
        panel?.orderOut(nil)
        panel = nil
        onOpen = nil
    }
}

final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()

    private var authorized = false
    private var didBootstrap = false
    private var pendingOpen: [String: () -> Void] = [:]
    private let hud = HUDBanner()

    /// 只有作为 .app 运行时才用 UNUserNotificationCenter（裸二进制会抛异常）
    private var bundled: Bool { Bundle.main.bundleIdentifier != nil }

    var notificationAvailable: Bool { bundled && authorized }

    func bootstrap() {
        guard bundled, !didBootstrap else { return }
        didBootstrap = true
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let cat = UNNotificationCategory(
            identifier: "EYEGUARD_BREAK",
            actions: [
                UNNotificationAction(identifier: "OPEN", title: "现在休息", options: [.foreground]),
                UNNotificationAction(identifier: "SKIP", title: "跳过", options: []),
            ],
            intentIdentifiers: [], options: [])
        center.setNotificationCategories([cat])
        center.requestAuthorization(options: [.alert, .sound]) { [weak self] ok, _ in
            DispatchQueue.main.async { self?.authorized = ok }
        }
    }

    func notify(kind: BreakKind, title: String, body: String, onOpen: @escaping () -> Void) {
        let key = kind == .micro ? "micro" : "rest"
        pendingOpen[key] = onOpen

        guard notificationAvailable else {
            hud.show(title: title, body: body, onOpen: onOpen)
            return
        }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.categoryIdentifier = "EYEGUARD_BREAK"
        content.userInfo = ["kind": key]
        let req = UNNotificationRequest(
            identifier: "eyeguard-\(key)-\(Int(Date().timeIntervalSince1970))",
            content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let key = (response.notification.request.content.userInfo["kind"] as? String) ?? "micro"
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if response.actionIdentifier != "SKIP" {
                self.pendingOpen[key]?()
            }
            self.pendingOpen[key] = nil
        }
        completionHandler()
    }

    func dismissHUD() { hud.close() }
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
    private let steps = StepsStore.shared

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
    private var styleItems: [NSMenuItem] = []
    private var stepsInfoItem: NSMenuItem!
    private var presetItems: [NSMenuItem] = []
    private var schemeItems: [NSMenuItem] = []

    private var lastBarKey = ""

    func applicationDidFinishLaunching(_ note: Notification) {
        NSApp.setActivationPolicy(.accessory)
        resetRound()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        buildMenu()

        if Settings.breakStyle != .overlay { Notifier.shared.bootstrap() }
        registerSleepObservers()

        lastSample = Date()
        scheduleSample()
        renderStatusBar(force: true)

        setupDemoHooks()
    }

    func applicationWillTerminate(_ note: Notification) { stats.save() }

    // MARK: 计时

    private func resetRound() {
        microLeft = Double(Settings.microIntervalMin * 60)
        restLeft = Double(Settings.restIntervalMin * 60)
        continuous = 0
    }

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
        let dt = min(max(now.timeIntervalSince(lastSample), 0), 30)
        lastSample = now

        if overlay.isShowing { return }

        let idle = SystemState.idleSeconds()
        if idle > Double(Settings.idleResetSec) {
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

        microItem = NSMenuItem(title: "", action: #selector(microNow), keyEquivalent: "")
        microItem.target = self
        menu.addItem(microItem)

        restItem = NSMenuItem(title: "", action: #selector(restNow), keyEquivalent: "")
        restItem.target = self
        menu.addItem(restItem)

        streakItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        streakItem.isEnabled = false
        menu.addItem(streakItem)
        menu.addItem(.separator())

        menu.addItem(action("打开统计面板…", #selector(openStats), "s"))
        menu.addItem(action("导出屏幕时长 CSV…", #selector(exportCSV), "e"))
        menu.addItem(action("重置今日统计", #selector(resetToday), ""))
        menu.addItem(.separator())

        // 方案
        let schemeRoot = NSMenuItem(title: "方案（短休 + 长休）", action: nil, keyEquivalent: "")
        let schemeMenu = NSMenu()
        for (i, s) in schemes.enumerated() {
            let it = NSMenuItem(
                title: "\(s.name)　\(s.microMin)分/\(s.microSec)秒 + \(s.restMin)分/\(fmtDuration(s.restSec))",
                action: #selector(pickScheme(_:)), keyEquivalent: "")
            it.tag = i
            it.target = self
            schemeMenu.addItem(it)
            schemeItems.append(it)
        }
        schemeRoot.submenu = schemeMenu
        menu.addItem(schemeRoot)

        // 提示方式
        let styleRoot = NSMenuItem(title: "休息提示方式", action: nil, keyEquivalent: "")
        let styleMenu = NSMenu()
        let styles: [(BreakStyle, String)] = [
            (.overlay, "全屏遮罩（强制）"),
            (.gentle, "通知中心（温和，不抢屏）"),
            (.mixed, "混合：短休通知 + 长休全屏"),
        ]
        for (i, pair) in styles.enumerated() {
            let it = NSMenuItem(title: pair.1, action: #selector(pickStyle(_:)), keyEquivalent: "")
            it.tag = i
            it.target = self
            styleMenu.addItem(it)
            styleItems.append(it)
        }
        styleRoot.submenu = styleMenu
        menu.addItem(styleRoot)

        microToggle = action("启用短休（远眺）", #selector(toggleMicro), "")
        restToggle = action("启用长休（起身）", #selector(toggleRest), "")
        menu.addItem(microToggle)
        menu.addItem(restToggle)

        // 拉伸指令
        let stepsRoot = NSMenuItem(title: "拉伸指令（JSON）", action: nil, keyEquivalent: "")
        let stepsMenu = NSMenu()
        stepsMenu.addItem(action("打开 steps.json", #selector(openStepsFile), ""))
        stepsMenu.addItem(action("重新加载", #selector(reloadSteps), ""))
        stepsMenu.addItem(action("恢复内置默认", #selector(resetSteps), ""))
        stepsInfoItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        stepsInfoItem.isEnabled = false
        stepsMenu.addItem(.separator())
        stepsMenu.addItem(stepsInfoItem)
        stepsRoot.submenu = stepsMenu
        menu.addItem(stepsRoot)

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
        let styleIndex: Int
        switch Settings.breakStyle {
        case .overlay: styleIndex = 0
        case .gentle: styleIndex = 1
        case .mixed: styleIndex = 2
        }
        for (i, it) in styleItems.enumerated() { it.state = (i == styleIndex) ? .on : .off }

        microToggle?.state = Settings.microOn ? .on : .off
        restToggle?.state = Settings.restOn ? .on : .off
        pauseItem?.title = paused ? "继续计时" : "暂停计时"
        refreshMenuText()
    }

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

        microItem.title = Settings.microOn
            ? "远眺　还剩 \(fmtClock(microLeft))　（每 \(Settings.microIntervalMin) 分 / \(Settings.microBreakSec) 秒，点此立即远眺）"
            : "远眺　已关闭"
        restItem.title = Settings.restOn
            ? "起身　还剩 \(fmtClock(restLeft))　（每 \(Settings.restIntervalMin) 分 / \(fmtDuration(Settings.restBreakSec))，点此立即拉伸）"
            : "起身　已关闭"
        streakItem.title = "已连续用眼 \(fmtDuration(Int(continuous)))"

        let n = steps.steps.count
        if let err = steps.lastError {
            stepsInfoItem.title = "⚠️ \(err)"
        } else {
            stepsInfoItem.title = "已加载 \(n) 条指令（改完 JSON 自动生效）"
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        steps.reloadIfChanged()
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

        let key = "\(text)|\(pct)|\(ratio < 0.6 ? 0 : (ratio < 0.85 ? 1 : 2))"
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
        let useOverlay: Bool
        switch Settings.breakStyle {
        case .overlay: useOverlay = true
        case .gentle: useOverlay = false
        case .mixed: useOverlay = (kind == .rest)
        }
        if useOverlay {
            presentOverlay(kind)
        } else {
            presentGentle(kind)
        }
    }

    private func presentOverlay(_ kind: BreakKind) {
        let secs = kind == .micro ? Settings.microBreakSec : Settings.restBreakSec
        let subtitle = kind == .micro
            ? "看向 6 米以外，\(secs) 秒就够"
            : "已经连续用眼 \(Settings.restIntervalMin) 分钟，建议起身 \(fmtDuration(secs))"

        sampleTimer?.invalidate()
        sampleTimer = nil

        overlay.show(kind: kind, seconds: secs, subtitle: subtitle) { [weak self] result in
            guard let self else { return }
            self.applyBreakOutcome(kind, result)
            self.statsWindow.refreshIfOpen()
            self.lastSample = Date()
            self.renderStatusBar(force: true)
            self.scheduleSample()
        }
        lastBarKey = ""
        renderStatusBar(force: true)
    }

    private func presentGentle(_ kind: BreakKind) {
        let secs = kind == .micro ? Settings.microBreakSec : Settings.restBreakSec
        let title = kind == .micro ? "该远眺 20 秒了" : "该起来动一下了"
        let body = kind == .micro
            ? "看向 6 米以外 \(secs) 秒，松开睫状肌（点开可选全屏引导）"
            : "已连续用眼 \(Settings.restIntervalMin) 分钟，建议起身 \(fmtDuration(secs))"

        Notifier.shared.notify(kind: kind, title: title, body: body) { [weak self] in
            guard let self else { return }
            self.presentOverlay(kind)
        }

        // 温和模式不强制等待：发完即重置该级计时，避免连锁轰炸
        if kind == .micro {
            microLeft = Double(Settings.microIntervalMin * 60)
        } else {
            restLeft = Double(Settings.restIntervalMin * 60)
            continuous = 0
            microLeft = Double(Settings.microIntervalMin * 60)
        }
        lastSample = Date()
        renderStatusBar(force: true)
    }

    private func applyBreakOutcome(_ kind: BreakKind, _ result: BreakResult) {
        switch (kind, result) {
        case (.micro, _):
            microLeft = Double(Settings.microIntervalMin * 60)
        case (.rest, .postponed):
            restLeft = 300
        case (.rest, _):
            restLeft = Double(Settings.restIntervalMin * 60)
            continuous = 0
            microLeft = Double(Settings.microIntervalMin * 60)
        }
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

    @objc private func pickStyle(_ sender: NSMenuItem) {
        let styles: [BreakStyle] = [.overlay, .gentle, .mixed]
        guard styles.indices.contains(sender.tag) else { return }
        Settings.breakStyle = styles[sender.tag]
        if Settings.breakStyle != .overlay { Notifier.shared.bootstrap() }
        refreshStates()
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

    @objc private func exportCSV() {
        stats.save()
        let days = stats.allDays()
        guard !days.isEmpty else {
            NSSound.beep()
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSSavePanel()
        panel.title = "导出屏幕时长 CSV"
        panel.nameFieldStringValue = "eyeguard-\(StatsStore.key()).csv"
        panel.canCreateDirectories = true
        if #available(macOS 11.0, *) {
            panel.allowedContentTypes = [.commaSeparatedText]
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let text = stats.csv(budgetSeconds: Settings.dailyBudgetHours * 3600)
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            let alert = NSAlert()
            alert.messageText = "导出失败"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    @objc private func openStepsFile() {
        NSWorkspace.shared.open(steps.file)
    }

    @objc private func reloadSteps() {
        let ok = steps.reload(force: true)
        refreshStates()
        if !ok, let err = steps.lastError {
            let alert = NSAlert()
            alert.messageText = "steps.json 加载失败"
            alert.informativeText = err + "\n\n文件：\(steps.file.path)\n已回退到内置指令。"
            alert.runModal()
        }
    }

    @objc private func resetSteps() {
        steps.resetToDefaults()
        refreshStates()
    }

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
                if demo == "gentle" {
                    Notifier.shared.notify(kind: .micro, title: "该远眺 20 秒了",
                                           body: "自检模式：通知中心 / HUD") {}
                    return
                }
                self.overlay.show(kind: kind, seconds: secs,
                                  subtitle: "自检模式：\(secs) 秒后自动结束") { _ in
                    self.lastSample = Date()
                    self.renderStatusBar(force: true)
                    self.scheduleSample()
                }
            }
        }
        if let csvPath = env["EYEGUARD_DEMO_CSV"] {
            let budget = Settings.dailyBudgetHours * 3600
            try? stats.csv(budgetSeconds: budget).write(toFile: csvPath, atomically: true, encoding: .utf8)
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

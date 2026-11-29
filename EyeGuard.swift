import AppKit
import Foundation
import QuartzCore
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

// MARK: - 视觉色板与图标工具（深浅色自适应）

enum Palette {
    static func dynamic(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        }
    }

    // 用眼负荷三档语义色（浅色背景提深保对比，深色背景提亮不刺眼）
    static let loadGreen = dynamic(
        light: NSColor(srgbRed: 0.10, green: 0.60, blue: 0.34, alpha: 1),
        dark: NSColor(srgbRed: 0.24, green: 0.82, blue: 0.50, alpha: 1)
    )
    static let loadOrange = dynamic(
        light: NSColor(srgbRed: 0.82, green: 0.45, blue: 0.02, alpha: 1),
        dark: NSColor(srgbRed: 1.00, green: 0.65, blue: 0.14, alpha: 1)
    )
    static let loadRed = dynamic(
        light: NSColor(srgbRed: 0.82, green: 0.16, blue: 0.16, alpha: 1),
        dark: NSColor(srgbRed: 1.00, green: 0.34, blue: 0.30, alpha: 1)
    )

    // 休息强调色：短休青绿 / 长休暖琥珀
    static let microAccent = dynamic(
        light: NSColor(srgbRed: 0.09, green: 0.52, blue: 0.44, alpha: 1),
        dark: NSColor(srgbRed: 0.36, green: 0.86, blue: 0.72, alpha: 1)
    )
    static let restAccent = dynamic(
        light: NSColor(srgbRed: 0.74, green: 0.46, blue: 0.07, alpha: 1),
        dark: NSColor(srgbRed: 0.96, green: 0.74, blue: 0.33, alpha: 1)
    )

    // 全屏遮罩：深色沉静夜幕 / 浅色低眩光柔雾纸感
    static let overlayScrim = dynamic(
        light: NSColor(srgbRed: 0.93, green: 0.945, blue: 0.935, alpha: 0.90),
        dark: NSColor(srgbRed: 0.045, green: 0.06, blue: 0.09, alpha: 0.88)
    )
    static let overlayPrimaryText = dynamic(
        light: NSColor(srgbRed: 0.11, green: 0.14, blue: 0.16, alpha: 1),
        dark: NSColor(srgbRed: 0.96, green: 0.97, blue: 0.98, alpha: 1)
    )
    static let overlaySecondaryText = dynamic(
        light: NSColor(srgbRed: 0.33, green: 0.38, blue: 0.41, alpha: 1),
        dark: NSColor(srgbRed: 0.70, green: 0.75, blue: 0.80, alpha: 1)
    )
    static let overlayTertiaryText = dynamic(
        light: NSColor(srgbRed: 0.46, green: 0.51, blue: 0.54, alpha: 1),
        dark: NSColor(srgbRed: 0.52, green: 0.57, blue: 0.63, alpha: 1)
    )
    static let overlayRingTrack = dynamic(
        light: NSColor(srgbRed: 0.12, green: 0.18, blue: 0.20, alpha: 0.10),
        dark: NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.11)
    )
    static let overlayCardFill = dynamic(
        light: NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.66),
        dark: NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.055)
    )
    static let overlayCardBorder = dynamic(
        light: NSColor(srgbRed: 0.10, green: 0.16, blue: 0.18, alpha: 0.10),
        dark: NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.12)
    )
    static let overlayPillFill = dynamic(
        light: NSColor(srgbRed: 0.10, green: 0.16, blue: 0.18, alpha: 0.07),
        dark: NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.09)
    )
    static let overlayPrimaryBtnBg = dynamic(
        light: NSColor(srgbRed: 0.13, green: 0.17, blue: 0.20, alpha: 0.92),
        dark: NSColor(srgbRed: 0.94, green: 0.96, blue: 0.98, alpha: 0.94)
    )
    static let overlayPrimaryBtnFg = dynamic(
        light: NSColor(srgbRed: 0.97, green: 0.98, blue: 0.98, alpha: 1),
        dark: NSColor(srgbRed: 0.08, green: 0.10, blue: 0.14, alpha: 1)
    )
    static let overlaySecondaryBtnBg = dynamic(
        light: NSColor(srgbRed: 0.10, green: 0.15, blue: 0.18, alpha: 0.05),
        dark: NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.07)
    )
    static let overlaySecondaryBtnBorder = dynamic(
        light: NSColor(srgbRed: 0.10, green: 0.15, blue: 0.18, alpha: 0.16),
        dark: NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.18)
    )

    // 统计与 HUD 辅助色
    static let cardSurface = dynamic(
        light: NSColor(srgbRed: 0.985, green: 0.988, blue: 0.992, alpha: 1),
        dark: NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.045)
    )
    static let cardBorder = dynamic(
        light: NSColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: 0.08),
        dark: NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.10)
    )
    static let tooltipSurface = dynamic(
        light: NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.97),
        dark: NSColor(srgbRed: 0.15, green: 0.17, blue: 0.20, alpha: 0.97)
    )
    static let hudBorder = dynamic(
        light: NSColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: 0.10),
        dark: NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.16)
    )

    static func sfSymbol(_ name: String, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor? = nil) -> NSImage? {
        guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil) else { return nil }
        var config = NSImage.SymbolConfiguration(pointSize: size, weight: weight)
        if let color {
            config = config.applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        }
        let img = base.withSymbolConfiguration(config) ?? base
        img.isTemplate = (color == nil)
        return img
    }

    static func statusDotImage(color: NSColor, diameter: CGFloat = 7.5) -> NSImage {
        let size = NSSize(width: diameter + 2, height: 14)
        let img = NSImage(size: size, flipped: false) { rect in
            color.setFill()
            let dotRect = NSRect(
                x: (rect.width - diameter) / 2,
                y: (rect.height - diameter) / 2,
                width: diameter,
                height: diameter
            )
            NSBezierPath(ovalIn: dotRect).fill()
            return true
        }
        img.isTemplate = false
        return img
    }
}

func loadColor(_ ratio: Double) -> NSColor {
    switch ratio {
    case ..<0.6: return Palette.loadGreen
    case ..<0.85: return Palette.loadOrange
    default: return Palette.loadRed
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
    private var resetRoundItem: NSMenuItem!
    private var microToggle: NSMenuItem!
    private var restToggle: NSMenuItem!
    private var sparkItem: NSMenuItem!
    private var styleItems: [NSMenuItem] = []
    private var stepsInfoItem: NSMenuItem!
    private var presetItems: [NSMenuItem] = []
    private var schemeItems: [NSMenuItem] = []
    private var advancedRoots: [String: NSMenuItem] = [:]

    private var lastBarKey = ""

    func applicationDidFinishLaunching(_ note: Notification) {
        NSApp.setActivationPolicy(.accessory)
        resetRound()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let btn = statusItem.button {
            btn.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            btn.imagePosition = .imageLeading
            btn.imageHugsTitle = true
            btn.setAccessibilityLabel("EyeGuard 用眼守护")
        }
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

    private func tabbedTitle(
        left: String,
        right: String,
        leftFont: NSFont = .systemFont(ofSize: 13, weight: .regular),
        rightFont: NSFont = .monospacedDigitSystemFont(ofSize: 12, weight: .regular),
        leftColor: NSColor? = nil,
        rightColor: NSColor = .secondaryLabelColor,
        tabLocation: CGFloat = 232
    ) -> NSAttributedString {
        let para = NSMutableParagraphStyle()
        para.tabStops = [NSTextTab(textAlignment: .right, location: tabLocation)]
        let result = NSMutableAttributedString()
        var leftAttrs: [NSAttributedString.Key: Any] = [
            .font: leftFont,
            .paragraphStyle: para,
        ]
        if let leftColor { leftAttrs[.foregroundColor] = leftColor }
        result.append(NSAttributedString(string: left, attributes: leftAttrs))
        if !right.isEmpty {
            let rightAttrs: [NSAttributedString.Key: Any] = [
                .font: rightFont,
                .foregroundColor: rightColor,
                .paragraphStyle: para,
            ]
            result.append(NSAttributedString(string: "\t" + right, attributes: rightAttrs))
        }
        return result
    }

    private func buildMenu() {
        menu = NSMenu()
        menu.delegate = self
        menu.minimumWidth = 264

        // 状态概览
        headerItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        headerItem.isEnabled = false
        menu.addItem(headerItem)

        sparkItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        sparkItem.isEnabled = false
        menu.addItem(sparkItem)

        streakItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        streakItem.isEnabled = false
        menu.addItem(streakItem)
        menu.addItem(.separator())

        // 常用操作：立即休息与计时控制
        microItem = action("", #selector(microNow), "", symbol: "eye")
        menu.addItem(microItem)

        restItem = action("", #selector(restNow), "", symbol: "figure.walk")
        menu.addItem(restItem)

        pauseItem = action("暂停计时", #selector(togglePause), "p", symbol: "pause.circle")
        menu.addItem(pauseItem)

        resetRoundItem = action("重置本轮计时", #selector(resetRoundAction), "r", symbol: "arrow.counterclockwise")
        menu.addItem(resetRoundItem)
        menu.addItem(.separator())

        // 统计与数据
        menu.addItem(action("屏幕时长统计…", #selector(openStats), "s", symbol: "chart.bar"))
        menu.addItem(action("导出屏幕时长 CSV…", #selector(exportCSV), "e", symbol: "square.and.arrow.up"))
        menu.addItem(.separator())

        // 方案与提示方式（常用配置）
        let schemeRoot = NSMenuItem(title: "休息方案", action: nil, keyEquivalent: "")
        schemeRoot.image = Palette.sfSymbol("slider.horizontal.3", size: 13)
        let schemeMenu = NSMenu()
        for (i, s) in schemes.enumerated() {
            let spec = "\(s.microMin)分/\(s.microSec)秒 · \(s.restMin)分/\(fmtDuration(s.restSec))"
            let it = NSMenuItem(title: s.name, action: #selector(pickScheme(_:)), keyEquivalent: "")
            it.attributedTitle = tabbedTitle(left: s.name, right: spec, tabLocation: 278)
            it.tag = i
            it.target = self
            schemeMenu.addItem(it)
            schemeItems.append(it)
        }
        schemeRoot.submenu = schemeMenu
        menu.addItem(schemeRoot)

        let styleRoot = NSMenuItem(title: "提示方式", action: nil, keyEquivalent: "")
        styleRoot.image = Palette.sfSymbol("bell.badge", size: 13)
        let styleMenu = NSMenu()
        let styles: [(BreakStyle, String)] = [
            (.overlay, "全屏遮罩（专注强制）"),
            (.gentle, "通知中心（温和不打断）"),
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

        // 高级设置（低频细调与数据维护收拢至此，保持主菜单简洁）
        let advRoot = NSMenuItem(title: "高级设置", action: nil, keyEquivalent: "")
        advRoot.image = Palette.sfSymbol("gearshape", size: 13)
        let advMenu = NSMenu()

        microToggle = action("启用短休（远眺）", #selector(toggleMicro), "")
        restToggle = action("启用长休（起身）", #selector(toggleRest), "")
        advMenu.addItem(microToggle)
        advMenu.addItem(restToggle)
        advMenu.addItem(.separator())

        let s1 = NSMenuItem(title: "短休间隔", action: nil, keyEquivalent: "")
        s1.submenu = presetMenu([15, 20, 25, 30, 45], unit: "分钟", action: #selector(setMicroInterval(_:)), group: "microInt")
        advMenu.addItem(s1)
        advancedRoots["microInt"] = s1

        let s2 = NSMenuItem(title: "短休时长", action: nil, keyEquivalent: "")
        s2.submenu = presetMenu([20, 30, 40, 60], unit: "秒", action: #selector(setMicroBreak(_:)), group: "microSec")
        advMenu.addItem(s2)
        advancedRoots["microSec"] = s2

        let s3 = NSMenuItem(title: "长休间隔", action: nil, keyEquivalent: "")
        s3.submenu = presetMenu([30, 45, 60, 90], unit: "分钟", action: #selector(setRestInterval(_:)), group: "restInt")
        advMenu.addItem(s3)
        advancedRoots["restInt"] = s3

        let s4 = NSMenuItem(title: "长休时长", action: nil, keyEquivalent: "")
        s4.submenu = presetMenu([180, 300, 600], unit: "秒", action: #selector(setRestBreak(_:)), group: "restSec")
        advMenu.addItem(s4)
        advancedRoots["restSec"] = s4

        let s5 = NSMenuItem(title: "每日屏幕额度", action: nil, keyEquivalent: "")
        s5.submenu = presetMenu([6, 8, 10, 12], unit: "小时", action: #selector(setBudget(_:)), group: "budget")
        advMenu.addItem(s5)
        advancedRoots["budget"] = s5

        advMenu.addItem(.separator())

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
        advMenu.addItem(stepsRoot)

        advMenu.addItem(.separator())
        advMenu.addItem(action("重置今日统计", #selector(resetToday), ""))

        advRoot.submenu = advMenu
        menu.addItem(advRoot)

        menu.addItem(.separator())
        menu.addItem(action("退出 EyeGuard", #selector(quit), "q"))

        statusItem.menu = menu
        refreshStates()
    }

    private func action(_ title: String, _ sel: Selector, _ key: String, symbol: String? = nil) -> NSMenuItem {
        let it = NSMenuItem(title: title, action: sel, keyEquivalent: key)
        it.target = self
        if let symbol { it.image = Palette.sfSymbol(symbol, size: 13) }
        return it
    }

    private func presetMenu(_ values: [Int], unit: String, action sel: Selector, group: String) -> NSMenu {
        let m = NSMenu()
        for v in values {
            let label = (unit == "秒" && v >= 60) ? fmtDuration(v) : "\(v) \(unit)"
            let it = NSMenuItem(title: label, action: sel, keyEquivalent: "")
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
        advancedRoots["microInt"]?.attributedTitle = tabbedTitle(left: "短休间隔", right: "\(Settings.microIntervalMin) 分钟", tabLocation: 176)
        advancedRoots["microSec"]?.attributedTitle = tabbedTitle(left: "短休时长", right: "\(Settings.microBreakSec) 秒", tabLocation: 176)
        advancedRoots["restInt"]?.attributedTitle = tabbedTitle(left: "长休间隔", right: "\(Settings.restIntervalMin) 分钟", tabLocation: 176)
        advancedRoots["restSec"]?.attributedTitle = tabbedTitle(left: "长休时长", right: fmtDuration(Settings.restBreakSec), tabLocation: 176)
        advancedRoots["budget"]?.attributedTitle = tabbedTitle(left: "每日屏幕额度", right: "\(Settings.dailyBudgetHours) 小时", tabLocation: 176)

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
        pauseItem?.image = Palette.sfSymbol(paused ? "play.circle" : "pause.circle", size: 13)
        refreshMenuText()
    }

    private func refreshMenuText() {
        guard menu != nil else { return }
        let budget = max(1, Settings.dailyBudgetHours * 3600)
        let ratio = Double(stats.today) / Double(budget)
        let pct = Int(ratio * 100)

        headerItem.attributedTitle = tabbedTitle(
            left: "今日 \(fmtDuration(stats.today))",
            right: "\(pct)% · \(loadLabel(ratio))",
            leftFont: .systemFont(ofSize: 13, weight: .semibold),
            rightFont: .monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
            leftColor: .labelColor,
            rightColor: loadColor(ratio),
            tabLocation: 238
        )

        let week = stats.recent(7)
        sparkItem.attributedTitle = tabbedTitle(
            left: "近 7 天  " + sparkline(week.map { $0.seconds }),
            right: "日均 " + fmtDuration(stats.weekTotal / 7),
            leftFont: .monospacedSystemFont(ofSize: 11.5, weight: .regular),
            rightFont: .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular),
            leftColor: .secondaryLabelColor,
            rightColor: .secondaryLabelColor,
            tabLocation: 238
        )

        let streakRight = paused ? "已暂停" : fmtDuration(Int(continuous))
        streakItem.attributedTitle = tabbedTitle(
            left: "连续用眼",
            right: streakRight,
            leftFont: .systemFont(ofSize: 11.5, weight: .regular),
            rightFont: .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular),
            leftColor: .tertiaryLabelColor,
            rightColor: paused ? Palette.loadOrange : .secondaryLabelColor,
            tabLocation: 238
        )

        microItem.attributedTitle = tabbedTitle(
            left: "立即远眺",
            right: Settings.microOn ? "剩余 \(fmtClock(microLeft))" : "已关闭",
            rightColor: Settings.microOn ? .secondaryLabelColor : .tertiaryLabelColor,
            tabLocation: 214
        )
        restItem.attributedTitle = tabbedTitle(
            left: "立即起身拉伸",
            right: Settings.restOn ? "剩余 \(fmtClock(restLeft))" : "已关闭",
            rightColor: Settings.restOn ? .secondaryLabelColor : .tertiaryLabelColor,
            tabLocation: 214
        )

        let n = steps.steps.count
        if let err = steps.lastError {
            stepsInfoItem.title = "配置异常：\(err)"
            stepsInfoItem.image = Palette.sfSymbol("exclamationmark.triangle", size: 12, color: Palette.loadOrange)
        } else {
            stepsInfoItem.title = "已加载 \(n) 条指令（修改 JSON 后自动生效）"
            stepsInfoItem.image = nil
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
        let tier = ratio < 0.6 ? 0 : (ratio < 0.85 ? 1 : 2)
        let mode = overlay.isShowing ? 2 : (paused ? 1 : 0)

        let key = "\(mode)|\(pct)|\(tier)"
        guard force || key != lastBarKey else { return }
        lastBarKey = key

        guard let button = statusItem.button else { return }

        if overlay.isShowing {
            button.image = Palette.sfSymbol("eye.slash.fill", size: 11.5, weight: .medium, color: Palette.microAccent)
            button.attributedTitle = NSAttributedString(string: " 休息中", attributes: [
                .font: NSFont.systemFont(ofSize: 11.5, weight: .medium),
                .foregroundColor: NSColor.secondaryLabelColor,
            ])
            button.toolTip = "EyeGuard · 正在休息"
            button.setAccessibilityValue("正在休息")
            return
        }

        let fg: NSColor
        if paused {
            fg = .secondaryLabelColor
            button.image = Palette.sfSymbol("pause.circle.fill", size: 11.5, weight: .medium, color: .secondaryLabelColor)
        } else {
            fg = loadColor(ratio)
            button.image = Palette.statusDotImage(color: fg, diameter: 7.5)
        }

        let title = NSMutableAttributedString(string: " \(pct)", attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: fg,
        ])
        title.append(NSAttributedString(string: "%", attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium),
            .foregroundColor: fg.withAlphaComponent(0.82),
            .kern: 0.2,
        ]))
        button.attributedTitle = title

        var tipLines = [
            paused
                ? "EyeGuard · 已暂停（今日 \(fmtDuration(stats.today)) / \(Settings.dailyBudgetHours)h）"
                : "EyeGuard · 今日 \(fmtDuration(stats.today)) / \(Settings.dailyBudgetHours)h（\(loadLabel(ratio))）"
        ]
        var nextParts: [String] = []
        if Settings.microOn { nextParts.append("远眺 \(fmtClock(microLeft))") }
        if Settings.restOn { nextParts.append("起身 \(fmtClock(restLeft))") }
        if !nextParts.isEmpty && !paused {
            tipLines.append("下次提醒：" + nextParts.joined(separator: " · "))
        }
        button.toolTip = tipLines.joined(separator: "\n")
        button.setAccessibilityValue(
            paused
                ? "计时已暂停，今日屏幕使用 \(pct)%"
                : "今日屏幕使用 \(pct)%，负荷\(loadLabel(ratio))"
        )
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

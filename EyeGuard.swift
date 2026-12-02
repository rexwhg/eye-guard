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
    Scheme(name: "40 / 80 双档（推荐）", microMin: 40, microSec: 20, restMin: 80, restSec: 240),
    Scheme(name: "20-20-20 经典", microMin: 20, microSec: 20, restMin: 45, restSec: 300),
    Scheme(name: "番茄 25 / 5", microMin: 25, microSec: 45, restMin: 50, restSec: 300),
    Scheme(name: "45 / 90 久坐友好", microMin: 45, microSec: 30, restMin: 90, restSec: 300),
    Scheme(name: "90 / 10 深度工作", microMin: 45, microSec: 50, restMin: 90, restSec: 600),
]

// MARK: - 休息提示方式

enum BreakStyle: String {
    case edge      // 屏幕边缘微光 + 轻提示音（默认，最不侵入）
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
        get { d.object(forKey: "microIntervalMin") as? Int ?? 40 }
        set { d.set(newValue, forKey: "microIntervalMin") }
    }
    static var microBreakSec: Int {
        get { d.object(forKey: "microBreakSec") as? Int ?? 20 }
        set { d.set(newValue, forKey: "microBreakSec") }
    }
    static var restIntervalMin: Int {
        get { d.object(forKey: "restIntervalMin") as? Int ?? 80 }
        set { d.set(newValue, forKey: "restIntervalMin") }
    }
    static var restBreakSec: Int {
        get { d.object(forKey: "restBreakSec") as? Int ?? 240 }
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
    /// 处于思路关键点时允许的延后分钟数
    static var deferMinutes: Int {
        get { d.object(forKey: "deferMinutes") as? Int ?? 10 }
        set { d.set(newValue, forKey: "deferMinutes") }
    }
    /// 离开工位 1 分钟能抵扣多少分钟疲劳（恢复比累积快）
    static var recoveryRate: Double {
        get { d.object(forKey: "recoveryRate") as? Double ?? 2.0 }
        set { d.set(newValue, forKey: "recoveryRate") }
    }
    /// 休息前预告秒数（0 = 直接弹遮罩）
    static var warnSeconds: Int {
        get { d.object(forKey: "warnSeconds") as? Int ?? 5 }
        set { d.set(newValue, forKey: "warnSeconds") }
    }
    /// 遮罩弹出后的准备/阅读秒数，之后才开始正式计时
    static var prepSeconds: Int {
        get { d.object(forKey: "prepSeconds") as? Int ?? 7 }
        set { d.set(newValue, forKey: "prepSeconds") }
    }
    static var breakStyle: BreakStyle {
        get { BreakStyle(rawValue: d.string(forKey: "breakStyle") ?? "") ?? .edge }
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
    private var away: [String: Int] = [:]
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
        let awayFile = appSupportDir().appendingPathComponent("away.json")
        if let data = try? Data(contentsOf: awayFile),
           let obj = try? JSONDecoder().decode([String: Int].self, from: data) {
            away = obj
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
        if let data = try? JSONEncoder().encode(away) {
            try? data.write(to: appSupportDir().appendingPathComponent("away.json"), options: .atomic)
        }
    }

    /// 累加离座（去厕所 / 走开）时长
    func addAway(seconds: Int) {
        guard seconds > 0 else { return }
        away[Self.key(), default: 0] += seconds
        save()
    }

    var awayToday: Int { away[Self.key()] ?? 0 }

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
        var lines = ["date,seconds,hours,percent_of_budget,level,away_seconds,away_minutes"]
        for row in allDays() {
            let ratio = Double(row.seconds) / Double(max(1, budgetSeconds))
            let awaySec = away[row.date] ?? 0
            lines.append(String(
                format: "%@,%d,%.2f,%.1f,%@,%d,%.1f",
                row.date, row.seconds, Double(row.seconds) / 3600, ratio * 100, loadTag(ratio),
                awaySec, Double(awaySec) / 60))
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

// MARK: - 拉伸指令（可编辑 JSON）

struct StretchStep: Codable {
    var title: String
    var detail: String
    var seconds: Int?      // 权重：按比例瓜分整段长休时长，默认 25
    var figure: String?    // 示意图姿势 id（neck/sideBend/chest/hipFlexor/hamstring/quadCalf/figureFour/squat）
    var part: String?      // 身体部位（上肢 / 核心 / 下肢），用于每日轮换重点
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

    static let defaultsVersion = 4

    static let fallback: [StretchStep] = [
        StretchStep(title: "颈部 + 肩绕环",
                    detail: "站起来，肩膀向后绕 10 圈、再向前绕 10 圈；然后把头慢慢倒向一侧肩膀，另一侧肩膀往下沉，保持 15 秒换边。",
                    seconds: 25, figure: "neck", part: "上肢"),
        StretchStep(title: "站姿体侧伸展",
                    detail: "双脚与肩同宽，右手举过头顶向左侧弯，感受右侧腰和肋骨被拉开，保持 20 秒换边。",
                    seconds: 25, figure: "sideBend", part: "核心"),
        StretchStep(title: "开胸扩肩",
                    detail: "双手在身后交握、手臂伸直向后下方拉，挺胸、下巴微收、肩胛骨往中间收，保持 25 秒。",
                    seconds: 25, figure: "chest", part: "上肢"),
        StretchStep(title: "髋屈肌弓步",
                    detail: "单膝跪地成弓步（膝下可垫个靠垫），收紧臀部、重心前移，感受后腿髋部前侧被拉开，保持 35 秒换腿。",
                    seconds: 35, figure: "hipFlexor", part: "下肢"),
        StretchStep(title: "站姿腿后侧",
                    detail: "一条腿向前伸直、脚跟着地，背挺直向前折髋（不是弯腰），感受大腿后侧被拉开，保持 35 秒换腿。",
                    seconds: 35, figure: "hamstring", part: "下肢"),
        StretchStep(title: "大腿前侧 + 小腿",
                    detail: "单手扶墙，另一只手抓同侧脚踝往臀部贴、膝盖朝下，保持 25 秒换腿；再靠墙做 15 次提踵。",
                    seconds: 30, figure: "quadCalf", part: "下肢"),
        StretchStep(title: "臀肌 4 字拉伸",
                    detail: "坐下或仰卧，一条腿脚踝架在对侧膝盖上，背挺直向前倾到有拉伸感，保持 35 秒换边。",
                    seconds: 35, figure: "figureFour", part: "下肢"),
        StretchStep(title: "猫牛 + 深蹲收尾",
                    detail: "双手扶膝或桌沿，拱背、塌背各 5 次活动腰背；再做 10 次慢速深蹲，最后走到窗边看 6 米外 20 秒。",
                    seconds: 30, figure: "squat", part: "核心"),
    ]

    /// 历史内置默认的标题（用于判断用户是否从未改过，从而安全升级）
    private static let legacyV1Titles = [
        "颈部侧拉", "肩胛骨后收", "站起转身", "手腕伸展",
        "远眺 20 英尺", "髋屈肌拉伸", "深呼吸 4-7-8", "眼球转动",
    ]
    private static let legacyV2Titles = [
        "颈部 + 肩绕环", "站姿体侧伸展", "开胸扩肩", "髋屈肌弓步",
        "站姿腿后侧", "大腿前侧 + 小腿", "臀肌 4 字拉伸", "深蹲 + 远眺收尾",
    ]

    struct StepSlot {
        let index: Int
        let seconds: Int
    }

    private init() {
        file = appSupportDir().appendingPathComponent("steps.json")
        if !FileManager.default.fileExists(atPath: file.path) {
            writeDefaults()
        } else {
            upgradeLegacyDefaultsIfNeeded()
        }
        reload(force: true)
    }

    /// 老版本写下的内置默认 → 换成 v2（用户自己改过的文件绝不动）
    private func upgradeLegacyDefaultsIfNeeded() {
        guard let data = try? Data(contentsOf: file),
              let decoded = try? JSONDecoder().decode(StepsFile.self, from: data) else { return }
        guard (decoded.version ?? 1) < Self.defaultsVersion else { return }
        let titles = decoded.steps.map { $0.title }
        guard titles == Self.legacyV1Titles || titles == Self.legacyV2Titles else { return }
        writeDefaults()
    }

    private func writeDefaults() {
        let payload = StepsFile(version: Self.defaultsVersion, steps: Self.fallback)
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

    static let partRotation = ["下肢", "上肢", "核心"]

    /// 今日重点部位（按日期轮换：今天练腿，明天练上肢，后天核心）
    static var focusPart: String {
        let day = Calendar.current.ordinality(of: .day, in: .year, for: Date()) ?? 1
        return partRotation[max(0, (day - 1) % partRotation.count)]
    }

    private(set) var orderedSteps: [StretchStep] = []
    private var orderedDay = ""

    /// 当天重点部位的动作排到前面，但所有指令仍然全部走一遍
    func ensureDailyOrder() {
        let today = StatsStore.key()
        guard orderedDay != today || orderedSteps.count != steps.count else { return }
        let focus = Self.focusPart
        orderedSteps = steps.filter { ($0.part ?? "") == focus }
            + steps.filter { ($0.part ?? "") != focus }
        if orderedSteps.isEmpty { orderedSteps = steps }
        orderedDay = today
    }

    /// 供 UI 使用的有序列表
    var list: [StretchStep] {
        ensureDailyOrder()
        return orderedSteps.isEmpty ? steps : orderedSteps
    }

    func step(_ i: Int) -> StretchStep {
        let items = list
        guard !items.isEmpty else { return Self.fallback[0] }
        return items[i % items.count]
    }

    func duration(_ i: Int) -> Int {
        max(5, step(i).seconds ?? 25)
    }

    /// 把整段长休时间按权重分给每一条指令 —— 保证「所有指令都过一遍」
    func schedule(totalSeconds: Int) -> [StepSlot] {
        let n = list.count
        return schedule(order: (0..<n).map { $0 }, totalSeconds: totalSeconds, minEach: 8)
    }

    /// 手动切换后从指定指令起重排（仍覆盖所有指令）
    func scheduleFrom(index: Int, totalSeconds: Int) -> [StepSlot] {
        let n = list.count
        guard n > 0 else { return [] }
        return schedule(order: (0..<n).map { (index + $0) % n }, totalSeconds: totalSeconds, minEach: 6)
    }

    private func schedule(order: [Int], totalSeconds: Int, minEach: Int) -> [StepSlot] {
        let n = order.count
        guard n > 0 else { return [] }
        let total = max(n * minEach, totalSeconds)
        let items = list
        let sum = max(1.0, order.reduce(0.0) { $0 + Double(max(1, items[$1].seconds ?? 25)) })
        var slots: [StepSlot] = []
        var left = total
        for (k, idx) in order.enumerated() {
            let restSteps = n - k - 1
            var sec = (k == n - 1)
                ? left
                : Int((Double(total) * Double(max(1, items[idx].seconds ?? 25)) / sum).rounded())
            sec = min(sec, left - restSteps * minEach)
            sec = max(minEach, sec)
            left -= sec
            slots.append(StepSlot(index: idx, seconds: sec))
        }
        return slots
    }
}

// MARK: - 休息遮罩（支持所有显示器）

enum BreakKind { case micro, rest }
enum BreakResult { case finished, skipped, postponed }

final class OverlayWindow: NSWindow {
    var onEscape: (() -> Void)?
    var onSpace: (() -> Void)?
    var onNextStep: (() -> Void)?
    var onPrevStep: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: onEscape?()    // Esc
        case 49: onSpace?()     // Space
        case 124: onNextStep?() // →
        case 123: onPrevStep?() // ←
        default: super.keyDown(with: event)
        }
    }
}

/// 矢量环形倒计时：使用 CAShapeLayer，仅在 1 Hz 跳秒时更新 strokeEnd，无每帧重绘
final class RingProgressView: NSView {
    private let trackLayer = CAShapeLayer()
    private let progressLayer = CAShapeLayer()
    private let clockLabel = NSTextField(labelWithString: "00:00")
    private let captionLabel = NSTextField(labelWithString: "剩余时间")
    private let accentColor: NSColor
    private var currentProgress: CGFloat = 1.0
    private var lastBounds: NSRect = .zero

    init(accentColor: NSColor) {
        self.accentColor = accentColor
        super.init(frame: NSRect(x: 0, y: 0, width: 208, height: 208))
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true

        trackLayer.fillColor = nil
        trackLayer.lineWidth = 5
        trackLayer.lineCap = .round

        progressLayer.fillColor = nil
        progressLayer.lineWidth = 5
        progressLayer.lineCap = .round
        progressLayer.strokeStart = 0
        progressLayer.strokeEnd = 1

        layer?.addSublayer(trackLayer)
        layer?.addSublayer(progressLayer)

        clockLabel.font = .monospacedDigitSystemFont(ofSize: 46, weight: .light)
        clockLabel.textColor = Palette.overlayPrimaryText
        clockLabel.alignment = .center
        clockLabel.translatesAutoresizingMaskIntoConstraints = false

        captionLabel.font = .systemFont(ofSize: 11.5, weight: .regular)
        captionLabel.textColor = Palette.overlayTertiaryText
        captionLabel.alignment = .center
        captionLabel.translatesAutoresizingMaskIntoConstraints = false

        addSubview(clockLabel)
        addSubview(captionLabel)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 208),
            heightAnchor.constraint(equalToConstant: 208),
            clockLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            clockLabel.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -8),
            captionLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            captionLabel.topAnchor.constraint(equalTo: clockLabel.bottomAnchor, constant: 4),
        ])

        setAccessibilityElement(true)
        setAccessibilityRole(.progressIndicator)
        setAccessibilityLabel("休息倒计时")
        applyAppearanceColors()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        guard bounds != lastBounds else { return }
        lastBounds = bounds
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let radius = min(bounds.width, bounds.height) / 2 - 6
        let path = CGMutablePath()
        // 非翻转坐标系下，π/2 为 12 点钟方向，clockwise: true 为顺时针
        path.addArc(center: center, radius: radius, startAngle: .pi / 2, endAngle: .pi / 2 - 2 * .pi, clockwise: true)
        trackLayer.frame = bounds
        trackLayer.path = path
        progressLayer.frame = bounds
        progressLayer.path = path
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearanceColors()
    }

    private func applyAppearanceColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            trackLayer.strokeColor = Palette.overlayRingTrack.cgColor
            progressLayer.strokeColor = accentColor.cgColor
        }
    }

    func setCaption(_ text: String) {
        captionLabel.stringValue = text
    }

    func update(remaining: Double, total: Double, animated: Bool) {
        let ratio = CGFloat(max(0, min(1, remaining / max(1, total))))
        currentProgress = ratio
        clockLabel.attributedStringValue = NSAttributedString(string: fmtClock(remaining), attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 46, weight: .light),
            .foregroundColor: Palette.overlayPrimaryText,
            .kern: 1.0,
        ])
        setAccessibilityValue("剩余 \(fmtDuration(max(0, Int(remaining.rounded()))))")

        CATransaction.begin()
        if animated {
            CATransaction.setAnimationDuration(0.28)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        } else {
            CATransaction.setDisableActions(true)
        }
        progressLayer.strokeEnd = ratio
        CATransaction.commit()
    }
}

/// 遮罩专用主次分明胶囊按钮（深浅色自适应 + 悬停微反馈）
final class OverlayPillButton: NSButton {
    enum Emphasis { case primary, secondary }

    private let emphasis: Emphasis
    private let labelText: String
    private var hovered = false
    private var hoverArea: NSTrackingArea?

    init(title: String, emphasis: Emphasis, target: AnyObject?, action: Selector?) {
        self.emphasis = emphasis
        self.labelText = title
        super.init(frame: .zero)
        self.target = target
        self.action = action
        translatesAutoresizingMaskIntoConstraints = false
        isBordered = false
        wantsLayer = true
        focusRingType = .exterior
        layer?.cornerRadius = 19
        layer?.masksToBounds = true
        setContentHuggingPriority(.required, for: .horizontal)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 38),
            widthAnchor.constraint(greaterThanOrEqualToConstant: emphasis == .primary ? 168 : 112),
        ])
        applyStyle()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area = hoverArea { removeTrackingArea(area) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        applyStyle()
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        applyStyle()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyStyle()
    }

    private func applyStyle() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let fg: NSColor
            switch emphasis {
            case .primary:
                let baseBg = Palette.overlayPrimaryBtnBg
                layer?.backgroundColor = (hovered ? baseBg.withAlphaComponent(1.0) : baseBg).cgColor
                layer?.borderWidth = 0
                fg = Palette.overlayPrimaryBtnFg
            case .secondary:
                let baseBg = Palette.overlaySecondaryBtnBg
                layer?.backgroundColor = (hovered ? baseBg.withAlphaComponent(baseBg.alphaComponent + 0.06) : baseBg).cgColor
                layer?.borderWidth = 1
                layer?.borderColor = Palette.overlaySecondaryBtnBorder.cgColor
                fg = Palette.overlayPrimaryText.withAlphaComponent(hovered ? 0.96 : 0.80)
            }

            let para = NSMutableParagraphStyle()
            para.alignment = .center
            attributedTitle = NSAttributedString(string: labelText, attributes: [
                .font: NSFont.systemFont(ofSize: 13.5, weight: emphasis == .primary ? .semibold : .medium),
                .foregroundColor: fg,
                .paragraphStyle: para,
            ])
        }
    }
}

/// 遮罩背景画布：响应深浅色切换，自动刷新毛玻璃遮罩与拉伸卡片边框色
final class OverlayCanvasView: NSView {
    private let scrimLayerView = NSView()
    weak var eyebrowPillView: NSView?
    weak var stretchCardView: NSView?
    weak var stepBadgeView: NSView?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let visual = NSVisualEffectView(frame: frameRect)
        visual.material = .fullScreenUI
        visual.blendingMode = .behindWindow
        visual.state = .active
        visual.autoresizingMask = [.width, .height]
        addSubview(visual)

        scrimLayerView.frame = frameRect
        scrimLayerView.autoresizingMask = [.width, .height]
        scrimLayerView.wantsLayer = true
        addSubview(scrimLayerView)
        refreshDynamicLayers()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshDynamicLayers()
    }

    func refreshDynamicLayers() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            scrimLayerView.layer?.backgroundColor = Palette.overlayScrim.cgColor
            eyebrowPillView?.layer?.backgroundColor = Palette.overlayPillFill.cgColor
            eyebrowPillView?.layer?.borderColor = Palette.overlayCardBorder.cgColor
            stretchCardView?.layer?.backgroundColor = Palette.overlayCardFill.cgColor
            stretchCardView?.layer?.borderColor = Palette.overlayCardBorder.cgColor
            stepBadgeView?.layer?.backgroundColor = Palette.overlayPillFill.cgColor
        }
    }
}

// MARK: - 自绘矢量小人（每条拉伸一张示意图，无外部素材）

final class PoseArtView: NSView {
    private typealias Seg = ((Double, Double), (Double, Double))

    private struct Figure {
        let segments: [Seg]
        let highlight: [Seg]
        let head: (Double, Double)
        let headRadius: Double
    }

    private var figureName: String = "neck"
    private var accent: NSColor = .systemTeal
    private var pulse = false

    init(accent: NSColor) {
        self.accent = accent
        super.init(frame: NSRect(x: 0, y: 0, width: 104, height: 104))
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(figure name: String?) {
        let next = name ?? "neck"
        guard next != figureName else { return }
        figureName = next
        needsDisplay = true
    }

    /// 1 Hz 呼吸感高亮：只在遮罩存活期间调用
    func pulseOnce() {
        pulse.toggle()
        needsDisplay = true
    }

    private static func fig(_ name: String) -> Figure {
        switch name {
        case "sideBend":
            return Figure(segments: [((0.46, 0.72), (0.54, 0.40)),
                                     ((0.46, 0.68), (0.24, 0.82)),
                                     ((0.46, 0.66), (0.60, 0.48)),
                                     ((0.54, 0.40), (0.48, 0.12)),
                                     ((0.54, 0.40), (0.62, 0.12))],
                          highlight: [((0.54, 0.66), (0.51, 0.46))],
                          head: (0.44, 0.80), headRadius: 0.052)
        case "chest":
            return Figure(segments: [((0.50, 0.72), (0.52, 0.40)),
                                     ((0.50, 0.66), (0.38, 0.50)),
                                     ((0.50, 0.66), (0.64, 0.50)),
                                     ((0.52, 0.40), (0.46, 0.12)),
                                     ((0.52, 0.40), (0.60, 0.12))],
                          highlight: [((0.44, 0.63), (0.58, 0.65))],
                          head: (0.50, 0.80), headRadius: 0.052)
        case "hipFlexor":
            return Figure(segments: [((0.42, 0.72), (0.50, 0.46)),
                                     ((0.50, 0.46), (0.68, 0.30)),
                                     ((0.68, 0.30), (0.68, 0.12)),
                                     ((0.50, 0.46), (0.30, 0.24)),
                                     ((0.30, 0.24), (0.16, 0.12)),
                                     ((0.42, 0.64), (0.56, 0.52))],
                          highlight: [((0.48, 0.44), (0.36, 0.30))],
                          head: (0.40, 0.80), headRadius: 0.052)
        case "hamstring":
            return Figure(segments: [((0.40, 0.58), (0.58, 0.44)),
                                     ((0.58, 0.44), (0.80, 0.26)),
                                     ((0.80, 0.26), (0.90, 0.12)),
                                     ((0.58, 0.44), (0.52, 0.26)),
                                     ((0.52, 0.26), (0.50, 0.12)),
                                     ((0.44, 0.56), (0.58, 0.34))],
                          highlight: [((0.60, 0.42), (0.78, 0.27))],
                          head: (0.34, 0.64), headRadius: 0.052)
        case "quadCalf":
            return Figure(segments: [((0.46, 0.72), (0.46, 0.44)),
                                     ((0.46, 0.44), (0.46, 0.12)),
                                     ((0.46, 0.44), (0.62, 0.34)),
                                     ((0.62, 0.34), (0.56, 0.50)),
                                     ((0.46, 0.64), (0.58, 0.50))],
                          highlight: [((0.52, 0.42), (0.60, 0.36))],
                          head: (0.46, 0.80), headRadius: 0.052)
        case "figureFour":
            return Figure(segments: [((0.40, 0.70), (0.40, 0.44)),
                                     ((0.40, 0.44), (0.70, 0.44)),
                                     ((0.70, 0.44), (0.70, 0.18)),
                                     ((0.58, 0.44), (0.64, 0.28)),
                                     ((0.40, 0.62), (0.54, 0.48))],
                          highlight: [((0.42, 0.42), (0.56, 0.44))],
                          head: (0.40, 0.78), headRadius: 0.052)
        case "squat":
            return Figure(segments: [((0.50, 0.70), (0.52, 0.46)),
                                     ((0.50, 0.64), (0.72, 0.58)),
                                     ((0.52, 0.46), (0.66, 0.30)),
                                     ((0.66, 0.30), (0.62, 0.12)),
                                     ((0.52, 0.46), (0.40, 0.30)),
                                     ((0.40, 0.30), (0.44, 0.12))],
                          highlight: [((0.54, 0.44), (0.64, 0.32))],
                          head: (0.50, 0.78), headRadius: 0.052)
        default: // neck
            return Figure(segments: [((0.50, 0.72), (0.50, 0.40)),
                                     ((0.50, 0.64), (0.34, 0.52)),
                                     ((0.50, 0.64), (0.66, 0.52)),
                                     ((0.50, 0.40), (0.42, 0.12)),
                                     ((0.50, 0.40), (0.58, 0.12))],
                          highlight: [((0.50, 0.72), (0.545, 0.755))],
                          head: (0.54, 0.80), headRadius: 0.052)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let w = bounds.width, h = bounds.height
        guard w > 1, h > 1 else { return }
        func pt(_ p: (Double, Double)) -> CGPoint { CGPoint(x: p.0 * Double(w), y: p.1 * Double(h)) }

        let fig = Self.fig(figureName)
        let lineWidth = max(2.2, Double(w) * 0.026)
        let bodyColor = Palette.overlayPrimaryText.withAlphaComponent(0.82)

        let body = NSBezierPath()
        body.lineWidth = lineWidth
        body.lineCapStyle = .round
        body.lineJoinStyle = .round
        for (a, b) in fig.segments {
            body.move(to: pt(a))
            body.line(to: pt(b))
        }
        bodyColor.setStroke()
        body.stroke()

        let r = fig.headRadius * Double(w)
        let c = pt(fig.head)
        let head = NSBezierPath(ovalIn: NSRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
        head.lineWidth = lineWidth
        bodyColor.setStroke()
        head.stroke()

        let hl = NSBezierPath()
        hl.lineWidth = lineWidth * 2.0
        hl.lineCapStyle = .round
        for (a, b) in fig.highlight {
            hl.move(to: pt(a))
            hl.line(to: pt(b))
        }
        accent.withAlphaComponent(pulse ? 0.95 : 0.5).setStroke()
        hl.stroke()
    }
}

final class BreakOverlay {
    private struct StepPanelRefs {
        let contentContainer: NSView
        let titleLabel: NSTextField
        let badgeLabel: NSTextField
        let detailLabel: NSTextField
        let cardView: NSView
        let artView: PoseArtView
    }

    private var windows: [OverlayWindow] = []
    private var timer: Timer?
    private var remaining: Double = 0
    private var total: Double = 1
    private var lastShownSecond = -1
    private var rings: [RingProgressView] = []
    private var stepPanels: [StepPanelRefs] = []
    private var stepIndex = 0
    private var stepElapsed = 0
    private var slots: [StepsStore.StepSlot] = []
    private var currentSlot: StepsStore.StepSlot?
    private var prepLeft: Double = 0
    private var prepTotal: Double = 0
    private var activeSubtitle = ""
    private var subtitleLabels: [NSTextField] = []
    private var onFinish: ((BreakResult) -> Void)?
    private var kind: BreakKind = .micro

    var isShowing: Bool { !windows.isEmpty }

    func show(kind: BreakKind, seconds: Int, prep: Int, subtitle: String,
              onFinish: @escaping (BreakResult) -> Void) {
        guard windows.isEmpty else { return }
        self.kind = kind
        self.onFinish = onFinish
        total = Double(max(1, seconds))
        remaining = total
        activeSubtitle = subtitle
        prepTotal = Double(max(0, prep))
        prepLeft = prepTotal
        subtitleLabels.removeAll()
        lastShownSecond = Int(prepLeft > 0 ? prepLeft : remaining)
        stepIndex = 0
        stepElapsed = 0
        slots = []
        currentSlot = nil

        StepsStore.shared.reloadIfChanged()

        // 长休：把整段时间分给所有指令，一条都不漏
        if kind == .rest {
            slots = StepsStore.shared.schedule(totalSeconds: Int(total))
            if !slots.isEmpty {
                currentSlot = slots.removeFirst()
                stepIndex = currentSlot?.index ?? 0
            }
        }

        let screens = NSScreen.screens.isEmpty ? (NSScreen.main.map { [$0] } ?? []) : NSScreen.screens
        for (idx, screen) in screens.enumerated() {
            build(on: screen, primary: idx == 0, subtitle: subtitle)
        }
        guard !windows.isEmpty else { onFinish(.skipped); return }

        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        t.tolerance = 0.15
        RunLoop.main.add(t, forMode: .common)
        timer = t

        if kind == .rest { applyCurrentStep(animated: false) }

        NSSound(named: kind == .micro ? "Purr" : "Submarine")?.play()
    }

    private func build(on screen: NSScreen, primary: Bool, subtitle: String) {
        let f = screen.frame
        let w = OverlayWindow(contentRect: f, styleMask: .borderless, backing: .buffered, defer: false)
        w.level = .screenSaver
        w.isOpaque = false
        w.hasShadow = false
        w.backgroundColor = .clear
        w.alphaValue = 0
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        w.onEscape = { [weak self] in self?.finish(.skipped) }
        w.onSpace = { [weak self] in
            guard let self else { return }
            if self.prepLeft > 0 { self.startActive(); return }
            self.finish(self.kind == .rest ? .postponed : .skipped)
        }
        if kind == .rest {
            w.onNextStep = { [weak self] in self?.advanceStep(by: 1) }
            w.onPrevStep = { [weak self] in self?.advanceStep(by: -1) }
        }

        let canvas = OverlayCanvasView(frame: NSRect(origin: .zero, size: f.size))
        canvas.setAccessibilityElement(false)

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        canvas.addSubview(stack)

        let accent = kind == .micro ? Palette.microAccent : Palette.restAccent

        // 顶部柔和标签胶囊
        let eyebrowPill = NSView()
        eyebrowPill.translatesAutoresizingMaskIntoConstraints = false
        eyebrowPill.wantsLayer = true
        eyebrowPill.layer?.cornerRadius = 13
        eyebrowPill.layer?.borderWidth = 1
        canvas.eyebrowPillView = eyebrowPill

        let eyebrowIcon = NSImageView()
        eyebrowIcon.translatesAutoresizingMaskIntoConstraints = false
        eyebrowIcon.image = Palette.sfSymbol(kind == .micro ? "eye" : "figure.walk", size: 12, weight: .medium, color: accent)

        let eyebrowText = NSTextField(labelWithString: "")
        eyebrowText.translatesAutoresizingMaskIntoConstraints = false
        eyebrowText.attributedStringValue = NSAttributedString(
            string: kind == .micro ? "短休 · 远眺放松" : "长休 · 起身拉伸",
            attributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .medium),
                .foregroundColor: Palette.overlaySecondaryText,
                .kern: 1.0,
            ]
        )

        eyebrowPill.addSubview(eyebrowIcon)
        eyebrowPill.addSubview(eyebrowText)
        NSLayoutConstraint.activate([
            eyebrowPill.heightAnchor.constraint(equalToConstant: 26),
            eyebrowIcon.leadingAnchor.constraint(equalTo: eyebrowPill.leadingAnchor, constant: 12),
            eyebrowIcon.centerYAnchor.constraint(equalTo: eyebrowPill.centerYAnchor),
            eyebrowText.leadingAnchor.constraint(equalTo: eyebrowIcon.trailingAnchor, constant: 6),
            eyebrowText.trailingAnchor.constraint(equalTo: eyebrowPill.trailingAnchor, constant: -13),
            eyebrowText.centerYAnchor.constraint(equalTo: eyebrowPill.centerYAnchor),
        ])
        stack.addArrangedSubview(eyebrowPill)
        stack.setCustomSpacing(18, after: eyebrowPill)

        // 主标题
        let head = NSTextField(labelWithString: "")
        head.translatesAutoresizingMaskIntoConstraints = false
        head.alignment = .center
        head.attributedStringValue = NSAttributedString(
            string: kind == .micro ? "放松眼睛" : "起来动一下",
            attributes: [
                .font: NSFont.systemFont(ofSize: 42, weight: .semibold),
                .foregroundColor: Palette.overlayPrimaryText,
                .kern: -0.6,
            ]
        )
        head.setAccessibilityLabel(kind == .micro ? "短休提醒：放松眼睛" : "长休提醒：起来动一下")
        stack.addArrangedSubview(head)
        stack.setCustomSpacing(10, after: head)

        // 副标题
        let sub = NSTextField(labelWithString: subtitle)
        sub.translatesAutoresizingMaskIntoConstraints = false
        sub.font = .systemFont(ofSize: 16, weight: .regular)
        sub.textColor = Palette.overlaySecondaryText
        sub.alignment = .center
        sub.lineBreakMode = .byWordWrapping
        sub.maximumNumberOfLines = 2
        stack.addArrangedSubview(sub)
        subtitleLabels.append(sub)
        stack.setCustomSpacing(34, after: sub)

        // 环形倒计时进度（准备阶段先走一遍准备时间）
        let ring = RingProgressView(accentColor: accent)
        if prepLeft > 0 {
            ring.setCaption("准备 · 看清再开始")
            ring.update(remaining: prepLeft, total: max(1, prepTotal), animated: false)
        } else {
            ring.update(remaining: remaining, total: total, animated: false)
        }
        rings.append(ring)
        stack.addArrangedSubview(ring)

        // 长休拉伸卡片
        if kind == .rest {
            stack.setCustomSpacing(32, after: ring)
            let card = buildStretchCard(canvas: canvas)
            stack.addArrangedSubview(card)
            stack.setCustomSpacing(28, after: card)
        } else {
            stack.setCustomSpacing(38, after: ring)
        }

        // 操作按钮（仅主屏展示，主次分明）
        if primary {
            let btnRow = NSStackView()
            btnRow.orientation = .horizontal
            btnRow.alignment = .centerY
            btnRow.spacing = 14
            btnRow.translatesAutoresizingMaskIntoConstraints = false

            let skip = OverlayPillButton(
                title: "跳过",
                emphasis: .secondary,
                target: self,
                action: #selector(skipTapped)
            )
            skip.setAccessibilityLabel("跳过本次休息")
            skip.setAccessibilityHelp("按 Esc 键可直接跳过")
            btnRow.addArrangedSubview(skip)

            if kind == .rest {
                let later = OverlayPillButton(
                    title: "5 分钟后再提醒",
                    emphasis: .primary,
                    target: self,
                    action: #selector(postponeTapped)
                )
                later.setAccessibilityLabel("5 分钟后再提醒")
                later.setAccessibilityHelp("按空格键可延后 5 分钟再提醒")
                btnRow.addArrangedSubview(later)
            }

            stack.addArrangedSubview(btnRow)
            stack.setCustomSpacing(14, after: btnRow)

            let hint = NSTextField(labelWithString: kind == .rest
                ? "空格 延后 5 分钟  ·  Esc 跳过  ·  ← / → 切换拉伸"
                : "Esc 或空格跳过")
            hint.translatesAutoresizingMaskIntoConstraints = false
            hint.font = .systemFont(ofSize: 12, weight: .regular)
            hint.textColor = Palette.overlayTertiaryText
            hint.alignment = .center
            stack.addArrangedSubview(hint)
        }

        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: canvas.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: canvas.centerYAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualToConstant: min(620, f.width - 80)),
        ])

        canvas.refreshDynamicLayers()
        w.contentView = canvas
        w.orderFrontRegardless()
        if primary {
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.28
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            w.animator().alphaValue = 1
        }
        windows.append(w)
    }

    private func buildStretchCard(canvas: OverlayCanvasView) -> NSView {
        let store = StepsStore.shared
        let totalSteps = max(1, store.list.count)
        let current = store.step(0)

        let card = NSView()
        card.translatesAutoresizingMaskIntoConstraints = false
        card.wantsLayer = true
        card.layer?.cornerRadius = 16
        card.layer?.borderWidth = 1
        canvas.stretchCardView = card

        let content = NSView()
        content.translatesAutoresizingMaskIntoConstraints = false
        content.wantsLayer = true
        card.addSubview(content)

        let titleLabel = NSTextField(labelWithString: current.title)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 19, weight: .semibold)
        titleLabel.textColor = Palette.restAccent
        titleLabel.lineBreakMode = .byTruncatingTail

        let badgePill = NSView()
        badgePill.translatesAutoresizingMaskIntoConstraints = false
        badgePill.wantsLayer = true
        badgePill.layer?.cornerRadius = 10
        canvas.stepBadgeView = badgePill

        let badgeLabel = NSTextField(labelWithString: "第 1 / 共 \(totalSteps) 条")
        badgeLabel.translatesAutoresizingMaskIntoConstraints = false
        badgeLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        badgeLabel.textColor = Palette.overlaySecondaryText
        badgeLabel.setContentHuggingPriority(.required, for: .horizontal)
        badgePill.addSubview(badgeLabel)

        let detailLabel = NSTextField(wrappingLabelWithString: current.detail)
        detailLabel.translatesAutoresizingMaskIntoConstraints = false
        detailLabel.maximumNumberOfLines = 4
        detailLabel.lineBreakMode = .byWordWrapping
        detailLabel.attributedStringValue = formattedStepDetail(current.detail)

        let artView = PoseArtView(accent: Palette.restAccent)
        artView.update(figure: current.figure)
        artView.setAccessibilityLabel("拉伸示意图：\(current.title)")
        content.addSubview(artView)

        content.addSubview(titleLabel)
        content.addSubview(badgePill)
        content.addSubview(detailLabel)

        NSLayoutConstraint.activate([
            card.widthAnchor.constraint(equalToConstant: 600),
            content.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 24),
            content.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -24),
            content.topAnchor.constraint(equalTo: card.topAnchor, constant: 20),
            content.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -20),

            titleLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            titleLabel.topAnchor.constraint(equalTo: content.topAnchor),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: badgePill.leadingAnchor, constant: -12),

            badgePill.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            badgePill.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            badgePill.heightAnchor.constraint(equalToConstant: 22),
            badgeLabel.leadingAnchor.constraint(equalTo: badgePill.leadingAnchor, constant: 9),
            badgeLabel.trailingAnchor.constraint(equalTo: badgePill.trailingAnchor, constant: -9),
            badgeLabel.centerYAnchor.constraint(equalTo: badgePill.centerYAnchor),

            detailLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            detailLabel.trailingAnchor.constraint(equalTo: artView.leadingAnchor, constant: -18),
            detailLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 10),
            detailLabel.bottomAnchor.constraint(equalTo: content.bottomAnchor),

            artView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            artView.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 6),
            artView.widthAnchor.constraint(equalToConstant: 104),
            artView.heightAnchor.constraint(equalToConstant: 104),
            artView.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor),
        ])

        card.setAccessibilityElement(true)
        card.setAccessibilityRole(.group)
        card.setAccessibilityLabel("拉伸指令，第 1 条，共 \(totalSteps) 条")
        card.setAccessibilityValue("\(current.title)：\(current.detail)")

        stepPanels.append(StepPanelRefs(
            contentContainer: content,
            titleLabel: titleLabel,
            badgeLabel: badgeLabel,
            detailLabel: detailLabel,
            cardView: card,
            artView: artView
        ))
        return card
    }

    private func formattedStepDetail(_ text: String) -> NSAttributedString {
        let para = NSMutableParagraphStyle()
        para.lineSpacing = 5
        para.alignment = .left
        return NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 15, weight: .regular),
            .foregroundColor: Palette.overlayPrimaryText.withAlphaComponent(0.86),
            .paragraphStyle: para,
        ])
    }

    private func applyCurrentStep(animated: Bool) {
        guard let slot = currentSlot else { return }
        let n = max(1, StepsStore.shared.list.count)
        let s = StepsStore.shared.step(slot.index)
        let num = slot.index + 1
        let badge = "第 \(num) / 共 \(n) 条 · 本条约 \(slot.seconds) 秒"

        let apply = { [weak self] in
            guard let self else { return }
            for panel in self.stepPanels {
                panel.titleLabel.stringValue = s.title
                panel.badgeLabel.stringValue = badge
                panel.detailLabel.attributedStringValue = self.formattedStepDetail(s.detail)
                panel.artView.update(figure: s.figure)
                panel.cardView.setAccessibilityLabel("拉伸指令，第 \(num) 条，共 \(n) 条，约 \(slot.seconds) 秒")
                panel.cardView.setAccessibilityValue("\(s.title)：\(s.detail)")
            }
        }

        guard animated, !stepPanels.isEmpty else { apply(); return }

        for panel in stepPanels {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.16
                ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
                panel.contentContainer.animator().alphaValue = 0
            }, completionHandler: {
                apply()
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.22
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    panel.contentContainer.animator().alphaValue = 1
                }
            })
        }
    }

    /// 手动切换（← / →）：从新指令起重排剩余时间，仍然走完所有指令
    private func advanceStep(by delta: Int) {
        let n = max(1, StepsStore.shared.list.count)
        guard n > 1 else { return }
        let from = ((currentSlot?.index ?? 0) + delta % n + n) % n
        slots = StepsStore.shared.scheduleFrom(index: from, totalSeconds: max(n * 6, Int(remaining)))
        stepElapsed = 0
        currentSlot = slots.isEmpty ? nil : slots.removeFirst()
        stepIndex = currentSlot?.index ?? from
        applyCurrentStep(animated: true)
    }

    /// 准备结束 → 正式开始计时（也可以按空格提前开始）
    private func startActive() {
        guard prepLeft > 0 else { return }
        prepLeft = 0
        remaining = total
        lastShownSecond = Int(remaining)
        for ring in rings {
            ring.setCaption("剩余时间")
            ring.update(remaining: remaining, total: total, animated: true)
        }
        for label in subtitleLabels { label.stringValue = activeSubtitle }
        NSSound(named: "Glass")?.play()
    }

    private func tick() {
        // 准备阶段：只走准备倒计时，让用户先把文字看完
        if prepLeft > 0 {
            prepLeft -= 1
            let psec = Int(max(0, prepLeft))
            if psec != lastShownSecond {
                lastShownSecond = psec
                for ring in rings {
                    ring.update(remaining: prepLeft, total: max(1, prepTotal), animated: true)
                }
            }
            if prepLeft <= 0 { startActive() }
            return
        }

        remaining -= 1
        let sec = Int(max(0, remaining))
        if sec != lastShownSecond {
            lastShownSecond = sec
            for ring in rings { ring.update(remaining: remaining, total: total, animated: true) }
        }

        if kind == .rest {
            for panel in stepPanels { panel.artView.pulseOnce() }
        }
        if kind == .rest, let slot = currentSlot {
            stepElapsed += 1
            if stepElapsed >= slot.seconds {
                stepElapsed = 0
                if !slots.isEmpty {
                    currentSlot = slots.removeFirst()
                    stepIndex = currentSlot?.index ?? stepIndex
                    applyCurrentStep(animated: true)
                }
            }
        }

        if remaining <= 0 { finish(.finished) }
    }

    @objc private func skipTapped() { finish(.skipped) }
    @objc private func postponeTapped() { finish(.postponed) }

    func finish(_ result: BreakResult) {
        guard !windows.isEmpty else { return }
        timer?.invalidate(); timer = nil
        let closingWindows = windows
        windows.removeAll()
        rings.removeAll()
        stepPanels.removeAll()
        slots.removeAll()
        currentSlot = nil

        let cb = onFinish
        onFinish = nil
        cb?(result)

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.20
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            for w in closingWindows { w.animator().alphaValue = 0 }
        }, completionHandler: {
            for w in closingWindows { w.orderOut(nil) }
        })
    }
}

// MARK: - 屏幕边缘微光（非侵入提醒：不抢焦点、不吃鼠标事件）

final class EdgeGlow {
    private var windows: [NSWindow] = []
    private var hideTimer: Timer?

    func flash(kind: BreakKind, edge: CGFloat = 6, duration: Double = 7) {
        dismiss()
        let accent = kind == .micro ? Palette.microAccent : Palette.restAccent
        for screen in NSScreen.screens {
            let f = screen.frame
            let w = NSWindow(contentRect: f, styleMask: .borderless, backing: .buffered, defer: false)
            w.level = .statusBar
            w.isOpaque = false
            w.backgroundColor = .clear
            w.hasShadow = false
            w.ignoresMouseEvents = true          // 完全不挡鼠标
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]

            let v = NSView(frame: NSRect(origin: .zero, size: f.size))
            v.wantsLayer = true
            let shape = CAShapeLayer()
            let inset = edge / 2 + 1
            shape.path = CGPath(roundedRect: CGRect(x: inset, y: inset,
                                                    width: f.width - inset * 2,
                                                    height: f.height - inset * 2),
                                cornerWidth: 14, cornerHeight: 14, transform: nil)
            shape.fillColor = nil
            shape.strokeColor = accent.cgColor
            shape.lineWidth = edge
            shape.opacity = 0
            v.layer?.addSublayer(shape)

            let pulse = CABasicAnimation(keyPath: "opacity")
            pulse.fromValue = 0.06
            pulse.toValue = 0.5
            pulse.duration = 1.1
            pulse.autoreverses = true
            pulse.repeatCount = 3
            pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            shape.add(pulse, forKey: "pulse")

            w.contentView = v
            w.orderFrontRegardless()
            windows.append(w)
        }

        let t = Timer(timeInterval: duration, repeats: false) { [weak self] _ in self?.dismiss() }
        t.tolerance = 0.3
        RunLoop.main.add(t, forMode: .common)
        hideTimer = t
    }

    func dismiss() {
        hideTimer?.invalidate(); hideTimer = nil
        for w in windows { w.orderOut(nil) }
        windows.removeAll()
    }

    var isShowing: Bool { !windows.isEmpty }
}

// MARK: - 温和模式：通知中心 + HUD 兜底

final class HUDContainerView: NSVisualEffectView {
    weak var iconBadge: NSView?
    var accentColor: NSColor = Palette.microAccent

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        material = .popover
        state = .active
        blendingMode = .behindWindow
        wantsLayer = true
        layer?.cornerRadius = 16
        layer?.borderWidth = 1
        layer?.masksToBounds = true
        refreshColors()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshColors()
    }

    func refreshColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderColor = Palette.hudBorder.cgColor
            iconBadge?.layer?.backgroundColor = accentColor.withAlphaComponent(0.14).cgColor
        }
    }
}

final class HUDBanner: NSObject {
    private var panel: NSPanel?
    private var closeTimer: Timer?
    private var countdownTimer: Timer?
    private var onOpen: (() -> Void)?
    private var onCancel: (() -> Void)?
    private var onDefer: (() -> Void)?
    private var actionButtons: [NSButton] = []

    var isVisible: Bool { panel != nil }

    /// 预告倒计时：横幅里每秒递减，到点自动开始
    func countdown(kind: BreakKind, seconds: Int, title: String, body: String,
                   onStart: @escaping () -> Void, onCancel: @escaping () -> Void) {
        let deadline = Date().addingTimeInterval(Double(seconds))
        let field = show(kind: kind, title: title, body: "\(body) · \(seconds) 秒后开始", onOpen: onStart)
        self.onCancel = onCancel
        closeTimer?.invalidate()
        closeTimer = nil

        var fired = false
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            let left = Int(ceil(deadline.timeIntervalSinceNow))
            if left <= 0 {
                timer.invalidate()
                guard !fired else { return }
                fired = true
                self.openNow()
            } else {
                field?.stringValue = "\(body) · \(left) 秒后开始"
            }
        }
        t.tolerance = 0.2
        RunLoop.main.add(t, forMode: .common)
        countdownTimer = t
    }

    func openNow() {
        let cb = onOpen
        countdownTimer?.invalidate(); countdownTimer = nil
        close(animated: true)
        cb?()
    }

    enum Anchor { case topRight, topCenter }

    @discardableResult
    func show(kind: BreakKind = .micro, title: String, body: String,
              deferTitle: String? = nil,
              anchor: Anchor = .topRight,
              onOpen: @escaping () -> Void,
              onDefer: (() -> Void)? = nil) -> NSTextField? {
        let previousCancel = self.onCancel
        close(animated: false)
        previousCancel?()
        self.onOpen = onOpen
        self.onDefer = onDefer
        guard let screen = NSScreen.main else { return nil }
        let size = NSSize(width: 368, height: 112)
        let vf = screen.visibleFrame
        let x: CGFloat = anchor == .topCenter
            ? vf.midX - size.width / 2
            : vf.maxX - size.width - 16
        let targetFrame = NSRect(
            x: x,
            y: vf.maxY - size.height - 12,
            width: size.width,
            height: size.height
        )
        // 中上从上方落下，右上从右侧滑入
        let startFrame = anchor == .topCenter
            ? targetFrame.offsetBy(dx: 0, dy: 14)
            : targetFrame.offsetBy(dx: 18, dy: 0)

        let p = NSPanel(contentRect: startFrame,
                        styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        p.level = .statusBar
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.alphaValue = 0
        p.isFloatingPanel = true
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        p.setAccessibilityLabel("EyeGuard 休息提醒")

        let accent = kind == .micro ? Palette.microAccent : Palette.restAccent
        let bg = HUDContainerView(frame: NSRect(origin: .zero, size: size))
        bg.accentColor = accent

        let badge = NSView(frame: NSRect(x: 14, y: size.height - 52, width: 38, height: 38))
        badge.wantsLayer = true
        badge.layer?.cornerRadius = 10
        bg.iconBadge = badge

        let iconView = NSImageView(frame: NSRect(x: 9, y: 9, width: 20, height: 20))
        iconView.image = Palette.sfSymbol(kind == .micro ? "eye.fill" : "figure.walk", size: 16, weight: .medium, color: accent)
        iconView.imageScaling = .scaleProportionallyDown
        badge.addSubview(iconView)
        bg.addSubview(badge)

        let textX: CGFloat = 62
        let textW: CGFloat = size.width - textX - 14

        let t = NSTextField(labelWithString: title)
        t.font = .systemFont(ofSize: 13.5, weight: .semibold)
        t.textColor = .labelColor
        t.lineBreakMode = .byTruncatingTail
        t.maximumNumberOfLines = 1
        t.frame = NSRect(x: textX, y: size.height - 32, width: textW, height: 18)
        bg.addSubview(t)

        let b = NSTextField(wrappingLabelWithString: body)
        b.font = .systemFont(ofSize: 11.5, weight: .regular)
        b.textColor = .secondaryLabelColor
        b.lineBreakMode = .byTruncatingTail
        b.maximumNumberOfLines = 2
        b.cell?.truncatesLastVisibleLine = true
        b.frame = NSRect(x: textX, y: 42, width: textW, height: 32)
        bg.addSubview(b)

        let go = NSButton(title: "现在休息", target: self, action: #selector(openTapped))
        go.bezelStyle = .rounded
        go.controlSize = .small
        go.keyEquivalent = "\r"
        go.frame = NSRect(x: textX, y: 12, width: 84, height: 24)
        go.setAccessibilityLabel("立即开始休息")
        bg.addSubview(go)

        var nextX: CGFloat = textX + 90
        if let deferTitle {
            let later = NSButton(title: deferTitle, target: self, action: #selector(deferTapped))
            later.bezelStyle = .rounded
            later.controlSize = .small
            later.frame = NSRect(x: nextX, y: 12, width: 78, height: 24)
            later.setAccessibilityLabel("延后再提醒")
            bg.addSubview(later)
            nextX += 84
        }

        let no = NSButton(title: "忽略", target: self, action: #selector(closeTapped))
        no.bezelStyle = .rounded
        no.controlSize = .small
        no.frame = NSRect(x: nextX, y: 12, width: 58, height: 24)
        no.setAccessibilityLabel("忽略本次提醒")
        bg.addSubview(no)

        actionButtons = [go, no]
        bg.refreshColors()
        p.contentView = bg
        p.orderFrontRegardless()
        panel = p

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.24
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            p.animator().alphaValue = 1
            p.animator().setFrame(targetFrame, display: true)
        }

        let timer = Timer(timeInterval: 12, repeats: false) { [weak self] _ in self?.closeTapped() }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        closeTimer = timer
        return b
    }

    @objc private func openTapped() {
        let cb = onOpen
        close(animated: true)
        cb?()
    }

    func setCancelHandler(_ cb: @escaping () -> Void) {
        onCancel = cb
    }

    /// 提示型浮窗：隐藏按钮，只留文字
    func hideActions(persistent: Bool = false) {
        for b in actionButtons { b.isHidden = true }
        panel?.ignoresMouseEvents = true
        closeTimer?.invalidate()
        closeTimer = nil
        guard !persistent else { return }
        let t = Timer(timeInterval: 3.5, repeats: false) { [weak self] _ in self?.close(animated: true) }
        t.tolerance = 0.4
        RunLoop.main.add(t, forMode: .common)
        closeTimer = t
    }

    @objc private func deferTapped() {
        let cb = onDefer
        onDefer = nil
        close(animated: true)
        cb?()
    }

    @objc private func closeTapped() {
        let cancel = onCancel
        onCancel = nil
        close(animated: true)
        cancel?()
    }

    func close(animated: Bool = true) {
        closeTimer?.invalidate(); closeTimer = nil
        countdownTimer?.invalidate(); countdownTimer = nil
        onOpen = nil
        onCancel = nil
        onDefer = nil
        guard let closingPanel = panel else { return }
        panel = nil
        guard animated else {
            closingPanel.orderOut(nil)
            return
        }
        let endFrame = closingPanel.frame.offsetBy(dx: 12, dy: 0)
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.18
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            closingPanel.animator().alphaValue = 0
            closingPanel.animator().setFrame(endFrame, display: true)
        }, completionHandler: {
            closingPanel.orderOut(nil)
        })
    }
}

final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()

    private var authorized = false
    private var didBootstrap = false
    private var pendingOpen: [String: () -> Void] = [:]
    private let hud = HUDBanner()

    var isHUDVisible: Bool { hud.isVisible }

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
            hud.show(kind: kind, title: title, body: body, onOpen: onOpen)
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

    /// 边缘微光模式的配套浮窗：现在休息 / 延后 N 分钟 / 忽略
    func prompt(kind: BreakKind, title: String, body: String, deferMinutes: Int,
                onStart: @escaping () -> Void,
                onDefer: @escaping () -> Void,
                onCancel: @escaping () -> Void) {
        hud.show(kind: kind, title: title, body: body,
                 deferTitle: "延后 \(deferMinutes) 分钟",
                 onOpen: onStart, onDefer: onDefer)
        hud.setCancelHandler(onCancel)
    }

    /// 无按钮提示（离座、眨眼、手动记一次休息等）
    func toast(title: String, body: String, persistent: Bool = false) {
        hud.show(kind: .micro, title: title, body: body, anchor: .topCenter, onOpen: {})
        hud.hideActions(persistent: persistent)
    }

    /// 休息前预告：横幅倒计时（通知中心没法倒计时，所以预告统一走 HUD）
    func warn(kind: BreakKind, seconds: Int, title: String, body: String,
              onStart: @escaping () -> Void, onCancel: @escaping () -> Void) {
        hud.countdown(kind: kind, seconds: seconds, title: title, body: body,
                      onStart: onStart, onCancel: onCancel)
    }

    func dismissHUD() { hud.close(animated: true) }
}

// MARK: - 统计面板

final class SurfaceCardView: NSView {
    var cornerRadiusValue: CGFloat = 10 {
        didSet { layer?.cornerRadius = cornerRadiusValue }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = cornerRadiusValue
        layer?.borderWidth = 1
        refreshColors()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshColors()
    }

    func refreshColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = Palette.cardSurface.cgColor
            layer?.borderColor = Palette.cardBorder.cgColor
        }
    }
}

final class ChartView: NSView {
    var data: [(date: String, seconds: Int)] = [] {
        didSet {
            hoveredIndex = nil
            needsDisplay = true
        }
    }
    var budget: Int = 8 * 3600 {
        didSet { needsDisplay = true }
    }

    private var hoveredIndex: Int?
    private var trackingAreaRef: NSTrackingArea?
    private var columnRects: [NSRect] = []
    private var plotRect: NSRect = .zero

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("近 14 天屏幕使用时长柱状图")
    }

    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let old = trackingAreaRef { removeTrackingArea(old) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseMoved(with event: NSEvent) {
        guard !data.isEmpty, data.contains(where: { $0.seconds > 0 }) else { return }
        let pt = convert(event.locationInWindow, from: nil)
        let newIndex: Int?
        if plotRect.insetBy(dx: -4, dy: -6).contains(pt) {
            newIndex = columnRects.firstIndex { pt.x >= $0.minX && pt.x <= $0.maxX }
        } else {
            newIndex = nil
        }
        if newIndex != hoveredIndex {
            hoveredIndex = newIndex
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        if hoveredIndex != nil {
            hoveredIndex = nil
            needsDisplay = true
        }
    }

    private func formatChineseDate(_ iso: String) -> String {
        let parts = iso.split(separator: "-")
        guard parts.count == 3, let m = Int(parts[1]), let d = Int(parts[2]) else { return iso }
        return "\(m)月\(d)日"
    }

    private func formatAxisDay(_ iso: String) -> String {
        let parts = iso.split(separator: "-")
        guard parts.count == 3 else { return String(iso.suffix(5)) }
        return "\(parts[1])/\(parts[2])"
    }

    private func topRoundedBarPath(rect: NSRect, radius: CGFloat) -> NSBezierPath {
        let r = min(radius, rect.width / 2, rect.height)
        let path = NSBezierPath()
        // 翻转坐标系：minY 在上方，maxY 在下方基线
        path.move(to: NSPoint(x: rect.minX, y: rect.maxY))
        path.line(to: NSPoint(x: rect.minX, y: rect.minY + r))
        path.appendArc(withCenter: NSPoint(x: rect.minX + r, y: rect.minY + r),
                       radius: r, startAngle: 180, endAngle: 270, clockwise: false)
        path.line(to: NSPoint(x: rect.maxX - r, y: rect.minY))
        path.appendArc(withCenter: NSPoint(x: rect.maxX - r, y: rect.minY + r),
                       radius: r, startAngle: 270, endAngle: 360, clockwise: false)
        path.line(to: NSPoint(x: rect.maxX, y: rect.maxY))
        path.close()
        return path
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.clear.setFill()
        dirtyRect.fill()

        let hasAnyData = data.contains { $0.seconds > 0 }
        guard !data.isEmpty, hasAnyData else {
            columnRects = []
            drawEmptyState()
            return
        }

        let left: CGFloat = 38
        let right: CGFloat = 14
        let top: CGFloat = 18
        let bottom: CGFloat = 28
        let chartW = max(1, bounds.width - left - right)
        let chartH = max(1, bounds.height - top - bottom)
        let baselineY = top + chartH
        plotRect = NSRect(x: left, y: top, width: chartW, height: chartH)

        let budgetHours = Double(max(1, budget)) / 3600.0
        let maxDataHours = Double(data.map(\.seconds).max() ?? 0) / 3600.0
        let rawMax = max(maxDataHours, budgetHours, 2.0)
        let step: Double
        if rawMax <= 4 { step = 1 }
        else if rawMax <= 10 { step = 2 }
        else if rawMax <= 15 { step = 3 }
        else { step = 4 }
        let yMaxHours = max(step * 2, ceil((rawMax * 1.08) / step) * step)

        // Y 轴刻度线与小时标签
        let axisAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .regular),
            .foregroundColor: NSColor.tertiaryLabelColor,
        ]
        var tickH: Double = 0
        while tickH <= yMaxHours + 0.001 {
            let y = baselineY - CGFloat(tickH / yMaxHours) * chartH
            let line = NSBezierPath()
            line.move(to: NSPoint(x: left, y: round(y) + 0.5))
            line.line(to: NSPoint(x: bounds.width - right, y: round(y) + 0.5))
            line.lineWidth = tickH == 0 ? 1.0 : 0.75
            NSColor.separatorColor.withAlphaComponent(tickH == 0 ? 0.55 : 0.30).setStroke()
            line.stroke()

            let label = NSAttributedString(string: "\(Int(tickH))h", attributes: axisAttrs)
            let sz = label.size()
            label.draw(at: NSPoint(x: left - sz.width - 7, y: y - sz.height / 2))
            tickH += step
        }

        // 柱状图与今日高亮
        let n = data.count
        let slotW = chartW / CGFloat(n)
        let gap: CGFloat = min(8, max(4, slotW * 0.24))
        let barW = max(8, slotW - gap)
        let todayKey = StatsStore.key()

        columnRects = []
        var barTopPoints: [NSPoint] = []

        for (i, item) in data.enumerated() {
            let slotX = left + CGFloat(i) * slotW
            let barX = slotX + (slotW - barW) / 2
            columnRects.append(NSRect(x: slotX, y: top, width: slotW, height: chartH))

            let isToday = (item.date == todayKey)
            let isHovered = (hoveredIndex == i)
            let ratio = Double(item.seconds) / Double(max(1, budget))
            let hours = Double(item.seconds) / 3600.0
            let h = item.seconds > 0 ? max(3, CGFloat(hours / yMaxHours) * chartH) : 0
            let barY = baselineY - h
            barTopPoints.append(NSPoint(x: barX + barW / 2, y: barY))

            if isHovered {
                let hoverRect = NSRect(x: slotX + 2, y: top - 4, width: slotW - 4, height: chartH + 6)
                NSColor.labelColor.withAlphaComponent(0.05).setFill()
                NSBezierPath(roundedRect: hoverRect, xRadius: 6, yRadius: 6).fill()
            }

            if item.seconds > 0 {
                let rect = NSRect(x: barX, y: barY, width: barW, height: h)
                let path = topRoundedBarPath(rect: rect, radius: min(4, barW / 2))
                let color = loadColor(ratio)
                let alpha: CGFloat = isHovered ? 1.0 : (isToday ? 0.94 : 0.78)
                color.withAlphaComponent(alpha).setFill()
                path.fill()

                if isToday {
                    let strokeRect = rect.insetBy(dx: 0.75, dy: 0.75)
                    let strokePath = topRoundedBarPath(rect: strokeRect, radius: min(3.5, strokeRect.width / 2))
                    strokePath.lineWidth = 1.6
                    NSColor.labelColor.withAlphaComponent(0.45).setStroke()
                    strokePath.stroke()
                }
            } else {
                let dotRect = NSRect(x: barX + barW * 0.25, y: baselineY - 2, width: barW * 0.5, height: 2)
                NSColor.quaternaryLabelColor.setFill()
                NSBezierPath(roundedRect: dotRect, xRadius: 1, yRadius: 1).fill()
            }

            // X 轴日期标签（今日加粗高亮）
            let dayText = isToday ? "今天" : formatAxisDay(item.date)
            let dayAttrs: [NSAttributedString.Key: Any] = [
                .font: isToday
                    ? NSFont.systemFont(ofSize: 9.5, weight: .semibold)
                    : NSFont.monospacedDigitSystemFont(ofSize: 9, weight: isHovered ? .medium : .regular),
                .foregroundColor: (isToday || isHovered) ? NSColor.labelColor : NSColor.secondaryLabelColor,
            ]
            let s = NSAttributedString(string: dayText, attributes: dayAttrs)
            let sz = s.size()
            s.draw(at: NSPoint(x: barX + (barW - sz.width) / 2, y: baselineY + 7))
        }

        // 每日额度虚线 + 内联标签（绘制在柱子上层保证清晰可读）
        let budgetY = baselineY - CGFloat(budgetHours / yMaxHours) * chartH
        let dash = NSBezierPath()
        dash.move(to: NSPoint(x: left, y: round(budgetY) + 0.5))
        dash.line(to: NSPoint(x: bounds.width - right, y: round(budgetY) + 0.5))
        dash.lineWidth = 1.2
        dash.setLineDash([4, 4], count: 2, phase: 0)
        Palette.loadOrange.withAlphaComponent(0.65).setStroke()
        dash.stroke()

        let budgetTagText = NSAttributedString(
            string: "额度 \(Int(budgetHours.rounded()))h",
            attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .medium),
                .foregroundColor: Palette.loadOrange,
            ]
        )
        let tagSz = budgetTagText.size()
        let tagW = tagSz.width + 10
        let tagH = tagSz.height + 4
        let tagX = bounds.width - right - tagW - 2
        let tagY = max(2, budgetY - tagH - 4)
        let tagRect = NSRect(x: tagX, y: tagY, width: tagW, height: tagH)
        Palette.tooltipSurface.withAlphaComponent(0.90).setFill()
        NSBezierPath(roundedRect: tagRect, xRadius: 5, yRadius: 5).fill()
        Palette.loadOrange.withAlphaComponent(0.32).setStroke()
        let tagBorder = NSBezierPath(roundedRect: tagRect.insetBy(dx: 0.5, dy: 0.5), xRadius: 5, yRadius: 5)
        tagBorder.lineWidth = 0.8
        tagBorder.stroke()
        budgetTagText.draw(at: NSPoint(x: tagRect.minX + 5, y: tagRect.minY + 2))

        // 悬停气泡提示
        if let idx = hoveredIndex, data.indices.contains(idx), barTopPoints.indices.contains(idx) {
            drawHoverTooltip(index: idx, anchor: barTopPoints[idx], todayKey: todayKey, left: left, right: right)
        }
    }

    private func drawHoverTooltip(index: Int, anchor: NSPoint, todayKey: String, left: CGFloat, right: CGFloat) {
        let item = data[index]
        let isToday = (item.date == todayKey)
        let ratio = Double(item.seconds) / Double(max(1, budget))

        let line1 = NSAttributedString(
            string: formatChineseDate(item.date) + (isToday ? " · 今天" : ""),
            attributes: [
                .font: NSFont.systemFont(ofSize: 10.5, weight: .medium),
                .foregroundColor: NSColor.secondaryLabelColor,
            ]
        )
        let line2Text = item.seconds > 0
            ? "\(fmtDuration(item.seconds))  (\(Int(ratio * 100))% · \(loadLabel(ratio)))"
            : "当日无使用记录"
        let line2 = NSAttributedString(
            string: line2Text,
            attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold),
                .foregroundColor: item.seconds > 0 ? loadColor(ratio) : NSColor.tertiaryLabelColor,
            ]
        )

        let sz1 = line1.size()
        let sz2 = line2.size()
        let padX: CGFloat = 10
        let padY: CGFloat = 7
        let tipW = max(sz1.width, sz2.width) + padX * 2
        let tipH = sz1.height + sz2.height + padY * 2 + 2

        var tipX = anchor.x - tipW / 2
        tipX = max(left, min(bounds.width - right - tipW, tipX))
        var tipY = anchor.y - tipH - 10
        if tipY < 4 { tipY = min(anchor.y + 10, bounds.height - tipH - 30) }

        let tipRect = NSRect(x: round(tipX), y: round(tipY), width: ceil(tipW), height: ceil(tipH))
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.16)
        shadow.shadowOffset = NSSize(width: 0, height: -2)
        shadow.shadowBlurRadius = 8
        shadow.set()
        Palette.tooltipSurface.setFill()
        NSBezierPath(roundedRect: tipRect, xRadius: 8, yRadius: 8).fill()
        NSGraphicsContext.restoreGraphicsState()

        Palette.cardBorder.setStroke()
        let border = NSBezierPath(roundedRect: tipRect.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
        border.lineWidth = 1
        border.stroke()

        line1.draw(at: NSPoint(x: tipRect.minX + padX, y: tipRect.minY + padY))
        line2.draw(at: NSPoint(x: tipRect.minX + padX, y: tipRect.minY + padY + sz1.height + 2))
    }

    private func drawEmptyState() {
        let icon = Palette.sfSymbol("chart.bar.xaxis", size: 28, weight: .light, color: .tertiaryLabelColor)
        let title = NSAttributedString(string: "暂无屏幕使用记录", attributes: [
            .font: NSFont.systemFont(ofSize: 14, weight: .medium),
            .foregroundColor: NSColor.secondaryLabelColor,
        ])
        let desc = NSAttributedString(string: "保持 EyeGuard 运行后，这里会按天记录近 14 天的用眼时长", attributes: [
            .font: NSFont.systemFont(ofSize: 11.5, weight: .regular),
            .foregroundColor: NSColor.tertiaryLabelColor,
        ])
        let tSz = title.size()
        let dSz = desc.size()
        let iconH: CGFloat = icon != nil ? 34 : 0
        let totalH = iconH + 10 + tSz.height + 6 + dSz.height
        var y = (bounds.height - totalH) / 2

        if let icon {
            let iconW: CGFloat = 34
            icon.draw(in: NSRect(x: (bounds.width - iconW) / 2, y: y, width: iconW, height: iconH))
            y += iconH + 10
        }
        title.draw(at: NSPoint(x: (bounds.width - tSz.width) / 2, y: y))
        y += tSz.height + 6
        desc.draw(at: NSPoint(x: (bounds.width - dSz.width) / 2, y: y))
    }
}

final class TintPillView: NSView {
    var tintColor: NSColor = Palette.loadGreen {
        didSet { refreshColor() }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 11
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshColor()
    }

    func refreshColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = tintColor.withAlphaComponent(0.14).cgColor
        }
    }
}

final class StatsWindowController {
    private var window: NSWindow?
    private var headlineLabel: NSTextField?
    private var statusBadge: TintPillView?
    private var statusBadgeLabel: NSTextField?
    private var kpiTodayValue: NSTextField?
    private var kpiTodaySub: NSTextField?
    private var kpiWeekValue: NSTextField?
    private var kpiAvgValue: NSTextField?
    private var kpiAvgSub: NSTextField?
    private var chartView: ChartView?

    func show() {
        if let w = window {
            updateData()
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 660, height: 452),
                         styleMask: [.titled, .closable, .miniaturizable],
                         backing: .buffered, defer: false)
        w.title = "EyeGuard · 屏幕时长"
        w.center()
        w.isReleasedWhenClosed = false
        w.backgroundColor = .windowBackgroundColor

        let root = NSView(frame: NSRect(x: 0, y: 0, width: 660, height: 452))

        // 顶部主标题 + 状态胶囊
        let headline = NSTextField(labelWithString: "")
        headline.translatesAutoresizingMaskIntoConstraints = false
        headline.font = .monospacedDigitSystemFont(ofSize: 21, weight: .semibold)
        headline.textColor = .labelColor
        headlineLabel = headline

        let badge = TintPillView()
        statusBadge = badge

        let badgeLabel = NSTextField(labelWithString: "")
        badgeLabel.translatesAutoresizingMaskIntoConstraints = false
        badgeLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
        badge.addSubview(badgeLabel)
        statusBadgeLabel = badgeLabel

        let rangeNote = NSTextField(labelWithString: "近 14 天用眼趋势")
        rangeNote.translatesAutoresizingMaskIntoConstraints = false
        rangeNote.font = .systemFont(ofSize: 12, weight: .regular)
        rangeNote.textColor = .secondaryLabelColor

        root.addSubview(headline)
        root.addSubview(badge)
        root.addSubview(rangeNote)

        // 三栏概览卡片
        let kpiRow = NSStackView()
        kpiRow.orientation = .horizontal
        kpiRow.distribution = .fillEqually
        kpiRow.spacing = 10
        kpiRow.translatesAutoresizingMaskIntoConstraints = false

        let (card1, v1, s1) = makeKPICard(title: "今日额度")
        let (card2, v2, s2) = makeKPICard(title: "近 7 天累计")
        let (card3, v3, s3) = makeKPICard(title: "7 日日均")
        kpiTodayValue = v1
        kpiTodaySub = s1
        kpiWeekValue = v2
        s2.stringValue = "含今日在内的 7 天合计"
        kpiAvgValue = v3
        kpiAvgSub = s3

        kpiRow.addArrangedSubview(card1)
        kpiRow.addArrangedSubview(card2)
        kpiRow.addArrangedSubview(card3)
        root.addSubview(kpiRow)

        // 图表卡片
        let chartCard = SurfaceCardView()
        chartCard.cornerRadiusValue = 12
        root.addSubview(chartCard)

        let chartHeader = NSTextField(labelWithString: "每日屏幕时长（悬停查看详情）")
        chartHeader.translatesAutoresizingMaskIntoConstraints = false
        chartHeader.font = .systemFont(ofSize: 11.5, weight: .medium)
        chartHeader.textColor = .secondaryLabelColor
        chartCard.addSubview(chartHeader)

        let legend = makeLegendRow()
        chartCard.addSubview(legend)

        let chart = ChartView()
        chart.translatesAutoresizingMaskIntoConstraints = false
        chartCard.addSubview(chart)
        chartView = chart

        NSLayoutConstraint.activate([
            headline.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 22),
            headline.topAnchor.constraint(equalTo: root.topAnchor, constant: 20),

            badge.leadingAnchor.constraint(equalTo: headline.trailingAnchor, constant: 10),
            badge.centerYAnchor.constraint(equalTo: headline.centerYAnchor),
            badge.heightAnchor.constraint(equalToConstant: 22),
            badgeLabel.leadingAnchor.constraint(equalTo: badge.leadingAnchor, constant: 9),
            badgeLabel.trailingAnchor.constraint(equalTo: badge.trailingAnchor, constant: -9),
            badgeLabel.centerYAnchor.constraint(equalTo: badge.centerYAnchor),

            rangeNote.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -22),
            rangeNote.centerYAnchor.constraint(equalTo: headline.centerYAnchor),

            kpiRow.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 22),
            kpiRow.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -22),
            kpiRow.topAnchor.constraint(equalTo: headline.bottomAnchor, constant: 16),
            kpiRow.heightAnchor.constraint(equalToConstant: 72),

            chartCard.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 22),
            chartCard.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -22),
            chartCard.topAnchor.constraint(equalTo: kpiRow.bottomAnchor, constant: 14),
            chartCard.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -20),

            chartHeader.leadingAnchor.constraint(equalTo: chartCard.leadingAnchor, constant: 14),
            chartHeader.topAnchor.constraint(equalTo: chartCard.topAnchor, constant: 12),

            legend.trailingAnchor.constraint(equalTo: chartCard.trailingAnchor, constant: -14),
            legend.centerYAnchor.constraint(equalTo: chartHeader.centerYAnchor),

            chart.leadingAnchor.constraint(equalTo: chartCard.leadingAnchor, constant: 8),
            chart.trailingAnchor.constraint(equalTo: chartCard.trailingAnchor, constant: -8),
            chart.topAnchor.constraint(equalTo: chartHeader.bottomAnchor, constant: 6),
            chart.bottomAnchor.constraint(equalTo: chartCard.bottomAnchor, constant: -8),
        ])

        w.contentView = root
        window = w
        updateData()
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func makeKPICard(title: String) -> (NSView, NSTextField, NSTextField) {
        let card = SurfaceCardView()
        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 11, weight: .medium)
        titleLabel.textColor = .secondaryLabelColor

        let valueLabel = NSTextField(labelWithString: "")
        valueLabel.translatesAutoresizingMaskIntoConstraints = false
        valueLabel.font = .monospacedDigitSystemFont(ofSize: 17, weight: .semibold)
        valueLabel.textColor = .labelColor

        let subLabel = NSTextField(labelWithString: "")
        subLabel.translatesAutoresizingMaskIntoConstraints = false
        subLabel.font = .systemFont(ofSize: 10.5, weight: .regular)
        subLabel.textColor = .tertiaryLabelColor

        card.addSubview(titleLabel)
        card.addSubview(valueLabel)
        card.addSubview(subLabel)

        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 13),
            titleLabel.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
            valueLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 13),
            valueLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 3),
            subLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 13),
            subLabel.topAnchor.constraint(equalTo: valueLabel.bottomAnchor, constant: 2),
        ])
        return (card, valueLabel, subLabel)
    }

    private func makeLegendRow() -> NSStackView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false

        let items: [(String, NSColor)] = [
            ("轻松", Palette.loadGreen),
            ("偏多", Palette.loadOrange),
            ("过量", Palette.loadRed),
        ]
        for (name, color) in items {
            let itemStack = NSStackView()
            itemStack.orientation = .horizontal
            itemStack.alignment = .centerY
            itemStack.spacing = 4

            let dot = NSImageView(image: Palette.statusDotImage(color: color, diameter: 6.5))
            dot.translatesAutoresizingMaskIntoConstraints = false
            let lbl = NSTextField(labelWithString: name)
            lbl.font = .systemFont(ofSize: 10.5, weight: .regular)
            lbl.textColor = .secondaryLabelColor

            itemStack.addArrangedSubview(dot)
            itemStack.addArrangedSubview(lbl)
            row.addArrangedSubview(itemStack)
        }
        return row
    }

    private func updateData() {
        let budget = max(1, Settings.dailyBudgetHours * 3600)
        let today = StatsStore.shared.today
        let weekTotal = StatsStore.shared.weekTotal
        let avg = weekTotal / 7
        let ratio = Double(today) / Double(budget)
        let avgRatio = Double(avg) / Double(budget)
        let pct = Int(ratio * 100)
        let color = loadColor(ratio)

        headlineLabel?.stringValue = "今日 \(fmtDuration(today))"
        statusBadgeLabel?.stringValue = "\(pct)% · \(loadLabel(ratio))"
        statusBadgeLabel?.textColor = color
        statusBadge?.tintColor = color

        kpiTodayValue?.stringValue = "\(pct)%"
        kpiTodayValue?.textColor = color
        kpiTodaySub?.stringValue = "每日上限 \(Settings.dailyBudgetHours) 小时"
        kpiWeekValue?.stringValue = fmtDuration(weekTotal)
        kpiAvgValue?.stringValue = fmtDuration(avg)
        kpiAvgSub?.stringValue = "约占额度 \(Int(avgRatio * 100))%"

        chartView?.budget = budget
        chartView?.data = StatsStore.shared.recent(14)
        chartView?.setAccessibilityValue(
            "今日使用 \(fmtDuration(today))，占额度 \(pct)%，近 7 天合计 \(fmtDuration(weekTotal))"
        )
    }

    func refreshIfOpen() {
        guard let w = window, w.isVisible else { return }
        updateData()
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var microLeft: Double = 0
    private var restLeft: Double = 0
    private var continuous: Double = 0
    private let blinkInterval: TimeInterval = 600
    private var blinkElapsed: TimeInterval = 0

    private var paused = false
    private var lastSample = Date()
    private var wasScreenBlack = false

    private var sampleTimer: Timer?
    private var sleepReasons: Set<Notification.Name> = []
    private var sleepStartedAt: Date?
    private var asleep: Bool { !sleepReasons.isEmpty }
    private var breakPending = false
    private var awaySince: Date?
    private var awayTicker: Timer?
    private let edgeGlow = EdgeGlow()

    private let overlay = BreakOverlay()
    private let statsWindow = StatsWindowController()
    private let stats = StatsStore.shared
    private let steps = StepsStore.shared

    private var statusItem: NSStatusItem!
    private var menu: NSMenu!
    private var headerItem: NSMenuItem!
    private var awayItem: NSMenuItem!
    private var restedItem: NSMenuItem!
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
        migrateDefaults()
        resetRound()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let btn = statusItem.button {
            btn.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            btn.imagePosition = .imageLeading
            btn.imageHugsTitle = true
            btn.setAccessibilityLabel("EyeGuard 用眼守护")
        }
        buildMenu()

        if Settings.breakStyle == .gentle || Settings.breakStyle == .mixed { Notifier.shared.bootstrap() }
        registerSleepObservers()

        lastSample = Date()
        scheduleSample()
        renderStatusBar(force: true)

        setupDemoHooks()
    }

    func applicationWillTerminate(_ note: Notification) { stats.save() }

    /// 一次性迁移：短休 20 秒 → 50 秒（20 秒太短，眼睛还没放松就结束了）
    private func migrateDefaults() {
        let d = UserDefaults.standard
        guard !d.bool(forKey: "migratedMicroBreak50") else { return }
        d.set(true, forKey: "migratedMicroBreak50")
        if (d.object(forKey: "microBreakSec") as? Int) == 20 {
            Settings.microBreakSec = 50
        }
    }

    // MARK: 计时

    private func resetRound() {
        microLeft = Double(Settings.microIntervalMin * 60)
        restLeft = Double(Settings.restIntervalMin * 60)
        continuous = 0
        blinkElapsed = 0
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

        guard !asleep, !paused, awaySince == nil, !overlay.isShowing, !breakPending else { return }

        let screenBlack = Self.isScreenOutputBlack()
        let previousScreenBlack = wasScreenBlack
        wasScreenBlack = screenBlack
        guard !screenBlack, !previousScreenBlack else { return }

        stats.add(seconds: dt)
        continuous += dt
        blinkElapsed += dt

        if Settings.restOn {
            restLeft -= dt
            if restLeft <= 0 { fireBreak(.rest); return }
        }
        if Settings.microOn {
            microLeft -= dt
            if microLeft <= 0 { fireBreak(.micro); return }
        }
        if blinkElapsed >= blinkInterval, !Notifier.shared.isHUDVisible {
            blinkElapsed = 0
            Notifier.shared.toast(title: "轻轻眨几下眼", body: "放松一下，然后继续手头的事。")
        }
        renderStatusBar()
    }

    // BlackScreen clears the gamma tables without putting the displays to sleep.
    private static func isScreenOutputBlack() -> Bool {
        let screens = NSScreen.screens
        return !screens.isEmpty && screens.allSatisfy { screen in
            guard let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value else {
                return false
            }
            let capacity = CGDisplayGammaTableCapacity(id)
            guard capacity > 0 else { return false }
            var red = [CGGammaValue](repeating: 0, count: Int(capacity))
            var green = red
            var blue = red
            var count: UInt32 = 0
            guard CGGetDisplayTransferByTable(id, capacity, &red, &green, &blue, &count) == .success,
                  count > 0 else { return false }
            return red.prefix(Int(count)).allSatisfy { $0 == 0 }
                && green.prefix(Int(count)).allSatisfy { $0 == 0 }
                && blue.prefix(Int(count)).allSatisfy { $0 == 0 }
        }
    }

    // MARK: 睡眠 / 锁屏

    private func registerSleepObservers() {
        let nc = NSWorkspace.shared.notificationCenter
        let transitions: [(Notification.Name, Notification.Name)] = [
            (NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification),
            (NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification),
            (NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification),
        ]
        for (sleep, wake) in transitions {
            nc.addObserver(forName: sleep, object: nil, queue: .main) { [weak self] _ in
                self?.systemSleeping(reason: sleep)
            }
            nc.addObserver(forName: wake, object: nil, queue: .main) { [weak self] _ in
                self?.systemWoke(reason: sleep)
            }
        }
    }

    private func systemSleeping(reason: Notification.Name) {
        guard sleepReasons.insert(reason).inserted, sleepReasons.count == 1 else { return }
        sleepStartedAt = Date()
        sampleTimer?.invalidate()
        sampleTimer = nil
        stats.save()
    }

    private func systemWoke(reason: Notification.Name) {
        guard sleepReasons.remove(reason) != nil, !asleep else { return }
        if let start = sleepStartedAt, Date().timeIntervalSince(start) >= Double(Settings.idleResetSec) {
            resetRound()
        }
        sleepStartedAt = nil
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
        microItem = action("", #selector(microNow), "b", symbol: "eye")
        menu.addItem(microItem)

        restItem = action("", #selector(restNow), "l", symbol: "figure.walk")
        menu.addItem(restItem)

        awayItem = action("离开工位（去厕所 / 走动）", #selector(toggleAway), "t", symbol: "figure.walk.motion")
        menu.addItem(awayItem)

        restedItem = action("记一次自然断点休息", #selector(markRested), "n", symbol: "wind")
        menu.addItem(restedItem)

        pauseItem = action("暂停计时", #selector(togglePause), "p", symbol: "pause.circle")
        menu.addItem(pauseItem)

        resetRoundItem = action("重置本轮计时", #selector(resetRoundAction), "r", symbol: "arrow.counterclockwise")
        menu.addItem(resetRoundItem)
        menu.addItem(.separator())

        // 统计与数据
        menu.addItem(action("屏幕时长统计…", #selector(openStats), "s", symbol: "chart.bar"))
        menu.addItem(action("重新计时（仅今天）", #selector(resetToday), "", symbol: "arrow.counterclockwise"))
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
            (.edge, "边缘微光 + 轻提示音（推荐）"),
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
        s2.submenu = presetMenu([30, 45, 50, 60, 90], unit: "秒", action: #selector(setMicroBreak(_:)), group: "microSec")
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

        let d1 = NSMenuItem(title: "延后档位", action: nil, keyEquivalent: "")
        d1.submenu = presetMenu([5, 10, 15], unit: "分钟", action: #selector(setDefer(_:)), group: "defer")
        advMenu.addItem(d1)
        advancedRoots["defer"] = d1

        let r1 = NSMenuItem(title: "离座恢复倍率", action: nil, keyEquivalent: "")
        let rMenu = NSMenu()
        for (label, v) in [("1.5×（保守）", 1.5), ("2×（默认）", 2.0), ("3×（恢复更快）", 3.0)] {
            let it = NSMenuItem(title: label, action: #selector(setRecovery(_:)), keyEquivalent: "")
            it.tag = Int(v * 10)
            it.target = self
            it.representedObject = "recovery"
            rMenu.addItem(it)
            presetItems.append(it)
        }
        r1.submenu = rMenu
        advMenu.addItem(r1)
        advancedRoots["recovery"] = r1

        let w1 = NSMenuItem(title: "预告（弹出前）", action: nil, keyEquivalent: "")
        w1.submenu = presetMenu([0, 3, 5, 10], unit: "秒", action: #selector(setWarn(_:)), group: "warn")
        advMenu.addItem(w1)
        advancedRoots["warn"] = w1

        let w2 = NSMenuItem(title: "准备阅读时间", action: nil, keyEquivalent: "")
        w2.submenu = presetMenu([0, 3, 5, 7, 10], unit: "秒", action: #selector(setPrep(_:)), group: "prep")
        advMenu.addItem(w2)
        advancedRoots["prep"] = w2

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
            "warn": Settings.warnSeconds,
            "prep": Settings.prepSeconds,
            "defer": Settings.deferMinutes,
            "recovery": Int(Settings.recoveryRate * 10),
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
        advancedRoots["warn"]?.attributedTitle = tabbedTitle(left: "预告（弹出前）", right: Settings.warnSeconds == 0 ? "关闭" : "\(Settings.warnSeconds) 秒", tabLocation: 176)
        advancedRoots["prep"]?.attributedTitle = tabbedTitle(left: "准备阅读时间", right: "\(Settings.prepSeconds) 秒", tabLocation: 176)
        advancedRoots["defer"]?.attributedTitle = tabbedTitle(left: "延后档位", right: "\(Settings.deferMinutes) 分钟", tabLocation: 176)
        advancedRoots["recovery"]?.attributedTitle = tabbedTitle(left: "离座恢复倍率", right: String(format: "%.1f×", Settings.recoveryRate), tabLocation: 176)

        for (i, it) in schemeItems.enumerated() {
            it.state = Settings.matches(schemes[i]) ? .on : .off
        }
        let styleIndex: Int
        switch Settings.breakStyle {
        case .edge: styleIndex = 0
        case .overlay: styleIndex = 1
        case .gentle: styleIndex = 2
        case .mixed: styleIndex = 3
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

        if let since = awaySince {
            awayItem.state = .on
            awayItem.image = Palette.sfSymbol("figure.walk.arrival", size: 13, weight: .medium,
                                              color: Palette.restAccent)
            awayItem.attributedTitle = tabbedTitle(
                left: "回到工位",
                right: "已离开 " + fmtClock(Date().timeIntervalSince(since)),
                leftFont: .systemFont(ofSize: 13, weight: .medium),
                rightFont: .monospacedDigitSystemFont(ofSize: 12, weight: .regular),
                leftColor: Palette.restAccent,
                rightColor: Palette.restAccent,
                tabLocation: 238
            )
        } else {
            awayItem.state = .off
            awayItem.image = Palette.sfSymbol("figure.walk.departure", size: 13)
            awayItem.title = stats.awayToday > 0
                ? "离开工位 · 今日已离开 \(fmtDuration(stats.awayToday))"
                : "离开工位 · 去厕所 / 走动"
        }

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

        let n = steps.list.count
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
        let awayElapsed = awaySince.map { Int(Date().timeIntervalSince($0)) }
        let mode = overlay.isShowing ? 2 : (awayElapsed != nil ? 3 : (paused ? 1 : 0))
        let awayKey = awayElapsed.map { $0 / 5 } ?? -1

        let key = "\(mode)|\(pct)|\(tier)|\(awayKey)"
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

        if let elapsed = awayElapsed {
            button.image = Palette.sfSymbol("figure.walk.departure", size: 12, weight: .medium,
                                            color: Palette.restAccent)
                ?? Palette.statusDotImage(color: Palette.restAccent, diameter: 7.5)
            button.attributedTitle = NSAttributedString(string: " 离开 " + fmtClock(Double(elapsed)), attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium),
                .foregroundColor: Palette.restAccent,
            ])
            button.toolTip = "EyeGuard · 已离座 \(fmtDuration(max(1, elapsed)))，计时已冻结\n回来点菜单里的「回到工位」即可抵扣疲劳"
            button.setAccessibilityValue("已离开工位 \(fmtDuration(max(1, elapsed)))")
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
        guard !asleep, awaySince == nil, !breakPending, !overlay.isShowing else { return }
        blinkElapsed = 0
        switch Settings.breakStyle {
        case .edge:
            presentEdge(kind)
        case .overlay:
            beginWarning(kind)
        case .gentle:
            presentGentle(kind)
        case .mixed:
            if kind == .rest { beginWarning(kind) } else { presentGentle(kind) }
        }
    }

    /// 边缘微光：不抢焦点、不挡鼠标，屏幕四周柔光呼吸 + 轻提示音
    private func presentEdge(_ kind: BreakKind) {
        breakPending = true
        sampleTimer?.invalidate()
        sampleTimer = nil

        edgeGlow.flash(kind: kind)
        NSSound(named: kind == .micro ? "Tink" : "Pop")?.play()

        let title = kind == .micro
            ? "眼睛该歇 20 秒"
            : "第 \(Settings.restIntervalMin) 分钟 · 起来动一动"
        let body = kind == .micro
            ? "抬头看绿植 / 天空 / 6 米外，顺手喝口水、调下坐姿"
            : "离开工位走一走，肩颈、腰背、髋部都要拉到 · \(fmtDuration(Settings.restBreakSec))"

        Notifier.shared.prompt(
            kind: kind, title: title, body: body, deferMinutes: Settings.deferMinutes,
            onStart: { [weak self] in
                guard let self else { return }
                self.breakPending = false
                self.presentOverlay(kind)
            },
            onDefer: { [weak self] in
                guard let self else { return }
                self.breakPending = false
                self.deferBreak(kind, minutes: Settings.deferMinutes)
            },
            onCancel: { [weak self] in
                guard let self else { return }
                self.breakPending = false
                self.deferBreak(kind)
            })
    }

    // MARK: 疲劳与恢复

    /// 把一段「真实离开」折算成疲劳回退：1 分钟离座 ≈ recoveryRate 分钟恢复
    private func applyRecovery(seconds: Double) {
        guard seconds > 0 else { return }
        if seconds >= 180 {
            // 超过 3 分钟就是一次真休息，直接清空疲劳
            resetRound()
            return
        }
        let credit = seconds * max(1.0, Settings.recoveryRate)
        microLeft = min(Double(Settings.microIntervalMin * 60), microLeft + credit)
        restLeft = min(Double(Settings.restIntervalMin * 60), restLeft + credit)
        continuous = max(0, continuous - credit)
    }

    /// 去厕所 / 走开：出门点一下，回来点一下
    @objc private func toggleAway() {
        let now = Date()
        if let since = awaySince {
            let away = now.timeIntervalSince(since)
            awaySince = nil
            stopAwayTicker()
            applyRecovery(seconds: away)
            stats.addAway(seconds: Int(away))
            lastSample = now
            scheduleSample()
            renderStatusBar(force: true)
            Notifier.shared.toast(
                title: "已回到工位 · 本次离座 \(fmtDuration(max(1, Int(away))))",
                body: away >= 180
                    ? "超过 3 分钟按完整休息处理：疲劳清零，计时重新开始"
                    : "按 \(String(format: "%.1f", Settings.recoveryRate))× 抵扣：疲劳回退约 \(fmtDuration(Int(away * max(1, Settings.recoveryRate))))，远眺 / 起身计时往后挪")
        } else {
            awaySince = now
            sampleTimer?.invalidate()
            sampleTimer = nil
            startAwayTicker()
            Notifier.shared.toast(title: "已记录离座 · 计时暂停",
                                  body: "去厕所 / 接水 / 走开都算；回来点「回到工位」，这段会自动抵扣疲劳", persistent: true)
        }
        refreshStates()
        renderStatusBar(force: true)
    }

    /// 离座期间才存在的轻量刷新（1 Hz，带 tolerance），让菜单栏秒数真的在走
    private func startAwayTicker() {
        stopAwayTicker()
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            self?.renderStatusBar()
            self?.refreshMenuText()
        }
        t.tolerance = 0.4
        RunLoop.main.add(t, forMode: .common)
        awayTicker = t
    }

    private func stopAwayTicker() {
        awayTicker?.invalidate()
        awayTicker = nil
    }

    /// 自然断点：写完一段代码顺手远眺一下，手动重置计时
    @objc private func markRested() {
        guard awaySince == nil else { return }
        blinkElapsed = 0
        microLeft = Double(Settings.microIntervalMin * 60)
        continuous = max(0, continuous - 120)
        restLeft = min(Double(Settings.restIntervalMin * 60), restLeft + 60)
        paused = false
        lastSample = Date()
        refreshStates()
        renderStatusBar(force: true)
        scheduleSample()
        Notifier.shared.toast(title: "已记一次自然断点休息",
                              body: "远眺计时重置，疲劳 -2 分钟（哪怕没到整点也算数）")
    }

    /// 弹出前的预告：右上角横幅倒计时，不抢屏幕
    private func beginWarning(_ kind: BreakKind) {
        let warn = max(0, Settings.warnSeconds)
        guard warn > 0 else { presentOverlay(kind); return }

        breakPending = true
        sampleTimer?.invalidate()
        sampleTimer = nil

        let title = kind == .micro ? "\(warn) 秒后远眺" : "\(warn) 秒后起身拉伸"
        let body = kind == .micro
            ? "看向 6 米以外 \(Settings.microBreakSec) 秒"
            : "已连续用眼 \(Settings.restIntervalMin) 分钟 · 建议 \(fmtDuration(Settings.restBreakSec))"

        Notifier.shared.warn(kind: kind, seconds: warn, title: title, body: body) { [weak self] in
            guard let self else { return }
            self.breakPending = false
            self.presentOverlay(kind)
        } onCancel: { [weak self] in
            guard let self else { return }
            self.breakPending = false
            self.deferBreak(kind)
        }
    }

    private func deferBreak(_ kind: BreakKind, minutes: Int? = nil) {
        if let minutes {
            if kind == .micro { microLeft = Double(minutes * 60) } else { restLeft = Double(minutes * 60) }
        } else if kind == .micro {
            microLeft = Double(Settings.microIntervalMin * 60)
        } else {
            restLeft = Double(Settings.restIntervalMin * 60)
        }
        lastSample = Date()
        renderStatusBar(force: true)
        scheduleSample()
    }

    private func presentOverlay(_ kind: BreakKind) {
        guard !asleep, awaySince == nil else {
            scheduleSample()
            return
        }
        let secs = kind == .micro ? Settings.microBreakSec : Settings.restBreakSec
        let subtitle = kind == .micro
            ? "不用起身：抬头看绿植 / 天空 / 6 米外，喝口水，顺手调一下坐姿"
            : "第 \(Settings.restIntervalMin) 分钟：起身离开工位走一走，肩颈、腰背、髋部都拉到（\(fmtDuration(secs))）"

        sampleTimer?.invalidate()
        sampleTimer = nil

        overlay.show(kind: kind, seconds: secs, prep: Settings.prepSeconds, subtitle: subtitle) { [weak self] result in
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
        let styles: [BreakStyle] = [.edge, .overlay, .gentle, .mixed]
        guard styles.indices.contains(sender.tag) else { return }
        Settings.breakStyle = styles[sender.tag]
        if Settings.breakStyle == .gentle || Settings.breakStyle == .mixed { Notifier.shared.bootstrap() }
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
        lastSample = Date()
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

    @objc private func setDefer(_ s: NSMenuItem) {
        Settings.deferMinutes = s.tag
        refreshStates()
    }

    @objc private func setRecovery(_ s: NSMenuItem) {
        Settings.recoveryRate = Double(s.tag) / 10
        refreshStates()
    }

    @objc private func setWarn(_ s: NSMenuItem) {
        Settings.warnSeconds = s.tag
        refreshStates()
    }

    @objc private func setPrep(_ s: NSMenuItem) {
        Settings.prepSeconds = s.tag
        refreshStates()
    }

    @objc private func setBudget(_ s: NSMenuItem) {
        Settings.dailyBudgetHours = s.tag
        refreshStates(); renderStatusBar(force: true)
        statsWindow.refreshIfOpen()
    }

    @objc private func quit() {
        stopAwayTicker()
        stats.save()
        NSApp.terminate(nil)
    }

    // MARK: 演示 / 自检（ENV 钩子）

    private func setupDemoHooks() {
        let env = ProcessInfo.processInfo.environment
        if let raw = env["EYEGUARD_DUMP_SCHEDULE"], let secs = Int(raw) {
            let slots = StepsStore.shared.schedule(totalSeconds: secs)
            print("今日重点：\(StepsStore.focusPart)　长休 \(secs) 秒分配（共 \(slots.count) 条）：")
            for slot in slots {
                print(String(format: "  %2d. %-14@ %3d 秒", slot.index + 1,
                             StepsStore.shared.step(slot.index).title as NSString, slot.seconds))
            }
            print("合计 \(slots.reduce(0) { $0 + $1.seconds }) 秒")
            exit(0)
        }
        if let flow = env["EYEGUARD_DEMO_FLOW"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self else { return }
                let kind: BreakKind = flow == "micro" ? .micro : .rest
                if flow == "style" { self.fireBreak(kind) } else { self.beginWarning(kind) }
            }
        }
        if let raw = env["EYEGUARD_DEMO_AWAY"], let secs = Int(raw) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.toggleAway() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2 + Double(secs)) { [weak self] in
                self?.toggleAway()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { exit(0) }
            }
        }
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
                self.overlay.show(kind: kind, seconds: secs, prep: 2,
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

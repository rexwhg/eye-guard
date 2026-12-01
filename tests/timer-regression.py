"""Exercise reminder timing and AppKit banners without changing user data."""
from pathlib import Path
import os
import subprocess
import tempfile

source = (Path(__file__).resolve().parents[1] / 'EyeGuard.swift').read_text()
source = source[:source.index('\nlet app = NSApplication.shared')]
timer = next(line.strip() for line in source.splitlines() if 'let timer = Timer(timeInterval: 12,' in line)
support_dir = '''fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("EyeGuard", isDirectory: true)'''
if source.count(support_dir) != 1:
    raise SystemExit('Could not isolate EyeGuard test data')
source = source.replace(support_dir, '''URL(fileURLWithPath:
        ProcessInfo.processInfo.environment["EYEGUARD_TEST_DATA"]!, isDirectory: true)''')
source += '''
extension HUDBanner {
    func regression() {
        hideActions()
        precondition(closeTimer != nil)
        hideActions(persistent: true)
        precondition(closeTimer == nil, "Away banner must have no auto-dismiss timer")
        hideActions()
        precondition(closeTimer != nil, "Return banner must auto-dismiss")
        close(animated: false)
        var cancelled = 0
        setCancelHandler { cancelled += 1 }
        TIMER
        timer.fire()
        precondition(cancelled == 1, "Timeout must release pending break")
        timer.fire()
        precondition(cancelled == 1, "Cancellation must run once")
        setCancelHandler { cancelled += 1 }
        _ = show(title: "replacement", body: "", onOpen: {})
        precondition(cancelled == 2, "Replacing a prompt must release pending break")
        closeTapped()
        precondition(cancelled == 2, "Replacement must not inherit stale cancellation")
        var opened = 0
        onOpen = { opened += 1 }
        setCancelHandler { cancelled += 1 }
        openNow()
        precondition(opened == 1 && cancelled == 2)
        closeTapped()
        precondition(cancelled == 2, "Start must clear cancellation")
        print("PASS: timeout, replacement, single callback, start cleanup")
    }
}
extension AppDelegate {
    func reminderRegression() {
        func advance(_ seconds: Double) {
            lastSample = Date().addingTimeInterval(-seconds)
            sample()
        }

        func banner(_ title: String) -> NSPanel? {
            NSApp.windows.compactMap { $0 as? NSPanel }.first { panel in
                panel.isVisible && panel.contentView?.subviews.contains {
                    ($0 as? NSTextField)?.stringValue == title
                } == true
            }
        }

        let sleep = NSWorkspace.screensDidSleepNotification
        let lock = NSWorkspace.sessionDidResignActiveNotification
        for _ in 0..<19 { advance(30) }
        precondition(banner("轻轻眨几下眼") == nil)
        toggleAway()
        advance(30)
        precondition(blinkElapsed < 600 && continuous < 600)
        markRested()
        fireBreak(.micro)
        precondition(banner("已记录离座 · 计时暂停") != nil)
        toggleAway()
        Notifier.shared.dismissHUD()

        systemSleeping(reason: lock)
        systemSleeping(reason: sleep)
        systemWoke(reason: sleep)
        advance(30)
        precondition(asleep && blinkElapsed < 600)
        systemWoke(reason: lock)
        precondition(!asleep && continuous > 560)

        advance(30)
        let blink = banner("轻轻眨几下眼")
        precondition(blink?.ignoresMouseEvents == true && !breakPending && blinkElapsed == 0)
        if let path = ProcessInfo.processInfo.environment["EYEGUARD_TEST_HUD_PNG"],
           let view = blink?.contentView, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try! bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
        }
        RunLoop.main.run(until: Date().addingTimeInterval(4.5))
        precondition(banner("轻轻眨几下眼") == nil && !breakPending)

        blinkElapsed = 580
        microLeft = 20
        advance(30)
        precondition(breakPending && banner("眼睛该歇 20 秒") != nil && blinkElapsed == 0)
        Notifier.shared.dismissHUD()
        breakPending = false
        blinkElapsed = 580
        restLeft = 20
        advance(30)
        precondition(breakPending && banner("第 80 分钟 · 起来动一动") != nil && blinkElapsed == 0)
        systemSleeping(reason: lock)
        sleepStartedAt = Date().addingTimeInterval(-181)
        systemWoke(reason: lock)
        precondition(continuous == 0 && microLeft == 2400 && restLeft == 4800)
        print("PASS: 10-minute blink HUD, away, lock/wake, and 40/80-minute reminder priority")
    }
}
let testApp = NSApplication.shared
UserDefaults.standard.setVolatileDomain(
    ["breakStyle": "edge", "microIntervalMin": 40, "restIntervalMin": 80, "microOn": true,
     "restOn": true, "idleResetSec": 180, "migratedMicroBreak50": true],
    forName: UserDefaults.argumentDomain)
let banner = HUDBanner()
banner.regression()
let delegate = AppDelegate()
delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
delegate.reminderRegression()
'''.replace('TIMER', timer)
with tempfile.TemporaryDirectory() as directory:
    path = Path(directory)
    (path / 'test.swift').write_text(source)
    subprocess.run(['swiftc', str(path / 'test.swift'), '-o', str(path / 'test'), '-framework', 'AppKit'], check=True)
    subprocess.run([str(path / 'test')], check=True,
                   env={**os.environ, 'EYEGUARD_TEST_DATA': str(path / 'data')})

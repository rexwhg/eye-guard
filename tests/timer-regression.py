"""Exercise HUD callback lifecycle without opening windows or changing user data."""
from pathlib import Path
import subprocess
import tempfile

source = (Path(__file__).resolve().parents[1] / 'EyeGuard.swift').read_text()
source = source[:source.index('\nlet app = NSApplication.shared')]
timer = next(line.strip() for line in source.splitlines() if 'let timer = Timer(timeInterval: 12,' in line)
source = source.replace('guard let screen = NSScreen.main else { return nil }',
                        'guard let screen: NSScreen = nil else { return nil }')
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
let banner = HUDBanner()
banner.regression()
'''.replace('TIMER', timer)
with tempfile.TemporaryDirectory() as directory:
    path = Path(directory)
    (path / 'test.swift').write_text(source)
    subprocess.run(['swiftc', str(path / 'test.swift'), '-o', str(path / 'test'), '-framework', 'AppKit'], check=True)
    subprocess.run([str(path / 'test')], check=True)

import AppKit

if CommandLine.arguments.contains("--snapshot") {
    renderSnapshot(CommandLine.arguments)
    exit(0)
}
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
if let i = CommandLine.arguments.firstIndex(of: "--selfie"), i + 1 < CommandLine.arguments.count {
    delegate.scheduleSelfies(CommandLine.arguments[i + 1])
}
app.run()

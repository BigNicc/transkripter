import AppKit

let argumente = Array(CommandLine.arguments.dropFirst())
if let erstes = argumente.first, erstes.hasPrefix("--") {
    Task {
        let code = await Diagnose.laufen(argumente)
        exit(code)
    }
    RunLoop.main.run()
} else {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}

// Launch settings (owner's decision 2026-12-02; partly reverses the removal of the app's launch settings on 2026-11-25):
// a group of Advanced settings whose choices the app adds to the game's command when Steam starts the app through its
// launch option (main.swift, becomeGame: Steam's command and game-launch both get them). Every choice is off by
// default; each is a plain launch option of the game's (checked in its libraries) or (the Metal HUD) a variable in
// the game's environment.
// The decisions and texts are pure functions in Help.swift ("Launch settings"), tested by `make -C src test`.
import Cocoa

/// The settings as saved now (UserDefaults), or the preview's sample (`--preview-launchsettings off|on|steamthreads`).
func currentLaunchSettings() -> LaunchSettings {
    if let sample = LaunchSettingsFeature.previewSettings { return sample }
    let d = UserDefaults.standard
    return launchSettings(bool: { d.bool(forKey: $0) }, threads: d.integer(forKey: launchThreadsKey))
}

final class LaunchSettingsFeature: WindowFeature {
    static var previewState: String? { previewMode ? launchFlags["--preview-launchsettings"] : nil }

    /// The preview's sample settings: on and steamthreads turn on the Metal HUD, the intro video skip and 8 threads.
    static var previewSettings: LaunchSettings? {
        guard let s = previewState else { return nil }
        return s == "off" ? LaunchSettings() : LaunchSettings(metalHUD: true, novid: true, threads: 8)
    }

    override class func register() {
        WindowRows.add(.advanced, group: "Launch settings", column: .full, order: 20) { context in
            let launcher = context.launcher
            let width = context.width
            let note = rowNote(launchSettingsNote, width: width)
            // the status line with the launch option's "?" at its end
            let status = StatusNoteRow(lines: 1, width: width - 30)
            let statusRow = FlippedView(frame: NSRect(x: 0, y: 0, width: width, height: 22))
            statusRow.addSubview(status)
            let help = NSButton(title: "", target: nil, action: nil)
            help.bezelStyle = .helpButton
            help.controlSize = .small
            help.sizeToFit()
            help.frame.origin = NSPoint(x: width - help.frame.width - 2, y: -1)
            help.toolTip = "How to set Steam's launch option"
            help.setAccessibilityLabel(help.toolTip!)
            help.onAction { _ in showLaunchOptionGuide(on: launcher.window) }
            statusRow.addSubview(help)

            var preview = previewSettings ?? currentLaunchSettings()
            func value(_ key: String) -> Bool {
                guard previewMode else { return UserDefaults.standard.bool(forKey: key) }
                switch key {
                case "launchNovid": return preview.novid
                case "launchMetalHUD": return preview.metalHUD
                default: return false
                }
            }
            func update() {
                let s = previewMode ? preview : currentLaunchSettings()
                let state = SteamLaunchOption.state()
                let shown = launcher.viaSteamOption && s.anyOn ? (text: "On. This start through Steam uses them.", ok: Optional(true))
                                                                : launchSettingsStatus(anyOn: s.anyOn, state: state)
                status.setStatus(shown.text, ok: shown.ok)
            }
            // a description line under a control, from the label's x
            func describe(_ text: String, x: CGFloat, lines: Int = 1) -> ControlRow<NSTextField> {
                let row = rowNote(text, lines: lines, width: width)
                row.control.frame.origin.x = x
                row.control.frame.size.width = width - x
                return row
            }
            var rows: [NSView] = [note, statusRow]
            for item in launchSwitches {
                let row = rowSwitch(item.title, tip: item.description, width: width)
                row.isOn = value(item.key)
                row.onChange = { control in
                    let on = control.state == .on
                    if previewMode {
                        if item.key == "launchNovid" { preview.novid = on }
                        if item.key == "launchMetalHUD" { preview.metalHUD = on }
                        launcher.detail.stringValue = "Preview: the setting is inert; nothing is saved."
                    } else {
                        UserDefaults.standard.set(on, forKey: item.key)
                        log("launch settings: \(item.title) \(on ? "on" : "off")")
                    }
                    // turned on in a window Steam did not start, with the launch option not known to be set: the steps
                    if launchOptionGuideOnSwitch(on: on, viaSteamOption: launcher.viaSteamOption, state: SteamLaunchOption.state()) { showLaunchOptionGuide(on: launcher.window) }
                    update()
                }
                rows.append(row)
                rows.append(describe(item.description, x: row.label.frame.minX))
            }
            // the threads popup last (owner, 2026-12-02; it was second until then)
            let choices = launchThreadsChoices(logicalCPUs: ProcessInfo.processInfo.activeProcessorCount)
            let saved = previewMode ? preview.threads : UserDefaults.standard.integer(forKey: launchThreadsKey)
            let popup = rowPopup(launchThreadsTitle, choices, selected: min(max(0, saved), choices.count - 1),
                                 tip: "Adds -threads <n> to the game's command; Unset adds nothing.", width: width)
            popup.control.frame.size.width = 170
            let popupNote = describe(launchThreadsDescription(steam: SteamLaunchOption.steamThreads()), x: 118, lines: 2)
            popup.control.onAction { control in
                let n = (control as? NSPopUpButton)?.indexOfSelectedItem ?? 0
                if previewMode { preview.threads = n; launcher.detail.stringValue = "Preview: the setting is inert; nothing is saved." }
                else { UserDefaults.standard.set(n, forKey: launchThreadsKey); log("launch settings: game threads \(n == 0 ? "unset" : String(n))") }
                if launchOptionGuideOnSwitch(on: n > 0, viaSteamOption: launcher.viaSteamOption, state: SteamLaunchOption.state()) { showLaunchOptionGuide(on: launcher.window) }
                update()
            }
            NotificationCenter.default.addObserver(forName: .launcherRefreshed, object: nil, queue: .main) { _ in
                popupNote.control.stringValue = launchThreadsDescription(steam: SteamLaunchOption.steamThreads())
            }
            rows.append(popup)
            rows.append(popupNote)
            update()
            NotificationCenter.default.addObserver(forName: .launcherRefreshed, object: nil, queue: .main) { _ in update() }
            return rows
        }
    }
}

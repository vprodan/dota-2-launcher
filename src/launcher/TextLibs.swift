// "Text libraries (experimental)" in the window's Advanced settings: starts the game with rebuilt copies of some of its
// text libraries (HarfBuzz 0.9.35, Fontconfig 2.11.1, FreeType 2.5.3, Pango and PangoFT2 1.36.8 with Valve's changes
// reproduced: the same versions and the same text, compiled with -O2; Valve ships them unoptimised; which ones a build
// carries, libraries.txt says). Measured on an M4 Pro with the first three: text hitch frames 8-11 ms shorter, a fight
// window's 1% low 42.2 -> 45.3 FPS, the same average (FINDINGS 2026-12-01, two entries). Off by default, and only in
// an app built with them (`make textlibs`: Contents/Helpers/textlibs/ with the libraries, Contents/Resources/textlibs/
// with libraries.txt, build.txt and known.txt, and Contents/Helpers/game-launch; without them no row and no trace of
// the option).
//
// Like KosmicKrisp (KosmicKrisp.swift) it loads the app's own libraries into the game and has not been tested online.
// The game loads them by name from the folder first in DYLD_LIBRARY_PATH, which only a launcher that starts the binary
// itself can set (Steam's hardened client and the game's bash script drop DYLD_*; FINDINGS 2026-11-28). So it takes
// effect only when Steam starts the app as the game's launch option (main.swift, gameLaunchCommand: the app becomes
// game-launch, src/launch/game-launch.c, which starts the game as dota.sh does). The app writes nothing into the Dota
// install, Steam's settings or its data folder for it. The rebuilt PangoFT2 itself (patches/textlibs/pango-0007, the font
// pre-warm) keeps one file in the data folder while it runs in the game: textlibs/fonts-seen.txt, the fonts the game's
// text used, loaded again early at the next start (always at the default data folder: the libraries do not know
// --data). It is safe to delete; `--textlibs` summarises it (textLibsFontsSeenSummary in Help.swift). "Remove the
// shader caches" leaves it: it is no shader cache and does nothing while the option is off.
//
// The libraries replace Valve's own builds of the same versions, so they are used only while the game's ten text
// files (textLibsGameFiles: the text libraries and the libraries around them) are byte for byte the ones they were
// checked against (known.txt, SHA-256). A Dota update that changes any of them turns the option off until the app is
// updated; the row and the log say which file. The decisions and texts are pure functions in Help.swift ("The text
// libraries"), tested by `make -C src test`.
import Cocoa
import CryptoKit

// MARK: - Locations

let textLibsHelpers = helper("textlibs")
let textLibsResources = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/textlibs")
let textLibsKnownFile = textLibsResources.appendingPathComponent("known.txt")
let textLibsBuildFile = textLibsResources.appendingPathComponent("build.txt")
let textLibsLibrariesFile = textLibsResources.appendingPathComponent("libraries.txt")
/// The font pre-warm's file, where the rebuilt PangoFT2 keeps it in the game (pangofc-prewarm.c: the home folder from the
/// user database, as NSHomeDirectory(), never the --data folder).
let textLibsFontsSeenFile = NSHomeDirectory() + "/Library/Application Support/Dota2Launcher/textlibs/fonts-seen.txt"

/// The libraries this copy of the app carries (libraries.txt); empty: none, or the list is not readable or valid.
let textLibsNames: [String] = (try? String(contentsOf: textLibsLibrariesFile, encoding: .utf8)).flatMap(textLibsLibrariesParse) ?? []

/// Whether this copy of the app carries the option (the libraries libraries.txt names, the list they were checked
/// against, the launcher).
let textLibsPresent = !textLibsNames.isEmpty &&
    (textLibsNames.map { textLibsHelpers.appendingPathComponent($0) } + [textLibsKnownFile, gameLauncher])
    .allSatisfy { fm.fileExists(atPath: $0.path) }

/// known.txt, read once per run of the app (it is in the bundle). nil: not readable.
let textLibsKnown: [String: String]? = (try? String(contentsOf: textLibsKnownFile, encoding: .utf8)).map(textLibsKnownParse)

// MARK: - The game's files against known.txt

/// The SHA-256 (hex) of each of the game's text files in `bin` (game/bin/osx64); a missing file is left out. nil: the
/// folder or one of its files cannot be read.
func textLibsGameDigests(_ bin: URL) -> [String: String]? {
    var isDirectory: ObjCBool = false
    guard fm.fileExists(atPath: bin.path, isDirectory: &isDirectory), isDirectory.boolValue else { return nil }
    var digests: [String: String] = [:]
    for name in textLibsGameFiles {
        let url = bin.appendingPathComponent(name)
        guard fm.fileExists(atPath: url.path) else { continue }
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        digests[name] = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    return digests
}

/// The match state, cached by the files' size, modification time and inode: the ten files (about 11 MB) are hashed
/// again only when one of them changed. The window asks with `current` (never hashes on the main thread); the start
/// asks with `match` (hashes at once when needed).
enum TextLibsCheck {
    private static let lock = NSLock()
    private static var cached: (signature: String, match: TextLibsMatch)?
    private static var checking = false

    static func signature(_ bin: URL) -> String {
        bin.path + "\n" + textLibsGameFiles.map { name -> String in
            guard let a = try? fm.attributesOfItem(atPath: bin.appendingPathComponent(name).path) else { return "\(name):-" }
            let size = (a[.size] as? NSNumber)?.intValue ?? -1
            let date = (a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            let inode = (a[.systemFileNumber] as? NSNumber)?.intValue ?? 0
            return "\(name):\(size):\(date):\(inode)"
        }.joined(separator: " ")
    }

    /// The state now, hashing the files when they changed since the last check (a few milliseconds).
    static func match(_ bin: URL) -> TextLibsMatch {
        let signature = signature(bin)
        lock.lock()
        if let c = cached, c.signature == signature { lock.unlock(); return c.match }
        lock.unlock()
        let match = textLibsMatch(known: textLibsKnown, game: textLibsGameDigests(bin))
        lock.lock(); cached = (signature, match); lock.unlock()
        return match
    }

    /// The cached state when the files have not changed since; else nil, and a check off the main thread that calls
    /// `done` on the main queue when it has finished.
    static func current(_ bin: URL, done: @escaping () -> Void) -> TextLibsMatch? {
        let signature = signature(bin)
        lock.lock(); defer { lock.unlock() }
        if let c = cached, c.signature == signature { return c.match }
        if !checking {
            checking = true
            DispatchQueue.global(qos: .utility).async {
                _ = match(bin)
                lock.lock(); checking = false; lock.unlock()
                DispatchQueue.main.async(execute: done)
            }
        }
        return nil
    }
}

func textLibsInputs(_ launcher: Launcher, checked: @escaping () -> Void) -> TextLibsInputs {
    let blank = TextLibsInputs(on: UserDefaults.standard.bool(forKey: textLibsKey), viaSteamOption: launcher.viaSteamOption,
                               gameFound: launcher.state.gameFound)
    var i = blank
    if let forced = TextLibsFeature.previewInputs(blank) { i = forced }
    else if i.gameFound { i.match = TextLibsCheck.current(gameBin, done: checked) }
    if i.on && !i.viaSteamOption { i.launchOption = SteamLaunchOption.state() }
    return i
}

// MARK: - The start (main.swift, gameLaunchCommand, in launch-option mode)

/// The folder that game-launch puts in DYLD_LIBRARY_PATH (before the game's own) when the text libraries take effect: the
/// bundle's Contents/Helpers/textlibs. nil: the game starts with its own (and the log says why when the option is on).
func textLibsFolder(_ command: [String], viaSteamOption: Bool) -> URL? {
    guard textLibsPresent, UserDefaults.standard.bool(forKey: textLibsKey) else { return nil }
    guard let (game, _) = steamGameCommand(command) else {
        log("textlibs: Steam's command does not start with dota.sh or the game binary (\(command.first ?? "-")); the game starts with its own text libraries")
        return nil
    }
    let bin = URL(fileURLWithPath: game).appendingPathComponent("bin/osx64")
    let inputs = TextLibsInputs(on: true, viaSteamOption: viaSteamOption, gameFound: true, match: TextLibsCheck.match(bin))
    let environment = ProcessInfo.processInfo.environment
    guard textLibsTakeEffect(inputs, helpers: true, environment: environment) else {
        if let why = textLibsNotUsedLog(inputs, environment: environment) { log(why) }
        return nil
    }
    log("textlibs: the game starts with the app's text libraries (experimental): folder \(textLibsHelpers.path); " +
        "Dota 2's \(textLibsGameFiles.count) text files are the ones known.txt lists")
    return textLibsHelpers
}

/// `Dota2Launcher --textlibs`: the setting, the game's files against known.txt, the bundled paths.
func textLibsReport() -> String {
    guard textLibsPresent else { return "this copy of the app has no text libraries (make textlibs)" }
    let match = textLibsMatchText(TextLibsCheck.match(gameBin))
    let build = fm.fileExists(atPath: textLibsBuildFile.path) ? textLibsBuildFile.path : "-"
    let seen = textLibsFontsSeenSummary(try? String(contentsOfFile: textLibsFontsSeenFile, encoding: .utf8))
    return ["textlibs: option \(UserDefaults.standard.bool(forKey: textLibsKey) ? "on" : "off"); Dota 2's text files \(match) (\(gameBin.path))",
            "textlibs: libraries \(textLibsHelpers.path) (\(textLibsNames.joined(separator: ", ")))",
            "textlibs: known.txt \(textLibsKnownFile.path); build.txt \(build)",
            "textlibs: launcher \(gameLauncher.path); takes effect only when Steam starts the app as the game's launch option",
            "textlibs: Steam's launch option \(launchOptionReportText(SteamLaunchOption.state(wait: true)))",
            "textlibs: font pre-warm \(textLibsFontsSeenFile): \(seen)"]
        .joined(separator: "\n")
}

// MARK: - Prepare fonts (the row's button; Launcher.startJob; FontsDerive.swift)

/// Where Prepare fonts decompiles the game's style and layout files while it runs (removed at its end).
let prepareFontsWork = dataDir.appendingPathComponent("textlibs-work")

/// What the last Prepare fonts wrote: the learned and the derived fontsets (for the window's text line).
enum PrepareFonts { static var counts = (learned: 0, derived: 0) }

/// Prepare fonts on the work's thread, with Dota closed: the game's style and layout files decompiled by the bundled
/// ValveResourceFormat CLI (read in place from game/dota/pak01_dir.vpk; written only into the app's data folder), the
/// font requests their labels can make at the window height video.txt names, and the pre-warm's file with the derived
/// part replaced (the learned part kept; FontsDerive.swift, mergedFontsSeen). `output` is the file to write (the
/// pre-warm's by default; another one for tests). nil: written.
func prepareFonts(output: String = textLibsFontsSeenFile, progress: @escaping (RebuildProgress) -> Void) -> String? {
    func interrupted() -> String? { Work.stopped ? "stopped" : isRunning("dota2") ? "Dota 2 is running" : nil }
    guard textLibsPresent else { return "this copy of the app has no text libraries" }
    guard fm.isExecutableFile(atPath: vrfTool.path) else { return "the ValveResourceFormat CLI is not built into this app" }
    let vpk = game.appendingPathComponent("dota/pak01_dir.vpk")
    guard fm.fileExists(atPath: vpk.path) else { return "Dota 2's files were not found (\(vpk.path))" }
    if let reason = interrupted() { return reason }
    progress(.preparing("Prepare fonts: reading the game's style and layout files..."))
    try? fm.removeItem(at: prepareFontsWork)
    defer { try? fm.removeItem(at: prepareFontsWork) }
    let out = prepareFontsWork.appendingPathComponent("vpk")
    let vrf = runVRF(out: prepareFontsWork, [], ["-i", vpk.path, "-e", "vcss_c,vxml_c", "-f", "panorama/styles/,panorama/layout/",
                                                 "-d", "-o", out.path, "-q", "--threads", "2"])
    if let reason = interrupted() { return reason }
    let root = out.appendingPathComponent("panorama")
    guard vrf.status == 0, fm.fileExists(atPath: root.appendingPathComponent("styles").path) else {
        return "the game's style files could not be read (ValveResourceFormat CLI exit \(vrf.status))"
    }
    func files(_ folder: String, _ ext: String) -> [String] {
        let base = root.appendingPathComponent(folder)
        return ((fm.enumerator(atPath: base.path)?.allObjects as? [String]) ?? []).filter { $0.hasSuffix(ext) }.sorted().map { folder + "/" + $0 }
    }
    var styles: [String: (rules: [StyleRule], defines: [String: String])] = [:]
    for rel in files("styles", ".css") {
        if let text = try? String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8) { styles[rel] = parseStyleFile(text) }
    }
    guard let base = styles["styles/dotastyles.css"], base.defines["defaultFont"] != nil else {
        return "the game's base style file (dotastyles) has no defaultFont: the style files changed"
    }
    let defaultFamily = resolvedFamily("defaultFont", base.defines)
    let video = videoSettingsFile().flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    let height = video.flatMap { videoSetting($0, "setting.defaultresheight") }.flatMap { Int($0) }.flatMap { $0 > 0 ? $0 : nil }
    if height == nil { log("textlibs: prepare fonts: video.txt names no height; the fonts are prepared for 1080 lines") }
    let layouts = files("layout", ".xml")
    var scores: [FontRequest: Double] = [:]
    for (n, rel) in layouts.enumerated() {
        if n % 100 == 0 {
            if let reason = interrupted() { return reason }
            progress(.preparing("Prepare fonts: the labels of \(n) of \(layouts.count) layout files..."))
        }
        guard let data = try? Data(contentsOf: root.appendingPathComponent(rel)), let file = parseLayoutFile(data) else { continue }
        scoreLabels(file, styles: styles, hud: isHUDFile(rel), defaultFamily: defaultFamily, height: height ?? 1080, into: &scores,
                    stop: { Work.stopped })
    }
    if let reason = interrupted() { return reason }
    let ranked = rankedRequests(scores)
    let existing = parseFontsSeen(try? String(contentsOfFile: output, encoding: .utf8))
    let manifest = (try? String(contentsOf: game.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("appmanifest_\(dotaAppID).acf"), encoding: .utf8)).flatMap(appManifestLanguage)
    let language = existing?.contextLanguage ?? panoramaLanguage(manifest)
    // a file without the game's header (no start with the option yet): the font files the game adds, each at least one
    let fontFiles = ((try? fm.contentsOfDirectory(atPath: game.appendingPathComponent("dota/panorama/fonts").path)) ?? [])
        .filter { ["otf", "ttf", "uifont", "vfont"].contains(($0 as NSString).pathExtension.lowercased()) }.count
    let merged = mergedFontsSeen(existing, derived: ranked, language: language, appFonts: fontFiles)
    if let reason = interrupted() { return reason }
    progress(.preparing("Prepare fonts: writing the fonts file..."))
    let target = URL(fileURLWithPath: output)
    let temporary = target.deletingLastPathComponent().appendingPathComponent(target.lastPathComponent + ".prepare")
    do {
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try merged.text.write(to: temporary, atomically: false, encoding: .utf8)
        if let reason = interrupted() { try? fm.removeItem(at: temporary); return reason }
        _ = try fm.replaceItemAt(target, withItemAt: temporary)
    } catch {
        try? fm.removeItem(at: temporary)
        return "the fonts file could not be written: \(error.localizedDescription)"
    }
    PrepareFonts.counts = (merged.learned, merged.derived)
    log("textlibs: prepare fonts: \(ranked.count) font requests derived from \(styles.count) style and \(layouts.count) layout files at " +
        "\(height ?? 1080) lines, language \(language); wrote \(merged.derived) next to \(merged.learned) learned into \(output)")
    return nil
}

// MARK: - The row

final class TextLibsFeature: WindowFeature {
    /// `--preview-textlibs <state>` in `--preview`: the row in that state (off, on, prepared, steam, changed, nogame),
    /// also in an app without the libraries; no file is hashed.
    static var previewState: String? { previewMode ? launchFlags["--preview-textlibs"] : nil }

    /// The pre-warm's file in `--preview-textlibs on`: a sample (the real file is read in the other states).
    static var previewFontsSeen: String? {
        switch previewState {
        case "on": return "fonts-seen 1\n" + String(repeating: "e\t1\tx\n", count: 197) +
            "prewarm\tat_ms=4200\tms=81.6\tentries=197\tof=197\tskipped=0\tcomplete=1\n"
        case "prepared": return "fonts-seen 1\n" + String(repeating: "e\t1\tx\n", count: 197) + String(repeating: "e\t1\tx\nd\n", count: 315)
        default: return nil
        }
    }

    static func previewInputs(_ real: TextLibsInputs) -> TextLibsInputs? {
        guard let s = previewState else { return nil }
        var i = TextLibsInputs(on: false, viaSteamOption: false, gameFound: true, match: .matches)
        switch s {
        case "on", "prepared": i.on = true
        case "steam": i.on = true; i.viaSteamOption = true
        case "changed": i.on = true; i.match = .differs("libharfbuzz.dylib")
        case "nogame": i.gameFound = false; i.match = nil
        default: break // off
        }
        return i
    }

    override class func register() {
        guard textLibsPresent || previewState != nil else { return } // an app without the libraries: no row
        WindowRows.add(.advanced, group: "Text libraries (experimental)", column: .full, order: 40) { context in
            let note = rowNote(textLibsNote(textLibsNames), lines: 3, width: context.width)
            let box = rowCheckbox("Use the optimised text libraries (experimental)",
                                  tip: "Off by default. Takes effect at the next start of the game through Steam's launch option.",
                                  width: context.width)
            let guide = { showHelp(launchOptionGuide(.textLibs, executable: appExecutablePath, state: SteamLaunchOption.state()), on: context.launcher.window) }
            rowAddHelpButton(to: box, tip: "How to set Steam's launch option") { _ in guide() }
            // the status (at most two lines) and, while the option is on, the font pre-warm's line right under it
            let status = rowNote("", lines: 3, width: context.width)
            // Prepare fonts: the font requests of the game's style files into the pre-warm's file (FontsDerive.swift)
            let (buttons, prepare) = rowFlushLeftButton("Prepare fonts", width: min(context.width, 220)) { _ in
                TextLibsFeature.prepareClicked(context.launcher)
            }
            prepare?.toolTip = "Prepares the fonts the game's UI can use, from its own files, so that the first match does not hitch " +
                "on text either. Runs with Dota 2 closed, in about half a minute; the next start of the game uses them."
            box.control.onAction { box in
                let on = box.state == .on
                if previewMode { context.launcher.detail.stringValue = "Preview: the setting is inert; nothing is saved." }
                else { UserDefaults.standard.set(on, forKey: textLibsKey); log("textlibs: turned \(on ? "on" : "off") in the window") }
                // turned on in a window Steam did not start: it cannot take effect from here; how to set the launch option
                if on && !context.launcher.viaSteamOption { guide() }
                update()
            }
            func update() {
                var inputs = textLibsInputs(context.launcher, checked: { update() })
                if previewMode && previewState == nil { inputs.on = box.control.state == .on }
                box.control.state = inputs.on ? .on : .off
                var text = textLibsStatus(inputs)
                if inputs.on {
                    text += "\n" + textLibsFontsSeenLine(TextLibsFeature.previewFontsSeen ??
                                                         (try? String(contentsOfFile: textLibsFontsSeenFile, encoding: .utf8)))
                }
                status.control.stringValue = text
                status.control.toolTip = text
                prepare?.isEnabled = (textLibsPresent || previewMode) && inputs.gameFound && context.launcher.stopping == nil
            }
            update()
            NotificationCenter.default.addObserver(forName: .launcherRefreshed, object: nil, queue: .main) { _ in update() }
            return [note, box, buttons, status]
        }
    }

    static func prepareClicked(_ launcher: Launcher) {
        guard launcher.stopping == nil else { return }
        if let help = prepareFontsHelp(gameFound: launcher.state.gameFound, gameRunning: launcher.gameRunning || isRunning("dota2"),
                                       busy: launcher.busy) {
            showHelp(help, on: launcher.window); return
        }
        if previewMode { launcher.detail.stringValue = "Preview: \"Prepare fonts\" is inert; nothing is started."; return }
        log("textlibs: prepare fonts asked for in the window")
        launcher.startJob(RowJob(title: "Preparing fonts from the game files...", run: { progress in prepareFonts(progress: progress) },
                                 notice: { failure, seconds in
                                     prepareFontsNotice(failure: failure, seconds: seconds, learned: PrepareFonts.counts.learned,
                                                        derived: PrepareFonts.counts.derived) }))
    }

    /// `--preview-help tlprepare|tlprepbusy` in `--preview`: the sheets of Prepare fonts.
    static func previewSheet(_ which: String, launcher: Launcher) {
        let help = which == "tlprepbusy" ? prepareFontsHelp(gameFound: true, gameRunning: true, busy: true)
            : prepareFontsHelp(gameFound: false, gameRunning: false, busy: false)
        if let h = help { showHelp(h, on: launcher.window) }
    }
}

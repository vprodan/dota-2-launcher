// "KosmicKrisp (experimental)" in the window's Advanced settings: runs the game on Mesa's KosmicKrisp Vulkan driver
// (Vulkan on Metal 4) instead of Valve's MoltenVK. Off by default, and only in an app built with `make kosmickrisp`
// (the driver, the Khronos loader and the shim in Contents/Helpers/kosmickrisp/, game-launch in Contents/Helpers/;
// without them no row and no trace of the option). docs/MAINTAINING.md, "KosmicKrisp (experimental)"; measured: FINDINGS 2026-11-30 (about 3%
// lower average FPS than MoltenVK with the app's caches, the same 1% low, worst frames about 1 ms longer).
//
// It is the owner-accepted exception to "no code of ours in the game" (MAINTAINING, "What counts as safe"): the shim
// (src/kosmickrisp/shim.c) is loaded into the game as its libMoltenVK.dylib. It is loaded only when the game binary is
// started with the shim's folder first in DYLD_LIBRARY_PATH, which only a launcher that starts the binary itself can
// set (Steam's hardened client and the game's bash script drop DYLD_*; FINDINGS 2026-11-28). So it takes effect only
// when Steam starts the app as the game's launch option (main.swift, launchGame and gameLaunchCommand: the app becomes
// game-launch, src/launch/game-launch.c, which starts the game as dota.sh does). Nothing is written into the Dota install or Steam's settings.
//
// The cache: Mesa's shader cache, built with Dota closed (never by playing; FINDINGS 2026-11-29) by replaying the app's
// installed pipeline list (the first tier, or the full set when installed) from a same-length copy of the replay helper
// through the shim and the driver, so the game's first start on KosmicKrisp finds its shaders. It is keyed by the
// driver build, the macOS build and the installed list (Help.swift, kosmicKrispKeyFields); any change makes it due
// again, and the game then starts on MoltenVK until it is built again. The game build is not in the key: after a Dota
// update the game starts on MoltenVK until the app's update check has run (the stamp's build is then the game's), and
// the cache is due only when that check changed the installed list (FINDINGS 2026-11-30, "through Steam"). Only the row's button builds it.
// Everything is in caches/kosmickrisp/ (stamp.txt, mesa-<driver>/, work/ while it builds, run/ with the shim's copy
// and its configuration, shim.log), so "Remove the shader caches" removes it with the rest of caches/.
// The decisions and texts are pure functions in Help.swift ("KosmicKrisp"), tested by `make -C src test`.
import Cocoa

// MARK: - Locations

let kosmicKrispHelpers = helper("kosmickrisp")
let kosmicKrispShim = kosmicKrispHelpers.appendingPathComponent("libMoltenVK.dylib")
let kosmicKrispLoader = kosmicKrispHelpers.appendingPathComponent("libvulkan.1.dylib")
let kosmicKrispDriver = kosmicKrispHelpers.appendingPathComponent("libvulkan_kosmickrisp.dylib")
let kosmicKrispDir = dataDir.appendingPathComponent("caches/kosmickrisp")
let kosmicKrispStampFile = kosmicKrispDir.appendingPathComponent("stamp.txt")
let kosmicKrispWork = kosmicKrispDir.appendingPathComponent("work")
let kosmicKrispRunDir = kosmicKrispDir.appendingPathComponent("run")
let kosmicKrispLog = kosmicKrispDir.appendingPathComponent("shim.log")
func kosmicKrispMesaDir(_ driver: String) -> URL { kosmicKrispDir.appendingPathComponent("mesa-\(driver)") }

/// Whether this copy of the app carries the option (all four helpers).
let kosmicKrispPresent = [kosmicKrispShim, gameLauncher, kosmicKrispLoader, kosmicKrispDriver].allSatisfy { fm.fileExists(atPath: $0.path) }

/// The driver's identity (its SHA-256, first 8 bytes) and the macOS build: once per run of the app (the driver is in the
/// bundle; a macOS update restarts the app).
private let kosmicKrispDriverDigest = kosmicKrispPresent ? sha16(kosmicKrispDriver) : "-"
private let kosmicKrispMacOS: String = macOSBuild()

// MARK: - The cache's state

/// The key the cache must have now, or nil when the app's MoltenVK caches are not installed (no list to build from).
func kosmicKrispKeyNow() -> [String: String]? {
    guard let list = storedStamp()?.set("list"), list != "-" else { return nil }
    return ["driver": kosmicKrispDriverDigest, "macos": kosmicKrispMacOS, "list": list]
}

func kosmicKrispStored() -> [String: String]? {
    (try? String(contentsOf: kosmicKrispStampFile, encoding: .utf8)).map(kosmicKrispStampParse)
}

/// Built and serving this game, out of date (why), or not built.
func kosmicKrispCacheState() -> KosmicKrispCache {
    let stored = kosmicKrispStored()
    guard let stored = stored else { return .notBuilt }
    guard let now = kosmicKrispKeyNow() else { return .stale("the shader caches are not built") }
    if let why = kosmicKrispDue(stored: stored, now: now) { return .stale(why) }
    guard fm.fileExists(atPath: kosmicKrispMesaDir(kosmicKrispDriverDigest).path), stored["device"] != nil else {
        return .stale("its files are incomplete")
    }
    return .built(bytes: Int(stored["bytes"] ?? "") ?? folderBytes(kosmicKrispMesaDir(kosmicKrispDriverDigest)))
}

func kosmicKrispInputs(_ launcher: Launcher) -> KosmicKrispInputs {
    let state = launcher.state
    var i = KosmicKrispInputs(on: UserDefaults.standard.bool(forKey: kosmicKrispKey), viaSteamOption: launcher.viaSteamOption,
                              gameFound: state.gameFound,
                              mainReady: storedStamp() != nil && state.rebuildReason == nil && state.updateDue == nil && !state.levelPlan.isPutBack,
                              cache: kosmicKrispCacheState(),
                              pipelines: Int(PipelineSetHeader.pipelines(installedSetFile) ?? "") ?? 0)
    if let forced = KosmicKrispFeature.previewInputs(i) { i = forced }
    if i.on && !i.viaSteamOption { i.launchOption = SteamLaunchOption.state() }
    return i
}

/// The pipelines count in the installed list's header ("# ... pipelines=349996 ..."), without reading its hashes.
enum PipelineSetHeader {
    static func pipelines(_ url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let head = String(decoding: (try? handle.read(upToCount: 4096)) ?? Data(), as: UTF8.self)
        for line in head.split(whereSeparator: \.isNewline).prefix(2) {
            if let word = line.split(separator: " ").first(where: { $0.hasPrefix("pipelines=") }) { return String(word.dropFirst("pipelines=".count)) }
        }
        return nil
    }
}

// MARK: - The run folder: the shim's copy and its configuration

/// MoltenVK's device ID as the game's own MoltenVK reports it on this Mac (cachetool, through Valve's library): the shim
/// reports it so the game keeps the user's video settings (FINDINGS 2026-11-29). It holds the macOS version, so it is
/// read again for every build (the macOS build is in the cache's key).
func moltenVKDeviceID() -> String? {
    let r = run(helper("cachetool").path, ["check", "/dev/null"], environment: ["DYLD_LIBRARY_PATH": gameBin.path])
    for line in r.output.split(whereSeparator: \.isNewline) where line.hasPrefix("device:") {
        guard let field = line.split(separator: " ").first(where: { $0.hasPrefix("device=0x") }) else { continue }
        let hex = field.dropFirst("device=0x".count)
        if !hex.isEmpty, UInt32(hex, radix: 16) != nil { return String(repeating: "0", count: max(0, 8 - hex.count)) + hex }
    }
    log("kosmickrisp: MoltenVK's device ID not read (cachetool exit \(r.status))")
    return nil
}

/// Writes caches/kosmickrisp/run/: a copy of the shim (the game loads it by its name from the folder first in
/// DYLD_LIBRARY_PATH), its configuration (loader, the driver's manifest, the Mesa cache folder of this driver build,
/// the device ID, the log, Valve's MoltenVK as the fallback) and the manifest. Returns the folder, or nil.
func prepareKosmicKrispRun(device: String) -> URL? {
    let run = kosmicKrispRunDir
    let manifest = run.appendingPathComponent("kosmickrisp_icd.json")
    let mesa = kosmicKrispMesaDir(kosmicKrispDriverDigest)
    do {
        try fm.createDirectory(at: run, withIntermediateDirectories: true)
        try fm.createDirectory(at: mesa, withIntermediateDirectories: true)
        let shim = run.appendingPathComponent("libMoltenVK.dylib"), staged = run.appendingPathComponent("libMoltenVK.dylib.new")
        try? fm.removeItem(at: staged)
        try fm.copyItem(at: kosmicKrispShim, to: staged)
        _ = try fm.replaceItemAt(shim, withItemAt: staged)
        try kosmicKrispManifest(driver: kosmicKrispDriver.path).write(to: manifest, atomically: true, encoding: .utf8)
        try kosmicKrispShimConfig(loader: kosmicKrispLoader.path, icd: manifest.path, cache: mesa.path, device: device,
                                  log: kosmicKrispLog.path, fallback: moltenVK.path)
            .write(to: run.appendingPathComponent("kosmickrisp.conf"), atomically: true, encoding: .utf8)
    } catch {
        log("kosmickrisp: the run folder could not be written: \(error.localizedDescription)")
        return nil
    }
    // the shim's log is for the last few starts only
    if fileSize(kosmicKrispLog) > 1_000_000 { try? fm.removeItem(at: kosmicKrispLog) }
    return run
}

// MARK: - The start (main.swift, gameLaunchCommand, in launch-option mode)

/// The shim's run folder that game-launch puts first in DYLD_LIBRARY_PATH when KosmicKrisp takes effect (written here).
/// nil: the game starts on MoltenVK (and the log says why when the option is on).
func kosmicKrispRunFolder(_ command: [String], viaSteamOption: Bool) -> URL? {
    guard kosmicKrispPresent, UserDefaults.standard.bool(forKey: kosmicKrispKey) else { return nil }
    let cache = kosmicKrispCacheState()
    // the app's own caches were checked for this game build (after a Dota update: once the update check has run)
    let checked = storedStamp()?.hint("build") == gameBuild()
    let inputs = KosmicKrispInputs(on: true, viaSteamOption: viaSteamOption, gameFound: true, mainReady: checked, cache: cache)
    guard kosmicKrispTakesEffect(inputs, helpers: true) else {
        if !checked { log("kosmickrisp: on, but Dota 2 was updated and the app has not checked its caches yet; the game starts on MoltenVK") }
        else if case .stale(let why) = cache { log("kosmickrisp: on, but its cache is out of date (\(why)); the game starts on MoltenVK") }
        else if case .notBuilt = cache { log("kosmickrisp: on, but its cache is not built; the game starts on MoltenVK") }
        return nil
    }
    // dota.sh's debugger hooks are not reproduced by game-launch: such a run is Steam's own command
    if let hook = gameDebuggerHook(ProcessInfo.processInfo.environment) {
        log("kosmickrisp: \(hook) is set; the game starts on MoltenVK")
        return nil
    }
    guard steamGameCommand(command) != nil else {
        log("kosmickrisp: Steam's command does not start with dota.sh or the game binary (\(command.first ?? "-")); the game starts on MoltenVK")
        return nil
    }
    guard let device = kosmicKrispStored()?["device"], let run = prepareKosmicKrispRun(device: device) else { return nil }
    log("kosmickrisp: the game starts on KosmicKrisp (experimental): device ID \(device), driver \(kosmicKrispDriverDigest), run folder \(run.path)")
    return run
}

// MARK: - Building the cache (the row's button; Launcher.startJob)

/// The build on the work's thread, under the rebuild lock, with Dota closed: the device ID, the derived database at the
/// installed shader quality (kept in work/ until the end, so a stopped build goes on from it), the replay of the
/// installed list through the shim into Mesa's cache, the stamp. A stopped replay keeps what Mesa wrote: the next one
/// finds those shaders in the cache. nil: built.
func buildKosmicKrispCache(progress: @escaping (RebuildProgress) -> Void) -> String? {
    func interrupted() -> String? { Work.stopped ? "stopped" : isRunning("dota2") ? "Dota 2 is running" : nil }
    guard kosmicKrispPresent else { return "this copy of the app has no KosmicKrisp driver" }
    if let refused = launchFlags.partialFolders { return refused }
    let (lock, lockFailure) = acquireRebuildLock()
    guard let held = lock else { return lockFailure ?? "the rebuild lock is not available" }
    defer { held.release() }
    if let reason = interrupted() { return reason }
    guard let stamp = storedStamp(), let key = kosmicKrispKeyNow(), let installed = PipelineSet.read(installedSetFile),
          installed.digest == stamp.set("list") else { return "the app's shader caches are not installed; press Rebuild shaders first" }
    if let why = invokerUnavailable() { return "cannot derive the pipelines: \(why)" }
    let quality = Int(stamp.set("quality") ?? "") ?? shaderQuality()
    let (keep, need) = kosmicKrispBytes(pipelines: installed.count)
    if let free = freeBytes(at: dataDir), free < need - folderBytes(kosmicKrispMesaDir(kosmicKrispDriverDigest)) {
        return "not enough free disk space (\(byteText(free)) free, about \(byteText(need)) needed)"
    }
    progress(.preparing("KosmicKrisp: reading MoltenVK's device ID..."))
    guard let device = moltenVKDeviceID() else { return "MoltenVK's device ID could not be read" }
    // the Mesa caches of other driver builds serve nothing any more (Mesa keys its cache by the driver build)
    for name in (try? fm.contentsOfDirectory(atPath: kosmicKrispDir.path)) ?? [] where name.hasPrefix("mesa-") && name != "mesa-\(kosmicKrispDriverDigest)" {
        log("kosmickrisp: removing the cache of another driver build (\(name))")
        try? fm.removeItem(at: kosmicKrispDir.appendingPathComponent(name))
    }
    try? fm.removeItem(at: kosmicKrispStampFile) // from here on the cache reads as not built until this build ends
    // the derived database at the installed level, kept for a build that goes on
    let work = kosmicKrispWork
    let made = work.appendingPathComponent("derived.txt")
    let database = work.appendingPathComponent("invoker.foz")
    let derivedFor = "\(stamp.set("export") ?? "-") \(quality)"
    if (try? String(contentsOf: made, encoding: .utf8)) != derivedFor || !fm.fileExists(atPath: database.path) {
        try? fm.removeItem(at: work)
        do { try fm.createDirectory(at: work, withIntermediateDirectories: true) } catch { return error.localizedDescription }
        let set = buildInvokerSet(work: work, level: quality) { progress(.preparing("KosmicKrisp: \($0.replacingOccurrences(of: "Preparing shaders: ", with: ""))")) }
        guard set.database != nil else { return interrupted() ?? set.note }
        try? fm.removeItem(at: work.appendingPathComponent("spv"))
        try? derivedFor.write(to: made, atomically: true, encoding: .utf8)
    } else { log("kosmickrisp: going on with the database derived before") }
    if let reason = interrupted() { return reason }
    // the installed list's graphics pipelines (mask 0x40: compute pipelines are all replayed, as for the first tier)
    let whitelist = work.appendingPathComponent("list.foz")
    guard writeWhitelist(installed.graphics, list: work.appendingPathComponent("list.txt"), out: whitelist) else {
        return interrupted() ?? "writing the pipeline list failed"
    }
    guard let replayer = gameLengthExecutable(copying: rebuildBinary, tag: "k") else {
        return "no copy of the replay helper at the game's path length could be made"
    }
    guard let runDir = prepareKosmicKrispRun(device: device) else { return "the run folder could not be written" }
    let mesa = kosmicKrispMesaDir(kosmicKrispDriverDigest)
    let total = installed.count
    progress(.replaying(compiled: 0, total: total, note: "KosmicKrisp"))
    // progress from the growth of Mesa's cache file (the replay prints no count with this driver)
    let polling = DispatchSemaphore(value: 0)
    DispatchQueue.global(qos: .utility).async {
        while polling.wait(timeout: .now() + 2) == .timedOut {
            let done = min(folderBytes(mesa) / kosmicKrispBytesPerPipeline, total - 1)
            progress(.replaying(compiled: done, total: total, note: "KosmicKrisp"))
        }
    }
    let started = Date()
    let logBefore = fileSize(kosmicKrispLog)
    let result = run(replayer.path, [database.path, "--on-disk-replay-whitelist", whitelist.path, "--on-disk-replay-whitelist-mask", "40",
                                     "--num-threads", "8"],
                     environment: ["DYLD_LIBRARY_PATH": "\(runDir.path):\(gameBin.path)", "MESA_KK_COMPILE_THREADS": "8"], work: true)
    polling.signal()
    let bytes = folderBytes(mesa)
    let replayed = result.output.split(whereSeparator: \.isNewline).first { $0.contains("Replayed ") && $0.contains(" objects") }.map(String.init) ?? "-"
    log("kosmickrisp: replay exit \(result.status) in \(Int(Date().timeIntervalSince(started))) s; \(replayed); Mesa cache \(bytes) bytes")
    if let reason = interrupted() { return reason }
    guard result.status == 0, replayed != "-" else { return "the replay failed (exit \(result.status))" }
    // the replay ran on KosmicKrisp only if the shim said so in its log for this process
    // (only what this replay appended to the log counts, not an earlier run's lines)
    let shimLog = String(decoding: ((try? Data(contentsOf: kosmicKrispLog)) ?? Data()).dropFirst(Int(logBefore)), as: UTF8.self)
    guard shimLog.contains("kkshim: KosmicKrisp through"), bytes >= keep / 4 else {
        return "the replay did not fill KosmicKrisp's cache (\(byteText(bytes))); see shim.log"
    }
    var fields = key
    fields["device"] = device
    fields["bytes"] = String(bytes)
    do { try (kosmicKrispStampText(fields) + "\n").write(to: kosmicKrispStampFile, atomically: true, encoding: .utf8) }
    catch { return "the stamp could not be written: \(error.localizedDescription)" }
    try? fm.removeItem(at: work)
    log("kosmickrisp: cache built (\(kosmicKrispStampText(fields)))")
    return nil
}

// MARK: - The row

final class KosmicKrispFeature: WindowFeature {
    /// `--preview-kk <state>` in `--preview`: the row in that state (notbuilt, stale, built, on, steam, nocaches), also
    /// in an app without the helpers.
    static var previewState: String? { previewMode ? launchFlags["--preview-kk"] : nil }

    static func previewInputs(_ real: KosmicKrispInputs) -> KosmicKrispInputs? {
        guard let s = previewState else { return nil }
        var i = KosmicKrispInputs(on: false, viaSteamOption: false, gameFound: true, mainReady: true, cache: .notBuilt,
                                  pipelines: real.pipelines > 0 ? real.pipelines : 349_971)
        switch s {
        case "stale": i.cache = .stale("Dota 2 was updated"); i.on = true
        case "built": i.cache = .built(bytes: 6_656_506_132)
        case "on": i.cache = .built(bytes: 6_656_506_132); i.on = true
        case "steam": i.cache = .built(bytes: 6_656_506_132); i.on = true; i.viaSteamOption = true
        case "nocaches": i.mainReady = false
        default: break
        }
        return i
    }

    override class func register() {
        guard kosmicKrispPresent || previewState != nil else { return } // an app without the driver: no row
        WindowRows.add(.advanced, group: "KosmicKrisp (experimental)", column: .full, order: 30) { context in
            let note = rowNote(kosmicKrispNote(), lines: 3, width: context.width)
            let box = rowCheckbox("Use KosmicKrisp (experimental)", tip: "Off by default. Takes effect at the next start of the game through Steam's launch option, once its cache is built.",
                                  width: context.width)
            let status = rowNote("", lines: 2, width: context.width)
            var buildButton: NSButton?
            rowAddHelpButton(to: box, tip: "How to set Steam's launch option") { _ in
                showHelp(launchOptionGuide(.kosmicKrisp, executable: appExecutablePath, state: SteamLaunchOption.state()), on: context.launcher.window)
            }
            let (buttons, flushLeft) = rowFlushLeftButton("Build the KosmicKrisp cache", width: min(context.width, 220)) { _ in buildClicked(context.launcher) }
            buildButton = flushLeft
            box.control.onAction { box in
                let on = box.state == .on
                if previewMode { context.launcher.detail.stringValue = "Preview: the setting is inert; nothing is saved." }
                else { UserDefaults.standard.set(on, forKey: kosmicKrispKey); log("kosmickrisp: turned \(on ? "on" : "off") in the window") }
                // turned on in a window Steam did not start: it cannot take effect from here; how to set the launch option
                if on && !context.launcher.viaSteamOption {
                    showHelp(launchOptionGuide(.kosmicKrisp, executable: appExecutablePath, state: SteamLaunchOption.state()), on: context.launcher.window)
                }
                update()
            }
            func update() {
                let launcher = context.launcher
                var inputs = kosmicKrispInputs(launcher)
                if previewMode && previewState == nil { inputs.on = box.control.state == .on }
                box.control.state = inputs.on ? .on : .off
                let (text, build) = kosmicKrispStatus(inputs)
                status.control.stringValue = text
                status.control.toolTip = text
                buildButton?.isEnabled = build && launcher.stopping == nil
            }
            update()
            NotificationCenter.default.addObserver(forName: .launcherRefreshed, object: nil, queue: .main) { _ in update() }
            return [note, box, buttons, status]
        }
    }

    static func buildClicked(_ launcher: Launcher) {
        guard launcher.stopping == nil else { return }
        let inputs = kosmicKrispInputs(launcher)
        let need = kosmicKrispBytes(pipelines: inputs.pipelines).need - (previewMode ? 0 : folderBytes(kosmicKrispMesaDir(kosmicKrispDriverDigest)))
        if let help = kosmicKrispBuildHelp(busy: launcher.busy, gameRunning: launcher.gameRunning || isRunning("dota2"),
                                           mainReady: inputs.mainReady, free: freeBytes(at: dataDir), need: need) {
            showHelp(help, on: launcher.window); return
        }
        var stale: String? = nil
        if case .stale(let why) = inputs.cache { stale = why }
        showConfirm(kosmicKrispBuildConfirmation(pipelines: inputs.pipelines, stale: stale), on: launcher.window) {
            if previewMode { launcher.detail.stringValue = "Preview: \"Build\" is inert; nothing is started."; return }
            log("kosmickrisp: cache build asked for in the window")
            launcher.startJob(RowJob(title: "Building the KosmicKrisp cache...", run: buildKosmicKrispCache,
                                     notice: { failure, seconds in
                                         kosmicKrispNotice(failure: failure, seconds: seconds,
                                                           bytes: folderBytes(kosmicKrispMesaDir(kosmicKrispDriverDigest))) }))
        }
    }

    /// `--preview-help kkguide|kkbuild|kkbusy|kkdisk|kkcaches` in `--preview`: the row's sheets with sample values.
    static func previewSheet(_ which: String, launcher: Launcher) {
        switch which {
        case "kkguide": showHelp(launchOptionGuide(.kosmicKrisp, executable: appExecutablePath, state: SteamLaunchOption.state()), on: launcher.window)
        case "kkbusy": if let h = kosmicKrispBuildHelp(busy: false, gameRunning: true, mainReady: true, free: nil, need: 0) { showHelp(h, on: launcher.window) }
        case "kkcaches": if let h = kosmicKrispBuildHelp(busy: false, gameRunning: false, mainReady: false, free: nil, need: 0) { showHelp(h, on: launcher.window) }
        case "kkdisk":
            if let h = kosmicKrispBuildHelp(busy: false, gameRunning: false, mainReady: true, free: 4_200_000_000,
                                            need: kosmicKrispBytes(pipelines: 349_971).need) { showHelp(h, on: launcher.window) }
        default:
            showConfirm(kosmicKrispBuildConfirmation(pipelines: 349_971, stale: which == "kkstale" ? "Dota 2 was updated" : nil), on: launcher.window) {
                launcher.detail.stringValue = "Preview: \"Build\" is inert; nothing is started."
            }
        }
    }
}

// "Remove the shader caches" in the window's Advanced settings, and `--clean` without a window: the way back to a stock
// game that until 2026-11-27 was only possible by hand. It removes what the app built: the cache file it installed in the
// game (the game's own file from before goes back when the app kept it), Apple's Metal cache for Dota and the app's
// caches/ folder (stamp, installed lists, kept shader quality levels, a stopped rebuild, failures...). It keeps
// launcher.log, the export (invoker/: the game files read, re-derivable inputs rather than caches, and the next
// rebuild's first minutes) and the same-length helper copies (samelength-*: replaced at every use).
// The decisions (what to remove given which files exist, in which order; when it is refused; the texts) are pure
// functions in Help.swift, tested by `make -C src test`; this file reads the files and does the removal.
// Refused while Dota runs or shader work runs (in this window: busy; in another copy: the rebuild lock, which the
// removal holds). Crash-safe by its order (Help.swift, cleanPlan): the stamp goes first, so a half-finished removal reads
// as "no caches", never as valid.
import Cocoa

final class CleanCacheFeature: WindowFeature {
    override class func register() {
        // under "Build the full set" in the same "Shaders" group: no title of its own (a second "Shaders" title would repeat)
        WindowRows.add(.advanced, group: "", column: .full, order: 20) { context in
            let note = rowNote(cleanCacheNote(), lines: 3, width: context.width)
            let (buttons, button) = rowFlushLeftButton("Remove the shader caches", width: min(context.width, 220)) { _ in
                removeClicked(context.launcher)
            }
            let status = rowNote("", width: context.width)
            func update() {
                let launcher = context.launcher
                let (text, available) = cleanCacheStatus(gameFound: launcher.state.gameFound, plan: cleanPlan(readCleanInputs()))
                status.control.stringValue = text
                // also enabled while Dota or other work runs: the click then says what to do first (Help.swift)
                button?.isEnabled = available && launcher.stopping == nil
            }
            update()
            NotificationCenter.default.addObserver(forName: .launcherRefreshed, object: nil, queue: .main) { _ in update() }
            return [note, buttons, status]
        }
    }

    static func removeClicked(_ launcher: Launcher) {
        guard launcher.stopping == nil else { return } // Skip, Quit or a removal is ending
        if let help = cleanCacheHelp(busy: launcher.busy, gameRunning: launcher.gameRunning || isRunning("dota2")) {
            showHelp(help, on: launcher.window); return
        }
        let plan = cleanPlan(readCleanInputs())
        guard !plan.isEmpty else { launcher.refresh(); return }
        showConfirm(confirmation(plan), on: launcher.window) {
            if previewMode { launcher.detail.stringValue = "Preview: \"Remove\" is inert; nothing is removed."; return }
            startRemoval(launcher)
        }
    }

    /// The confirmation for `plan` at video.txt's shader quality, with the rebuild's length and the automatic setting.
    static func confirmation(_ plan: [CleanStep], bytes: Int? = nil) -> ConfirmText {
        let quality = shaderQuality()
        return cleanCacheConfirmation(plan: plan, bytes: bytes ?? cleanBytes(plan), quality: quality,
                                      estimate: rebuildEstimate(quality: quality, mode: currentRebuildMode()),
                                      autoRebuild: UserDefaults.standard.bool(forKey: autoBuildKey))
    }

    /// `--preview-help clean` (the confirmation; a sample when nothing is in place, as on a Mac without
    /// caches) and `cleanbusy` (the refusal while Dota runs) in `--preview`.
    static func previewSheet(_ which: String, launcher: Launcher) {
        if which == "cleanbusy" {
            if let help = cleanCacheHelp(busy: false, gameRunning: true) { showHelp(help, on: launcher.window) }
            return
        }
        var plan = cleanPlan(readCleanInputs()), bytes: Int? = nil
        if plan.isEmpty {
            plan = cleanPlan(CleanInputs(stamp: true, liveBlob: true, originalBlob: true, metalCache: true,
                                         cacheEntries: ["blob.sha", "installed.blob", "installed-set.txt", "quality1", "resume"]))
            bytes = 2_800_000_000
        }
        showConfirm(confirmation(plan, bytes: bytes), on: launcher.window) {
            launcher.detail.stringValue = "Preview: \"Remove\" is inert; nothing is removed."
        }
    }

    /// The removal off the main thread. Meanwhile the window says so and its buttons are off (`stopping`, as while Skip
    /// waits for a file step; Quit then waits for the removal, a file step); afterwards the state is read again, so the
    /// window shows "no caches / rebuild due" without a restart, the Dock bar and badge are cleared.
    static func startRemoval(_ launcher: Launcher) {
        // the sheet was up a while: checked again
        if let help = cleanCacheHelp(busy: launcher.busy, gameRunning: launcher.gameRunning || isRunning("dota2")) {
            showHelp(help, on: launcher.window); return
        }
        guard launcher.stopping == nil else { return }
        launcher.endProgress()
        DockProgress.badge(nil)
        launcher.stopping = "Removing the shader caches..."
        launcher.bar.isIndeterminate = true
        launcher.bar.startAnimation(nil)
        launcher.refresh()
        DispatchQueue.global(qos: .userInitiated).async {
            let result = cleanShaderCaches()
            let after = readState()
            DispatchQueue.main.async {
                launcher.stopping = nil
                launcher.bar.stopAnimation(nil)
                launcher.bar.isIndeterminate = false
                launcher.bar.doubleValue = 0
                launcher.state = after
                if let refused = result.refused {
                    launcher.refresh()
                    showHelp(refused, on: launcher.window)
                    return
                }
                launcher.notice = cleanCacheNotice(removed: result.done.count, failure: result.failure, stampGone: result.stampGone)
                launcher.refresh()
            }
        }
    }
}

// MARK: - Reading and removing (also `--clean`, main.swift)

let cachesDir = dataDir.appendingPathComponent("caches")
let liveBlobStaging = liveCacheDir.appendingPathComponent("shaders.cache.blob.new") // placeBlob's copy before its rename

/// What is there now (existence and names only: cheap enough for every refresh of the window).
func readCleanInputs() -> CleanInputs {
    CleanInputs(stamp: fm.fileExists(atPath: stampFile.path), liveBlob: fm.fileExists(atPath: liveBlob.path),
                liveBlobStaging: fm.fileExists(atPath: liveBlobStaging.path),
                originalBlob: fm.fileExists(atPath: originalCacheDir.appendingPathComponent("shaders.cache.blob").path),
                metalCache: fm.fileExists(atPath: metalCache.path),
                cacheEntries: (try? fm.contentsOfDirectory(atPath: cachesDir.path)) ?? [])
}

/// Bytes a plan frees, at most (logical sizes: APFS clones, as between caches/previous and a kept level, count in full).
func cleanBytes(_ plan: [CleanStep]) -> Int {
    func size(_ url: URL) -> Int {
        var dir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &dir) else { return 0 }
        return dir.boolValue ? folderBytes(url) : fileSize(url)
    }
    return plan.reduce(0) { total, step in
        switch step {
        case .removeStamp: return total + size(stampFile)
        case .putBackOriginalBlob: return total + max(0, size(liveBlob) - size(originalCacheDir.appendingPathComponent("shaders.cache.blob")))
        case .removeLiveBlob: return total + size(liveBlob)
        case .removeBlobStaging: return total + size(liveBlobStaging)
        case .removeMetalCache: return total + size(metalCache)
        case .removeEntry(let name): return total + size(cachesDir.appendingPathComponent(name))
        }
    }
}

struct CleanResult {
    var refused: HelpText?      // not started: Dota runs or another copy holds the rebuild lock
    var done: [CleanStep] = []
    var failure: String?        // the step that failed and why; the steps before it are done
    var stampGone = false       // no stamp afterwards: the app reads its caches as missing
}

/// Removes the shader caches under the rebuild lock, with Dota closed (checked under the lock), as one file step
/// (Work.fileStep: Quit and Skip wait for it). The plan is read again under the lock; the steps run in its order and
/// stop at the first failure (the evidence that the game's cache file is the app's stays for the next try). `report`
/// gets each finished step.
func cleanShaderCaches(report: (CleanStep) -> Void = { _ in }) -> CleanResult {
    if let refused = launchFlags.partialFolders { return CleanResult(failure: refused) }
    let (lock, lockFailure) = acquireRebuildLock()
    guard let held = lock else {
        let failure = lockFailure ?? "the rebuild lock is not available"
        if failure.hasPrefix("another copy") { return CleanResult(refused: cleanCacheHelp(busy: false, gameRunning: false, otherCopy: failure)) }
        return CleanResult(failure: failure)
    }
    defer { held.release() }
    if isRunning("dota2") { return CleanResult(refused: cleanCacheHelp(busy: false, gameRunning: true)) }
    return Work.fileStep {
        let plan = cleanPlan(readCleanInputs())
        let bytes = cleanBytes(plan)
        var result = CleanResult()
        for step in plan {
            if let failure = performCleanStep(step) {
                result.stampGone = !fm.fileExists(atPath: stampFile.path)
                result.failure = "\(cleanStepText(step)): \(failure)"
                log("clean: stopped after \(result.done.count) of \(plan.count) steps; \(result.failure!)")
                return result
            }
            result.done.append(step)
            report(step)
        }
        result.stampGone = true
        log("clean: removed the shader caches (\(plan.count) steps, up to \(bytes) bytes): " + plan.map(cleanStepText).joined(separator: "; "))
        return result
    }
}

/// One step; nil when done (a file already gone counts as removed).
private func performCleanStep(_ step: CleanStep) -> String? {
    func remove(_ url: URL) -> String? {
        guard fm.fileExists(atPath: url.path) || (try? fm.destinationOfSymbolicLink(atPath: url.path)) != nil else { return nil }
        do { try fm.removeItem(at: url) } catch { return error.localizedDescription }
        return nil
    }
    switch step {
    case .removeStamp: return remove(stampFile)
    case .putBackOriginalBlob:
        do { try fm.createDirectory(at: liveCacheDir, withIntermediateDirectories: true) } catch { return error.localizedDescription }
        return placeBlob(originalCacheDir.appendingPathComponent("shaders.cache.blob")) // atomic: a copy, then rename(2)
    case .removeLiveBlob: return remove(liveBlob)
    case .removeBlobStaging: return remove(liveBlobStaging)
    case .removeMetalCache: return remove(metalCache)
    case .removeEntry(let name): return remove(cachesDir.appendingPathComponent(name))
    }
}

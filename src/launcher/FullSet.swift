// "Build the full set" in the window's Advanced settings. Since 2026-11-26 a rebuild installs the first tier and stops
// there (docs/shader-cache.md, "The first tier"; FINDINGS 2026-11-26: in the game the first tier alone was as good as the
// full set at first sight at both shader quality levels). This row is the explicit choice of the rest: it marks the
// installed first tier's rest as wanted (caches/tier-state.txt, "rest=wanted") and starts the work, which then builds
// the rest from the installed tier (rebuildInTwoSteps). Nothing else asks for the full set.
import Cocoa

final class FullSetFeature: WindowFeature {
    override class func register() {
        // one row of two buttons since 2026-12-02: Build the full set and Remove the shader caches (CleanCache.swift), each
        // with its status line under it; the removal's words are in its confirmation
        WindowRows.add(.advanced, group: "Shaders", column: .full, order: 10) { context in
            let note = rowNote(fullSetNote(), lines: 3, width: context.width)
            let buttons = rowButtons([("Build the full set", { _ in buildFullSet(context.launcher) }),
                                      ("Remove the shader caches", { _ in CleanCacheFeature.removeClicked(context.launcher) })], width: context.width)
            let pair = buttons.subviews.compactMap { $0 as? NSButton }
            let (statuses, fullStatus, cleanStatus) = rowTwoNotes(lines: 2, width: context.width)
            func update() {
                let launcher = context.launcher
                let (text, available) = fullSetStatus(launcher)
                fullStatus.stringValue = text
                fullStatus.toolTip = text
                // also enabled while Dota or other work runs: the click then says what to do first (Help.swift)
                pair.first?.isEnabled = available && launcher.stopping == nil // off while Skip or Quit waits for a file step
                let (clean, removable) = CleanCacheFeature.status(launcher)
                cleanStatus.stringValue = clean
                cleanStatus.toolTip = clean
                pair.last?.isEnabled = removable && launcher.stopping == nil
            }
            update()
            // follows the window's state (Launcher.refresh posts it); the observer lives as long as the window
            NotificationCenter.default.addObserver(forName: .launcherRefreshed, object: nil, queue: .main) { _ in update() }
            return [note, buttons, statuses]
        }
    }

    /// The row's status line and whether the rest can be asked for now: only a finished first-tier install has a rest
    /// to build (not while it is already wanted, not with the full set or a one-step install, not without caches).
    static func fullSetStatus(_ launcher: Launcher) -> (String, Bool) {
        let state = launcher.state
        // never an empty line: the row keeps its height, so an empty status would leave a gap under the button
        guard state.gameFound else { return ("Available once Dota 2 is found.", false) }
        guard state.unavailable == nil else { return ("Not available in this copy of the app.", false) }
        guard let tier = readTierState(), tierOnlyInstalled(tier, stampList: storedStamp()?.set("list")) else {
            return (storedStamp() == nil ? "Available once the shaders are built." : "The full set is installed.", false)
        }
        if state.restDue { return ("The full set was asked for; the rest (\(max(0, tier.full - tier.tier)) pipelines) is still to build.", false) }
        return ("Installed: the first part (\(tier.tier) of \(tier.full) pipelines).", true)
    }

    static func buildFullSet(_ launcher: Launcher) {
        guard launcher.stopping == nil else { return } // Skip or Quit: the stopped work is ending
        // Dota running (checked again now) or other work running: the sheet says what to do first; otherwise it starts
        let help = fullSetHelp(busy: launcher.busy, gameRunning: launcher.gameRunning || isRunning("dota2"), quality: shaderQuality())
        if let help = help { showHelp(help, on: launcher.window); return }
        if previewMode { launcher.detail.stringValue = "Preview: \"Build the full set\" is inert; nothing is started."; return }
        guard var tier = readTierState(), tierOnlyInstalled(tier, stampList: storedStamp()?.set("list")) else { launcher.refresh(); return }
        tier.restWanted = true
        writeTierState(tier)
        log("full set: asked for in the window (the rest of \(max(0, tier.full - tier.tier)) pipelines)")
        launcher.tryAgain = true // the due work runs even with building automatically off, and once despite a remembered failure
        launcher.startWork()
    }
}

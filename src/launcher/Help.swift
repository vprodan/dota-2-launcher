// The window's instructions, shown in the app instead of a pointer to the README. Each one comes with its condition
// as a pure function: the instruction is returned (and shown as a sheet on the window, Sections.swift `showHelp`) only
// when that condition is true; when it returns nil the button does its work directly. The steps are taken from the
// README ("Install") and docs/MAINTAINING.md ("Troubleshooting"); change them there first. Foundation only, so
// `make -C src test` compiles this file with src/tests/main.swift.
import Foundation

/// One instruction: a title, an optional first line, short steps and optionally one link button (a web page; the
/// README only where the full text would be too long for a sheet).
struct HelpText: Equatable {
    let title: String
    var intro: String? = nil
    let steps: [String]
    var linkTitle: String? = nil
    var linkURL: String? = nil

    /// The sheet's text: the first line, then the steps, numbered when there are several.
    var body: String {
        let list = steps.count == 1 ? steps : steps.enumerated().map { "\($0.offset + 1). \($0.element)" }
        return ([intro].compactMap { $0 } + list).joined(separator: "\n")
    }
}

/// "Rebuild shaders" in a copy of the app that lacks one of its pieces (`unavailable`, from invokerUnavailable: a build
/// made without `make vrf` or `make vcsexport`, or a bundle with a helper missing). nil when the rebuild can run: the
/// button then rebuilds.
func rebuildHelp(unavailable: String?, releasesPage: String) -> HelpText? {
    guard let reason = unavailable else { return nil }
    return HelpText(title: "This copy of the app cannot build the shader caches",
                    intro: "Missing: \(reason). Get a complete copy:",
                    steps: ["Download the zip from the Releases page, unpack it and move Dota 2 Launcher.app to Applications.",
                            "Open it. The first time, allow it under System Settings > Privacy & Security > Open Anyway.",
                            "Or build it from a git clone: make install (needs Xcode, cmake, ninja and the .NET 9 SDK)."],
                    linkTitle: "Open the Releases page", linkURL: releasesPage)
}

/// "Build the full set" while Dota runs or other work of the app is running: the rest is built with Dota closed and
/// nothing else running. nil when neither holds: the button starts the work.
func fullSetHelp(busy: Bool, gameRunning: Bool, quality: Int) -> HelpText? {
    guard busy || gameRunning else { return nil }
    var steps: [String] = []
    if gameRunning { steps.append("Quit Dota 2.") }
    if busy { steps.append("Wait until the work shown in the window has finished.") }
    steps.append("Press Build the full set again (\(tierEstimate(quality: quality).rest), with Dota closed).")
    return HelpText(title: gameRunning ? "Quit Dota 2 first" : "Other work is running", steps: steps)
}

// MARK: - Stopping work that would start over (Quit, Skip and play)

/// A confirmation sheet: a title, the text, the button that goes ahead (destructive) and the one that keeps working
/// (the default: Return).
struct ConfirmText: Equatable {
    let title: String
    let body: String
    let confirm: String
    var cancel = "Keep working"
}

enum StopAction { case quit, skip }

/// A running step must have run this long before stopping it asks first: below that, what starts over is seconds (the
/// step had just begun, or the work is between steps). docs/MAINTAINING.md, "Adding a row to the window".
let startOverThreshold: TimeInterval = 15

/// What runs when Quit or Skip and play is pressed: the step and how long it has run in this run.
struct RunningStep: Equatable {
    var step: RebuildStep
    var seconds: TimeInterval
}

/// The warning before Quit or Skip and play stop the work, or nil when nothing noticeable is lost: no work with known
/// steps running, an export (it re-reads only what changed next time), spread passes (finished passes are kept),
/// installs and put-backs (seconds, and a file step is never cut: Work.fileStep), or a step that has run less than
/// `startOverThreshold` in this run (it had just begun). What starts over is a derivation of the pipeline list (the
/// rebuild's, the update check's list and a delta's) and a replay (the rebuild's, the rest's and a delta's): "Quit while
/// compiling?" / "This step starts over next time." / "Keep working" (the default) and "Quit anyway"; the same with Skip.
func startOverConfirmation(_ running: RunningStep?, action: StopAction) -> ConfirmText? {
    guard let r = running, r.seconds >= startOverThreshold else { return nil }
    let what: String
    switch r.step {
    case .derive, .checkDerive: what = "making the pipeline list"
    case .replay, .restReplay, .deltaReplay: what = "compiling"
    default: return nil
    }
    let verb = action == .quit ? "Quit" : "Skip"
    return ConfirmText(title: "\(verb) while \(what)?", body: "This step starts over next time.", confirm: "\(verb) anyway")
}

/// How long Quit waits for a running file step (Work.endFileSteps) before the app ends: long for a Quit of the user's (a
/// put-back on a slow external disk copies up to two cache files of about 1 GB), as briefly as for a signal at logout,
/// restart and shutdown, which must not be held up.
func quitWait(bySystem: Bool) -> TimeInterval { bySystem ? 20 : 600 }

// MARK: - A stopped rebuild that goes on (the window's lines)

/// The window's plain words for steps that are kept: the game files (the export), the pipeline list (a derivation),
/// the compiled first part or shaders (the replay), its passes, the installed first part (which covers its replay and
/// passes), the compiled rest and the rest's passes, a delta's compiled new pipelines and passes.
func keptWords(_ kept: [RebuildStep], plan: RebuildPlanKind) -> [String] {
    let tierInstalled = kept.contains(.install) && (plan == .firstTier || plan == .tierThenRest)
    return kept.compactMap { step -> String? in
        switch step {
        case .export: return "the game files"
        case .derive: return "the pipeline list"
        case .replay: return tierInstalled ? nil : plan == .oneStep ? "the compiled shaders" : "the compiled first part"
        case .spreads: return tierInstalled ? nil : plan == .oneStep ? "the passes" : "the first part's passes"
        case .install: return tierInstalled ? "the installed first part" : nil
        case .restReplay: return "the compiled rest"
        case .restSpreads: return "the rest's passes"
        case .deltaReplay: return "the compiled new pipelines"
        case .deltaSpreads: return "the passes"
        case .restInstall, .checkDerive, .putBack: return nil
        }
    }
}

/// "a", "a and b", "a, b and c".
func wordList(_ words: [String]) -> String {
    guard words.count > 1 else { return words.first ?? "" }
    return words.dropLast().joined(separator: ", ") + " and " + words.last!
}

/// What is kept when `step` of a plan of `kind` goes on after the steps `kept`, and whether the step itself starts over:
/// "the game files and the pipeline list are kept; compiling starts over". A rest names only the rest's own steps (the
/// line is short): "the pipeline list is kept; compiling starts over", or "compiling starts over" alone. nil: nothing
/// to say.
func keptClause(kind: RebuildPlanKind, step: RebuildStep, kept: [RebuildStep]) -> String? {
    let over = step == .replay || step == .restReplay || step == .deltaReplay ? "compiling starts over" : nil
    let words = step.isRest ? keptWords(kept.filter { [.derive, .restReplay, .restSpreads].contains($0) }, plan: kind)
        : keptWords([.export] + kept.filter { $0 != .export }, plan: kind)
    guard let firstWord = words.first else { return over }
    let plural = words.count > 1 || firstWord.hasSuffix("s")
    return "\(wordList(words)) \(plural ? "are" : "is") kept" + (over.map { "; \($0)" } ?? "")
}

/// The window's note when a stopped rebuild goes on (once, as its first step after the kept ones begins), or nil when
/// nothing was kept: "Going on after pass 57 of 189." or "Going on: the game files and the pipeline list are kept;
/// compiling starts over." A rest on top of an installed first tier names only the rest's own steps, so the note fits
/// on the window's line: "Going on with the rest: the pipeline list is kept; compiling starts over."
func resumeNotice(_ start: RebuildStepStart) -> String? {
    guard !start.kept.isEmpty || start.passesKept > 0 else { return nil }
    let rest = start.step.isRest
    if start.step.isPasses && start.passesKept > 0 && start.passes > 0 {
        return "Going on\(rest ? " with the rest" : "") after pass \(start.passesKept) of \(start.passes)."
    }
    let clause = keptClause(kind: start.plan.kind, step: start.step, kept: start.kept)
    if rest { return clause.map { "Going on with the rest: \($0)." } ?? "Going on with the rest." }
    return clause.map { "Going on: \($0)." }
}

/// The window's idle line for a stopped rebuild whose kept steps will count (ResumePoint, Incremental.swift): where it
/// stands in percent (the kept part, as the bar will show it when the work goes on; of the rest alone when the rest is
/// what is left) and what it goes on from. Short enough for the small line (520 points at 11 points; about 445 for the
/// longest): "Stopped at 53%; going on after pass 57." (the passes' total is not known before the run), "Stopped at 15%:
/// the game files and the pipeline list are kept; compiling starts over.", "Stopped at 4% of the rest: the pipeline list
/// is kept; compiling starts over."
func stoppedText(_ point: ResumePoint) -> String {
    let at = "Stopped at \(percentText(point.fraction))" + (point.step.isRest ? " of the rest" : "")
    if point.step.isPasses && point.passesKept > 0 { return "\(at); going on after pass \(point.passesKept)." }
    guard let clause = keptClause(kind: point.plan.kind, step: point.step, kept: point.kept) else { return "\(at); it goes on from there." }
    return "\(at): \(clause)."
}

// MARK: - Removing the shader caches (Advanced settings, CleanCache.swift)

/// What exists before the shader caches are removed, read by CleanCache.swift (`readCleanInputs`); nothing here touches
/// a file.
struct CleanInputs: Equatable {
    var stamp = false           // caches/stamp.txt: the app reads its caches as valid only with it
    var liveBlob = false        // the game's shadercache/vulkan/shaders.cache.blob
    var liveBlobStaging = false // shaders.cache.blob.new, left by an install cut half-way (placeBlob)
    var originalBlob = false    // caches/original/shaders.cache.blob: the game's own file from before the app's first rebuild
    var metalCache = false      // Apple's Metal cache folder for Dota (Core.swift, metalCache)
    var cacheEntries: [String] = [] // the names in caches/ (stamp.txt and rebuild.lock included; both are handled apart)
}

/// One step of the removal, in the order `cleanPlan` gives.
enum CleanStep: Equatable {
    case removeStamp            // first: from here on the app reads its caches as missing ("no shader caches built yet")
    case putBackOriginalBlob    // the game's own cache file from before the app's first rebuild, atomically (placeBlob)
    case removeLiveBlob         // no original kept: the game had no cache file before, so none is left
    case removeBlobStaging
    case removeMetalCache
    case removeEntry(String)    // caches/<name>, last (blob.sha among them: the evidence that the game's file is the app's)
}

/// The lock file stays: another copy may wait on it, and removing a held lock file would let a second copy lock a new one.
let cleanKeptEntries: Set<String> = ["rebuild.lock"]

/// Whether the app ever installed into this game: a stamp, the hash of an installed file, the kept pairs. Without any of
/// them the game's cache file and Apple's Metal cache are the game's own (a stock Mac) and are left alone.
func cleanInstalledByApp(_ i: CleanInputs) -> Bool {
    i.stamp || i.originalBlob || i.cacheEntries.contains("blob.sha") || i.cacheEntries.contains("previous") || i.cacheEntries.contains("original")
}

/// What "Remove the shader caches" removes, in an order that is safe against a crash half-way: the stamp first (the app
/// then reads its caches as missing, never as valid; the rest of a half-finished removal is what a second one removes),
/// then the game's cache file (the game's own from before put back, else the app's removed), Apple's Metal cache for
/// Dota, and the app's caches/ folder last, so blob.sha (which marks the game's file as the app's) goes only after that
/// file was dealt with. The index file next to the cache file (shaders.cache) is the game's own: the install never
/// writes it and the game rewrites it itself and it holds only the pipeline-layout table (FINDINGS 2026-11-20 "Small facts found on the
/// way", 2026-11-25 "Cache invalidation"), so it stays. The export
/// (invoker/), the same-length helper copies (samelength-*) and launcher.log are not in caches/ and stay too.
func cleanPlan(_ i: CleanInputs) -> [CleanStep] {
    var steps: [CleanStep] = []
    if i.stamp { steps.append(.removeStamp) }
    let ours = cleanInstalledByApp(i)
    if i.originalBlob { steps.append(.putBackOriginalBlob) } else if ours && i.liveBlob { steps.append(.removeLiveBlob) }
    if i.liveBlobStaging { steps.append(.removeBlobStaging) }
    if ours && i.metalCache { steps.append(.removeMetalCache) }
    steps += i.cacheEntries.filter { $0 != "stamp.txt" && !cleanKeptEntries.contains($0) }.sorted().map { .removeEntry($0) }
    return steps
}

/// The words of a step, for `--clean` and launcher.log.
func cleanStepText(_ step: CleanStep) -> String {
    switch step {
    case .removeStamp: return "the stamp (the app now reads its caches as missing)"
    case .putBackOriginalBlob: return "the game's own shader cache file from before the app's first rebuild, put back"
    case .removeLiveBlob: return "the shader cache file the app installed in the game"
    case .removeBlobStaging: return "a half-written copy of the shader cache file in the game"
    case .removeMetalCache: return "Apple's Metal cache for Dota"
    case .removeEntry(let name): return "caches/\(name)"
    }
}

/// The row's words (under the button's group title "Shaders").
func cleanCacheNote() -> String {
    "Removes the shader caches the app built: its cache file in Dota 2 (the game's own file from before goes back), " +
        "Apple's Metal cache for Dota and the copies the app keeps. Dota is then back to stock until the next rebuild."
}

/// The row's status line and whether the button is enabled (it stays enabled while Dota or other work runs: the click
/// then says what to do first, cleanCacheHelp).
func cleanCacheStatus(gameFound: Bool, plan: [CleanStep]) -> (String, Bool) {
    guard gameFound else { return ("Available once Dota 2 is found.", false) }
    if plan.isEmpty { return ("Nothing to remove: no shader caches of the app's are in place.", false) }
    if plan.contains(.removeStamp) { return ("In place: the shader caches the app built.", true) }
    return ("Left from an earlier removal or rebuild: some of the app's cache files.", true)
}

/// "Remove the shader caches" while Dota runs, other work of the app runs (a rebuild, a put-back, the update check), or
/// another copy of the app holds the rebuild lock: what to do first. nil: the confirmation comes next.
func cleanCacheHelp(busy: Bool, gameRunning: Bool, otherCopy: String? = nil) -> HelpText? {
    guard busy || gameRunning || otherCopy != nil else { return nil }
    var steps: [String] = []
    if gameRunning { steps.append("Quit Dota 2.") }
    if busy { steps.append("Wait until the work shown in the window has finished, or press Skip and play and quit Dota 2 afterwards.") }
    if let other = otherCopy, !busy { steps.append("Wait until the other copy has finished (\(other)).") }
    steps.append("Press Remove the shader caches again.")
    let title = gameRunning ? "Quit Dota 2 first" : busy ? "Other work is running" : "Another copy of the app is working"
    return HelpText(title: title, intro: "The shader caches are removed only while Dota 2 is closed and no shader work runs.", steps: steps)
}

/// "1.2 GB", "340 MB" (decimal units, as Finder shows them).
func byteText(_ bytes: Int) -> String {
    bytes >= 1_000_000_000 ? String(format: "%.1f GB", Double(bytes) / 1e9) : "\(max(bytes, 0) / 1_000_000) MB"
}

/// The confirmation before the removal: what goes, that Dota is back to stock until the next rebuild, and how long that
/// rebuild takes at the shader quality video.txt names (`estimate`: rebuildEstimate). "Keep the caches" is the default.
func cleanCacheConfirmation(plan: [CleanStep], bytes: Int, quality: Int, estimate: String, autoRebuild: Bool) -> ConfirmText {
    var what: [String] = []
    if plan.contains(.putBackOriginalBlob) { what.append("the shader cache file the app installed in Dota 2 (the game's own file from before goes back)") }
    else if plan.contains(.removeLiveBlob) { what.append("the shader cache file the app installed in Dota 2") }
    if plan.contains(.removeMetalCache) { what.append("Apple's Metal cache for Dota") }
    if plan.contains(where: { if case .removeEntry = $0 { return true }; return false }) || plan.contains(.removeStamp) {
        what.append("the copies the app keeps (other shader quality levels, a stopped rebuild)")
    }
    if plan.contains(.removeEntry("kosmickrisp")) { what.append("the experimental KosmicKrisp cache") }
    let size = bytes >= 1_000_000 ? " Up to \(byteText(bytes)) are freed." : "" // below 1 MB: not worth a number
    let next = autoRebuild ? "It starts by itself the next time the app opens (building automatically is on), or press Rebuild shaders."
        : "Press Rebuild shaders when you want it (building automatically is off)."
    let body = "This removes \(wordList(what)).\(size) The game files the app read are kept.\n\n" +
        "Dota is then back to stock: its first start takes minutes and fights hitch the first time effects appear, until the " +
        "shaders are rebuilt. A rebuild at shader quality \(quality) takes \(estimate) on an M4 Pro, with Dota closed. \(next)"
    return ConfirmText(title: "Remove the shader caches?", body: body, confirm: "Remove", cancel: "Keep the caches")
}

/// The window's text line after the removal (`failure`: why a step failed; the steps before it are done; `stampGone`:
/// the first step was done, so the app reads its caches as missing).
func cleanCacheNotice(removed: Int, failure: String?, stampGone: Bool) -> String {
    if let failure = failure {
        return "Removing the shader caches stopped: \(failure). " +
            (stampGone ? "The app reads its caches as missing; press Remove the shader caches again to finish." : "Nothing was removed.")
    }
    return removed == 0 ? "Nothing to remove: no shader caches of the app's are in place."
        : "Shader caches removed. Dota is back to stock until the next rebuild."
}

// MARK: - The window's buttons, the Dock menu and the automatic start (main.swift)

/// What decides the window's buttons and the Dock menu's items (main.swift reads it from the window's state; the rows'
/// availability comes from their own status functions, fullSetStatus and cleanCacheStatus).
struct WindowActionInputs: Equatable {
    var gameFound = false, viaSteamOption = false, gameRunning = false, busy = false
    var stopping = false        // Skip or Quit waits for a file step, or the shader caches are being removed
    var launched = false        // the game was asked to start and has not appeared yet (or the first start is watched)
    var heldBack = false        // a remembered failure holds automatic work back: Rebuild reads "Try again"
    var fullSetAvailable = false, cleanAvailable = false
}

enum WindowAction: String, Equatable, CaseIterable {
    case showWindow, play, rebuild, fullSet, clean
    var dockKey: String { rawValue }
    static func fromDockKey(_ key: String) -> WindowAction? { WindowAction(rawValue: key) }
}

struct ActionItem: Equatable {
    let action: WindowAction
    let title: String
    let enabled: Bool
}

/// Whether the work must stop because Dota 2 appeared while it runs (the game watcher, main.swift): at once, so Dota
/// does not compete with the replays for Apple's cache; finished steps are kept. Not the app's own start on its way
/// (`launched`: the first-start watch), and not while a stop or a removal is ending.
func gameStopsWork(running: Bool, busy: Bool, launched: Bool, stopping: Bool) -> Bool {
    running && busy && !launched && !stopping
}

/// The failure of work stopped that way: an interruption (isInterruption), never remembered, no notification, no badge.
let gameStartedDuringWork = "Dota 2 was started during the work"

/// Play, or Skip and play while work runs; off while Dota runs, while a stop or a removal ends, and while a start is on
/// its way.
func playItem(_ i: WindowActionInputs) -> ActionItem {
    ActionItem(action: .play, title: i.busy && !i.launched ? "Skip and play" : "Play",
               enabled: (i.gameFound || i.viaSteamOption) && !i.gameRunning && !i.stopping && !i.launched)
}

/// Rebuild shaders ("Try again" after a remembered failure); also on in a copy that cannot rebuild (the click explains).
func rebuildItem(_ i: WindowActionInputs) -> ActionItem {
    ActionItem(action: .rebuild, title: i.heldBack && !i.busy ? "Try again" : "Rebuild shaders",
               enabled: !i.busy && !i.stopping && i.gameFound && !i.gameRunning)
}

/// The Dock icon's menu: the window's actions with its buttons' titles and conditions (each item clicks the button or
/// calls the row's own action, so the same sheets come up; a sheet shows the window first). Show Window is always on.
func dockMenuItems(_ i: WindowActionInputs) -> [ActionItem] {
    [ActionItem(action: .showWindow, title: "Show Window", enabled: true), playItem(i), rebuildItem(i),
     ActionItem(action: .fullSet, title: "Build the full set", enabled: i.fullSetAvailable && !i.stopping),
     ActionItem(action: .clean, title: "Remove the shader caches", enabled: i.cleanAvailable && !i.stopping)]
}

/// Whether the game starts by itself now. Since 2026-11-27 there is no countdown: with "Start Dota 2 automatically" on
/// it starts at once at the two moments the app asks this, the check at the app's start finding nothing due and the end
/// of work (a rebuild, put-back, update check; also one the user started) that succeeded or found nothing due any more.
/// Never in the preview, while Dota runs, while a stop or a removal ends, while a start is on its way, when the game
/// cannot be found, and not after work that failed or was stopped (the window then shows why; Play starts it).
/// `optionHeld`: Option was held as the app opened (`NSEvent.modifierFlags` at launch): no automatic start in this
/// run of the app; Play still starts the game, and the next opening of the app starts it again.
func autoStartNow(setting: Bool, preview: Bool, gameRunning: Bool, stopping: Bool, launched: Bool, canStart: Bool, workFailed: Bool,
                  optionHeld: Bool = false) -> Bool {
    setting && !preview && !gameRunning && !stopping && !launched && canStart && !workFailed && !optionHeld
}

/// The line when Option held at the app's opening kept the automatic start from starting the game: after the work's
/// result when there is one (the text line is cut at its end; its tooltip has all of it).
func autoStartSkippedNotice(after previous: String?) -> String {
    let line = "Automatic start skipped this time (Option held); press Play to start Dota 2."
    return previous.map { "\($0) \(line)" } ?? line
}

/// The tooltip of "Start Dota 2 automatically".
let autoStartTip = "Starts Dota 2 at once when the check finds nothing to do or the work has finished (not after a " +
    "failed or stopped rebuild). Hold Option while opening the app to skip it once."

// MARK: - Building the shader caches automatically (main.swift: the checkbox above "Start Dota 2 automatically")

/// The setting "Build the shader caches automatically", the main window's checkbox above "Start Dota 2 automatically"
/// (UserDefaults; the key of the checkbox "Rebuild shader caches automatically when needed" it replaced on 2026-11-29 in
/// the same place, so a choice made there is kept). Off by default since
/// 2026-11-29 (owner's decision): opening the app, the check after the game quits and --quiet then
/// start no build, rebuild, rest of a build or update check; the window says what is due and Rebuild shaders starts it.
let autoBuildKey = "autoRebuild"
let autoBuildDefault = false

/// The tooltip of "Build the shader caches automatically" (it has no note line: the main window has no room for one).
let autoBuildTip = "Starts the shader work that is due (the first build, a rebuild after a Dota or macOS update, the rest " +
    "of the full set, the update check) by itself when the app opens and when the game quits. Off: the window says what " +
    "is due and how long it takes; press Rebuild shaders to start it. Putting back caches the app kept takes seconds and " +
    "always runs."

/// What is due, as the decision below needs it (main.swift fills it from CacheState).
struct DueWorkInputs: Equatable {
    var putBack = false         // the caches kept for this shader quality level go back (seconds; levelPlan.isPutBack)
    var restoreBlob = false     // the cache file the last rebuild installed goes back (seconds)
    var rebuild = false         // a rebuildReason: the first build, a rebuild, or the rest of a first tier (restDue)
    var updateDue = false       // the update check after a Dota update
    var unavailable = false     // this copy of the app cannot build (invokerUnavailable)
    var heldBack = false        // a remembered failure holds automatic work back
}

/// Whether the due work runs now (at the app's start, the check after the game quits, and the work the window starts).
/// The two put-backs always run: they take seconds and make the installed caches match the game again, and they need
/// no build. The rest runs when "Build the shader caches automatically" is on, or when the user asked for it
/// (`requested`: Rebuild shaders, Try again, Build the full set); a remembered failure holds it back unless asked for.
func dueWorkStartsNow(_ due: DueWorkInputs, autoBuild: Bool, requested: Bool) -> Bool {
    if due.restoreBlob || (due.putBack && !due.unavailable) { return true }
    guard !due.unavailable, due.rebuild || due.updateDue else { return false }
    return (autoBuild || requested) && (!due.heldBack || requested)
}

/// What Rebuild shaders asks for: the work that is due (also after a remembered failure: "Try again"), so a due update
/// check stays an update check and a wanted rest stays the rest, or, with nothing due, a rebuild from scratch.
enum RebuildRequest: Equatable { case dueWork, fromScratch }
func rebuildRequest(_ due: DueWorkInputs) -> RebuildRequest {
    due.heldBack || due.rebuild || due.updateDue ? .dueWork : .fromScratch
}

/// How long the window waits for the game to appear after Steam was asked to start it before Play is on again (Steam may
/// show a dialog, an update or a sign-in first; the first-start watcher gives up after 180 s the same way).
let launchWaitSeconds: TimeInterval = 120

// MARK: - The notification when work ends (WorkAlert.swift posts it)

/// Work shorter than this ends without a notification (a put-back, an update check that found little): the window was
/// just looked at, or nothing worth telling happened. The permission is asked for when work first runs this long.
let notifyThreshold: TimeInterval = 15

/// How the work ended, for the notification.
struct WorkEnd: Equatable {
    var failure: String?        // nil: done
    var ran: DueWork?           // what ran (nil: nothing ran: nothing due, another copy, check only)
    var rest = false            // the rest of a first tier ("Build the full set")
    var seconds: TimeInterval = 0
    var interruption = false    // a stop (Skip, Quit, the game started), not a failure (isInterruption, Update.swift)
}

/// The one-line text of the notification when work ends, or nil for none: none for work that did not run, ran under
/// `notifyThreshold`, was stopped by the user, or while the window is in front (`windowInFront`: visible, key, the app
/// active). Done: "Shader caches are ready." (a put-back, an update check, the full set have their own words; " Dota 2 is
/// starting." when the automatic start follows). Failed (also by failed shader libraries): "The rebuild failed: <reason>."
func workEndNotification(_ end: WorkEnd, windowInFront: Bool, gameStarting: Bool = false) -> String? {
    guard let ran = end.ran, !end.interruption, end.seconds >= notifyThreshold, !windowInFront else { return nil }
    let putBack = ran == .putBack || ran == .blob
    guard let failure = end.failure else {
        let done = putBack ? "Shader caches are put back and ready."
            : ran == .update ? "Shader caches are checked for the Dota update and ready."
            : end.rest ? "The full set of shader caches is ready." : "Shader caches are ready."
        return gameStarting ? "\(done) Dota 2 is starting." : done
    }
    let what = putBack ? "The put-back" : ran == .update ? "The update check" : end.rest ? "Building the full set" : "The rebuild"
    let reason = failure.count > 120 ? String(failure.prefix(119)) + "…" : failure
    return "\(what) failed: \(reason)."
}

/// Whether to ask for the permission to notify now: once per run of the app, when work has run `notifyThreshold` (the
/// first long work), never in the preview, with --quiet or without the window.
func askNotifyPermissionNow(workSeconds: TimeInterval, asked: Bool, windowMode: Bool) -> Bool {
    windowMode && !asked && workSeconds >= notifyThreshold
}

// MARK: - The game's first start after a rebuild (main.swift, watchFirstStart)

/// The first-start watcher's two lines: the text line and the small line. Its fraction is the growth of Apple's library
/// cache over the growth the rebuild measured (Core.swift, firstStartFile: within 6 % of the compile count), through
/// MonotonicFraction, shown as a whole percent like the work's; no time estimate (until 2026-11-27 "about 3 min left",
/// from one measured rate). nil: no growth yet (the game is still starting), so no number.
func firstStartLines(_ fraction: Double?) -> (text: String, small: String) {
    guard let f = fraction else { return ("Dota 2 is starting; it compiles its new shaders once, before the menu appears.", "") }
    return ("First start: Dota 2 compiles its new shaders once; later starts skip that.", percentText(f))
}

// MARK: - Pre-flight warnings (main.swift: the lines under the small line; SystemInfo.swift reads the facts)

/// What the warnings look at, from one SystemSampler sample and the main display (SystemInfo.swift, preflightInputs).
/// nil is not known and gives no warning. The levels are the rawValues of MemoryPressure and ThermalLevel.
struct PreflightInputs: Equatable {
    var lowPowerMode: Bool? = nil
    var memoryPressure: String? = nil   // normal, warning, critical
    var thermal: String? = nil          // nominal, fair, serious, critical
    var refreshHz: Int? = nil           // the main display's current rate (nil: the mode reports none)
    var maximumRefreshHz: Int? = nil    // the most it can do (NSScreen.maximumFramesPerSecond)
    var variableTopHz: Int? = nil       // a variable-refresh mode's top rate; nil for a fixed rate
}

/// At most this many warnings are shown; the order below decides which.
let preflightMaxLines = 3

/// The window's warnings before a session, one line each, in a fixed order (Low Power Mode, memory, heat, refresh
/// rate), at most `preflightMaxLines`; none when nothing is wrong or nothing is known. They never block or delay
/// anything. The words follow what macOS documents (Low Power Mode reduces energy use and speed; ProcessInfo's serious
/// and critical thermal states lower performance; memory pressure warning and critical mean memory is short), not a
/// measurement in the game: every number in docs/FINDINGS.md is on AC power in High Power mode (2026-11-25, "Power
/// mode"). Running on battery gives no warning: nothing in the log measured it.
func preflightWarnings(_ i: PreflightInputs) -> [String] {
    var lines: [String] = []
    if i.lowPowerMode == true {
        lines.append("Low Power Mode is on, which lowers performance; turn it off in System Settings > Battery.")
    }
    if let level = i.memoryPressure, level == "warning" || level == "critical" {
        lines.append("Memory is short (pressure \(level)); quit apps you do not need, see Activity Monitor.")
    }
    if let level = i.thermal, level == "serious" || level == "critical" {
        lines.append("The Mac is hot (thermal state \(level)), so macOS slows it down; let it cool down first.")
    }
    // a variable-refresh mode counts by its top rate: one that reaches the maximum is no warning
    if let now = i.variableTopHz ?? i.refreshHz, let most = i.maximumRefreshHz, now > 0, now < most {
        lines.append("The main display runs at \(now) Hz but can do \(most) Hz; set it in System Settings > Displays.")
    }
    return Array(lines.prefix(preflightMaxLines))
}

// MARK: - KosmicKrisp (experimental; KosmicKrisp.swift, docs/MAINTAINING.md "KosmicKrisp (experimental)")

/// The setting "Use KosmicKrisp (experimental)" in Advanced settings (UserDefaults). Off by default; the row exists only
/// in an app built with `make kosmickrisp`.
let kosmicKrispKey = "kosmicKrisp"

/// Bytes of Mesa's cache per pipeline replayed (the first tier of build 6998 at shader quality 0, each shader text stored
/// once by patch 0020: 290,121,963 bytes for 349,996 pipelines, FINDINGS 2026-11-30, "KosmicKrisp's shader cache with
/// each text stored once"), for the size the row and the confirmation name before the build, the build's progress and
/// its check that the replay filled the cache. Before patch 0020: 19,020.
let kosmicKrispBytesPerPipeline = 829
/// The derived pipeline database the build writes first (1.83 GB at build 6997) and removes at its end.
let kosmicKrispDatabaseBytes = 2_000_000_000
/// Apple's Metal cache for Dota grows too (231 to 426 MB in the tier's replay); with a margin.
let kosmicKrispMarginBytes = 1_000_000_000

/// The cache's identity: the fields that decide whether a built Mesa cache serves this game (the stamp file of the
/// cache, caches/kosmickrisp/stamp.txt, holds them plus `device` and `bytes`, which are recorded, not compared). Mesa's
/// cache is keyed by the driver build; the installed list's digest covers the shader set (game build, shader quality,
/// the rules); macOS changes MoltenVK's device ID, which the shim reports.
let kosmicKrispKeyFields = ["driver", "macos", "list"]

/// "build=6997 driver=..." (sorted, one line) and back.
func kosmicKrispStampText(_ fields: [String: String]) -> String {
    fields.keys.sorted().map { "\($0)=\(fields[$0]!)" }.joined(separator: " ")
}
func kosmicKrispStampParse(_ text: String) -> [String: String] {
    var fields: [String: String] = [:]
    for word in text.split(whereSeparator: { $0 == " " || $0.isNewline }) {
        guard let eq = word.firstIndex(of: "=") else { continue }
        fields[String(word[..<eq])] = String(word[word.index(after: eq)...])
    }
    return fields
}

/// Why the built cache does not serve the game now (nil: it does): the first key field that differs, in plain words.
func kosmicKrispDue(stored: [String: String]?, now: [String: String]) -> String? {
    guard let stored = stored, !stored.isEmpty else { return "not built yet" }
    for field in kosmicKrispKeyFields where stored[field] != now[field] {
        switch field {
        case "driver": return "this copy of the app has another KosmicKrisp driver"
        case "macos": return "macOS was updated"
        default: return "the shader caches were built again"
        }
    }
    return nil
}

enum KosmicKrispCache: Equatable { case notBuilt, stale(String), built(bytes: Int) }

/// What the row's status and the decisions need (KosmicKrisp.swift reads it).
struct KosmicKrispInputs: Equatable {
    var on = false              // "Use KosmicKrisp (experimental)" is ticked
    var viaSteamOption = false  // this run of the app was started by Steam as the game's launch option
    var gameFound = false
    var mainReady = false       // the app's MoltenVK caches are installed and nothing is due for them
    var cache = KosmicKrispCache.notBuilt
    var pipelines = 0           // the installed list's pipelines: what the build replays (its size)
    var launchOption = LaunchOptionState.unknown // what Steam's settings say (read only when on in a window Steam did not start)
}

/// Whether this start of the game uses KosmicKrisp: the option is on, the app carries the driver, the cache serves this
/// game, and Steam started the app as the launch option (only then does the app start the game binary itself). Anything
/// else: the game starts as without the option, on MoltenVK.
func kosmicKrispTakesEffect(_ i: KosmicKrispInputs, helpers: Bool) -> Bool {
    guard helpers, i.on, i.viaSteamOption, i.mainReady, case .built = i.cache else { return false }
    return true
}

/// The size the build keeps (Mesa's cache) and what it needs free while it runs (that, the database, Apple's growth).
func kosmicKrispBytes(pipelines: Int) -> (keep: Int, need: Int) {
    let keep = pipelines * kosmicKrispBytesPerPipeline
    return (keep, keep + kosmicKrispDatabaseBytes + kosmicKrispMarginBytes)
}

/// "290 MB" for the row, the confirmation and the refusal (about the first tier when the list is not known yet).
func kosmicKrispSizeText(pipelines: Int) -> String { byteText(kosmicKrispBytes(pipelines: pipelines > 0 ? pipelines : 349_971).keep) }

/// How long the build takes on an M4 Pro: the derivation (about 1.5 min) and the replay (about 6 min for the first tier
/// on 8 threads with patch 0020, FINDINGS 2026-11-30; 7 min before), scaled by the list.
func kosmicKrispMinutes(pipelines: Int) -> Int { max(2, Int((1.5 + 5.8 * Double(max(pipelines, 1)) / 349_971).rounded())) }

/// The row's words.
func kosmicKrispNote() -> String {
    "Runs Dota 2 on Mesa's KosmicKrisp driver (Vulkan on Metal 4) instead of Valve's MoltenVK. It loads the " +
        "app's own library into the game, and it works only when Steam starts the game through the app's launch option."
}

/// The row's status line and whether "Build the KosmicKrisp cache" can be pressed (it stays enabled while Dota or other
/// work runs: the click then says what to do first, kosmicKrispBuildHelp).
func kosmicKrispStatus(_ i: KosmicKrispInputs) -> (text: String, build: Bool) {
    guard i.gameFound else { return ("Available once Dota 2 is found.", false) }
    let size = kosmicKrispSizeText(pipelines: i.pipelines), minutes = kosmicKrispMinutes(pipelines: i.pipelines)
    switch i.cache {
    case .notBuilt, .stale:
        guard i.mainReady else { return ("Build the shader caches first (Rebuild shaders): this cache is made from them.", false) }
        let what: String
        if case .stale(let why) = i.cache { what = "Out of date (\(why))" } else { what = "Not built yet" }
        let off = i.on ? " Until then the game starts on MoltenVK." : ""
        return ("\(what): about \(size), about \(minutes) min with Dota closed.\(off)", true)
    case .built(let bytes):
        let built = "Cache built (\(byteText(bytes)))."
        if !i.on { return ("\(built) Off: the game runs on MoltenVK.", false) }
        if i.viaSteamOption { return ("\(built) On: Dota 2 starts on KosmicKrisp from this window.", false) }
        if let known = launchOptionStatusText(i.launchOption, fallback: "the game starts on MoltenVK") { return ("\(built) \(known)", false) }
        return ("\(built) On, through Steam's launch option only; without it the game starts on MoltenVK.", false)
    }
}

/// "Build the KosmicKrisp cache" when it cannot start now: Dota runs, other work runs, the MoltenVK caches are not
/// ready, or the disk is short (`free`: bytes free on the data folder's volume; nil: unknown, not refused). nil: the
/// confirmation comes next.
func kosmicKrispBuildHelp(busy: Bool, gameRunning: Bool, mainReady: Bool, free: Int?, need: Int) -> HelpText? {
    if gameRunning || busy {
        var steps: [String] = []
        if gameRunning { steps.append("Quit Dota 2.") }
        if busy { steps.append("Wait until the work shown in the window has finished.") }
        steps.append("Press Build the KosmicKrisp cache again.")
        return HelpText(title: gameRunning ? "Quit Dota 2 first" : "Other work is running",
                        intro: "The KosmicKrisp cache is built with Dota 2 closed and no other shader work running.", steps: steps)
    }
    if !mainReady {
        return HelpText(title: "Build the shader caches first",
                        intro: "The KosmicKrisp cache is made from the pipelines of the app's shader caches.",
                        steps: ["Press Rebuild shaders and wait until it has finished.", "Press Build the KosmicKrisp cache again."])
    }
    if let free = free, free < need {
        return HelpText(title: "Not enough free disk space",
                        intro: "Building the KosmicKrisp cache needs about \(byteText(need)) free on the disk of the app's data folder; \(byteText(free)) are free.",
                        steps: ["Free \(byteText(need - free)) or more.", "Press Build the KosmicKrisp cache again."])
    }
    return nil
}

/// The confirmation before the build: its size, its length, that it runs with Dota closed. "Not now" is the default.
func kosmicKrispBuildConfirmation(pipelines: Int, stale: String?) -> ConfirmText {
    let (keep, need) = kosmicKrispBytes(pipelines: pipelines)
    let old = stale.map { " It replaces the cache built earlier (\($0))." } ?? ""
    let body = "This compiles the \(grouped3(pipelines)) pipelines of the installed shader caches for KosmicKrisp, about " +
        "\(kosmicKrispMinutes(pipelines: pipelines)) minutes on an M4 Pro with Dota 2 closed.\(old)\n\n" +
        "It keeps about \(byteText(keep)) on this Mac (the app's data folder; Remove the shader caches removes it) and needs " +
        "about \(byteText(need)) free while it runs. Starting Dota 2 stops it; what is compiled is kept."
    return ConfirmText(title: "Build the KosmicKrisp cache?", body: body, confirm: "Build", cancel: "Not now")
}

/// 1,234,567 (Foundation only: the window's own formatter is in main.swift).
func grouped3(_ n: Int) -> String {
    let digits = String(max(n, 0))
    var out = ""
    for (i, c) in digits.enumerated() { if i > 0 && (digits.count - i) % 3 == 0 { out.append(",") }; out.append(c) }
    return out
}

/// The text line after the build.
func kosmicKrispNotice(failure: String?, seconds: Int, bytes: Int) -> String {
    guard let failure = failure else {
        return "KosmicKrisp cache built in \(max(1, (seconds + 30) / 60)) min (\(byteText(bytes))). Tick Use KosmicKrisp to start on it."
    }
    if failure == gameStartedDuringWork { return "Building the KosmicKrisp cache stopped: Dota 2 was started. What was compiled is kept." }
    if failure == "stopped" { return "Building the KosmicKrisp cache stopped. What was compiled is kept." }
    return "Building the KosmicKrisp cache failed: \(failure)."
}

/// The shim's configuration (src/kosmickrisp/shim.c reads it next to itself), one "key=value" per line.
func kosmicKrispShimConfig(loader: String, icd: String, cache: String, device: String, log: String, fallback: String) -> String {
    ["loader=\(loader)", "icd=\(icd)", "cache=\(cache)", "device=\(device)", "log=\(log)", "fallback=\(fallback)"].joined(separator: "\n") + "\n"
}

/// The driver's manifest for the Khronos loader, with the driver's absolute path (the app writes it into its data folder:
/// text stays out of the bundle's Helpers). JSON string escaping for the path.
func kosmicKrispManifest(driver: String) -> String {
    let escaped = driver.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    return "{\n    \"ICD\": {\n        \"api_version\": \"1.4.368\",\n        \"library_path\": \"\(escaped)\"\n    },\n    \"file_format_version\": \"1.0.1\"\n}\n"
}


// MARK: - The start through Steam's launch option (KosmicKrisp and the text libraries; game-launch)

/// The game folder and the game's arguments in Steam's %command%: the game's dota.sh or its binary first (Steam passes
/// dota.sh on macOS, FINDINGS 2026-11-30). nil: another shape, which the app starts unchanged.
func steamGameCommand(_ command: [String]) -> (game: String, arguments: [String])? {
    guard let first = command.first else { return nil }
    let binary = "/bin/osx64/dota2.app/Contents/MacOS/dota2", script = "/dota.sh"
    if first.hasSuffix(script) { return (String(first.dropLast(script.count)), Array(command.dropFirst())) }
    if first.hasSuffix(binary) { return (String(first.dropLast(binary.count)), Array(command.dropFirst())) }
    return nil
}

/// dota.sh's debugger hooks, which game-launch does not reproduce: the first one set (not empty) in the app's
/// environment, or nil. A run with one set is Steam's own command, for both options.
func gameDebuggerHook(_ environment: [String: String]) -> String? {
    ["GAME_DEBUGGER", "STEAM_RUNTIME_PREFIX"].first { !(environment[$0] ?? "").isEmpty }
}

/// What the app becomes instead of Steam's %command% when an option takes effect: game-launch with the game folder, the
/// shim's run folder and the text libraries' folder ("-" for one that does not take effect), then the game's arguments.
func gameLaunchArguments(launcher: String, game: String, shim: String?, libraries: String?, arguments: [String]) -> [String] {
    [launcher, game, shim ?? "-", libraries ?? "-"] + arguments
}

/// The options that need Steam's launch option.
enum LaunchOptionFeature { case kosmicKrisp, textLibs }

// MARK: - Steam's launch option, read (never written; Core.swift, steamLaunchOptionState, reads the files)

/// What Steam's launch option for Dota 2 holds, as far as this app is concerned.
enum LaunchOptionState: String, Equatable, CaseIterable {
    case set          // it starts this app's program, then %command%
    case otherCopy    // it starts another copy of the app (Dota2Launcher in another .app bundle, e.g. a build in a checkout)
    case notSet       // empty, no entry, or the app's program without %command% (Steam then adds the text to the game's command)
    case otherCommand // something else is there and the app is not in it
    case unknown      // Steam's files could not be read, or no account could be told
}

/// What a lookup in a VDF text found at a path.
enum VDFFound: Equatable { case value(String), object }

/// A VDF token (Valve's KeyValues text: "key" "value" and "key" { ... }).
enum VDFToken: Equatable { case string(String), open, close }

/// The tokens of a VDF text: quoted strings with the \" \\ \n \t escapes Steam writes, unquoted tokens, braces; //
/// comments and [$OSX]-style conditions are skipped.
func vdfTokens(_ text: String) -> [VDFToken] {
    let chars = Array(text.unicodeScalars)
    var tokens: [VDFToken] = [], i = 0
    while i < chars.count {
        let c = chars[i]
        if c == " " || c == "\t" || c == "\n" || c == "\r" { i += 1; continue }
        if c == "/" && i + 1 < chars.count && chars[i + 1] == "/" {
            while i < chars.count && chars[i] != "\n" { i += 1 }
            continue
        }
        if c == "[" { while i < chars.count && chars[i] != "]" { i += 1 }; i += 1; continue }
        if c == "{" { tokens.append(.open); i += 1; continue }
        if c == "}" { tokens.append(.close); i += 1; continue }
        var s = String.UnicodeScalarView()
        if c == "\"" {
            i += 1
            while i < chars.count && chars[i] != "\"" {
                if chars[i] == "\\" && i + 1 < chars.count {
                    let e = chars[i + 1]
                    switch e {
                    case "n": s.append("\n")
                    case "t": s.append("\t")
                    case "\\", "\"": s.append(e)
                    default: s.append("\\"); s.append(e)
                    }
                    i += 2
                    continue
                }
                s.append(chars[i]); i += 1
            }
            i += 1 // the closing quote
        } else {
            while i < chars.count, !" \t\r\n{}\"".unicodeScalars.contains(chars[i]) { s.append(chars[i]); i += 1 }
        }
        tokens.append(.string(String(s)))
    }
    return tokens
}

/// Walks a VDF text: `visit(path, key, value)` for every "key" "value" pair, `path` the enclosing keys lowercased; and
/// `open(path)` for every block, `path` including its own key. Either returns true to stop.
func vdfWalk(_ text: String, open: ([String]) -> Bool = { _ in false }, visit: ([String], String, String) -> Bool = { _, _, _ in false }) {
    var stack: [String] = []
    var key: String? = nil
    for token in vdfTokens(text) {
        switch token {
        case .open:
            stack.append((key ?? "").lowercased()); key = nil
            if open(stack) { return }
        case .close:
            if stack.isEmpty { return }
            stack.removeLast(); key = nil
        case .string(let s):
            if let k = key { if visit(stack, k, s) { return }; key = nil } else { key = s }
        }
    }
}

/// Finds `path` (keys compared without case, as Steam does) in a VDF text. nil: not there.
func vdfFind(_ text: String, path: [String]) -> VDFFound? {
    guard !path.isEmpty else { return nil }
    let want = path.map { $0.lowercased() }
    var found: VDFFound? = nil
    vdfWalk(text, open: { stack in
        if stack == want { found = .object; return true }
        return false
    }, visit: { stack, key, value in
        if stack + [key.lowercased()] == want { found = .value(value); return true }
        return false
    })
    return found
}

/// Where Steam keeps Dota 2's launch option in an account's config/localconfig.vdf.
let steamAppsPath = ["UserLocalConfigStore", "Software", "Valve", "Steam", "apps"]

/// The launch option for Dota 2 in an account's localconfig.vdf: its text ("" when the key is missing or empty), and
/// whether the file has an entry for the game at all.
func steamLaunchOptions(localConfig: String) -> (options: String, dotaEntry: Bool) {
    let app = steamAppsPath + [dotaAppIDText]
    let dotaEntry = vdfFind(localConfig, path: app) == .object
    guard dotaEntry, case .value(let options)? = vdfFind(localConfig, path: app + ["LaunchOptions"]) else { return ("", dotaEntry) }
    return (options, true)
}
/// Dota 2's app id (Core.swift's dotaAppID; here too so Help.swift builds on its own in the tests).
let dotaAppIDText = "570"

/// The account whose launch option counts: the one Steam's config/loginusers.vdf marks as the most recent ("MostRecent"
/// "1", else the newest "timestamp"; its key is the 64-bit Steam ID, the userdata folder is the 32-bit account id) when
/// it has a localconfig.vdf; else the first account (the caller orders them newest localconfig.vdf first) that has an
/// entry for Dota 2; else the only account there is. nil: none can be told.
func steamAccountForLaunchOption(loginUsers: String?, accounts: [(id: String, dotaEntry: Bool)]) -> String? {
    if let text = loginUsers {
        // "users" { "<steam id>" { "MostRecent" "1" "timestamp" "<seconds>" ... } ... }
        var users: [UInt64: (recent: Bool, time: Int)] = [:]
        vdfWalk(text, visit: { stack, key, value in
            guard stack.count == 2, stack[0] == "users", let id = UInt64(stack[1]) else { return false }
            var u = users[id] ?? (false, 0)
            switch key.lowercased() {
            case "mostrecent": u.recent = value == "1"
            case "timestamp": u.time = Int(value) ?? 0
            default: break
            }
            users[id] = u
            return false
        })
        let sorted = users.sorted { $0.key < $1.key }.map { (id: $0.key, recent: $0.value.recent, time: $0.value.time) }
        let base: UInt64 = 76_561_197_960_265_728
        let best = sorted.first(where: { $0.recent }) ?? sorted.max(by: { $0.time < $1.time })
        if let best = best, best.id > base, accounts.contains(where: { $0.id == String(best.id - base) }) { return String(best.id - base) }
    }
    if let entry = accounts.first(where: { $0.dotaEntry }) { return entry.id }
    return accounts.count == 1 ? accounts[0].id : nil
}

/// The launch option's text split into words as a shell would (double and single quotes, backslash escapes).
func shellWords(_ text: String) -> [String] {
    var words: [String] = [], word = "", inWord = false, quote: Character? = nil, escaped = false
    for c in text {
        if escaped { word.append(c); escaped = false; continue }
        if let q = quote {
            if c == q { quote = nil } else if c == "\\" && q == "\"" { escaped = true } else { word.append(c) }
            continue
        }
        if c == "\\" { escaped = true; inWord = true; continue }
        if c == "\"" || c == "'" { quote = c; inWord = true; continue }
        if c == " " || c == "\t" || c == "\n" { if inWord { words.append(word); word = ""; inWord = false }; continue }
        word.append(c); inWord = true
    }
    if inWord { words.append(word) }
    return words
}

/// The state of Steam's launch option for this app. `options`: the text (nil: not readable). `executable`: this app's
/// program. Variable assignments before the program (NAME=value) are allowed; the app's program must be followed by
/// %command% (without it Steam adds the text to the game's own command, so the app does not start). Paths compare
/// without case (the Mac's disk) and after "." and ".." are resolved.
func launchOptionState(_ options: String?, executable: String) -> LaunchOptionState {
    guard let options = options else { return .unknown }
    var words = shellWords(options)
    if words.isEmpty { return .notSet }
    while let first = words.first, let eq = first.firstIndex(of: "="), first[..<eq].allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }),
          !first[..<eq].isEmpty { words.removeFirst() }
    guard var program = words.first else { return .otherCommand }
    // Steam runs the option through a shell: a leading ~ and $HOME are the home folder; any other variable in the
    // program's path cannot be resolved here, so the state is unknown rather than "another command"
    let home = NSHomeDirectory()
    for prefix in ["~/", "$HOME/", "${HOME}/"] where program.hasPrefix(prefix) { program = home + "/" + program.dropFirst(prefix.count); break }
    if program.contains("$") { return .unknown }
    let command = words.dropFirst().contains { $0.contains("%command%") }
    func normal(_ path: String) -> String { (path as NSString).standardizingPath.lowercased() }
    let name = (executable as NSString).lastPathComponent.lowercased()
    let isApp = normal(program) == normal(executable)
    let isCopy = !isApp && (program as NSString).lastPathComponent.lowercased() == name && program.lowercased().contains(".app/contents/macos/")
    if !isApp && !isCopy { return .otherCommand }
    if !command { return .notSet }
    return isApp ? .set : .otherCopy
}

/// One line for `--kosmickrisp` and `--textlibs`; never the options' text (another command may hold private things).
func launchOptionReportText(_ s: LaunchOptionState) -> String {
    switch s {
    case .set: return "set (this copy of the app)"
    case .otherCopy: return "set to another copy of the app"
    case .notSet: return "not set"
    case .otherCommand: return "another command is there"
    case .unknown: return "unknown (Steam's settings could not be read)"
    }
}

/// The row's words when the option is on in a window Steam did not start; `fallback`: how the game starts without the
/// launch option ("the game starts on MoltenVK"). nil: unknown (the row keeps its general sentence).
func launchOptionStatusText(_ s: LaunchOptionState, fallback: String) -> String? {
    switch s {
    case .set: return "On. Steam's launch option is set: the next start through Steam uses it."
    case .otherCopy: return "On, but Steam's launch option starts another copy of the app (press ? for this copy's command)."
    case .notSet: return "On, but Steam's launch option is not set (press ? for the steps); \(fallback)."
    case .otherCommand: return "On, but Steam's launch option holds another command (press ? for the steps); \(fallback)."
    case .unknown: return nil
    }
}

/// The steps for the launch option (shown when an option is turned on in a window that Steam did not start, and by the
/// row's "?" button), in each row's words. `executable`: this app's program, as Steam must
/// start it. One launch option serves both options. `state`: what Steam's settings say now (the intro says it when known).
func launchOptionGuide(_ option: LaunchOptionFeature, executable: String, state: LaunchOptionState = .unknown) -> HelpText {
    let title: String, what: String, start: String, back: String
    switch option {
    case .kosmicKrisp:
        title = "KosmicKrisp needs Steam's launch option"
        what = "the driver"
        start = "With Use KosmicKrisp ticked and its cache built, it starts on KosmicKrisp; otherwise on MoltenVK."
        back = "Back to MoltenVK: untick Use KosmicKrisp."
    case .textLibs:
        title = "The optimised text libraries need Steam's launch option"
        what = "the libraries"
        start = "With Use the optimised text libraries ticked, it starts with them; otherwise with its own."
        back = "Back to the game's own text libraries: untick Use the optimised text libraries."
    }
    let known: String, ask: String
    switch state {
    case .set: known = "Steam's launch option is set. "; ask = "The steps, for reference:"
    case .otherCopy: known = "Steam's launch option starts another copy of the app. "; ask = "Set it once for this copy:"
    case .notSet: known = "Steam's launch option is not set yet. "; ask = "Set it once:"
    case .otherCommand: known = "Steam's launch option holds another command. "; ask = "Set it once:"
    case .unknown: known = ""; ask = "Set it once:"
    }
    return HelpText(title: title,
                    intro: "\(known)The app has to start the game itself to give it \(what), and it can only do that when Steam starts the app. \(ask)",
                    steps: ["In Steam, right-click Dota 2 and choose Properties, then General.",
                            "Under Launch Options, enter (with the quotes): \"\(executable)\" %command%",
                            "Start Dota 2 as usual (Steam's Play, or Play in this window). \(start)",
                            "\(back) The launch option can stay, or clear the field."])
}

// MARK: - The text libraries (experimental; TextLibs.swift)

/// The setting "Use the optimised text libraries (experimental)" in Advanced settings (UserDefaults). Off by default;
/// the row exists only in an app built with the libraries (`make textlibs`).
let textLibsKey = "textLibs"

/// The game files (game/bin/osx64) the libraries were checked against (known.txt; src/textlibs/verify.sh checks and
/// lists the same ones): the text libraries Valve ships, the GLib libraries they link, and Panorama's library that loads
/// them. Any of them changed: the option is off until the app is updated.
let textLibsGameFiles = ["libharfbuzz.dylib", "libfontconfig.dylib", "libfreetype.dylib", "libpango-1.0.dylib",
                         "libpangoft2-1.0.dylib", "libglib-2.0.dylib", "libgobject-2.0.dylib", "libgmodule-2.0.dylib",
                         "libgthread-2.0.dylib", "libpanorama_text_pango.dylib"]

/// libraries.txt (Contents/Resources/textlibs/, from the build's out/): the libraries the app carries
/// (Contents/Helpers/textlibs/), in place of the game's own of the same names, one file name per line. Blank lines and
/// lines starting with "#" are skipped. nil: no library, a name twice, or a name that is not one of textLibsGameFiles
/// but Panorama's (the app then has no row).
func textLibsLibrariesParse(_ text: String) -> [String]? {
    var names: [String] = []
    for line in text.split(whereSeparator: \.isNewline) {
        let name = line.trimmingCharacters(in: .whitespaces)
        if name.isEmpty || name.hasPrefix("#") { continue }
        guard textLibsGameFiles.contains(name), name != "libpanorama_text_pango.dylib", !names.contains(name) else { return nil }
        names.append(name)
    }
    return names.isEmpty ? nil : names
}

/// A library's name in the row's words: "libpango-1.0.dylib" -> "Pango".
func textLibsDisplayName(_ file: String) -> String {
    let names = ["libharfbuzz.dylib": "HarfBuzz", "libfontconfig.dylib": "Fontconfig", "libfreetype.dylib": "FreeType",
                 "libpango-1.0.dylib": "Pango", "libpangoft2-1.0.dylib": "PangoFT2", "libglib-2.0.dylib": "GLib",
                 "libgobject-2.0.dylib": "GObject", "libgmodule-2.0.dylib": "GModule", "libgthread-2.0.dylib": "GThread"]
    return names[file] ?? file
}

/// known.txt: one line "<sha256>  <file name>" per game file (shasum's format; "*" before a name in binary mode). Blank
/// lines and lines starting with "#" are skipped; the digests are lowercased.
func textLibsKnownParse(_ text: String) -> [String: String] {
    var known: [String: String] = [:]
    for line in text.split(whereSeparator: \.isNewline) {
        let words = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
        guard words.count >= 2, !words[0].hasPrefix("#"), words[0].count == 64,
              words[0].allSatisfy({ $0.isHexDigit }) else { continue }
        var name = String(words[1...].joined(separator: " "))
        if name.hasPrefix("*") { name.removeFirst() }
        known[name] = words[0].lowercased()
    }
    return known
}

/// How the game's files compare with known.txt.
enum TextLibsMatch: Equatable { case matches, differs(String), unknown }

/// `known`: known.txt parsed (nil: not readable). `game`: the SHA-256 of each game file there is (a missing file is
/// absent; nil: the game folder or one of its files could not be read). The first of textLibsGameFiles that differs or
/// is missing names the change; a list without all of them, or anything unreadable, is unknown.
func textLibsMatch(known: [String: String]?, game: [String: String]?) -> TextLibsMatch {
    guard let known = known, let game = game, textLibsGameFiles.allSatisfy({ known[$0] != nil }) else { return .unknown }
    for name in textLibsGameFiles where game[name]?.lowercased() != known[name] { return .differs(name) }
    return .matches
}

/// The match for `--textlibs`.
func textLibsMatchText(_ m: TextLibsMatch) -> String {
    switch m {
    case .matches: return "match known.txt"
    case .differs(let file): return "differ from known.txt (\(file))"
    case .unknown: return "could not be read"
    }
}

/// What the row's status and the decision need (TextLibs.swift reads it).
struct TextLibsInputs: Equatable {
    var on = false              // "Use the optimised text libraries (experimental)" is ticked
    var viaSteamOption = false  // this run of the app was started by Steam as the game's launch option
    var gameFound = false
    var match: TextLibsMatch? = nil // nil: not checked yet (the window hashes the files off the main thread)
    var launchOption = LaunchOptionState.unknown // what Steam's settings say (read only when on in a window Steam did not start)
}

/// Whether this start of the game gets the app's text libraries: the app carries them, the option is on, Steam started
/// the app as the launch option (only then does the app start the game binary itself), the game's files are the ones
/// the libraries were checked against, and no debugger hook of dota.sh is set. Anything else: the game's own.
func textLibsTakeEffect(_ i: TextLibsInputs, helpers: Bool, environment: [String: String] = [:]) -> Bool {
    guard helpers, i.on, i.viaSteamOption, i.gameFound, i.match == .matches else { return false }
    return gameDebuggerHook(environment) == nil
}

/// The row's words; `libraries`: the ones the app carries (libraries.txt), named in its order.
func textLibsNote(_ libraries: [String]) -> String {
    let names = libraries.map(textLibsDisplayName)
    let list = names.count < 2 ? names.joined() : names.dropLast().joined(separator: ", ") + " and " + names.last!
    let counts = ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine"]
    let what = names.isEmpty ? "the game's text libraries (" :
        "\(names.count <= counts.count ? counts[names.count - 1] : String(names.count)) of the game's text libraries (\(list): "
    return "Loads rebuilt copies of \(what)the same versions, compiled with optimisation; Valve ships them without). " +
        "It works only when Steam starts the game through the app's launch option."
}

/// The row's status line.
func textLibsStatus(_ i: TextLibsInputs) -> String {
    guard i.gameFound else { return "Available once Dota 2 is found." }
    switch i.match {
    case nil: return "Checking Dota 2's text libraries..."
    case .differs(let file)?: return "Dota 2's text libraries changed (\(file)); off until the app is updated."
    case .unknown?: return "Dota 2's text libraries could not be read; the game starts with its own."
    case .matches?: break
    }
    if !i.on { return "Off: the game uses its own text libraries." }
    if i.viaSteamOption { return "On: Dota 2 starts with the optimised text libraries from this window." }
    if let known = launchOptionStatusText(i.launchOption, fallback: "the game starts with its own text libraries") { return known }
    return "On, through Steam's launch option only; without it the game uses its own text libraries."
}

/// The log line at the start when the option is on but does not take effect (nil: it takes effect, or it is off).
func textLibsNotUsedLog(_ i: TextLibsInputs, environment: [String: String] = [:]) -> String? {
    guard i.on else { return nil }
    switch i.match {
    case .differs(let file)?: return "textlibs: on, but Dota 2's text libraries changed (\(file)); the game starts with its own"
    case .unknown?, nil: return "textlibs: on, but Dota 2's text libraries could not be read; the game starts with its own"
    case .matches?: break
    }
    if let hook = gameDebuggerHook(environment) { return "textlibs: \(hook) is set; the game starts with its own text libraries" }
    if !i.viaSteamOption { return "textlibs: on, but Steam did not start the app as the launch option; the game starts with its own text libraries" }
    return nil
}

/// `--textlibs`: what the font pre-warm's file (textlibs/fonts-seen.txt, written by the rebuilt PangoFT2 in the game,
/// patches/textlibs/pango-0007) says: how many fontsets it names, and what the last start that pre-warmed did (its
/// "prewarm" line: key=value fields). nil text: no file yet.
func textLibsFontsSeenSummary(_ text: String?) -> String {
    guard let text = text else { return "no file yet (the game writes it while it runs with the option on)" }
    let lines = text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
    guard lines.first(where: { !$0.hasPrefix("#") }) == "fonts-seen 1" else { return "not a file of this version (the game writes it again)" }
    let (entries, derived) = textLibsFontsSeenCounts(lines)
    var parts = ["\(entries) fontset\(entries == 1 ? "" : "s") learned"]
    if derived > 0 { parts[0] += ", \(derived) prepared from the game files (Prepare fonts)" }
    if let session = lines.first(where: { $0.hasPrefix("session\t") })?.split(separator: "\t").last { parts.append("session \(session)") }
    if let prewarm = lines.first(where: { $0.hasPrefix("prewarm\t") }) {
        var f: [String: String] = [:]
        for field in prewarm.split(separator: "\t").dropFirst() {
            let kv = field.split(separator: "=", maxSplits: 1)
            if kv.count == 2 { f[String(kv[0])] = String(kv[1]) }
        }
        let at = f["at_ms"].flatMap(Double.init).map { String(format: "%.1f s after the game started", $0 / 1000) } ?? "at an unknown time"
        parts.append("the start that wrote it pre-warmed \(f["entries"] ?? "?") of \(f["of"] ?? "?") in \(f["ms"] ?? "?") ms, \(at)" +
                     (f["complete"] == "0" ? " (stopped at its time limit)" : ""))
    } else {
        parts.append("the start that wrote it did not pre-warm (the first start learns)")
    }
    return parts.joined(separator: "; ")
}

/// The file's fontsets: the learned ones and the ones Prepare fonts derived from the game's files (an entry followed by
/// a line "d", FontsDerive.swift).
func textLibsFontsSeenCounts(_ lines: [String]) -> (learned: Int, derived: Int) {
    var learned = 0, derived = 0, inEntry = false, marked = false
    func end() { if inEntry { if marked { derived += 1 } else { learned += 1 } }; inEntry = false; marked = false }
    for line in lines {
        if line.hasPrefix("e\t") { end(); inEntry = true } else if line == "d" && inEntry { marked = true }
    }
    end()
    return (learned, derived)
}

/// The row's line under its status while the option is on: what the font pre-warm's file says, in short. nil text: no
/// file yet.
func textLibsFontsSeenLine(_ text: String?) -> String {
    let none = "Fonts learned: none yet (after the first start with the option)."
    guard let text = text else { return none }
    let lines = text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
    guard lines.first(where: { !$0.hasPrefix("#") }) == "fonts-seen 1" else { return none }
    let (learned, derived) = textLibsFontsSeenCounts(lines)
    let count = learned + derived
    guard count > 0 else { return none }
    let head = derived == 0 ? "Fonts learned: \(learned)" : "Fonts learned: \(learned), prepared from the game files: \(derived)"
    guard let prewarm = lines.first(where: { $0.hasPrefix("prewarm\t") }) else {
        return "\(head); the next start prepares them while the game loads."
    }
    var f: [String: String] = [:]
    for field in prewarm.split(separator: "\t").dropFirst() {
        let kv = field.split(separator: "=", maxSplits: 1)
        if kv.count == 2 { f[String(kv[0])] = String(kv[1]) }
    }
    // the file is written inside the game: a value that is not a sane time is not shown (Int() of nan or 1e30 traps)
    // (spelled out with types: as one chained expression a slower Mac's compiler gave up type-checking it)
    var ms = "an unknown time"
    if let text = f["ms"], let value = Double(text), value.isFinite, value >= 0, value < 1e7 {
        let rounded: Int = Int(value.rounded())
        ms = value < 1 ? "under 1 ms" : "\(rounded) ms"
    }
    let entries = Int(f["entries"] ?? ""), of = Int(f["of"] ?? "")
    let limit = f["complete"] == "0" ? " (its time limit)" : ""
    if let e = entries, e == of, e == count, limit.isEmpty { return "\(head); the last start prepared them in \(ms)." }
    return "\(head); the last start prepared \(entries.map(String.init) ?? "?") in \(ms)\(limit)."
}

/// Prepare fonts in the text libraries' row (FontsDerive.swift): the sheet when it cannot run now; nil: it runs.
func prepareFontsHelp(gameFound: Bool, gameRunning: Bool, busy: Bool) -> HelpText? {
    if !gameFound {
        return HelpText(title: "Dota 2 was not found", intro: "Prepare fonts reads Dota 2's style files; the app has not found the game.",
                        steps: ["Install Dota 2 in Steam, or open the app once Steam's library holds it.", "Press Prepare fonts again."])
    }
    if gameRunning || busy {
        var steps: [String] = []
        if gameRunning { steps.append("Quit Dota 2.") }
        if busy { steps.append("Wait until the work shown in the window has finished.") }
        steps.append("Press Prepare fonts again.")
        return HelpText(title: gameRunning ? "Quit Dota 2 first" : "Other work is running",
                        intro: "The fonts are prepared from the game's files with Dota 2 closed, while no other work runs.", steps: steps)
    }
    return nil
}

/// The window's text line after Prepare fonts: what it wrote, or why it stopped.
func prepareFontsNotice(failure: String?, seconds: Int, learned: Int, derived: Int) -> String {
    if let f = failure {
        if f == gameStartedDuringWork || f == "Dota 2 is running" { return "Prepare fonts stopped: Dota 2 was started. The fonts file is as before." }
        return f == "stopped" ? "Prepare fonts stopped; the fonts file is as before." : "Prepare fonts failed: \(f)."
    }
    return "Fonts prepared from the game files: \(derived), next to the \(learned) learned; the next start of the game prepares them (\(seconds) s)."
}

// MARK: - The window on a small screen

/// How much of the sections' height the window shows: all of it when the screen has the room, else what is left of the
/// screen's usable height after the window's fixed parts (`fixed`: title bar, the part above the sections, the buttons),
/// and the sections scroll. Never less than 120 points, so a section's rows stay reachable on any screen. `screen` nil
/// (no screen known): all of it.
func sectionsShownHeight(content: Double, screen: Double?, fixed: Double) -> Double {
    guard let screen = screen else { return content }
    return min(content, max(120, screen - fixed))
}

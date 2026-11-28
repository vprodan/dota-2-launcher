// The work's progress on the app's Dock icon: the icon with a small rounded bar near its bottom, from the same overall
// fraction as the window's bar (RebuildTracker, Incremental.swift), and a "!" badge after a failed rebuild. The window
// (main.swift) shows it while work runs and clears it at every end: success, failure, a stop or Skip and play, nothing
// due, before the game starts (exit or execv) and before the app quits.
import Cocoa

/// The Dock tile's content while work runs: the app icon and the bar.
final class DockProgressView: NSView {
    var fraction = 0.0

    override func draw(_ dirtyRect: NSRect) {
        NSApp.applicationIconImage?.draw(in: bounds)
        let side = min(bounds.width, bounds.height)
        let height = max(6, (side * 0.1).rounded())
        let track = NSRect(x: bounds.minX + side * 0.12, y: bounds.minY + side * 0.07, width: bounds.width - side * 0.24, height: height)
        NSColor(white: 0, alpha: 0.55).setFill()
        NSBezierPath(roundedRect: track, xRadius: height / 2, yRadius: height / 2).fill()
        let inner = track.insetBy(dx: max(1, height * 0.15), dy: max(1, height * 0.15))
        guard fraction > 0 else { return }
        // at least as wide as it is tall, so that a small fraction is a dot and not a sliver
        var filled = inner
        filled.size.width = max(inner.height, inner.width * min(fraction, 1))
        NSColor.controlAccentColor.setFill()
        NSBezierPath(roundedRect: filled, xRadius: inner.height / 2, yRadius: inner.height / 2).fill()
    }
}

/// Shows, updates and clears the Dock bar (main thread only). Redrawn at most when the fraction moved by 1 % or a second
/// has passed since the last redraw.
enum DockProgress {
    private static var view: DockProgressView?
    private static var shown = -1.0
    private static var shownAt = Date.distantPast

    static func show(_ fraction: Double) {
        let tile = NSApp.dockTile
        let now = Date()
        if view == nil {
            let made = DockProgressView(frame: NSRect(origin: .zero, size: tile.size))
            view = made
            tile.contentView = made
            shown = -1
        }
        guard abs(fraction - shown) >= 0.01 || now.timeIntervalSince(shownAt) >= 1 else { return }
        view?.fraction = fraction
        shown = fraction
        shownAt = now
        tile.display()
    }

    /// The plain icon again (a no-op when no bar is shown).
    static func clear() {
        guard view != nil else { return }
        view = nil
        NSApp.dockTile.contentView = nil
        NSApp.dockTile.display()
    }

    /// "!" after a failed rebuild, nil to remove it (at the next start of work and when the game starts).
    static func badge(_ text: String?) {
        NSApp.dockTile.badgeLabel = text
    }
}

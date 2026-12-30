import AppKit
import SwiftUI

final class BoardPanel: NSPanel {
    var onEscape: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { onEscape?() }
}

enum BoardMetrics {
    static let size = CGSize(width: 980, height: 660)
    static let shadowPad: CGFloat = 30
}

/// The glass board that drops down from the island.
@MainActor
final class BoardController: NSObject, NSWindowDelegate {
    let panel: BoardPanel
    private let model: AppModel
    private var hideWork: DispatchWorkItem?
    private var releaseWork: DispatchWorkItem?
    private var host: NSHostingView<BoardView>?
    /// Reopening within this time is instant and keeps scroll positions; after it the views are freed.
    private static let keepAlive: TimeInterval = 15

    init(model: AppModel) {
        self.model = model
        let full = CGSize(width: BoardMetrics.size.width + BoardMetrics.shadowPad * 2,
                          height: BoardMetrics.size.height + BoardMetrics.shadowPad * 2)
        panel = BoardPanel(contentRect: NSRect(origin: .zero, size: full),
                           styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView], backing: .buffered, defer: true)
        super.init()
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.worksWhenModal = true
        panel.delegate = self
        panel.onEscape = { [weak self] in self?.escape() }
    }

    func show() {
        hideWork?.cancel()
        releaseWork?.cancel()
        position()
        if host == nil {
            let view = NSHostingView(rootView: BoardView(model: model))
            view.sizingOptions = []
            panel.contentView = view
            view.layoutSubtreeIfNeeded()   // settle in the hidden state so the drop-in animates
            host = view
        }
        panel.orderFrontRegardless()
        panel.makeKey()
        withAnimation(DB.spring) { model.boardShown = true }
    }

    func hide() {
        withAnimation(.smooth(duration: 0.22)) { model.boardShown = false }
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.model.boardShown else { return }
            self.panel.orderOut(nil)
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.26, execute: work)

        let release = DispatchWorkItem { [weak self] in self?.releaseViews() }
        releaseWork?.cancel()
        releaseWork = release
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.keepAlive, execute: release)
    }

    /// A hidden board would otherwise keep its views, charts and glass layers in memory and redraw them
    /// on every monitor sample. An open clip editor stays: its trim and filters live in the view.
    private func releaseViews() {
        guard !model.boardShown, model.editingClip == nil, host != nil else { return }
        host = nil
        panel.contentView = NSView()
        // The views go away with the current autorelease pool, so trim the heap on the next turn.
        DispatchQueue.main.async { Memory.trim() }
    }

    private func escape() {
        if model.editingClip != nil {
            withAnimation(DB.spring) { model.editingClip = nil }
        } else if model.focusedAgentID != nil {
            withAnimation(DB.spring) { model.focusedAgentID = nil }
        } else {
            hide()
        }
    }

    private func position() {
        guard let screen = model.island?.screen ?? NSScreen.screens.first else { return }
        let top = (model.island?.barBottomY ?? screen.visibleFrame.maxY) - 10 + BoardMetrics.shadowPad
        let f = panel.frame
        let x = screen.frame.midX - f.width / 2
        panel.setFrameOrigin(NSPoint(x: x.rounded(), y: (top - f.height).rounded()))
    }

    func windowDidResignKey(_ notification: Notification) {
        // Clicking anywhere else closes the board, unless pinned or a sheet/menu is up.
        guard !model.boardPinned, model.boardShown, panel.attachedSheet == nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self, !self.panel.isKeyWindow, self.model.boardShown, !self.model.boardPinned else { return }
            if NSApp.modalWindow != nil { return }
            self.hide()
        }
    }
}

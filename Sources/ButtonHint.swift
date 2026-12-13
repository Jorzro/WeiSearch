import AppKit
import SwiftUI

/// A help tag can extend beyond a 44-point search window without taking focus.
@MainActor private final class ButtonHint {
    static let shared = ButtonHint()
    private let panel = NSPanel(contentRect:.zero, styleMask:[.borderless,.nonactivatingPanel],
                                backing:.buffered, defer:false)
    private let caption = NSTextField(labelWithString:"")
    private weak var anchor: NSView?
    private var pending: DispatchWorkItem?
    private var mouseMonitor: Any?

    private init() {
        panel.title = "按钮提示"
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.transient,.ignoresCycle,.fullScreenAuxiliary]
        let plate = NSView()
        plate.wantsLayer = true
        plate.layer?.cornerRadius = 7
        plate.layer?.borderWidth = 0.75
        caption.font = .systemFont(ofSize:12,weight:.medium)
        plate.addSubview(caption)
        panel.contentView = plate
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching:[.leftMouseDown,.rightMouseDown,.otherMouseDown,.keyDown]) { event in
            ButtonHint.shared.dismiss()
            return event
        }
        NotificationCenter.default.addObserver(self,selector:#selector(dismiss),name:NSApplication.didResignActiveNotification,object:nil)
        NotificationCenter.default.addObserver(self,selector:#selector(parentLostKey(_:)),name:NSWindow.didResignKeyNotification,object:nil)
    }

    @objc private func parentLostKey(_ note:Notification) {
        if let host = note.object as? NSWindow, host === anchor?.window { dismiss() }
    }

    func enter(_ view: NSView, title: String, palette: SearchPalette) {
        let switching = panel.isVisible
        dismiss()
        anchor = view
        let item = DispatchWorkItem { [weak self,weak view] in
            guard let self, let view, self.anchor === view, let host = view.window, host.isVisible,
                  let screen = host.screen, !view.isHiddenOrHasHiddenAncestor else { return }
            let rect = host.convertToScreen(view.convert(view.bounds,to:nil))
            guard rect.contains(NSEvent.mouseLocation) else { return }
            self.panel.appearance = palette.appearance.windowAppearance
            self.panel.contentView?.layer?.backgroundColor = NSColor(palette.surface).cgColor
            self.panel.contentView?.layer?.borderColor = NSColor(palette.border).cgColor
            self.caption.textColor = NSColor(palette.ink)
            self.caption.stringValue = title
            let text = self.caption.intrinsicContentSize
            let size = NSSize(width:ceil(text.width)+18,height:ceil(text.height)+9)
            let visible = screen.visibleFrame
            let x = min(max(rect.midX-size.width/2,visible.minX+3),visible.maxX-size.width-3)
            let below = rect.minY-size.height-7
            let y = below >= visible.minY+3 ? below : rect.maxY+7
            self.panel.setFrame(NSRect(origin:NSPoint(x:x,y:y),size:size),display:false)
            self.caption.frame = NSRect(x:9,y:4,width:ceil(text.width),height:ceil(text.height))
            self.panel.level = host.level
            host.addChildWindow(self.panel,ordered:.above)
        }
        pending = item
        DispatchQueue.main.asyncAfter(deadline:.now() + (switching ? 0.025 : 0.10),execute:item)
    }

    func leave(_ view:NSView) {
        if anchor === view { dismiss() }
    }
    @objc func dismiss() {
        pending?.cancel()
        pending = nil
        anchor = nil
        panel.parent?.removeChildWindow(panel)
        if panel.isVisible { panel.orderOut(nil) }
    }
}

private struct HintArea: NSViewRepresentable {
    let title: String
    @Environment(\.searchPalette) private var palette
    final class Area: NSView {
        var title = ""
        var palette = SearchPalette(appearance: .dark, theme: .glacier)
        override init(frame:NSRect) {
            super.init(frame:frame)
            addTrackingArea(NSTrackingArea(rect:.zero,options:[.inVisibleRect,.activeAlways,.mouseEnteredAndExited],
                                           owner:self,userInfo:nil))
        }
        required init?(coder:NSCoder) { fatalError() }
        override func hitTest(_ point:NSPoint)->NSView? { nil }
        override func mouseEntered(with event:NSEvent) { ButtonHint.shared.enter(self, title: title, palette: palette) }
        override func mouseExited(with event:NSEvent) { ButtonHint.shared.leave(self) }
        override func viewWillMove(toWindow window:NSWindow?) {
            if self.window != nil && self.window !== window { ButtonHint.shared.leave(self) }
            super.viewWillMove(toWindow:window)
        }
    }
    func makeNSView(context:Context)->Area { Area(frame:.zero) }
    func updateNSView(_ view: Area, context: Context) {
        view.title = title
        view.palette = palette
    }
}

extension View {
    func buttonHint(_ title:String)->some View {
        background(HintArea(title:title).accessibilityHidden(true)).accessibilityHint(Text(title))
    }
}

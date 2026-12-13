import AppKit
import SwiftUI

/// The editors stay at their final sizes. A single moving outline reveals their
/// live layers, including when the two windows don't overlap on the screen.
@MainActor final class SearchTransition {
    private struct Flight {
        let start: CGRect
        let end: CGRect
        let velocity: CGRect
        let spring: Spring
        let began: CFTimeInterval

        func frame(at time: TimeInterval) -> CGRect {
            spring.value(fromValue: start, toValue: end, initialVelocity: velocity, time: time)
        }

        func speed(at time: TimeInterval) -> CGRect {
            spring.velocity(fromValue: start, toValue: end, initialVelocity: velocity, time: time)
        }
    }

    private let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
    private let glass = CAGradientLayer()
    private var flight: Flight?
    private var participants: [NSWindow] = []
    private var destination: NSWindow?
    private var completion: (() -> Void)?
    var isRunning: Bool { destination != nil }

    init() {
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.level = .floating
        panel.collectionBehavior = [.transient, .ignoresCycle, .moveToActiveSpace, .fullScreenAuxiliary, .canJoinAllApplications]
        panel.setAccessibilityElement(false)
        let canvas = NSView()
        canvas.wantsLayer = true
        panel.contentView = canvas
        glass.startPoint = CGPoint(x: 0, y: 1)
        glass.endPoint = CGPoint(x: 1, y: 0)
        glass.cornerCurve = .continuous
        glass.borderWidth = 1.2
        glass.shadowOffset = CGSize(width: 0, height: -4)
        glass.shadowOpacity = 0.18
        glass.shadowRadius = 10
        canvas.layer?.addSublayer(glass)
    }

    func move(from source: NSWindow, to target: NSWindow, orb: NSWindow, palette: SearchPalette,
              present: () -> Void, completion: @escaping () -> Void) {
        if target === destination { present(); return }
        guard source !== target, source.isVisible, source.isOnActiveSpace,
              let screen = source.screen, screen == target.screen,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            finish()
            present()
            if source !== target { source.orderOut(nil) }
            completion()
            return
        }

        // Suppress occlusion-driven changes before either window is ordered.
        destination = target
        self.completion = completion
        if participants.isEmpty { participants.append(source) }
        if !participants.contains(target) { participants.append(target) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for window in participants {
            window.ignoresMouseEvents = window !== target
            if let layer = window.contentView?.layer, layer.mask == nil {
                let mask = CALayer()
                mask.backgroundColor = NSColor.black.cgColor
                mask.cornerCurve = .continuous
                mask.frame = layer.bounds
                mask.opacity = window === source ? 1 : 0
                layer.mask = mask
            }
        }
        let now = CACurrentMediaTime()
        // Read the last composited geometry. AppKit can spend part of the first
        // frame activating a window, so the wall clock alone can run ahead.
        let live = glass.presentation()
        let visible = flight != nil && live?.bounds.isEmpty == false ? live : nil
        let start = visible.map { $0.frame.offsetBy(dx: panel.frame.minX, dy: panel.frame.minY) }
            ?? flight?.start ?? outline(source, orb)
        let begin = visible?.animation(forKey: "position")?.beginTime ?? 0
        let elapsed = max(0, now - (begin > 0 ? begin : flight?.began ?? now))
        let end = outline(target, orb)
        let expanding = end.width > start.width
        let large = max(start.height, end.height) > 180
        let pace = large ? (expanding ? 0.27 : 0.225) : (expanding ? 0.215 : 0.18)
        let path = Flight(start: start, end: end, velocity: visible == nil ? .zero : flight?.speed(at: elapsed) ?? .zero,
                          spring: Spring(duration: pace, bounce: 0), began: now)
        let initialGlass = visible?.opacity ?? 0
        flight = path

        // Sample once, then let Core Animation interpolate at the display's refresh
        // rate. Neither SwiftUI layout nor result rendering drives the animation.
        let duration = pace * 1.6
        let count = Int(ceil(duration * 120))
        var frames = (0..<count).map { path.frame(at: duration * Double($0) / Double(count)) }
        frames.append(end)
        let area = frames.reduce(start) { $0.union($1) }.insetBy(dx: -26, dy: -26).integral
        panel.setFrame(area, display: false)
        glass.colors = [NSColor(palette.wash).cgColor, NSColor(palette.surface).cgColor]
        glass.borderColor = NSColor(palette.rim).withAlphaComponent(0.76).cgColor
        if !panel.isVisible { panel.orderFrontRegardless() }

        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.flight?.began == now else { return }
                self.finish()
            }
        }
        animateOutline(glass, in: panel, frames: frames, duration: duration)
        fade(glass, [initialGlass, 0.94, 0.94, 0], times: [0, 0.16, 0.37, 0.72], duration: duration)
        for window in participants {
            guard let mask = window.contentView?.layer?.mask else { continue }
            // A second command can arrive before the first transaction is drawn.
            let prior = mask.animation(forKey: "opacity") as? CAKeyframeAnimation
            let alpha = mask.presentation()?.opacity ?? (prior?.values?.first as? NSNumber)?.floatValue ?? mask.opacity
            if window === orb {
                animateOrb(orb, appearing: target === orb, duration: duration)
            } else {
                animateOutline(mask, in: window, frames: frames, duration: duration)
            }
            // Let the outline clear the text before bringing in the new editor.
            if window === target {
                let delay = window === orb ? 0.39 : (expanding ? 0.33 : 0.23)
                fade(mask, [alpha, alpha, 1], times: [0, delay, 0.66], duration: duration)
            } else {
                fade(mask, [alpha, 0], times: [0, expanding ? 0.23 : 0.17], duration: duration)
            }
        }
        // Submit motion before AppKit activates and draws the destination. Give
        // the real editor focus in this same event, without waiting for a timer.
        CATransaction.commit()
        present()
    }

    private func animateOrb(_ window: NSWindow, appearing: Bool, duration: Double) {
        guard let layer = window.contentView?.layer else { return }
        let center = layer.bounds.midX
        let scale = min(0.76, 36 / layer.bounds.width)
        let shift = center * (1 - scale)
        var small = CATransform3DMakeScale(scale, scale, 1)
        small.m41 = shift
        small.m42 = shift
        let current = layer.animation(forKey: "sublayerTransform") == nil
            ? (appearing ? small : CATransform3DIdentity)
            : (layer.presentation() ?? layer).sublayerTransform
        let end = appearing ? CATransform3DIdentity : small
        let transforms = [current, current, end, end].map { NSValue(caTransform3D: $0) }
        animate(layer, "sublayerTransform", transforms, duration,
                appearing ? [0, 0.38, 0.68, 1] : [0, 0.01, 0.23, 1])
    }

    private func outline(_ window: NSWindow, _ orb: NSWindow) -> CGRect {
        let inset = window === orb ? window.frame.width * 0.055 : 0
        return window.frame.insetBy(dx: inset, dy: inset)
    }

    private func animateOutline(_ layer: CALayer, in window: NSWindow, frames: [CGRect], duration: Double) {
        let origin = window.frame.origin
        let positions = frames.map { CGPoint(x: $0.midX - origin.x, y: $0.midY - origin.y) }
        let sizes = frames.map { CGRect(origin: .zero, size: $0.size) }
        let radii = frames.map { rect in
            let roundness = min(1, max(0, (180 - rect.width) / 80))
            return 21 + (min(rect.width, rect.height) / 2 - 21) * roundness
        }
        layer.position = positions.last!
        layer.bounds = sizes.last!
        layer.cornerRadius = radii.last!
        animate(layer, "position", positions, duration)
        animate(layer, "bounds", sizes, duration)
        animate(layer, "cornerRadius", radii, duration)
    }

    private func fade(_ layer: CALayer, _ values: [Float], times: [Double], duration: Double) {
        layer.opacity = values.last!
        animate(layer, "opacity", values + [values.last!], duration, times + [1])
    }

    private func animate(_ layer: CALayer, _ key: String, _ values: [Any], _ duration: Double, _ times: [Double]? = nil) {
        let animation = CAKeyframeAnimation(keyPath: key)
        animation.values = values
        animation.keyTimes = times?.map { NSNumber(value: $0) }
        animation.duration = duration
        layer.add(animation, forKey: key)
    }

    func finish() {
        guard let target = destination else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        flight = nil
        for window in participants {
            if window !== target { window.orderOut(nil) }
            window.contentView?.layer?.removeAnimation(forKey: "sublayerTransform")
            window.contentView?.layer?.mask = nil
            window.ignoresMouseEvents = false
        }
        glass.removeAllAnimations()
        panel.orderOut(nil)
        CATransaction.commit()
        participants.removeAll()
        destination = nil
        let callback = completion
        completion = nil
        callback?()
    }
}

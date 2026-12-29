// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import QuartzCore

enum NotchAgentAnimationTests {
    private final class Window: NSWindow {
        var shown = true
        var exposed = true
        override var isVisible: Bool { shown }
        override var occlusionState: NSWindow.OcclusionState { exposed ? [.visible] : [] }
        func notifyVisibility() {
            NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: self)
        }
    }

    static func run(expect: (Bool, String) -> Void) {
        let window = Window(contentRect: CGRect(x: 0, y: 0, width: 40, height: 40),
                            styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let container = NSView(frame: window.frame)
        window.contentView = container
        let image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil)
        for pulse in [false, true] {
            let view = NotchAgentAnimationView(frame: CGRect(x: 0, y: 0, width: 20, height: 20))
            func configure(_ animates: Bool = true, tint: NSColor = .white) {
                if pulse { view.configurePulse(size: 6, tint: tint, animates: animates) }
                else { view.configureGlyph(image: image, size: 13, tint: tint, animates: animates) }
            }
            func animationCount(_ layer: CALayer? = nil) -> Int {
                guard let layer = layer ?? view.layer else { return 0 }
                return (layer.animationKeys() ?? []).count + (layer.sublayers ?? []).reduce(0) { $0 + animationCount($1) }
            }
            /// The artwork, the dot and the ring, in the order the view adds them.
            func moving() -> CALayer? { view.layer?.sublayers?[pulse ? 2 : 0] }
            /// The steps Core Animation plays for one property.
            func track(_ keyPath: String) -> CAKeyframeAnimation? {
                let motion = moving()?.animation(forKey: NotchAgentAnimationView.motionKey) as? CAAnimationGroup
                return motion?.animations?.lazy.compactMap { $0 as? CAKeyframeAnimation }.first { $0.keyPath == keyPath }
            }
            configure()
            expect(!view.isMoving, "unattached agent artwork does not animate")
            container.addSubview(view)
            expect(view.isMoving, "visible agent artwork starts its motion")
            let period = pulse ? 1.6 : 2.4
            let tracks = [track("transform.scale"), track("opacity")].compactMap { $0 }
            expect(animationCount() == 1 && tracks.count == 2, "one animation carries the motion")
            expect(tracks.allSatisfy { $0.calculationMode == .discrete && $0.preferredFrameRateRange.maximum <= 15
                       && Double($0.values?.count ?? .max) <= period * 15 + 0.5 && $0.duration == period },
                   "agent motion never asks the window server for more than fifteen steps a second")
            let started = view.motionStart
            configure(tint: .red)
            view.layout()
            expect(view.motionStart == started, "agent updates preserve the motion's phase")
            func look(_ step: Int) -> (scale: Double, opacity: Double) {
                (track("transform.scale")?.values?[step] as? Double ?? 0, track("opacity")?.values?[step] as? Double ?? -1)
            }
            let first = look(0), middle = look((track("opacity")?.values?.count ?? 0) / 2)
            expect(abs(first.scale - (pulse ? 1 : 0.84)) < 0.001 && abs(first.opacity - (pulse ? 0.6 : 0.7)) < 0.001,
                   "agent motion starts where the animation it replaces did")
            expect(middle.scale > first.scale + 0.1 && (pulse ? middle.opacity < first.opacity : middle.opacity > first.opacity),
                   "both scale and opacity change over the cycle")
            expect(view.hitTest(.zero) == nil && !view.isAccessibilityElement(),
                   "agent decorations do not intercept clicks or accessibility")
            configure(false)
            expect(!view.isMoving && animationCount() == 0 && moving()?.transform.m11 == 1
                       && moving()?.opacity == (pulse ? 0 : 1), "idle agents and Reduce Motion stop decorative motion")
            configure()
            window.exposed = false
            window.notifyVisibility()
            expect(!view.isMoving, "fully covered agent pages stop animation")
            window.exposed = true
            window.notifyVisibility()
            expect(view.isMoving, "uncovering agent pages restores animation")
            window.shown = false
            window.notifyVisibility()
            configure()
            expect(!view.isMoving, "closed Settings stay stopped across agent updates")
            window.shown = true
            window.notifyVisibility()
            expect(view.isMoving, "reopening Settings restores agent motion")
            container.isHidden = true
            expect(!view.isMoving, "hidden ancestors stop agent motion")
            container.isHidden = false
            expect(view.isMoving, "visible ancestors restore agent motion")
            view.removeFromSuperview()
            expect(!view.isMoving, "removing agent artwork ends its motion")
            container.addSubview(view)
            view.stop()
            window.notifyVisibility()
            expect(!view.isMoving, "dismantled agent artwork stays stopped")
            view.removeFromSuperview()
        }
        weak var released: NotchAgentAnimationView?
        autoreleasepool {
            let view = NotchAgentAnimationView(frame: .zero)
            released = view
            container.addSubview(view)
            view.removeFromSuperview()
        }
        expect(released == nil, "visibility observation does not retain discarded agent artwork")
    }
}

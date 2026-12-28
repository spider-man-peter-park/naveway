import AppKit
import QuartzCore

@MainActor
final class ProjectionPressFeedback {
    private let ring = CAShapeLayer()

    func play(on orb: NSView, reduceMotion: Bool) {
        clear()
        guard !reduceMotion, let surface = orb.layer, !surface.bounds.isEmpty else { return }
        ring.frame = surface.bounds
        ring.path = CGPath(ellipseIn: ring.bounds.insetBy(dx: 2, dy: 2), transform: nil)
        ring.lineWidth = 1.5
        ring.fillColor = nil
        ring.strokeColor = NSColor(srgbRed: 1, green: 0.85, blue: 0.48, alpha: 1).cgColor
        ring.opacity = 0
        surface.addSublayer(ring)
        let expand = CABasicAnimation(keyPath: "transform.scale")
        expand.fromValue = 0.56
        expand.toValue = 1
        expand.timingFunction = CAMediaTimingFunction(name: .easeOut)
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0, 0.92, 0]
        fade.keyTimes = [0, 0.18, 1]
        let pulse = CAAnimationGroup()
        pulse.duration = 0.36
        expand.duration = pulse.duration
        fade.duration = pulse.duration
        pulse.animations = [expand, fade]
        ring.add(pulse, forKey: "press")
    }

    func clear() {
        ring.removeAllAnimations()
        ring.removeFromSuperlayer()
    }
}

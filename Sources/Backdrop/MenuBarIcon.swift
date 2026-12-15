import AppKit

extension NSImage {
    /// The app icon reduced to one colour: a play button, faded below a wave.
    static let menuBar: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            // Same coordinates as the app icon (1024 px, y down), scaled so the button is 15 pt tall.
            let scale = 15.0 / 520
            func point(_ x: Double, _ y: Double) -> CGPoint {
                CGPoint(x: 3.5 + (x - 339.5) * scale, y: 1.5 + (772 - y) * scale)
            }
            let corners = [point(339.5, 252), point(797, 512), point(339.5, 772)]
            let play = CGMutablePath()
            play.move(to: point(339.5, 512))
            for (index, corner) in corners.enumerated() {
                play.addArc(tangent1End: corner, tangent2End: corners[(index + 1) % 3], radius: 52 * scale)
            }
            play.closeSubpath()

            let wave = CGMutablePath()
            let crests: [(Double, Double)] = [(60, 640), (300, 520), (590, 590), (840, 470), (980, 510)]
            wave.move(to: point(crests[0].0, crests[0].1))
            for (from, to) in zip(crests, crests.dropFirst()) {
                let middle = (from.0 + to.0) / 2
                wave.addCurve(to: point(to.0, to.1), control1: point(middle, from.1), control2: point(middle, to.1))
            }
            let water = wave.mutableCopy()!
            water.addLine(to: point(980, 1024))
            water.addLine(to: point(60, 1024))
            water.closeSubpath()

            context.addPath(play)
            context.fillPath()
            context.setBlendMode(.destinationOut)
            context.setFillColor(CGColor(gray: 0, alpha: 0.5))
            context.addPath(water)
            context.fillPath()
            // A clear gap keeps the two halves distinct at this size.
            context.addPath(wave)
            context.setLineWidth(1.5)
            context.setStrokeColor(.black)
            context.strokePath()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Backdrop"
        return image
    }()
}

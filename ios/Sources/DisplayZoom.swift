// SPDX-License-Identifier: GPL-2.0-or-later
import CoreGraphics

struct DisplayZoom {
    private(set) var scale: CGFloat = 1
    private var visibleOrigin = CGPoint.zero

    var isMagnified: Bool { scale > 1.001 }

    static func fittedRect(in bounds: CGRect, framebuffer: CGSize, fillsDisplay: Bool) -> CGRect {
        guard !fillsDisplay, bounds.width > 0, bounds.height > 0,
              framebuffer.width > 0, framebuffer.height > 0 else { return bounds }
        let fit = min(bounds.width / framebuffer.width, bounds.height / framebuffer.height)
        let size = CGSize(width: framebuffer.width * fit, height: framebuffer.height * fit)
        return CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                      width: size.width, height: size.height)
    }

    func picture(in base: CGRect) -> CGRect {
        let width = base.width * scale
        let height = base.height * scale
        return CGRect(x: base.minX - visibleOrigin.x * width, y: base.minY - visibleOrigin.y * height,
                      width: width, height: height)
    }

    func normalized(_ point: CGPoint, in base: CGRect) -> CGPoint {
        let image = picture(in: base)
        guard image.width > 0, image.height > 0 else { return CGPoint(x: 0.5, y: 0.5) }
        return CGPoint(x: min(max((point.x - image.minX) / image.width, 0), 1),
                       y: min(max((point.y - image.minY) / image.height, 0), 1))
    }

    mutating func magnify(by factor: CGFloat, at point: CGPoint, in base: CGRect) {
        let image = picture(in: base)
        guard factor.isFinite, factor > 0, image.width > 0, image.height > 0 else { return }
        let x = (point.x - image.minX) / image.width
        let y = (point.y - image.minY) / image.height
        scale = min(max(scale * factor, 1), 4)
        setOrigin(x: x - (point.x - base.minX) / (base.width * scale),
                  y: y - (point.y - base.minY) / (base.height * scale))
    }

    mutating func pan(by delta: CGPoint, in base: CGRect) {
        guard base.width > 0, base.height > 0 else { return }
        setOrigin(x: visibleOrigin.x - delta.x / (base.width * scale),
                  y: visibleOrigin.y - delta.y / (base.height * scale))
    }

    mutating func follow(_ point: CGPoint) {
        let range = 1 - 1 / scale
        setOrigin(x: point.x * range, y: point.y * range)
    }

    private mutating func setOrigin(x: CGFloat, y: CGFloat) {
        let limit = 1 - 1 / scale
        visibleOrigin = CGPoint(x: min(max(x, 0), limit), y: min(max(y, 0), limit))
    }
}

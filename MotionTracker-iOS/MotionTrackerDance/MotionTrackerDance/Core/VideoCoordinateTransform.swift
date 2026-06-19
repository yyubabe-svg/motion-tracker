import CoreGraphics
import Foundation

/// Converts between Vision normalized coordinates and the actual visible
/// video rectangle inside an aspect-fit player.
///
/// Vision:
/// - normalized range 0...1
/// - origin at bottom-left
///
/// SwiftUI/UIKit:
/// - physical points
/// - origin at top-left
///
/// The player may add letterboxing or pillarboxing. All transforms are built
/// from `displayRect`, which is the content rectangle after those black bars
/// have been removed.
enum VideoCoordinateTransform {
    static func aspectFitRect(videoSize: CGSize, in viewportSize: CGSize) -> CGRect {
        guard videoSize.width > 0,
              videoSize.height > 0,
              viewportSize.width > 0,
              viewportSize.height > 0 else {
            return CGRect(origin: .zero, size: viewportSize)
        }

        let scale = min(
            viewportSize.width / videoSize.width,
            viewportSize.height / videoSize.height
        )
        let renderedSize = CGSize(
            width: videoSize.width * scale,
            height: videoSize.height * scale
        )
        return CGRect(
            x: (viewportSize.width - renderedSize.width) / 2,
            y: (viewportSize.height - renderedSize.height) / 2,
            width: renderedSize.width,
            height: renderedSize.height
        )
    }

    /// Matrix for a Vision point `(x, y)`:
    ///
    /// ```
    /// viewX = display.minX + x * display.width
    /// viewY = display.minY + (1 - y) * display.height
    /// ```
    ///
    /// The negative `d` component flips Vision's upward Y axis. `ty` then
    /// translates the flipped coordinates into the visible video rectangle.
    static func visionToViewTransform(displayRect: CGRect) -> CGAffineTransform {
        CGAffineTransform(
            a: displayRect.width,
            b: 0,
            c: 0,
            d: -displayRect.height,
            tx: displayRect.minX,
            ty: displayRect.maxY
        )
    }

    static func visionRectToView(_ boundingBox: CGRect, displayRect: CGRect) -> CGRect {
        let mapped = boundingBox
            .applying(visionToViewTransform(displayRect: displayRect))
            .standardized
        return mapped.intersection(displayRect)
    }

    /// Converts a touch point back into Vision coordinates by inverting the
    /// exact matrix used for rendering. Touches in black-bar areas return nil,
    /// so letterboxing can never select a person accidentally.
    static func viewPointToVision(
        _ point: CGPoint,
        displayRect: CGRect
    ) -> CGPoint? {
        guard displayRect.width > 0,
              displayRect.height > 0,
              displayRect.contains(point) else {
            return nil
        }

        let inverse = visionToViewTransform(
            displayRect: displayRect
        ).inverted()
        let normalized = point.applying(inverse)
        guard (0...1).contains(normalized.x),
              (0...1).contains(normalized.y) else {
            return nil
        }
        return normalized
    }
}

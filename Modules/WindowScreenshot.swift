import CoreGraphics
import Foundation

enum WindowScreenshot {
    static func window(at cursor: CGPoint, from windows: [[String: Any]]) -> CGWindowID? {
        for entry in windows {
            guard let layer = entry[kCGWindowLayer as String] as? NSNumber, layer.intValue == 0,
                  let alpha = entry[kCGWindowAlpha as String] as? NSNumber, alpha.doubleValue > 0.01,
                  let bounds = entry[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds), frame.width >= 8, frame.height >= 8,
                  frame.contains(cursor),
                  let number = entry[kCGWindowNumber as String] as? NSNumber, number.uint32Value != kCGNullWindowID
            else { continue }
            return number.uint32Value
        }
        return nil
    }

    static func windowUnderCursor() -> CGWindowID? {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let cursor = CGEvent(source: nil)?.location,
              let windows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return nil }
        return window(at: cursor, from: windows)
    }
}

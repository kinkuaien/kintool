import CoreGraphics
import Foundation

struct ScrollingImage {
    enum Progress: Equatable {
        case firstFrame, unchanged, appended, reversed, unmatched, limit
    }

    enum Failure: LocalizedError {
        case invalidFrame, noImage

        var errorDescription: String? {
            switch self {
            case .invalidFrame: "请选择至少 80 点宽、60 点高的正文区域，或缩小过大的选区。"
            case .noImage: "没有可预览的截图。"
            }
        }
    }

    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let bitmap = CGBitmapInfo.byteOrder32Big.union(
        CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue)
    )
    private static let maximumPixels = 36_000_000
    private static let maximumHeight = 32_000
    private static let columns = 24
    private static let sampleRows = 40

    private(set) var height = 0
    private(set) var acceptedCount = 0
    private var width = 0
    private var frameHeight = 0
    private var pixels = Data()
    private var lastRows: [UInt8] = []

    mutating func add(_ image: CGImage) throws -> Progress {
        let newWidth = image.width
        let newHeight = image.height
        guard newWidth >= 80, newHeight >= 60, newWidth <= 16_000_000 / newHeight,
              width == 0 || (width == newWidth && frameHeight == newHeight),
              let frame = CGContext(data: nil, width: newWidth, height: newHeight, bitsPerComponent: 8,
                                    bytesPerRow: newWidth * 4, space: Self.colorSpace, bitmapInfo: Self.bitmap.rawValue),
              let bytes = frame.data?.assumingMemoryBound(to: UInt8.self) else { throw Failure.invalidFrame }
        frame.setBlendMode(.copy)
        frame.draw(image, in: CGRect(x: 0, y: 0, width: newWidth, height: newHeight))
        let rows = Self.summarizeRows(bytes, width: newWidth, height: newHeight)

        if width == 0 {
            width = newWidth
            frameHeight = newHeight
            height = newHeight
            pixels.append(bytes, count: newWidth * newHeight * 4)
            lastRows = rows
            acceptedCount = 1
            return .firstFrame
        }

        let offset: Int
        switch Self.match(previous: lastRows, incoming: rows, height: newHeight) {
        case .stationary: return .unchanged
        case .uncertain: return .unmatched
        case .shift(let value):
            guard value > 0 else { return .reversed }
            offset = value
        }

        let combined = height + offset
        guard combined <= Self.maximumHeight, width <= Self.maximumPixels / combined else { return .limit }
        pixels.append(bytes.advanced(by: (newHeight - offset) * width * 4), count: offset * width * 4)
        height = combined
        lastRows = rows
        acceptedCount += 1
        return .appended
    }

    func image() throws -> CGImage {
        guard height > 0, let provider = CGDataProvider(data: pixels as CFData),
              let output = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                   bytesPerRow: width * 4, space: Self.colorSpace, bitmapInfo: Self.bitmap,
                                   provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { throw Failure.noImage }
        return output
    }

    private static func summarizeRows(_ pixels: UnsafePointer<UInt8>, width: Int, height: Int) -> [UInt8] {
        let inset = max(2, width / 12)
        let span = width - inset * 2
        var rows = [UInt8](repeating: 0, count: height * columns)
        for row in 0..<height {
            let rowStart = row * width * 4
            for column in 0..<columns {
                let start = inset + column * span / columns
                let end = inset + (column + 1) * span / columns
                let step = max(1, (end - start) / 8)
                var total = 0
                var count = 0
                for x in stride(from: start, to: end, by: step) {
                    let pixel = rowStart + x * 4
                    let red = Int(pixels[pixel]) * 54
                    let green = Int(pixels[pixel + 1]) * 183
                    let blue = Int(pixels[pixel + 2]) * 19
                    total += (red + green + blue) >> 8
                    count += 1
                }
                rows[row * columns + column] = UInt8(total / count)
            }
        }
        return rows
    }

    private enum Match { case stationary, uncertain, shift(Int) }

    private struct Candidate {
        let shift: Int
        let error: Double
        let contrast: Int
    }

    private static func match(previous: [UInt8], incoming: [UInt8], height: Int) -> Match {
        let margin = min(8, height / 20)
        let greatestShift = height - max(40, height / 3) - margin * 2
        func evaluate(_ shift: Int) -> Candidate {
            let first = margin + max(0, shift)
            let available = height - abs(shift) - margin * 2
            var error = 0
            var darkest = 255
            var lightest = 0
            for sample in 0..<sampleRows {
                let oldY = first + sample * (available - 1) / (sampleRows - 1)
                let newY = oldY - shift
                for column in 0..<columns {
                    let old = Int(previous[oldY * columns + column])
                    let new = Int(incoming[newY * columns + column])
                    darkest = min(darkest, old)
                    lightest = max(lightest, old)
                    error += abs(old - new)
                }
            }
            return Candidate(shift: shift, error: Double(error) / Double(sampleRows * columns), contrast: lightest - darkest)
        }

        let still = evaluate(0)
        if still.error <= 0.35 { return .stationary }
        guard greatestShift > 0 else { return .uncertain }

        var matches: [Candidate] = []
        for shift in -greatestShift...greatestShift where shift != 0 {
            let candidate = evaluate(shift)
            if candidate.error <= 2.6 && candidate.contrast >= 18 { matches.append(candidate) }
        }
        guard let best = matches.min(by: { $0.error < $1.error }),
              best.error + 0.55 < still.error else { return .uncertain }
        let ambiguous = matches.contains { other in
            (abs(other.shift - best.shift) > 2 || other.shift.signum() != best.shift.signum())
                && other.error <= best.error + 0.45
        }
        return ambiguous ? .uncertain : .shift(best.shift)
    }
}

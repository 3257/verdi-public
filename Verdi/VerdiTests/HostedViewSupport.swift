import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Verdi

/// A hosted view in an off-screen window, drawn on demand.
///
/// The window closes when this is released, so a test keeps it for as long as it renders.
@MainActor
final class HostedWindow {
    private let window: NSWindow
    private let host: NSView

    init(_ host: NSView, size: CGSize, scheme: ColorScheme) {
        let appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        host.appearance = appearance
        self.host = host
        window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                          styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = appearance
        window.contentView = host
    }

    deinit {
        MainActor.assumeIsolated {
            window.contentView = nil
            window.close()
        }
    }

    /// Draws the window's content. Tests load everything a view reads before hosting it, so
    /// nothing waits on the view's own `.task` work: the first layout pass runs `onAppear`, and
    /// the second applies the state it set.
    func render() throws -> NSBitmapImageRep {
        host.layoutSubtreeIfNeeded()
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return bitmap
    }
}

extension NSBitmapImageRep {
    /// The left part of a render, in points; leaves out a column drawn in a material that
    /// offscreen drawing cannot capture, such as an inspector
    func leading(points width: CGFloat) throws -> NSBitmapImageRep {
        let scale = CGFloat(pixelsWide) / size.width
        let bounds = CGRect(x: 0, y: 0, width: width * scale, height: CGFloat(pixelsHigh))
        let image = try #require(cgImage?.cropping(to: bounds))
        let cropped = NSBitmapImageRep(cgImage: image)
        cropped.size = NSSize(width: width, height: size.height)
        return cropped
    }
}

extension View {
    /// Fixed colour scheme, locale and time zone, so a render does not depend on the machine
    func hostedForSnapshot(_ scheme: ColorScheme) -> some View {
        environment(\.colorScheme, scheme)
            .environment(\.locale, Locale(identifier: "en_US_POSIX"))
            .environment(\.timeZone, TimeZone(identifier: "UTC")!)
    }
}

/// Compares a render with its saved image for this macOS version, scale and time zone.
///
/// A machine without a matching baseline, such as a CI runner on another version or in another
/// time zone, writes its render for review and does not fail.
/// Set `VERDI_RECORD_SNAPSHOTS=1` to save renders as the new baselines.
@MainActor
enum ViewSnapshot {
    /// The golden checker's channel tolerance. Its 0.5% pixel limit would let a changed word pass
    /// on a full-window render, and renders on one machine are stable, so this allows 0.01%.
    private static let channelTolerance = 12
    private static let changedPixelLimit = 0.0001

    static func expectMatch(_ name: String, _ bitmap: NSBitmapImageRep,
                            sourceLocation: SourceLocation = #_sourceLocation) throws {
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        let key = environmentKey(for: bitmap)
        let baseline = baselineDirectory.appending(path: "\(name)@\(key).png")
        let output = URL(fileURLWithPath: "/private/tmp/verdi-snapshots")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

        if ProcessInfo.processInfo.environment["VERDI_RECORD_SNAPSHOTS"] == "1" {
            try FileManager.default.createDirectory(at: baselineDirectory, withIntermediateDirectories: true)
            try png.write(to: baseline)
            return
        }
        guard let saved = NSBitmapImageRep(data: (try? Data(contentsOf: baseline)) ?? Data()) else {
            try png.write(to: output.appending(path: "\(name)@\(key).png"))
            return
        }
        let changed = changedFraction(bitmap, saved)
        if changed > changedPixelLimit {
            try png.write(to: output.appending(path: "\(name)@\(key).actual.png"))
        }
        let percent = (changed * 100).formatted(.number.precision(.fractionLength(2)))
        #expect(changed <= changedPixelLimit,
                "\(name) differs from its baseline in \(percent)% of pixels; see \(output.path)",
                sourceLocation: sourceLocation)
    }

    private static var baselineDirectory: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Snapshots")
    }

    /// Fonts differ by macOS version, pixels by scale, and some dates are formatted in the
    /// machine's time zone outside SwiftUI's environment
    private static func environmentKey(for bitmap: NSBitmapImageRep) -> String {
        let scale = Int((CGFloat(bitmap.pixelsWide) / bitmap.size.width).rounded())
        let zone = TimeZone.current.identifier.replacing("/", with: "-")
        return "macos\(ProcessInfo.processInfo.operatingSystemVersion.majorVersion)-\(scale)x-\(zone)"
    }

    /// 1 when the sizes differ
    private static func changedFraction(_ lhs: NSBitmapImageRep, _ rhs: NSBitmapImageRep) -> Double {
        guard let actual = rgba(lhs), let saved = rgba(rhs), actual.count == saved.count, !actual.isEmpty else {
            return 1
        }
        var changed = 0
        actual.withUnsafeBufferPointer { actual in
            saved.withUnsafeBufferPointer { saved in
                for pixel in stride(from: 0, to: actual.count, by: 4) {
                    for channel in pixel..<pixel + 4
                    where abs(Int(actual[channel]) - Int(saved[channel])) > channelTolerance {
                        changed += 1
                        break
                    }
                }
            }
        }
        return Double(changed) / Double(actual.count / 4)
    }

    /// 8-bit sRGB bytes, so renders saved in different pixel formats compare channel by channel
    private static func rgba(_ rep: NSBitmapImageRep) -> [UInt8]? {
        guard let image = rep.cgImage, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height,
                                          bitsPerComponent: 8, bytesPerRow: image.width * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        return drawn ? bytes : nil
    }
}

/// Accessed only by its MainActor-owned store.
final class HostedMemoryStorage: StorageProvider, @unchecked Sendable {
    private var data: Data?
    func load() throws -> Data? { data }
    func save(_ data: Data) throws { self.data = data }
}

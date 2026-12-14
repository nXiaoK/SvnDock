import AppKit
import CoreGraphics
import Darwin
import SwiftUI

/// Captures only this process's own offscreen windows without activating it.
@MainActor
public final class WindowSnapshot {
    public nonisolated static var testDarkModes: [Bool] {
        switch ProcessInfo.processInfo.environment["SVNDOCK_TEST_APPEARANCE"] {
        case "light": [false]
        case "dark": [true]
        default: [false, true]
        }
    }

    public enum Appearance: String, CaseIterable {
        case light, dark

        fileprivate func name(increasedContrast: Bool) -> NSAppearance.Name {
            switch (self, increasedContrast) {
            case (.light, false): .aqua
            case (.dark, false): .darkAqua
            case (.light, true): .accessibilityHighContrastAqua
            case (.dark, true): .accessibilityHighContrastDarkAqua
            }
        }
    }

    public enum Scrollers {
        case overlay, always

        fileprivate var preference: String { self == .always ? "Always" : "WhenScrolling" }
        fileprivate var style: NSScroller.Style { self == .always ? .legacy : .overlay }
    }

    public enum CaptureError: Error {
        case missingWindowServerSymbol
        case displayUnavailable
        case displayRefreshTimedOut(snapshot: String, appearance: String)
        case windowImageUnavailable
        case attachedSheetUnavailable
        case invalidImageSize(width: Int, height: Int)
        case pngEncodingFailed
    }

    private final class OffscreenWindow: NSWindow {
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    }

    @MainActor
    private final class DisplayRefresh: NSObject {
        let ticks = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))

        @objc func didRefresh(_ link: CADisplayLink) {
            link.isPaused = true
            ticks.continuation.yield(())
        }
    }

    public let window: NSWindow
    private let appearance: Appearance
    private let scrollers: Scrollers

    public convenience init(_ content: some View, appearance: Appearance, size: NSSize = .init(width: 1440, height: 900),
                            orderForCapture: Bool = true, scrollers: Scrollers = .overlay, increasedContrast: Bool = false) {
        self.init(appearance: appearance, size: size, orderForCapture: orderForCapture, scrollers: scrollers,
                  increasedContrast: increasedContrast) {
            let hosting = NSHostingController(rootView: content)
            hosting.sceneBridgingOptions = [.toolbars, .title]
            return hosting
        }
    }

    public convenience init(nativeContent: NSView, appearance: Appearance,
                            size: NSSize = .init(width: 1440, height: 900)) {
        self.init(appearance: appearance, size: size, orderForCapture: false, scrollers: .overlay, increasedContrast: false) {
            let controller = NSViewController()
            controller.view = nativeContent
            return controller
        }
    }

    private init(appearance: Appearance, size: NSSize, orderForCapture: Bool,
                 scrollers: Scrollers, increasedContrast: Bool,
                 makeContent: () -> NSViewController) {
        // Machines without a trackpad reserve room for legacy scrollers. Keep layouts comparable across hosts.
        UserDefaults.standard.setVolatileDomain(["AppleShowScrollBars": scrollers.preference], forName: UserDefaults.argumentDomain)
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        // Only capture windows are ordered. Unordered native-layout tests
        // can use regular screen coordinates without showing a window.
        let origin = orderForCapture ? NSPoint(x: -30_000, y: -30_000) : .zero
        let frame = NSRect(origin: origin, size: size)
        // A fixed-size benchmark doesn't need AppKit to update system drag
        // regions for the invisible window. Resize tests can enable them later.
        var style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable]
        if orderForCapture { style.insert(.resizable) }
        let window = OffscreenWindow(contentRect: frame, styleMask: style,
                                     backing: .buffered, defer: !orderForCapture)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        let appearanceName = appearance.name(increasedContrast: increasedContrast)
        window.appearance = NSAppearance(named: appearanceName)
        window.toolbarStyle = .unified
        window.contentViewController = makeContent()
        window.contentView?.appearance = NSAppearance(named: appearanceName)
        window.setFrame(frame, display: orderForCapture)
        if orderForCapture { window.orderFront(nil) }
        self.window = window
        self.appearance = appearance
        self.scrollers = scrollers
    }

    public func close() { window.close() }

    public func layoutContent() async {
        // Let SwiftUI bridge scene metadata and commit the view on the next main run-loop turn.
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        window.contentView?.layoutSubtreeIfNeeded()
        // AppKit may have cached the scroller style before the host started.
        if let content = window.contentView, NSScroller.preferredScrollerStyle != scrollers.style {
            let mismatched = content.descendants(of: NSScrollView.self).filter { $0.scrollerStyle != scrollers.style }
            for scroll in mismatched {
                scroll.scrollerStyle = scrollers.style
                scroll.superview?.needsLayout = true
            }
            if !mismatched.isEmpty { content.layoutSubtreeIfNeeded() }
        }
    }

    public func layout() async {
        await layoutForCapture(window)
    }

    public func displayAttachedSheet() async throws -> NSWindow {
        _ = try await captureAfterLayout(window)
        return try await captureAttachedSheet().window
    }

    private func layoutForCapture(_ captured: NSWindow) async {
        await layoutContent()
        if captured !== window { captured.contentView?.layoutSubtreeIfNeeded() }
        captured.displayIfNeeded()
        CATransaction.flush()
    }

    @discardableResult
    public func save(_ name: String, milestone: String = "M1", includingSheet: Bool = false) async throws -> URL {
        let fitted: CGImage
        do {
            let base = try await captureAfterLayout(window)
            fitted = if includingSheet { try await imageIncludingSheet(base) } else { base }
        } catch EventWaitError.timedOut {
            throw CaptureError.displayRefreshTimedOut(snapshot: name, appearance: appearance.rawValue)
        }
        guard let data = NSBitmapImageRep(cgImage: fitted).representation(using: .png, properties: [:]) else {
            throw CaptureError.pngEncodingFailed
        }
        let directory = Sandbox.repositoryRoot.appendingPathComponent(".build/snapshots/" + milestone, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent(name + "-" + appearance.rawValue + ".png")
        try data.write(to: file, options: .atomic)
        return file
    }

    private func captureAfterLayout(_ captured: NSWindow) async throws -> CGImage {
        // A main-queue turn can finish before WindowServer presents the new frame.
        // Observe the display directly because the captured window is offscreen.
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { throw CaptureError.displayUnavailable }
        let refresh = DisplayRefresh()
        let link = screen.displayLink(target: refresh, selector: #selector(DisplayRefresh.didRefresh(_:)))
        link.isPaused = true
        link.add(to: .main, forMode: .common)
        defer { link.invalidate() }
        for _ in 0..<60 {
            await layoutForCapture(captured)
            link.isPaused = false
            try await firstEvent(in: refresh.ticks.stream)
            do {
                let image = try image(of: captured)
                if captured !== window || Self.coversFrame(image) { return image }
            } catch CaptureError.invalidImageSize(_, _), CaptureError.windowImageUnavailable {
                // WindowServer may still have the old backing image or no frame during a transition.
            }
        }
        return try image(of: captured)
    }

    /// Checks that the tint is uniform and ends at the leading edge of the content it spans.
    public func bannerDefects(above list: NSView, in png: URL? = nil, gap: CGFloat = 0) throws -> [String] {
        let bitmap: NSBitmapImageRep
        if let png {
            guard let saved = NSBitmapImageRep(data: try Data(contentsOf: png)) else { throw CaptureError.pngEncodingFailed }
            bitmap = saved
        } else {
            bitmap = NSBitmapImageRep(cgImage: try image(of: window))
        }
        let scale = window.backingScaleFactor
        let column = list.convert(list.bounds, to: nil)
        let row = Int((window.frame.height - column.maxY - gap - 4) * scale)
        func colour(_ x: CGFloat, _ y: Int) -> [Int] {
            var samples = [Int](repeating: 0, count: bitmap.samplesPerPixel)
            bitmap.getPixel(&samples, atX: Int(x * scale), y: y)
            return samples
        }
        func matches(_ first: [Int], _ second: [Int]) -> Bool {
            zip(first, second).allSatisfy { abs($0 - $1) <= 3 }
        }
        let tint = colour(column.midX, row)
        let margin = colour(3, row)
        let background = colour(3, row + Int(200 * scale))
        var defects: [String] = []
        if margin.last == 0 { defects.append("the capture does not fill the window frame") }
        if matches(tint, background) { defects.append("the banner is not tinted") }
        if column.minX > 3, !matches(margin, background) { defects.append("the tint reaches the window margin") }
        if !stride(from: column.minX + 2, to: column.maxX - 2, by: 1 / scale).allSatisfy({ matches(colour($0, row), tint) }) {
            defects.append("the tint is interrupted inside the column")
        }
        return defects
    }

    private static func coversFrame(_ image: CGImage) -> Bool {
        let bitmap = NSBitmapImageRep(cgImage: image)
        let (width, height) = (bitmap.pixelsWide, bitmap.pixelsHigh)
        return [(width / 2, 2), (width / 2, height - 3), (2, height / 2), (width - 3, height / 2)].allSatisfy { x, y in
            bitmap.colorAt(x: x, y: y)?.alphaComponent == 1
        }
    }

    private func image(of captured: NSWindow) throws -> CGImage {
        typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        // The symbol is still exported on macOS 26, despite removal from the SDK headers.
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else {
            throw CaptureError.missingWindowServerSymbol
        }
        let create = unsafeBitCast(symbol, to: CreateImage.self)
        guard let image = create(.null, 8, CGWindowID(captured.windowNumber), 1)?.takeRetainedValue() else {
            throw CaptureError.windowImageUnavailable
        }
        return try fittedToWindow(image, captured)
    }

    private func captureAttachedSheet() async throws -> (window: NSWindow, image: CGImage) {
        guard let sheet = window.attachedSheet, sheet.isVisible else { throw CaptureError.attachedSheetUnavailable }
        return (sheet, try await captureAfterLayout(sheet))
    }

    private func imageIncludingSheet(_ base: CGImage) async throws -> CGImage {
        let (sheet, overlay) = try await captureAttachedSheet()
        guard let context = makeContext(width: base.width, height: base.height) else { throw CaptureError.pngEncodingFailed }
        context.draw(base, in: CGRect(x: 0, y: 0, width: base.width, height: base.height))
        let scale = window.backingScaleFactor
        context.draw(overlay, in: CGRect(x: (sheet.frame.minX - window.frame.minX) * scale,
                                         y: (sheet.frame.minY - window.frame.minY) * scale,
                                         width: CGFloat(overlay.width), height: CGFloat(overlay.height)))
        guard let composed = context.makeImage() else { throw CaptureError.pngEncodingFailed }
        return composed
    }

    private func fittedToWindow(_ image: CGImage, _ captured: NSWindow) throws -> CGImage {
        let scale = captured.backingScaleFactor
        let width = Int(captured.frame.width * scale)
        let height = Int(captured.frame.height * scale)
        if image.width == width, image.height == height { return image }

        // The macOS 26 shadowless capture can differ from the logical frame
        // by a small transparent border. Fit that margin without resampling.
        guard abs(width - image.width) <= Int(32 * scale),
              abs(height - image.height) <= Int(32 * scale),
              let context = makeContext(width: width, height: height) else {
            throw CaptureError.invalidImageSize(width: image.width, height: image.height)
        }
        context.draw(image, in: CGRect(x: (width - image.width) / 2, y: (height - image.height) / 2,
                                      width: image.width, height: image.height))
        guard let fitted = context.makeImage() else { throw CaptureError.pngEncodingFailed }
        return fitted
    }

    private func makeContext(width: Int, height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }
}

@MainActor
public extension NSView {
    func descendants<View: NSView>(of type: View.Type) -> [View] {
        subviews.flatMap { child in
            ((child as? View).map { [$0] } ?? []) + child.descendants(of: type)
        }
    }
}

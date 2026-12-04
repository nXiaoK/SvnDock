import AppKit
import SwiftUI

struct PaneHeader<Trailing: View>: View {
    @Environment(\.svndockTheme) private var theme
    enum Kind { case pane, file }

    let title: String
    var subtitle: String?
    var kind: Kind
    var symbol: String?
    @ViewBuilder var trailing: () -> Trailing

    init(_ title: String, subtitle: String? = nil, kind: Kind = .pane, symbol: String? = nil,
         @ViewBuilder trailing: @escaping () -> Trailing) {
        self.title = title
        self.subtitle = subtitle
        self.kind = kind
        self.symbol = symbol
        self.trailing = trailing
    }

    var body: some View {
        HStack(spacing: DesignMetrics.small) {
            if let symbol { Image(systemName: symbol).foregroundStyle(.secondary).accessibilityHidden(true) }
            Text(title).font(DesignType.paneTitle).lineLimit(1)
                .accessibilityAddTraits(.isHeader)
                .layoutPriority(1)
            if let subtitle {
                Text(subtitle)
                    .font(DesignType.secondary)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            Spacer(minLength: 0)
            trailing()
        }
        .padding(.horizontal, DesignMetrics.normal)
        .frame(height: kind == .pane ? DesignMetrics.toolbarHeight : DesignMetrics.fileHeaderHeight)
        .background(theme.canvas)
        .overlay(alignment: .bottom) { Rectangle().fill(theme.line).frame(height: 1) }
    }
}

struct EmptyState: View {
    let title: String
    var symbol: String
    var description: String?
    var actionTitle: String?
    var action: (() -> Void)?
    var secondaryAction: FileRowAction?

    init(_ title: String, symbol: String, description: String? = nil,
         actionTitle: String? = nil, action: (() -> Void)? = nil, secondaryAction: FileRowAction? = nil) {
        self.title = title
        self.symbol = symbol
        self.description = description
        self.actionTitle = actionTitle
        self.action = action
        self.secondaryAction = secondaryAction
    }

    var body: some View {
        VStack(spacing: DesignMetrics.small) {
            Image(systemName: symbol)
                .font(.system(size: DesignMetrics.emptyIconSize))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(title)
                .font(DesignType.windowTitle)
                .accessibilityAddTraits(.isHeader)
            if let description {
                Text(description).font(DesignType.body).foregroundStyle(.secondary)
            }
            if let actionTitle, let action {
                HStack(spacing: DesignMetrics.small) {
                    Button(actionTitle, action: action)
                    if let secondaryAction { Button(secondaryAction.title, action: secondaryAction.perform) }
                }
            }
        }
        .multilineTextAlignment(.center)
        .padding(DesignMetrics.large)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct Banner: View {
    @Environment(\.svndockTheme) private var theme
    enum Kind {
        case info, warning, error

        var symbol: String {
            switch self {
            case .info: "info.circle"
            case .warning: "exclamationmark.triangle"
            case .error: "exclamationmark.octagon"
            }
        }

        var title: String {
            switch self {
            case .info: "信息"
            case .warning: "提示"
            case .error: "错误"
            }
        }
    }

    let kind: Kind
    let message: String
    var compactMessage: String?
    var actionTitle: String?
    var action: (() -> Void)?
    var actionEnabled: Bool
    var tintsBackground: Bool
    var symbol: String?
    var secondaryAction: FileRowAction?

    @Environment(\.colorScheme) private var appearance
    @UsesIncreasedContrast private var increasedContrast

    init(_ kind: Kind, _ message: String, compactMessage: String? = nil,
         actionTitle: String? = nil, action: (() -> Void)? = nil, actionEnabled: Bool = true,
         tintsBackground: Bool = true, symbol: String? = nil, secondaryAction: FileRowAction? = nil) {
        self.kind = kind
        self.message = message
        self.compactMessage = compactMessage
        self.actionTitle = actionTitle
        self.action = action
        self.actionEnabled = actionEnabled
        self.tintsBackground = tintsBackground
        self.symbol = symbol
        self.secondaryAction = secondaryAction
    }

    var body: some View {
        HStack(spacing: DesignMetrics.small) {
            Image(systemName: symbol ?? kind.symbol).foregroundStyle(iconColor)
                .accessibilityLabel(kind.title)
            ViewThatFits(in: .horizontal) {
                Text(message).fixedSize(horizontal: true, vertical: false)
                Text(compactMessage ?? message).truncationMode(.tail)
            }
            .help(message)
            Spacer(minLength: 0)
            if let secondaryAction {
                Button(secondaryAction.title, action: secondaryAction.perform).buttonStyle(.themedLink).fixedSize()
            }
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.themedLink)
                    .fixedSize()
                    .disabled(!actionEnabled)
            }
        }
        .font(DesignType.toolbar)
        .lineLimit(1)
        .padding(.horizontal, DesignMetrics.normal)
        .padding(.vertical, DesignMetrics.small)
        .background(tintsBackground ? background : .clear, ignoresSafeAreaEdges: [])
        .overlay(alignment: .bottom) { if tintsBackground { Divider() } }
    }

    private var background: Color {
        let dark = appearance == .dark
        let increased = increasedContrast
        switch kind {
        case .info: return DesignColor.comparison(.automatic, dark: dark, increased: increased)
        case .warning: return DesignColor.comparison(.conflict, dark: dark, increased: increased)
        case .error: return DesignColor.badge(.deleted, dark: dark, increased: increased).background
        }
    }

    private var iconColor: Color {
        switch kind {
        case .info: theme.accent
        case .warning: DesignColor.badge(.modified, dark: appearance == .dark, increased: increasedContrast).foreground
        case .error: DesignColor.badge(.deleted, dark: appearance == .dark, increased: increasedContrast).foreground
        }
    }
}

struct Footer: View {
    @Environment(\.svndockTheme) private var theme
    var left: [String]
    var right: [String] = []

    var body: some View {
        HStack(spacing: 0) {
            side(left)
            if !right.isEmpty {
                Divider()
                side(right)
            }
        }
        .font(DesignType.secondary.monospacedDigit())
        .foregroundStyle(.secondary)
        .frame(height: DesignMetrics.footerHeight)
        .background(theme.paneChrome)
        .overlay(alignment: .top) { Rectangle().fill(theme.line).frame(height: 1) }
    }

    private func side(_ items: [String]) -> some View {
        HStack(spacing: DesignMetrics.small) {
            ForEach(items.indices, id: \.self) { Text(items[$0]) }
            Spacer(minLength: 0)
        }
        .lineLimit(1)
        .padding(.horizontal, DesignMetrics.normal)
        .frame(maxWidth: .infinity)
    }
}

struct VerticalResizeHandle: NSViewRepresentable {
    var currentValue: () -> CGFloat
    var onDrag: (_ startValue: CGFloat, _ deltaDown: CGFloat) -> Void
    var onEnd: ((_ startValue: CGFloat, _ deltaDown: CGFloat) -> Void)?
    var onReset: (() -> Void)?

    func makeNSView(context: Context) -> VerticalResizeHandleView {
        let view = VerticalResizeHandleView()
        update(view)
        return view
    }

    func updateNSView(_ view: VerticalResizeHandleView, context: Context) {
        update(view)
    }

    private func update(_ view: VerticalResizeHandleView) {
        view.currentValue = currentValue
        view.onDrag = onDrag
        view.onEnd = onEnd
        view.onReset = onReset
    }
}

final class VerticalResizeHandleView: NSView {
    var currentValue: (() -> CGFloat)?
    var onDrag: ((CGFloat, CGFloat) -> Void)?
    var onEnd: ((CGFloat, CGFloat) -> Void)?
    var onReset: (() -> Void)?
    private var isHovered = false
    private var isDragging = false

    override var acceptsFirstResponder: Bool { false }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .resizeUpDown)
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let width = DesignMetrics.composerGrabberWidth
        let height = DesignMetrics.composerGrabberHeight
        let rect = NSRect(
            x: (bounds.width - width) / 2,
            y: (bounds.height - height) / 2,
            width: width,
            height: height
        )
        let alpha: CGFloat = isDragging ? 0.65 : (isHovered ? 0.48 : 0.28)
        NSColor.secondaryLabelColor.withAlphaComponent(alpha).setFill()
        NSBezierPath(roundedRect: rect, xRadius: height / 2, yRadius: height / 2).fill()
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2, let onReset {
            onReset()
            return
        }
        guard let window else { return }
        let startScreenY = NSEvent.mouseLocation.y
        let startValue = currentValue?() ?? 0
        var lastDelta: CGFloat = 0
        isDragging = true
        needsDisplay = true
        NSCursor.resizeUpDown.push()
        defer {
            NSCursor.pop()
            isDragging = false
            needsDisplay = true
        }
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if next.type == .leftMouseUp { break }
            lastDelta = startScreenY - NSEvent.mouseLocation.y
            onDrag?(startValue, lastDelta)
        }
        onEnd?(startValue, lastDelta)
    }
}

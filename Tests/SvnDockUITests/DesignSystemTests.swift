import AppKit
import SwiftUI
@testable import SvnDockUI
import TestSupport
import Testing

@MainActor
@Suite("Design system snapshots")
struct DesignSystemTests {
    @Test func components() async throws {
        #expect(DesignMetrics.fileRowHeight == 26)
        #expect(DesignMetrics.sectionHeight == 28)
        #expect(DesignMetrics.badgeSize == 16)
        #expect(DesignMetrics.toolbarHeight == 34)
        #expect(DesignMetrics.footerHeight == 22)

        for appearance in WindowSnapshot.Appearance.allCases {
            let snapshot = WindowSnapshot(ComponentsGallery(), appearance: appearance)
            defer { snapshot.close() }
            try await snapshot.save("components")
            #expect(snapshot.window.frame.size == NSSize(width: 1440, height: 900))
            let content = try #require(snapshot.window.contentView)
            #expect(!content.hasAmbiguousLayout)
            let checkboxes = content.descendants(of: NSButton.self)
                .filter { $0.accessibilityLabel() == "纳入提交" }
            #expect(checkboxes.count == 5)
            #expect(checkboxes.allSatisfy { !$0.isEnabled })
            #expect(checkboxes.filter { $0.state == .on }.count == 2)
            #expect(checkboxes.filter { $0.state == .mixed }.count == 1)
        }
    }
}

private struct ComponentsGallery: View {
    @State private var ignoreEndings = true
    @State private var ignoreWhitespace = false
    @State private var compareSideBySide = true
    @State private var message = "整理示例文件"

    var body: some View {
        VStack(alignment: .leading, spacing: DesignMetrics.large) {
            Text("界面组件").font(DesignType.windowTitle)
            HStack(alignment: .top, spacing: DesignMetrics.large) {
                changes
                    .frame(width: DesignMetrics.contentIdeal)
                comparison.frame(maxWidth: .infinity)
            }
            HStack(spacing: DesignMetrics.normal) {
                ForEach(StatusBadge.Kind.allCases, id: \.self) { StatusBadge($0) }
                CountPill(.count(5))
                CountPill(.conflict(2))
                CountPill(.incoming(3))
                CountPill(.count(0))
                CountPill(.unread)
                CountPill(.working)
            }
            Spacer(minLength: 0)
        }
        .padding(DesignMetrics.large)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DesignTheme.native.canvas)
    }

    private var changes: some View {
        VStack(spacing: 0) {
            PaneHeader("变更", subtitle: "3 个实际变更") {
                DesignIcon("ellipsis", label: "视图选项")
            }
            section("变更", count: 3, expanded: true, check: .mixed)
            VStack(spacing: 0) {
                FileRow(name: "ExampleService.swift", directory: "Sources/Example/Service", status: .modified,
                        check: .checked, statistics: .init(added: 4, deleted: 3))
                FileRow(name: "settings.json", directory: "Resources/Configuration", status: .added,
                        check: .checked, statistics: .init(added: 86, deleted: 0))
                FileRow(name: "old.txt", directory: "Resources", status: .deleted, check: .unchecked)
            }
            .padding(.horizontal, DesignMetrics.normal)
            section("仅换行符不同", count: 1_970, expanded: false, check: .unchecked, note: "默认不提交")
            EmptyState("没有匹配的文件", symbol: "magnifyingglass", actionTitle: "清除筛选", action: {})
                .frame(minHeight: DesignMetrics.emptyExampleHeight)
            CommitComposer(message: $message, checkedCount: 2, commit: {})
        }
        .clipShape(.rect(cornerRadius: DesignMetrics.cardRadius))
        .overlay(RoundedRectangle(cornerRadius: DesignMetrics.cardRadius).strokeBorder(DesignColor.separator))
    }

    private func section(_ title: String, count: Int, expanded: Bool,
                         check: CheckState, note: String? = nil) -> some View {
        HStack(spacing: DesignMetrics.tight) {
            Image(systemName: expanded ? "chevron.down" : "chevron.right")
                .font(DesignType.secondary)
                .foregroundStyle(.secondary)
            SectionHeader(title, count: count, check: check, note: note)
        }
        .padding(.horizontal, DesignMetrics.normal)
        .background(DesignTheme.native.paneChrome)
        .overlay(alignment: .bottom) { Divider() }
    }

    private var comparison: some View {
        VStack(spacing: 0) {
            PaneHeader("ExampleService.swift", subtitle: "Sources/Example/Service", kind: .file) {
                StatusBadge(.modified)
            }
            CompareToolbar(sideBySide: $compareSideBySide, ignoreEndings: $ignoreEndings,
                           ignoreWhitespace: $ignoreWhitespace, position: "更改 1 / 3",
                           statistics: .init(added: 4, deleted: 3), previous: {}, next: {}) {
                Button("复制补丁") {}
            }
            Banner(.info, "此文件的换行符与仓库不同（CRLF → LF），已忽略。",
                   actionTitle: "显示换行符差异", action: {})
            Banner(.warning, "文件过大", actionTitle: "仍然加载", action: {})
            Banner(.error, "无法读取文件")
            EmptyState("选择文件以查看差异", symbol: "doc.text.magnifyingglass")
                .frame(minHeight: DesignMetrics.emptyExampleHeight)
            Footer(left: ["UTF-8", "CRLF", "163 行"], right: ["UTF-8", "LF", "164 行"])
        }
        .clipShape(.rect(cornerRadius: DesignMetrics.cardRadius))
        .overlay(RoundedRectangle(cornerRadius: DesignMetrics.cardRadius).strokeBorder(DesignColor.separator))
    }
}

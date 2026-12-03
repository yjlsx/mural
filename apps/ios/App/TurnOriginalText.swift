import SwiftUI

struct TurnOriginalText: View {
    let text: String
    let onExpand: () -> Void
    @State private var expanded = false
    @State private var visibleHeight: CGFloat = 0
    @State private var fullHeight: CGFloat = 0
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var needsOverflowMeasurement: Bool {
        expanded || dynamicTypeSize.isAccessibilitySize || text.contains("\n") || text.count > 24
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if expanded || (visibleHeight > 0 && fullHeight > visibleHeight + 1) {
                Button {
                    if !expanded { onExpand() }
                    expanded.toggle()
                } label: {
                    Label(expanded ? "收起原文" : "展开原文", systemImage: expanded ? "chevron.up" : "chevron.down")
                        .font(.footnote.weight(.semibold)).frame(minHeight: 44)
                }
                .buttonStyle(.borderless)
                .accessibilityHint(expanded ? "只显示前两行" : "显示完整原文并暂停跟随最新字幕")
                .accessibilityIdentifier("toggle-original")
            }
            if needsOverflowMeasurement {
                original.lineLimit(expanded ? nil : 2)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { if !expanded { visibleHeight = $0 } }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("original-text")
                    .background(alignment: .topLeading) {
                        original.fixedSize(horizontal: false, vertical: true)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
                            .hidden().accessibilityHidden(true).allowsHitTesting(false)
                    }
            } else {
                original.lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("original-text")
            }
        }
    }

    private var original: some View {
        Text(verbatim: text)
            .font(.subheadline)
            .foregroundStyle(MuralColor.secondary)
            .lineSpacing(2)
    }
}

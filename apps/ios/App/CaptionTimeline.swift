import SwiftUI

private enum CaptionAnchor: Hashable { case translationTail, end }
private enum CaptionSpace: Hashable { case content }

private struct CaptionPosition: Equatable {
    let anchor: CaptionAnchor
    let alignment: UnitPoint
    let contentOffset: CGFloat
}

private struct CaptionBounds: Equatable {
    var translation: CGRect?
    var end: CGFloat?

    func position(in height: CGFloat) -> CaptionPosition? {
        guard let end, height > 0 else { return nil }
        let bottomOffset = max(0, end - height)
        if let translation {
            let visibleHeight = min(height * 0.75, translation.height + 12)
            let translationOffset = max(0, translation.maxY - visibleHeight)
            if bottomOffset > translationOffset {
                return CaptionPosition(anchor: .translationTail, alignment: UnitPoint(x: 0.5, y: visibleHeight / height), contentOffset: translationOffset.rounded())
            }
        }
        return CaptionPosition(anchor: .end, alignment: .bottom, contentOffset: bottomOffset.rounded())
    }
}

private struct CaptionBoundsKey: PreferenceKey {
    static let defaultValue = CaptionBounds()

    static func reduce(value: inout CaptionBounds, nextValue: () -> CaptionBounds) {
        let next = nextValue()
        if let translation = next.translation { value.translation = translation }
        if let end = next.end { value.end = end }
    }
}

struct TimelineTranslation<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content()
            Color.clear.frame(height: 1).accessibilityHidden(true).id(CaptionAnchor.translationTail)
        }
        .background {
            GeometryReader { geometry in
                let raw = geometry.frame(in: .named(CaptionSpace.content))
                let snapped = CGRect(x: raw.origin.x.rounded(), y: raw.origin.y.rounded(), width: raw.width.rounded(), height: raw.height.rounded())
                Color.clear.preference(key: CaptionBoundsKey.self, value: CaptionBounds(translation: snapped))
            }
        }
    }
}

private final class CaptionBoundsBox {
    var value = CaptionBounds()
}

struct CaptionTimeline<Content: View>: View {
    @Binding var followsNewest: Bool
    let hasActivity: Bool
    @ViewBuilder var content: (CGFloat) -> Content
    @State private var bounds = CaptionBounds()
    @State private var latestBounds = CaptionBoundsBox()

    var body: some View {
        GeometryReader { viewport in
            let position = followsNewest && hasActivity ? bounds.position(in: viewport.size.height) : nil
            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        content(viewport.size.width)
                        Color.clear.frame(height: 1)
                            .background {
                                GeometryReader { geometry in
                                    Color.clear.preference(key: CaptionBoundsKey.self, value: CaptionBounds(end: geometry.frame(in: .named(CaptionSpace.content)).maxY.rounded()))
                                }
                            }
                            .accessibilityHidden(true).id(CaptionAnchor.end)
                    }
                    .padding(.vertical, 8)
                    .coordinateSpace(name: CaptionSpace.content)
                }
                .accessibilityIdentifier("conversation-scroll")
                .scrollDismissesKeyboard(.interactively)
                .simultaneousGesture(DragGesture(minimumDistance: 16).onChanged { drag in
                    let distance = abs(drag.translation.height)
                    if followsNewest, hasActivity, distance > 16, distance > abs(drag.translation.width) { followsNewest = false }
                })
                .onPreferenceChange(CaptionBoundsKey.self) { next in
                    latestBounds.value = next
                    guard followsNewest && hasActivity else { return }
                    if bounds != next { bounds = next }
                }
                .onChange(of: followsNewest) { _, following in
                    if following && hasActivity && bounds != latestBounds.value {
                        bounds = latestBounds.value
                    }
                }
                .onChange(of: position) { _, next in
                    if let next { reader.scrollTo(next.anchor, anchor: next.alignment) }
                }
            }
        }
    }
}

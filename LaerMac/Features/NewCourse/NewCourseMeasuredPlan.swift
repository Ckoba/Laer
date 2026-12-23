import SwiftUI

@MainActor @Observable final class NewCoursePlanSlot {
    var nearby = false
    var showsDescription = false
}

/// Measure at the actual column width, then keep just that height outside the reading window.
/// The marker stays in the parent, so a long jump never has to build the intervening controls.
struct NewCourseMeasuredPlan: View {
    let slot: NewCoursePlanSlot
    let width: CGFloat
    let block: NewCoursePlanBlock
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.dynamicTypeSize) private var typeSize
    @FocusState private var focused: Bool
    @State private var measurement: Measurement?

    private struct Layout: Equatable {
        var entry: NewCoursePlanEntry
        var width: CGFloat
        var showsSpine: Bool
        var typeSize: DynamicTypeSize
        var expanded: Bool
    }

    private struct Measurement: Equatable {
        var layout: Layout
        var height: CGFloat
    }

    var body: some View {
        let key = Layout(entry: block.entry, width: width, showsSpine: block.showsSpine,
                         typeSize: typeSize, expanded: slot.showsDescription && !block.entry.descriptionText.isEmpty)
        // Let nearby rows wrap as the edge moves. Distant rows keep their last height
        // through the drag and measure once at the final width without mounting interactive
        // controls, focus responders or accessibility nodes.
        if !slot.nearby, !focused, !voiceOver {
            if let measurement, measurement.layout == key || block.positions?.isResizing == true {
                Color.clear.frame(height: measurement.height).accessibilityHidden(true)
            } else {
                block.measuringOnly
                    .onGeometryChange(for: Measurement.self) { proxy in
                        Measurement(layout: key, height: proxy.size.height)
                    } action: { measurement = $0 }
            }
        } else {
            block
                .focused($focused)
                .onGeometryChange(for: Measurement.self) { proxy in
                    Measurement(layout: key, height: proxy.size.height)
                } action: { measurement = $0 }
        }
    }
}

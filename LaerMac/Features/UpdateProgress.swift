import SwiftUI

/// Shown above Archived while a new version is out or an update is in progress.
struct UpdateRailButton: View {
    @Environment(Updater.self) private var updater
    @Binding var isOpen: Bool

    var body: some View {
        IconButton(Symbol.appUpdate, label: String(localized: "App update")) {
            isOpen = true
        }
        .frame(width: Size.control + Space.s4, height: Size.control + Space.s4)
        .overlay { ring }
        .overlay(alignment: .topTrailing) {
            if case .available = updater.phase {
                Circle().fill(Color.accentFill).frame(width: 7, height: 7).offset(x: -3, y: 3)
            }
        }
        .accessibilityIdentifier("rail.update")
        .popover(isPresented: $isOpen, arrowEdge: .trailing) {
            UpdateProgressView()
        }
    }

    /// Native progress gauge round the icon, so it reads even with the popover closed.
    @ViewBuilder private var ring: some View {
        if let fraction = UpdateProgressView.fraction(updater.phase) {
            Gauge(value: fraction) { EmptyView() }
                .gaugeStyle(.accessoryCircularCapacity)
                .tint(Color.accentFill)
                // The gauge draws its line in proportion to its size, so 26 pt keeps it near 2 pt
                // and inside the button, clear of the update dot at its corner.
                .frame(width: 26, height: 26)
                .motion(Motion.base, value: fraction)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

struct UpdateProgressView: View {
    @Environment(Updater.self) private var updater
    @Environment(\.colorScheme) private var scheme

    private var tokens: NewUITokens { NewUITokens(scheme: scheme) }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s8) {
            Text(title)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(tokens.text)
                .accessibilityAddTraits(.isHeader)
            switch updater.phase {
            case .available:
                if let notes = updater.releaseNotes { releaseNotes(notes) }
                action("Update now") { updater.update() }
            case .failed(let message):
                ErrorLine(message)
                action("Try again") { updater.update() }
            case .idle:
                HStack(alignment: .center, spacing: Space.s8) {
                    Text("Laer \(LaunchHistory.appVersion)")
                        .font(NewUITokens.font(.secondary))
                        .foregroundStyle(tokens.muted)
                    action("Check again", primary: false) { updater.checkNow() }
                }
                .padding(.top, Space.s4)
            default:
                if let fraction = Self.fraction(updater.phase) {
                    ProgressView(value: fraction)
                        .progressViewStyle(.linear)
                        .tint(Color.accentFill)
                        .accessibilityLabel("Update progress")
                        .accessibilityValue("\(Int(fraction * 100)) percent")
                } else {
                    ProgressView()
                        .progressViewStyle(.linear)
                        .tint(Color.accentFill)
                        .accessibilityLabel("Update progress")
                }
                HStack {
                    if !detail.isEmpty { Text(detail) }
                    Spacer(minLength: Space.s8)
                    if let fraction = Self.fraction(updater.phase) {
                        Text(fraction, format: .percent.precision(.fractionLength(0)))
                            .monospacedDigit()
                    }
                }
                .font(Type.t11)
                .foregroundStyle(Color.textMuted)
            }
        }
        .padding(Space.s16)
        .frame(width: 344, alignment: .leading)
    }

    private func releaseNotes(_ notes: String) -> some View {
        let lines = notes.split(whereSeparator: \.isNewline).map {
            $0.trimmingCharacters(in: .whitespaces)
        }.filter { !$0.isEmpty }
        return ViewThatFits(in: .vertical) {
            releaseNoteLines(lines)
            ScrollView { releaseNoteLines(lines) }.frame(height: 180)
        }
        .frame(maxHeight: 180, alignment: .topLeading)
    }

    private func releaseNoteLines(_ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(lines.indices, id: \.self) { index in
                let line = lines[index]
                let heading = line.hasPrefix("### ")
                let bullet = line.hasPrefix("- ")
                let content = if heading { String(line.dropFirst(4)) } else if bullet { String(line.dropFirst(2)) } else { line }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if bullet { Text("•").accessibilityHidden(true) }
                    Text(content)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(NewUITokens.font(.content, heading ? .semibold : .regular))
                .foregroundStyle(heading ? tokens.text : tokens.muted)
                .accessibilityAddTraits(heading ? .isHeader : [])
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func action(_ title: LocalizedStringKey, primary: Bool = true, perform: @escaping () -> Void) -> some View {
        HStack {
            Spacer(minLength: 0)
            NewHomeButton(shaped: true, radius: 8, focusAppearance: primary ? .init(
                ink: tokens.canvas, fill: tokens.canvas.opacity(0.18), pressedFill: tokens.canvas.opacity(0.26)
            ) : nil, action: perform) {
                Group {
                    if primary { Text(title) }
                    else { Label(title, systemImage: Symbol.refresh) }
                }
                    .font(NewUITokens.font(.menu, .semibold))
                    .padding(.horizontal, 12)
                    .frame(minHeight: 28)
            }
            .foregroundStyle(primary ? tokens.canvas : tokens.text)
            .background(primary ? tokens.text : tokens.tint, in: .rect(cornerRadius: Radius.m))
            .overlay {
                if !primary {
                    RoundedRectangle(cornerRadius: Radius.m, style: .continuous)
                        .strokeBorder(tokens.glassHairline, lineWidth: 0.5)
                        .allowsHitTesting(false)
                }
            }
        }
    }

    private var title: String {
        switch updater.phase {
        case .available(let version): "Laer \(version) is available"
        case .downloading(let version, _), .extracting(let version, _), .installing(let version): "Updating to Laer \(version)"
        case .failed: "Update failed"
        case .checking: "Checking for updates"
        case .idle: "Laer is up to date"
        }
    }

    private var detail: String {
        switch updater.phase {
        case .downloading:
            guard updater.expectedBytes > 0 else { return "Downloading…" }
            let style = ByteCountFormatStyle(style: .file)
            return "Downloading \(Int64(updater.receivedBytes).formatted(style)) of \(Int64(updater.expectedBytes).formatted(style))"
        case .extracting: return String(localized: "Preparing the update…")
        case .installing: return String(localized: "Restarting Laer…")
        default: return ""
        }
    }

    /// Download is the first 80 percent of the bar, unpacking the rest, so it only ever moves forward.
    static func fraction(_ phase: Updater.Phase) -> Double? {
        switch phase {
        case .downloading(_, let fraction): fraction.map { $0 * 0.8 }
        case .extracting(_, let fraction): 0.8 + 0.2 * fraction
        case .installing: 1
        default: nil
        }
    }
}

import Shimmer
import SwiftUI

/// A signed-out Home backdrop built entirely from placeholders.
struct SignInHomeSkeleton: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.signInBackdropStrength) private var strength
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var isLoadingDirectory = false
    private var tokens: NewUITokens { NewUITokens(scheme: scheme) }

    var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width >= 900
            let top: CGFloat = wide ? 20 : 54
            let cardSpace = max(0, geometry.size.height - top - 40)
            HStack(spacing: 0) {
                if wide { sidebar.frame(width: 212) }
                HStack(alignment: .top, spacing: 16) {
                    VStack(spacing: 16) {
                        lecture(showsBrief: wide)
                            .frame(height: cardSpace * 0.52)
                        schedule
                    }
                    if wide {
                        updates
                            .frame(width: min(316, geometry.size.width * 0.23))
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, top)
                .padding(.bottom, 24)
            }
        }
        .background(tokens.canvas)
        .drawingGroup(opaque: true)
        .blur(radius: 6 * strength)
        .shimmering(
            active: isLoadingDirectory && !reduceMotion,
            gradient: Gradient(colors: [.clear, .white.opacity(scheme == .dark ? 0.04 : 0.10), .clear]),
            mode: .overlay()
        )
        .overlay {
            Color.black.opacity((scheme == .dark ? 0.28 : 0.13) * strength)
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(0..<9) { row in
                HStack(spacing: 10) {
                    mark(15, height: 15)
                    mark([67, 55, 74, 88, 70, 99, 64, 77, 58][row], height: 10)
                }
                .padding(.leading, 14)
            }
            Spacer(minLength: 0)
        }
        .padding(.top, 52)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tokens.tint)
    }

    private func lecture(showsBrief: Bool) -> some View {
        GeometryReader { geometry in
            HStack(alignment: .top, spacing: 24) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack { mark(14, height: 14); mark(52, height: 10) }
                    VStack(alignment: .leading, spacing: 8) {
                        mark(geometry.size.width * (showsBrief ? 0.34 : 0.76), height: 20)
                        mark(geometry.size.width * (showsBrief ? 0.29 : 0.64), height: 20)
                        mark(geometry.size.width * (showsBrief ? 0.24 : 0.47), height: 20)
                    }
                    HStack(spacing: 6) { mark(78, height: 10); mark(34, height: 10) }
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(0..<3) { row in
                            mark(geometry.size.width * (showsBrief ? 0.37 : 0.8) - CGFloat(row * 15), height: 9)
                        }
                    }
                    ForEach(0..<4) { row in
                        HStack(spacing: 8) {
                            mark(16, height: 15)
                            mark(CGFloat(91 + row % 3 * 28), height: 10)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if showsBrief {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack { mark(12, height: 12); mark(39, height: 9) }.padding(.bottom, 9)
                        ForEach(0..<9) { row in
                            mark(geometry.size.width * [0.38, 0.41, 0.35, 0.4, 0.3, 0.24, 0.37, 0.27, 0.32][row], height: 9)
                        }
                    }
                }
            }
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background { tokens.cardBackground(radius: NewUITokens.lectureRadius) }
        .clipShape(RoundedRectangle(cornerRadius: NewUITokens.lectureRadius))
    }

    private var schedule: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                mark(20, height: 13)
                mark(25, height: 16)
                mark(20, height: 13)
                Spacer(minLength: 0)
            }
            HStack(spacing: 5) {
                VStack(alignment: .leading) {
                    ForEach(0..<4) { _ in
                        mark(22, height: 8)
                        Spacer(minLength: 0)
                    }
                }
                .frame(width: 25)
                ForEach(0..<5) { day in
                    VStack(spacing: 5) {
                        mark(24, height: 9)
                        mark(15, height: 15)
                        GeometryReader { column in
                            let offset = CGFloat([0.04, 0.22, 0.06, 0.26, 0.39][day])
                            let length = CGFloat([0.30, 0.36, 0.42, 0.25, 0.46][day])
                            RoundedRectangle(cornerRadius: 8)
                                .fill(tokens.tint)
                                .frame(height: column.size.height * length)
                                .padding(.top, column.size.height * offset)
                        }
                        .background(tokens.tint.opacity(0.38), in: RoundedRectangle(cornerRadius: 8))
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { tokens.cardBackground(radius: NewUITokens.lectureRadius) }
    }

    private var updates: some View {
        VStack(spacing: 8) {
            HStack {
                ForEach(0..<6) { _ in
                    mark(18, height: 11)
                    Spacer(minLength: 0)
                }
                mark(15, height: 15)
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            ForEach(0..<9) { row in
                HStack(spacing: 10) {
                    mark(28, height: 28)
                    VStack(alignment: .leading, spacing: 7) {
                        mark(CGFloat(80 + row % 4 * 13), height: 10)
                        mark(CGFloat(64 + row % 3 * 17), height: 9)
                    }
                    Spacer(minLength: 0)
                }
                .padding(10)
                .background { tokens.cardBackground(radius: NewUITokens.notificationRadius, compact: true) }
            }
            Spacer(minLength: 0)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .clipped()
    }

    private func mark(_ width: CGFloat, height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: min(height / 2, 5))
            .fill(tokens.tint)
            .frame(width: max(0, width), height: height)
    }
}

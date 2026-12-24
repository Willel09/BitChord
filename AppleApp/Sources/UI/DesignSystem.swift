import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// BitChord's streaming-app design language: near-black layered surfaces, one
/// bright green accent, bold tight headings, square artwork cards, pill chips
/// and a round green play button. Every restyled screen reads from here so the
/// look stays consistent; `Theme` (Theme.swift) still owns motion, materials
/// and accessibility helpers.
///
/// Colours are dynamic: the dark values are the primary design, the light
/// values keep the app usable for listeners who pick Light in Settings.
enum DS {
    // MARK: - Colour

    enum Palette {
        /// The window behind the panels (Mac) / the deepest background.
        static let canvas = dynamic(dark: 0x000000, light: 0xEDEDED)
        /// Main page background.
        static let base = dynamic(dark: 0x121212, light: 0xFFFFFF)
        /// Cards, rows at rest, the now-playing bar.
        static let surface = dynamic(dark: 0x181818, light: 0xF6F6F6)
        /// Raised surfaces: menus, sheets, inputs.
        static let elevated = dynamic(dark: 0x1F1F1F, light: 0xF0F0F0)
        /// Hover / selected row and card.
        static let highlight = dynamic(dark: 0x2A2A2A, light: 0xE4E4E4)
        /// Pressed state, chips at rest.
        static let press = dynamic(dark: 0x333333, light: 0xDADADA)
        /// Hairline dividers.
        static let divider = dynamic(dark: 0x2A2A2A, light: 0xDDDDDD)

        static let textPrimary = dynamic(dark: 0xFFFFFF, light: 0x000000)
        static let textSubdued = dynamic(dark: 0xB3B3B3, light: 0x6A6A6A)
        static let textMuted = dynamic(dark: 0x7C7C7C, light: 0x8A8A8A)

        /// The single brand accent.
        /// Bright green on dark surfaces; a darker green in Light mode so green
        /// text keeps ≥ 4.5:1 on white.
        static let accent = dynamic(dark: 0x1ED760, light: 0x117A37)
        static let accentPressed = dynamic(dark: 0x1AA34A, light: 0x0D5F2B)
        /// Text/glyph drawn on top of `accent` (black on bright green, white
        /// on the darker light-mode green).
        static let onAccent = dynamic(dark: 0x000000, light: 0xFFFFFF)

        static let danger = Color(hex: 0xF15E6C)

        private static func dynamic(dark: UInt32, light: UInt32) -> Color {
            #if os(iOS)
            Color(uiColor: UIColor { trait in
                UIColor(hex: trait.userInterfaceStyle == .light ? light : dark)
            })
            #else
            Color(nsColor: NSColor(name: nil) { appearance in
                let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) != .aqua
                return NSColor(hex: isDark ? dark : light)
            })
            #endif
        }
    }

    // MARK: - Type

    enum Typeface {
        /// Page titles ("Good evening", playlist names).
        static let hero = Font.system(size: 32, weight: .heavy).leading(.tight)
        static let display = Font.system(size: 48, weight: .black).leading(.tight)
        static let title = Font.system(size: 24, weight: .bold)
        static let section = Font.system(size: 22, weight: .bold)
        static let cardTitle = Font.system(size: 15, weight: .semibold)
        static let rowTitle = Font.system(size: 16, weight: .regular)
        static let body = Font.system(size: 14, weight: .regular)
        static let caption = Font.system(size: 13, weight: .regular)
        static let micro = Font.system(size: 11, weight: .semibold)
        static let navLabel = Font.system(size: 10, weight: .medium)
    }

    // MARK: - Metrics

    enum Metrics {
        static let pagePadding: CGFloat = 16
        static let pagePaddingMac: CGFloat = 24
        static let panelRadius: CGFloat = 8
        static let cardRadius: CGFloat = 6
        static let artRadius: CGFloat = 4
        static let chipHeight: CGFloat = 32
        static let rowHeight: CGFloat = 56
        /// The Mac track table's number column: room for three digits.
        static let trackIndexWidth: CGFloat = 34
        static let rowArt: CGFloat = 48
        static let cardWidth: CGFloat = 160
        static let cardWidthMac: CGFloat = 180
        static let playFab: CGFloat = 48
        static let miniPlayerHeight: CGFloat = 56
        static let nowPlayingBarHeight: CGFloat = 72
        static let panelGap: CGFloat = 8
    }

    /// The gradient a page header fades from: tinted by the artwork colour at
    /// the top, into the page background.
    static func headerGradient(_ tint: Color, height: CGFloat = 340) -> some View {
        LinearGradient(
            colors: [tint.opacity(0.85), tint.opacity(0.35), Palette.base],
            startPoint: .top,
            endPoint: .bottom
        )
        .frame(height: height)
        .frame(maxWidth: .infinity, alignment: .top)
    }
}

// MARK: - Hex helpers

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: opacity
        )
    }
}

#if os(iOS)
extension UIColor {
    convenience init(hex: UInt32) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}
#else
extension NSColor {
    convenience init(hex: UInt32) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}
#endif

// MARK: - Components

/// The round green play / pause button that sits on headers and cards.
struct DSPlayButton: View {
    var isPlaying: Bool = false
    var size: CGFloat = DS.Metrics.playFab
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: size * 0.42, weight: .bold))
                .foregroundStyle(DS.Palette.onAccent)
                .offset(x: isPlaying ? 0 : size * 0.03)
                .frame(width: size, height: size)
                .background(Circle().fill(DS.Palette.accent))
                .shadow(color: .black.opacity(0.35), radius: 8, y: 4)
                .contentShape(Circle())
        }
        .buttonStyle(DSPressScale())
        .accessibilityLabel(isPlaying ? "Pause" : "Play")
    }
}

/// Slight shrink on press, the streaming-app feedback for every tappable.
struct DSPressScale: ButtonStyle {
    var scale: CGFloat = 0.96
    func makeBody(configuration: Configuration) -> some View {
        PressBody(configuration: configuration, scale: scale)
    }

    private struct PressBody: View {
        let configuration: Configuration
        let scale: CGFloat
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            configuration.label
                .scaleEffect(configuration.isPressed && !reduceMotion ? scale : 1)
                .opacity(!isEnabled ? 0.4 : (configuration.isPressed ? 0.85 : 1))
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
        }
    }
}

/// A filter chip: grey pill at rest, green with black text when selected.
struct DSChip: View {
    let title: String
    var isSelected: Bool = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .scaledFont(size: 13, weight: .medium, relativeTo: .subheadline)
                .lineLimit(1)
                .padding(.horizontal, 14)
                .frame(minHeight: DS.Metrics.chipHeight)
                .foregroundStyle(isSelected ? DS.Palette.onAccent : DS.Palette.textPrimary)
                .background(Capsule().fill(isSelected ? DS.Palette.accent : DS.Palette.highlight))
                #if os(iOS)
                // Visual pill stays 32pt; the touch target grows to 44pt.
                .frame(minHeight: 44)
                #endif
                .contentShape(Rectangle())
        }
        .buttonStyle(DSPressScale())
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// A section heading with an optional trailing "Show all".
struct DSSectionHeader: View {
    let title: String
    var subtitle: String? = nil
    var showAll: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .lastTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                if let subtitle {
                    Text(subtitle)
                        .font(DS.Typeface.caption)
                        .foregroundStyle(DS.Palette.textSubdued)
                }
                Text(title)
                    .font(DS.Typeface.section)
                    .foregroundStyle(DS.Palette.textPrimary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if let showAll {
                Button("Show all", action: showAll)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(DS.Palette.textSubdued)
                    .buttonStyle(.plain)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// A rounded panel on the canvas — the desktop layout's building block.
struct DSPanel: ViewModifier {
    var fill: Color = DS.Palette.base
    func body(content: Content) -> some View {
        content
            .background(fill)
            .clipShape(RoundedRectangle(cornerRadius: DS.Metrics.panelRadius, style: .continuous))
    }
}

/// Card / row background that lights up on hover (Mac) and press.
struct DSHoverHighlight: ViewModifier {
    var radius: CGFloat = DS.Metrics.cardRadius
    var rest: Color = .clear
    var hover: Color = DS.Palette.highlight
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(hovering ? hover : rest)
            )
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.15), value: hovering)
    }
}

extension View {
    func dsPanel(_ fill: Color = DS.Palette.base) -> some View { modifier(DSPanel(fill: fill)) }
    func dsHover(radius: CGFloat = DS.Metrics.cardRadius, rest: Color = .clear, hover: Color = DS.Palette.highlight) -> some View {
        modifier(DSHoverHighlight(radius: radius, rest: rest, hover: hover))
    }
    /// Page background for any top-level screen.
    func dsPageBackground() -> some View {
        background(DS.Palette.base.ignoresSafeArea())
    }
}

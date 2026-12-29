import SwiftUI

/// The playback modes every surface offers: Shuffle (off, on, Smart Shuffle)
/// and Repeat. One definition of what each does, how it is named and drawn, so
/// the player, the Mac bar, the mini player, the Touch Bar, collection pages
/// and library headers cannot drift apart again (Smart Shuffle used to hide in
/// long-press menus on some of them and be missing on others).
enum PlaybackModeKind: String, CaseIterable, Identifiable {
    case shuffle, repeatMode
    var id: String { rawValue }
}

extension PlaybackController {
    func isModeActive(_ kind: PlaybackModeKind) -> Bool {
        switch kind {
        case .shuffle: shuffleEnabled
        case .repeatMode: repeatMode != .off
        }
    }

    func modeSymbol(_ kind: PlaybackModeKind) -> String {
        switch kind {
        case .shuffle: shuffleSymbol
        case .repeatMode: repeatMode == .one ? "repeat.1" : "repeat"
        }
    }

    /// The control's name with its state, for tooltips and VoiceOver.
    func modeLabel(_ kind: PlaybackModeKind) -> String {
        switch kind {
        case .shuffle: shuffleLabel
        case .repeatMode:
            switch repeatMode {
            case .off: String(localized: "Repeat off")
            case .all: String(localized: "Repeat all")
            case .one: String(localized: "Repeat one")
            }
        }
    }

    func toggleMode(_ kind: PlaybackModeKind) {
        switch kind {
        case .shuffle: cycleShuffle()
        case .repeatMode: cycleRepeat()
        }
    }
}

/// One mode's button. The caller draws the label (each surface has its own
/// look) and may add a button style; action, haptics, help and accessibility
/// are shared.
struct PlaybackModeButton<Label: View>: View {
    let kind: PlaybackModeKind
    @ViewBuilder var label: (_ active: Bool, _ symbol: String) -> Label
    @Environment(PlaybackController.self) private var controller
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let active = controller.isModeActive(kind)
        Button {
            #if os(iOS)
            Haptics.play(kind == .repeatMode ? .select
                         : controller.shuffleState == .smart ? .toggleOff : .toggleOn)
            #endif
            if kind == .repeatMode, !reduceMotion {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) { controller.toggleMode(kind) }
            } else {
                controller.toggleMode(kind)
            }
        } label: {
            label(active, controller.modeSymbol(kind))
                .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                .modifier(SmartShuffleBadge(shown: kind == .shuffle && controller.shuffleState == .smart))
        }
        .help(controller.modeLabel(kind))
        .accessibilityLabel(controller.modeLabel(kind))
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

/// Tells Smart Shuffle apart from Shuffle: a small sparkle on the glyph.
struct SmartShuffleBadge: ViewModifier {
    let shown: Bool

    func body(content: Content) -> some View {
        content.overlay(alignment: .topTrailing) {
            if shown {
                Image(systemName: "sparkles")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(DS.Palette.accent)
                    .padding(.top, 2)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// A row of mode buttons drawn by `label`.
struct PlaybackModeButtons<Label: View>: View {
    var kinds: [PlaybackModeKind] = PlaybackModeKind.allCases
    var spacing: CGFloat = 8
    @ViewBuilder var label: (_ kind: PlaybackModeKind, _ active: Bool, _ symbol: String) -> Label

    var body: some View {
        HStack(spacing: spacing) {
            ForEach(kinds) { kind in
                PlaybackModeButton(kind: kind) { active, symbol in label(kind, active, symbol) }
            }
        }
    }
}

/// The round page-header look (collection pages, library headers): a 44 pt
/// tinted circle, green glyph when on.
struct PlaybackModeCircles: View {
    var kinds: [PlaybackModeKind] = [.shuffle]
    var size: CGFloat = 44
    var spacing: CGFloat = 8
    var filled = true

    var body: some View {
        PlaybackModeButtons(kinds: kinds, spacing: spacing) { _, active, symbol in
            Image(systemName: symbol)
                .font(.system(size: size * 0.36, weight: .semibold))
                .foregroundStyle(active ? DS.Palette.accent : DS.Palette.textPrimary)
                .frame(width: size, height: size)
                .background { if filled { Circle().fill(DS.Palette.highlight) } }
                .overlay(alignment: .bottom) {
                    Circle().fill(DS.Palette.accent).frame(width: 4, height: 4)
                        .offset(y: -3).opacity(active ? 1 : 0)
                }
                .contentShape(Circle())
        }
        .buttonStyle(DSPressScale())
    }
}

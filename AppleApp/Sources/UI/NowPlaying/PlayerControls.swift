import SwiftUI
import BitChordShared
import UniformTypeIdentifiers
import AVKit
import CoreImage
import CoreImage.CIFilterBuiltins
#if os(iOS)
import UIKit
import AVFAudio
#else
import AppKit
#endif

/// Frosted circular chrome used for dismiss / lyrics / queue.
/// A round, material-backed icon button for the player's secondary controls.
///
/// [label] is required rather than optional: every one of these is an
/// icon-only button, and without it VoiceOver announced the asset name. The
/// glyphs are upstream's own, per UI spec §6.
struct GlassCircleButton: View {
    var system: String? = nil
    var icon: ImageResource? = nil
    var selected: Bool = false
    var label: String
    /// The glyph's point size; the hit area is always 44pt.
    var glyphSize: CGFloat = 19
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Group {
                if let icon {
                    Image(icon).resizable().scaledToFit().frame(width: glyphSize, height: glyphSize)
                } else if let system {
                    Image(systemName: system).scaledFont(size: glyphSize, weight: .regular)
                }
            }
            // Streaming-app chrome: a flat glyph, white at rest and accent
            // green when on — no disc. Green only on the dark player.
            .foregroundStyle(selected ? DS.Palette.accent : DS.Palette.textPrimary)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .playerGlyph()
            .animation(.easeInOut(duration: 0.18), value: selected)
        }
        .buttonStyle(DSPressScale())
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

/// Fixed-size volume control. Intrinsic width so the capsule glass stays a pill.
struct ToolbarVolumeSlider: View {
    @Binding var volume: Double

    private let trackWidth: CGFloat = 112

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: volume == 0 ? "speaker.slash.fill" : "speaker.fill")
                .scaledFont(size: 12, weight: .semibold)
                .frame(width: 16, height: 16)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(.quaternary)
                    .frame(width: trackWidth, height: 4)
                Capsule()
                    .fill(.primary.opacity(0.55))
                    .frame(width: max(4, trackWidth * volume), height: 4)
                Circle()
                    .fill(.primary)
                    .frame(width: 10, height: 10)
                    .offset(x: min(max(0, trackWidth * volume - 5), trackWidth - 10))
            }
            .frame(width: trackWidth, height: 14)
            .contentShape(.rect)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        volume = min(max(0, g.location.x / trackWidth), 1)
                    }
            )
        }
        .padding(.horizontal, 8)
        .frame(width: 176, height: 22)
        .accessibilityElement()
        .accessibilityLabel("Volume")
        .accessibilityValue("\(Int(volume * 100)) percent")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: volume = min(1, volume + 0.1)
            case .decrement: volume = max(0, volume - 0.1)
            default: break
            }
        }
    }
}

#if os(iOS)
struct AirPlayRouteButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.prioritizesVideoDevices = false
        return view
    }
    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}
#else

struct AirPlayRouteButton: NSViewRepresentable {
    func makeNSView(context: Context) -> SquareRoutePicker {
        SquareRoutePicker()
    }
    func updateNSView(_ nsView: SquareRoutePicker, context: Context) {}
}

/// AVRoutePickerView's intrinsic size is not square, so toolbar glass becomes
/// a squircle. Pin it to a 22pt box so the item can be a circle.
final class SquareRoutePicker: NSView {
    private let picker = AVRoutePickerView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        picker.isRoutePickerButtonBordered = false
        picker.setContentHuggingPriority(.required, for: .horizontal)
        picker.setContentHuggingPriority(.required, for: .vertical)
        addSubview(picker)
    }

    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: NSSize { NSSize(width: 22, height: 22) }

    override func layout() {
        super.layout()
        picker.frame = bounds
    }
}
#endif

/// Minimum hit target for the player's controls: 44pt on iOS, 32pt on Mac.
enum PlayerHit {
    #if os(iOS)
    static let minimum: CGFloat = 44
    #else
    static let minimum: CGFloat = 32
    #endif
}

/// A capsule button label for the player surfaces. Size, fill and hit shape
/// all live inside the label so the whole visible capsule is tappable.
struct PlayerCapsuleLabel: View {
    enum Kind { case outline, filled, tinted }
    let title: LocalizedStringKey
    var kind: Kind = .outline
    var size: CGFloat = 14

    var body: some View {
        Text(title)
            .scaledFont(size: size, weight: .bold)
            .foregroundStyle(kind == .filled ? DS.Palette.onAccent : DS.Palette.textPrimary)
            .padding(.horizontal, 18)
            .frame(minHeight: PlayerHit.minimum)
            .background {
                switch kind {
                case .filled: Capsule().fill(DS.Palette.accent)
                case .tinted: Capsule().fill(Color.white.opacity(0.14))
                case .outline: Capsule().strokeBorder(DS.Palette.textSubdued, lineWidth: 1)
                }
            }
            .contentShape(Capsule())
    }
}

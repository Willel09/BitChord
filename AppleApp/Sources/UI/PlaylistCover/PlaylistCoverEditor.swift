import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// A request to change one playlist's cover, raised from any menu.
struct PlaylistCoverRequest: Identifiable {
    let id = UUID()
    let playlistId: String
    let title: String
    /// An image already chosen (a drop onto the header), which skips the
    /// source list and goes straight to cropping.
    var initialImage: CGImage? = nil
}

/// The one place menus hand a cover request to; the main window hosts the sheet.
@MainActor
@Observable
final class PlaylistCoverPresenter {
    static let shared = PlaylistCoverPresenter()
    var request: PlaylistCoverRequest?

    func present(playlistId: String, title: String, image: CGImage? = nil) {
        request = PlaylistCoverRequest(playlistId: playlistId, title: title, initialImage: image)
    }
}

/// Hosts the cover sheet. Applied once, on the main window's root.
struct PlaylistCoverEditorHost: ViewModifier {
    @State private var presenter = PlaylistCoverPresenter.shared

    func body(content: Content) -> some View {
        content.sheet(item: $presenter.request) { request in
            PlaylistCoverEditor(request: request)
        }
    }
}

/// "Change Cover…" and, when one is set, "Remove Custom Cover", for any
/// playlist menu. Shows nothing for ids that cannot carry a cover.
struct PlaylistCoverMenuItems: View {
    let playlistId: String
    let title: String

    var body: some View {
        if PlaylistCovers.supports(playlistId) {
            Button("Change Cover…", systemImage: "photo") {
                PlaylistCoverPresenter.shared.present(playlistId: playlistId, title: title)
            }
            if PlaylistCovers.shared.hasCover(playlistId) {
                Button("Remove Custom Cover", systemImage: "photo.badge.minus") {
                    PlaylistCovers.shared.removeCover(for: playlistId)
                }
            }
        }
    }
}

extension View {
    /// Mac: drop an image (file or image data) onto the modified view to make it
    /// the playlist's cover, via the crop sheet. Elsewhere a no-op.
    @ViewBuilder
    func playlistCoverDropTarget(_ playlistId: String, title: String, enabled: Bool) -> some View {
        #if os(macOS)
        if enabled && PlaylistCovers.supports(playlistId) {
            self.modifier(PlaylistCoverDrop(playlistId: playlistId, title: title))
        } else {
            self
        }
        #else
        self
        #endif
    }
}

#if os(macOS)
private struct PlaylistCoverDrop: ViewModifier {
    let playlistId: String
    let title: String
    @State private var targeted = false

    func body(content: Content) -> some View {
        content
            .overlay {
                if targeted {
                    RoundedRectangle(cornerRadius: DS.Metrics.artRadius, style: .continuous)
                        .strokeBorder(DS.Palette.accent, lineWidth: 3)
                        .allowsHitTesting(false)
                }
            }
            .onDrop(of: [.fileURL, .image], isTargeted: $targeted) { providers in
                guard let provider = providers.first else { return false }
                if provider.canLoadObject(ofClass: URL.self) {
                    _ = provider.loadObject(ofClass: URL.self) { url, _ in
                        guard let url, let data = try? Data(contentsOf: url) else { return }
                        open(data)
                    }
                    return true
                }
                provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                    if let data { open(data) }
                }
                return true
            }
    }

    private func open(_ data: Data) {
        guard let image = PlaylistCovers.cgImage(from: data, maxPixels: 4096) else { return }
        Task { @MainActor in
            PlaylistCoverPresenter.shared.present(playlistId: playlistId, title: title, image: image)
        }
    }
}
#endif

/// The cover sheet: pick a source, then crop it square.
struct PlaylistCoverEditor: View {
    let request: PlaylistCoverRequest
    @Environment(\.dismiss) private var dismiss
    @State private var picked: CGImage?
    @State private var error: String?
    @State private var songArt: [SongArt] = []
    @State private var loadingSongs = true
    #if os(iOS)
    @State private var photoItem: PhotosPickerItem?
    @State private var importingFile = false
    #endif

    struct SongArt: Identifiable, Hashable {
        let id: String
        let title: String
        let url: String
    }

    var body: some View {
        NavigationStack {
            Group {
                if let picked {
                    PlaylistCoverCropView(image: picked) { cropped in
                        save(cropped)
                    } onBack: {
                        self.picked = nil
                    }
                } else {
                    sources
                }
            }
            .navigationTitle(picked == nil ? "Change Cover" : "Crop Cover")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 480, idealWidth: 520, minHeight: 600, idealHeight: 680)
        #endif
        .onAppear { picked = request.initialImage }
        .task { await loadSongArt() }
    }

    private var sources: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(request.title)
                    .scaledFont(size: 15, weight: .semibold, relativeTo: .headline)
                    .foregroundStyle(DS.Palette.textSubdued)
                    .lineLimit(2)

                VStack(spacing: 10) {
                    #if os(iOS)
                    PhotosPicker(selection: $photoItem, matching: .images, photoLibrary: .shared()) {
                        sourceLabel("Choose from Photos", systemImage: "photo.on.rectangle")
                    }
                    .buttonStyle(.plain)
                    Button { importingFile = true } label: {
                        sourceLabel("Choose from Files", systemImage: "folder")
                    }
                    .buttonStyle(.plain)
                    #else
                    Button { chooseFileMac() } label: {
                        sourceLabel("Choose Image File…", systemImage: "folder")
                    }
                    .buttonStyle(.plain)
                    Text("You can also drag an image onto the playlist's cover.")
                        .scaledFont(size: 13, relativeTo: .footnote)
                        .foregroundStyle(DS.Palette.textSubdued)
                    #endif
                }

                if let error {
                    Text(error)
                        .scaledFont(size: 13, relativeTo: .footnote)
                        .foregroundStyle(.red)
                }

                Text("Use art from a song in this playlist")
                    .scaledFont(size: 17, weight: .bold, relativeTo: .headline)
                    .foregroundStyle(DS.Palette.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, 8)
                songGrid

                Label("Custom covers are saved on this device only", systemImage: "iphone")
                    .scaledFont(size: 13, relativeTo: .footnote)
                    .foregroundStyle(DS.Palette.textSubdued)
                    .padding(.top, 8)
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        #if os(iOS)
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            Task {
                let data = try? await item.loadTransferable(type: Data.self)
                photoItem = nil
                use(data)
            }
        }
        .fileImporter(isPresented: $importingFile, allowedContentTypes: [.image]) { result in
            guard case .success(let url) = result else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            use(try? Data(contentsOf: url))
        }
        #endif
    }

    private func sourceLabel(_ title: LocalizedStringKey, systemImage: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.body.weight(.semibold))
                .frame(width: 28)
                .accessibilityHidden(true)
            Text(title)
                .scaledFont(size: 16, weight: .semibold, relativeTo: .body)
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(DS.Palette.textSubdued)
                .accessibilityHidden(true)
        }
        .foregroundStyle(DS.Palette.textPrimary)
        .padding(.horizontal, 14)
        .frame(minHeight: 52)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(DS.Palette.highlight))
        .contentShape(.rect)
    }

    @ViewBuilder
    private var songGrid: some View {
        if loadingSongs {
            ProgressView().frame(maxWidth: .infinity, minHeight: 88)
        } else if songArt.isEmpty {
            Text("No song artwork to choose from.")
                .scaledFont(size: 14, relativeTo: .subheadline)
                .foregroundStyle(DS.Palette.textSubdued)
        } else {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 88, maximum: 140), spacing: 10)], spacing: 10) {
                ForEach(songArt) { art in
                    Button { Task { await useSongArt(art) } } label: {
                        ArtworkView(url: art.url, data: nil, side: 120, fill: true)
                            .aspectRatio(1, contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: DS.Metrics.artRadius, style: .continuous))
                            .contentShape(.rect)
                    }
                    .buttonStyle(DSPressScale())
                    .accessibilityLabel(Text("Art from \(art.title)"))
                }
            }
        }
    }

    // MARK: Sources

    private func use(_ data: Data?) {
        guard let data, let image = PlaylistCovers.cgImage(from: data, maxPixels: 4096) else {
            error = PlaylistCovers.CoverError.unreadable.localizedDescription
            return
        }
        error = nil
        picked = image
    }

    #if os(macOS)
    private func chooseFileMac() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = String(localized: "Choose an image for the playlist cover")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        use(try? Data(contentsOf: url))
    }
    #endif

    private func loadSongArt() async {
        defer { loadingSongs = false }
        let key = PlaylistCovers.key(request.playlistId)
        guard let page = try? await InnertubeDetail.shared.browse(browseId: "VL" + key) else { return }
        var seen = Set<String>()
        songArt = page.songs.compactMap { song in
            guard let url = song.thumbnailUrl, !url.isEmpty else { return nil }
            // One tile per distinct sleeve: an album's tracks share one.
            let base = url.replacingOccurrences(of: #"=w\d+-h\d+.*$"#, with: "", options: .regularExpression)
            guard seen.insert(base).inserted else { return nil }
            return SongArt(id: song.videoId, title: song.title, url: url)
        }
        .prefix(60).map { $0 }
    }

    private func useSongArt(_ art: SongArt) async {
        let large = SharedArtwork.sized(art.url, PlaylistCovers.maxPixels) ?? art.url
        guard let image = await ArtworkCache.shared.load(large) else {
            error = PlaylistCovers.CoverError.unreadable.localizedDescription
            return
        }
        #if os(iOS)
        let cg = image.cgImage
        #else
        let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        #endif
        guard let cg else { return }
        error = nil
        picked = cg
    }

    private func save(_ image: CGImage) {
        do {
            try PlaylistCovers.shared.setCover(image, for: request.playlistId)
            dismiss()
        } catch {
            self.error = error.localizedDescription
            picked = nil
        }
    }
}

/// A square crop of `image`: drag to move, pinch (or the slider) to zoom.
struct PlaylistCoverCropView: View {
    let image: CGImage
    let onDone: (CGImage) -> Void
    let onBack: () -> Void

    @State private var zoom: CGFloat = 1
    @State private var baseZoom: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var baseOffset: CGSize = .zero
    private let maxZoom: CGFloat = 5

    var body: some View {
        VStack(spacing: 18) {
            GeometryReader { proxy in
                let side = min(proxy.size.width, proxy.size.height)
                cropArea(side: side)
                    .frame(width: side, height: side)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(.horizontal, 20)

            HStack(spacing: 12) {
                Image(systemName: "minus.magnifyingglass").accessibilityHidden(true)
                Slider(value: Binding(get: { zoom }, set: { zoom = $0; baseZoom = $0 }), in: 1...maxZoom)
                    .accessibilityLabel("Zoom")
                    .accessibilityValue(Text("\(Int((zoom * 100).rounded())) percent"))
                Image(systemName: "plus.magnifyingglass").accessibilityHidden(true)
            }
            .foregroundStyle(DS.Palette.textSubdued)
            .padding(.horizontal, 24)
            .frame(minHeight: 44)

            HStack(spacing: 12) {
                Button("Choose Another") { onBack() }
                    .buttonStyle(LibraryPillButtonStyle(prominent: false))
                Button("Use Cover") { finish() }
                    .buttonStyle(LibraryPillButtonStyle(prominent: true))
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.bottom, 20)
        }
        .padding(.top, 12)
    }

    private var pixelSize: CGSize { CGSize(width: image.width, height: image.height) }

    /// Points per image pixel at the current zoom, for a viewport of `side`.
    private func scale(_ side: CGFloat) -> CGFloat {
        side / max(1, min(pixelSize.width, pixelSize.height)) * zoom
    }

    private func clamped(_ proposed: CGSize, side: CGFloat) -> CGSize {
        let k = scale(side)
        let limitX = max(0, (pixelSize.width * k - side) / 2)
        let limitY = max(0, (pixelSize.height * k - side) / 2)
        return CGSize(
            width: min(limitX, max(-limitX, proposed.width)),
            height: min(limitY, max(-limitY, proposed.height))
        )
    }

    @State private var lastSide: CGFloat = 1

    private func cropArea(side: CGFloat) -> some View {
        let k = scale(side)
        let shown = clamped(offset, side: side)
        return ZStack {
            Image(decorative: image, scale: 1)
                .resizable()
                .interpolation(.high)
                .frame(width: pixelSize.width * k, height: pixelSize.height * k)
                .offset(shown)
            // Rule-of-thirds guide, as a photo crop shows it.
            Path { path in
                for i in 1...2 {
                    let t = side * CGFloat(i) / 3
                    path.move(to: CGPoint(x: t, y: 0)); path.addLine(to: CGPoint(x: t, y: side))
                    path.move(to: CGPoint(x: 0, y: t)); path.addLine(to: CGPoint(x: side, y: t))
                }
            }
            .stroke(Color.white.opacity(0.35), lineWidth: 0.5)
            .allowsHitTesting(false)
        }
        .frame(width: side, height: side)
        .clipped()
        .overlay(Rectangle().strokeBorder(Color.white.opacity(0.8), lineWidth: 1))
        .contentShape(.rect)
        .gesture(
            DragGesture()
                .onChanged { value in
                    offset = clamped(CGSize(
                        width: baseOffset.width + value.translation.width,
                        height: baseOffset.height + value.translation.height
                    ), side: side)
                }
                .onEnded { _ in baseOffset = offset }
                .simultaneously(with: MagnifyGesture()
                    .onChanged { value in
                        zoom = min(maxZoom, max(1, baseZoom * value.magnification))
                    }
                    .onEnded { _ in
                        baseZoom = zoom
                        offset = clamped(offset, side: side)
                        baseOffset = offset
                    })
        )
        .onAppear { lastSide = side }
        .onChange(of: side) { _, new in lastSide = new }
        .accessibilityElement()
        .accessibilityLabel("Cover crop")
        .accessibilityHint("Drag to move the image. Use the zoom slider to zoom.")
        .accessibilityAddTraits(.isImage)
    }

    private func finish() {
        let side = lastSide
        let k = scale(side)
        let shown = clamped(offset, side: side)
        let left = (pixelSize.width * k - side) / 2 - shown.width
        let top = (pixelSize.height * k - side) / 2 - shown.height
        let rect = CGRect(x: left / k, y: top / k, width: side / k, height: side / k)
        if let cropped = PlaylistCovers.squareCrop(image, crop: rect) {
            onDone(cropped)
        }
    }
}

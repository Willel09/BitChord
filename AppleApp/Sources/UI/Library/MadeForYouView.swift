import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif
import BitChordShared
import UniformTypeIdentifiers

/// Made for You — the listener's personalized mixes: My Supermix, Liked Music,
/// Archive Mix, Replay Mix, Discover Mix, the My Mix rails, New Release Mix and
/// the mood supermixes, from the service's own "mixed for you" browse page
/// (`FEmusic_mixed_for_you`). Every shelf that page answers is flattened into
/// one responsive artwork grid, deduplicated in order.
///
/// A brand-new account answers that page empty, so the view then falls back to
/// the personalized mix shelves of the home feed rather than showing nothing.
struct MadeForYouView: View {
    /// The page title. "Made for You" by default; a caller embedding the same
    /// mixes under another name passes its own.
    var navigationTitle: String = String(localized: "Made for You")
    @Environment(AuthController.self) private var auth
    @Environment(AppModel.self) private var appModel
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var items: [ShelfCard] = []
    @State private var phase: Phase = .loading
    @State private var dataGeneration: Int64?

    enum Phase { case loading, loaded, failed(String) }

    /// The page inset: 24pt on the Mac and on regular-width iPad, 16pt on a
    /// phone, so the adaptive grid still fits two columns on a compact width.
    private var inset: CGFloat {
        #if os(macOS)
        24
        #else
        sizeClass == .regular ? 24 : 16
        #endif
    }

    var body: some View {
        Group {
            if !auth.signedIn {
                EmptyStateView(
                    icon: Image(.bchLibrary),
                    title: "Sign in for personalized picks",
                    subtitle: "Mixes and supermixes made for you show up here.",
                    buttonTitle: "Sign In"
                ) { auth.loginPresented = true }
            } else {
                content
            }
        }
        .navigationTitle(navigationTitle)
        .dsPageBackground()
        #if os(iOS)
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            TopBarLeadingItems()
            ToolbarItem(placement: .topBarTrailing) {
                TopBarAccountButton()
            }
        }
        #endif
        .task(id: auth.sessionEpoch) { await load() }
        .pageRefreshable { await load(force: true) }
    }

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .loading:
            ScrollView { SkeletonGrid() }
        case .failed(let message):
            EmptyStateView(
                icon: Image(.bchMusicNote),
                title: "Made for You couldn't load",
                subtitle: message,
                buttonTitle: "Retry"
            ) { Task { await load(force: true) } }
        case .loaded:
            if items.isEmpty {
                EmptyStateView(
                    icon: Image(.bchMusicNote),
                    title: "No mixes yet",
                    subtitle: "Listen a little more and your mixes will show up here.",
                    buttonTitle: nil, action: nil
                )
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        #if os(macOS)
                        // The Mac toolbar title is small, so the page carries
                        // its own large bold header; iOS gets the same header
                        // from the large navigation title and must not draw it
                        // twice.
                        Text(navigationTitle)
                            .scaledFont(size: 32, weight: .heavy, relativeTo: .largeTitle)
                            .foregroundStyle(DS.Palette.textPrimary)
                            .padding(.horizontal, inset)
                            .accessibilityAddTraits(.isHeader)
                        #endif
                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: 165, maximum: 215), spacing: 18)],
                            spacing: 24
                        ) {
                            ForEach(items) { card in
                                MadeForYouGridCard(card: card)
                            }
                        }
                        .padding(.horizontal, inset)
                    }
                    .padding(.vertical, 20)
                }
                .background(DS.Palette.base)
            }
        }
    }

    private func load(force: Bool = false) async {
        guard auth.signedIn else { items = []; phase = .loading; return }
        let generation = PageSession.generation()
        if dataGeneration != generation { items = []; dataGeneration = generation }
        if items.isEmpty { phase = .loading }
        do {
            var flattened = flatten(
                try await InnertubeFeed.shared.madeForYou(force: force)
            )
            guard generation == PageSession.generation(), !Task.isCancelled else { return }
            if flattened.isEmpty {
                // A new account has no mixes on the mixed-for-you page yet;
                // the home feed's personalized shelves still carry its picks.
                let home = try await InnertubeFeed.shared.home()
                guard generation == PageSession.generation(), !Task.isCancelled else { return }
                flattened = flatten(home.shelves.filter { isPersonalizedShelf($0) })
            }
            items = flattened
            phase = .loaded
        } catch {
            guard generation == PageSession.generation(), !Task.isCancelled else { return }
            AuthController.reportIfSessionExpired(error)
            if items.isEmpty { phase = .failed(error.localizedDescription) }
        }
    }

    /// Every shelf's cards in order, deduplicated by browse id, then video id,
    /// then the card's own id — the same card can appear on several shelves.
    private func flatten(_ shelves: [FeedShelf]) -> [ShelfCard] {
        var seen = Set<String>()
        var result: [ShelfCard] = []
        for card in shelves.lazy.flatMap(\.items) {
            if let bid = card.browseId, bid == "LM" || bid == "VLLM" { continue }
            let key = card.browseId ?? card.videoId ?? card.id
            if seen.insert(key).inserted { result.append(card) }
        }
        return result
    }

    /// Whether a home-feed shelf is personalized "made for you" content. The
    /// service titles these variously — "My Mix", "My Supermix", "Quick Picks",
    /// recaps, and similar — so this matches the common patterns rather than
    /// one exact string.
    private func isPersonalizedShelf(_ shelf: FeedShelf) -> Bool {
        let title = shelf.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        // Recents and new releases are not "made for you" — they are history
        // and catalogue.
        if title == "recents" || title == "recently played" { return false }
        if title.contains("new release") { return false }
        // Personalized rails.
        if title.contains("mix") { return true }
        if title.contains("quick pick") { return true }
        if title.contains("recap") { return true }
        if title.contains("made for") { return true }
        if title.contains("your ") { return true }
        if title.contains("for you") { return true }
        if title.contains("because you") { return true }
        return false
    }
}

/// One mix in the Made for You grid: a square sleeve that fills its adaptive
/// column rather than a fixed side, with the title and subtitle under it. Tap
/// behaviour and context menu are the ones every shelf card in the app shares
/// (`ShelfCardTap`, `shelfCardContextMenu`), so a mix opens its detail page and
/// a track card starts its radio exactly as it does on Home and Library.
struct MadeForYouGridCard: View {
    let card: ShelfCard
    @Environment(PlaybackController.self) private var controller
    /// Whether the pointer is over the card; the play affordance is a Mac
    /// pointer gesture, so it only ever shows on hover.
    @State private var hovering = false

    /// Whether this card is the track loaded in the player right now.
    private var isCurrentTrack: Bool {
        guard let videoId = card.videoId, !videoId.isEmpty else { return false }
        return controller.current?.id == videoId
    }

    var body: some View {
        ShelfCardTap(card: card) {
            VStack(alignment: .leading, spacing: 10) {
                ArtworkView(url: card.thumbnailUrl, data: nil, side: 215, fill: true)
                    .playlistCover(card.browseId)
                    .aspectRatio(1, contentMode: .fit)
                    .clipShape(artShape)
                    .shadow(color: .black.opacity(0.3), radius: 8, y: 4)
                    .modifier(NowPlayingCardAccent(
                        isCurrent: isCurrentTrack,
                        isPlaying: controller.isPlaying
                    ))
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        HomePinBadge(browseId: card.browseId)
                        Text(card.title)
                            .scaledFont(size: 15, weight: .semibold)
                            .foregroundStyle(isCurrentTrack ? DS.Palette.accent : DS.Palette.textPrimary)
                            .lineLimit(1)
                        if card.isExplicit == true {
                            ExplicitMark(color: DS.Palette.textSubdued, size: 11)
                        }
                    }
                    if let subtitle = card.subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .scaledFont(size: 13)
                            .foregroundStyle(DS.Palette.textSubdued)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(.rect)
        }
        // The play button is its own control over the art's bottom-right corner
        // (hover and keyboard focus on the Mac), running the card's own tap
        // action — only drawn for cards whose tap plays.
        #if os(macOS)
        // A square the width of the cell, top-aligned, is the artwork's box:
        // no measuring needed.
        .overlay(alignment: .top) {
            if shelfCardPlaysDirectly(card, preferTrack: false) != nil {
                Color.clear
                    .aspectRatio(1, contentMode: .fit)
                    .overlay(alignment: .bottomTrailing) {
                        ShelfCardPlayButton(card: card, preferTrack: false, hovering: hovering)
                            .padding(8)
                    }
            }
        }
        #endif
        .padding(10)
        .background {
            RoundedRectangle(cornerRadius: DS.Metrics.panelRadius, style: .continuous)
                .fill(hovering ? DS.Palette.highlight : DS.Palette.surface)
        }
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
        .shelfCardContextMenu(card)
        .shelfCardPlayAction(card)
    }

    private var artShape: AnyShape {
        shelfCardIsArtist(card)
            ? AnyShape(Circle())
            : AnyShape(RoundedRectangle(cornerRadius: DS.Metrics.artRadius, style: .continuous))
    }
}

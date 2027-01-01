import SwiftUI
import BitChordShared

/// Taking a song out of one of the user's playlists. Shared by the song menu,
/// the iPhone swipe and the Mac row's remove button, so all three ask the same
/// question and report the same way.
@MainActor
enum PlaylistRemoval {
    /// Rows already taken out this session, so the playing track does not
    /// offer to remove itself a second time.
    private static var removed = Set<String>()

    /// Where the *playing* track can be removed from: it was started from one
    /// of the user's own playlists and is still that playlist's row.
    static func playing(_ entry: QueueEntry, controller: PlaybackController) -> (browseId: String, setVideoId: String)? {
        guard entry.id == controller.current?.id,
              let browseId = controller.playbackContextID,
              OwnedPlaylistContexts.contains(browseId),
              let setVideoId = entry.setVideoId,
              !removed.contains(setVideoId),
              // A song queued by hand from another list carries that list's row id.
              controller.playbackContextEntries.isEmpty
                || controller.playbackContextEntries.contains(where: { $0.setVideoId == setVideoId })
        else { return nil }
        return (browseId, setVideoId)
    }

    static func confirm(entry: QueueEntry, playlistBrowseId: String, setVideoId: String, toast: ToastCenter) {
        guard let vid = entry.videoId else { return }
        let title = entry.title
        toast.requestConfirmation(ConfirmationRequest(
            title: String(localized: "Remove from playlist?"),
            message: String(localized: "“\(title)” will be removed from this playlist. This cannot be undone."),
            confirm: String(localized: "Remove from Playlist")
        ) {
            Task {
                // These wrappers return nil on success and the failure
                // message otherwise, so the toast reports whichever came
                // back rather than assuming the write landed.
                if let failure = await LibraryActions.removeFromPlaylist(
                    playlistId: playlistBrowseId, setVideoId: setVideoId, videoId: entry.removedVideoId ?? vid
                ) {
                    toast.show(String(localized: "Couldn't remove it — \(failure)"), kind: .failure)
                } else {
                    removed.insert(setVideoId)
                    toast.show(String(localized: "Removed from playlist"))
                }
            }
        })
    }
}

/// Apple equivalent of upstream `SongActionsSheet` / `BrowseActionsSheet`:
/// context menu on both platforms, swipe actions on iOS.
struct SongActionButtons: View {
    let entry: QueueEntry
    var playlistBrowseId: String? = nil
    var setVideoId: String? = nil
    var playlistOwned: Bool = false
    var showSleepTimer: Bool = true
    var showDebugLog: Bool = false
    @Environment(PlaybackController.self) private var controller
    @Environment(AuthController.self) private var auth
    @Environment(AppModel.self) private var appModel
    @Environment(ToastCenter.self) private var toast

    var body: some View {
        let _ = LikeStore.shared.epoch
        Button("Play", systemImage: "play.fill") { controller.play([entry], at: 0) }
        Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") {
            controller.playNext(entry)
            toast.queueNotice(String(localized: "Playing next: \(entry.title)"))
        }
        Button("Add to Queue", systemImage: "text.badge.plus") {
            controller.addToQueue(entry)
            toast.queueNotice(String(localized: "Added to queue: \(entry.title)"))
        }
        Button("Start Radio", systemImage: "dot.radiowaves.left.and.right") { controller.playRadio(entry) }
        if auth.signedIn, let vid = entry.videoId {
            Divider()
            let rating = LibraryActions.cachedLike(vid)
            Button(SongRatingActions.likeTitle(status: rating), systemImage: rating == "LIKE" ? "star.fill" : "star") {
                Task { await SongRatingActions.toggleLike(videoId: vid, controller: controller, toast: toast) }
            }
            Button(SongRatingActions.dislikeTitle(status: rating), systemImage: rating == "DISLIKE" ? "hand.thumbsdown.fill" : "hand.thumbsdown") {
                Task { await SongRatingActions.toggleDislike(videoId: vid, controller: controller, toast: toast) }
            }
            Button("Add to Playlist…", systemImage: "music.note.list") {
                appModel.playlistPicker = PlaylistPickerRequest(videoId: vid, title: entry.title)
            }
            if playlistOwned, let setVideoId, let playlistBrowseId {
                Button("Remove from Playlist", systemImage: "trash", role: .destructive) {
                    PlaylistRemoval.confirm(entry: entry, playlistBrowseId: playlistBrowseId,
                                            setVideoId: setVideoId, toast: toast)
                }
            } else if playlistBrowseId == nil, let target = PlaylistRemoval.playing(entry, controller: controller) {
                Button("Remove from Playlist", systemImage: "trash", role: .destructive) {
                    PlaylistRemoval.confirm(entry: entry, playlistBrowseId: target.browseId,
                                            setVideoId: target.setVideoId, toast: toast)
                }
            }
        }
        // Revert / upgrade are two halves of one decision, so they are offered on
        // opposite sides of it and never both. Upstream gates them on the
        // player's copy of the track specifically — a row opened from a list has
        // no stream to change, and a track playing off a file the listener saved
        // has nothing a substitute could replace. The controller holds both
        // answers so the menu cannot disagree with the resolution path about
        // what a revert means.
        if entry.id == controller.current?.id {
            if controller.songVersions[entry.id] != nil {
                Divider()
                Button("Convert to Audio", systemImage: "music.note") {
                    controller.playSongVersion()
                }
            }
            if controller.canRevertToOriginal {
                Divider()
                Button("Revert to Original", systemImage: "arrow.uturn.backward") { controller.revertToOriginal() }
            }
            if controller.canUpgradeQuality {
                Divider()
                Button("Upgrade Quality", systemImage: "arrow.up.to.line") { controller.upgradeQuality() }
            }
        }
        if !entry.isLocal {
            downloadRow(entry)
        }
        if WebDavStore.shared.canUpload(path: entry.source, id: entry.id) {
            Button("Upload to WebDAV", systemImage: "arrow.up.doc") {
                toast.show(String(localized: "Uploading \(entry.title)…"), kind: .info)
                Task {
                    do {
                        let fileName = try await WebDavStore.shared.upload(
                            path: entry.source, title: entry.title, artist: entry.artist
                        )
                        toast.show(String(localized: "Uploaded \(fileName)"), kind: .success)
                    } catch {
                        toast.show(error.localizedDescription, kind: .failure)
                    }
                }
            }
        }
        if let albumId = entry.albumId {
            Button("Open Album", systemImage: "square.stack") {
                appModel.openPage(browseId: albumId, title: entry.albumName ?? String(localized: "Album"))
            }
        }
        OpenArtistAction(artist: entry.artist, artistId: entry.artistId)
        if SongInfoLoader.supports(entry) {
            Button("Song Info…", systemImage: "info.circle") {
                SongInfoPresenter.shared.show(entry)
            }
        }
        ShareLink(item: shareURL) {
            Label("Share", systemImage: "square.and.arrow.up")
        }
        if showSleepTimer {
            SleepTimerMenu()
        }
        if showDebugLog {
            Button("Track Log…", systemImage: "doc.text.magnifyingglass") {
                toast.showTrackLog(entry)
            }
        }
    }

    private var shareURL: URL {
        if let vid = entry.videoId {
            return URL(string: "https://music.youtube.com/watch?v=\(vid)")!
        }
        return URL(string: "https://music.youtube.com")!
    }

    /// Upstream's `DownloadRow`: the one row that tells the truth about where
    /// this song's download is — queued (Cancel), running (Count), failed
    /// (Retry), saved (Delete) — instead of a Download button that lies the
    /// moment a download exists. The label is read when the menu opens; a
    /// context menu does not re-render live.
    @ViewBuilder
    private func downloadRow(_ entry: QueueEntry) -> some View {
        let store = DownloadStore.shared
        let asset = store.asset(for: entry)
        let activeJob = store.jobs.first { job in
            job.entry.source == entry.source && job.entry.id == entry.id
                && (job.status == .queued || job.status == .running)
        }
        let failedJob = store.jobs.first { job in
            job.entry.source == entry.source && job.entry.id == entry.id && job.status == .failed
        }
        if let activeJob {
            Button("Cancel Download", systemImage: "xmark.circle") {
                store.cancel(activeJob.id)
                toast.show(String(localized: "Cancelled \(entry.title)"))
            }
        } else if let failedJob {
            Button("Retry Download", systemImage: "arrow.clockwise") {
                // The same switch the fresh download shows: a retry can be
                // refused on metered data like anything else.
                switch store.download(entry) {
                case .started:
                    toast.show(String(localized: "Retrying \(entry.title)"))
                case .blockedByWifiOnly:
                    toast.show(String(localized: "Downloads are limited to Wi-Fi. Turn that off in Settings to use mobile data."), kind: .failure)
                case .alreadyExists:
                    toast.show(String(localized: "\(entry.title) is already downloading or downloaded"), kind: .info)
                case .ignoredLocalTrack:
                    break
                }
            }
        } else if let asset {
            Button("Delete Download", systemImage: "trash", role: .destructive) {
                let title = entry.title
                toast.requestConfirmation(ConfirmationRequest(
                    title: String(localized: "Delete the download?"),
                    message: String(localized: "“\(title)” will be removed from this device. It will download again when played."),
                    confirm: String(localized: "Delete Download")
                ) {
                    DownloadStore.shared.delete(asset.path)
                    toast.show(String(localized: "Deleted \(title)"))
                })
            }
        } else {
            Button("Download", systemImage: "arrow.down.to.line") {
                SongRatingActions.startDownload(entry, toast: toast)
            }
        }
    }
}

#if os(macOS)
/// macOS popover counterpart to `NowPlayingMoreMenuContent`. AppKit's `NSMenu`
/// strips `ControlGroup` and `systemImage` icons on borderless menus, so macOS
/// presents a compact SwiftUI popover with the same top Like / Dislike / Share
/// symbol bar and crisp SF Symbol icons on every row.
struct NowPlayingMorePopover: View {
    let entry: QueueEntry
    @Binding var isPresented: Bool
    @Binding var showSpeedPitch: Bool
    @Binding var showLyricsOffset: Bool
    @Binding var showPipeline: Bool
    @Binding var showOutputDevice: Bool

    @Environment(PlaybackController.self) private var controller
    @Environment(AuthController.self) private var auth
    @Environment(AppModel.self) private var appModel
    @Environment(ToastCenter.self) private var toast

    @State private var sleepExpanded = false

    var body: some View {
        let _ = LikeStore.shared.epoch
        let vid = entry.videoId
        let rating = vid.map { LibraryActions.cachedLike($0) }
        let liked = rating == "LIKE"
        let disliked = rating == "DISLIKE"

        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                // Top 3-symbol action bar: Like, Dislike, Share.
                if auth.signedIn, let vid {
                    HStack(spacing: 6) {
                        popoverTopIcon(
                            systemImage: liked ? "star.fill" : "star",
                            label: liked ? String(localized: "Remove Like") : String(localized: "Like"),
                            active: liked
                        ) {
                            isPresented = false
                            Task { await SongRatingActions.toggleLike(videoId: vid, controller: controller, toast: toast) }
                        }

                        popoverTopIcon(
                            systemImage: disliked ? "hand.thumbsdown.fill" : "hand.thumbsdown",
                            label: disliked ? String(localized: "Undo Dislike") : String(localized: "Dislike"),
                            active: disliked
                        ) {
                            isPresented = false
                            Task { await SongRatingActions.toggleDislike(videoId: vid, controller: controller, toast: toast) }
                        }

                        ShareLink(item: shareURL) {
                            Image(systemName: "square.and.arrow.up")
                                .scaledFont(size: 14, weight: .semibold)
                                .foregroundStyle(DS.Palette.textPrimary)
                                .frame(maxWidth: .infinity)
                                .frame(height: 34)
                                .background(DS.Palette.highlight, in: RoundedRectangle(cornerRadius: DS.Metrics.artRadius, style: .continuous))
                                .contentShape(.rect)
                        }
                        .buttonStyle(PlayerPressStyle(halo: false))
                        .help("Share")
                        .accessibilityLabel("Share")
                    }
                    .padding(.bottom, 4)
                } else {
                    ShareLink(item: shareURL) {
                        HStack(spacing: 10) {
                            Image(systemName: "square.and.arrow.up")
                                .scaledFont(size: 13, weight: .medium)
                                .frame(width: 18)
                            Text("Share")
                                .font(.system(size: 13))
                            Spacer()
                        }
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }

                Divider().padding(.vertical, 4)

                // Quality / format.
                if entry.id == controller.current?.id {
                    if controller.canUpgradeQuality {
                        popoverRow(String(localized: "Upgrade Quality"), systemImage: "sparkles") {
                            controller.upgradeQuality()
                        }
                    }
                    if controller.songVersions[entry.id] != nil {
                        popoverRow(String(localized: "Convert to Audio"), systemImage: "music.note") {
                            controller.playSongVersion()
                        }
                    }
                    if controller.canRevertToOriginal {
                        popoverRow(String(localized: "Revert to Original"), systemImage: "arrow.uturn.backward") {
                            controller.revertToOriginal()
                        }
                    }
                    if controller.canUpgradeQuality || controller.songVersions[entry.id] != nil || controller.canRevertToOriginal {
                        Divider().padding(.vertical, 4)
                    }
                }

                // Library & queue.
                popoverRow(String(localized: "Play Next"), systemImage: "text.line.first.and.arrowtriangle.forward") {
                    controller.playNext(entry)
                    toast.queueNotice(String(localized: "Playing next: \(entry.title)"))
                }
                popoverRow(String(localized: "Add to Queue"), systemImage: "text.badge.plus") {
                    controller.addToQueue(entry)
                    toast.queueNotice(String(localized: "Added to queue: \(entry.title)"))
                }
                popoverRow(String(localized: "Start Radio"), systemImage: "dot.radiowaves.left.and.right") {
                    controller.playRadio(entry)
                }
                if auth.signedIn, let vid {
                    popoverRow(String(localized: "Add to Playlist…"), systemImage: "music.note.list") {
                        appModel.playlistPicker = PlaylistPickerRequest(videoId: vid, title: entry.title)
                    }
                    if let target = PlaylistRemoval.playing(entry, controller: controller) {
                        popoverRow(String(localized: "Remove from Playlist"), systemImage: "minus.circle", destructive: true) {
                            PlaylistRemoval.confirm(entry: entry, playlistBrowseId: target.browseId,
                                                    setVideoId: target.setVideoId, toast: toast)
                        }
                    }
                }
                if !entry.isLocal {
                    popoverDownloadRow
                }
                if let vid, StreamFileCache.shared.path(for: vid) != nil {
                    popoverRow(String(localized: "Remove from Cache"), systemImage: "trash", destructive: true) {
                        Task { await StreamFileCache.shared.remove(vid) }
                        toast.show(String(localized: "Removed from cache"))
                    }
                }

                // Navigation.
                if entry.albumId != nil || entry.artistId != nil {
                    Divider().padding(.vertical, 4)
                    if let albumId = entry.albumId {
                        popoverRow(String(localized: "Open Album"), systemImage: "square.stack") {
                            appModel.openPage(browseId: albumId, title: entry.albumName ?? String(localized: "Album"))
                        }
                    }
                    // A collaboration credits several artists; a flat popover
                    // cannot nest a picker, so each credit gets its own row.
                    let credits = CreditedArtists.split(entry.artist, primaryArtistId: entry.artistId)
                    if credits.count > 1 {
                        ForEach(credits, id: \.name) { credit in
                            popoverRow(String(localized: "Open \(credit.name)"), systemImage: "person.crop.circle") {
                                appModel.openArtist(named: credit.name, knownId: credit.browseId)
                            }
                        }
                    } else if let artistId = entry.artistId {
                        popoverRow(String(localized: "Open Artist"), systemImage: "person.crop.circle") {
                            appModel.openPage(browseId: artistId, title: entry.artist)
                        }
                    }
                }
                if SongInfoLoader.supports(entry) {
                    popoverRow(String(localized: "Song Info…"), systemImage: "info.circle") {
                        SongInfoPresenter.shared.show(entry)
                    }
                }

                Divider().padding(.vertical, 4)

                // Player tools.
                if controller.bestPartMs != nil, entry.id == controller.current?.id {
                    popoverRow(String(localized: "Skip to Best Part"), systemImage: "forward.end") {
                        controller.skipToBestPart()
                    }
                }
                popoverRow(String(localized: "Track Log…"), systemImage: "info.circle") {
                    toast.showTrackLog(entry)
                }

                // Inline expandable Sleep Timer.
                PopoverMenuRow(
                    title: controller.sleepTimerStatus.map { String(localized: "Sleep timer · \($0)") } ?? String(localized: "Sleep timer"),
                    systemImage: "moon.zzz",
                    trailingSystemImage: sleepExpanded ? "chevron.down" : "chevron.right"
                ) {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        sleepExpanded.toggle()
                    }
                }
                if sleepExpanded {
                    VStack(alignment: .leading, spacing: 2) {
                        popoverRow(String(localized: "Sleep 15 min"), systemImage: "clock") { controller.startSleep(minutes: 15) }
                        popoverRow(String(localized: "Sleep 30 min"), systemImage: "clock") { controller.startSleep(minutes: 30) }
                        popoverRow(String(localized: "Sleep 45 min"), systemImage: "clock") { controller.startSleep(minutes: 45) }
                        popoverRow(String(localized: "Sleep 60 min"), systemImage: "clock") { controller.startSleep(minutes: 60) }
                        popoverRow(String(localized: "Stop after this track"), systemImage: "stop.circle") { controller.startSleepAfterTrack() }
                        if controller.sleepTimerStatus != nil {
                            popoverRow(String(localized: "Cancel timer"), systemImage: "xmark.circle", destructive: true) {
                                controller.cancelSleep()
                            }
                        }
                    }
                    .padding(.leading, 14)
                }

                popoverRow(String(localized: "Speed & Pitch…"), systemImage: "gauge.with.needle") {
                    DispatchQueue.main.async { showSpeedPitch = true }
                }
                if !controller.displayedLyrics.isEmpty {
                    popoverRow(String(localized: "Lyrics Offset…"), systemImage: "text.quote") {
                        DispatchQueue.main.async { showLyricsOffset = true }
                    }
                }
                popoverRow(String(localized: "Audio Output…"), systemImage: "headphones") {
                    DispatchQueue.main.async { showOutputDevice = true }
                }
                popoverRow(String(localized: "Audio Pipeline…"), systemImage: "waveform.path.ecg") {
                    DispatchQueue.main.async { showPipeline = true }
                }
            }
            .padding(8)
        }
        .frame(width: 244)
        .frame(maxHeight: 480)
    }

    private var shareURL: URL {
        if let vid = entry.videoId {
            return URL(string: "https://music.youtube.com/watch?v=\(vid)")!
        }
        return URL(string: "https://music.youtube.com")!
    }

    private func popoverTopIcon(
        systemImage: String,
        label: String,
        active: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .scaledFont(size: 14, weight: .semibold)
                .foregroundStyle(active ? DS.Palette.accent : DS.Palette.textPrimary)
                .frame(maxWidth: .infinity)
                .frame(height: 34)
                .background(active ? DS.Palette.press : DS.Palette.highlight, in: RoundedRectangle(cornerRadius: DS.Metrics.artRadius, style: .continuous))
                .contentShape(.rect)
        }
        .buttonStyle(PlayerPressStyle(halo: false))
        .help(label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func popoverRow(
        _ title: String,
        systemImage: String,
        destructive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        PopoverMenuRow(title: title, systemImage: systemImage, destructive: destructive) {
            isPresented = false
            action()
        }
    }

    @ViewBuilder
    private var popoverDownloadRow: some View {
        let store = DownloadStore.shared
        let asset = store.asset(for: entry)
        let activeJob = store.jobs.first { job in
            job.entry.source == entry.source && job.entry.id == entry.id
                && (job.status == .queued || job.status == .running)
        }
        let failedJob = store.jobs.first { job in
            job.entry.source == entry.source && job.entry.id == entry.id && job.status == .failed
        }
        if let activeJob {
            popoverRow(String(localized: "Cancel Download"), systemImage: "xmark.circle") {
                store.cancel(activeJob.id)
                toast.show(String(localized: "Cancelled \(entry.title)"))
            }
        } else if let failedJob {
            popoverRow(String(localized: "Retry Download"), systemImage: "arrow.clockwise") {
                switch store.download(entry) {
                case .started:
                    toast.show(String(localized: "Retrying \(entry.title)"))
                case .blockedByWifiOnly:
                    toast.show(String(localized: "Downloads are limited to Wi-Fi. Turn that off in Settings to use mobile data."), kind: .failure)
                case .alreadyExists:
                    toast.show(String(localized: "\(entry.title) is already downloading or downloaded"), kind: .info)
                case .ignoredLocalTrack:
                    break
                }
            }
        } else if let asset {
            popoverRow(String(localized: "Delete Download"), systemImage: "trash", destructive: true) {
                let title = entry.title
                toast.requestConfirmation(ConfirmationRequest(
                    title: String(localized: "Delete the download?"),
                    message: String(localized: "“\(title)” will be removed from this device. It will download again when played."),
                    confirm: String(localized: "Delete Download")
                ) {
                    DownloadStore.shared.delete(asset.path)
                    toast.show(String(localized: "Deleted \(title)"))
                })
            }
        } else {
            popoverRow(String(localized: "Download"), systemImage: "arrow.down.to.line") {
                SongRatingActions.startDownload(entry, toast: toast)
            }
        }
    }
}

/// The menu's destructive red: the design system's coral on dark, a deeper
/// red on a light popover where the coral would be too faint to read.
private enum MenuPalette {
    static let danger = Color(nsColor: NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) != .aqua
        return NSColor(hex: isDark ? 0xF15E6C : 0xC4283A)
    })
}

private struct PopoverMenuRow: View {
    let title: String
    let systemImage: String
    var destructive: Bool = false
    var trailingSystemImage: String? = nil
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: systemImage)
                    .scaledFont(size: 14, weight: .medium)
                    .foregroundStyle(destructive ? MenuPalette.danger : DS.Palette.textSubdued)
                    .frame(width: 18)
                Text(title)
                    .font(.system(size: 14))
                    .foregroundStyle(destructive ? MenuPalette.danger : DS.Palette.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let trailingSystemImage {
                    Image(systemName: trailingSystemImage)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(DS.Palette.textSubdued)
                }
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 32)
            .background(
                RoundedRectangle(cornerRadius: DS.Metrics.artRadius, style: .continuous)
                    .fill(hovering ? DS.Palette.highlight : Color.clear)
            )
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
#endif

/// The Now Playing `...` floating menu's content: a compact popover with a
/// horizontal `ControlGroup` of the three thumb-actions on top, then grouped
/// sections for everything else. Presented inside a SwiftUI `Menu`, which gives
/// the native floating menu card on both iOS and macOS — no sheet, no
/// scroll-offset bugs.
///
/// Sheet-presenting rows (Speed & Pitch, Lyrics Offset, Audio Output, Audio
/// Pipeline) set a `Binding` the caller owns, dispatched async so the menu
/// finishes dismissing before the sheet presents.
struct NowPlayingMoreMenuContent: View {
    let entry: QueueEntry
    @Binding var showSpeedPitch: Bool
    @Binding var showLyricsOffset: Bool
    @Binding var showPipeline: Bool
    @Binding var showOutputDevice: Bool

    @Environment(PlaybackController.self) private var controller
    @Environment(AuthController.self) private var auth
    @Environment(AppModel.self) private var appModel
    @Environment(ToastCenter.self) private var toast

    var body: some View {
        let _ = LikeStore.shared.epoch
        let vid = entry.videoId
        let rating = vid.map { LibraryActions.cachedLike($0) }
        let liked = rating == "LIKE"
        let disliked = rating == "DISLIKE"

        // Top row: Like / Dislike / Share as a horizontal icon strip. Inside a
        // Menu, ControlGroup renders as the native 3-column top bar and keeps
        // the menu compact. Signed-out listeners get Share as a plain row.
        if auth.signedIn, let vid {
            ControlGroup {
                Button {
                    Task { await SongRatingActions.toggleLike(videoId: vid, controller: controller, toast: toast) }
                } label: {
                    Image(systemName: liked ? "star.fill" : "star")
                }
                .accessibilityLabel(liked ? "Remove Like" : "Like")

                Button {
                    Task { await SongRatingActions.toggleDislike(videoId: vid, controller: controller, toast: toast) }
                } label: {
                    Image(systemName: disliked ? "hand.thumbsdown.fill" : "hand.thumbsdown")
                }
                .accessibilityLabel(disliked ? "Undo Dislike" : "Dislike")

                ShareLink(item: shareURL) {
                    Image(systemName: "square.and.arrow.up")
                }
                .accessibilityLabel("Share")
            }
        } else {
            ShareLink(item: shareURL) {
                Label("Share", systemImage: "square.and.arrow.up")
            }
        }
        Divider()

        // Quality / format — only for the track actually playing, same gate as
        // SongActionButtons: a row opened from a list has no stream to change.
        if entry.id == controller.current?.id {
            if controller.canUpgradeQuality {
                Button("Upgrade Quality", systemImage: "sparkles") {
                    controller.upgradeQuality()
                }
            }
            if controller.songVersions[entry.id] != nil {
                Button("Convert to Audio", systemImage: "music.note") {
                    controller.playSongVersion()
                }
            }
            if controller.canRevertToOriginal {
                Button("Revert to Original", systemImage: "arrow.uturn.backward") {
                    controller.revertToOriginal()
                }
            }
            if controller.canUpgradeQuality || controller.songVersions[entry.id] != nil || controller.canRevertToOriginal {
                Divider()
            }
        }

        // Library & queue.
        Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") {
            controller.playNext(entry)
            toast.queueNotice(String(localized: "Playing next: \(entry.title)"))
        }
        Button("Add to Queue", systemImage: "text.badge.plus") {
            controller.addToQueue(entry)
            toast.queueNotice(String(localized: "Added to queue: \(entry.title)"))
        }
        Button("Start Radio", systemImage: "dot.radiowaves.left.and.right") {
            controller.playRadio(entry)
        }
        if auth.signedIn, let vid {
            Button("Add to Playlist…", systemImage: "music.note.list") {
                appModel.playlistPicker = PlaylistPickerRequest(videoId: vid, title: entry.title)
            }
            if let target = PlaylistRemoval.playing(entry, controller: controller) {
                Button("Remove from Playlist", systemImage: "minus.circle", role: .destructive) {
                    PlaylistRemoval.confirm(entry: entry, playlistBrowseId: target.browseId,
                                            setVideoId: target.setVideoId, toast: toast)
                }
            }
        }
        if !entry.isLocal {
            downloadRow
        }
        if let vid, StreamFileCache.shared.path(for: vid) != nil {
            Button("Remove from Cache", systemImage: "trash", role: .destructive) {
                Task { await StreamFileCache.shared.remove(vid) }
                toast.show(String(localized: "Removed from cache"))
            }
        }
        Divider()

        // Navigation.
        if let albumId = entry.albumId {
            Button("Open Album", systemImage: "square.stack") {
                appModel.openPage(browseId: albumId, title: entry.albumName ?? String(localized: "Album"))
            }
        }
        OpenArtistAction(artist: entry.artist, artistId: entry.artistId)
        if SongInfoLoader.supports(entry) {
            Button("Song Info…", systemImage: "info.circle") {
                SongInfoPresenter.shared.show(entry)
            }
        }
        if entry.albumId != nil || entry.artistId != nil {
            Divider()
        }

        // Player tools. Sheet rows dispatch async so the menu tears down
        // before the sheet presents.
        if controller.bestPartMs != nil, entry.id == controller.current?.id {
            Button("Skip to Best Part", systemImage: "forward.end") {
                controller.skipToBestPart()
            }
        }
        Button("Track Log…", systemImage: "info.circle") {
            toast.showTrackLog(entry)
        }
        SleepTimerMenu()
        Button("Speed & Pitch…", systemImage: "gauge.with.needle") {
            DispatchQueue.main.async { showSpeedPitch = true }
        }
        if !controller.displayedLyrics.isEmpty {
            Button("Lyrics Offset…", systemImage: "text.quote") {
                DispatchQueue.main.async { showLyricsOffset = true }
            }
        }
        Button("Audio Output…", systemImage: "headphones") {
            DispatchQueue.main.async { showOutputDevice = true }
        }
        Button("Audio Pipeline…", systemImage: "waveform.path.ecg") {
            DispatchQueue.main.async { showPipeline = true }
        }
    }

    private var shareURL: URL {
        if let vid = entry.videoId {
            return URL(string: "https://music.youtube.com/watch?v=\(vid)")!
        }
        return URL(string: "https://music.youtube.com")!
    }

    /// The same state-aware download row `SongActionButtons` uses: Cancel while
    /// queued/running, Retry on failure, Delete when saved, Download otherwise.
    @ViewBuilder
    private var downloadRow: some View {
        let store = DownloadStore.shared
        let asset = store.asset(for: entry)
        let activeJob = store.jobs.first { job in
            job.entry.source == entry.source && job.entry.id == entry.id
                && (job.status == .queued || job.status == .running)
        }
        let failedJob = store.jobs.first { job in
            job.entry.source == entry.source && job.entry.id == entry.id && job.status == .failed
        }
        if let activeJob {
            Button("Cancel Download", systemImage: "xmark.circle") {
                store.cancel(activeJob.id)
                toast.show(String(localized: "Cancelled \(entry.title)"))
            }
        } else if let failedJob {
            Button("Retry Download", systemImage: "arrow.clockwise") {
                switch store.download(entry) {
                case .started:
                    toast.show(String(localized: "Retrying \(entry.title)"))
                case .blockedByWifiOnly:
                    toast.show(String(localized: "Downloads are limited to Wi-Fi. Turn that off in Settings to use mobile data."), kind: .failure)
                case .alreadyExists:
                    toast.show(String(localized: "\(entry.title) is already downloading or downloaded"), kind: .info)
                case .ignoredLocalTrack:
                    break
                }
            }
        } else if let asset {
            Button("Delete Download", systemImage: "trash", role: .destructive) {
                let title = entry.title
                toast.requestConfirmation(ConfirmationRequest(
                    title: String(localized: "Delete the download?"),
                    message: String(localized: "“\(title)” will be removed from this device. It will download again when played."),
                    confirm: String(localized: "Delete Download")
                ) {
                    DownloadStore.shared.delete(asset.path)
                    toast.show(String(localized: "Deleted \(title)"))
                })
            }
        } else {
            Button("Download", systemImage: "arrow.down.circle") {
                SongRatingActions.startDownload(entry, toast: toast)
            }
        }
    }
}

/// One implementation of "rate the playing track" and "download it".
///
/// A context menu and the Mac's menu bar both act on the current track, and the
/// dislike rule — the second tap is an undo and must **not** skip — is exactly the
/// kind of rule that drifts when it is written twice. Same for the download
/// switches, whose four answers (started, refused on metered data, already there,
/// local track) each have their own answer to the listener.
@MainActor
enum SongRatingActions {
    /// The label, which is upstream's: the second tap is an undo and says so.
    static func likeTitle(status: String) -> String {
        status == "LIKE" ? String(localized: "Remove Like") : String(localized: "Like")
    }

    static func dislikeTitle(status: String) -> String {
        status == "DISLIKE" ? String(localized: "Undo Dislike") : String(localized: "Dislike")
    }

    static func toggleLike(videoId: String, controller: PlaybackController, toast: ToastCenter) async {
        // The optimistic write and its rollback live in
        // `LibraryActions.toggleLike`, and a refusal is said out loud instead of
        // being written to `_`.
        if let failure = await controller.toggleLikeAndWait(videoId: videoId) {
            toast.show(failure, kind: .failure)
        }
    }

    /// Thumb down, and move on if this is the track that is playing.
    ///
    /// The decision is `shouldSkipAfterDislike` in the shared module rather than
    /// anything written here, because it is a rule with an edge case — the second
    /// tap is an undo and must *not* skip — and the edge case is the whole reason
    /// the rule exists. The previous status is read before the write, so the answer
    /// describes what the track was and not what it became.
    static func toggleDislike(videoId: String, controller: PlaybackController, toast: ToastCenter) async {
        let wasDisliked = LibraryActions.cachedLike(videoId) == "DISLIKE"
        let previous = wasDisliked
            ? LikeStatus.dislike
            : (LibraryActions.cachedLike(videoId) == "LIKE" ? LikeStatus.like : .indifferent)
        let next = wasDisliked ? "INDIFFERENT" : "DISLIKE"
        if let failure = await controller.rateTrack(videoId: videoId, status: next) {
            toast.show(failure, kind: .failure)
            return
        }
        let currentId = controller.current?.videoId
        if DislikeSkipKt.shouldSkipAfterDislike(
            previousStatus: previous,
            targetVideoId: videoId,
            currentVideoId: currentId
        ) {
            controller.next()
        }
    }

    /// Ask for a download and say what came of it.
    static func startDownload(_ entry: QueueEntry, toast: ToastCenter) {
        switch DownloadStore.shared.download(entry) {
        case .started:
            toast.show(String(localized: "Downloading \(entry.title)"))
        case .blockedByWifiOnly:
            toast.show(String(localized: "Downloads are limited to Wi-Fi. Turn that off in Settings to use mobile data."), kind: .failure)
        case .alreadyExists:
            toast.show(String(localized: "\(entry.title) is already downloading or downloaded"), kind: .info)
        case .ignoredLocalTrack:
            break
        }
    }
}

/// The card iOS draws above a lifted row's actions, the way Apple Music does:
/// artwork big enough to recognise, then the title and its second line.
///
/// System context menus take an arbitrary view here, and every song, album and
/// playlist menu in the app passes through the modifiers below, so a long press
/// looks the same wherever the row lives.
struct ContextMenuPreview: View {
    var artworkUrl: String?
    var artworkData: Data?
    var title: String
    var subtitle: String?
    /// Artists are drawn round and everything else square, as in the app.
    var roundArtwork: Bool = false

    /// 280 wide, less the 16pt padding either side: the sleeve is the card.
    private let side: CGFloat = 248

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ArtworkView(url: artworkUrl, data: artworkData, side: side)
                .clipShape(roundArtwork
                    ? AnyShape(.circle)
                    : AnyShape(.rect(cornerRadius: DS.Metrics.artRadius, style: .continuous)))
                .shadow(color: .black.opacity(0.5), radius: 18, y: 8)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .scaledFont(size: 16, weight: .bold, relativeTo: .headline)
                    .foregroundStyle(DS.Palette.textPrimary)
                    .lineLimit(2)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .scaledFont(size: 13, relativeTo: .subheadline)
                        .foregroundStyle(DS.Palette.textSubdued)
                        .lineLimit(2)
                }
            }
        }
        .padding(16)
        .frame(width: 280, alignment: .leading)
        .background(DS.Palette.elevated)
    }

    init(artworkUrl: String?, artworkData: Data? = nil, title: String, subtitle: String?, roundArtwork: Bool = false) {
        self.artworkUrl = artworkUrl
        self.artworkData = artworkData
        self.title = title
        self.subtitle = subtitle
        self.roundArtwork = roundArtwork
    }

    init(entry: QueueEntry) {
        self.init(
            artworkUrl: entry.thumbnailUrl, artworkData: entry.artworkData,
            title: entry.title, subtitle: entry.artist.shownArtist
        )
    }

    init(card: ShelfCard, roundArtwork: Bool = false) {
        self.init(
            artworkUrl: card.thumbnailUrl, title: card.title,
            subtitle: card.subtitle, roundArtwork: roundArtwork
        )
    }
}

extension View {
    /// A menu with an Apple Music style lift preview on iOS.
    ///
    /// macOS keeps the plain right-click menu: its context menus are a pointer
    /// gesture with no lift, and the preview view has nothing to attach to.
    @ViewBuilder
    func liftPreview<Menu: View, Preview: View>(
        @ViewBuilder menu: () -> Menu,
        @ViewBuilder preview: () -> Preview
    ) -> some View {
        #if os(iOS)
        contextMenu(menuItems: menu, preview: preview)
        #else
        contextMenu(menuItems: menu)
        #endif
    }

    /// The shared song actions, with the lifted sleeve on iOS.
    func songContextMenu(
        _ entry: QueueEntry,
        playlistBrowseId: String? = nil,
        playlistOwned: Bool = false
    ) -> some View {
        liftPreview {
            SongActionButtons(
                entry: entry, playlistBrowseId: playlistBrowseId,
                setVideoId: entry.setVideoId, playlistOwned: playlistOwned
            )
        } preview: {
            ContextMenuPreview(entry: entry)
        }
    }

    /// A shelf card's actions: the track menu when the card is a track, the
    /// browse menu (play, shuffle, pin, save) when it is a collection.
    func shelfCardContextMenu(_ card: ShelfCard, roundArtwork: Bool = false) -> some View {
        liftPreview {
            ShelfCardActionButtons(card: card)
        } preview: {
            ContextMenuPreview(card: card, roundArtwork: roundArtwork)
        }
    }
}

/// A shelf card's actions, whichever kind of card it is: a card carrying a
/// video id is a track and gets the track menu; everything else is a
/// collection and gets play/shuffle/pin/save.
struct ShelfCardActionButtons: View {
    let card: ShelfCard

    var body: some View {
        if let videoId = card.videoId, !videoId.isEmpty {
            SongActionButtons(entry: QueueEntry.youtube(
                videoId: videoId, title: card.title, artist: card.subtitle ?? "",
                thumbnailUrl: card.thumbnailUrl, isExplicit: card.isExplicit
            ))
        } else {
            BrowseActionButtons(card: card)
        }
    }
}

struct BrowseActionButtons: View {
    let card: ShelfCard
    @Environment(PlaybackController.self) private var controller
    @Environment(AuthController.self) private var auth
    @Environment(AppModel.self) private var appModel
    @Environment(ToastCenter.self) private var toast
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #endif

    var body: some View {
        if let videoId = card.videoId, !videoId.isEmpty {
            let entry = QueueEntry.youtube(
                videoId: videoId, title: card.title, artist: card.subtitle ?? "",
                thumbnailUrl: card.thumbnailUrl, isExplicit: card.isExplicit
            )
            Button("Play", systemImage: "play.fill") { controller.playRadio(entry) }
            Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { controller.playNext(entry) }
            Button("Add to Queue", systemImage: "text.badge.plus") { controller.addToQueue(entry) }
        }
        if let browseId = card.browseId, !browseId.isEmpty {
            #if os(macOS)
            Button("Open in New Window", systemImage: "macwindow.badge.plus") {
                openWindow(
                    id: MacBrowseWindow.sceneID,
                    value: MacBrowseWindowRoute.detail(browseId: browseId, title: card.title)
                )
            }
            #endif
            if browseId.hasPrefix("UC") {
                // Upstream leaves artists out of the browse menu entirely
                // (MainActivity.kt:1851) — there is nothing to download, pin,
                // rename or save about a channel from a card. Ours keeps the
                // one action a card can honestly offer, because a context
                // menu with no rows is worse than a short one.
                Button("Open", systemImage: "arrow.up.right.square") {
                    appModel.openPage(browseId: browseId, title: card.title)
                }
                homePinRow(browseId)
            } else {
                browseRows(browseId)
            }
        }
    }

    @ViewBuilder
    private func browseRows(_ browseId: String) -> some View {
        Button("Open", systemImage: "arrow.up.right.square") {
            appModel.openPage(browseId: browseId, title: card.title)
        }
        Button("Play", systemImage: "play.fill") {
            Task { await playCollection(browseId) }
        }
        ShuffleMenuButton(controller: controller)
        // Pinning is a local list of ids, not an account write — upstream
        // offers it signed out too, and only for playlists
        // (MainActivity.kt:4672).
        if isPlaylist(browseId) {
            let pinned = PlatformSettings.shared.getString(key: "pinned_playlists", default: "")
                .split(separator: ",").map(String.init)
            Button(pinned.contains(browseId) ? "Unpin from Library" : "Pin to Library", systemImage: pinned.contains(browseId) ? "pin.slash" : "pin") {
                if !PlaylistPinning.toggle(browseId: browseId) {
                    appModel.pinLimitAlert = true
                }
            }
        }
        homePinRow(browseId)
        if auth.signedIn {
            if browseId.hasPrefix("VL") || browseId.hasPrefix("PL") {
                Button("Rename Playlist…", systemImage: "pencil") {
                    appModel.playlistRename = PlaylistRenameRequest(browseId: browseId, title: card.title)
                }
                PlaylistCoverMenuItems(playlistId: browseId, title: card.title)
            }
            if browseId.hasPrefix("VL") || browseId.hasPrefix("MPRE") || browseId.hasPrefix("OLAK") {
                Button("Save to Library", systemImage: "plus.app") {
                    Task {
                        let pid = browseId.hasPrefix("VL") ? String(browseId.dropFirst(2)) : browseId
                        _ = await LibraryActions.ratePlaylist(playlistId: pid, saved: true)
                    }
                }
            }
        }
        downloadRow(browseId)
        // Album and playlist only, like upstream's share gate
        // (MainActivity.kt:4747): a channel link is not a thing to pass
        // around, and the other browse kinds have no page of their own.
        if isPlaylist(browseId) {
            ShareLink(item: URL(string: "https://music.youtube.com/playlist?list=\(browseId.hasPrefix("VL") ? String(browseId.dropFirst(2)) : browseId)")!) {
                Label("Share", systemImage: "square.and.arrow.up")
            }
        } else if browseId.hasPrefix("MPRE") || browseId.hasPrefix("OLAK") {
            ShareLink(item: URL(string: "https://music.youtube.com/browse/\(browseId)")!) {
                Label("Share", systemImage: "square.and.arrow.up")
            }
        }
    }

    private func isPlaylist(_ browseId: String) -> Bool {
        browseId.hasPrefix("VL") || browseId.hasPrefix("PL")
    }

    /// Pin to / Unpin from Home, for playlists, albums and artists.
    private func homePinRow(_ browseId: String) -> some View {
        HomePinMenuButton(
            browseId: browseId, title: card.title,
            subtitle: card.subtitle, artworkUrl: card.thumbnailUrl
        )
    }

    /// Shared with the release page's overflow — see [CollectionDownloadActions].
    private func downloadRow(_ browseId: String) -> some View {
        CollectionDownloadActions(browseId: browseId, title: card.title)
    }

    private func playCollection(_ browseId: String) async {
        if controller.isPlaybackContextActive(browseId) {
            if !controller.isPlaybackContextPlaying(browseId) { controller.togglePlayPause() }
            return
        }
        guard let page = try? await InnertubeDetail.shared.browse(browseId: browseId) else { return }
        let entries = page.songs.map { $0.asEntry(fallbackArt: page.thumbnailUrl) }
        if !entries.isEmpty {
            controller.togglePlaybackContext(entries, title: page.title, contextID: browseId, continuationToken: page.continuation)
        }
    }
}

/// Upstream's download-all row carries the collection's state in its label
/// (BrowseActionsSheet.kt:259), and a downloaded collection offers its delete
/// (:309). The label is read when the menu opens — a context menu does not
/// re-render live — and downloading again over an existing collection is a
/// re-sync, which the store dedupes. Shared by the browse menu and the
/// release page's overflow.
struct CollectionDownloadActions: View {
    let browseId: String
    let title: String
    @Environment(ToastCenter.self) private var toast

    var body: some View {
        let store = DownloadStore.shared
        let owner = store.collections.first { $0.browseId == browseId }
        let downloading = owner.map { downloadOwner in
            store.jobs.contains { downloadOwner.requests.contains($0.id) && ($0.status == .queued || $0.status == .running) }
        } ?? false
        let requests = owner?.requests ?? []
        let downloadedCount = store.savedEntries(for: browseId).count
        let downloaded = !requests.isEmpty && downloadedCount == requests.count
        let stateLabel = downloading ? String(localized: "Waiting") : downloaded ? String(localized: "Downloaded") : nil

        Button {
            Task {
                switch await DownloadStore.shared.downloadCollection(browseId: browseId) {
                case .started:
                    toast.show(String(localized: "Downloading \(title)"))
                case .blockedByWifiOnly:
                    toast.show(String(localized: "Downloads are limited to Wi-Fi. Turn that off in Settings to use mobile data."), kind: .failure)
                case .alreadyExists:
                    toast.show(String(localized: "\(title) is already downloading or downloaded"), kind: .info)
                case .ignoredLocalTrack:
                    break
                }
            }
        }
        label: {
            HStack {
                Label("Download All", systemImage: "arrow.down.to.line")
                Spacer()
                if let stateLabel {
                    Text(stateLabel).foregroundStyle(.secondary)
                }
            }
        }

        if let owner, !downloading, owner.requests.allSatisfy({ request in
            store.jobs.first { $0.id == request }?.status != .failed
        }) {
            Button("Delete Download", systemImage: "trash", role: .destructive) {
                toast.requestConfirmation(ConfirmationRequest(
                    title: String(localized: "Delete the download?"),
                    message: String(localized: "The downloaded songs from “\(title)” will be removed from this device and will stream again when played."),
                    confirm: String(localized: "Delete Download")
                ) {
                    DownloadStore.shared.removeOwner(owner.id)
                    toast.show(String(localized: "Deleted \(title)"))
                })
            }
        }
    }
}

struct PlaylistPickerRequest: Identifiable {
    let id = UUID()
    let videoId: String
    let title: String
    /// Opened from a heart: the sheet leads with Liked Music, ticked, so the
    /// like can be undone there and the song added to playlists in one go.
    var fromHeart = false
}

/// Songs added to playlists this session, so the picker shows them as added
/// even before the server's "already in" answer catches up.
@MainActor
private enum PlaylistAddMemo {
    private static var added: [String: Set<String>] = [:]
    private static var generation = PageSession.generation()

    static func record(videoId: String, playlistId: String) {
        reset()
        added[videoId, default: []].insert(playlistId.removingVLPrefix)
    }

    static func playlists(holding videoId: String) -> Set<String> {
        reset()
        return added[videoId] ?? []
    }

    /// Forgets everything when the account changes.
    private static func reset() {
        let now = PageSession.generation()
        if now != generation { added = [:]; generation = now }
    }
}

/// Which of the account's playlists hold a song, read from the playlists
/// themselves. The "save to" endpoint is the quick answer, but when it fails
/// or answers differently the picker used to show no playlist as holding the
/// song, and a second copy could be added. A playlist's songs are kept for the
/// session once read in full, so reopening the picker is instant.
@MainActor
private enum PlaylistMembershipScan {
    private static var cache: [String: Set<String>] = [:]
    private static var generation = PageSession.generation()

    private static func reset() {
        let now = PageSession.generation()
        if now != generation { cache = [:]; generation = now }
    }

    /// An add keeps a cached playlist right without reading it again.
    static func remember(videoId: String, playlistId: String) {
        reset()
        cache[playlistId.removingVLPrefix]?.insert(videoId)
    }

    /// Calls `found` for each playlist (without the VL prefix) holding the
    /// song, three playlists at a time, skipping the ones in `skip`.
    static func scan(_ lists: [UserPlaylistDTO], videoId: String, skip: Set<String>,
                     found: (String) -> Void) async {
        reset()
        let cap = DataSaver.isOn ? 4 : 20
        let ids = lists.map { $0.playlistId.removingVLPrefix }.filter { !skip.contains($0) }
        var unread: [String] = []
        for id in ids {
            if let songs = cache[id] { if songs.contains(videoId) { found(id) } } else { unread.append(id) }
        }
        var start = 0
        while start < unread.count, !Task.isCancelled {
            let batch = Array(unread[start..<min(start + 3, unread.count)])
            start += 3
            await withTaskGroup(of: (String, Set<String>, Bool).self) { group in
                for id in batch {
                    group.addTask { await read(id, pages: cap) }
                }
                for await (id, songs, complete) in group {
                    if complete { cache[id] = songs }
                    if songs.contains(videoId) { found(id) }
                }
            }
        }
    }

    /// The songs of a playlist, `complete` when every page was read.
    private nonisolated static func read(_ id: String, pages cap: Int) async -> (String, Set<String>, Bool) {
        guard let first = try? await InnertubeDetail.shared.browse(browseId: "VL" + id) else { return (id, [], false) }
        var songs = Set(first.songs.map(\.videoId))
        var token = first.continuation
        var seen = Set<String>()
        var pages = 1
        while let next = token, !next.isEmpty, pages < cap, seen.insert(next).inserted, !Task.isCancelled {
            guard let extra = try? await InnertubeDetail.shared.more(token: next) else { return (id, songs, false) }
            songs.formUnion(extra.songs.map(\.videoId))
            token = extra.continuation == next ? nil : extra.continuation
            pages += 1
        }
        return (id, songs, token == nil || token?.isEmpty == true)
    }
}

struct PlaylistPickerView: View {
    let request: PlaylistPickerRequest
    @Environment(\.dismiss) private var dismiss
    @State private var playlists: [UserPlaylistDTO] = []
    @State private var loadingPlaylists = true
    @State private var creatingPlaylist = false
    @State private var title = ""
    @State private var privacy = "PRIVATE"
    @State private var error: String?
    /// Several at once (upstream v1.8): tick the playlists, then Add.
    @State private var selected: Set<String> = []
    /// Playlists that already hold the song, so they show as added.
    @State private var containing: Set<String> = []
    /// Still reading the account's playlists to see which hold the song.
    @State private var scanning = false
    @State private var adding = false
    /// Finds a playlist by name, narrowing the list as it is typed. Ticks on
    /// playlists the search hides are kept — the selection is a set of ids,
    /// not of rows — so a search cannot quietly drop one already chosen
    /// (upstream's `PlaylistSearchField`).
    @State private var query = ""
    /// The Liked Music tick (heart entry only), read from the like cache.
    @State private var liked = false
    @State private var likeBusy = false
    @Environment(PlaybackController.self) private var controller

    /// The playlists the search currently shows.
    private var shownPlaylists: [UserPlaylistDTO] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return playlists }
        return playlists.filter { list in
            words.allSatisfy { list.title.localizedStandardContains($0) }
        }
    }

    /// No song: the sheet only makes a new playlist (the library's "+" and
    /// New Playlist buttons), so there is nothing to add or tick.
    private var createsOnly: Bool { request.videoId.isEmpty }

    var body: some View {
        NavigationStack {
            List {
                if !createsOnly {
                    Section {
                        Label("Adding “\(request.title)”", systemImage: "music.note")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                if request.fromHeart {
                    Section {
                        likedMusicRow
                    }
                }
                Section {
                    if createsOnly || creatingPlaylist {
                        newPlaylistFields
                    } else {
                        Button("New playlist", systemImage: "plus") { creatingPlaylist = true }
                            .disabled(adding)
                    }
                }
                if !createsOnly {
                    playlistChoices
                }
            }
            .navigationTitle(createsOnly ? "New Playlist" : (request.fromHeart ? "Save to" : "Add to Playlist"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    // From the heart the like is already saved; closing is not cancelling.
                    Button(request.fromHeart ? "Done" : "Cancel") { dismiss() }
                }
                if !createsOnly {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(selected.count > 1 ? "Add to \(selected.count)" : "Add") { addToSelected() }
                            .disabled(selected.isEmpty || adding)
                    }
                }
            }
            .task {
                guard !createsOnly else { return }
                liked = request.fromHeart
                async let held = LibraryActions.playlistsContaining(videoId: request.videoId)
                let lists = await LibraryActions.userPlaylists()
                let pins = HomePins.shared.pins.filter { $0.kind == .playlist }.map(\.id)
                func rank(_ list: UserPlaylistDTO) -> Int {
                    pins.firstIndex { $0 == list.playlistId || $0 == "VL" + list.playlistId } ?? pins.count
                }
                // Pinned first. Playlists that hold the song get their own
                // section above, so the order here does not need to change
                // while they are found.
                playlists = lists.sorted { rank($0) < rank($1) }
                loadingPlaylists = false
                let endpoint = await held
                containing = endpoint.union(PlaylistAddMemo.playlists(holding: request.videoId))
                // The playlists' own songs settle it where the quick answer
                // is missing or incomplete.
                scanning = true
                await PlaylistMembershipScan.scan(lists, videoId: request.videoId, skip: containing) { id in
                    containing.insert(id)
                }
                scanning = false
                PlaybackDebugLog.shared.record(
                    "add to playlist: quick answer \(endpoint.count), found in \(containing.count) of \(lists.count) playlists",
                    about: request.videoId)
            }
            .alert("Playlist", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK") { error = nil }
            } message: { Text(error ?? "") }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 480)
        #endif
    }

    @ViewBuilder private var newPlaylistFields: some View {
        TextField("Title", text: $title)
        Picker("Privacy", selection: $privacy) {
            Text("Private").tag("PRIVATE")
            Text("Unlisted").tag("UNLISTED")
            Text("Public").tag("PUBLIC")
        }
        Button("Create") {
            adding = true
            Task {
                let created = await LibraryActions.createPlaylist(
                    title: title,
                    privacy: privacy,
                    videoId: request.videoId.isEmpty ? nil : request.videoId
                )
                adding = false
                if created != nil { dismiss() } else { error = String(localized: "Couldn't create playlist") }
            }
        }
        .disabled(adding || title.trimmingCharacters(in: .whitespaces).isEmpty)
    }

    /// Liked Music as the first destination: ticked when the song is liked;
    /// tapping it likes or unlikes right away.
    private var likedMusicRow: some View {
        Button {
            guard !likeBusy else { return }
            likeBusy = true
            let target = !liked
            liked = target
            Task {
                let isLiked = LibraryActions.cachedLike(request.videoId) == "LIKE"
                var failure: String?
                if isLiked != target {
                    failure = await controller.toggleLikeAndWait(videoId: request.videoId)
                }
                if failure != nil { liked = !target; error = failure }
                likeBusy = false
            }
        } label: {
            HStack {
                Image(systemName: "heart.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(DS.Palette.accent.gradient, in: .rect(cornerRadius: 5))
                    .accessibilityHidden(true)
                Text("Liked Music")
                Spacer()
                Image(systemName: liked ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(liked ? DS.Palette.accent : .secondary)
                    .font(.title3)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(liked ? .isSelected : [])
        .accessibilityHint(liked ? "Removes the song from Liked Music" : "Saves the song to Liked Music")
    }

    private func alreadyIn(_ list: UserPlaylistDTO) -> Bool {
        containing.contains(list.playlistId.removingVLPrefix)
    }

    @ViewBuilder
    private var playlistChoices: some View {
        let matches = shownPlaylists
        let shownHolding = matches.filter(alreadyIn)
        // Where the song already is comes first, on its own: seen at a glance,
        // and nothing there can be ticked (no second copy).
        if !shownHolding.isEmpty {
            Section {
                ForEach(shownHolding) { list in playlistRow(list) }
            } header: {
                Label("Already in \(shownHolding.count == 1 ? "1 playlist" : "\(shownHolding.count) playlists")",
                      systemImage: "checkmark.circle.fill")
                    .foregroundStyle(DS.Palette.accent)
            }
        }
        Section {
            if loadingPlaylists { ProgressView() } else if playlists.isEmpty { Text("No playlists found") }
            if !playlists.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Find a playlist", text: $query)
                        .textFieldStyle(.plain)
                    if !query.isEmpty {
                        Button {
                            query = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear playlist search")
                    }
                }
            }
            if matches.isEmpty && !playlists.isEmpty {
                Text("No playlists match “\(query.trimmingCharacters(in: .whitespaces))”.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            ForEach(matches.filter { !alreadyIn($0) }) { list in playlistRow(list) }
        } header: {
            HStack(spacing: 8) {
                Text(shownHolding.isEmpty ? "Your playlists" : "Add to")
                if scanning {
                    ProgressView().controlSize(.small)
                    Text("Checking which have this song…").font(.caption).textCase(nil)
                }
            }
        }
    }

    private func playlistRow(_ list: UserPlaylistDTO) -> some View {
        Button {
            if selected.contains(list.playlistId) {
                selected.remove(list.playlistId)
            } else {
                selected.insert(list.playlistId)
            }
        } label: {
            HStack {
                ArtworkView(url: list.thumbnailUrl, data: nil, side: 44)
                    .playlistCover(list.playlistId)
                    .clipShape(.rect(cornerRadius: 5))
                    .accessibilityHidden(true)
                VStack(alignment: .leading) {
                    Text(list.title)
                    if alreadyIn(list) {
                        Text("Already added").font(.caption).foregroundStyle(DS.Palette.accent)
                    } else if !list.subtitle.isEmpty {
                        Text(list.subtitle).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if alreadyIn(list) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(DS.Palette.accent)
                        .font(.title3)
                        .accessibilityLabel("Already in this playlist")
                } else {
                    Image(systemName: selected.contains(list.playlistId) ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(selected.contains(list.playlistId) ? DS.Palette.accent : .secondary)
                        .font(.title3)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(adding || alreadyIn(list))
        .accessibilityAddTraits(selected.contains(list.playlistId) || alreadyIn(list) ? .isSelected : [])
    }

    /// Adds to every ticked playlist in parallel; stays open naming any that
    /// refused, so a partial success is not reported as a whole one.
    private func addToSelected() {
        // Never add a second copy to a playlist that already holds the song.
        let ids = selected.filter { !containing.contains($0.removingVLPrefix) }
        guard !ids.isEmpty else { selected = []; return }
        adding = true
        let videoId = request.videoId
        Task {
            let failures = await withTaskGroup(of: (String, String?).self) { group in
                for id in ids {
                    group.addTask { (id, await LibraryActions.addToPlaylist(playlistId: id, videoId: videoId)) }
                }
                var failed: [String] = []
                for await (id, err) in group {
                    if err == nil {
                        PlaylistAddMemo.record(videoId: videoId, playlistId: id)
                        PlaylistMembershipScan.remember(videoId: videoId, playlistId: id)
                    } else { failed.append(id) }
                }
                return failed
            }
            adding = false
            if failures.isEmpty {
                dismiss()
            } else {
                let names = playlists.filter { failures.contains($0.playlistId) }.map(\.title)
                error = String(localized: "Couldn't add to ") + names.joined(separator: ", ")
                selected = Set(failures)
            }
        }
    }
}

struct SleepTimerMenu: View {
    @Environment(PlaybackController.self) private var controller

    var body: some View {
        Menu {
            Button("Sleep 15 min") { controller.startSleep(minutes: 15) }
            Button("Sleep 30 min") { controller.startSleep(minutes: 30) }
            Button("Sleep 45 min") { controller.startSleep(minutes: 45) }
            Button("Sleep 60 min") { controller.startSleep(minutes: 60) }
            Button("Stop after this track") { controller.startSleepAfterTrack() }
            if controller.sleepTimerStatus != nil {
                Button("Cancel timer", role: .destructive) { controller.cancelSleep() }
            }
        } label: {
            if let status = controller.sleepTimerStatus {
                Label("Sleep timer · \(status)", systemImage: "moon.zzz")
            } else {
                Label("Sleep timer", systemImage: "moon.zzz")
            }
        }
    }
}

struct PlaylistRenameRequest: Identifiable {
    let id = UUID()
    let browseId: String
    let title: String
}

struct RenamePlaylistAlert: View {
    @Environment(AppModel.self) private var appModel
    @Environment(ToastCenter.self) private var toast
    @State private var title = ""

    var body: some View {
        TextField("Title", text: $title)
            .onAppear { title = appModel.playlistRename?.title ?? "" }
        Button("Save") {
            if let req = appModel.playlistRename {
                let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty {
                    Task {
                        if let failure = await LibraryActions.renamePlaylist(playlistId: req.browseId, title: name) {
                            toast.show(String(localized: "Couldn't rename it — \(failure)"), kind: .failure)
                        } else {
                            toast.show(String(localized: "Renamed to \(name)"))
                            NotificationCenter.default.post(name: .libraryPlaylistsChanged, object: nil)
                        }
                    }
                }
            }
            appModel.playlistRename = nil
        }
        Button("Cancel", role: .cancel) { appModel.playlistRename = nil }
    }
}

/// Upstream `ConfirmationAlert`: a two-action confirmation in the Apple idiom.
///
/// Presented from `ToastHost` via a `ConfirmationRequest` (see `ToastCenter`),
/// because the destructive actions it guards — remove from playlist, clear
/// queue, delete download — are raised from song menus whose content is torn
/// down on tap. Title names the action, the message names what is lost, and the
/// destructive button carries the verb — so the reader never confirms a
/// sentence they did not read.
struct ConfirmationDialog<ConfirmLabel: View>: View {
    let title: String
    let message: String
    let destructive: Bool
    @ViewBuilder let confirmLabel: () -> ConfirmLabel
    let onConfirm: () -> Void
    @Environment(\.dismiss) private var dismiss

    /// Convenience for the common text-labelled case.
    init(
        title: String,
        message: String,
        confirm: String,
        destructive: Bool = true,
        onConfirm: @escaping () -> Void
    ) where ConfirmLabel == Text {
        self.title = title
        self.message = message
        self.destructive = destructive
        self.confirmLabel = { Text(confirm) }
        self.onConfirm = onConfirm
    }

    init(
        title: String,
        message: String,
        destructive: Bool = true,
        onConfirm: @escaping () -> Void,
        @ViewBuilder confirmLabel: @escaping () -> ConfirmLabel
    ) {
        self.title = title
        self.message = message
        self.destructive = destructive
        self.confirmLabel = confirmLabel
        self.onConfirm = onConfirm
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 10) {
                Text(title)
                    .scaledFont(size: 22, weight: .bold, relativeTo: .title3)
                    .foregroundStyle(DS.Palette.textPrimary)
                Text(message)
                    .scaledFont(size: 14, relativeTo: .subheadline)
                    .foregroundStyle(DS.Palette.textSubdued)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                // The confirm is a solid pill with dark text: the red for a
                // destructive verb, otherwise the page's white; never white
                // text on a bright fill.
                Button(action: { onConfirm(); dismiss() }) {
                    confirmLabel()
                        .scaledFont(size: 15, weight: .bold, relativeTo: .body)
                        .foregroundStyle(destructive ? Color.black : DS.Palette.base)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 44)
                        .background(Capsule().fill(destructive ? DS.Palette.danger : DS.Palette.textPrimary))
                        .contentShape(Capsule())
                }
                .buttonStyle(DSPressScale(scale: 0.98))
                Button(role: .cancel) { dismiss() } label: {
                    Text("Cancel")
                        .scaledFont(size: 15, weight: .bold, relativeTo: .body)
                        .foregroundStyle(DS.Palette.textPrimary)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 44)
                        .contentShape(Capsule())
                }
                .buttonStyle(DSPressScale(scale: 0.98))
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(DS.Palette.elevated.ignoresSafeArea())
            .navigationTitle("Confirm")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
        }
        #if os(macOS)
        .frame(minWidth: 340, minHeight: 220)
        #endif
    }
}

/// Upstream song-menu "Track Log": the last playback-engine events for one track.
///
/// The lines are the real `PlaybackDebugLog` ring filtered to this track's
/// identifiers — the same lines "Copy Log" used to copy whole — newest last, so
/// the story of a resolve/upgrade/swap reads top to bottom. A track the engine
/// has never touched has no lines, and says so rather than showing a sample.
struct TrackLogSheet: View {
    let entry: QueueEntry
    @Environment(\.dismiss) private var dismiss
    @Environment(ToastCenter.self) private var toast

    var body: some View {
        NavigationStack {
            Group {
                if lines.isEmpty {
                    ContentUnavailableView(
                        "No log lines for this track",
                        systemImage: "doc.text.magnifyingglass",
                        description: Text("The engine has not logged anything about “\(entry.title)” yet.")
                    )
                } else {
                    List(lines, id: \.self) { line in
                        Text(line)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                    }
                    #if os(iOS)
                    .listStyle(.plain)
                    #endif
                }
            }
            .navigationTitle("Track Log")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                if !lines.isEmpty {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Copy") {
                            PlayerParity.copyToPasteboard(lines.joined(separator: "\n"))
                            toast.show(String(localized: "Track log copied"))
                        }
                    }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 420)
        #endif
    }

    /// Every ring line that names this track, oldest first.
    ///
    /// Matched on both the YouTube id and the queue id because the engine logs
    /// whichever identifier the decision was made with — a resolve names the
    /// videoId, a queue move the entry id — and matching one would drop the
    /// other's half of the story.
    private var lines: [String] {
        let dump = PlaybackDebugLog.shared.dump()
        guard !dump.isEmpty else { return [] }
        let needles = [entry.videoId, entry.id].compactMap { $0 }.filter { !$0.isEmpty }
        return dump.split(separator: "\n").map(String.init).filter { line in
            needles.contains { line.contains($0) }
        }
    }
}

/// Upstream `SpotifyCanvasAuthScreen`: the full Canvas setup, Apple Settings style.
///
/// The `sp_dc` cookie (persisted through the shared settings like the rest of
/// the canvas configuration), plus the two switches upstream puts on the same
/// screen: auto-hide the motion art when the still sleeve tells the story, and
/// prefer Spotify's catalogue when looking motion art up. The lookup itself runs
/// in the shared `CanvasBridge`, which reads these same keys — so these rows
/// steer the selection logic rather than duplicating it.
struct SpotifyCanvasSettingsView: View {
    @State private var cookie = PlatformSettings.shared.getString(key: "spotify_spdc_token", default: "")
    @State private var autoHide = PlatformSettings.shared.getBoolean(key: "canvas_autohide", default: false)
    @State private var prioritizeSpotify = PlatformSettings.shared.getBoolean(key: "prioritize_spotify_canvas", default: false)

    /// Whether motion art should play over this track right now.
    ///
    /// The still sleeve wins when auto-hide is on and nothing is moving — the
    /// caller decides what "nothing is moving" means for the artwork it holds.
    static func shouldShowCanvas(hasCanvasURL: Bool) -> Bool {
        guard PlatformSettings.shared.getBoolean(key: "animated_canvas", default: true) else { return false }
        if PlatformSettings.shared.getBoolean(key: "canvas_autohide", default: false), !hasCanvasURL {
            return false
        }
        return hasCanvasURL
    }

    var body: some View {
        Form {
            Section {
                SecureField("sp_dc cookie", text: $cookie)
                    #if os(iOS)
                    .textContentType(.password)
                    #endif
            } header: {
                Text("Spotify Cookie")
            } footer: {
                Text("Paste the sp_dc cookie from an open Spotify web session. BitChord uses it only to look up looping motion art. Leave blank to skip.")
            }
            Section {
                Toggle("Auto-hide motion art", isOn: $autoHide)
                Toggle("Prefer Spotify catalogue", isOn: $prioritizeSpotify)
            } footer: {
                Text("Auto-hide keeps the still sleeve when no motion clip was found. Prefer Spotify asks Spotify's catalogue first when looking one up.")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Spotify Canvas")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .onChange(of: cookie) { _, value in AppSettings.shared.setSpotifySpdc(value: value) }
        .onChange(of: autoHide) { _, value in PlatformSettings.shared.putBoolean(key: "canvas_autohide", value: value) }
        .onChange(of: prioritizeSpotify) { _, value in PlatformSettings.shared.putBoolean(key: "prioritize_spotify_canvas", value: value) }
    }
}

private extension String {
    var removingVLPrefix: String { hasPrefix("VL") ? String(dropFirst(2)) : self }
}

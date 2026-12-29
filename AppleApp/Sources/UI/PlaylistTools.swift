import SwiftUI

/// How a playlist page orders its loaded tracks. Custom is the playlist's own
/// order (and the only one that allows Reorder). Remembered per playlist.
enum PlaylistSort: String, CaseIterable, Identifiable {
    case custom, title, artist, album, duration, reversed
    var id: String { rawValue }

    var title: String {
        switch self {
        case .custom: String(localized: "Custom order")
        case .title: String(localized: "Title")
        case .artist: String(localized: "Artist")
        case .album: String(localized: "Album")
        case .duration: String(localized: "Duration")
        case .reversed: String(localized: "Reverse order")
        }
    }

    var symbol: String {
        switch self {
        case .custom: "line.3.horizontal"
        case .title: "textformat"
        case .artist: "music.mic"
        case .album: "square.stack"
        case .duration: "clock"
        case .reversed: "arrow.up.arrow.down"
        }
    }

    func apply(_ songs: [DetailPageModel.SongPayload]) -> [DetailPageModel.SongPayload] {
        func text(_ a: String, _ b: String) -> Bool { a.localizedStandardCompare(b) == .orderedAscending }
        switch self {
        case .custom: return songs
        // Own playlists append new songs, so this is usually newest first.
        case .reversed: return songs.reversed()
        case .title: return songs.sorted { text($0.title, $1.title) }
        case .artist:
            return songs.sorted {
                $0.artist == $1.artist ? text($0.title, $1.title) : text($0.artist, $1.artist)
            }
        case .album:
            return songs.sorted {
                let a = $0.albumName ?? "", b = $1.albumName ?? ""
                return a == b ? text($0.title, $1.title) : (a.isEmpty ? false : (b.isEmpty ? true : text(a, b)))
            }
        case .duration:
            return songs.sorted { Self.seconds($0.durationText) < Self.seconds($1.durationText) }
        }
    }

    static func seconds(_ text: String?) -> Int {
        guard let text else { return 0 }
        let parts = text.split(separator: ":").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        return parts.reduce(0) { $0 * 60 + $1 }
    }

    static func stored(for browseId: String) -> PlaylistSort {
        UserDefaults.standard.string(forKey: "playlistSort.\(browseId)").flatMap(PlaylistSort.init) ?? .custom
    }

    static func store(_ sort: PlaylistSort, for browseId: String) {
        let key = "playlistSort.\(browseId)"
        if sort == .custom { UserDefaults.standard.removeObject(forKey: key) }
        else { UserDefaults.standard.set(sort.rawValue, forKey: key) }
    }
}

/// The row above a playlist's tracks: Sort and Select, or, while selecting,
/// what to do with the selection.
struct PlaylistToolsBar: View {
    @Binding var sort: PlaylistSort
    var sortable: Bool
    /// nil while not selecting.
    @Binding var selection: Set<String>?
    let allRowIDs: [String]
    var canRemove: Bool
    /// Pages are still missing, so "all loaded rows" is not all of the playlist.
    var hasMore: Bool
    var selectAll: () -> Void
    var play: () -> Void
    var playNext: () -> Void
    var addToQueue: () -> Void
    var addToPlaylist: () -> Void
    var remove: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            if let selected = selection {
                Text(selected.isEmpty ? String(localized: "Select songs") : String(localized: "\(selected.count) selected"))
                    .scaledFont(size: 14, weight: .semibold, relativeTo: .callout)
                    .foregroundStyle(DS.Palette.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                let all = !hasMore && selected.count == allRowIDs.count
                Button(all ? "Deselect All" : "Select All") {
                    if all { selection = [] } else { selectAll() }
                }
                Menu {
                    Button("Play", systemImage: "play.fill", action: play)
                    Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward", action: playNext)
                    Button("Add to Queue", systemImage: "text.line.last.and.arrowtriangle.forward", action: addToQueue)
                    Button("Add to Playlist…", systemImage: "music.note.list", action: addToPlaylist)
                    if canRemove {
                        Divider()
                        Button("Remove from Playlist", systemImage: "trash", role: .destructive, action: remove)
                    }
                } label: {
                    Label("Actions", systemImage: "ellipsis.circle")
                }
                .disabled(selected.isEmpty)
                Button("Done") { selection = nil }
                    .fontWeight(.bold)
            } else {
                if sortable {
                    Menu {
                        Picker("Sort by", selection: $sort) {
                            ForEach(PlaylistSort.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) }
                        }
                        .pickerStyle(.inline)
                    } label: {
                        Label(sort == .custom ? String(localized: "Sort") : sort.title,
                              systemImage: "arrow.up.arrow.down")
                    }
                    .accessibilityLabel(String(localized: "Sort by \(sort.title)"))
                }
                Spacer(minLength: 0)
                Button {
                    selection = []
                } label: {
                    Label("Select", systemImage: "checkmark.circle")
                }
            }
        }
        #if os(macOS)
        .menuStyle(.borderlessButton)
        .fixedSize(horizontal: false, vertical: true)
        #endif
        .buttonStyle(.borderless)
        .scaledFont(size: 14, weight: .semibold, relativeTo: .callout)
        .foregroundStyle(DS.Palette.textSubdued)
        .tint(DS.Palette.textPrimary)
        .frame(minHeight: 44)
        .padding(.horizontal, 8)
    }
}

/// A track row while selecting: a checkbox leads and a tap anywhere toggles.
struct SelectableTrackRow<Row: View>: View {
    let selected: Bool
    let toggle: () -> Void
    @ViewBuilder var row: Row

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                .font(.body.weight(.medium))
                .foregroundStyle(selected ? DS.Palette.accent : DS.Palette.textSubdued)
                .frame(width: 32, height: 44)
            row.allowsHitTesting(false)
        }
        .contentShape(.rect)
        .onTapGesture(perform: toggle)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default, toggle)
    }
}

import SwiftUI

/// A two-pane shell for the Settings screen on regular-width layouts (iPad and
/// macOS). The sidebar carries the category list with a search field pinned to
/// its top; the detail column shows the selected section's form. The owning
/// view supplies its section model and filtered detail content, so navigation
/// stays in sync with Settings search and deep links.
///
/// The sidebar is a `ScrollView` of custom buttons rather than a `List`:
/// `List(selection:)` on macOS forces AppKit's solid accent selection bar,
/// which hid the accent icon and clipped long labels behind heavy List insets.
/// Here each row draws its own subtle translucent pill when selected, keeps
/// the leading icon tinted, and lets the title take the full row width.
struct SettingsSplitView<Section: Hashable & Identifiable, SidebarLabel: View, Detail: View>: View {
    let sections: [Section]
    @Binding var selection: Section?
    @Binding var searchText: String
    /// The row content for a section. Receives whether the section is the
    /// current selection so the label can tint its icon and text accordingly.
    @ViewBuilder let sidebarLabel: (Section, _ isSelected: Bool) -> SidebarLabel
    @ViewBuilder let detail: (Section) -> Detail

    var body: some View {
        NavigationSplitView(columnVisibility: .constant(.all)) {
            VStack(spacing: 0) {
                settingsSearchField
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(sections) { section in
                            let isSelected = selection?.id == section.id
                            Button {
                                selection = section
                            } label: {
                                sidebarLabel(section, isSelected)
                                    .lineLimit(1)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.vertical, 8)
                                    .padding(.horizontal, 10)
                                    .background {
                                        if isSelected {
                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                .fill(selectedFill)
                                        }
                                    }
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 8)
                }
            }
            #if os(iOS)
            .background(DS.Palette.base)
            #endif
            .navigationSplitViewColumnWidth(min: 255, ideal: 275, max: 320)
            .toolbar(removing: .sidebarToggle)
            .navigationTitle("Settings")
        } detail: {
            if let selection, sections.contains(where: { $0.id == selection.id }) {
                detail(selection)
            } else {
                ContentUnavailableView("No Settings", systemImage: "gearshape")
            }
        }
    }

    /// Selected-row pill. Opaque on iPad; on Mac the translucent system tint, so
    /// the native sidebar material shows through.
    private var selectedFill: Color {
        #if os(iOS)
        DS.Palette.highlight
        #else
        Color.primary.opacity(0.11)
        #endif
    }

    /// Search field well. Opaque on iPad, translucent on Mac like the native field.
    private var searchFill: Color {
        #if os(iOS)
        DS.Palette.elevated
        #else
        Color.primary.opacity(0.06)
        #endif
    }

    /// The search field pinned above the sidebar rows. A plain text field with
    /// a magnifier, rather than `.searchable`, so it sits inside the sidebar
    /// column instead of the system placing it in the toolbar.
    private var settingsSearchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(DS.Palette.textSubdued)
                .font(.callout)
            TextField("Search settings", text: $searchText)
                .textFieldStyle(.plain)
                .font(.callout)
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(DS.Palette.textSubdued)
                        .font(.callout)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(searchFill)
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 4)
    }
}

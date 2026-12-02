import SwiftUI

/// Saved + recent places. Tap to teleport, long-press for more.
struct PlacesView: View {
    var onShowOnMap: (SavedPlace) -> Void
    /// Tapped a place: the map shows it and asks before teleporting.
    var onPick: (SavedPlace) -> Void

    @EnvironmentObject private var session: SpoofSession
    @Environment(\.dismiss) private var dismiss

    private enum Tab: String, CaseIterable, Identifiable {
        case saved = "Saved"
        case recent = "Recent"
        var id: String { rawValue }
    }

    @State private var tab: Tab = .saved
    @State private var query = ""
    @State private var renaming: SavedPlace?
    @State private var renameText = ""
    @State private var savingRecent: SavedPlace?
    @State private var saveText = ""

    private var saved: [SavedPlace] {
        query.isEmpty ? session.favorites : session.favorites.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    private var recent: [SavedPlace] {
        query.isEmpty ? session.recents : session.recents.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("Show", selection: $tab) {
                        ForEach(Tab.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 4, trailing: 0))
                }

                switch tab {
                case .saved: savedSection
                case .recent: recentSection
                }
            }
            .listStyle(.insetGrouped)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Search places")
            .navigationTitle("Places")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
                if tab == .recent && !session.recents.isEmpty {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Clear") { session.clearRecents() }
                    }
                }
            }
            .alert("Rename", isPresented: Binding(
                get: { renaming != nil },
                set: { if !$0 { renaming = nil } }
            )) {
                TextField("Name", text: $renameText)
                    .textInputAutocapitalization(.words)
                Button("Cancel", role: .cancel) { renaming = nil }
                Button("Save") {
                    if let place = renaming { session.renameFavorite(place, to: renameText) }
                    renaming = nil
                }
            }
            .alert("Name this place", isPresented: Binding(
                get: { savingRecent != nil },
                set: { if !$0 { savingRecent = nil } }
            )) {
                TextField("e.g. Home, College, Gym", text: $saveText)
                    .textInputAutocapitalization(.words)
                Button("Cancel", role: .cancel) { savingRecent = nil }
                Button("Save") {
                    if let place = savingRecent {
                        session.addFavorite(name: saveText, coordinate: place.coordinate)
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                    }
                    savingRecent = nil
                }
            }
        }
    }

    // MARK: Saved

    @ViewBuilder
    private var savedSection: some View {
        if saved.isEmpty {
            EmptyPlaces(
                icon: "star",
                title: query.isEmpty ? "No saved places yet" : "No matches",
                message: query.isEmpty ? "Drop a pin and tap ☆ to save it with a name like Home or College." : "Try a different name."
            )
        } else {
            Section {
                ForEach(saved) { place in
                    PlaceRow(place: place, subtitle: Format.coordinate(place.coordinate), isSaved: true) {
                        go(place)
                    }
                    .contextMenu {
                        Button { go(place) } label: { Label("Teleport…", systemImage: "location.north.fill") }
                        Button { onShowOnMap(place) } label: { Label("Show on map", systemImage: "map") }
                        Button { startRename(place) } label: { Label("Rename", systemImage: "pencil") }
                        Button(role: .destructive) { session.removeFavorite(place) } label: { Label("Delete", systemImage: "trash") }
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button(role: .destructive) { session.removeFavorite(place) } label: { Label("Delete", systemImage: "trash.fill") }
                        Button { startRename(place) } label: { Label("Rename", systemImage: "pencil") }
                            .tint(.indigo)
                    }
                }
            } footer: {
                Text("Tap a place to see it and confirm the teleport. Hold for more options.")
            }
        }
    }

    // MARK: Recent

    @ViewBuilder
    private var recentSection: some View {
        if recent.isEmpty {
            EmptyPlaces(
                icon: "clock",
                title: query.isEmpty ? "Nothing here yet" : "No matches",
                message: query.isEmpty ? "Places you teleport to will show up here." : "Try a different name."
            )
        } else {
            Section {
                ForEach(recent) { place in
                    PlaceRow(place: place, subtitle: Format.coordinate(place.coordinate), isSaved: session.isFavorite(place.coordinate)) {
                        go(place)
                    }
                    .contextMenu {
                        Button { go(place) } label: { Label("Teleport…", systemImage: "location.north.fill") }
                        Button { onShowOnMap(place) } label: { Label("Show on map", systemImage: "map") }
                        Button { startSave(place) } label: { Label("Save with a name", systemImage: "star") }
                        Button(role: .destructive) { session.removeRecent(place) } label: { Label("Remove", systemImage: "trash") }
                    }
                    .swipeActions(edge: .leading, allowsFullSwipe: true) {
                        Button { startSave(place) } label: { Label("Save", systemImage: "star.fill") }
                            .tint(LocusTheme.statusWarn)
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button(role: .destructive) { session.removeRecent(place) } label: { Label("Remove", systemImage: "trash.fill") }
                    }
                }
            } footer: {
                Text("Swipe right to save one with a name.")
            }
        }
    }

    // MARK: Actions

    private func go(_ place: SavedPlace) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        dismiss()
        onPick(place)
    }

    private func startRename(_ place: SavedPlace) {
        renameText = place.name
        renaming = place
    }

    private func startSave(_ place: SavedPlace) {
        saveText = Format.parseCoordinate(place.name) == nil ? place.name : ""
        savingRecent = place
    }
}

private struct PlaceRow: View {
    var place: SavedPlace
    var subtitle: String
    var isSaved: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                PlaceIcon(name: isSaved ? place.name : "", size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(place.name)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "location.north.fill")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(LocusTheme.accent)
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(LocusTheme.accent.opacity(0.15)))
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct EmptyPlaces: View {
    var icon: String
    var title: String
    var message: String

    var body: some View {
        Section {
            VStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundStyle(LocusTheme.accent)
                    .frame(width: 72, height: 72)
                    .background(Circle().fill(LocusTheme.accent.opacity(0.14)))
                Text(title)
                    .font(.headline)
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 28)
            .listRowBackground(Color.clear)
        }
    }
}

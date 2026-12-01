import SwiftUI
import UIKit

struct LibraryView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var settings: AppSettings
    /// Items with a caption fetch in flight, so the menu entry cannot be
    /// tapped twice.
    @State private var fetchingSubtitles: Set<UUID> = []
    @State private var copiedDiagnostics = false
    @State private var subtitleOutcome: String?
    @State private var search = ""
    @State private var nowPlaying: LibraryItem?
    @State private var renaming: LibraryItem?
    @State private var draftTitle = ""
    @State private var selectedCollection: LibraryCollection?
    @State private var creatingCollection = false
    @State private var renamingCollection: LibraryCollection?
    @State private var draftCollectionName = ""
    /// Set when "New collection…" is chosen from an item's menu, so the item
    /// drops into the collection as soon as it is created.
    @State private var pendingItemForNewCollection: UUID?

    // The body is split into named pieces deliberately. Chained onto one
    // view, the toolbar, searchable, onChange and four alerts defeated the
    // Swift type checker outright -- "unable to type-check this expression in
    // reasonable time". Each piece below is small enough to check on its own.

    var body: some View {
        NavigationStack {
            alerts(on: screen)
        }
    }

    @ViewBuilder
    private var content: some View {
        if library.items.isEmpty {
            EmptyStateView(
                symbol: "play.square.stack",
                title: "Your library is empty",
                message: "Downloads land here. They play offline and stay on the device until you delete them."
            )
        } else {
            VStack(spacing: 0) {
                if !library.collections.isEmpty {
                    collectionBar
                }
                list
            }
        }
    }

    private var screen: some View {
        content
            .navigationTitle(selectedCollection?.name ?? "Library")
            .toolbar { toolbarContent }
            .searchable(text: $search, prompt: "Search downloads")
            .onAppear { library.prune() }
            .onChange(of: library.collections) { _, collections in
                syncSelection(with: collections)
            }
            .fullScreenCover(item: $nowPlaying) { item in
                PlayerView(item: item)
            }
    }

    private func alerts(on view: some View) -> some View {
        view
            .alert("Subtitles", isPresented: Binding(
                get: { subtitleOutcome != nil },
                set: { if !$0 { subtitleOutcome = nil } }
            )) {
                Button("OK", role: .cancel) { subtitleOutcome = nil }
            } message: {
                Text(subtitleOutcome ?? "")
            }
            .alert("Copied", isPresented: $copiedDiagnostics) {
                Button("OK", role: .cancel) { }
            } message: {
                Text("The file's timing details are on the clipboard. Paste them into the conversation.")
            }
            .alert("Rename", isPresented: isRenamingItem) {
                TextField("Title", text: $draftTitle)
                Button("Cancel", role: .cancel) { renaming = nil }
                Button("Save") { commitRename() }
            }
            .alert("New collection", isPresented: $creatingCollection) {
                TextField("Name", text: $draftCollectionName)
                Button("Cancel", role: .cancel) { pendingItemForNewCollection = nil }
                Button("Create") { createCollection() }
            } message: {
                Text("Group downloads together. The videos themselves aren't moved or copied.")
            }
            .alert("Rename collection", isPresented: isRenamingCollection) {
                TextField("Name", text: $draftCollectionName)
                Button("Cancel", role: .cancel) { renamingCollection = nil }
                Button("Save") { commitCollectionRename() }
            }
    }

    // MARK: - Alert plumbing
    //
    // Bindings and actions as named members rather than inline closures, for
    // the same type-checking reason.

    private var isRenamingItem: Binding<Bool> {
        Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })
    }

    private var isRenamingCollection: Binding<Bool> {
        Binding(get: { renamingCollection != nil }, set: { if !$0 { renamingCollection = nil } })
    }

    private func commitRename() {
        guard let renaming, !draftTitle.trimmingCharacters(in: .whitespaces).isEmpty else {
            self.renaming = nil
            return
        }
        library.rename(renaming, to: draftTitle)
        self.renaming = nil
    }

    private func commitCollectionRename() {
        let name = draftCollectionName.trimmingCharacters(in: .whitespaces)
        if let renamingCollection, !name.isEmpty {
            library.renameCollection(renamingCollection, to: name)
        }
        renamingCollection = nil
    }

    /// Keeps the chosen collection in step with the store: dropped if it was
    /// deleted, refreshed if its contents changed.
    private func syncSelection(with collections: [LibraryCollection]) {
        guard let selected = selectedCollection else { return }
        if let fresh = collections.first(where: { $0.id == selected.id }) {
            selectedCollection = fresh
        } else {
            selectedCollection = nil
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button {
                    draftCollectionName = ""
                    pendingItemForNewCollection = nil
                    creatingCollection = true
                } label: {
                    Label("New collection", systemImage: "folder.badge.plus")
                }
                if let selected = selectedCollection {
                    Button {
                        draftCollectionName = selected.name
                        renamingCollection = selected
                    } label: {
                        Label("Rename collection", systemImage: "pencil")
                    }
                    Button(role: .destructive) {
                        library.deleteCollection(selected)
                        selectedCollection = nil
                    } label: {
                        Label("Delete collection", systemImage: "trash")
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
        }
        if !library.items.isEmpty {
            ToolbarItem(placement: .topBarLeading) {
                Text(Formatters.bytes(library.totalSize) ?? "")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Collections

    private var collectionBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip(title: "All", symbol: "square.stack", count: library.items.count, isSelected: selectedCollection == nil) {
                    selectedCollection = nil
                }
                ForEach(library.collections) { collection in
                    chip(
                        title: collection.name,
                        symbol: collection.symbol,
                        count: collection.count,
                        isSelected: selectedCollection?.id == collection.id
                    ) {
                        selectedCollection = selectedCollection?.id == collection.id ? nil : collection
                    }
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
        }
        .background(.bar)
    }

    private func chip(
        title: String, symbol: String, count: Int, isSelected: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                Text(title)
                Text("\(count)")
                    .foregroundStyle(.secondary)
            }
            .font(.footnote.weight(isSelected ? .semibold : .regular))
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(isSelected ? AnyShapeStyle(.tint.opacity(0.18)) : AnyShapeStyle(.quaternary),
                        in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func createCollection() {
        let name = draftCollectionName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { pendingItemForNewCollection = nil; return }
        let collection = library.createCollection(named: name)
        if let itemID = pendingItemForNewCollection {
            library.add(itemID, to: collection)
        }
        pendingItemForNewCollection = nil
    }

    // MARK: - List

    private var list: some View {
        List {
            ForEach(visibleItems) { item in
                Button {
                    nowPlaying = item
                } label: {
                    LibraryRow(item: item)
                }
                .buttonStyle(.plain)
                .contextMenu { menu(for: item) }
                .swipeActions(edge: .trailing) {
                    Button(role: .destructive) {
                        library.delete(item)
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                    ShareLink(item: item.fileURL) {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                    .tint(.blue)
                }
            }
            .onMove(perform: selectedCollection == nil ? nil : moveWithinCollection)
        }
        .listStyle(.plain)
    }

    @ViewBuilder
    private func menu(for item: LibraryItem) -> some View {
        ShareLink(item: item.fileURL) {
            Label("Share", systemImage: "square.and.arrow.up")
        }
        Button {
            renaming = item
            draftTitle = item.title
        } label: {
            Label("Rename", systemImage: "pencil")
        }

        Menu {
            ForEach(library.collections) { collection in
                Button {
                    if collection.contains(item.id) {
                        library.remove(item.id, from: collection)
                    } else {
                        library.add(item.id, to: collection)
                    }
                } label: {
                    Label(
                        collection.name,
                        systemImage: collection.contains(item.id) ? "checkmark.circle.fill" : "circle"
                    )
                }
            }
            Divider()
            Button {
                draftCollectionName = ""
                pendingItemForNewCollection = item.id
                creatingCollection = true
            } label: {
                Label("New collection", systemImage: "folder.badge.plus")
            }
        } label: {
            Label("Collections", systemImage: "folder")
        }

        // Anything downloaded before subtitles existed -- or whose fetch
        // found none at the time -- would otherwise need downloading again
        // to get them.
        if !item.hasSubtitles, let source = item.sourceURL {
            Button {
                fetchSubtitles(for: item, source: source)
            } label: {
                Label(
                    fetchingSubtitles.contains(item.id) ? "Getting subtitles…" : "Get subtitles",
                    systemImage: "captions.bubble"
                )
            }
            .disabled(fetchingSubtitles.contains(item.id))
        }

        if item.resumePosition != nil {
            Button {
                library.clearPlaybackPosition(for: item.id)
            } label: {
                Label("Forget position", systemImage: "gobackward")
            }
        }

        if let source = item.sourceURL, let url = URL(string: source) {
            Link(destination: url) {
                Label("Open original", systemImage: "safari")
            }
        }

        // A file whose length is wrong cannot be sent anywhere -- it is
        // gigabytes -- but what AVFoundation reads out of it is a few lines
        // of text. No part of the video's content is included.
        Button {
            Task {
                let report = await MediaDiagnostics.report(for: item)
                UIPasteboard.general.string = report
                copiedDiagnostics = true
            }
        } label: {
            Label("Copy file diagnostics", systemImage: "doc.on.clipboard")
        }
        Button(role: .destructive) {
            library.delete(item)
        } label: {
            Label("Delete", systemImage: "trash")
        }
    }

    private func fetchSubtitles(for item: LibraryItem, source: String) {
        guard !fetchingSubtitles.contains(item.id) else { return }
        fetchingSubtitles.insert(item.id)
        let stem = URL(fileURLWithPath: item.relativePath).deletingPathExtension().lastPathComponent

        Task {
            let outcome = await SubtitleFetcher.outcome(
                sourceURL: source, stem: stem, language: settings.subtitleLanguage)
            if case .saved(let result) = outcome {
                library.attachSubtitles(
                    path: result.relativePath, language: result.language, to: item.id)
            }
            fetchingSubtitles.remove(item.id)
            // Always said out loud. Doing nothing silently is what made this
            // look broken when a video simply had no captions.
            subtitleOutcome = outcome.message
        }
    }

    private func moveWithinCollection(_ source: IndexSet, _ destination: Int) {
        guard let selectedCollection else { return }
        library.moveItems(in: selectedCollection, fromOffsets: source, toOffset: destination)
    }

    /// The collection's own order is the user's, so searching inside one
    /// filters it without re-sorting.
    private var visibleItems: [LibraryItem] {
        let base = selectedCollection.map { library.items(in: $0) } ?? library.items
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return base }
        return base.filter {
            $0.title.lowercased().contains(query)
                || ($0.channel?.lowercased().contains(query) ?? false)
        }
    }
}

struct LibraryRow: View {
    let item: LibraryItem
    @State private var poster: UIImage?

    var body: some View {
        HStack(spacing: 12) {
            ZStack(alignment: .bottom) {
                if let poster {
                    Image(uiImage: poster)
                        .resizable()
                        .scaledToFill()
                } else {
                    Rectangle().fill(.quaternary)
                    Image(systemName: item.isAudioOnly ? "music.note" : "film")
                        .foregroundStyle(.tertiary)
                }
                if !item.isAudioOnly {
                    Image(systemName: "play.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.white.opacity(0.9))
                        .shadow(radius: 2)
                }
                // How far in you got, in the place and shape video apps put
                // it: a dim full-width track with a red bar over it, so the
                // remaining portion reads as remaining rather than absent.
                if let watched = item.watchedFraction, watched > 0.001 {
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Rectangle()
                                .fill(.black.opacity(0.45))
                                .frame(height: 4)
                            // A floor on the width, not on the fraction: a
                            // video a minute into two hours is a couple of
                            // pixels of red and reads as none at all, when
                            // the whole point is to show it has been started.
                            Rectangle()
                                .fill(.red)
                                .frame(width: max(8, proxy.size.width * watched), height: 4)
                        }
                        .frame(maxHeight: .infinity, alignment: .bottom)
                    }
                    .accessibilityLabel("\(Int(watched * 100)) percent watched")
                }
            }
            .frame(width: 96, height: 60)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 4) {
                Text(item.title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(2)
                HStack(spacing: 6) {
                    Text(item.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if item.hasSubtitles {
                        Image(systemName: "captions.bubble")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Has subtitles")
                    }
                }
                if !item.exists {
                    Label("File missing", systemImage: "exclamationmark.triangle")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .task(id: item.id) {
            poster = await ThumbnailProvider.shared.image(for: item)
        }
    }
}

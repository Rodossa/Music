import SwiftUI
import UniformTypeIdentifiers

private enum ActiveSheet: Identifiable {
    case collections
    case search
    case editor(Track)

    var id: String {
        switch self {
        case .collections: return "collections"
        case .search: return "search"
        case .editor(let track): return "editor-\(track.id.uuidString)"
        }
    }
}

struct ContentView: View {
    @StateObject private var store = LibraryStore()
    @StateObject private var player = AudioPlayer()

    @State private var currentIndex: Int = 0
    @State private var activeSheet: ActiveSheet?
    @State private var showFileImporter = false

    private var visibleTracks: [Track] {
        store.filteredTracks
    }

    private var activeTrack: Track? {
        guard !visibleTracks.isEmpty else { return nil }
        let safe = max(0, min(currentIndex, visibleTracks.count - 1))
        return visibleTracks[safe]
    }

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(white: 0.89), Color(white: 0.79)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()

            VStack(spacing: 0) {
                topBar
                    .padding(.horizontal, 18)
                    .padding(.top, 10)
                    .padding(.bottom, 6)

                if visibleTracks.isEmpty {
                    emptyState
                } else {
                    Spacer(minLength: 10)

                    CoverFlowView(
                        tracks: visibleTracks,
                        currentIndex: $currentIndex,
                        coverProvider: { store.coverImage(for: $0) },
                        onSelectIndex: { index in
                            selectAndLoad(index: index, autoPlay: player.isPlaying)
                        },
                        onLongPressCenter: { track in
                            activeSheet = .editor(track)
                        }
                    )
                    .frame(height: 310)

                    if let track = activeTrack {
                        Button {
                            activeSheet = .editor(track)
                        } label: {
                            VStack(spacing: 4) {
                                Text(track.title)
                                    .font(.system(size: 20, weight: .semibold))
                                    .foregroundColor(Color(white: 0.13))
                                    .lineLimit(1)
                                    .truncationMode(.tail)

                                Text(track.collectionName)
                                    .font(.system(size: 13, weight: .regular))
                                    .foregroundColor(Color(white: 0.42))
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 28)
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 4)
                    }

                    Spacer(minLength: 16)

                    ScrubberBar(
                        currentTime: isShowingPlayingTrack ? player.currentTime : 0,
                        duration: isShowingPlayingTrack ? player.duration : 0,
                        onBeginScrub: { player.beginScrubbing() },
                        onScrub: { player.scrub(to: $0) },
                        onEndScrub: { player.endScrubbing(at: $0) }
                    )
                    .padding(.horizontal, 34)

                    Button {
                        handlePlayPauseTap()
                    } label: {
                        ZStack {
                            Circle()
                                .stroke(Color(white: 0.16), lineWidth: 2.5)
                                .background(Circle().fill(Color(white: 0.92).opacity(0.65)))
                                .frame(width: 68, height: 68)

                            Image(systemName: (isShowingPlayingTrack && player.isPlaying) ? "pause.fill" : "play.fill")
                                .font(.system(size: 26, weight: .semibold))
                                .foregroundColor(Color(white: 0.14))
                                .offset(x: (isShowingPlayingTrack && player.isPlaying) ? 0 : 2)
                        }
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 22)
                    .padding(.bottom, 34)
                }
            }
        }
        .onAppear {
            wirePlayerCallbacks()
            if !visibleTracks.isEmpty && player.currentTrack == nil {
                selectAndLoad(index: 0, autoPlay: false)
            }
        }
        .onChange(of: store.selectedCollection) { _ in
            if let playing = player.currentTrack,
               let idx = visibleTracks.firstIndex(where: { $0.id == playing.id }) {
                currentIndex = idx
            } else {
                currentIndex = 0
                if let first = visibleTracks.first, !player.isPlaying {
                    loadTrack(first, autoPlay: false)
                }
            }
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.audio],
            allowsMultipleSelection: true
        ) { result in
            if case .success(let urls) = result {
                let imported = store.importAudioFiles(urls: urls)
                if let firstNew = imported.first,
                   let idx = visibleTracks.firstIndex(where: { $0.id == firstNew.id }) {
                    currentIndex = idx
                    if !player.isPlaying {
                        loadTrack(firstNew, autoPlay: false)
                    }
                    if imported.count == 1 {
                        activeSheet = .editor(firstNew)
                    }
                }
            }
        }
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .collections:
                CollectionsSheet(store: store)
            case .search:
                SearchSheet(store: store) { selectedTrack in
                    jumpToTrack(selectedTrack, autoPlay: true)
                }
            case .editor(let track):
                TrackEditorSheet(
                    track: track,
                    initialCover: store.coverImage(for: track),
                    collections: store.collections,
                    onSave: { newTitle, newCollection, newCover, removeCover in
                        store.updateTrack(
                            track,
                            newTitle: newTitle,
                            newCollection: newCollection,
                            newCover: newCover,
                            removeCover: removeCover
                        )
                        if let updated = store.tracks.first(where: { $0.id == track.id }) {
                            player.updateMetadata(for: updated, cover: store.coverImage(for: updated))
                        }
                    },
                    onDelete: {
                        if player.currentTrack?.id == track.id {
                            player.stop()
                        }
                        store.deleteTrack(track)
                        currentIndex = max(0, min(currentIndex, visibleTracks.count - 1))
                        if let next = activeTrack {
                            loadTrack(next, autoPlay: false)
                        }
                    }
                )
            }
        }
    }

    private var isShowingPlayingTrack: Bool {
        guard let active = activeTrack, let playing = player.currentTrack else { return false }
        return active.id == playing.id
    }

    private var topBar: some View {
        HStack {
            Button {
                activeSheet = .collections
            } label: {
                HStack(spacing: 5) {
                    Text(store.selectedCollection)
                        .font(.system(size: 15, weight: .medium))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                }
                .foregroundColor(Color(white: 0.22))
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Color(white: 0.94).opacity(0.55))
                .clipShape(Capsule())
            }
            .buttonStyle(.plain)

            Spacer()

            HStack(spacing: 14) {
                Button {
                    showFileImporter = true
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundColor(Color(white: 0.20))
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(.plain)

                Button {
                    activeSheet = .search
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundColor(Color(white: 0.20))
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "music.note.list")
                .font(.system(size: 46, weight: .light))
                .foregroundColor(Color(white: 0.35))

            Text("В этой коллекции пока пусто")
                .font(.system(size: 17, weight: .medium))
                .foregroundColor(Color(white: 0.22))

            Button {
                showFileImporter = true
            } label: {
                Text("Загрузить песни")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(Color(white: 0.95))
                    .padding(.horizontal, 22)
                    .padding(.vertical, 11)
                    .background(Color(white: 0.20))
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            Spacer()
        }
    }

    private func wirePlayerCallbacks() {
        player.onNextTrack = {
            let list = store.filteredTracks
            guard !list.isEmpty else { return }
            let nextIdx = (currentIndex + 1) % list.count
            currentIndex = nextIdx
            loadTrack(list[nextIdx], autoPlay: true)
        }

        player.onPreviousTrack = {
            let list = store.filteredTracks
            guard !list.isEmpty else { return }
            let prevIdx = (currentIndex - 1 + list.count) % list.count
            currentIndex = prevIdx
            loadTrack(list[prevIdx], autoPlay: true)
        }
    }

    private func handlePlayPauseTap() {
        guard let track = activeTrack else { return }
        if player.currentTrack?.id == track.id {
            player.togglePlayPause()
        } else {
            loadTrack(track, autoPlay: true)
        }
    }

    private func selectAndLoad(index: Int, autoPlay: Bool) {
        guard visibleTracks.indices.contains(index) else { return }
        loadTrack(visibleTracks[index], autoPlay: autoPlay)
    }

    private func loadTrack(_ track: Track, autoPlay: Bool) {
        player.load(
            track: track,
            url: store.audioURL(for: track),
            cover: store.coverImage(for: track),
            autoPlay: autoPlay
        )
    }

    private func jumpToTrack(_ track: Track, autoPlay: Bool) {
        loadTrack(track, autoPlay: autoPlay)
        if let idx = visibleTracks.firstIndex(where: { $0.id == track.id }) {
            currentIndex = idx
        } else {
            store.selectedCollection = LibraryStore.allTracksCollection
            if let idx = store.filteredTracks.firstIndex(where: { $0.id == track.id }) {
                currentIndex = idx
            }
        }
    }
}

private struct ScrubberBar: View {
    let currentTime: Double
    let duration: Double
    let onBeginScrub: () -> Void
    let onScrub: (Double) -> Void
    let onEndScrub: (Double) -> Void

    @State private var isDragging = false

    private var progress: CGFloat {
        guard duration > 0 else { return 0 }
        return CGFloat(max(0, min(1, currentTime / duration)))
    }

    var body: some View {
        VStack(spacing: 7) {
            GeometryReader { geo in
                let width = geo.size.width
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color(white: 0.65))
                        .frame(height: 4)

                    Capsule()
                        .fill(Color(white: 0.16))
                        .frame(width: max(0, width * progress), height: 4)

                    Circle()
                        .fill(Color(white: 0.14))
                        .frame(width: isDragging ? 15 : 11, height: isDragging ? 15 : 11)
                        .offset(x: max(0, min(width - 11, width * progress - 5.5)))
                }
                .frame(height: 24)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            guard duration > 0 else { return }
                            if !isDragging {
                                isDragging = true
                                onBeginScrub()
                            }
                            let ratio = max(0, min(1, value.location.x / width))
                            onScrub(Double(ratio) * duration)
                        }
                        .onEnded { value in
                            guard duration > 0 else { return }
                            let ratio = max(0, min(1, value.location.x / width))
                            isDragging = false
                            onEndScrub(Double(ratio) * duration)
                        }
                )
            }
            .frame(height: 24)

            HStack {
                Text(formatTime(currentTime))
                Spacer()
                Text(formatTime(duration))
            }
            .font(.system(size: 11, weight: .medium).monospacedDigit())
            .foregroundColor(Color(white: 0.38))
        }
    }

    private func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "0:00" }
        let total = Int(seconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

private struct CollectionsSheet: View {
    @ObservedObject var store: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var newName = ""

    var body: some View {
        NavigationView {
            List {
                Section {
                    collectionRow(name: LibraryStore.allTracksCollection, count: store.tracks.count)
                }

                Section(header: Text("Мои коллекции")) {
                    ForEach(store.collections, id: \.self) { name in
                        let count = store.tracks.filter { $0.collectionName == name }.count
                        collectionRow(name: name, count: count)
                    }
                    .onDelete { offsets in
                        for idx in offsets {
                            store.deleteCollection(store.collections[idx])
                        }
                    }
                }

                Section(header: Text("Новая коллекция")) {
                    HStack {
                        TextField("Название коллекции", text: $newName)
                        Button("Создать") {
                            store.addCollection(newName)
                            newName = ""
                        }
                        .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }

                Section {
                    Button("Проверить папку music в «Файлах»") {
                        store.syncRootDocumentsFolder()
                        dismiss()
                    }
                }
            }
            .navigationTitle("Коллекции")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { dismiss() }
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    private func collectionRow(name: String, count: Int) -> some View {
        Button {
            store.selectedCollection = name
            dismiss()
        } label: {
            HStack {
                Text(name)
                    .foregroundColor(.primary)
                Spacer()
                Text("\(count)")
                    .foregroundColor(.secondary)
                if store.selectedCollection == name {
                    Image(systemName: "checkmark")
                        .foregroundColor(.primary)
                }
            }
        }
    }
}

private struct SearchSheet: View {
    @ObservedObject var store: LibraryStore
    let onPickTrack: (Track) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private var results: [Track] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty { return store.tracks }
        return store.tracks.filter {
            $0.title.lowercased().contains(q) || $0.collectionName.lowercased().contains(q)
        }
    }

    var body: some View {
        NavigationView {
            List {
                ForEach(results) { track in
                    Button {
                        onPickTrack(track)
                        dismiss()
                    } label: {
                        HStack(spacing: 12) {
                            Group {
                                if let img = store.coverImage(for: track) {
                                    Image(uiImage: img)
                                        .resizable()
                                        .aspectRatio(contentMode: .fill)
                                } else {
                                    ZStack {
                                        Color(white: 0.84)
                                        Image(systemName: "music.note")
                                            .foregroundColor(.gray)
                                    }
                                }
                            }
                            .frame(width: 44, height: 44)
                            .clipShape(RoundedRectangle(cornerRadius: 4))

                            VStack(alignment: .leading, spacing: 2) {
                                Text(track.title)
                                    .foregroundColor(.primary)
                                    .lineLimit(1)
                                Text(track.collectionName)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                }
            }
            .searchable(text: $query, prompt: "Название трека или коллекции")
            .navigationTitle("Поиск")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Закрыть") { dismiss() }
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}

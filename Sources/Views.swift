import SwiftUI
import UniformTypeIdentifiers

// MARK: - Root

struct RootView: View {
    @EnvironmentObject var library: Library
    @EnvironmentObject var player: PlayerManager

    var body: some View {
        TabView {
            LibraryView()
                .tabItem { Label("Library", systemImage: "music.note") }
            PlaylistsView()
                .tabItem { Label("Playlists", systemImage: "music.note.list") }
            ImportView()
                .tabItem { Label("Add", systemImage: "square.and.arrow.down") }
            EqualizerView()
                .tabItem { Label("Equalizer", systemImage: "slider.vertical.3") }
        }
        .alert("Tuneo",
               isPresented: Binding(get: { library.message != nil }, set: { if !$0 { library.message = nil } }),
               actions: { Button("OK", role: .cancel) {} },
               message: { Text(library.message ?? "") })
        .alert("Playback",
               isPresented: Binding(get: { player.errorMessage != nil }, set: { if !$0 { player.errorMessage = nil } }),
               actions: { Button("OK", role: .cancel) {} },
               message: { Text(player.errorMessage ?? "") })
    }
}

// MARK: - Artwork

struct ArtworkView: View {
    let track: Track?
    var maxPixel: CGFloat = 132
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Color.gray.opacity(0.2)
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "music.note").foregroundColor(.secondary)
            }
        }
        .clipped()
        .task(id: track?.id) {
            image = nil
            if let t = track { image = await ArtworkLoader.image(for: t, maxPixel: maxPixel) }
        }
    }
}

// MARK: - Track row

struct TrackRow: View {
    let track: Track
    let isCurrent: Bool
    var allowDelete: Bool = true
    let action: () -> Void
    @EnvironmentObject var library: Library
    @EnvironmentObject var player: PlayerManager

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                ArtworkView(track: track)
                    .frame(width: 44, height: 44)
                    .cornerRadius(6)
                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title)
                        .foregroundColor(isCurrent ? .accentColor : .primary)
                        .lineLimit(1)
                    Text(track.artist)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Text(formatTime(track.duration))
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundColor(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button { player.playNext(track) } label: { Label("Play Next", systemImage: "forward.end") }
            Button { player.addToQueue(track) } label: { Label("Add to Queue", systemImage: "plus") }
            Menu {
                if library.playlists.isEmpty {
                    Text("Create a playlist first")
                }
                ForEach(library.playlists) { p in
                    Button(p.name) { library.add(track, to: p.id) }
                }
            } label: {
                Label("Add to Playlist", systemImage: "music.note.list")
            }
            if allowDelete {
                Button(role: .destructive) { library.delete(track) } label: { Label("Delete File", systemImage: "trash") }
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if allowDelete {
                Button(role: .destructive) { library.delete(track) } label: { Label("Delete", systemImage: "trash") }
            }
        }
    }
}

struct TrackListView: View {
    let title: String
    let tracks: [Track]
    @EnvironmentObject var player: PlayerManager

    var body: some View {
        List {
            ForEach(Array(tracks.enumerated()), id: \.element.id) { index, t in
                TrackRow(track: t, isCurrent: player.currentTrack?.id == t.id) {
                    player.play(queue: tracks, startAt: index)
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Library

struct LibraryView: View {
    enum Mode: String, CaseIterable { case songs = "Songs", albums = "Albums", artists = "Artists" }

    @EnvironmentObject var library: Library
    @EnvironmentObject var player: PlayerManager
    @State private var mode: Mode = .songs
    @State private var search = ""

    private var filtered: [Track] {
        guard !search.isEmpty else { return library.tracks }
        return library.tracks.filter {
            $0.title.localizedCaseInsensitiveContains(search)
                || $0.artist.localizedCaseInsensitiveContains(search)
                || $0.album.localizedCaseInsensitiveContains(search)
        }
    }

    private func grouped(_ key: KeyPath<Track, String>) -> [(String, [Track])] {
        Dictionary(grouping: filtered, by: { $0[keyPath: key] })
            .map { ($0.key, $0.value) }
            .sorted { $0.0.localizedCaseInsensitiveCompare($1.0) == .orderedAscending }
    }

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                Picker("Mode", selection: $mode) {
                    ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.bottom, 8)

                if library.tracks.isEmpty {
                    Spacer()
                    VStack(spacing: 8) {
                        Image(systemName: "music.note.list").font(.largeTitle).foregroundColor(.secondary)
                        Text(library.isScanning ? "Scanning…" : "No music yet").font(.headline)
                        Text("Open the Add tab to import files, download a link, or copy files in from your computer.")
                            .font(.footnote).foregroundColor(.secondary).multilineTextAlignment(.center)
                            .padding(.horizontal, 32)
                    }
                    Spacer()
                } else {
                    switch mode {
                    case .songs:
                        List {
                            ForEach(Array(filtered.enumerated()), id: \.element.id) { index, t in
                                TrackRow(track: t, isCurrent: player.currentTrack?.id == t.id) {
                                    player.play(queue: filtered, startAt: index)
                                }
                            }
                        }
                        .listStyle(.plain)
                        .refreshable { await library.scan() }
                    case .albums:
                        groupList(grouped(\.album))
                    case .artists:
                        groupList(grouped(\.artist))
                    }
                }
            }
            .navigationTitle("Library")
            .searchable(text: $search)
        }
        .navigationViewStyle(.stack)
        .safeAreaInset(edge: .bottom) { MiniPlayer() }
    }

    private func groupList(_ groups: [(String, [Track])]) -> some View {
        List {
            ForEach(groups, id: \.0) { name, items in
                NavigationLink(destination: TrackListView(title: name, tracks: items)) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(name).lineLimit(1)
                        Text("\(items.count) song\(items.count == 1 ? "" : "s")")
                            .font(.caption).foregroundColor(.secondary)
                    }
                }
            }
        }
        .listStyle(.plain)
    }
}

// MARK: - Playlists

struct PlaylistsView: View {
    @EnvironmentObject var library: Library
    @State private var showNew = false

    var body: some View {
        NavigationView {
            List {
                if library.playlists.isEmpty {
                    Text("No playlists yet. Tap + to create one.").foregroundColor(.secondary)
                }
                ForEach(library.playlists) { p in
                    NavigationLink(destination: PlaylistDetailView(playlistID: p.id)) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(p.name)
                            Text("\(p.trackIDs.count) song\(p.trackIDs.count == 1 ? "" : "s")")
                                .font(.caption).foregroundColor(.secondary)
                        }
                    }
                }
                .onDelete { library.deletePlaylists(at: $0) }
            }
            .navigationTitle("Playlists")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { showNew = true } label: { Image(systemName: "plus") }
                }
            }
            .sheet(isPresented: $showNew) { NewPlaylistSheet().environmentObject(library) }
        }
        .navigationViewStyle(.stack)
        .safeAreaInset(edge: .bottom) { MiniPlayer() }
    }
}

struct NewPlaylistSheet: View {
    @EnvironmentObject var library: Library
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""

    var body: some View {
        NavigationView {
            Form { TextField("Playlist name", text: $name) }
                .navigationTitle("New Playlist")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") { library.createPlaylist(name: name); dismiss() }
                            .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
        }
    }
}

struct PlaylistDetailView: View {
    let playlistID: UUID
    @EnvironmentObject var library: Library
    @EnvironmentObject var player: PlayerManager

    private var playlist: Playlist? { library.playlists.first { $0.id == playlistID } }

    var body: some View {
        let items: [Track] = playlist.map { library.tracks(in: $0) } ?? []
        List {
            if items.isEmpty {
                Text("Empty. Long-press a song in Library and choose Add to Playlist.")
                    .foregroundColor(.secondary)
            }
            ForEach(Array(items.enumerated()), id: \.element.id) { index, t in
                TrackRow(track: t, isCurrent: player.currentTrack?.id == t.id, allowDelete: false) {
                    player.play(queue: items, startAt: index)
                }
            }
            .onDelete { offsets in
                library.remove(trackIDs: offsets.map { items[$0].id }, from: playlistID)
            }
            .onMove { from, to in
                library.move(in: playlistID, visible: items, from: from, to: to)
            }
        }
        .navigationTitle(playlist?.name ?? "Playlist")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                HStack {
                    Button {
                        guard !items.isEmpty else { return }
                        player.shuffle = true
                        player.play(queue: items.shuffled(), startAt: 0)
                    } label: { Image(systemName: "shuffle") }
                    EditButton()
                }
            }
        }
    }
}

// MARK: - Add / import

struct ImportView: View {
    @EnvironmentObject var library: Library
    @State private var showImporter = false
    @State private var link = ""

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("Import from Files")) {
                    Button("Choose audio files…") { showImporter = true }
                }
                Section(header: Text("Download from link"),
                        footer: Text("Direct link to an audio file (mp3, m4a, aac, wav, flac, aiff, caf).")) {
                    TextField("https://example.com/song.mp3", text: $link)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                    Button {
                        Task { await library.download(urlString: link); if library.message?.hasPrefix("Downloaded") == true { link = "" } }
                    } label: {
                        HStack {
                            Text("Download")
                            if library.isDownloading { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(library.isDownloading || link.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                Section(header: Text("Copy from your computer"),
                        footer: Text("Connect the iPhone, open Finder (or iTunes) → your device → Files → Tuneo, and drag songs in. They also appear in the Files app under On My iPhone → Tuneo.")) {
                    Button { Task { await library.scan() } } label: {
                        HStack {
                            Text("Rescan library")
                            Spacer()
                            if library.isScanning { ProgressView() } else { Text("\(library.tracks.count) songs").foregroundColor(.secondary) }
                        }
                    }
                }
            }
            .navigationTitle("Add Music")
            .fileImporter(isPresented: $showImporter, allowedContentTypes: [.audio], allowsMultipleSelection: true) { result in
                switch result {
                case .success(let urls): Task { await library.importFiles(urls) }
                case .failure(let e): library.message = e.localizedDescription
                }
            }
        }
        .navigationViewStyle(.stack)
        .safeAreaInset(edge: .bottom) { MiniPlayer() }
    }
}

// MARK: - Equalizer

struct EqualizerView: View {
    @EnvironmentObject var player: PlayerManager

    private func label(_ f: Float) -> String {
        f >= 1000 ? "\(Int(f / 1000))k" : "\(Int(f))"
    }

    var body: some View {
        NavigationView {
            Form {
                Section {
                    Toggle("Equalizer", isOn: Binding(get: { player.eqEnabled }, set: { player.setEQEnabled($0) }))
                    Menu {
                        ForEach(PlayerManager.presets) { p in
                            Button(p.name) { player.apply(p) }
                        }
                    } label: {
                        Label("Presets", systemImage: "slider.horizontal.3")
                    }
                }
                Section(header: Text("Bands (dB)")) {
                    ForEach(0..<PlayerManager.bandFrequencies.count, id: \.self) { i in
                        HStack {
                            Text(label(PlayerManager.bandFrequencies[i]))
                                .font(.caption).monospacedDigit()
                                .frame(width: 36, alignment: .leading)
                            Slider(value: Binding(get: { player.eqGains[i] }, set: { player.setGain(i, $0) }),
                                   in: -12...12, step: 0.5)
                            Text(String(format: "%+.1f", player.eqGains[i]))
                                .font(.caption).monospacedDigit()
                                .frame(width: 44, alignment: .trailing)
                        }
                        .disabled(!player.eqEnabled)
                    }
                }
            }
            .navigationTitle("Equalizer")
        }
        .navigationViewStyle(.stack)
        .safeAreaInset(edge: .bottom) { MiniPlayer() }
    }
}

// MARK: - Mini player & Now Playing

struct MiniPlayer: View {
    @EnvironmentObject var player: PlayerManager
    @State private var showFull = false

    var body: some View {
        if let t = player.currentTrack {
            VStack(spacing: 0) {
                Divider()
                HStack(spacing: 12) {
                    ArtworkView(track: t).frame(width: 40, height: 40).cornerRadius(6)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(t.title).font(.subheadline).lineLimit(1)
                        Text(t.artist).font(.caption).foregroundColor(.secondary).lineLimit(1)
                    }
                    Spacer()
                    Button { player.togglePlayPause() } label: {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").font(.title3).frame(width: 36, height: 36)
                    }
                    Button { player.next() } label: {
                        Image(systemName: "forward.fill").font(.title3).frame(width: 36, height: 36)
                    }
                }
                .padding(.horizontal)
                .padding(.vertical, 8)
            }
            .background(Color(UIColor.secondarySystemBackground))
            .contentShape(Rectangle())
            .onTapGesture { showFull = true }
            .sheet(isPresented: $showFull) { NowPlayingView().environmentObject(player).environmentObject(player.progress) }
        }
    }
}

struct NowPlayingView: View {
    @EnvironmentObject var player: PlayerManager
    @EnvironmentObject var progress: PlaybackProgress
    @Environment(\.dismiss) private var dismiss
    @State private var scrubbing = false
    @State private var scrubValue = 0.0

    private var shownTime: Double { scrubbing ? scrubValue : progress.time }

    var body: some View {
        VStack(spacing: 20) {
            HStack {
                Spacer()
                Button("Done") { dismiss() }
            }
            Spacer(minLength: 0)
            ArtworkView(track: player.currentTrack, maxPixel: 600)
                .aspectRatio(1, contentMode: .fit)
                .cornerRadius(14)
                .padding(.horizontal, 24)
            VStack(spacing: 4) {
                Text(player.currentTrack?.title ?? "Not playing").font(.title2.bold()).lineLimit(2).multilineTextAlignment(.center)
                Text(player.currentTrack?.artist ?? "").foregroundColor(.secondary)
                Text(player.currentTrack?.album ?? "").font(.caption).foregroundColor(.secondary)
            }
            VStack(spacing: 2) {
                Slider(value: Binding(get: { shownTime }, set: { scrubValue = $0 }),
                       in: 0...max(player.duration, 1),
                       onEditingChanged: { editing in
                    if editing { scrubValue = progress.time; scrubbing = true }
                    else { player.seek(to: scrubValue); scrubbing = false }
                })
                HStack {
                    Text(formatTime(shownTime))
                    Spacer()
                    Text("-" + formatTime(max(0, player.duration - shownTime)))
                }
                .font(.caption).monospacedDigit().foregroundColor(.secondary)
            }
            HStack(spacing: 30) {
                Button { player.shuffle.toggle() } label: {
                    Image(systemName: "shuffle").font(.title3)
                        .foregroundColor(player.shuffle ? .accentColor : .secondary)
                }
                Button { player.previous() } label: { Image(systemName: "backward.fill").font(.title) }
                Button { player.togglePlayPause() } label: {
                    Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill").font(.system(size: 64))
                }
                Button { player.next() } label: { Image(systemName: "forward.fill").font(.title) }
                Button { player.cycleRepeat() } label: {
                    Image(systemName: player.repeatMode == .one ? "repeat.1" : "repeat").font(.title3)
                        .foregroundColor(player.repeatMode == .off ? .secondary : .accentColor)
                }
            }
            Spacer(minLength: 0)
        }
        .padding()
    }
}

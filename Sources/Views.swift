import SwiftUI

// MARK: - Root

struct RootView: View {
    @EnvironmentObject var library: Library
    @EnvironmentObject var player: PlayerManager

    private var alertText: String? { library.message ?? player.errorMessage }

    var body: some View {
        TabView {
            LibraryView()
                .tabItem { Label(L("Library"), systemImage: "music.note") }
            PlaylistsView()
                .tabItem { Label(L("Playlists"), systemImage: "music.note.list") }
            ImportView()
                .tabItem { Label(L("Add"), systemImage: "square.and.arrow.down") }
            EqualizerView()
                .tabItem { Label(L("Equalizer"), systemImage: "slider.vertical.3") }
            SettingsView()
                .tabItem { Label(L("Settings"), systemImage: "gearshape") }
        }
        .alert("Tuneo",
               isPresented: Binding(get: { alertText != nil },
                                    set: { if !$0 { library.message = nil; player.errorMessage = nil } }),
               actions: { Button(L("OK"), role: .cancel) {} },
               message: { Text(alertText ?? "") })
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
                    Text(track.artistName)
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
            Button { player.playNext(track) } label: { Label(L("Play Next"), systemImage: "forward.end") }
            Button { player.addToQueue(track) } label: { Label(L("Add to Queue"), systemImage: "plus") }
            Menu {
                if library.playlists.isEmpty {
                    Text(L("Create a playlist first"))
                }
                ForEach(library.playlists) { p in
                    Button(p.name) { library.add(track, to: p.id) }
                }
            } label: {
                Label(L("Add to Playlist"), systemImage: "music.note.list")
            }
            if allowDelete {
                Button(role: .destructive) { library.delete(track) } label: { Label(L("Delete File"), systemImage: "trash") }
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if allowDelete {
                Button(role: .destructive) { library.delete(track) } label: { Label(L("Delete"), systemImage: "trash") }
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

struct TrackGroup: Identifiable {
    let id: String
    let name: String
    let tracks: [Track]
}

struct LibraryView: View {
    enum Mode: CaseIterable { case songs, albums, artists }

    @EnvironmentObject var library: Library
    @EnvironmentObject var player: PlayerManager
    @State private var mode: Mode = .songs
    @State private var search = ""

    private func title(_ m: Mode) -> String {
        switch m {
        case .songs: return L("Songs")
        case .albums: return L("Albums")
        case .artists: return L("Artists")
        }
    }

    private var filtered: [Track] {
        let q = Track.fold(search.trimmingCharacters(in: .whitespaces))
        guard !q.isEmpty else { return library.tracks }
        return library.tracks.filter { $0.search.contains(q) }
    }

    private func groups(_ list: [Track], by keyPath: KeyPath<Track, String>, unknown: String) -> [TrackGroup] {
        Dictionary(grouping: list, by: { $0[keyPath: keyPath] })
            .map { entry -> (String, TrackGroup) in
                let name = entry.key.isEmpty ? unknown : entry.key
                return (Track.fold(name), TrackGroup(id: entry.key, name: name, tracks: entry.value))
            }
            .sorted { $0.0 < $1.0 }
            .map { $0.1 }
    }

    var body: some View {
        let list = filtered
        NavigationView {
            VStack(spacing: 0) {
                Picker("", selection: $mode) {
                    ForEach(Mode.allCases, id: \.self) { Text(title($0)).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.bottom, 8)

                if library.tracks.isEmpty {
                    Spacer()
                    VStack(spacing: 8) {
                        Image(systemName: "music.note.list").font(.largeTitle).foregroundColor(.secondary)
                        Text(library.isScanning ? L("Scanning…") : L("No music yet")).font(.headline)
                        Text(L("Open the Add tab to import files or folders, download a link, or copy files in from your computer."))
                            .font(.footnote).foregroundColor(.secondary).multilineTextAlignment(.center)
                            .padding(.horizontal, 32)
                    }
                    Spacer()
                } else {
                    switch mode {
                    case .songs:
                        List {
                            ForEach(Array(list.enumerated()), id: \.element.id) { index, t in
                                TrackRow(track: t, isCurrent: player.currentTrack?.id == t.id) {
                                    player.play(queue: list, startAt: index)
                                }
                            }
                        }
                        .listStyle(.plain)
                        .refreshable { await library.scan() }
                    case .albums:
                        groupList(groups(list, by: \.album, unknown: L("Unknown Album")))
                    case .artists:
                        groupList(groups(list, by: \.artist, unknown: L("Unknown Artist")))
                    }
                }
            }
            .navigationTitle(L("Library"))
            .searchable(text: $search)
        }
        .navigationViewStyle(.stack)
        .safeAreaInset(edge: .bottom) { MiniPlayer() }
    }

    private func groupList(_ items: [TrackGroup]) -> some View {
        List {
            ForEach(items) { g in
                NavigationLink(destination: TrackListView(title: g.name, tracks: g.tracks)) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(g.name).lineLimit(1)
                        Text(Lf(g.tracks.count == 1 ? "%lld song" : "%lld songs", g.tracks.count))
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
                    Text(L("No playlists yet. Tap + to create one.")).foregroundColor(.secondary)
                }
                ForEach(library.playlists) { p in
                    NavigationLink(destination: PlaylistDetailView(playlistID: p.id)) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(p.name)
                            Text(Lf(p.trackIDs.count == 1 ? "%lld song" : "%lld songs", p.trackIDs.count))
                                .font(.caption).foregroundColor(.secondary)
                        }
                    }
                }
                .onDelete { library.deletePlaylists(at: $0) }
            }
            .navigationTitle(L("Playlists"))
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
            Form { TextField(L("Playlist name"), text: $name) }
                .navigationTitle(L("New Playlist"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button(L("Cancel")) { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(L("Save")) { library.createPlaylist(name: name); dismiss() }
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
                Text(L("Empty. Long-press a song in Library and choose Add to Playlist."))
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
        .navigationTitle(playlist?.name ?? L("Playlist"))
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
    @EnvironmentObject var server: WebDAVServer
    @EnvironmentObject var progress: ImportProgress
    @State private var link = ""

    private var serverFooter: String {
        if server.enabled {
            return L("Open this address in a browser on the same Wi-Fi to upload songs, or connect with a WebDAV client: Finder → Go → Connect to Server, Windows → Map network drive, Files app → Connect to Server. Keep Tuneo open while transferring.")
        }
        return server.statusMessage.isEmpty ? L("Turn on to copy music from a computer over Wi-Fi.") : server.statusMessage
    }

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text(L("Import from Files")),
                        footer: Text(L("A folder is copied with all its sub-folders. Songs that are already in the library are skipped."))) {
                    Button(L("Choose audio files…")) {
                        FilePicker.present(folder: false) { urls in
                            Task { await library.importFiles(urls, move: true) }
                        }
                    }
                    .disabled(progress.active)
                    Button(L("Choose a folder…")) {
                        FilePicker.present(folder: true) { urls in
                            if let u = urls.first { Task { await library.importFolder(u) } }
                        }
                    }
                    .disabled(progress.active)
                    if progress.active {
                        VStack(alignment: .leading, spacing: 6) {
                            ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1)))
                            Text(Lf("Importing %lld of %lld…", progress.done, progress.total))
                                .font(.caption).foregroundColor(.secondary)
                        }
                    }
                }
                Section(header: Text(L("Download from link")),
                        footer: Text(L("Direct link to an audio file (mp3, m4a, aac, wav, flac, aiff, caf)."))) {
                    TextField("https://example.com/song.mp3", text: $link)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                    Button {
                        Task {
                            if await library.download(urlString: link) { link = "" }
                        }
                    } label: {
                        HStack {
                            Text(L("Download"))
                            if library.isDownloading { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(library.isDownloading || link.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                Section(header: Text(L("Wi-Fi transfer (WebDAV)")), footer: Text(serverFooter)) {
                    Toggle(L("WebDAV server"), isOn: Binding(
                        get: { server.enabled },
                        set: { on in if on { server.start() } else { server.stop() } }))
                    if server.enabled {
                        Text(server.urlString.isEmpty ? server.statusMessage : server.urlString)
                            .font(.system(.callout, design: .monospaced))
                            .textSelection(.enabled)
                    }
                    SecureField(L("Password (optional)"), text: $server.password)
                }
                Section(header: Text(L("Copy from your computer")),
                        footer: Text(L("Connect the iPhone, open Finder (or iTunes) → your device → Files → Tuneo, and drag songs in. They also appear in the Files app under On My iPhone → Tuneo."))) {
                    Button { Task { await library.scan() } } label: {
                        HStack {
                            Text(L("Rescan library"))
                            Spacer()
                            if library.isScanning {
                                ProgressView()
                            } else {
                                Text(Lf(library.tracks.count == 1 ? "%lld song" : "%lld songs", library.tracks.count))
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle(L("Add Music"))
            .onAppear { server.refreshAddress() }
        }
        .navigationViewStyle(.stack)
        .safeAreaInset(edge: .bottom) { MiniPlayer() }
    }
}

// MARK: - Equalizer

struct EqualizerView: View {
    @EnvironmentObject var player: PlayerManager
    @EnvironmentObject var eq: EQState

    private func label(_ f: Float) -> String {
        f >= 1000 ? "\(Int(f / 1000))k" : "\(Int(f))"
    }

    var body: some View {
        NavigationView {
            Form {
                Section {
                    Toggle(L("Equalizer"), isOn: Binding(get: { eq.enabled }, set: { player.setEQEnabled($0) }))
                    Menu {
                        ForEach(PlayerManager.presets) { p in
                            Button(L(p.name)) { player.apply(p) }
                        }
                    } label: {
                        Label(L("Presets"), systemImage: "slider.horizontal.3")
                    }
                    Button(L("Reset")) { player.apply(PlayerManager.presets[0]) }
                }
                Section(header: Text(L("Bands (dB)"))) {
                    ForEach(0..<PlayerManager.bandFrequencies.count, id: \.self) { i in
                        HStack {
                            Text(label(PlayerManager.bandFrequencies[i]))
                                .font(.caption).monospacedDigit()
                                .frame(width: 36, alignment: .leading)
                            Slider(value: Binding(get: { eq.gains[i] }, set: { player.setGain(i, $0) }),
                                   in: -12...12, step: 0.5)
                            Text(String(format: "%+.1f", eq.gains[i]))
                                .font(.caption).monospacedDigit()
                                .frame(width: 44, alignment: .trailing)
                        }
                        .disabled(!eq.enabled)
                    }
                }
            }
            .navigationTitle(L("Equalizer"))
        }
        .navigationViewStyle(.stack)
        .safeAreaInset(edge: .bottom) { MiniPlayer() }
    }
}

// MARK: - Settings

struct SettingsView: View {
    @AppStorage("lang") private var lang = "auto"

    private var version: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0"
    }

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text(L("Language"))) {
                    Picker(L("Language"), selection: $lang) {
                        Text(L("Automatic")).tag("auto")
                        Text("English").tag("en")
                        Text("Tiếng Việt").tag("vi")
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
                Section(header: Text(L("About"))) {
                    HStack {
                        Text(L("Version"))
                        Spacer()
                        Text(version).foregroundColor(.secondary)
                    }
                    Text(L("Supported formats: mp3, m4a, aac, wav, flac, aiff, caf"))
                        .font(.footnote).foregroundColor(.secondary)
                }
            }
            .navigationTitle(L("Settings"))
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
                        Text(t.artistName).font(.caption).foregroundColor(.secondary).lineLimit(1)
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
            .sheet(isPresented: $showFull) {
                NowPlayingView().environmentObject(player).environmentObject(player.progress)
            }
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
                Button(L("Done")) { dismiss() }
            }
            Spacer(minLength: 0)
            ArtworkView(track: player.currentTrack, maxPixel: 600)
                .aspectRatio(1, contentMode: .fit)
                .cornerRadius(14)
                .padding(.horizontal, 24)
            VStack(spacing: 4) {
                Text(player.currentTrack?.title ?? L("Not playing"))
                    .font(.title2.bold()).lineLimit(2).multilineTextAlignment(.center)
                Text(player.currentTrack?.artistName ?? "").foregroundColor(.secondary)
                Text(player.currentTrack?.albumName ?? "").font(.caption).foregroundColor(.secondary)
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

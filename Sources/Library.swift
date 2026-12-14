import Foundation
import AVFoundation
import UIKit
import ImageIO

// MARK: - Artwork (small thumbnails, cached in memory and on disk)

/// Lets at most `limit` tasks run at once, so scrolling a long list never overloads a slow phone.
actor Gate {
    private var running = 0
    private let limit: Int
    private var waiters: [CheckedContinuation<Void, Never>] = []
    init(limit: Int) { self.limit = limit }

    func enter() async {
        if running < limit { running += 1; return }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in waiters.append(c) }
    }

    func leave() {
        if waiters.isEmpty { running -= 1 } else { waiters.removeFirst().resume() }
    }
}

enum ArtworkLoader {
    private static let memory: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 60
        return c
    }()
    private static let gate = Gate(limit: 2)
    private static let diskDir: URL = {
        let u = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("art", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()

    private static func base(for id: String) -> URL {
        var h: UInt64 = 0xcbf29ce484222325            // FNV-1a: stable between launches
        for b in id.utf8 { h ^= UInt64(b); h = h &* 0x100000001b3 }
        return diskDir.appendingPathComponent(String(h, radix: 16))
    }

    static func forget(_ id: String) {
        let b = base(for: id)
        try? FileManager.default.removeItem(at: b.appendingPathExtension("jpg"))
        try? FileManager.default.removeItem(at: b.appendingPathExtension("none"))
    }

    static func image(for track: Track, maxPixel: CGFloat = 132) async -> UIImage? {
        let key = "\(track.id)#\(Int(maxPixel))" as NSString
        if let hit = memory.object(forKey: key) { return hit }

        let useDisk = maxPixel <= 200                      // list thumbnails are kept on disk
        let b = base(for: track.id)
        if useDisk {
            if let data = try? Data(contentsOf: b.appendingPathExtension("jpg")), let img = UIImage(data: data) {
                memory.setObject(img, forKey: key)
                return img
            }
            if FileManager.default.fileExists(atPath: b.appendingPathExtension("none").path) { return nil }
        }

        await gate.enter()
        var image: UIImage?
        var definitive = false
        if !Task.isCancelled {
            (image, definitive) = await extract(track, maxPixel: maxPixel)
        }
        await gate.leave()
        guard definitive else { return nil }

        if let image {
            memory.setObject(image, forKey: key)
            if useDisk, let d = image.jpegData(compressionQuality: 0.7) { try? d.write(to: b.appendingPathExtension("jpg")) }
        } else if useDisk {
            FileManager.default.createFile(atPath: b.appendingPathExtension("none").path, contents: nil)
        }
        return image
    }

    /// Returns (image, definitive). definitive == false means "could not read the file, try again later".
    private static func extract(_ track: Track, maxPixel: CGFloat) async -> (UIImage?, Bool) {
        let asset = AVURLAsset(url: track.url)
        guard let items = try? await asset.load(.commonMetadata) else { return (nil, false) }
        for item in items where item.commonKey == .commonKeyArtwork {
            let data: Data? = try? await item.load(.dataValue)
            if let data, let img = downsample(data, maxPixel: maxPixel) { return (img, true) }
        }
        return (nil, true)
    }

    private static func downsample(_ data: Data, maxPixel: CGFloat) -> UIImage? {
        let srcOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let src = CGImageSourceCreateWithData(data as CFData, srcOpts as CFDictionary) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }
}

// MARK: - Import support types

final class ImportProgress: ObservableObject {
    @Published var active = false
    @Published var done = 0
    @Published var total = 0
}

struct ImportItem {
    let source: URL
    let relative: String          // destination path inside Documents
}

struct ImportResult {
    var imported = 0
    var skipped = 0
    var failed = 0
    var unsupported = 0
    var firstError: String?
}

// MARK: - Library

@MainActor
final class Library: ObservableObject {
    @Published private(set) var tracks: [Track] = []
    @Published var playlists: [Playlist] = []
    @Published var isScanning = false
    @Published var isDownloading = false
    @Published var message: String?

    let importProgress = ImportProgress()

    struct CachedTrack: Codable { var date: Date; var track: Track }
    private var cache: [String: CachedTrack] = [:]
    private var needsRescan = false
    private var isImporting = false
    private let metaURL = Storage.appSupport.appendingPathComponent("meta2.json")
    private let playlistsURL = Storage.appSupport.appendingPathComponent("playlists.json")

    init() {
        loadPlaylists()
        loadMeta()
        tracks = Self.sorted(cache.values.map { $0.track })      // instant UI from the saved cache
    }

    // MARK: Scanning

    static func sorted(_ list: [Track]) -> [Track] {
        list.sorted { $0.key == $1.key ? $0.id < $1.id : $0.key < $1.key }
    }

    /// Safe to call at any time: if a scan is already running, it simply runs once more when it finishes.
    func scan() async {
        if isScanning { needsRescan = true; return }
        isScanning = true
        repeat {
            needsRescan = false
            await scanOnce()
        } while needsRescan
        isScanning = false
    }

    private func scanOnce() async {
        let files = await Task.detached(priority: .utility) { Library.audioFiles() }.value
        var result: [Track] = []
        var fresh: [(URL, Date, String)] = []
        for f in files {
            if let c = cache[f.2], c.date == f.1 { result.append(c.track) } else { fresh.append(f) }
        }
        var changed = false
        var sincePublish = 0
        for (url, date, id) in fresh {                           // only new or modified files are read
            let t = await Self.readTrack(url: url, id: id)
            cache[id] = CachedTrack(date: date, track: t)
            result.append(t)
            changed = true
            sincePublish += 1
            if sincePublish >= 25 { tracks = Self.sorted(result); sincePublish = 0 }
        }
        let ids = Set(files.map { $0.2 })
        if cache.keys.contains(where: { !ids.contains($0) }) {
            cache = cache.filter { ids.contains($0.key) }
            changed = true
        }
        tracks = Self.sorted(result)
        if changed { saveMeta() }
    }

    nonisolated static func audioFiles() -> [(URL, Date, String)] {
        let root = Storage.documents.resolvingSymlinksInPath()
        let rootComps = root.pathComponents
        var out: [(URL, Date, String)] = []
        var seen = Set<String>()
        guard let en = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]) else { return out }
        for case let url as URL in en {
            guard Storage.audioExtensions.contains(url.pathExtension.lowercased()) else { continue }
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
            guard values?.isRegularFile == true else { continue }
            let comps = url.resolvingSymlinksInPath().pathComponents
            guard comps.count > rootComps.count, Array(comps.prefix(rootComps.count)) == rootComps else { continue }
            let id = comps.dropFirst(rootComps.count).joined(separator: "/")
            guard seen.insert(id).inserted else { continue }     // one entry per real file
            out.append((Storage.documents.appendingPathComponent(id), values?.contentModificationDate ?? .distantPast, id))
        }
        return out
    }

    nonisolated static func readTrack(url: URL, id: String) async -> Track {
        let asset = AVURLAsset(url: url)
        var title = url.deletingPathExtension().lastPathComponent
        var artist = ""
        var album = ""
        if let items = try? await asset.load(.commonMetadata) {
            for item in items {
                guard let key = item.commonKey, key != .commonKeyArtwork else { continue }
                let value: String? = try? await item.load(.stringValue)
                guard let v = value?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty else { continue }
                switch key {
                case .commonKeyTitle: title = v
                case .commonKeyArtist: artist = v
                case .commonKeyAlbumName: album = v
                default: break
                }
            }
        }
        var seconds = 0.0
        if let d = try? await asset.load(.duration) {
            let s = CMTimeGetSeconds(d)
            seconds = s.isFinite ? s : 0
        }
        return Track(id: id, title: title, artist: artist, album: album, duration: seconds)
    }

    private func loadMeta() {
        guard let data = try? Data(contentsOf: metaURL),
              let m = try? JSONDecoder().decode([String: CachedTrack].self, from: data) else { return }
        cache = m
    }

    private func saveMeta() {
        if let data = try? JSONEncoder().encode(cache) { try? data.write(to: metaURL, options: .atomic) }
    }

    // MARK: Import (files and folders)

    nonisolated static func uniqueURL(_ url: URL) -> URL {
        let dir = url.deletingLastPathComponent()
        let base = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        var candidate = url
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
            n += 1
        }
        return candidate
    }

    /// Files chosen in the picker (`move: true` for the private copies iOS gives us) or opened from another app.
    func importFiles(_ urls: [URL], move: Bool = false) async {
        guard !isImporting else { return }
        isImporting = true
        defer { isImporting = false }
        let items = urls.map { ImportItem(source: $0, relative: $0.lastPathComponent) }
        await runImport(items, move: move)
    }

    /// A whole folder, including sub-folders. The folder structure is kept inside Tuneo.
    func importFolder(_ folder: URL) async {
        guard !isImporting else { return }
        isImporting = true
        defer { isImporting = false }
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        let items = await Task.detached(priority: .utility) { Library.collect(folder: folder) }.value
        await runImport(items, move: false)
    }

    nonisolated static func collect(folder: URL) -> [ImportItem] {
        var items: [ImportItem] = []
        let baseComps = folder.resolvingSymlinksInPath().pathComponents
        let name = folder.lastPathComponent
        guard let en = FileManager.default.enumerator(
            at: folder,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        for case let url as URL in en {
            guard Storage.audioExtensions.contains(url.pathExtension.lowercased()) else { continue }
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            let comps = url.resolvingSymlinksInPath().pathComponents
            let rel: [String]
            if comps.count > baseComps.count, Array(comps.prefix(baseComps.count)) == baseComps {
                rel = Array(comps.dropFirst(baseComps.count))
            } else {
                rel = [url.lastPathComponent]
            }
            items.append(ImportItem(source: url, relative: ([name] + rel).joined(separator: "/")))
        }
        return items
    }

    private func runImport(_ items: [ImportItem], move: Bool) async {
        guard !items.isEmpty else { message = L("No supported audio files found."); return }
        let prog = importProgress
        prog.done = 0
        prog.total = items.count
        prog.active = true
        let result = await Task.detached(priority: .utility) {
            Library.performImport(items: items, move: move) { done in
                DispatchQueue.main.async { prog.done = done }
            }
        }.value
        prog.active = false
        await scan()
        message = Self.summary(result)
    }

    nonisolated static func performImport(items: [ImportItem], move: Bool, progress: @escaping (Int) -> Void) -> ImportResult {
        let fm = FileManager.default
        var r = ImportResult()
        for (i, item) in items.enumerated() {
            defer { if (i + 1) % 4 == 0 || i + 1 == items.count { progress(i + 1) } }
            let src = item.source
            let scoped = src.startAccessingSecurityScopedResource()
            defer { if scoped { src.stopAccessingSecurityScopedResource() } }

            guard Storage.audioExtensions.contains(src.pathExtension.lowercased()) else {
                r.unsupported += 1
                if move { try? fm.removeItem(at: src) }
                continue
            }
            var dest = Storage.documents.appendingPathComponent(item.relative)
            if fm.fileExists(atPath: dest.path) {
                let a = try? src.resourceValues(forKeys: [.fileSizeKey]).fileSize
                let b = try? dest.resourceValues(forKeys: [.fileSizeKey]).fileSize
                if let a, let b, a == b {                       // same name and size: already imported
                    r.skipped += 1
                    if move { try? fm.removeItem(at: src) }
                    continue
                }
                dest = uniqueURL(dest)
            }
            do {
                try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                if move {
                    do { try fm.moveItem(at: src, to: dest) }
                    catch { try fm.copyItem(at: src, to: dest); try? fm.removeItem(at: src) }
                } else {
                    try fm.copyItem(at: src, to: dest)
                }
                r.imported += 1
            } catch {
                try? fm.removeItem(at: dest)                    // never leave a half-copied file behind
                r.failed += 1
                if r.firstError == nil { r.firstError = error.localizedDescription }
            }
        }
        return r
    }

    static func summary(_ r: ImportResult) -> String {
        if r.imported > 0 {
            var s = Lf("Imported %lld file(s).", r.imported)
            if r.skipped > 0 { s += Lf(" %lld already in library.", r.skipped) }
            if r.failed > 0 { s += Lf(" %lld failed.", r.failed) }
            if r.unsupported > 0 { s += Lf(" %lld unsupported.", r.unsupported) }
            return s
        }
        if r.failed > 0 { return Lf("Import failed: %@", r.firstError ?? "?") }
        if r.skipped > 0 { return L("Already in your library.") }
        return L("No supported audio files found.")
    }

    // MARK: Download

    /// Returns true when a file was downloaded and added to the library.
    @discardableResult
    func download(urlString: String) async -> Bool {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            message = L("Please enter a valid http(s) link.")
            return false
        }
        isDownloading = true
        defer { isDownloading = false }
        do {
            let (tmp, response) = try await URLSession.shared.download(from: url)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                try? FileManager.default.removeItem(at: tmp)
                message = Lf("Server returned HTTP %lld.", http.statusCode)
                return false
            }
            var name = response.suggestedFilename ?? url.lastPathComponent
            if name.isEmpty { name = "download" }
            name = name.removingPercentEncoding ?? name
            let ext = (name as NSString).pathExtension.lowercased()
            guard Storage.audioExtensions.contains(ext) else {
                try? FileManager.default.removeItem(at: tmp)
                message = L("That link is not a supported audio file (mp3, m4a, aac, wav, flac, aiff, caf).")
                return false
            }
            let dest = Self.uniqueURL(Storage.documents.appendingPathComponent(name))
            try FileManager.default.moveItem(at: tmp, to: dest)
            await scan()
            message = Lf("Downloaded %@.", dest.lastPathComponent)
            return true
        } catch {
            message = error.localizedDescription
            return false
        }
    }

    // MARK: Delete

    func delete(_ track: Track) {
        try? FileManager.default.removeItem(at: track.url)
        ArtworkLoader.forget(track.id)
        cache[track.id] = nil
        saveMeta()
        tracks.removeAll { $0.id == track.id }
        for i in playlists.indices { playlists[i].trackIDs.removeAll { $0 == track.id } }
        savePlaylists()
    }

    // MARK: Playlists

    func tracks(in playlist: Playlist) -> [Track] {
        let map = Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, $0) })
        return playlist.trackIDs.compactMap { map[$0] }
    }

    func createPlaylist(name: String) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return }
        playlists.append(Playlist(name: n))
        savePlaylists()
    }

    func deletePlaylists(at offsets: IndexSet) {
        playlists.remove(atOffsets: offsets)
        savePlaylists()
    }

    func add(_ track: Track, to playlistID: UUID) {
        guard let i = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        if !playlists[i].trackIDs.contains(track.id) { playlists[i].trackIDs.append(track.id) }
        savePlaylists()
    }

    func remove(trackIDs: [String], from playlistID: UUID) {
        guard let i = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        playlists[i].trackIDs.removeAll { trackIDs.contains($0) }
        savePlaylists()
    }

    func move(in playlistID: UUID, visible: [Track], from: IndexSet, to: Int) {
        guard let i = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        var ids = visible.map { $0.id }
        ids.move(fromOffsets: from, toOffset: to)
        playlists[i].trackIDs = ids
        savePlaylists()
    }

    private func loadPlaylists() {
        guard let data = try? Data(contentsOf: playlistsURL),
              let list = try? JSONDecoder().decode([Playlist].self, from: data) else { return }
        playlists = list
    }

    private func savePlaylists() {
        if let data = try? JSONEncoder().encode(playlists) {
            try? data.write(to: playlistsURL, options: .atomic)
        }
    }
}

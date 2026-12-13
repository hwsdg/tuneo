import Foundation
import AVFoundation
import UIKit
import ImageIO

enum ArtworkLoader {
    // Small thumbnails only: decoding full-size covers is what eats RAM on old phones.
    private static let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>(); c.countLimit = 60; return c
    }()
    private static let misses: NSCache<NSString, NSNumber> = {
        let c = NSCache<NSString, NSNumber>(); c.countLimit = 2000; return c
    }()

    static func image(for track: Track, maxPixel: CGFloat = 132) async -> UIImage? {
        let key = "\(track.id)#\(Int(maxPixel))" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        if misses.object(forKey: track.id as NSString) != nil { return nil }
        let asset = AVURLAsset(url: track.url)
        guard let items = try? await asset.load(.commonMetadata) else { return nil }
        for item in items where item.commonKey == .commonKeyArtwork {
            let data: Data? = try? await item.load(.dataValue)
            if let data, let img = downsample(data, maxPixel: maxPixel) {
                cache.setObject(img, forKey: key)
                return img
            }
        }
        misses.setObject(1, forKey: track.id as NSString)
        return nil
    }

    private static func downsample(_ data: Data, maxPixel: CGFloat) -> UIImage? {
        let opts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let src = CGImageSourceCreateWithData(data as CFData, opts as CFDictionary) else { return nil }
        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }
}

@MainActor
final class Library: ObservableObject {
    @Published private(set) var tracks: [Track] = []
    @Published var playlists: [Playlist] = []
    @Published var isScanning = false
    @Published var isDownloading = false
    @Published var message: String?

    struct CachedTrack: Codable { var date: Date; var track: Track }
    private var cache: [String: CachedTrack] = [:]
    private let metaURL = Storage.appSupport.appendingPathComponent("meta.json")
    private let playlistsURL = Storage.appSupport.appendingPathComponent("playlists.json")

    init() {
        loadPlaylists()
        loadMeta()
        tracks = Self.sorted(cache.values.map { $0.track })   // instant UI from the saved cache
    }

    // MARK: Scanning

    static func sorted(_ list: [Track]) -> [Track] {
        list.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    func scan() async {
        if isScanning { return }
        isScanning = true
        defer { isScanning = false }
        // Directory walk happens off the main thread.
        let files = await Task.detached(priority: .utility) { Library.audioFiles() }.value
        var result: [Track] = []
        var changed = false
        var sincePublish = 0
        for (url, date, id) in files {
            if let c = cache[id], c.date == date { result.append(c.track); continue }
            let t = await Self.readTrack(url: url, id: id)   // only new/modified files are read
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

    private func loadMeta() {
        guard let data = try? Data(contentsOf: metaURL),
              let m = try? JSONDecoder().decode([String: CachedTrack].self, from: data) else { return }
        cache = m
    }

    private func saveMeta() {
        if let data = try? JSONEncoder().encode(cache) { try? data.write(to: metaURL, options: .atomic) }
    }

    nonisolated static func audioFiles() -> [(URL, Date, String)] {
        let root = Storage.documents
        let rootCount = root.pathComponents.count
        var out: [(URL, Date, String)] = []
        guard let en = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]) else { return out }
        for case let url as URL in en {
            guard Storage.audioExtensions.contains(url.pathExtension.lowercased()) else { continue }
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
            guard values?.isRegularFile == true else { continue }
            let comps = url.pathComponents
            let id: String
            if comps.count > rootCount, Array(comps.prefix(rootCount)) == root.pathComponents {
                id = comps.dropFirst(rootCount).joined(separator: "/")
            } else {
                id = url.lastPathComponent
            }
            out.append((url, values?.contentModificationDate ?? .distantPast, id))
        }
        return out
    }

    nonisolated static func readTrack(url: URL, id: String) async -> Track {
        let asset = AVURLAsset(url: url)
        var title = url.deletingPathExtension().lastPathComponent
        var artist = "Unknown Artist"
        var album = "Unknown Album"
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

    // MARK: Import / download / delete

    nonisolated static func uniqueDestination(for filename: String) -> URL {
        let base = (filename as NSString).deletingPathExtension
        let ext = (filename as NSString).pathExtension
        var candidate = Storage.documents.appendingPathComponent(filename)
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            let name = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
            candidate = Storage.documents.appendingPathComponent(name)
            n += 1
        }
        return candidate
    }

    func importFiles(_ urls: [URL]) async {
        var imported = 0
        for u in urls {
            let scoped = u.startAccessingSecurityScopedResource()
            defer { if scoped { u.stopAccessingSecurityScopedResource() } }
            guard Storage.audioExtensions.contains(u.pathExtension.lowercased()) else { continue }
            if u.path.hasPrefix(Storage.documents.path) { continue }   // already inside the app folder
            let dest = Self.uniqueDestination(for: u.lastPathComponent)
            let result: Result<Void, Error> = await Task.detached {
                Result { try FileManager.default.copyItem(at: u, to: dest) }
            }.value
            switch result {
            case .success: imported += 1
            case .failure(let e): message = e.localizedDescription
            }
        }
        await scan()
        if imported > 0 { message = "Imported \(imported) file(s)." }
        else if message == nil { message = "No supported audio files were imported." }
    }

    func download(urlString: String) async {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            message = "Please enter a valid http(s) link."
            return
        }
        isDownloading = true
        defer { isDownloading = false }
        do {
            let (tmp, response) = try await URLSession.shared.download(from: url)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                try? FileManager.default.removeItem(at: tmp)
                message = "Server returned HTTP \(http.statusCode)."
                return
            }
            var name = response.suggestedFilename ?? url.lastPathComponent
            if name.isEmpty { name = "download" }
            name = name.removingPercentEncoding ?? name
            let ext = (name as NSString).pathExtension.lowercased()
            guard Storage.audioExtensions.contains(ext) else {
                try? FileManager.default.removeItem(at: tmp)
                message = "That link is not a supported audio file (mp3, m4a, aac, wav, flac, aiff, caf)."
                return
            }
            let dest = Self.uniqueDestination(for: name)
            try FileManager.default.moveItem(at: tmp, to: dest)
            await scan()
            message = "Downloaded \(dest.lastPathComponent)."
        } catch {
            message = error.localizedDescription
        }
    }

    func delete(_ track: Track) {
        try? FileManager.default.removeItem(at: track.url)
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

import Foundation

enum Storage {
    static let documents: URL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    static let appSupport: URL = {
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    static let audioExtensions: Set<String> = ["mp3", "m4a", "aac", "wav", "flac", "aif", "aiff", "aifc", "caf", "m4b", "mp4", "alac"]
}

struct Track: Identifiable, Hashable, Codable {
    let id: String            // path relative to the Documents folder
    var title: String
    var artist: String        // empty = unknown
    var album: String         // empty = unknown
    var duration: Double
    var key: String           // pre-computed sort key (cheap sorting on slow phones)
    var search: String        // pre-computed search text

    init(id: String, title: String, artist: String, album: String, duration: Double) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.key = Track.fold(title)
        self.search = Track.fold(title + " " + artist + " " + album)
    }

    var url: URL { Storage.documents.appendingPathComponent(id) }
    var artistName: String { artist.isEmpty ? L("Unknown Artist") : artist }
    var albumName: String { album.isEmpty ? L("Unknown Album") : album }

    /// Lower-case and accent-insensitive ("Đặng" -> "dang"), so Vietnamese titles sort and search naturally.
    static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .replacingOccurrences(of: "đ", with: "d")
    }
}

struct Playlist: Identifiable, Codable, Hashable {
    var id = UUID()
    var name: String
    var trackIDs: [String] = []
}

func formatTime(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds > 0 else { return "0:00" }
    let s = Int(seconds)
    let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
}

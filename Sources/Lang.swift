import Foundation

/// Tiny built-in localization: English text is the key, Vietnamese comes from this table.
/// Language is chosen in Settings (Automatic follows the iPhone language).
enum Lang {
    static let systemIsVietnamese: Bool = Locale.preferredLanguages.first?.lowercased().hasPrefix("vi") ?? false

    static var isVietnamese: Bool {
        switch UserDefaults.standard.string(forKey: "lang") ?? "auto" {
        case "vi": return true
        case "en": return false
        default: return systemIsVietnamese
        }
    }

    static let vi: [String: String] = [
        // Tabs and titles
        "Library": "Thư viện",
        "Playlists": "Danh sách phát",
        "Add": "Thêm",
        "Equalizer": "Chỉnh âm",
        "Settings": "Cài đặt",
        "Add Music": "Thêm nhạc",
        "Playlist": "Danh sách phát",
        "New Playlist": "Danh sách phát mới",

        // Library
        "Songs": "Bài hát",
        "Albums": "Album",
        "Artists": "Nghệ sĩ",
        "Unknown Artist": "Nghệ sĩ không rõ",
        "Unknown Album": "Album không rõ",
        "No music yet": "Chưa có nhạc",
        "Scanning…": "Đang quét…",
        "Open the Add tab to import files or folders, download a link, or copy files in from your computer.":
            "Mở tab Thêm để nhập file hoặc thư mục, tải từ liên kết, hoặc chép file từ máy tính.",
        "%lld song": "%lld bài hát",
        "%lld songs": "%lld bài hát",

        // Track menu
        "Play Next": "Phát tiếp theo",
        "Add to Queue": "Thêm vào hàng đợi",
        "Add to Playlist": "Thêm vào danh sách phát",
        "Create a playlist first": "Hãy tạo danh sách phát trước",
        "Delete File": "Xóa file",
        "Delete": "Xóa",

        // Playlists
        "No playlists yet. Tap + to create one.": "Chưa có danh sách phát. Nhấn + để tạo.",
        "Playlist name": "Tên danh sách phát",
        "Cancel": "Hủy",
        "Save": "Lưu",
        "Empty. Long-press a song in Library and choose Add to Playlist.":
            "Trống. Nhấn giữ một bài hát trong Thư viện rồi chọn Thêm vào danh sách phát.",

        // Add tab
        "Import from Files": "Nhập từ Tệp",
        "Choose audio files…": "Chọn file nhạc…",
        "Choose a folder…": "Chọn thư mục…",
        "A folder is copied with all its sub-folders. Songs that are already in the library are skipped.":
            "Thư mục được sao chép cùng mọi thư mục con. Bài hát đã có trong thư viện sẽ được bỏ qua.",
        "Importing %lld of %lld…": "Đang nhập %lld / %lld…",
        "Download from link": "Tải từ liên kết",
        "Direct link to an audio file (mp3, m4a, aac, wav, flac, aiff, caf).":
            "Liên kết trực tiếp tới file nhạc (mp3, m4a, aac, wav, flac, aiff, caf).",
        "Download": "Tải xuống",
        "Wi-Fi transfer (WebDAV)": "Truyền qua Wi-Fi (WebDAV)",
        "WebDAV server": "Máy chủ WebDAV",
        "Password (optional)": "Mật khẩu (tùy chọn)",
        "Open this address in a browser on the same Wi-Fi to upload songs, or connect with a WebDAV client: Finder → Go → Connect to Server, Windows → Map network drive, Files app → Connect to Server. Keep Tuneo open while transferring.":
            "Mở địa chỉ này trong trình duyệt trên cùng mạng Wi-Fi để tải bài hát lên, hoặc kết nối bằng ứng dụng WebDAV: Finder → Đi → Kết nối với máy chủ, Windows → Map network drive, app Tệp → Kết nối với máy chủ. Hãy giữ Tuneo mở trong lúc truyền.",
        "Turn on to copy music from a computer over Wi-Fi.": "Bật để chép nhạc từ máy tính qua Wi-Fi.",
        "Starting…": "Đang khởi động…",
        "Running": "Đang chạy",
        "Connect to Wi-Fi first": "Hãy kết nối Wi-Fi trước",
        "Can't start server: %@": "Không khởi động được máy chủ: %@",
        "Server error: %@": "Lỗi máy chủ: %@",
        "Copy from your computer": "Chép từ máy tính",
        "Connect the iPhone, open Finder (or iTunes) → your device → Files → Tuneo, and drag songs in. They also appear in the Files app under On My iPhone → Tuneo.":
            "Kết nối iPhone, mở Finder (hoặc iTunes) → thiết bị của bạn → Tệp → Tuneo rồi kéo bài hát vào. Chúng cũng hiện trong app Tệp, mục Trên iPhone → Tuneo.",
        "Rescan library": "Quét lại thư viện",

        // Messages
        "Imported %lld file(s).": "Đã nhập %lld file.",
        " %lld already in library.": " %lld file đã có sẵn.",
        " %lld failed.": " %lld file bị lỗi.",
        " %lld unsupported.": " %lld file không hỗ trợ.",
        "Import failed: %@": "Nhập thất bại: %@",
        "Already in your library.": "Đã có sẵn trong thư viện.",
        "No supported audio files found.": "Không tìm thấy file nhạc được hỗ trợ.",
        "Please enter a valid http(s) link.": "Vui lòng nhập liên kết http(s) hợp lệ.",
        "Server returned HTTP %lld.": "Máy chủ trả về lỗi HTTP %lld.",
        "That link is not a supported audio file (mp3, m4a, aac, wav, flac, aiff, caf).":
            "Liên kết này không phải file nhạc được hỗ trợ (mp3, m4a, aac, wav, flac, aiff, caf).",
        "Downloaded %@.": "Đã tải %@.",
        "Can't play \"%@\".": "Không phát được \"%@\".",
        "Audio engine error: %@": "Lỗi bộ phát âm thanh: %@",
        "OK": "OK",

        // Equalizer
        "Presets": "Cài đặt sẵn",
        "Reset": "Đặt lại",
        "Bands (dB)": "Băng tần (dB)",
        "Flat": "Phẳng",
        "Bass Boost": "Tăng trầm",
        "Treble Boost": "Tăng bổng",
        "Vocal": "Giọng hát",
        "Rock": "Rock",
        "Pop": "Pop",
        "Classical": "Cổ điển",
        "Dance": "Dance",

        // Now playing & settings
        "Done": "Xong",
        "Not playing": "Chưa phát",
        "Language": "Ngôn ngữ",
        "Automatic": "Tự động",
        "About": "Giới thiệu",
        "Version": "Phiên bản",
        "Supported formats: mp3, m4a, aac, wav, flac, aiff, caf": "Định dạng hỗ trợ: mp3, m4a, aac, wav, flac, aiff, caf"
    ]
}

/// Translate a UI string.
func L(_ key: String) -> String {
    guard Lang.isVietnamese else { return key }
    return Lang.vi[key] ?? key
}

/// Translate a format string and fill in the arguments (%lld for Int, %@ for String).
func Lf(_ key: String, _ args: CVarArg...) -> String {
    String(format: L(key), arguments: args)
}

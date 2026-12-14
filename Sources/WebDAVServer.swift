import Foundation
import Network
import UIKit
import Darwin

// MARK: - Helpers

private let httpDateFormatter: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = TimeZone(identifier: "GMT")
    f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
    return f
}()

private func xmlEscape(_ s: String) -> String {
    s.replacingOccurrences(of: "&", with: "&amp;")
        .replacingOccurrences(of: "<", with: "&lt;")
        .replacingOccurrences(of: ">", with: "&gt;")
        .replacingOccurrences(of: "\"", with: "&quot;")
}

private func contentType(for ext: String) -> String {
    switch ext.lowercased() {
    case "mp3": return "audio/mpeg"
    case "m4a", "m4b", "mp4", "alac": return "audio/mp4"
    case "aac": return "audio/aac"
    case "wav": return "audio/wav"
    case "flac": return "audio/flac"
    case "aif", "aiff", "aifc": return "audio/aiff"
    case "caf": return "audio/x-caf"
    case "jpg", "jpeg": return "image/jpeg"
    case "png": return "image/png"
    case "txt", "lrc": return "text/plain; charset=utf-8"
    default: return "application/octet-stream"
    }
}

private func pathParts(_ path: String) -> [String] {
    path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
}

private func decodeTarget(_ raw: String) -> String {
    var t = raw
    if t.lowercased().hasPrefix("http"), let u = URL(string: t) { return u.path.isEmpty ? "/" : u.path }
    if let q = t.firstIndex(of: "?") { t = String(t[..<q]) }
    return t.removingPercentEncoding ?? t
}

// MARK: - Server

/// Small WebDAV server (RFC 4918 class 1/2) for copying music onto the phone over Wi-Fi.
/// Uploads are streamed to disk in 64 KB pieces, so memory use stays tiny.
final class WebDAVServer: ObservableObject {
    @Published private(set) var enabled = false
    @Published private(set) var urlString = ""
    @Published private(set) var statusMessage = ""
    @Published var password: String = UserDefaults.standard.string(forKey: "davPassword") ?? "" {
        didSet {
            UserDefaults.standard.set(password, forKey: "davPassword")
            let p = password
            queue.async { self.currentPassword = p }
        }
    }

    /// Called (debounced) after files were added, changed or removed.
    var onChange: (() -> Void)?

    private let queue = DispatchQueue(label: "tuneo.webdav")
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: DAVConnection] = [:]
    private var debounce: DispatchWorkItem?
    private var activePort: UInt16 = 0
    private var currentPassword = UserDefaults.standard.string(forKey: "davPassword") ?? ""

    func start() {
        guard !enabled else { return }
        enabled = true
        urlString = ""
        statusMessage = L("Starting…")
        UIApplication.shared.isIdleTimerDisabled = true      // keep the screen awake while transferring
        queue.async { self.begin(port: NWEndpoint.Port(rawValue: 8080)) }
    }

    func stop() {
        enabled = false
        urlString = ""
        statusMessage = ""
        UIApplication.shared.isIdleTimerDisabled = false
        queue.async {
            self.listener?.cancel()
            self.listener = nil
            let all = Array(self.connections.values)
            self.connections.removeAll()
            all.forEach { $0.shutdown() }
        }
    }

    func refreshAddress() {
        queue.async { if self.listener != nil, self.activePort != 0 { self.publishAddress() } }
    }

    // Everything below runs on `queue`.

    private func begin(port: NWEndpoint.Port?) {
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true            // restart on the same port without waiting
            let l: NWListener
            if let port { l = try NWListener(using: params, on: port) } else { l = try NWListener(using: params) }
            l.stateUpdateHandler = { [weak self] state in
                self?.handle(state: state, listener: l, fixedPort: port != nil)
            }
            l.newConnectionHandler = { [weak self] c in self?.accept(c) }
            listener = l
            l.start(queue: queue)
        } catch {
            fail(Lf("Can't start server: %@", error.localizedDescription))
        }
    }

    private func handle(state: NWListener.State, listener l: NWListener, fixedPort: Bool) {
        guard l === listener else { return }
        switch state {
        case .ready:
            activePort = l.port?.rawValue ?? 0
            publishAddress()
        case .failed(let error):
            l.cancel()
            listener = nil
            if fixedPort { begin(port: nil) }        // port 8080 busy: let the system pick one
            else { fail(Lf("Server error: %@", error.localizedDescription)) }
        default:
            break
        }
    }

    private func publishAddress() {
        let ip = Self.localIPAddress()
        let port = activePort
        DispatchQueue.main.async {
            guard self.enabled else { return }
            self.urlString = "http://\(ip ?? "<iPhone IP>"):\(port)/"
            self.statusMessage = ip == nil ? L("Connect to Wi-Fi first") : L("Running")
        }
    }

    private func fail(_ message: String) {
        DispatchQueue.main.async {
            self.enabled = false
            self.urlString = ""
            self.statusMessage = message
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    private func accept(_ c: NWConnection) {
        let conn = DAVConnection(connection: c, root: Storage.documents, password: currentPassword, queue: queue,
                                 onChange: { [weak self] in self?.noteChange() },
                                 onClose: { [weak self] id in self?.connections[id] = nil })
        connections[ObjectIdentifier(conn)] = conn
        conn.start()
    }

    private func noteChange() {
        debounce?.cancel()
        let w = DispatchWorkItem { [weak self] in
            DispatchQueue.main.async { self?.onChange?() }
        }
        debounce = w
        queue.asyncAfter(deadline: .now() + 1.5, execute: w)
    }

    static func localIPAddress() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }
        var found: String?
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = ptr.pointee
            guard let sa = ifa.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) else { continue }
            let name = String(cString: ifa.ifa_name)
            guard name == "en0" || name.hasPrefix("bridge") else { continue }   // Wi-Fi or hotspot
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                found = String(cString: host)
                if name == "en0" { break }
            }
        }
        return found
    }
}

// MARK: - One client connection

final class DAVConnection {
    private struct Request {
        var method: String
        var path: String
        var version: String
        var headers: [String: String]
    }

    private enum State { case headers, fixed, chunkSize, chunkData, chunkCRLF, trailer, responding }

    private static let crlf = Data([13, 10])
    private static let crlf2 = Data([13, 10, 13, 10])

    private let conn: NWConnection
    private let root: URL
    private let password: String
    private let queue: DispatchQueue
    private let onChange: () -> Void
    private let onClose: (ObjectIdentifier) -> Void
    private let fm = FileManager.default

    private var state: State = .headers
    private var buf = Data()
    private var remaining = 0
    private var req: Request?
    private var sink: ((Data) -> Void)?
    private var handler: (() -> Void)?
    private var upload: (handle: FileHandle, tmp: URL)?
    private var writeFailed = false
    private var streamHandle: FileHandle?
    private var closed = false

    init(connection: NWConnection, root: URL, password: String, queue: DispatchQueue,
         onChange: @escaping () -> Void, onClose: @escaping (ObjectIdentifier) -> Void) {
        self.conn = connection
        self.root = root
        self.password = password
        self.queue = queue
        self.onChange = onChange
        self.onClose = onClose
    }

    func start() {
        conn.stateUpdateHandler = { [weak self] st in
            if case .failed = st { self?.close() }
        }
        conn.start(queue: queue)
        receive()
    }

    func shutdown() { close() }

    private func close() {
        guard !closed else { return }
        closed = true
        if let u = upload {
            try? u.handle.close()
            try? fm.removeItem(at: u.tmp)
            upload = nil
        }
        try? streamHandle?.close()
        streamHandle = nil
        conn.cancel()
        onClose(ObjectIdentifier(self))
    }

    // MARK: Receiving

    private func receive() {
        guard !closed else { return }
        conn.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self, !self.closed else { return }
            if let data, !data.isEmpty {
                self.buf.append(data)
                self.process()
            }
            if error != nil { self.close(); return }
            if isComplete {
                if self.state != .responding { self.close() }   // peer left mid-request; a pending response may still finish
                return
            }
            self.receive()
        }
    }

    private func consume(into sinkFn: ((Data) -> Void)?) -> Bool {
        let n = min(remaining, buf.count)
        if n > 0 {
            sinkFn?(Data(buf.prefix(n)))
            buf.removeFirst(n)
            remaining -= n
        }
        return remaining == 0
    }

    private func process() {
        while !closed {
            switch state {
            case .responding:
                return
            case .headers:
                guard let r = buf.range(of: Self.crlf2) else {
                    if buf.count > 64 * 1024 { respond(431, close: true) }
                    return
                }
                let head = buf.subdata(in: buf.startIndex..<r.lowerBound)
                buf.removeSubrange(buf.startIndex..<r.upperBound)
                guard let request = Self.parse(head) else { respond(400, close: true); return }
                begin(request)
            case .fixed:
                if consume(into: sink) { bodyFinished() } else { return }
            case .chunkData:
                if consume(into: sink) { state = .chunkCRLF } else { return }
            case .chunkCRLF:
                guard buf.count >= 2 else { return }
                buf.removeFirst(2)
                state = .chunkSize
            case .chunkSize:
                guard let r = buf.range(of: Self.crlf) else {
                    if buf.count > 1024 { respond(400, close: true) }
                    return
                }
                let line = String(data: buf.subdata(in: buf.startIndex..<r.lowerBound), encoding: .ascii) ?? ""
                buf.removeSubrange(buf.startIndex..<r.upperBound)
                let hex = (line.split(separator: ";").first.map(String.init) ?? "").trimmingCharacters(in: .whitespaces)
                guard let size = Int(hex, radix: 16) else { respond(400, close: true); return }
                if size == 0 { state = .trailer } else { remaining = size; state = .chunkData }
            case .trailer:
                if buf.starts(with: Self.crlf) {
                    buf.removeFirst(2)
                    bodyFinished()
                } else if let r = buf.range(of: Self.crlf2) {
                    buf.removeSubrange(buf.startIndex..<r.upperBound)
                    bodyFinished()
                } else {
                    return
                }
            }
        }
    }

    private static func parse(_ head: Data) -> Request? {
        guard let text = String(data: head, encoding: .utf8) ?? String(data: head, encoding: .isoLatin1) else { return nil }
        var lines = text.components(separatedBy: "\r\n")
        guard !lines.isEmpty else { return nil }
        let first = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: true)
        guard first.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for l in lines {
            guard let i = l.firstIndex(of: ":") else { continue }
            let key = l[..<i].lowercased().trimmingCharacters(in: .whitespaces)
            headers[key] = String(l[l.index(after: i)...]).trimmingCharacters(in: .whitespaces)
        }
        return Request(method: first[0].uppercased(), path: decodeTarget(String(first[1])),
                       version: first.count > 2 ? String(first[2]) : "HTTP/1.1", headers: headers)
    }

    // MARK: Request lifecycle

    private func begin(_ r: Request) {
        req = r
        if !authorized(r) {
            respond(401, headers: ["WWW-Authenticate": "Basic realm=\"Tuneo\""], close: true)
            return
        }
        if r.method == "PUT" { beginPut(r); return }
        sink = nil                                   // other methods: body (if any) is ignored
        handler = { [weak self] in self?.dispatch(r) }
        startBody(r)
    }

    private func startBody(_ r: Request) {
        if (r.headers["transfer-encoding"] ?? "").lowercased().contains("chunked") {
            state = .chunkSize
        } else if let n = Int(r.headers["content-length"] ?? ""), n > 0 {
            remaining = n
            state = .fixed
        } else {
            bodyFinished()
        }
    }

    private func bodyFinished() {
        state = .responding
        let h = handler
        handler = nil
        sink = nil
        h?()
    }

    private func authorized(_ r: Request) -> Bool {
        guard !password.isEmpty else { return true }
        guard let h = r.headers["authorization"], h.lowercased().hasPrefix("basic "),
              let data = Data(base64Encoded: String(h.dropFirst(6)).trimmingCharacters(in: .whitespaces)),
              let s = String(data: data, encoding: .utf8),
              let i = s.firstIndex(of: ":") else { return false }
        return String(s[s.index(after: i)...]) == password
    }

    private func dispatch(_ r: Request) {
        switch r.method {
        case "OPTIONS": respond(200, headers: ["DAV": "1, 2",
                                               "Allow": "OPTIONS, GET, HEAD, PUT, DELETE, MKCOL, MOVE, COPY, PROPFIND, PROPPATCH, LOCK, UNLOCK",
                                               "MS-Author-Via": "DAV"])
        case "PROPFIND": propfind(r)
        case "PROPPATCH": proppatch(r)
        case "GET": get(r, head: false)
        case "HEAD": get(r, head: true)
        case "LOCK": lock()
        case "UNLOCK": respond(204)
        case "DELETE": delete(r)
        case "MKCOL": mkcol(r)
        case "MOVE", "COPY": moveCopy(r)
        default: respond(405)
        }
    }

    // MARK: Responses

    private static func reason(_ code: Int) -> String {
        switch code {
        case 100: return "Continue"
        case 200: return "OK"
        case 201: return "Created"
        case 204: return "No Content"
        case 206: return "Partial Content"
        case 207: return "Multi-Status"
        case 301: return "Moved Permanently"
        case 400: return "Bad Request"
        case 401: return "Unauthorized"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 409: return "Conflict"
        case 412: return "Precondition Failed"
        case 416: return "Range Not Satisfiable"
        case 431: return "Request Header Fields Too Large"
        case 507: return "Insufficient Storage"
        default: return "Internal Server Error"
        }
    }

    private func shouldClose(_ force: Bool) -> Bool {
        force || req?.headers["connection"]?.lowercased() == "close" || req?.version == "HTTP/1.0"
    }

    private func headData(_ status: Int, _ headers: [String: String], closing: Bool) -> Data {
        var h = headers
        h["Connection"] = closing ? "close" : "keep-alive"
        h["Server"] = "Tuneo"
        var out = "HTTP/1.1 \(status) \(Self.reason(status))\r\n"
        for (k, v) in h { out += "\(k): \(v)\r\n" }
        out += "\r\n"
        return Data(out.utf8)
    }

    private func respond(_ status: Int, headers: [String: String] = [:], body: Data = Data(), head: Bool = false, close force: Bool = false) {
        state = .responding
        var h = headers
        if h["Content-Length"] == nil { h["Content-Length"] = String(body.count) }
        let closing = shouldClose(force)
        var data = headData(status, h, closing: closing)
        if !head { data.append(body) }
        send(data) { [weak self] in self?.endResponse(closing: closing) }
    }

    private func send(_ data: Data, then: @escaping () -> Void) {
        conn.send(content: data, completion: .contentProcessed { [weak self] err in
            if err != nil { self?.close(); return }
            then()
        })
    }

    private func endResponse(closing: Bool) {
        if closing { close(); return }
        req = nil
        state = .headers
        process()                                   // a pipelined request may already be waiting
    }

    private func xmlResponse(_ status: Int, _ xml: String) {
        respond(status, headers: ["Content-Type": "application/xml; charset=utf-8"], body: Data(xml.utf8))
    }

    // MARK: Paths

    private func fileURL(_ path: String) -> URL? {
        var url = root
        for c in pathParts(path) {
            if c == "." || c == ".." || c.contains("\0") { return nil }
            url.appendPathComponent(c)
        }
        return url
    }

    private func isDirectory(_ url: URL) -> Bool {
        var d: ObjCBool = false
        return fm.fileExists(atPath: url.path, isDirectory: &d) && d.boolValue
    }

    // MARK: Methods

    private func propfind(_ r: Request) {
        guard let url = fileURL(r.path), fm.fileExists(atPath: url.path) else { respond(404); return }
        let depth = r.headers["depth"] ?? "1"
        var items: [([String], URL)] = [(pathParts(r.path), url)]
        if isDirectory(url), depth != "0" {
            let kids = (try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
            for k in kids { items.append((pathParts(r.path) + [k.lastPathComponent], k)) }
        }
        var xml = "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n<D:multistatus xmlns:D=\"DAV:\">\n"
        for (parts, u) in items { xml += entry(parts: parts, url: u) }
        xml += "</D:multistatus>"
        xmlResponse(207, xml)
    }

    private func entry(parts: [String], url: URL) -> String {
        let attrs = try? fm.attributesOfItem(atPath: url.path)
        let dir = (attrs?[.type] as? FileAttributeType) == .typeDirectory
        let enc = parts.map { $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? $0 }.joined(separator: "/")
        let href = "/" + enc + (dir && !enc.isEmpty ? "/" : "")
        var props = ""
        if !parts.isEmpty { props += "<D:displayname>\(xmlEscape(url.lastPathComponent))</D:displayname>" }
        if dir {
            props += "<D:resourcetype><D:collection/></D:resourcetype>"
        } else {
            props += "<D:resourcetype/>"
            let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
            props += "<D:getcontentlength>\(size)</D:getcontentlength>"
            props += "<D:getcontenttype>\(contentType(for: url.pathExtension))</D:getcontenttype>"
        }
        if let m = attrs?[.modificationDate] as? Date {
            props += "<D:getlastmodified>\(httpDateFormatter.string(from: m))</D:getlastmodified>"
        }
        props += "<D:supportedlock><D:lockentry><D:lockscope><D:exclusive/></D:lockscope><D:locktype><D:write/></D:locktype></D:lockentry></D:supportedlock>"
        return "<D:response><D:href>\(href)</D:href><D:propstat><D:prop>\(props)</D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>\n"
    }

    private func proppatch(_ r: Request) {
        let href = "/" + pathParts(r.path).map { $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? $0 }.joined(separator: "/")
        xmlResponse(207, "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n<D:multistatus xmlns:D=\"DAV:\"><D:response><D:href>\(href)</D:href><D:propstat><D:prop/><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response></D:multistatus>")
    }

    private func lock() {
        let token = "opaquelocktoken:" + UUID().uuidString.lowercased()
        let xml = "<?xml version=\"1.0\" encoding=\"utf-8\"?><D:prop xmlns:D=\"DAV:\"><D:lockdiscovery><D:activelock><D:locktype><D:write/></D:locktype><D:lockscope><D:exclusive/></D:lockscope><D:depth>0</D:depth><D:timeout>Second-3600</D:timeout><D:locktoken><D:href>\(token)</D:href></D:locktoken></D:activelock></D:lockdiscovery></D:prop>"
        respond(200, headers: ["Content-Type": "application/xml; charset=utf-8", "Lock-Token": "<\(token)>"], body: Data(xml.utf8))
    }

    private func get(_ r: Request, head: Bool) {
        guard let url = fileURL(r.path) else { respond(400); return }
        var d: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &d) else { respond(404); return }
        if d.boolValue { listing(url, r, head: head); return }

        let attrs = try? fm.attributesOfItem(atPath: url.path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        var headers = ["Content-Type": contentType(for: url.pathExtension), "Accept-Ranges": "bytes"]
        if let m = attrs?[.modificationDate] as? Date { headers["Last-Modified"] = httpDateFormatter.string(from: m) }
        if size == 0 { respond(200, headers: headers, head: head); return }

        var start: Int64 = 0
        var end: Int64 = size - 1
        var partial = false
        if let rg = r.headers["range"], rg.lowercased().hasPrefix("bytes="), !rg.contains(",") {
            let spec = rg.dropFirst(6).split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
            if spec.count == 2 {
                if spec[0].isEmpty, let n = Int64(spec[1]) {
                    start = max(0, size - n); partial = true
                } else if let s = Int64(spec[0]) {
                    start = s
                    if let e = Int64(spec[1]) { end = min(e, size - 1) }
                    partial = true
                }
            }
            if partial && (start > end || start >= size) {
                respond(416, headers: ["Content-Range": "bytes */\(size)"]); return
            }
        }
        let length = end - start + 1
        headers["Content-Length"] = String(length)
        if partial { headers["Content-Range"] = "bytes \(start)-\(end)/\(size)" }
        let status = partial ? 206 : 200
        if head { respond(status, headers: headers, head: true); return }

        guard let h = try? FileHandle(forReadingFrom: url) else { respond(404); return }
        do { try h.seek(toOffset: UInt64(start)) } catch { try? h.close(); respond(500); return }
        state = .responding
        let closing = shouldClose(false)
        streamHandle = h
        send(headData(status, headers, closing: closing)) { [weak self] in
            self?.stream(h, remaining: length, closing: closing)
        }
    }

    private func stream(_ h: FileHandle, remaining: Int64, closing: Bool) {
        if closed { return }
        if remaining <= 0 {
            try? h.close()
            streamHandle = nil
            endResponse(closing: closing)
            return
        }
        let n = Int(min(remaining, 256 * 1024))
        guard let data = try? h.read(upToCount: n), !data.isEmpty else { close(); return }
        send(data) { [weak self] in
            self?.stream(h, remaining: remaining - Int64(data.count), closing: closing)
        }
    }

    private func listing(_ url: URL, _ r: Request, head: Bool) {
        if !r.path.hasSuffix("/") && !pathParts(r.path).isEmpty {
            let enc = pathParts(r.path).map { $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? $0 }.joined(separator: "/")
            respond(301, headers: ["Location": "/" + enc + "/"]); return
        }
        let kids = ((try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? [])
            .sorted { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }
        var rows = ""
        if !pathParts(r.path).isEmpty { rows += "<li><a href=\"../\">..</a></li>" }
        for k in kids {
            let isDir = (try? k.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            let name = k.lastPathComponent
            let href = (name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name) + (isDir ? "/" : "")
            rows += "<li><a href=\"\(href)\">\(xmlEscape(name))\(isDir ? "/" : "")</a></li>"
        }
        let script = "<script>async function up(){var p=location.pathname;if(!p.endsWith('/'))p+='/';var fs=document.getElementById('f').files,s=document.getElementById('s');for(var i=0;i<fs.length;i++){s.textContent='Uploading '+(i+1)+'/'+fs.length+': '+fs[i].name;var r=await fetch(p+encodeURIComponent(fs[i].name),{method:'PUT',body:fs[i]});if(!r.ok){s.textContent='Failed: '+fs[i].name+' ('+r.status+')';return}}s.textContent='Done';location.reload()}</script>"
        let html = "<!DOCTYPE html><html><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\"><title>Tuneo</title></head><body style=\"font-family:-apple-system,Helvetica,sans-serif;padding:16px;max-width:720px;margin:auto\"><h2>Tuneo \(xmlEscape(r.path))</h2><p><input type=\"file\" id=\"f\" multiple> <button onclick=\"up()\">Upload</button> <span id=\"s\"></span></p><ul style=\"line-height:1.8\">\(rows)</ul>\(script)</body></html>"
        let body = Data(html.utf8)
        respond(200, headers: ["Content-Type": "text/html; charset=utf-8", "Content-Length": String(body.count)], body: body, head: head)
    }

    private func delete(_ r: Request) {
        guard let url = fileURL(r.path), !pathParts(r.path).isEmpty else { respond(403); return }
        guard fm.fileExists(atPath: url.path) else { respond(404); return }
        do { try fm.removeItem(at: url); onChange(); respond(204) } catch { respond(403) }
    }

    private func mkcol(_ r: Request) {
        guard let url = fileURL(r.path), !pathParts(r.path).isEmpty else { respond(405); return }
        if fm.fileExists(atPath: url.path) { respond(405); return }
        guard isDirectory(url.deletingLastPathComponent()) else { respond(409); return }
        do { try fm.createDirectory(at: url, withIntermediateDirectories: false); onChange(); respond(201) } catch { respond(403) }
    }

    private func moveCopy(_ r: Request) {
        guard let src = fileURL(r.path), !pathParts(r.path).isEmpty, fm.fileExists(atPath: src.path) else { respond(404); return }
        guard let dh = r.headers["destination"] else { respond(400); return }
        let dpath = decodeTarget(dh)
        guard let dst = fileURL(dpath), !pathParts(dpath).isEmpty else { respond(400); return }
        if src.standardizedFileURL == dst.standardizedFileURL { respond(403); return }
        guard isDirectory(dst.deletingLastPathComponent()) else { respond(409); return }
        let existed = fm.fileExists(atPath: dst.path)
        if existed {
            if (r.headers["overwrite"] ?? "T").uppercased() == "F" { respond(412); return }
            try? fm.removeItem(at: dst)
        }
        do {
            if r.method == "MOVE" { try fm.moveItem(at: src, to: dst) } else { try fm.copyItem(at: src, to: dst) }
            onChange()
            respond(existed ? 204 : 201)
        } catch {
            respond(403)
        }
    }

    // MARK: PUT (streamed to a temp file, then moved into place)

    private func beginPut(_ r: Request) {
        guard let url = fileURL(r.path), !pathParts(r.path).isEmpty else { respond(405, close: true); return }
        var d: ObjCBool = false
        let existed = fm.fileExists(atPath: url.path, isDirectory: &d)
        if existed && d.boolValue { respond(405, close: true); return }
        guard isDirectory(url.deletingLastPathComponent()) else { respond(409, close: true); return }
        let tmp = fm.temporaryDirectory.appendingPathComponent("dav-\(UUID().uuidString)")
        guard fm.createFile(atPath: tmp.path, contents: nil), let h = try? FileHandle(forWritingTo: tmp) else {
            respond(500, close: true); return
        }
        upload = (h, tmp)
        writeFailed = false
        sink = { [weak self] data in
            guard let self, let u = self.upload else { return }
            do { try u.handle.write(contentsOf: data) } catch { self.writeFailed = true }
        }
        handler = { [weak self] in self?.finishPut(url: url, existed: existed) }
        if (r.headers["expect"] ?? "").lowercased().contains("100-continue") {
            conn.send(content: Data("HTTP/1.1 100 Continue\r\n\r\n".utf8), completion: .idempotent)
        }
        startBody(r)
    }

    private func finishPut(url: URL, existed: Bool) {
        guard let u = upload else { respond(500, close: true); return }
        upload = nil
        try? u.handle.close()
        if writeFailed {
            try? fm.removeItem(at: u.tmp)
            respond(507, close: true)
            return
        }
        do {
            if existed { try? fm.removeItem(at: url) }
            try fm.moveItem(at: u.tmp, to: url)
            onChange()
            respond(existed ? 204 : 201)
        } catch {
            try? fm.removeItem(at: u.tmp)
            respond(500)
        }
    }
}

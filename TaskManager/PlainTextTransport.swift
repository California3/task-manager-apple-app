import Foundation
#if canImport(Network)
import Network

/// HTTP/1.1 over a raw TCP connection, used **only** for plaintext `http://`
/// requests. It exists so the app can accept a user-typed `http://` address
/// (IP or hostname, arbitrary runtime origin, possibly under a path prefix)
/// without any App Transport Security relaxation: HTTPS keeps the system ATS
/// policy and its certificate validation untouched.
///
/// Requests are built by `TaskManagerAPI.makeRequest` (URLComponents —
/// preserving the typed path prefix, percent-encoding, and the same-origin
/// credential rule) and only *executed* here, so the wire target is always
/// the exact URL that path would have produced.
///
/// Behavior guarantees:
/// - One request per connection (`Connection: close`), no redirects — a
///   3xx surfaces to the caller as a status code.
/// - Every connect/send/receive is bounded by a timeout; a stalled server
///   exits with `timedOut` instead of hanging, and task cancellation cancels
///   the underlying connection.
/// - EOF before a complete response head or body surfaces as
///   `incompleteBody` — never a silent partial result.
/// - Streaming bodies are de-framed per HTTP (Content-Length, chunked, or
///   read-until-EOF) **before** any line splitting, and lines are decoded as
///   complete UTF-8 byte lines — a multibyte character split across TCP
///   segments is never converted fragment by fragment.
enum PlainTextTransport {
    enum Failure: LocalizedError {
        case refused
        case malformed
        case timedOut
        case incompleteBody
        case bodyTooLarge

        var errorDescription: String? {
            switch self {
            case .refused:
                return "The server refused the connection."
            case .malformed:
                return "The server sent an invalid response."
            case .timedOut:
                return "The server stopped responding."
            case .incompleteBody:
                return "The server closed the connection before the response was complete."
            case .bodyTooLarge:
                return "The download exceeds the permitted size."
            }
        }
    }

    struct Response {
        let status: Int
        let headers: [String: String]
        let body: Data

        func header(_ name: String) -> String? {
            headers[name.lowercased()]
        }
    }

    /// One streaming exchange: the response head plus a line sequence that
    /// de-frames the body incrementally and yields complete UTF-8 lines.
    struct PlainTextEventStream: AsyncSequence {
        typealias Element = String
        let reader: Reader
        let idle: TimeInterval
        let maxLineBytes: Int?

        struct AsyncIterator: AsyncIteratorProtocol {
            let reader: Reader
            let idle: TimeInterval
            let maxLineBytes: Int?

            mutating func next() async throws -> String? {
                try await reader.nextLine(idle: idle, maxLineBytes: maxLineBytes)
            }
        }

        func makeAsyncIterator() -> AsyncIterator {
            AsyncIterator(reader: reader, idle: idle, maxLineBytes: maxLineBytes)
        }
    }

    // MARK: - Entry points

    /// Execute one request and read the full response body.
    static func perform(_ request: URLRequest, timeout: TimeInterval = 15, proxy: ServerProxyTunnel? = nil, maxBodyBytes: Int? = nil) async throws -> Response {
        let connection = try await open(request, proxy: proxy)
        defer { connection.cancel() }
        try await send(try requestHead(request), over: connection, timeout: timeout)
        if let body = request.httpBody, !body.isEmpty {
            try await send(body, over: connection, timeout: timeout)
        }
        let reader = try await Reader.open(connection: connection, timeout: timeout)
        let deadline = Date().addingTimeInterval(timeout)
        let body = request.httpMethod == "HEAD" || reader.status == 204 || reader.status == 304 ? Data() : try await reader.body(deadline: deadline, idleCap: timeout, maxBytes: maxBodyBytes)
        return Response(status: reader.status, headers: reader.headers, body: body)
    }

    /// Stream a successful response to disk without retaining the file in memory.
    static func download(_ request: URLRequest, allowedStatuses: Set<Int>, to destination: URL, proxy: ServerProxyTunnel? = nil,
                         maxBytes: Int? = nil) async throws -> Int {
        let connection = try await open(request, proxy: proxy)
        defer { connection.cancel() }
        try await send(try requestHead(request), over: connection, timeout: 15)
        if let body = request.httpBody, !body.isEmpty { try await send(body, over: connection, timeout: 15) }
        let reader = try await Reader.open(connection: connection, timeout: 15)
        // A ranged preview legitimately returns 206. The caller also owns
        // the response policy: a full-file export still requires 200.
        guard allowedStatuses.contains(reader.status) else { return reader.status }
        if let maxBytes, let length = reader.headers["content-length"].flatMap(Int.init), length > maxBytes {
            throw Failure.bodyTooLarge
        }
        guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let handle = try FileHandle(forWritingTo: destination)
        defer { try? handle.close() }
        var total = 0
        while let chunk = try await reader.nextBodyChunk(idle: 30) {
            try Task.checkCancellation()
            if let maxBytes, chunk.count > maxBytes - total { throw Failure.bodyTooLarge }
            total += chunk.count
            try handle.write(contentsOf: chunk)
        }
        try handle.synchronize()
        return reader.status
    }

    /// Execute one request and return its streaming response. `idle` bounds
    /// how long a silent connection is tolerated between bytes; the line
    /// sequence ends (or throws `incompleteBody`) when the feed is cut.
    static func eventStream(
        _ request: URLRequest, idle: TimeInterval = 60, maxLineBytes: Int? = nil, proxy: ServerProxyTunnel? = nil
    ) async throws -> (status: Int, headers: [String: String], stream: PlainTextEventStream) {
        let connection = try await open(request, proxy: proxy)
        do {
            try await send(try requestHead(request), over: connection, timeout: 15)
            let reader = try await Reader.open(connection: connection, timeout: 15)
            return (reader.status, reader.headers, PlainTextEventStream(reader: reader, idle: idle, maxLineBytes: maxLineBytes))
        } catch {
            connection.cancel()
            throw error
        }
    }

    // MARK: - Request serialization

    /// Serialize the request head, preserving the URL's encoded path (and
    /// therefore the typed path prefix) and query exactly as `makeRequest`
    /// built them.
    static func requestHead(_ request: URLRequest) throws -> Data {
        guard let url = request.url, let host = url.host, !host.isEmpty else { throw Failure.malformed }
        let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        var target = parts?.percentEncodedPath ?? "/"
        if target.isEmpty { target = "/" }
        if let query = parts?.percentEncodedQuery, !query.isEmpty { target += "?" + query }
        let defaultPort = url.scheme?.lowercased() == "https" ? 443 : 80
        let port = url.port ?? defaultPort
        var head = "\(request.httpMethod ?? "GET") \(target) HTTP/1.1\r\n"
        head += "Host: \(port == defaultPort ? host : "\(host):\(port)")\r\n"
        head += "Connection: close\r\n"
        let fields = request.allHTTPHeaderFields ?? [:]
        for name in fields.keys.sorted() where name.caseInsensitiveCompare("Host") != .orderedSame {
            if let value = fields[name], !value.isEmpty {
                head += "\(name): \(value)\r\n"
            }
        }
        if let body = request.httpBody, !body.isEmpty {
            head += "Content-Length: \(body.count)\r\n"
        }
        head += "\r\n"
        return Data(head.utf8)
    }

    // MARK: - Connection primitives (each bounded by a timeout)

    private static func open(_ request: URLRequest, proxy: ServerProxyTunnel?) async throws -> NWConnection {
        guard let url = request.url, let rawHost = url.host, !rawHost.isEmpty,
              let targetPort = UInt16(exactly: url.port ?? (url.scheme == "https" ? 443 : 80)), targetPort > 0
        else { throw Failure.malformed }
        let host = rawHost.hasPrefix("[") && rawHost.hasSuffix("]") ? String(rawHost.dropFirst().dropLast()) : rawHost
        let parameters = NWParameters.tcp
        if let proxy {
            // Always connect to the proxy itself. Network.framework's
            // app-scoped proxy configuration can bypass local IP destinations.
            #if canImport(Security)
            if url.scheme == "https" {
                let tls = ProxyTLSFramer.parameters(proxy: proxy, host: host, port: targetPort)
                let connection = NWConnection(to: proxy.endpoint, using: tls)
                do { try await ready(connection, timeout: 15); return connection }
                catch { connection.cancel(); throw error }
            }
            #endif
            guard url.scheme == "http" else { throw Failure.malformed }
            let connection = NWConnection(to: proxy.endpoint, using: parameters)
            do {
                try await ready(connection, timeout: 15)
                try await negotiate(proxy, destination: host, port: targetPort, over: connection)
                return connection
            } catch {
                connection.cancel()
                throw error
            }
        }
        guard url.scheme == "http" else { throw Failure.malformed }
        let connection = NWConnection(host: NWEndpoint.Host(host),
                                      port: NWEndpoint.Port(rawValue: targetPort)!, using: parameters)
        try await ready(connection, timeout: 15)
        return connection
    }

    private static func negotiate(_ proxy: ServerProxyTunnel, destination: String, port: UInt16,
                                  over connection: NWConnection) async throws {
        guard !destination.isEmpty, !destination.contains(where: { $0.isWhitespace || "/@?#".contains($0) })
        else { throw Failure.malformed }
        let deadline = Date().addingTimeInterval(15)
        switch proxy.kind {
        case .httpProxy:
            let authority = (destination.contains(":") ? "[" + destination + "]" : destination) + ":" + String(port)
            var head = "CONNECT " + authority + " HTTP/1.1\r\nHost: " + authority + "\r\n"
            if !proxy.username.isEmpty {
                let encoded = Data((proxy.username + ":" + proxy.password).utf8).base64EncodedString()
                head += "Proxy-Authorization: Basic " + encoded + "\r\n"
            }
            head += "\r\n"
            try await send(Data(head.utf8), over: connection, timeout: try remaining(until: deadline))
            // Bound the response and do not consume bytes after the tunnel header.
            var response = Data()
            while response.count < 16_384 {
                let next = try await receive(connection, timeout: try remaining(until: deadline), maximum: 1)
                guard next.count == 1 else { throw Failure.incompleteBody }
                response.append(next)
                if response.suffix(4) == Data([13, 10, 13, 10]) { break }
            }
            guard response.suffix(4) == Data([13, 10, 13, 10]),
                  let line = String(data: response, encoding: .isoLatin1)?.components(separatedBy: "\r\n").first,
                  let status = line.split(separator: " ").dropFirst().first.flatMap({ Int($0) }),
                  line.hasPrefix("HTTP/1."), (200..<300).contains(status)
            else { throw Failure.refused }
        case .socks5:
            let method: UInt8 = proxy.username.isEmpty ? 0 : 2
            try await send(Data([5, 1, method]), over: connection, timeout: try remaining(until: deadline))
            let selected = try await readExact(2, over: connection, deadline: deadline)
            guard selected == Data([5, method]) else { throw Failure.refused }
            if method == 2 {
                let user = Data(proxy.username.utf8), password = Data(proxy.password.utf8)
                guard !user.isEmpty, user.count <= 255, password.count <= 255 else { throw Failure.malformed }
                try await send(Data([1, UInt8(user.count)]) + user + Data([UInt8(password.count)]) + password,
                               over: connection, timeout: try remaining(until: deadline))
                guard try await readExact(2, over: connection, deadline: deadline) == Data([1, 0]) else { throw Failure.refused }
            }
            var connect = Data([5, 1, 0])
            if let ipv4 = IPv4Address(destination) { connect.append(1); connect.append(ipv4.rawValue) }
            else if let ipv6 = IPv6Address(destination) { connect.append(4); connect.append(ipv6.rawValue) }
            else {
                let name = Data(destination.utf8)
                guard !name.isEmpty, name.count <= 255 else { throw Failure.malformed }
                connect.append(3); connect.append(UInt8(name.count)); connect.append(name)
            }
            connect.append(UInt8(port >> 8)); connect.append(UInt8(port & 255))
            try await send(connect, over: connection, timeout: try remaining(until: deadline))
            let header = try await readExact(4, over: connection, deadline: deadline)
            guard header[0] == 5, header[1] == 0, header[2] == 0 else { throw Failure.refused }
            let addressLength: Int
            switch header[3] {
            case 1: addressLength = 4
            case 4: addressLength = 16
            case 3: addressLength = Int(try await readExact(1, over: connection, deadline: deadline)[0])
            default: throw Failure.malformed
            }
            _ = try await readExact(addressLength + 2, over: connection, deadline: deadline)
        default: throw Failure.malformed
        }
    }

    private static func readExact(_ length: Int, over connection: NWConnection, deadline: Date) async throws -> Data {
        var bytes = Data()
        while bytes.count < length {
            let chunk = try await receive(connection, timeout: try remaining(until: deadline), maximum: length - bytes.count)
            guard !chunk.isEmpty else { throw Failure.incompleteBody }
            bytes.append(chunk)
        }
        return bytes
    }

    private static func remaining(until deadline: Date) throws -> TimeInterval {
        let seconds = deadline.timeIntervalSinceNow
        guard seconds > 0 else { throw Failure.timedOut }
        return seconds
    }

    private static func ready(_ connection: NWConnection, timeout: TimeInterval) async throws {
        let conn = connection
        try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask {
                    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                        let once = ResumeOnce()
                        conn.stateUpdateHandler = { state in
                            switch state {
                            case .ready: once.finish(continuation, nil)
                            case .failed(let error): once.finish(continuation, error)
                            case .cancelled: once.finish(continuation, Failure.refused)
                            default: break
                            }
                        }
                        conn.start(queue: .global(qos: .userInitiated))
                    }
                }
                group.addTask {
                    try await Task.sleep(nanoseconds: sleepNanoseconds(timeout))
                    conn.cancel()
                    throw Failure.timedOut
                }
                _ = try await group.next()
                group.cancelAll()
            }
        } onCancel: {
            connection.cancel()
        }
    }

    private static func send(
        _ data: Data, over connection: NWConnection, timeout: TimeInterval
    ) async throws {
        let conn = connection
        try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask {
                    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                        conn.send(content: data, completion: .contentProcessed { error in
                            if let error { continuation.resume(throwing: error) }
                            else { continuation.resume() }
                        })
                    }
                }
                group.addTask {
                    try await Task.sleep(nanoseconds: sleepNanoseconds(timeout))
                    conn.cancel()
                    throw Failure.timedOut
                }
                _ = try await group.next()
                group.cancelAll()
            }
        } onCancel: {
            connection.cancel()
        }
    }

    private static func receive(
        _ connection: NWConnection, timeout: TimeInterval, maximum: Int = 65_536
    ) async throws -> Data {
        let conn = connection
        return try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of: Data.self) { group in
                group.addTask {
                    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
                        conn.receive(minimumIncompleteLength: 1, maximumLength: maximum) { content, _, _, error in
                            if case .posix(.ENODATA)? = error {
                                continuation.resume(returning: content ?? Data())
                            } else if let error {
                                continuation.resume(throwing: error)
                            } else {
                                continuation.resume(returning: content ?? Data())
                            }
                        }
                    }
                }
                group.addTask {
                    try await Task.sleep(nanoseconds: sleepNanoseconds(timeout))
                    conn.cancel()
                    throw Failure.timedOut
                }
                guard let first = try await group.next() else { throw Failure.timedOut }
                group.cancelAll()
                return first
            }
        } onCancel: {
            connection.cancel()
        }
    }

    private static func sleepNanoseconds(_ seconds: TimeInterval) -> UInt64 {
        UInt64(max(0, seconds) * 1_000_000_000)
    }

    /// Guards a continuation against double-resume from the connection's
    /// state callbacks.
    private final class ResumeOnce: @unchecked Sendable {
        private let lock = NSLock()
        private var finished = false

        func finish(_ continuation: CheckedContinuation<Void, Error>, _ error: Error?) {
            lock.lock()
            let first = !finished
            finished = true
            lock.unlock()
            guard first else { return }
            if let error { continuation.resume(throwing: error) }
            else { continuation.resume() }
        }
    }

    // MARK: - Incremental HTTP response framing

    /// Parses the response head once, then de-frames the body incrementally
    /// (Content-Length, chunked, or read-until-EOF) into a byte buffer whose
    /// complete `\n`-terminated lines are handed out as UTF-8 strings.
    final class Reader {
        enum BodyMode {
            case length(Int)
            case chunked
            case untilEOF
        }

        private enum ChunkState {
            case size
            case data
            case afterData
            case trailer
        }

        private let connection: NWConnection
        private var raw = Data()
        private var framed = Data()
        private(set) var status = 0
        private(set) var headers: [String: String] = [:]
        private var mode: BodyMode = .untilEOF
        private var bodyFinished = false
        private var lengthReceived = 0
        private var chunkRemaining = 0
        private var chunkState: ChunkState = .size

        deinit { connection.cancel() }

        private init(connection: NWConnection, head: Data, leftover: Data) throws {
            self.connection = connection
            self.raw = leftover
            let text = String(decoding: head, as: UTF8.self)
            let lines = text.components(separatedBy: "\r\n")
            guard let statusLine = lines.first, statusLine.hasPrefix("HTTP/1."),
                  let code = statusLine.split(separator: " ").dropFirst().first,
                  let parsed = Int(code) else { throw Failure.malformed }
            status = parsed
            for line in lines.dropFirst() {
                guard let colon = line.firstIndex(of: ":") else { continue }
                let name = String(line[..<colon]).trimmingCharacters(in: .whitespaces).lowercased()
                let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                if !name.isEmpty { headers[name] = value }
            }
            if (headers["transfer-encoding"] ?? "").lowercased().contains("chunked") {
                mode = .chunked
            } else if let length = Int(headers["content-length"] ?? "") {
                mode = .length(length)
                if length == 0 { bodyFinished = true }
            } else {
                mode = .untilEOF
            }
        }

        static func open(connection: NWConnection, timeout: TimeInterval) async throws -> Reader {
            var buffer = Data()
            let deadline = Date().addingTimeInterval(timeout)
            let headLimit = 65_536
            while true {
                if let range = buffer.range(of: Data("\r\n\r\n".utf8)) {
                    guard range.lowerBound <= headLimit else { throw Failure.malformed }
                    let head = Data(buffer[..<range.lowerBound])
                    let leftover = Data(buffer[range.upperBound...])
                    return try Reader(connection: connection, head: head, leftover: leftover)
                }
                guard buffer.count <= headLimit else { throw Failure.malformed }
                let chunk = try await receive(connection, timeout: try remaining(until: deadline))
                if chunk.isEmpty { throw Failure.incompleteBody }
                buffer.append(chunk)
            }
        }

        /// Drain the framed body until it ends. EOF before the promised bytes
        /// is `incompleteBody`; a silent server trips the idle timeout.
        func body(deadline: Date, idleCap: TimeInterval, maxBytes: Int? = nil) async throws -> Data {
            while !bodyFinished {
                _ = try frame()
                if let maxBytes, framed.count > maxBytes { throw Failure.malformed }
                if bodyFinished { break }
                let idle = max(0.1, min(idleCap, deadline.timeIntervalSinceNow))
                if idle <= 0.1, deadline.timeIntervalSinceNow <= 0 { throw Failure.timedOut }
                let chunk = try await PlainTextTransport.receive(connection, timeout: idle)
                if chunk.isEmpty {
                    if case .length = mode { throw Failure.incompleteBody }
                    if case .chunked = mode { throw Failure.incompleteBody }
                    bodyFinished = true
                } else {
                    raw.append(chunk)
                }
            }
            return framed
        }

        func nextBodyChunk(idle: TimeInterval) async throws -> Data? {
            while true {
                _ = try frame()
                if !framed.isEmpty {
                    let ready = framed
                    framed = Data()
                    return ready
                }
                if bodyFinished { return nil }
                let chunk = try await PlainTextTransport.receive(connection, timeout: idle)
                if chunk.isEmpty {
                    if case .untilEOF = mode { bodyFinished = true }
                    else { throw Failure.incompleteBody }
                } else { raw.append(chunk) }
            }
        }

        /// Next complete line of the de-framed body. A trailing fragment
        /// without a final newline is returned as the last line when the
        /// body ends cleanly; `nil` means the body is exhausted.
        func nextLine(idle: TimeInterval, maxLineBytes: Int?) async throws -> String? {
            while true {
                if let line = try takeLine(maxLineBytes: maxLineBytes) { return line }
                _ = try frame()
                if let line = try takeLine(maxLineBytes: maxLineBytes) { return line }
                if let maxLineBytes, raw.count > maxLineBytes { throw Failure.malformed }
                if bodyFinished {
                    if !framed.isEmpty {
                        let rest = framed
                        framed = Data()
                        return String(decoding: rest, as: UTF8.self)
                    }
                    return nil
                }
                let chunk = try await PlainTextTransport.receive(connection, timeout: idle)
                if chunk.isEmpty {
                    if case .length = mode { throw Failure.incompleteBody }
                    if case .chunked = mode { throw Failure.incompleteBody }
                    bodyFinished = true
                } else {
                    raw.append(chunk)
                }
            }
        }

        private func takeLine(maxLineBytes: Int?) throws -> String? {
            let end = framed.firstIndex(of: UInt8(ascii: "\n"))
            if let maxLineBytes, framed.distance(from: framed.startIndex, to: end ?? framed.endIndex) > maxLineBytes {
                throw Failure.malformed
            }
            guard let index = end else { return nil }
            var line = Data(framed[..<index])
            framed.removeSubrange(framed.startIndex...index)
            if line.last == UInt8(ascii: "\r") { line.removeLast() }
            return String(decoding: line, as: UTF8.self)
        }

        /// De-frame as much of `raw` as the current mode allows. Returns
        /// whether any progress was made; never blocks.
        private func frame() throws -> Bool {
            var progressed = false
            switch mode {
            case .length(let expected):
                let take = min(raw.count, expected - lengthReceived)
                if take > 0 {
                    framed.append(Data(raw.prefix(take)))
                    lengthReceived += take
                    raw.removeFirst(take)
                    progressed = true
                }
                if lengthReceived == expected { bodyFinished = true }
            case .untilEOF:
                if !raw.isEmpty {
                    framed.append(raw)
                    raw = Data()
                    progressed = true
                }
            case .chunked:
                chunkLoop: while !raw.isEmpty {
                    switch chunkState {
                    case .size:
                        guard let range = raw.range(of: Data("\r\n".utf8)) else { break chunkLoop }
                        let sizeText = String(decoding: raw[..<range.lowerBound], as: UTF8.self)
                        let size = Int(sizeText.split(separator: ";").first.map(String.init) ?? "", radix: 16) ?? -1
                        if size < 0 { throw Failure.malformed }
                        raw.removeSubrange(raw.startIndex..<range.upperBound)
                        progressed = true
                        if size == 0 {
                            chunkState = .trailer
                        } else {
                            chunkRemaining = size
                            chunkState = .data
                        }
                    case .data:
                        let take = min(raw.count, chunkRemaining)
                        if take > 0 {
                            framed.append(Data(raw.prefix(take)))
                            raw.removeFirst(take)
                            chunkRemaining -= take
                            progressed = true
                        }
                        if chunkRemaining == 0 { chunkState = .afterData }
                    case .afterData:
                        guard raw.count >= 2 else { break chunkLoop }
                        guard raw.starts(with: Data("\r\n".utf8)) else { throw Failure.malformed }
                        raw.removeFirst(2)
                        progressed = true
                        chunkState = .size
                    case .trailer:
                        guard let range = raw.range(of: Data("\r\n".utf8)) else { break chunkLoop }
                        if range.lowerBound == raw.startIndex {
                            // An immediately empty trailer line ends the body.
                            raw.removeSubrange(raw.startIndex..<range.upperBound)
                            bodyFinished = true
                            break chunkLoop
                        }
                        raw.removeSubrange(raw.startIndex..<range.upperBound)
                        progressed = true
                    }
                }
            }
            return progressed
        }
    }
}
#endif

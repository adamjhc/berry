import Foundation

/// A line-oriented unix domain socket server. Each connection starts with one JSON
/// "hello" line; after that every line is a JSON message handed to `onMessage`, whose
/// optional reply is written back as one line.
public final class SocketServer: @unchecked Sendable {
    public typealias Handler = @Sendable (_ hello: JSONValue, _ message: JSONValue, _ reply: @escaping @Sendable (JSONValue) -> Void) -> Void

    private let path: String
    private var listenFD: Int32 = -1
    private let handler: Handler
    private var running = false

    public init(path: String, handler: @escaping Handler) {
        self.path = path
        self.handler = handler
    }

    public func start() throws {
        // Don't steal the socket from another running copy of berry.
        if FileManager.default.fileExists(atPath: path), (try? SocketClient(path: path, hello: ["mode": "probe"])) != nil {
            throw POSIXError(.EADDRINUSE)
        }
        unlink(path)
        listenFD = socket(AF_UNIX, SOCK_STREAM, 0)
        guard listenFD >= 0 else { throw POSIXError(.EIO) }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { throw POSIXError(.ENAMETOOLONG) }
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            for (i, b) in bytes.enumerated() { buf[i] = b }
            buf[bytes.count] = 0
        }
        let len = socklen_t(MemoryLayout<sockaddr_un>.size)
        let rc = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listenFD, $0, len) }
        }
        guard rc == 0 else { close(listenFD); throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        chmod(path, 0o600)
        guard listen(listenFD, 32) == 0 else { close(listenFD); throw POSIXError(.EIO) }
        running = true
        let fd = listenFD
        Thread.detachNewThread { [weak self] in
            while self?.running == true {
                let client = accept(fd, nil, nil)
                if client < 0 { if self?.running == false { break }; continue }
                Thread.detachNewThread { [weak self] in self?.serve(client) }
            }
        }
    }

    public func stop() {
        running = false
        if listenFD >= 0 { close(listenFD); listenFD = -1 }
        unlink(path)
    }

    private func serve(_ fd: Int32) {
        let writeLock = NSLock()
        let reply: @Sendable (JSONValue) -> Void = { value in
            let data = Array((value.jsonString() + "\n").utf8)
            writeLock.lock(); defer { writeLock.unlock() }
            var offset = 0
            while offset < data.count {
                let n = data[offset...].withUnsafeBufferPointer { write(fd, $0.baseAddress, $0.count) }
                if n <= 0 { break }
                offset += n
            }
        }
        var buffer = Data()
        var hello: JSONValue?
        var chunk = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = read(fd, &chunk, chunk.count)
            if n <= 0 { break }
            buffer.append(contentsOf: chunk[0..<n])
            while let nl = buffer.firstIndex(of: 0x0A) {
                let lineData = buffer[buffer.startIndex..<nl]
                buffer.removeSubrange(buffer.startIndex...nl)
                guard let msg = JSONValue.parse(Data(lineData)) else { continue }
                if hello == nil { hello = msg; continue }
                handler(hello!, msg, reply)
            }
        }
        close(fd)
    }
}

/// Client side, used by berryctl.
public final class SocketClient {
    private let fd: Int32
    private var buffer = Data()

    public init(path: String, hello: JSONValue) throws {
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { throw POSIXError(.ENAMETOOLONG) }
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            for (i, b) in bytes.enumerated() { buf[i] = b }
            buf[bytes.count] = 0
        }
        let len = socklen_t(MemoryLayout<sockaddr_un>.size)
        let rc = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, len) }
        }
        guard rc == 0 else { close(fd); throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .ECONNREFUSED) }
        try sendLine(hello.jsonString())
    }

    deinit { close(fd) }

    public var fileDescriptor: Int32 { fd }

    public func sendLine(_ line: String) throws {
        let data = Array((line.hasSuffix("\n") ? line : line + "\n").utf8)
        var offset = 0
        while offset < data.count {
            let n = data[offset...].withUnsafeBufferPointer { write(fd, $0.baseAddress, $0.count) }
            if n <= 0 { throw POSIXError(.EPIPE) }
            offset += n
        }
    }

    /// Blocks until a full line arrives. nil = connection closed.
    public func readLine() -> String? {
        var chunk = [UInt8](repeating: 0, count: 65536)
        while true {
            if let nl = buffer.firstIndex(of: 0x0A) {
                let line = String(decoding: buffer[buffer.startIndex..<nl], as: UTF8.self)
                buffer.removeSubrange(buffer.startIndex...nl)
                return line
            }
            let n = read(fd, &chunk, chunk.count)
            if n <= 0 { return nil }
            buffer.append(contentsOf: chunk[0..<n])
        }
    }

    public func request(_ value: JSONValue) throws -> JSONValue? {
        try sendLine(value.jsonString())
        guard let line = readLine() else { return nil }
        return JSONValue.parse(line)
    }
}

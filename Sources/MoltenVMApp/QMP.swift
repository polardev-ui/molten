import Foundation

/// Minimal client for QEMU's control socket. QEMU serves one client at a time, so each call connects, asks and leaves.
final class QMP: @unchecked Sendable {
    private let path: String
    private let queue: DispatchQueue

    init(socket: String) {
        path = socket
        queue = DispatchQueue(label: "moltenvm.qmp." + (socket as NSString).lastPathComponent)
    }

    /// Returns the reply, or nil if the machine isn't running or didn't answer.
    func send(_ command: String, _ arguments: [String: Any] = [:]) async -> [String: Any]? {
        let payload = (try? JSONSerialization.data(withJSONObject: ["execute": command, "arguments": arguments])) ?? Data()
        let reply: Data? = await withCheckedContinuation { cont in
            queue.async { cont.resume(returning: self.exchange(payload)) }
        }
        return reply.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    func press(_ key: String) async {
        _ = await send("send-key", ["keys": [["type": "qcode", "data": key]]])
    }

    private func exchange(_ payload: Data) -> Data? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var on: Int32 = 1, limit = timeval(tv_sec: 4, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: bytes) }
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard ok == 0 else { return nil }

        var buffer = Data()
        func line() -> Data? {
            while true {
                if let nl = buffer.firstIndex(of: 10) {
                    let l = buffer[buffer.startIndex..<nl]
                    buffer = Data(buffer[(nl + 1)...])
                    return Data(l)
                }
                var chunk = [UInt8](repeating: 0, count: 4096)
                let n = read(fd, &chunk, chunk.count)
                guard n > 0 else { return nil }
                buffer.append(contentsOf: chunk[0..<n])
            }
        }
        func ask(_ data: Data) -> Data? {
            let msg = data + Data([10])
            guard msg.withUnsafeBytes({ write(fd, $0.baseAddress, msg.count) }) == msg.count else { return nil }
            while let l = line() {
                // Skip asynchronous events; a reply has "return" or "error".
                if let o = try? JSONSerialization.jsonObject(with: l) as? [String: Any], o["event"] == nil { return l }
            }
            return nil
        }
        guard line() != nil, ask(Data(#"{"execute":"qmp_capabilities"}"#.utf8)) != nil else { return nil }
        return ask(payload)
    }
}

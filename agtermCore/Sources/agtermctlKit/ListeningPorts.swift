#if os(macOS)
import Darwin
import Foundation

/// A TCP port a process listens on, with the address that reaches it.
struct ListeningPort: Hashable {
    /// `127.0.0.1`, or `::1` for a server that listens only there: another program may have the same port on the other one.
    let host: String
    let port: Int

    func target(scheme: String) -> String {
        "\(scheme)://\(host.contains(":") ? "[\(host)]" : host):\(port)"
    }

    /// The ports `root` and every process under it listen on, lowest first.
    static func all(under root: pid_t) -> [ListeningPort] {
        var found: [Int: Bool] = [:]
        for pid in tree(of: root) {
            for (port, isIPv4) in listeners(of: pid) { found[port] = isIPv4 || found[port] == true }
        }
        return found.sorted { $0.key < $1.key }.map { ListeningPort(host: $0.value ? "127.0.0.1" : "::1", port: $0.key) }
    }

    private static func tree(of root: pid_t) -> [pid_t] {
        var seen: Set<pid_t> = [root], all = [root], index = 0
        while index < all.count {
            for child in children(of: all[index]) where seen.insert(child).inserted { all.append(child) }
            index += 1
        }
        return all
    }

    private static func children(of pid: pid_t) -> [pid_t] {
        var pids = [pid_t](repeating: 0, count: 4_096)
        let count = proc_listchildpids(pid, &pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
        return count > 0 ? Array(pids.prefix(Int(count))) : []
    }

    private static func listeners(of pid: pid_t) -> [(port: Int, isIPv4: Bool)] {
        let needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard needed > 0 else { return [] }
        let stride = MemoryLayout<proc_fdinfo>.stride
        var descriptors = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(needed) / stride + 16)
        let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &descriptors, Int32(descriptors.count * stride))
        guard size > 0 else { return [] }
        return descriptors.prefix(Int(size) / stride).compactMap { descriptor in
            guard descriptor.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) else { return nil }
            var info = socket_fdinfo()
            let length = Int32(MemoryLayout<socket_fdinfo>.size)
            guard proc_pidfdinfo(pid, descriptor.proc_fd, PROC_PIDFDSOCKETINFO, &info, length) == length,
                  info.psi.soi_kind == SOCKINFO_TCP, info.psi.soi_proto.pri_tcp.tcpsi_state == TSI_S_LISTEN else { return nil }
            let socket = info.psi.soi_proto.pri_tcp.tcpsi_ini
            let port = Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: socket.insi_lport)))
            return port == 0 ? nil : (port, socket.insi_vflag & UInt8(INI_IPV4) != 0)
        }
    }
}

/// What a port answers to one HTTP request, which tells a page from a debugger or a live-reload port.
enum PortAnswer: Comparable {
    case silent, http, https, page

    static func of(_ port: ListeningPort, timeout: TimeInterval = 2) -> PortAnswer {
        guard let bytes = ask(port, timeout: timeout), !bytes.isEmpty else { return .silent }
        // a TLS server answers plain text with an alert record, or says so in words
        if bytes.first == 0x15 { return .https }
        let text = String(decoding: bytes, as: UTF8.self).lowercased()
        guard text.hasPrefix("http/") else { return .silent }
        if text.hasPrefix("http/1.1 400") || text.hasPrefix("http/1.0 400"), text.contains("https") { return .https }
        return text.contains("content-type: text/html") ? .page : .http
    }

    private static func ask(_ port: ListeningPort, timeout: TimeInterval) -> [UInt8]? {
        guard let descriptor = connect(port) else { return nil }
        defer { close(descriptor) }
        var limit = timeval(tv_sec: Int(timeout), tv_usec: 0), on: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        let request = Array("GET / HTTP/1.1\r\nHost: localhost:\(port.port)\r\nAccept: text/html\r\nConnection: close\r\n\r\n".utf8)
        guard write(descriptor, request, request.count) == request.count else { return nil }
        var answer: [UInt8] = []
        var chunk = [UInt8](repeating: 0, count: 4_096)
        // the head is enough
        while answer.count < 16_384, !answer.contains(subsequence: Array("\r\n\r\n".utf8)) {
            let count = read(descriptor, &chunk, chunk.count)
            guard count > 0 else { break }
            answer += chunk.prefix(count)
        }
        // the sentence about HTTPS is in the body
        let count = answer.isEmpty ? 0 : recv(descriptor, &chunk, chunk.count, MSG_DONTWAIT)
        return count > 0 ? answer + chunk.prefix(count) : answer
    }

    private static func connect(_ port: ListeningPort) -> Int32? {
        var hints = addrinfo()
        hints.ai_flags = AI_NUMERICHOST | AI_NUMERICSERV
        hints.ai_socktype = SOCK_STREAM
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(port.host, String(port.port), &hints, &list) == 0, let address = list?.pointee else { return nil }
        defer { freeaddrinfo(list) }
        let descriptor = socket(address.ai_family, address.ai_socktype, address.ai_protocol)
        guard descriptor >= 0 else { return nil }
        guard Darwin.connect(descriptor, address.ai_addr, address.ai_addrlen) == 0 else {
            close(descriptor)
            return nil
        }
        return descriptor
    }
}

extension Array where Element: Equatable {
    fileprivate func contains(subsequence: [Element]) -> Bool {
        guard count >= subsequence.count else { return false }
        return (0...(count - subsequence.count)).contains { Array(self[$0..<($0 + subsequence.count)]) == subsequence }
    }
}
#endif

import agtermCore
import NIOHTTP1

extension HTTPRequestHead {
    /// Such a client knows neither chunks nor interim responses, and its connection ends with the answer.
    var isHTTP10: Bool { version.minor == 0 }

    /// The path and the query. A client that thinks it talks to a proxy sends the whole URL.
    var originURI: String {
        guard !uri.hasPrefix("/"), let scheme = uri.range(of: "://") else { return uri }
        let rest = uri[scheme.upperBound...]
        guard let slash = rest.firstIndex(where: { $0 == "/" || $0 == "?" }) else { return "/" }
        return rest[slash] == "/" ? String(rest[slash...]) : "/" + rest[slash...]
    }

    var requestPath: String { String(originURI.prefix { $0 != "?" }) }

    /// The query with its `?`, or nothing.
    var query: String { String(originURI.drop { $0 != "?" }) }

    var offersWebSocket: Bool {
        headers[canonicalForm: "upgrade"].contains { $0.lowercased() == "websocket" }
            && headers[canonicalForm: "connection"].contains { $0.lowercased() == "upgrade" }
    }

    /// The request as the target sees it: the `Host` stays, so a dev server knows its name, and the
    /// `X-Forwarded-*` headers say how the client asked.
    func outgoing(to route: LocalRoute, host: String, scheme: RouterHTTPHandler.Scheme, isWebSocket: Bool, client: String) -> HTTPRequestHead {
        var headers = headers
        headers.removeHopByHop()
        if isWebSocket {
            headers.add(name: "connection", value: "upgrade")
            headers.add(name: "upgrade", value: "websocket")
        }
        let earlier = headers[canonicalForm: "x-forwarded-for"].map(String.init)
        headers.replaceOrAdd(name: "x-forwarded-for", value: (earlier + [client]).joined(separator: ", "))
        headers.replaceOrAdd(name: "x-forwarded-proto", value: scheme.rawValue)
        headers.replaceOrAdd(name: "x-forwarded-host", value: host)

        var uri = originURI
        if route.stripPath, let path = route.path, uri.hasPrefix(path) {
            headers.replaceOrAdd(name: "x-forwarded-prefix", value: path)
            uri = String(uri.dropFirst(path.count))
            if !uri.hasPrefix("/") { uri = "/" + uri }
        }
        return HTTPRequestHead(version: .http1_1, method: method, uri: uri, headers: headers)
    }
}

extension HTTPHeaders {
    /// Removes what belongs to one connection only. `Transfer-Encoding` stays: the encoder of the other side reads it.
    mutating func removeHopByHop() {
        for name in self[canonicalForm: "connection"] where name.lowercased() != "transfer-encoding" { remove(name: String(name)) }
        for name in ["connection", "keep-alive", "proxy-connection", "te", "trailer", "upgrade"] { remove(name: name) }
    }
}

extension String {
    /// `shop.localhost:80` gives `shop.localhost`.
    var withoutPort: String {
        guard let colon = lastIndex(of: ":"), self[index(after: colon)...].allSatisfy({ $0.isASCII && $0.isNumber }) else { return self }
        return String(self[..<colon])
    }
}

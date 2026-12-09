import Foundation

/// How a host, a path and a folder are checked and written in one form.
extension LocalRoute {
    /// Any text as a valid label: `feat/login` becomes `feat-login`.
    public static func slug(_ text: String) -> String {
        var slug = ""
        for character in text.lowercased() {
            if character.isASCII, character.isLetter || character.isNumber {
                slug.append(character)
            } else if !slug.hasSuffix("-") {
                slug.append("-")
            }
        }
        let dash = CharacterSet(charactersIn: "-")
        slug = String(slug.trimmingCharacters(in: dash).prefix(63)).trimmingCharacters(in: dash)
        return slug.isEmpty ? "x" : slug
    }

    static func isValidLabel(_ label: some StringProtocol) -> Bool {
        (1...63).contains(label.utf8.count) && !label.hasPrefix("-") && !label.hasSuffix("-")
            && label.utf8.allSatisfy { (0x61...0x7A).contains($0) || (0x30...0x39).contains($0) || $0 == 0x2D }
    }

    public static func normalizedHost(_ text: String) throws -> String {
        var host = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while host.hasSuffix(".") { host.removeLast() }
        guard !host.isEmpty else { throw LocalRouteError("the route needs a name, for example \"shop\"") }
        if host.hasSuffix(".\(domain)") {
            throw LocalRouteError("the name must not end in .\(domain): write \"\(host.dropLast(domain.count + 1))\"")
        }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        if let bad = labels.first(where: { !isValidLabel($0) }) {
            let suggestion = labels.map { slug(String($0)) }.joined(separator: ".")
            // `shop/blog` may mean a path; `feat/login.shop` is a branch name, its slash being before the last label
            if let slash = host.firstIndex(of: "/"), labels.last?.contains("/") == true,
               host[..<slash].split(separator: ".", omittingEmptySubsequences: false).allSatisfy({ isValidLabel($0) }),
               let path = try? normalizedPath(String(host[slash...])) {
                throw LocalRouteError("\"\(host)\" is not a valid name: a label cannot contain '/'. "
                    + "Try \"\(suggestion)\", or the name \"\(host[..<slash])\" with the path \"\(path)\"")
            }
            throw LocalRouteError("\"\(bad)\" is not a valid label: use a-z, 0-9 and '-', 1 to 63 characters, "
                + "no '-' at the start or end. Try \"\(suggestion)\"")
        }
        guard host.utf8.count <= maxHostLength else { throw LocalRouteError("the name is longer than \(maxHostLength) characters") }
        guard host != listHost else {
            throw LocalRouteError("\"\(host)\" is reserved: \(host).\(domain) lists the routes. Use another name")
        }
        return host
    }

    /// Nil for `/` and the empty string: both mean the route of the whole host.
    public static func normalizedPath(_ text: String) throws -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "/" else { return nil }
        guard trimmed.hasPrefix("/") else { throw LocalRouteError("path \"\(text)\" is not valid: it must start with /") }
        let path = trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed
        guard path.utf8.count <= maxPathLength else {
            throw LocalRouteError("path \"\(text)\" is not valid: it is longer than \(maxPathLength) characters")
        }
        let valid = path.dropFirst().split(separator: "/", omittingEmptySubsequences: false).allSatisfy { segment in
            !segment.isEmpty && segment != "." && segment != ".."
                && segment.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-._~".contains($0)) }
        }
        guard valid else {
            throw LocalRouteError("path \"\(text)\" is not valid: use segments of A-Z, a-z, 0-9, '-', '.', '_' and '~' "
                + "separated by one '/', and no '.' or '..' segment")
        }
        return path
    }

    /// The key a person means by `Shop.localhost/blog/`: `shop/blog`. A path keeps its case.
    public static func key(from text: String) -> String {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let slash = text.firstIndex(of: "/") ?? text.endIndex
        var host = text[..<slash].lowercased()
        if host.hasSuffix(".\(domain)") { host = String(host.dropLast(domain.count + 1)) }
        let path = text[slash...]
        return host + (path.hasSuffix("/") ? path.dropLast() : path)
    }

    /// `file:///Users/me//site/` becomes `file:///Users/me/site`. The disk is not read here.
    static func normalizedFolder(_ target: String) throws -> String {
        let folder = target.hasPrefix(RouteTarget.folderScheme) ? String(target.dropFirst(RouteTarget.folderScheme.count)) : target
        func bad(_ reason: String) -> LocalRouteError { LocalRouteError("folder \"\(folder)\" is not valid: \(reason)") }
        guard folder.hasPrefix("/") else { throw bad("use an absolute path, for example /Users/me/site") }
        guard !folder.unicodeScalars.contains(where: { $0 == "\0" || $0 == "\n" || $0 == "\r" }) else {
            throw bad("it contains a control character")
        }
        let parts = folder.split(separator: "/").filter { $0 != "." }
        guard !parts.contains("..") else { throw bad("use a path without '..' parts") }
        guard !parts.isEmpty else { throw bad("the whole disk cannot be served; name a folder") }
        return RouteTarget.folderScheme + "/" + parts.joined(separator: "/")
    }
}

import Foundation

/// GitHubRepository is a repository on github.com. One can come from another machine, so it holds no address: `url` builds
/// it, and refuses a path or commit that is not one.
public struct GitHubRepository: Codable, Equatable, Sendable {
    /// path is `owner/name`.
    public let path: String

    init(path: String) { self.path = path }

    /// init reads what `git remote -v` printed: `origin` when it is on GitHub, else the first remote that is.
    init?(remotes: String) {
        let found = remotes.split(separator: "\n").compactMap { line -> (name: Substring, path: String)? in
            let parts = line.split(separator: "\t", maxSplits: 1)
            guard parts.count == 2, let end = parts[1].range(of: " (fetch)", options: .backwards), let path = Self.path(String(parts[1][..<end.lowerBound])) else { return nil }
            return (parts[0], path)
        }
        guard let remote = found.first(where: { $0.name == "origin" }) ?? found.first else { return nil }
        path = remote.path
    }

    public func url(commit: String) -> URL? {
        (4...64).contains(commit.count) && commit.allSatisfy { $0.isASCII && $0.isHexDigit } ? url("/commit/" + commit) : nil
    }

    /// url is the repository's page, or the one of `folder` in its main branch.
    public func url(folder: String = "") -> URL? {
        let steps = folder.split(separator: "/").compactMap { $0.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(.init(charactersIn: "-._~"))) }
        return url(steps.isEmpty ? "" : "/tree/HEAD/" + steps.joined(separator: "/"))
    }

    private func url(_ rest: String) -> URL? { Self.isPath(path) ? URL(string: "https://github.com/" + path + rest) : nil }

    private static func isPath(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count == 2 && parts.allSatisfy { part in
            !["", ".", ".."].contains(part) && part.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-._".contains($0)) }
        }
    }

    private static func path(_ remote: String) -> String? {
        var rest = remote[...], isSSH = true
        if let scheme = remote.range(of: "://") {
            isSSH = remote[..<scheme.lowerBound].lowercased().hasSuffix("ssh")
            rest = remote[scheme.upperBound...]
        } else if let colon = rest.firstIndex(of: ":") {
            rest = rest[..<colon] + "/" + rest[rest.index(after: colon)...]
        }
        guard let slash = rest.firstIndex(of: "/") else { return nil }
        let host = rest[..<slash].split(separator: "@").last?.split(separator: ":").first?.lowercased() ?? ""
        // `github.com-work` is how an ssh config names GitHub with another account's key
        guard ["github.com", "www.github.com", "ssh.github.com"].contains(host) || isSSH && host.hasPrefix("github.com-") else { return nil }
        var path = rest[slash...].split(separator: "/").joined(separator: "/")
        if path.hasSuffix(".git") { path.removeLast(4) }
        return isPath(path) ? path : nil
    }
}

#if !os(iOS)
extension GitHubRepository {
    /// of is the repository `folder` is in, nil when it is not on GitHub or git does not answer in `seconds`: a menu waits for it.
    public static func of(_ folder: String, within seconds: Double) -> GitHubRepository? {
        let found = Locked(GitHubRepository?.none), done = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInteractive).async { @Sendable in
            let read = FileTreeReader(root: folder).github()
            found.withLock { $0 = read }
            done.signal()
        }
        return done.wait(timeout: .now() + seconds) == .success ? found.withLock { $0 } : nil
    }

    /// page is where GitHub shows `folder`: the repository, or the folder inside it that the remote's main branch has.
    public static func page(of folder: String) -> URL? {
        let reader = FileTreeReader(root: folder)
        guard let repository = reader.github() else { return nil }
        let prefix = reader.git(["rev-parse", "--show-prefix"]).map { FileTreeReader.text($0.stdout).trimmingCharacters(in: .newlines) } ?? ""
        guard !prefix.isEmpty, reader.git(["cat-file", "-e", "refs/remotes/origin/HEAD:" + prefix.dropLast()])?.status == 0 else { return repository.url() }
        return repository.url(folder: prefix)
    }
}

extension FileTreeReader {
    func github() -> GitHubRepository? {
        guard Self.hasGit, let read = git(["remote", "-v"]), read.status == 0 else { return nil }
        return GitHubRepository(remotes: Self.text(read.stdout))
    }

    /// github tells which commits of the history have a page on GitHub, nil when none does.
    func github(_ branches: [String]) -> FolderHistory.GitHub? {
        guard branches.contains(where: { $0.hasPrefix("refs/remotes/") }), let repository = github(),
              let read = git(["rev-list", "-n", "20000", "--branches", "HEAD", "--not", "--remotes"]) else { return nil }
        return .init(repository: repository, unpushed: Set(Self.text(read.stdout).split(separator: "\n").map(String.init)))
    }
}
#endif

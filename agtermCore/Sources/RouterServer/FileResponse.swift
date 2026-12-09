import Darwin
import Foundation
import NIOHTTP1

/// The answer for one file: its status, headers and the bytes to send.
struct FileResponse: Equatable {
    let status: HTTPResponseStatus
    let headers: HTTPHeaders
    /// The part of the file to send; empty for 304 and 416.
    let range: Range<Int64>

    init(request: HTTPHeaders, size: Int64, modified: timespec, contentType: String) {
        let date = Self.httpDate(modified.tv_sec)
        // seconds alone would keep a page edited twice in one second
        let tag = "\"\(String(size, radix: 16))-\(String(modified.tv_sec, radix: 16))-\(String(modified.tv_nsec, radix: 16))\""
        // the files change while someone works on them: the browser asks every time
        var headers: HTTPHeaders = ["last-modified": date, "etag": tag, "cache-control": "no-cache", "accept-ranges": "bytes"]

        if Self.isUnchanged(request, tag: tag, date: date) {
            self.init(status: .notModified, headers: headers, range: 0..<0)
            return
        }
        headers.add(name: "content-type", value: contentType)
        switch Self.range(request, size: size, tag: tag, date: date) {
        case .whole:
            headers.add(name: "content-length", value: "\(size)")
            self.init(status: .ok, headers: headers, range: 0..<size)
        case .part(let range):
            headers.add(name: "content-length", value: "\(range.count)")
            headers.add(name: "content-range", value: "bytes \(range.lowerBound)-\(range.upperBound - 1)/\(size)")
            self.init(status: .partialContent, headers: headers, range: range)
        case .outside:
            headers.add(name: "content-length", value: "0")
            headers.add(name: "content-range", value: "bytes */\(size)")
            self.init(status: .rangeNotSatisfiable, headers: headers, range: 0..<0)
        }
    }

    private init(status: HTTPResponseStatus, headers: HTTPHeaders, range: Range<Int64>) {
        self.status = status
        self.headers = headers
        self.range = range
    }

    private static func isUnchanged(_ request: HTTPHeaders, tag: String, date: String) -> Bool {
        let tags = request[canonicalForm: "if-none-match"]
        if !tags.isEmpty { return tags.contains { $0 == "*" || $0 == tag || $0 == "W/\(tag)" } }
        return request.first(name: "if-modified-since") == date
    }

    private enum Part { case whole, part(Range<Int64>), outside }

    /// One range is answered with 206. Several ranges get the whole file, which HTTP allows.
    private static func range(_ request: HTTPHeaders, size: Int64, tag: String, date: String) -> Part {
        guard let text = request.first(name: "range"), text.hasPrefix("bytes=") else { return .whole }
        if let condition = request.first(name: "if-range"), condition != tag, condition != date { return .whole }
        let ends = text.dropFirst("bytes=".count).split(separator: "-", omittingEmptySubsequences: false)
        guard ends.count == 2, ends.allSatisfy({ $0.allSatisfy { $0.isASCII && $0.isNumber } }) else { return .whole }
        switch (Int64(ends[0]), Int64(ends[1])) {
        case (nil, nil): return .whole
        case (nil, let last?): return last > 0 && size > 0 ? .part(max(0, size - last)..<size) : .outside
        case (let start?, let end):
            if let end, end < start { return .whole }
            guard start < size else { return .outside }
            return .part(start..<min(size, (end ?? size) == Int64.max ? size : (end ?? size) + 1))
        }
    }

    static func httpDate(_ seconds: time_t) -> String {
        var seconds = seconds
        var parts = tm()
        gmtime_r(&seconds, &parts)
        let days = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
        let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        return String(format: "%@, %02d %@ %04d %02d:%02d:%02d GMT", days[Int(parts.tm_wday)], parts.tm_mday, months[Int(parts.tm_mon)],
                      parts.tm_year + 1_900, parts.tm_hour, parts.tm_min, parts.tm_sec)
    }
}

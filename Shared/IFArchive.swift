import Foundation

public struct IFArchiveEntry: Identifiable, Equatable {
    public var id: String { url.absoluteString }
    public var filename: String
    public var url: URL
    public var date: String
    public var description: String
    public var isPlayableHere: Bool {
        let ext = (filename as NSString).pathExtension.lowercased()
        return ["z3","z4","z5","z6","z7","z8","zblorb","blorb","zip","tar","gz","tgz"].contains(ext)
    }
    public var kindLabel: String {
        let ext = (filename as NSString).pathExtension.lowercased()
        switch ext {
        case "z3","z4","z5","z6","z7","z8": return "Z-code story"
        case "zblorb","blorb": return "Blorb story with resources"
        case "zip","tar","gz","tgz": return "Archive, will unpack"
        case "txt","md": return "Text document"
        case "pdf": return "PDF document"
        default: return ext.isEmpty ? "File" : "\(ext) file"
        }
    }
}

public enum IFArchive {
    public static let base = "https://ifarchive.org"
    public static let categories: [(name: String, path: String)] = [
        ("Z-code games", "if-archive/games/zcode"),
        ("Z-code games, older versions", "if-archive/games/zcode/old"),
        ("Z-code games, Spanish", "if-archive/games/zcode/spanish"),
        ("Z-code games, French", "if-archive/games/zcode/french"),
        ("Z-code games, German", "if-archive/games/zcode/german"),
        ("Z-code games, Italian", "if-archive/games/zcode/italian"),
        ("Z-code games, Dutch", "if-archive/games/zcode/dutch"),
        ("Z-code games, Danish", "if-archive/games/zcode/danish"),
        ("Z-code games, Swedish", "if-archive/games/zcode/swedish"),
        ("Z-code games, Russian", "if-archive/games/zcode/russian"),
        ("Phoenix games converted to Z-code", "if-archive/phoenix/games/zcode"),
    ]
    public static func indexURL(path: String) -> URL {
        URL(string: "\(base)/indexes/\(path)/")!
    }
    public static func fileURL(path: String, filename: String) -> URL {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "#?")
        let encoded = filename.addingPercentEncoding(withAllowedCharacters: allowed) ?? filename
        return URL(string: "\(base)/\(path)/\(encoded)")!
    }

    /// Parse an IF Archive index page. Entries look like:
    /// <a href="/if-archive/games/zcode/foo.z5">foo.z5</a> ◆ [02-Aug-2012] ... description ...
    public static func parseIndex(html: String, path: String) -> [IFArchiveEntry] {
        var entries: [IFArchiveEntry] = []
        let ns = html as NSString
        // Anchor tags whose href points into this directory (or any if-archive file).
        let pattern = #"<a\s+[^>]*href="([^"]+)"[^>]*>(.*?)</a>"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else { return [] }
        let matches = regex.matches(in: html, range: NSRange(location: 0, length: ns.length))
        // Positions of anchors that are archive files, so descriptions are
        // not cut short by IFDB / View contents links in between.
        var fileAnchorStarts: [Int] = []
        for m in matches {
            let href = ns.substring(with: m.range(at: 1))
            let clean = href.hasPrefix("/") ? String(href.dropFirst()) : href
            if clean.hasPrefix("if-archive/") { fileAnchorStarts.append(m.range.location) }
        }
        for (i, m) in matches.enumerated() {
            let href = ns.substring(with: m.range(at: 1))
            let label = stripTags(ns.substring(with: m.range(at: 2))).trimmingCharacters(in: .whitespacesAndNewlines)
            // Only direct file links in the archive tree; skip IFDB/IFWiki/nav.
            guard href.contains("/if-archive/") || href.hasPrefix("/if-archive/") || !href.contains("://") else { continue }
            let cleanHref = href.hasPrefix("/") ? String(href.dropFirst()) : href
            guard cleanHref.hasPrefix("if-archive/") else { continue }
            // Must be a file (has an extension) in or below the browsed path,
            // and the label should look like the filename.
            let filename = (cleanHref as NSString).lastPathComponent.removingPercentEncoding ?? (cleanHref as NSString).lastPathComponent
            guard filename.contains("."), label == filename || label.hasSuffix(filename) else { continue }
            let dir = (cleanHref as NSString).deletingLastPathComponent
            guard dir == path else { continue }
            // Description: text until the next file anchor or a limit.
            let start = m.range.location + m.range.length
            var end = min(ns.length, start + 1200)
            if let nextFile = fileAnchorStarts.first(where: { $0 > m.range.location }) { end = min(end, nextFile) }
            _ = i
            var desc = stripTags(ns.substring(with: NSRange(location: start, length: max(0, end - start))))
            var date = ""
            if let r = desc.range(of: #"\[(\d{2}-[A-Za-z]{3}-\d{4})\]"#, options: .regularExpression) {
                date = String(desc[r]).trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
                desc.removeSubrange(r)
            }
            desc = desc.replacingOccurrences(of: "◆", with: " ")
                .replacingOccurrences(of: "View contents", with: " ")
                .replacingOccurrences(of: "IFDB entry", with: " ")
            desc = desc.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            if desc.count > 400 { desc = String(desc.prefix(400)) + "…" }
            let url = URL(string: "\(base)/\(cleanHref)") ?? fileURL(path: path, filename: filename)
            if !entries.contains(where: { $0.url == url }) {
                entries.append(IFArchiveEntry(filename: filename, url: url, date: date, description: desc))
            }
        }
        return entries.sorted { $0.filename.lowercased() < $1.filename.lowercased() }
    }

    static func stripTags(_ s: String) -> String {
        var out = s
        if let re = try? NSRegularExpression(pattern: "<[^>]+>") {
            out = re.stringByReplacingMatches(in: out, range: NSRange(location: 0, length: (out as NSString).length), withTemplate: " ")
        }
        let entities = ["&amp;":"&", "&lt;":"<", "&gt;":">", "&quot;":"\"", "&#39;":"'", "&apos;":"'", "&nbsp;":" ", "&mdash;":"—", "&ndash;":"–"]
        for (k, v) in entities { out = out.replacingOccurrences(of: k, with: v) }
        return out
    }

    public static func search(_ entries: [IFArchiveEntry], query: String) -> [IFArchiveEntry] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        if q.isEmpty { return entries }
        let words = q.split(separator: " ").map(String.init)
        return entries.filter { e in
            let hay = (e.filename + " " + e.description).lowercased()
            return words.allSatisfy { hay.contains($0) }
        }
    }
}

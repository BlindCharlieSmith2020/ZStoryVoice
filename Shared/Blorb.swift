import Foundation

public struct BlorbResource {
    public var usage: String; public var number: Int; public var chunkType: String; public var data: Data
}
public struct Blorb {
    public var resources: [BlorbResource] = []
    public var story: Data? { resources.first { $0.usage == "Exec" && $0.chunkType == "ZCOD" }?.data }
    public var execType: String? { resources.first { $0.usage == "Exec" }?.chunkType }
    public var sounds: [Int: BlorbResource] {
        var d: [Int: BlorbResource] = [:]
        for r in resources where r.usage == "Snd " { d[r.number] = r }
        return d
    }
    public var pictures: [Int: BlorbResource] {
        var d: [Int: BlorbResource] = [:]
        for r in resources where r.usage == "Pict" { d[r.number] = r }
        return d
    }
    public var metadataXML: String? {
        guard let r = resources.first(where: { $0.chunkType == "IFmd" }) else { return nil }
        return String(data: r.data, encoding: .utf8)
    }
    public var title: String? { xmlTag("title") }
    public var author: String? { xmlTag("author") }
    func xmlTag(_ tag: String) -> String? {
        guard let xml = metadataXML,
              let a = xml.range(of: "<\(tag)>"), let b = xml.range(of: "</\(tag)>", range: a.upperBound..<xml.endIndex)
        else { return nil }
        return String(xml[a.upperBound..<b.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    public static func isBlorb(_ data: Data) -> Bool {
        data.count >= 12 && String(bytes: data[0..<4], encoding: .ascii) == "FORM"
            && String(bytes: data[8..<12], encoding: .ascii) == "IFRS"
    }
    public static func parse(_ data: Data) throws -> Blorb {
        guard isBlorb(data) else { throw ZError.badStory("Not a Blorb file (no FORM/IFRS header).") }
        let b = [UInt8](data)
        func u32(_ o: Int) -> Int { (Int(b[o]) << 24) | (Int(b[o+1]) << 16) | (Int(b[o+2]) << 8) | Int(b[o+3]) }
        func tag(_ o: Int) -> String { String(bytes: b[o..<o+4], encoding: .ascii) ?? "????" }
        var blorb = Blorb()
        // First chunk must be RIdx.
        var pos = 12
        guard pos + 8 <= b.count, tag(pos) == "RIdx" else { throw ZError.badStory("Blorb file has no resource index (RIdx) first chunk.") }
        let ridxLen = u32(pos + 4)
        let count = u32(pos + 8)
        var entries: [(String, Int, Int)] = []
        for i in 0..<count {
            let e = pos + 12 + i * 12
            guard e + 12 <= b.count else { break }
            entries.append((tag(e), u32(e + 4), u32(e + 8)))
        }
        _ = ridxLen
        for (usage, number, start) in entries {
            guard start + 8 <= b.count else { continue }
            var chunkType = tag(start)
            let len = u32(start + 4)
            let dataStart = start + 8
            let dataEnd = min(b.count, dataStart + len)
            var payload = Data(b[dataStart..<dataEnd])
            // AIFF sounds are nested FORM chunks: chunk type is FORM, payload
            // here excludes the FORM header, so rebuild the whole AIFF file.
            if chunkType == "FORM" {
                chunkType = "AIFF"
                payload = Data(b[start..<dataEnd])
            }
            blorb.resources.append(BlorbResource(usage: usage, number: number, chunkType: chunkType, data: payload))
        }
        // Also collect IFmd metadata chunk if not indexed.
        pos = 12
        while pos + 8 <= b.count {
            let type = tag(pos); let len = u32(pos + 4)
            if type == "IFmd" && !blorb.resources.contains(where: { $0.chunkType == "IFmd" }) {
                let end = min(b.count, pos + 8 + len)
                blorb.resources.append(BlorbResource(usage: "Meta", number: 0, chunkType: "IFmd", data: Data(b[pos+8..<end])))
            }
            pos += 8 + len + (len % 2)
        }
        return blorb
    }
}

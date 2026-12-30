import Foundation

// Original archive unpacker: ZIP (stored + deflate), gzip, tar, tar.gz.
// Pure Swift inflate so it works identically on device and in host tests.

public struct ArchiveEntry {
    public var path: String
    public var data: Data
}

public enum Archive {
    public static let maxTotalBytes = 300_000_000
    public static let maxFiles = 1000

    public static func kind(of data: Data, filename: String) -> String {
        let ext = (filename as NSString).pathExtension.lowercased()
        if data.count >= 4 && data[0] == 0x50 && data[1] == 0x4B { return "zip" }
        if data.count >= 2 && data[0] == 0x1F && data[1] == 0x8B { return filename.lowercased().hasSuffix(".tar.gz") || ext == "tgz" ? "tar.gz" : "gzip" }
        if data.count > 262 && String(bytes: data[257..<262], encoding: .ascii) == "ustar" { return "tar" }
        if Blorb.isBlorb(data) { return "blorb" }
        return ext
    }

    public static func unpack(_ data: Data, filename: String, depth: Int = 0,
                              progress: ((String) -> Void)? = nil) throws -> [ArchiveEntry] {
        switch kind(of: data, filename: filename) {
        case "zip": return try unpackZip(data, progress: progress)
        case "gzip":
            let inner = try gunzip(data)
            let innerName = (filename as NSString).deletingPathExtension
            if kind(of: inner, filename: innerName) == "tar" { return try unpackTar(inner, progress: progress) }
            return [ArchiveEntry(path: innerName.isEmpty ? "file" : innerName, data: inner)]
        case "tar.gz", "tgz": return try unpackTar(gunzip(data), progress: progress)
        case "tar": return try unpackTar(data, progress: progress)
        case "rar", "7z", "sit", "hqx", "lha", "lzh", "arc", "zoo":
            throw ZError.badStory("\(filename) is a .\(kind(of: data, filename: filename)) archive, which ZStory Voice cannot unpack yet. Please unpack it first, or choose the story file inside it.")
        default:
            return [ArchiveEntry(path: filename, data: data)]
        }
    }

    /// Recursively unpack nested archives (zip inside zip, etc).
    public static func unpackDeep(_ data: Data, filename: String,
                                  progress: ((String) -> Void)? = nil) throws -> [ArchiveEntry] {
        var out: [ArchiveEntry] = []
        func walk(_ entries: [ArchiveEntry], depth: Int) throws {
            for e in entries {
                let k = kind(of: e.data, filename: e.path)
                if depth < 3 && ["zip", "gzip", "tar.gz", "tgz", "tar"].contains(k) {
                    progress?("Unpacking \(e.path)")
                    let inner = try unpack(e.data, filename: (e.path as NSString).lastPathComponent, progress: progress)
                    try walk(inner.map { ArchiveEntry(path: ((e.path as NSString).deletingPathExtension) + "/" + $0.path, data: $0.data) }, depth: depth + 1)
                } else {
                    out.append(e)
                    if out.count > maxFiles { throw ZError.badStory("Archive contains more than \(maxFiles) files; stopping for safety.") }
                }
            }
        }
        try walk(try unpack(data, filename: filename, progress: progress), depth: 0)
        let total = out.reduce(0) { $0 + $1.data.count }
        if total > maxTotalBytes { throw ZError.badStory("Archive unpacks to \(total / 1_000_000) megabytes, over the \(maxTotalBytes / 1_000_000) megabyte safety limit.") }
        return out
    }

    static func safePath(_ p: String) -> String? {
        let parts = p.split(separator: "/").map(String.init).filter { $0 != "." && !$0.isEmpty }
        if parts.contains("..") || p.hasPrefix("/") { return nil }
        return parts.joined(separator: "/")
    }

    // MARK: ZIP
    public static func unpackZip(_ data: Data, progress: ((String) -> Void)? = nil) throws -> [ArchiveEntry] {
        let b = [UInt8](data)
        func u16(_ o: Int) -> Int { Int(b[o]) | (Int(b[o+1]) << 8) }
        func u32(_ o: Int) -> Int { Int(b[o]) | (Int(b[o+1]) << 8) | (Int(b[o+2]) << 16) | (Int(b[o+3]) << 24) }
        // Find End Of Central Directory
        var eocd = -1
        if b.count >= 22 {
            for i in stride(from: b.count - 22, through: max(0, b.count - 22 - 65536), by: -1) {
                if b[i] == 0x50 && b[i+1] == 0x4B && b[i+2] == 0x05 && b[i+3] == 0x06 { eocd = i; break }
            }
        }
        guard eocd >= 0 else { throw ZError.badStory("Zip file is damaged: no end-of-directory record found. It may be truncated.") }
        let total = u16(eocd + 10)
        var pos = u32(eocd + 16)
        var entries: [ArchiveEntry] = []
        var totalBytes = 0
        for index in 0..<total {
            guard pos + 46 <= b.count, b[pos] == 0x50, b[pos+1] == 0x4B, b[pos+2] == 0x01, b[pos+3] == 0x02 else {
                throw ZError.badStory("Zip directory is damaged at entry \(index + 1) of \(total).")
            }
            let method = u16(pos + 10)
            let crc = u32(pos + 16)
            var compSize = u32(pos + 20)
            var rawSize = u32(pos + 24)
            let nameLen = u16(pos + 28), extraLen = u16(pos + 30), commentLen = u16(pos + 32)
            let localOffset = u32(pos + 42)
            let name = String(bytes: b[pos+46..<pos+46+nameLen], encoding: .utf8)
                ?? String(bytes: b[pos+46..<pos+46+nameLen], encoding: .isoLatin1) ?? "file\(index)"
            // ZIP64 extra field
            var extra = pos + 46 + nameLen
            let extraEnd = extra + extraLen
            while extra + 4 <= extraEnd {
                let tag = u16(extra), size = u16(extra + 2)
                if tag == 0x0001 {
                    var p = extra + 4
                    func u64() -> Int { defer { p += 8 }; return (0..<8).reduce(0) { $0 | (Int(b[p+$1]) << (8*$1)) } }
                    if rawSize == 0xFFFFFFFF { rawSize = u64() }
                    if compSize == 0xFFFFFFFF { compSize = u64() }
                }
                extra += 4 + size
            }
            pos += 46 + nameLen + extraLen + commentLen
            if name.hasSuffix("/") { continue }
            guard let safe = safePath(name) else { progress?("Skipping unsafe path \(name)"); continue }
            guard localOffset + 30 <= b.count, b[localOffset] == 0x50, b[localOffset+1] == 0x4B else {
                throw ZError.badStory("Zip entry \(name) has a damaged local header.")
            }
            let lNameLen = u16(localOffset + 26), lExtraLen = u16(localOffset + 28)
            let dataStart = localOffset + 30 + lNameLen + lExtraLen
            guard dataStart + compSize <= b.count else { throw ZError.badStory("Zip entry \(name) is truncated.") }
            let comp = Array(b[dataStart..<dataStart+compSize])
            progress?("Unpacking \(safe), \(index + 1) of \(total)")
            let raw: [UInt8]
            switch method {
            case 0: raw = comp
            case 8: raw = try Inflate.inflate(comp, expectedSize: rawSize)
            default: throw ZError.badStory("Zip entry \(name) uses compression method \(method), which is not supported (only stored and deflate).")
            }
            if raw.count != rawSize { throw ZError.badStory("Zip entry \(name) unpacked to \(raw.count) bytes, expected \(rawSize).") }
            if crc != 0 && CRC32.compute(raw) != UInt32(crc) { throw ZError.badStory("Zip entry \(name) failed its checksum; the archive is damaged.") }
            totalBytes += raw.count
            if totalBytes > maxTotalBytes { throw ZError.badStory("Archive unpacks to over \(maxTotalBytes / 1_000_000) megabytes; stopping for safety.") }
            entries.append(ArchiveEntry(path: safe, data: Data(raw)))
            if entries.count > maxFiles { throw ZError.badStory("Archive contains more than \(maxFiles) files; stopping for safety.") }
        }
        return entries
    }

    // MARK: gzip
    public static func gunzip(_ data: Data) throws -> Data {
        let b = [UInt8](data)
        guard b.count >= 18, b[0] == 0x1F, b[1] == 0x8B, b[2] == 8 else { throw ZError.badStory("Not a gzip file.") }
        let flags = Int(b[3])
        var pos = 10
        if flags & 0x04 != 0 { let xlen = Int(b[pos]) | (Int(b[pos+1]) << 8); pos += 2 + xlen }
        if flags & 0x08 != 0 { while pos < b.count && b[pos] != 0 { pos += 1 }; pos += 1 }
        if flags & 0x10 != 0 { while pos < b.count && b[pos] != 0 { pos += 1 }; pos += 1 }
        if flags & 0x02 != 0 { pos += 2 }
        guard pos < b.count - 8 else { throw ZError.badStory("Gzip file is truncated.") }
        let isize = (0..<4).reduce(0) { $0 | (Int(b[b.count-4+$1]) << (8*$1)) }
        let raw = try Inflate.inflate(Array(b[pos..<b.count-8]), expectedSize: isize)
        return Data(raw)
    }

    // MARK: tar
    public static func unpackTar(_ data: Data, progress: ((String) -> Void)? = nil) throws -> [ArchiveEntry] {
        let b = [UInt8](data)
        var entries: [ArchiveEntry] = []
        var pos = 0
        while pos + 512 <= b.count {
            let header = Array(b[pos..<pos+512])
            if header.allSatisfy({ $0 == 0 }) { break }
            func field(_ start: Int, _ len: Int) -> String {
                let bytes = header[start..<start+len].prefix { $0 != 0 }
                return String(bytes: Array(bytes), encoding: .utf8) ?? ""
            }
            var name = field(0, 100)
            let prefix = field(345, 155)
            if !prefix.isEmpty { name = prefix + "/" + name }
            let sizeStr = field(124, 12).trimmingCharacters(in: .whitespaces)
            let size = Int(sizeStr, radix: 8) ?? 0
            let type = header[156]
            pos += 512
            if (type == 0 || type == UInt8(ascii: "0")) && size >= 0 && !name.isEmpty {
                guard pos + size <= b.count else { throw ZError.badStory("Tar entry \(name) is truncated.") }
                if let safe = safePath(name) {
                    progress?("Unpacking \(safe)")
                    entries.append(ArchiveEntry(path: safe, data: Data(b[pos..<pos+size])))
                }
            }
            pos += ((size + 511) / 512) * 512
            if entries.count > maxFiles { throw ZError.badStory("Archive contains more than \(maxFiles) files; stopping for safety.") }
        }
        return entries
    }
}

public enum CRC32 {
    static let table: [UInt32] = (0..<256).map { i in
        var c = UInt32(i)
        for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1 }
        return c
    }
    public static func compute(_ bytes: [UInt8]) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for byte in bytes { crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8) }
        return crc ^ 0xFFFFFFFF
    }
}

// MARK: - Inflate (RFC 1951), original implementation
public enum Inflate {
    struct BitReader {
        let bytes: [UInt8]; var pos = 0; var bitBuf: UInt32 = 0; var bitCount = 0
        mutating func bits(_ n: Int) throws -> Int {
            while bitCount < n {
                guard pos < bytes.count else { throw ZError.badStory("Compressed data ends unexpectedly.") }
                bitBuf |= UInt32(bytes[pos]) << bitCount; pos += 1; bitCount += 8
            }
            let v = Int(bitBuf & UInt32((1 << n) - 1))
            bitBuf >>= n; bitCount -= n
            return v
        }
        mutating func alignByte() { let drop = bitCount % 8; bitBuf >>= drop; bitCount -= drop }
    }
    struct Huffman {
        var counts: [Int] // per code length 1...15
        var symbols: [Int]
        init(lengths: [Int]) {
            counts = [Int](repeating: 0, count: 16)
            for l in lengths where l > 0 { counts[l] += 1 }
            var offsets = [Int](repeating: 0, count: 16)
            for i in 1..<15 { offsets[i+1] = offsets[i] + counts[i] }
            symbols = [Int](repeating: 0, count: lengths.filter { $0 > 0 }.count)
            for (sym, l) in lengths.enumerated() where l > 0 {
                symbols[offsets[l]] = sym; offsets[l] += 1
            }
        }
        func decode(_ r: inout BitReader) throws -> Int {
            var code = 0, first = 0, index = 0
            for len in 1...15 {
                code |= try r.bits(1)
                let count = counts[len]
                if code - first < count { return symbols[index + (code - first)] }
                index += count; first = (first + count) << 1; code <<= 1
            }
            throw ZError.badStory("Invalid compressed code.")
        }
    }
    static let lengthBase = [3,4,5,6,7,8,9,10,11,13,15,17,19,23,27,31,35,43,51,59,67,83,99,115,131,163,195,227,258]
    static let lengthExtra = [0,0,0,0,0,0,0,0,1,1,1,1,2,2,2,2,3,3,3,3,4,4,4,4,5,5,5,5,0]
    static let distBase = [1,2,3,4,5,7,9,13,17,25,33,49,65,97,129,193,257,385,513,769,1025,1537,2049,3073,4097,6145,8193,12289,16385,24577]
    static let distExtra = [0,0,0,0,1,1,2,2,3,3,4,4,5,5,6,6,7,7,8,8,9,9,10,10,11,11,12,12,13,13]

    public static func inflate(_ bytes: [UInt8], expectedSize: Int = 0) throws -> [UInt8] {
        var r = BitReader(bytes: bytes)
        var out: [UInt8] = []
        if expectedSize > 0 { out.reserveCapacity(expectedSize) }
        var final = false
        while !final {
            final = try r.bits(1) == 1
            let type = try r.bits(2)
            switch type {
            case 0:
                r.alignByte()
                guard r.pos + 4 <= bytes.count else { throw ZError.badStory("Stored block is truncated.") }
                // After align, remaining whole bytes are in bitBuf first.
                var header: [UInt8] = []
                while header.count < 4 { header.append(UInt8(try r.bits(8))) }
                let len = Int(header[0]) | (Int(header[1]) << 8)
                for _ in 0..<len { out.append(UInt8(try r.bits(8))) }
            case 1, 2:
                let litHuff: Huffman, distHuff: Huffman
                if type == 1 {
                    var lit = [Int](repeating: 8, count: 288)
                    for i in 144..<256 { lit[i] = 9 }
                    for i in 256..<280 { lit[i] = 7 }
                    litHuff = Huffman(lengths: lit)
                    distHuff = Huffman(lengths: [Int](repeating: 5, count: 30))
                } else {
                    let hlit = try r.bits(5) + 257
                    let hdist = try r.bits(5) + 1
                    let hclen = try r.bits(4) + 4
                    let order = [16,17,18,0,8,7,9,6,10,5,11,4,12,3,13,2,14,1,15]
                    var codeLengths = [Int](repeating: 0, count: 19)
                    for i in 0..<hclen { codeLengths[order[i]] = try r.bits(3) }
                    let codeHuff = Huffman(lengths: codeLengths)
                    var lengths: [Int] = []
                    while lengths.count < hlit + hdist {
                        let sym = try codeHuff.decode(&r)
                        switch sym {
                        case 0...15: lengths.append(sym)
                        case 16:
                            guard let prev = lengths.last else { throw ZError.badStory("Bad repeat in compressed header.") }
                            lengths.append(contentsOf: [Int](repeating: prev, count: try r.bits(2) + 3))
                        case 17: lengths.append(contentsOf: [Int](repeating: 0, count: try r.bits(3) + 3))
                        case 18: lengths.append(contentsOf: [Int](repeating: 0, count: try r.bits(7) + 11))
                        default: throw ZError.badStory("Bad symbol in compressed header.")
                        }
                    }
                    litHuff = Huffman(lengths: Array(lengths.prefix(hlit)))
                    distHuff = Huffman(lengths: Array(lengths.suffix(hdist)))
                }
                while true {
                    let sym = try litHuff.decode(&r)
                    if sym < 256 { out.append(UInt8(sym)) }
                    else if sym == 256 { break }
                    else {
                        let li = sym - 257
                        guard li < 29 else { throw ZError.badStory("Bad length symbol \(sym).") }
                        let length = lengthBase[li] + (try r.bits(lengthExtra[li]))
                        let dsym = try distHuff.decode(&r)
                        guard dsym < 30 else { throw ZError.badStory("Bad distance symbol \(dsym).") }
                        let dist = distBase[dsym] + (try r.bits(distExtra[dsym]))
                        guard dist <= out.count else { throw ZError.badStory("Compressed data refers back \(dist) bytes with only \(out.count) produced.") }
                        var from = out.count - dist
                        for _ in 0..<length { out.append(out[from]); from += 1 }
                    }
                    if out.count > Archive.maxTotalBytes { throw ZError.badStory("Unpacked data exceeds safety limit.") }
                }
            default:
                throw ZError.badStory("Invalid compressed block type.")
            }
        }
        return out
    }
}

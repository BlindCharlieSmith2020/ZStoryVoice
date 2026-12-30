import Foundation

/// Original ProTracker MOD renderer: renders a tracker module to WAV data
/// so Blorb MOD sounds can play through AVAudioPlayer. Core effects only.
public enum MODRenderer {
    struct Sample { var data: [Int8] = []; var finetune = 0; var volume = 64; var repeatStart = 0; var repeatLength = 0 }
    struct Channel {
        var sample: Sample? = nil; var pos: Double = 0; var period: Double = 0
        var volume = 0; var targetPeriod: Double = 0; var portaSpeed = 0
        var vibPos = 0; var vibSpeed = 0; var vibDepth = 0; var fineTune = 0
    }
    static let periodTable: [Int] = [
        856,808,762,720,678,640,604,570,538,508,480,453,
        428,404,381,360,339,320,302,285,269,254,240,226,
        214,202,190,180,170,160,151,143,135,127,120,113]

    public static func isMOD(_ data: Data) -> Bool {
        guard data.count > 1084 else { return false }
        let tag = String(bytes: data[1080..<1084], encoding: .ascii) ?? ""
        return ["M.K.","M!K!","FLT4","FLT8","4CHN","6CHN","8CHN","CD81","OKTA"].contains(tag)
            || (tag.hasSuffix("CHN") && tag.first?.isNumber == true)
    }
    static func channelCount(_ tag: String) -> Int {
        if tag == "6CHN" { return 6 }
        if tag == "8CHN" || tag == "FLT8" || tag == "CD81" || tag == "OKTA" { return 8 }
        if let n = tag.first, n.isNumber { return Int(String(n)) ?? 4 }
        return 4
    }

    public static func renderWAV(_ data: Data, sampleRate: Int = 22050, maxSeconds: Double = 180) throws -> Data {
        guard isMOD(data) else { throw ZError.badStory("Not a ProTracker MOD file.") }
        let b = [UInt8](data)
        func u16be(_ o: Int) -> Int { (Int(b[o]) << 8) | Int(b[o+1]) }
        let tag = String(bytes: b[1080..<1084], encoding: .ascii) ?? "M.K."
        let channels = channelCount(tag)
        var samples: [Sample] = []
        for i in 0..<31 {
            let o = 20 + i * 30
            var s = Sample()
            let len = u16be(o + 22) * 2
            s.finetune = Int(b[o + 24]) & 0x0F; if s.finetune > 7 { s.finetune -= 16 }
            s.volume = min(64, Int(b[o + 25]))
            s.repeatStart = u16be(o + 26) * 2
            s.repeatLength = u16be(o + 28) * 2
            s.data = [Int8](repeating: 0, count: len)
            samples.append(s)
        }
        let songLength = Int(b[950])
        let orders = Array(b[952..<952+128])
        let patternCount = (orders.prefix(songLength).max().map { Int($0) + 1 }) ?? 1
        var pos = 1084
        // patterns: 64 rows * channels * 4 bytes
        var patterns: [[[UInt8]]] = [] // pattern -> row -> channel bytes flattened
        for _ in 0..<patternCount {
            var rows: [[UInt8]] = []
            for _ in 0..<64 {
                var row: [UInt8] = []
                for _ in 0..<channels {
                    if pos + 4 <= b.count { row.append(contentsOf: b[pos..<pos+4]) } else { row.append(contentsOf: [0,0,0,0]) }
                    pos += 4
                }
                rows.append(row)
            }
            patterns.append(rows)
        }
        for i in 0..<31 {
            let len = samples[i].data.count
            for j in 0..<len where pos + j < b.count { samples[i].data[j] = Int8(bitPattern: b[pos + j]) }
            pos += len
        }

        var chans = [Channel](repeating: Channel(), count: channels)
        var speed = 6, bpm = 125
        var pcm: [Int16] = []
        let maxSamples = Int(maxSeconds * Double(sampleRate))
        var orderIndex = 0, rowIndex = 0
        var visited = Set<String>()
        song: while orderIndex < songLength && pcm.count / 2 < maxSamples {
            let pat = Int(orders[orderIndex])
            guard pat < patterns.count else { break }
            while rowIndex < 64 {
                let key = "\(orderIndex)-\(rowIndex)-\(speed)-\(bpm)"
                if visited.contains(key) && rowIndex == 0 { break song }
                if rowIndex == 0 { visited.insert(key) }
                let row = patterns[pat][rowIndex]
                var jumpOrder: Int? = nil, breakRow: Int? = nil
                // Note/effect setup per channel, remembered for tick effects.
                struct Note { var period: Int; var sample: Int; var effect: Int; var param: Int }
                var notes: [Note] = []
                for c in 0..<channels {
                    let n = Array(row[c*4..<c*4+4])
                    let period = (Int(n[0]) & 0x0F) << 8 | Int(n[1])
                    let sample = (Int(n[0]) & 0xF0) | (Int(n[2]) >> 4)
                    let effect = Int(n[2]) & 0x0F, param = Int(n[3])
                    notes.append(Note(period: period, sample: sample, effect: effect, param: param))
                    if sample >= 1 && sample <= 31 {
                        chans[c].sample = samples[sample - 1]
                        chans[c].volume = samples[sample - 1].volume
                        chans[c].fineTune = samples[sample - 1].finetune
                    }
                    if period > 0 && effect != 3 && effect != 5 {
                        chans[c].period = Double(period) * pow(2.0, -Double(chans[c].fineTune) / 96.0)
                        chans[c].pos = 0
                        if effect == 9 { chans[c].pos = Double(param * 256) }
                    }
                    if period > 0 && (effect == 3 || effect == 5) {
                        chans[c].targetPeriod = Double(period) * pow(2.0, -Double(chans[c].fineTune) / 96.0)
                    }
                    switch effect {
                    case 0xC: chans[c].volume = min(64, param)
                    case 0xF: if param < 32 { speed = max(1, param) } else { bpm = param }
                    case 0xB: jumpOrder = param
                    case 0xD: breakRow = (param >> 4) * 10 + (param & 0x0F)
                    case 0x3: if param > 0 { chans[c].portaSpeed = param }
                    case 0x4: if param >> 4 > 0 { chans[c].vibSpeed = param >> 4 }; if param & 0x0F > 0 { chans[c].vibDepth = param & 0x0F }
                    default: break
                    }
                }
                let tickSamples = Int(Double(sampleRate) * 2.5 / Double(bpm))
                for tick in 0..<speed {
                    // tick effects
                    if tick > 0 {
                        for c in 0..<channels {
                            let note = notes[c]
                            switch note.effect {
                            case 0x1: chans[c].period = max(113, chans[c].period - Double(note.param))
                            case 0x2: chans[c].period = min(856, chans[c].period + Double(note.param))
                            case 0x3, 0x5:
                                if chans[c].period < chans[c].targetPeriod { chans[c].period = min(chans[c].targetPeriod, chans[c].period + Double(chans[c].portaSpeed)) }
                                else if chans[c].period > chans[c].targetPeriod { chans[c].period = max(chans[c].targetPeriod, chans[c].period - Double(chans[c].portaSpeed)) }
                                if note.effect == 5 { volumeSlide(&chans[c], note.param) }
                            case 0xA: volumeSlide(&chans[c], note.param)
                            case 0x6: volumeSlide(&chans[c], note.param)
                            default: break
                            }
                        }
                    }
                    for _ in 0..<tickSamples {
                        var left = 0.0, right = 0.0
                        for c in 0..<channels {
                            guard let s = chans[c].sample, chans[c].period > 0, !s.data.isEmpty else { continue }
                            let idx = Int(chans[c].pos)
                            if idx >= s.data.count { continue }
                            let v = Double(s.data[idx]) / 128.0 * Double(chans[c].volume) / 64.0
                            // Amiga panning: channels 0,3 left; 1,2 right (repeat)
                            if c % 4 == 0 || c % 4 == 3 { left += v; right += v * 0.25 } else { right += v; left += v * 0.25 }
                            // PAL Paula clock / period = sample rate of note
                            chans[c].pos += (3546895.0 / chans[c].period) / Double(sampleRate)
                            if chans[c].pos >= Double(s.data.count) {
                                if s.repeatLength > 2 {
                                    chans[c].pos = Double(s.repeatStart) + (chans[c].pos - Double(s.repeatStart + s.repeatLength))
                                    if chans[c].pos < Double(s.repeatStart) { chans[c].pos = Double(s.repeatStart) }
                                } else {
                                    chans[c].pos = Double(s.data.count)
                                }
                            }
                        }
                        let scale = 0.7 / Double(max(1, channels / 2))
                        pcm.append(Int16(max(-1, min(1, left * scale)) * 32767))
                        pcm.append(Int16(max(-1, min(1, right * scale)) * 32767))
                        if pcm.count / 2 >= maxSamples { break song }
                    }
                }
                if let j = jumpOrder { orderIndex = j; rowIndex = breakRow ?? 0; continue song }
                if let br = breakRow { orderIndex += 1; rowIndex = min(63, br); continue song }
                rowIndex += 1
            }
            orderIndex += 1; rowIndex = 0
        }
        return wavData(pcm: pcm, sampleRate: sampleRate)
    }
    static func volumeSlide(_ ch: inout Channel, _ param: Int) {
        if param >> 4 > 0 { ch.volume = min(64, ch.volume + (param >> 4)) }
        else { ch.volume = max(0, ch.volume - (param & 0x0F)) }
    }
    public static func wavData(pcm: [Int16], sampleRate: Int) -> Data {
        var d = Data()
        func str(_ s: String) { d.append(s.data(using: .ascii)!) }
        func u32(_ v: Int) { d.append(contentsOf: [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)]) }
        func u16(_ v: Int) { d.append(contentsOf: [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)]) }
        let byteCount = pcm.count * 2
        str("RIFF"); u32(36 + byteCount); str("WAVEfmt "); u32(16); u16(1); u16(2)
        u32(sampleRate); u32(sampleRate * 4); u16(4); u16(16); str("data"); u32(byteCount)
        for s in pcm { u16(Int(UInt16(bitPattern: s))) }
        return d
    }
    /// Short synthesized bleep for Infocom built-in sounds 1 and 2.
    public static func bleepWAV(high: Bool) -> Data {
        let rate = 22050; var pcm: [Int16] = []
        let freq = high ? 880.0 : 440.0
        for i in 0..<rate/4 {
            let t = Double(i) / Double(rate)
            let env = 1.0 - Double(i) / Double(rate/4)
            let v = Int16(sin(2 * Double.pi * freq * t) * env * 12000)
            pcm.append(v); pcm.append(v)
        }
        return wavData(pcm: pcm, sampleRate: rate)
    }
}

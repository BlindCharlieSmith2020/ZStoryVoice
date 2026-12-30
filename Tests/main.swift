import Foundation
var failures = 0
func check(_ cond: Bool, _ name: String) {
    if cond { print("PASS \(name)") } else { print("FAIL \(name)"); failures += 1 }
}
func output(of events: [ZEvent]) -> String {
    events.compactMap { if case .output(let s) = $0 { return s }; return nil }.joined()
}
do {
    // Sample story end to end
    let zm = try ZMachine(story: SampleStory.data)
    check(zm.version == 5 && zm.release == 1 && zm.serial == "261230", "sample header")
    var ev = zm.run()
    var text = output(of: ev)
    check(text.contains("Welcome to the ZStory Voice sample room"), "sample intro: \(text)")
    check(ev.contains(.needsLine(prompt: "")), "sample asks for line")
    check(zm.objectName(1) == "Sample Room", "object name room: \(zm.objectName(1))")
    check(zm.objectName(2) == "brass lamp", "object name lamp")
    zm.provideLine("look")
    ev = zm.run(); text = output(of: ev)
    check(text.contains("You typed: look"), "echo look: \(text)")
    check(text.contains("lamp flickers"), "response after enter")
    // save / restore snapshot
    let snap = zm.makeSnapshot()
    zm.provideLine("north"); _ = zm.run()
    try zm.loadSnapshot(snap, result: 2)
    zm.provideLine("quit"); ev = zm.run(); text = output(of: ev)
    check(text.contains("Goodbye"), "quit after restore: \(text)")
    check(ev.contains(.quit), "quit event")

    // Archive: zip with deflate, nested zip, path traversal skipped
    var progress: [String] = []
    let entries = try Archive.unpackDeep(Fixtures.zip, filename: "test.zip") { progress.append($0) }
    let paths = entries.map(\.path).sorted()
    check(paths.contains("sample.z5"), "zip story \(paths)")
    check(paths.contains("docs/walkthrough.txt"), "zip doc")
    check(paths.contains("inner/nested/readme.txt"), "nested zip \(paths)")
    check(!paths.contains(where: { $0.contains("evil") }), "traversal skipped")
    check(!progress.isEmpty, "zip progress spoken")
    let storyEntry = entries.first { $0.path == "sample.z5" }!
    let zm2 = try ZMachine(story: storyEntry.data)
    check(output(of: zm2.run()).contains("Welcome"), "story from zip runs")
    // tar.gz
    let tarEntries = try Archive.unpackDeep(Fixtures.tarGz, filename: "test.tar.gz")
    check(tarEntries.map(\.path).sorted() == ["game/notes.txt", "game/sample.z5"], "tar.gz \(tarEntries.map(\.path))")
    // unsupported archive loud error
    do { _ = try Archive.unpack(Data([0x52,0x61,0x72,0x21]), filename: "x.rar"); check(false, "rar should throw") }
    catch { check("\(error)".contains("cannot unpack"), "rar loud error: \(error)") }

    // Blorb with sounds/picture/metadata
    let blorb = try Blorb.parse(Fixtures.blorb)
    check(blorb.story != nil, "blorb story")
    check(blorb.title == "Sample Room" && blorb.author == "ZStory Voice", "blorb metadata \(blorb.title ?? "?")")
    check(blorb.sounds[3]?.chunkType == "AIFF", "blorb AIFF sound")
    check(blorb.sounds[3]?.data.prefix(4) == Data("FORM".utf8), "AIFF rebuilt with FORM header")
    check(blorb.sounds[4]?.chunkType == "OGGV", "blorb OGG sound")
    check(blorb.pictures[1]?.chunkType == "PNG ", "blorb picture")
    let zm3 = try ZMachine(story: blorb.story!)
    check(output(of: zm3.run()).contains("Welcome"), "blorb story runs")

    // MOD render
    check(MODRenderer.isMOD(Fixtures.mod), "mod detected")
    let wav = try MODRenderer.renderWAV(Fixtures.mod)
    check(wav.count > 44 && String(bytes: wav[0..<4], encoding: .ascii) == "RIFF", "mod renders WAV \(wav.count) bytes")
    let bleep = MODRenderer.bleepWAV(high: true)
    check(bleep.count > 1000, "bleep renders")

    // IF Archive index parsing
    let html = """
    <html><body>
    <a href="/if-archive/games/zcode/advent.z3">advent.z3</a> ◆ [03-Oct-2015]
    <a href="https://ifdb.org/viewgame?id=x">IFDB entry</a>
    Adventure aka Colossal Cave, ported to ZIL.
    <a href="/if-archive/games/zcode/9Dancers.zip">9Dancers.zip</a> ◆ [18-Jul-2004]
    <a href="https://unbox.ifarchive.org/x">View contents</a>
    The Nine Dancers.
    <a href="/if-archive/games/glulx/other.gblorb">other.gblorb</a> ◆ [01-Jan-2020] Glulx game.
    </body></html>
    """
    let parsed = IFArchive.parseIndex(html: html, path: "if-archive/games/zcode")
    check(parsed.count == 2, "ifarchive parse count \(parsed.count) \(parsed.map(\.filename))")
    check(parsed.first?.filename == "9Dancers.zip" || parsed.contains(where: { $0.filename == "advent.z3" }), "ifarchive filenames")
    let advent = parsed.first { $0.filename == "advent.z3" }
    check(advent?.date == "03-Oct-2015", "ifarchive date \(advent?.date ?? "?")")
    check(advent?.description.contains("Colossal Cave") == true, "ifarchive description \(advent?.description ?? "?")")
    check(advent?.url.absoluteString == "https://ifarchive.org/if-archive/games/zcode/advent.z3", "ifarchive url")
    check(IFArchive.search(parsed, query: "colossal cave").count == 1, "ifarchive search")
    check(parsed.first { $0.filename == "9Dancers.zip" }?.isPlayableHere == true, "zip playable via unpack")
} catch {
    print("FAIL exception: \(error)"); failures += 1
}
print(failures == 0 ? "ALL TESTS PASSED" : "\(failures) FAILURES")
exit(failures == 0 ? 0 : 1)

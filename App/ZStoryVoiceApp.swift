import SwiftUI
import AVFoundation
import UIKit
import UniformTypeIdentifiers

func announce(_ text: String, delay: TimeInterval = 0.15) {
    DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
        // High priority so a focus change (command field refocusing after
        // Enter, Braille Screen Input closing) cannot swallow the result.
        var attributed = AttributedString(text)
        attributed.accessibilitySpeechAnnouncementPriority = .high
        AccessibilityNotification.Announcement(attributed).post()
    }
}

// MARK: - Library model
struct StoryItem: Identifiable, Equatable {
    var id: String { folder.lastPathComponent + "/" + storyFile.lastPathComponent }
    var title: String
    var folder: URL
    var storyFile: URL
    var detail: String
}

final class Library: ObservableObject {
    @Published var stories: [StoryItem] = []
    @Published var status: String = ""
    var root: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let r = docs.appendingPathComponent("Stories", isDirectory: true)
        try? FileManager.default.createDirectory(at: r, withIntermediateDirectories: true)
        return r
    }
    func reload() {
        var items: [StoryItem] = []
        let fm = FileManager.default
        let folders = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        for folder in folders {
            let files = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            for f in files where Self.isStoryFile(f) {
                items.append(StoryItem(title: f.deletingPathExtension().lastPathComponent,
                                       folder: folder, storyFile: f,
                                       detail: f.pathExtension.lowercased()))
            }
        }
        stories = items.sorted { $0.title.lowercased() < $1.title.lowercased() }
    }
    static func isStoryFile(_ url: URL) -> Bool {
        ["z3","z4","z5","z6","z7","z8","zblorb","blorb"].contains(url.pathExtension.lowercased())
    }
    static func looksLikeStory(_ data: Data, filename: String) -> Bool {
        if Blorb.isBlorb(data) { return (try? Blorb.parse(data))?.story != nil }
        let ext = (filename as NSString).pathExtension.lowercased()
        guard ["z3","z4","z5","z6","z7","z8"].contains(ext), data.count >= 64 else { return false }
        return [1,2,3,4,5,6,7,8].contains(Int(data[0]))
    }

    /// Import any file: story, Blorb, or archive (zip/tar/gz/tgz, nested).
    func importData(_ data: Data, filename: String, sourceLabel: String) {
        status = "Importing \(filename)…"
        announce(status)
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let entries = try Archive.unpackDeep(data, filename: filename) { msg in
                    DispatchQueue.main.async { self.status = msg; announce(msg) }
                }
                let storyEntries = entries.filter { Self.looksLikeStory($0.data, filename: $0.path) }
                guard !storyEntries.isEmpty else {
                    let names = entries.map(\.path).joined(separator: ", ")
                    throw ZError.badStory("No Z-code story found in \(filename). Files inside: \(names.isEmpty ? "none" : names). Glulx, TADS and Hugo stories need a different interpreter.")
                }
                var added: [String] = []
                for story in storyEntries {
                    let base = ((story.path as NSString).lastPathComponent as NSString).deletingPathExtension
                    var folderName = base
                    var folder = self.root.appendingPathComponent(folderName, isDirectory: true)
                    var n = 2
                    while FileManager.default.fileExists(atPath: folder.path) {
                        folderName = "\(base) \(n)"; n += 1
                        folder = self.root.appendingPathComponent(folderName, isDirectory: true)
                    }
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    // Keep the whole package together: story, sounds, feelies, docs.
                    for e in entries {
                        let dest = folder.appendingPathComponent((e.path as NSString).lastPathComponent)
                        try? e.data.write(to: dest)
                    }
                    // Ensure the story itself is present under its own name.
                    try story.data.write(to: folder.appendingPathComponent((story.path as NSString).lastPathComponent))
                    added.append(base)
                }
                DispatchQueue.main.async {
                    self.reload()
                    self.status = "Imported \(added.joined(separator: ", ")) from \(sourceLabel). \(entries.count) files unpacked."
                    announce(self.status)
                }
            } catch {
                DispatchQueue.main.async {
                    self.status = "Import failed: \(error)"
                    announce(self.status)
                }
            }
        }
    }
    func delete(_ item: StoryItem) {
        try? FileManager.default.removeItem(at: item.folder)
        reload()
        status = "Deleted \(item.title)."
        announce(status)
    }
}

// MARK: - Sound
final class SoundPlayer: NSObject, AVAudioPlayerDelegate {
    var players: [Int: AVAudioPlayer] = [:]
    var onFinish: (() -> Void)?
    var enabled = true
    func play(number: Int, effect: Int, volume: Int, repeats: Int, resource: BlorbResource?, external: Data?) {
        guard enabled else { return }
        switch effect {
        case 1: break // prepare
        case 3, 4:
            players[number]?.stop(); players[number] = nil
            if effect == 4 { onFinish?() }
        default: // 2 = start
            if number == 1 || number == 2 {
                start(data: MODRenderer.bleepWAV(high: number == 2), number: number, volume: volume, repeats: 1)
                return
            }
            if let r = resource {
                switch r.chunkType {
                case "AIFF", "FORM":
                    start(data: r.data, number: number, volume: volume, repeats: repeats)
                case "MOD ", "MOD", "SONG":
                    DispatchQueue.global(qos: .userInitiated).async {
                        if let wav = try? MODRenderer.renderWAV(r.data) {
                            DispatchQueue.main.async { self.start(data: wav, number: number, volume: volume, repeats: repeats) }
                        } else {
                            announce("Sound \(number) is a tracker module this app could not render.")
                        }
                    }
                case "OGGV":
                    if !start(data: r.data, number: number, volume: volume, repeats: repeats) {
                        announce("Sound \(number) is Ogg Vorbis, which iOS cannot play directly yet. The story continues without it.")
                    }
                default:
                    if !start(data: r.data, number: number, volume: volume, repeats: repeats) {
                        announce("Sound \(number) format \(r.chunkType) could not be played.")
                    }
                }
            } else if let external = external {
                if !start(data: external, number: number, volume: volume, repeats: repeats) {
                    announce("External sound file for sound \(number) could not be played.")
                }
            } else {
                announce("Story asked for sound \(number), but no such sound is in its Blorb or folder.")
            }
        }
    }
    @discardableResult
    func start(data: Data, number: Int, volume: Int, repeats: Int) -> Bool {
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try AVAudioSession.sharedInstance().setActive(true)
            let p = try AVAudioPlayer(data: data)
            p.delegate = self
            p.volume = volume == 255 || volume == 0 ? 1.0 : Float(min(8, max(1, volume))) / 8.0
            p.numberOfLoops = repeats >= 255 ? -1 : max(0, repeats - 1)
            p.prepareToPlay(); p.play()
            players[number] = p
            return true
        } catch { return false }
    }
    func stopAll() { players.values.forEach { $0.stop() }; players = [:] }
    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) { onFinish?() }
}

// MARK: - Player session
final class Session: ObservableObject {
    @Published var transcript: [String] = []
    @Published var statusText: String = ""
    @Published var waitingForChar = false
    @Published var finished = false
    @Published var savePrompt = false
    @Published var restorePrompt = false
    @Published var lastResult: String = ""
    var machine: ZMachine?
    var item: StoryItem?
    var blorb: Blorb?
    var externalSounds: [Int: Data] = [:]
    var documents: [URL] = []
    let sound = SoundPlayer()
    let synth = AVSpeechSynthesizer()
    @AppStorage("speechMode") var speechMode: String = "voiceover" // voiceover | app | off
    @AppStorage("speechRate") var speechRate: Double = 0.5
    @AppStorage("soundsOn") var soundsOn: Bool = true

    func start(item: StoryItem) {
        self.item = item
        transcript = []; finished = false; lastResult = ""
        do {
            let data = try Data(contentsOf: item.storyFile)
            var storyData = data
            blorb = nil
            if Blorb.isBlorb(data) {
                let b = try Blorb.parse(data); blorb = b
                guard let s = b.story else {
                    throw ZError.badStory("This Blorb contains a \(b.execType ?? "unknown") story, not Z-code. ZStory Voice plays Z-code only.")
                }
                storyData = s
            }
            // External sounds + documents in the story folder.
            externalSounds = [:]; documents = []
            let files = (try? FileManager.default.contentsOfDirectory(at: item.folder, includingPropertiesForKeys: nil)) ?? []
            for f in files {
                let ext = f.pathExtension.lowercased()
                if ["txt","md","pdf"].contains(ext) { documents.append(f) }
                if ["aiff","aif","wav","mp3","m4a","ogg","mod"].contains(ext) {
                    let name = f.deletingPathExtension().lastPathComponent.lowercased()
                    let digits = name.filter { $0.isNumber }
                    if let n = Int(digits), let d = try? Data(contentsOf: f) { externalSounds[n] = d }
                }
            }
            machine = try ZMachine(story: storyData)
            sound.enabled = soundsOn
            sound.onFinish = { [weak self] in
                guard let self = self, let m = self.machine else { return }
                m.soundFinished(); self.process(m.run())
            }
            let title = blorb?.title ?? item.title
            let author = blorb?.author
            transcript.append("\(title)\(author.map { " by \($0)" } ?? ""). Release \(machine!.release), serial \(machine!.serial).")
            if let b = blorb, !b.sounds.isEmpty {
                transcript.append("This Blorb has \(b.sounds.count) sounds and \(b.pictures.count) pictures. Sounds play; pictures are described only by the story text.")
            }
            process(machine!.run())
        } catch {
            transcript.append("Could not start story: \(error)")
            announce("Could not start story: \(error)")
            finished = true
        }
    }
    func startSample() {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("SampleRoom", isDirectory: true)
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let file = tmp.appendingPathComponent("SampleRoom.z5")
        try? SampleStory.data.write(to: file)
        start(item: StoryItem(title: SampleStory.name, folder: tmp, storyFile: file, detail: "z5"))
    }
    func speak(_ text: String) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        lastResult = clean
        switch speechMode {
        case "voiceover":
            // Wait for Enter/Braille Screen Input focus speech to finish,
            // then speak the result at high priority.
            announce(clean, delay: 0.7)
        case "app":
            synth.stopSpeaking(at: .immediate)
            let u = AVSpeechUtterance(string: clean)
            u.rate = Float(speechRate)
            if let v = AVSpeechSynthesisVoice(language: "en-NZ") ?? AVSpeechSynthesisVoice(language: "en-AU") { u.voice = v }
            synth.speak(u)
        default: break
        }
    }
    func process(_ events: [ZEvent]) {
        guard let m = machine else { return }
        var spoken: [String] = []
        for e in events {
            switch e {
            case .output(let s):
                let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { transcript.append(t); spoken.append(t) }
            case .needsLine: waitingForChar = false
            case .needsChar:
                waitingForChar = true
                spoken.append("Press a key: type one character and press Enter, or use the Space, Enter, Yes and No buttons.")
            case .saveRequested: savePrompt = true
            case .restoreRequested: restorePrompt = true
            case .sound(let number, let effect, let volume, let repeats, _):
                sound.play(number: number, effect: effect, volume: volume, repeats: repeats,
                           resource: blorb?.sounds[number], external: externalSounds[number])
            case .quit:
                finished = true; spoken.append("The story has ended. Restart button starts again.")
            case .stepLimit:
                spoken.append("The story ran a very long time without asking for input. Continue button runs it further.")
                transcript.append("[Paused after long run — Continue]")
            }
        }
        statusText = m.statusLine
        if !spoken.isEmpty { speak(spoken.joined(separator: "\n")) }
    }
    func submit(_ command: String) {
        guard let m = machine, !finished else { return }
        if waitingForChar {
            let ch = command.first ?? " "
            transcript.append("> \(ch)")
            waitingForChar = false
            m.provideChar(ch)
        } else {
            transcript.append("> \(command)")
            m.provideLine(command)
        }
        process(m.run())
    }
    func continueRunning() { if let m = machine { process(m.run()) } }
    func restart() {
        guard let item = item else { return }
        sound.stopAll(); synth.stopSpeaking(at: .immediate)
        start(item: item)
    }
    // Save slots
    var saveFolder: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let r = docs.appendingPathComponent("Saves", isDirectory: true)
        try? FileManager.default.createDirectory(at: r, withIntermediateDirectories: true)
        return r
    }
    func saveSlots() -> [URL] {
        guard let m = machine else { return [] }
        let all = (try? FileManager.default.contentsOfDirectory(at: saveFolder, includingPropertiesForKeys: nil)) ?? []
        return all.filter { $0.lastPathComponent.hasPrefix(m.storyID + "__") }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
    func slotName(_ url: URL) -> String {
        url.deletingPathExtension().lastPathComponent.components(separatedBy: "__").dropFirst().joined(separator: "__")
    }
    @discardableResult
    func writeSave(name: String) -> Bool {
        guard let m = machine else { return false }
        let safe = name.components(separatedBy: CharacterSet.alphanumerics.inverted).joined(separator: "-")
        let url = saveFolder.appendingPathComponent("\(m.storyID)__\(safe.isEmpty ? "save" : safe).json")
        do {
            let data = try JSONEncoder().encode(m.pendingSaveSnapshot())
            try data.write(to: url)
            announce("Saved as \(name).")
            return true
        } catch { announce("Save failed: \(error)"); return false }
    }
    func manualSave(name: String) {
        // Snapshot of the current waiting-for-input state.
        guard let m = machine else { return }
        let safe = name.components(separatedBy: CharacterSet.alphanumerics.inverted).joined(separator: "-")
        let url = saveFolder.appendingPathComponent("\(m.storyID)__\(safe.isEmpty ? "save" : safe).json")
        do {
            try JSONEncoder().encode(m.makeSnapshot()).write(to: url)
            announce("Saved as \(name).")
        } catch { announce("Save failed: \(error)") }
    }
    func loadSave(_ url: URL) -> ZSnapshot? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(ZSnapshot.self, from: data)
    }
    func manualRestore(_ url: URL) {
        guard let m = machine, let snap = loadSave(url) else { announce("That save could not be read."); return }
        do {
            try m.loadSnapshot(snap, result: 2)
            finished = false
            transcript.append("[Restored \(slotName(url))]")
            speak("Restored \(slotName(url)). \(m.statusLine)")
            statusText = m.statusLine
        } catch { announce("Restore failed: \(error)") }
    }
}

// MARK: - Views
@main
struct ZStoryVoiceApp: App {
    var body: some Scene { WindowGroup { ContentView() } }
}

struct ContentView: View {
    @StateObject var library = Library()
    @StateObject var session = Session()
    @State var importing = false
    @State var playing: StoryItem?
    @State var showArchive = false
    var body: some View {
        NavigationStack {
            List {
                Section("Stories") {
                    Button("Play built-in Sample Room") { session.startSample(); playing = session.item }
                    ForEach(library.stories) { item in
                        Button {
                            session.start(item: item); playing = item
                        } label: {
                            VStack(alignment: .leading) {
                                Text(item.title)
                                Text(item.detail).font(.caption).foregroundColor(.secondary)
                            }
                        }
                        .swipeActions { Button("Delete", role: .destructive) { library.delete(item) } }
                    }
                    if library.stories.isEmpty {
                        Text("No stories yet. Import a .z3, .z5, .z8, .zblorb, .zip, .tar or .tar.gz file, or browse the IF Archive.")
                    }
                }
                Section("Get stories") {
                    Button("Import story or archive from Files") { importing = true }
                    Button("Browse IF Archive") { showArchive = true }
                }
                if !library.status.isEmpty {
                    Section("Status") { Text(library.status) }
                }
                Section("About") {
                    Text("ZStory Voice 0.1.1 build 2. Original Z-machine interpreter. Ships empty: no stories bundled except the tiny built-in Sample Room written for this app. Results are read aloud after you press Enter.")
                }
            }
            .navigationTitle("ZStory Voice")
            .onAppear { library.reload() }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.data], allowsMultipleSelection: false) { result in
                switch result {
                case .success(let urls):
                    guard let url = urls.first else { return }
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    do {
                        let data = try Data(contentsOf: url)
                        library.importData(data, filename: url.lastPathComponent, sourceLabel: "Files")
                    } catch { announce("Import failed: \(error)") }
                case .failure(let e): announce("Import cancelled or failed: \(e.localizedDescription)")
                }
            }
            .sheet(isPresented: $showArchive) { IFArchiveView(library: library) }
            .navigationDestination(item: $playing) { _ in PlayerView(session: session) }
        }
    }
}
extension StoryItem: Hashable {
    static func == (a: StoryItem, b: StoryItem) -> Bool { a.id == b.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

struct PlayerView: View {
    @ObservedObject var session: Session
    @State var command = ""
    @State var history: [String] = []
    @State var historyIndex = 0
    @State var saveName = ""
    @State var showManualRestore = false
    @FocusState var commandFocused: Bool
    var body: some View {
        VStack {
            if !session.statusText.isEmpty {
                Text(session.statusText).font(.headline)
                    .accessibilityLabel("Status: \(session.statusText)")
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(session.transcript.enumerated()), id: \.offset) { i, line in
                            Text(line).frame(maxWidth: .infinity, alignment: .leading).id(i)
                        }
                    }.padding()
                }
                .onChange(of: session.transcript.count) { _ in
                    if let last = session.transcript.indices.last { proxy.scrollTo(last, anchor: .bottom) }
                }
            }
            HStack {
                TextField(session.waitingForChar ? "One character" : "Command", text: $command)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .submitLabel(.go)
                    .focused($commandFocused)
                    .onSubmit { submit() }
                    .onChange(of: command) { _, newValue in
                        // Braille Screen Input's Enter gesture can insert a
                        // newline into the text instead of firing onSubmit.
                        // Treat any newline as Enter so the command runs and
                        // its result is read aloud either way.
                        if newValue.contains("\n") || newValue.contains("\r") {
                            command = newValue
                                .replacingOccurrences(of: "\n", with: "")
                                .replacingOccurrences(of: "\r", with: "")
                            submit()
                        }
                    }
                    .accessibilityLabel(session.waitingForChar ? "Type one character, then Enter" : "Command, then Enter to hear the result")
                Button("Enter") { submit() }
            }.padding(.horizontal)
            if session.waitingForChar {
                HStack {
                    Button("Space") { session.submit(" ") }
                    Button("Enter key") { session.submit("\n") }
                    Button("Yes") { session.submit("y") }
                    Button("No") { session.submit("n") }
                }
            }
            ScrollView(.horizontal) {
                HStack {
                    ForEach(["look","inventory","north","south","east","west","up","down","examine","take all","wait","help"], id: \.self) { verb in
                        Button(verb) { command = verb; submit() }
                    }
                }.padding(.horizontal)
            }
            ScrollView(.horizontal) {
                HStack {
                    Button("Repeat result") { session.speak(session.lastResult) }
                    Button("Stop speaking") { session.synth.stopSpeaking(at: .immediate) }
                    Button("Read status") { session.speak(session.statusText) }
                    Button("Previous command") {
                        if !history.isEmpty {
                            historyIndex = max(0, historyIndex - 1); command = history[historyIndex]
                        }
                    }
                    Button("Save snapshot") { saveName = "Save \(session.saveSlots().count + 1)"; session.savePrompt = false; manualSavePrompt = true }
                    Button("Restore snapshot") { showManualRestore = true }
                    Button("Continue") { session.continueRunning() }
                    Button("Restart story") { session.restart() }
                    if !session.documents.isEmpty {
                        Menu("Documents") {
                            ForEach(session.documents, id: \.path) { doc in
                                Button(doc.lastPathComponent) {
                                    if let text = try? String(contentsOf: doc, encoding: .utf8) {
                                        session.transcript.append(text)
                                        session.speak(String(text.prefix(2000)))
                                    } else { announce("\(doc.lastPathComponent) is not plain text; it is in Files, ZStory Voice, Stories.") }
                                }
                            }
                        }
                    }
                }.padding(.horizontal)
            }
            HStack {
                Picker("Read results with", selection: $session.speechMode) {
                    Text("VoiceOver").tag("voiceover")
                    Text("App voice").tag("app")
                    Text("Off").tag("off")
                }.pickerStyle(.segmented)
                Toggle("Sounds", isOn: $session.soundsOn)
                    .onChange(of: session.soundsOn) { v in session.sound.enabled = v; if !v { session.sound.stopAll() } }
            }.padding(.horizontal)
        }
        .navigationTitle(session.item?.title ?? "Story")
        .onAppear { commandFocused = true }
        .alert("Save game", isPresented: $session.savePrompt) {
            TextField("Save name", text: $saveName)
            Button("Save") {
                let ok = session.writeSave(name: saveName.isEmpty ? "Save" : saveName)
                session.machine?.resumeSave(success: ok)
                if let m = session.machine { session.process(m.run()) }
                saveName = ""
            }
            Button("Cancel", role: .cancel) {
                session.machine?.resumeSave(success: false)
                if let m = session.machine { session.process(m.run()) }
            }
        } message: { Text("The story asked to save. Name this save.") }
        .alert("Save snapshot", isPresented: $manualSavePrompt) {
            TextField("Save name", text: $saveName)
            Button("Save") { session.manualSave(name: saveName.isEmpty ? "Save" : saveName); saveName = "" }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(isPresented: $session.restorePrompt) {
            RestoreList(session: session) { url in
                session.restorePrompt = false
                session.machine?.resumeRestore(snapshot: url.flatMap { session.loadSave($0) })
                if let m = session.machine { session.process(m.run()) }
            }
        }
        .sheet(isPresented: $showManualRestore) {
            RestoreList(session: session) { url in
                showManualRestore = false
                if let url = url { session.manualRestore(url) }
            }
        }
    }
    @State var manualSavePrompt = false
    @State var submitting = false
    func submit() {
        // onSubmit and the newline onChange can both fire for one Enter
        // (especially from Braille Screen Input); run the command once.
        guard !submitting else { return }
        submitting = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { submitting = false }
        let cmd = command.trimmingCharacters(in: .whitespacesAndNewlines)
        command = ""
        if !session.waitingForChar {
            if cmd.isEmpty {
                session.speak("Type a command first, for example look.")
                refocusCommand()
                return
            }
            history.append(cmd); historyIndex = history.count
        }
        session.submit(cmd.isEmpty ? " " : cmd)
        refocusCommand()
    }
    func refocusCommand() {
        // Refocus after SwiftUI has finished resigning on submit, so the
        // field is ready for the next command (and Braille Screen Input
        // stays available). The result announcement is delayed past the
        // refocus speech and posted at high priority in Session.speak.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            commandFocused = true
        }
    }
}

struct RestoreList: View {
    @ObservedObject var session: Session
    var choose: (URL?) -> Void
    var body: some View {
        NavigationStack {
            List {
                ForEach(session.saveSlots(), id: \.path) { url in
                    Button(session.slotName(url)) { choose(url) }
                }
                if session.saveSlots().isEmpty { Text("No saves for this story yet.") }
                Button("Cancel", role: .cancel) { choose(nil) }
            }.navigationTitle("Restore")
        }
    }
}

// MARK: - IF Archive browser
final class Downloader: NSObject, URLSessionDownloadDelegate, ObservableObject {
    @Published var progressText = ""
    var completion: ((Data?, String) -> Void)?
    var lastAnnounced = -1
    func download(_ url: URL, filename: String, completion: @escaping (Data?, String) -> Void) {
        self.completion = completion; lastAnnounced = -1
        progressText = "Downloading \(filename)…"
        announce(progressText)
        let session = URLSession(configuration: .default, delegate: self, delegateQueue: .main)
        session.downloadTask(with: url).resume()
    }
    func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesExpectedToWrite > 0 {
            let pct = Int(totalBytesWritten * 100 / totalBytesExpectedToWrite)
            progressText = "Downloading… \(pct) percent, \(totalBytesWritten / 1024) of \(totalBytesExpectedToWrite / 1024) kilobytes."
            if pct / 25 != lastAnnounced { lastAnnounced = pct / 25; announce(progressText) }
        } else {
            progressText = "Downloading… \(totalBytesWritten / 1024) kilobytes so far."
        }
    }
    func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let data = try? Data(contentsOf: location)
        completion?(data, data == nil ? "Downloaded file could not be read." : "")
    }
    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error = error { completion?(nil, "Download failed: \(error.localizedDescription)") }
    }
}

struct IFArchiveView: View {
    @ObservedObject var library: Library
    @Environment(\.dismiss) var dismiss
    @State var category = IFArchive.categories[0].path
    @State var entries: [IFArchiveEntry] = []
    @State var query = ""
    @State var loading = false
    @State var message = ""
    @StateObject var downloader = Downloader()
    var shown: [IFArchiveEntry] { IFArchive.search(entries, query: query) }
    var body: some View {
        NavigationStack {
            VStack {
                Picker("Category", selection: $category) {
                    ForEach(IFArchive.categories, id: \.path) { c in Text(c.name).tag(c.path) }
                }
                .onChange(of: category) { _ in load() }
                TextField("Search title or description", text: $query)
                    .textFieldStyle(.roundedBorder).autocorrectionDisabled()
                    .padding(.horizontal)
                if loading { ProgressView("Loading IF Archive index…") }
                if !message.isEmpty { Text(message).padding(.horizontal) }
                if !downloader.progressText.isEmpty { Text(downloader.progressText).padding(.horizontal) }
                Text("\(shown.count) of \(entries.count) entries").font(.caption)
                List(shown) { entry in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.filename).font(.headline)
                        Text("\(entry.kindLabel)\(entry.date.isEmpty ? "" : ", \(entry.date)")").font(.caption)
                        if !entry.description.isEmpty { Text(entry.description).font(.subheadline) }
                        if entry.isPlayableHere {
                            Button("Download and import \(entry.filename)") { download(entry) }
                        } else {
                            Text("Not playable in ZStory Voice.").font(.caption).foregroundColor(.secondary)
                        }
                    }
                    .accessibilityElement(children: .contain)
                }
            }
            .navigationTitle("IF Archive")
            .toolbar { Button("Done") { dismiss() } }
            .onAppear { if entries.isEmpty { load() } }
        }
    }
    func load() {
        loading = true; entries = []
        message = "Loading \(category) index from ifarchive.org…"
        announce(message)
        let path = category
        URLSession.shared.dataTask(with: IFArchive.indexURL(path: path)) { data, response, error in
            DispatchQueue.main.async {
                loading = false
                if let error = error {
                    message = "Could not load IF Archive: \(error.localizedDescription)"
                    announce(message); return
                }
                guard let data = data, let html = String(data: data, encoding: .utf8) else {
                    message = "IF Archive index could not be read."
                    announce(message); return
                }
                entries = IFArchive.parseIndex(html: html, path: path)
                message = "\(entries.count) entries loaded. Search, then Download and import."
                announce(message)
            }
        }.resume()
    }
    func download(_ entry: IFArchiveEntry) {
        downloader.download(entry.url, filename: entry.filename) { data, errorText in
            if let data = data {
                library.importData(data, filename: entry.filename, sourceLabel: "IF Archive")
                message = "Downloaded \(entry.filename), \(data.count / 1024) kilobytes. Importing…"
            } else {
                message = errorText
                announce(errorText)
            }
        }
    }
}

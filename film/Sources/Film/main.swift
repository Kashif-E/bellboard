import AppKit
import AVFoundation
@testable import Board
@testable import Buddies

// Film play <folder> [from] [until]: records the window and what was done into the folder.
// Film cut <folder> <mp4> [from] [until]: puts the two together. Sound comes after, in film.sh.
let words = CommandLine.arguments
guard words.count > 2 else { print("Film play|cut <folder> …"); exit(2) }
let folder = URL(filePath: words[2]), app = NSApplication.shared
app.setActivationPolicy(.accessory)
let task: Task<Void, Never> = Task { @MainActor in
    do {
        if words[1] == "cut" {
            let cut = try Cut(folder)
            try await cut.make(URL(filePath: words[3]), from: words.count > 4 ? Double(words[4]) ?? 0 : 0, until: min(words.count > 5 ? Double(words[5]) ?? cut.length : cut.length, cut.length))
            exit(0)
        }
        let from = words.count > 3 ? Double(words[3]) ?? 0 : 0, until = words.count > 4 ? Double(words[4]) ?? 999 : 999
        let (model, crew, ear, stage) = Script.board()
        let window = filmWindow(model, CGSize(width: 1280, height: 760))
        let director = Director(model, crew, window, from: from)
        let recorder = try Recorder(to: folder.appending(path: "window.mov"), size: CGSize(width: 2560, height: 1520))
        try await Task.sleep(for: .seconds(1))
        director.began = {
            try await recorder.start(window)
        }
        let spoken = try JSONDecoder().decode(Spoken.self, from: Data(contentsOf: folder.appending(path: "audio/spoken.json")))
        @MainActor func end() async throws {
            try await recorder.stop()
            director.notes.start = (recorder.first ?? 0) - director.zero
            try JSONEncoder().encode(director.notes).write(to: folder.appending(path: "notes.json"))
            print("frames", recorder.frames, "lost", recorder.lost, "faults", director.faults.isEmpty ? "none" : director.faults.joined(separator: "; "))
            exit(director.faults.isEmpty ? 0 : 1)
        }
        if until < 900 {
            Task { @MainActor in
                do {
                    while director.quick || director.now < until { try await Task.sleep(for: .milliseconds(30)) }
                    try await end()
                } catch { print("ending failed:", error); exit(1) }
            }
        }
        try await Script.play(director, ear, stage, spoken)
        try await end()
    } catch { print("the film failed:", error); exit(1) }
}
app.run()

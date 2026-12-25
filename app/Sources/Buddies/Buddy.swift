/// The eight characters. The engine picks one for each session; a project keeps its own.
public enum Buddy: String, Codable, CaseIterable, Sendable {
    case cat, rabbit, bear, frog, robot, ghost, dog, fox
}

public enum Act: String, CaseIterable, Sendable {
    case rest, work, wave, cheer, sad, listen, sleep
}

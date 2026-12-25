import Foundation

/// The keys that belong to the views. Everything with a menu item goes through `perform`.
enum Press: Equatable {
    case escape, enter, commandEnter, commandDown, up, down, pageUp, pageDown, bracketLeft, bracketRight, backTab
    case digit(Int)
}

extension BoardModel {
    /// True when the key meant something here. Escape does one thing at a time, the innermost.
    /// - typing: the keyboard is in a text field, so letters belong there.
    func press(_ key: Press, typing: Bool) -> Bool {
        switch key {
        case .escape: return escape()
        case .enter:
            if page == .resume, !finding {
                resume.current(in: resumable).map(carryOn)
                return true
            }
            guard listening, !finding else { return false }
            endVoice(.send)
            return true
        case .commandEnter: return agree()
        case .commandDown:
            guard let talk = frontTalk, talk.away else { return false }
            talk.latest += 1
            return true
        case .up, .down:
            guard page == .resume, !finding else { return false }
            resume.move(key == .up ? -1 : 1, in: resumable)
            return true
        case .pageUp, .pageDown:
            guard let talk = frontTalk, !talk.session.terminal else { return false }
            talk.pages = key == .pageUp ? -1 : 1
            talk.turnPage += 1
            return true
        case .bracketLeft, .bracketRight:
            guard isReviewing, !typing else { return false }
            turnFile(key == .bracketLeft ? -1 : 1)
            return true
        case .backTab: return turnMode(writing: typing)
        case .digit(let digit):
            guard !typing, !listening, let talk = frontTalk, let options = talk.current?.options, options.indices.contains(digit - 1) else { return false }
            if cuts(talk) { enlarge(talk.id); return true }
            pick(options[digit - 1].label, in: talk)
            return true
        }
    }

    private func escape() -> Bool {
        if drag != nil { (drag, calledOff) = (nil, true); return true }
        if finding {
            // Once for the words, once more for the field.
            if query.isEmpty {
                finding = false
                if page == .sessions { frontTalk?.wantsKeys += 1 } else { takeKeys() }
            } else { query = "" }
            return true
        }
        if listening { cancelVoice(); return true }
        if page == .resume {
            if resume.query.isEmpty { leaveResume() } else { resume.query = "" }
            return true
        }
        if page == .start, start.typing, start.folders.count > 0 { start.typing = false; return true }
        if page == .start, !order.isEmpty { leaveStart(); return true }
        guard let talk = frontTalk else { return false }
        if isReviewing { closeReview(); return true }
        if let ask = talk.ask, ask.isYesNo {
            if cuts(talk) { enlarge(talk.id) } else { answer(talk, .deny(words: nil)) }
            return true
        }
        // On Claude's own screen the key is Claude's, and a pane with no box shows no button to stop with.
        if talk.working, !talk.session.terminal, !isGlance(talk.id) || Panes.hasBox(size(of: talk.id)) { stop(talk.id); return true }
        return false
    }

    /// Its question is not all there to read, so no key may answer it.
    private func cuts(_ talk: Talk) -> Bool { isGlance(talk.id) && talk.whole != talk.ask?.id }

    private func agree() -> Bool {
        guard !listening, let talk = frontTalk, let ask = talk.ask else { return false }
        if cuts(talk) { enlarge(talk.id); return true }
        if ask.isYesNo { answer(talk, .allow); return true }
        guard talk.current?.several == true else { return false }
        next(in: talk)
        return true
    }
}

extension Ask {
    var isYesNo: Bool { if case .questions = self { false } else { true } }
}

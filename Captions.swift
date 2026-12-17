import Foundation

struct Captions {
    struct Segment {
        var index: Int?
        var words: [String] = []
        var speakers: [Speaker?] = []
    }
    var recent: [Segment] = []
    var current = Segment()
    var isEmpty: Bool { recent.isEmpty && current.words.isEmpty && draft.isEmpty }
    private(set) var draft: [String] = []
    private var history: [String] = []
    private var previous: [String] = []
    private var shown = 0
    var transcript: String { (history + [previous.joined(separator: " ")]).filter { !$0.isEmpty }.joined(separator: "\n") }

    mutating func update(_ text: String, final: Bool, index: Int? = nil, speakers: [Speaker?] = []) {
        if speakers.contains(where: { $0 != nil }) { current.speakers = speakers }
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        if words.isEmpty { if final { finish() }; return }
        // Track the reading position through insertions and deletions, never repaint the words before it.
        let old = previous.map(key), new = words.map(key)
        for change in new.difference(from: old) {
            switch change {
            case .remove(let i, _, _) where i < shown: shown -= 1
            case .insert(let i, _, _) where i < shown: shown += 1
            default: break
            }
        }
        let agreed = zip(old, new).prefix(while: ==).count
        let end = final ? words.count : max(shown, min(agreed, words.count - 2))
        current.words.append(contentsOf: words[shown..<end])
        shown = end
        previous = words
        draft = Array(words.dropFirst(end).prefix(3))
        if final {
            current.index = index
            recent.append(current)
            if recent.count > 40 { recent.removeFirst() }
            current = Segment()
            history.append(text)
            previous = []
            shown = 0
        }
    }

    private func key(_ word: String) -> String { word.lowercased().trimmingCharacters(in: .punctuationCharacters) }

    mutating func finish() {
        if !previous.isEmpty { update(previous.joined(separator: " "), final: true) }
    }
}

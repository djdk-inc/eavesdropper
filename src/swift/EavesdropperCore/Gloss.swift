import Foundation

public let unsureBelow: Float = 0.5

public struct WordToken: Sendable {
    public var bytes: [UInt8]
    public var probability: Float

    public init(bytes: [UInt8], probability: Float) {
        self.bytes = bytes
        self.probability = probability
    }
}

public func wordKey(_ word: String) -> String {
    word.trimmingCharacters(in: .punctuationCharacters.union(.symbols).union(.whitespacesAndNewlines)).lowercased()
}

public func unsureWords(_ tokens: [WordToken], below: Float = unsureBelow) -> [String] {
    var words = [(bytes: [UInt8], probability: Float)]()
    for token in tokens {
        let spoken = !wordKey(String(decoding: token.bytes, as: UTF8.self)).isEmpty
        if words.isEmpty || token.bytes.first == 0x20 {
            words.append((token.bytes, spoken ? token.probability : 1))
        } else {
            words[words.count - 1].bytes += token.bytes
            if spoken { words[words.count - 1].probability = min(words[words.count - 1].probability, token.probability) }
        }
    }
    return words.compactMap { word in
        let key = wordKey(String(decoding: word.bytes, as: UTF8.self))
        return word.probability < below && !key.isEmpty ? key : nil
    }
}

public enum GlossTarget: String, CaseIterable, Sendable {
    case english, korean
}

public struct GlossWord: Equatable, Sendable {
    public var text: String
    public var key: String
    public var foreign: Bool
    public var unsure: Bool
}

public func hasHangul(_ text: String) -> Bool {
    text.unicodeScalars.contains { (0xAC00...0xD7A3).contains($0.value) || (0x1100...0x11FF).contains($0.value) || (0x3130...0x318F).contains($0.value) }
}

public func hasLatin(_ text: String) -> Bool {
    text.unicodeScalars.contains { (65...90).contains($0.value) || (97...122).contains($0.value) }
}

public func isForeign(_ key: String, target: GlossTarget) -> Bool {
    switch target {
    case .english: hasHangul(key)
    case .korean: hasLatin(key) && !hasHangul(key)
    }
}

public func glossWords(_ line: TranscriptLine, target: GlossTarget?) -> [GlossWord] {
    let flagged = Set((line.unsure ?? []).map(wordKey))
    return line.text.split(whereSeparator: \.isWhitespace).map { piece in
        let text = String(piece), key = wordKey(text)
        return GlossWord(text: text, key: key, foreign: target.map { isForeign(key, target: $0) } ?? false, unsure: flagged.contains(key))
    }
}

public func glossKeys(_ transcript: [TranscriptLine], target: GlossTarget) -> [String] {
    var seen = Set<String>()
    return transcript.flatMap { glossWords($0, target: target) }.compactMap { word in
        word.foreign && seen.insert(word.key).inserted ? word.key : nil
    }
}

public func foreignWords(_ line: TranscriptLine, target: GlossTarget) -> [GlossWord] {
    glossWords(line, target: target).filter(\.foreign)
}

public func alignGlosses(_ output: String, words: [String], longest: Int = 4) -> [String] {
    var entries = output.split(whereSeparator: \.isNewline).compactMap { raw -> (number: Int?, key: String, meaning: String)? in
        var line = raw.trimmingCharacters(in: CharacterSet(charactersIn: "-*\u{2022} \t"))
        var number: Int?
        let digits = line.prefix(while: \.isNumber)
        if !digits.isEmpty, let mark = line.dropFirst(digits.count).first, mark == "." || mark == ")" {
            number = Int(digits)
            line = String(line.dropFirst(digits.count + 1)).trimmingCharacters(in: .whitespaces)
        }
        guard let split = [" = ", "=", " - ", " \u{2013} ", " \u{2014} ", ": "].lazy.compactMap({ line.range(of: $0) }).first else { return nil }
        return (number, wordKey(String(line[..<split.lowerBound])), String(line[split.upperBound...]).trimmingCharacters(in: .whitespaces))
    }
    let grammar = ["particle", "ending", "suffix", "marker", "none", "n/a", "grammatical", "pronoun", "noun", "verb", "adjective", "adverb", "phrase", "imperative", "tense", "conjunction", "honorific"]
    return words.enumerated().map { index, word in
        guard let found = entries.firstIndex(where: { $0.number == index + 1 }) ?? entries.firstIndex(where: { $0.number == nil && $0.key == word }) else { return "" }
        let whole = entries.remove(at: found).meaning
        let cut = whole.components(separatedBy: " - ")[0]
        let meaning = String(cut.prefix { $0 != "." && $0 != ";" && $0 != "(" }).trimmingCharacters(in: .whitespaces)
        let kept = meaning.split(separator: " ").prefix(longest).joined(separator: " ")
        let filler: Set = ["it", "in", "on", "at", "of", "to", "and", "the", "a", "an", "ah", "oh", "uh", "um", "hmm"]
        let isGrammar = filler.contains(kept.lowercased()) || kept.lowercased().split(whereSeparator: { !$0.isLetter }).contains { grammar.contains(String($0)) }
        return wordKey(kept) == word || isGrammar || !kept.contains(where: \.isLetter) ? "" : kept
    }
}

import EavesdropperCore
import FoundationModels
import SwiftUI
import Translation

func glossEnabled() -> Bool {
    Bundle.main.object(forInfoDictionaryKey: "EavesdropperGloss") as? Bool ?? false
}

enum GlossChoice: String, CaseIterable {
    case english, korean, off

    var label: String {
        switch self {
        case .english: "English"
        case .korean: "한국어"
        case .off: "Off"
        }
    }

    var target: GlossTarget? {
        switch self {
        case .english: .english
        case .korean: .korean
        case .off: nil
        }
    }
}

func glossLanguages(_ target: GlossTarget) -> (from: Locale.Language, to: Locale.Language) {
    let korean = Locale.Language(identifier: "ko"), english = Locale.Language(identifier: "en")
    return target == .english ? (korean, english) : (english, korean)
}

func glossPackInstalled(_ target: GlossTarget) async -> Bool {
    let languages = glossLanguages(target)
    return await LanguageAvailability().status(from: languages.from, to: languages.to) == .installed
}

func translateWords(_ words: [String], target: GlossTarget, each: @MainActor (String, String) -> Void) async {
    let languages = glossLanguages(target)
    let session = TranslationSession(installedSource: languages.from, target: languages.to)
    let requests = words.map { TranslationSession.Request(sourceText: $0, clientIdentifier: $0) }
    do {
        for try await response in session.translate(batch: requests) {
            let same = wordKey(response.targetText) == wordKey(response.sourceText)
            await each(response.sourceText, same ? "" : response.targetText)
        }
    } catch {
        return
    }
}

func cacheFile(_ name: String) -> URL? {
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
        .appendingPathComponent("Eavesdropper/\(name)")
}

func loadCache<T: Decodable>(_ name: String) -> T? {
    cacheFile(name).flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(T.self, from: $0) }
}

func saveCache<T: Encodable>(_ value: T, _ name: String) {
    guard let file = cacheFile(name), let data = try? JSONEncoder().encode(value) else { return }
    try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? data.write(to: file, options: .atomic)
}

func lineGlossKey(_ line: TranscriptLine, _ target: GlossTarget) -> String {
    "\(target.rawValue):\(line.text)"
}

func lineGlossModelReady() -> Bool {
    if case .available = SystemLanguageModel.default.availability { return SystemLanguageModel.default.supportsLocale(Locale(identifier: "ko")) }
    return false
}

func translateLine(_ text: String, with session: TranslationSession) async -> String {
    (try? await session.translate(text).targetText) ?? ""
}

func alignLine(_ line: TranscriptLine, translation: String, target: GlossTarget) async -> [String]? {
    let words = foreignWords(line, target: target).map(\.key)
    let reader = target == .english ? "an English" : "a Korean"
    let instructions = """
    You help \(reader) reader understand a sentence word by word. The translation is given. For each numbered word, \
    write the English word or two that it stands for in this sentence, copied from the translation where you can, in \
    the form the sentence uses. Never write a part of speech or a grammar term. For a particle, an ending, a filler \
    or a connective write a single dash as the meaning. Output exactly one line per word, in order: \
    number. word = meaning
    """
    let listed = words.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
    let prompt = "Sentence: \(line.text)\nTranslation: \(translation)\nWords:\n\(listed)"
    for _ in 0..<2 {
        if let answer = try? await LanguageModelSession(instructions: instructions).respond(to: prompt).content {
            return alignGlosses(answer, words: words)
        }
    }
    return nil
}

struct FlowLayout: Layout {
    var spacing: CGFloat = 5
    var lineSpacing: CGFloat = 2

    private func rows(_ width: CGFloat, _ subviews: Subviews) -> [[(index: Int, size: CGSize)]] {
        var rows = [[(index: Int, size: CGSize)]]()
        var used: CGFloat = 0
        for (index, subview) in subviews.enumerated() {
            let size = subview.sizeThatFits(.unspecified)
            if rows.isEmpty || (used + size.width > width && used > 0) {
                rows.append([])
                used = 0
            }
            rows[rows.count - 1].append((index, size))
            used += size.width + spacing
        }
        return rows
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let laid = rows(width, subviews)
        let height = laid.reduce(CGFloat(0)) { $0 + ($1.map(\.size.height).max() ?? 0) } + lineSpacing * CGFloat(max(0, laid.count - 1))
        let widest = laid.map { $0.reduce(CGFloat(0)) { $0 + $1.size.width } + spacing * CGFloat(max(0, $0.count - 1)) }.max() ?? 0
        return CGSize(width: proposal.width == nil ? widest : min(widest, width), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(bounds.width, subviews) {
            var x = bounds.minX
            for item in row {
                subviews[item.index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(item.size))
                x += item.size.width + spacing
            }
            y += (row.map(\.size.height).max() ?? 0) + lineSpacing
        }
    }
}

struct WordCell: View {
    let word: GlossWord
    let gloss: String?
    let showGloss: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showGloss {
                Text(gloss ?? " ").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            Text(word.text).underline(word.unsure, pattern: .dot, color: .orange)
        }
    }
}

struct TranscriptRow: View {
    let line: TranscriptLine
    let target: GlossTarget?
    let glosses: [String: String]
    let lineGloss: [String]?

    private func glossText(_ words: [GlossWord]) -> [String?] {
        var foreign = 0
        return words.map { word in
            guard word.foreign else { return nil }
            defer { foreign += 1 }
            if let lineGloss, foreign < lineGloss.count { return lineGloss[foreign] }
            return glosses["\(target?.rawValue ?? ""):\(word.key)"]
        }
    }

    var body: some View {
        let words = glossWords(line, target: target)
        let annotated = words.contains { $0.foreign || $0.unsure }
        let glossed = words.contains(where: \.foreign)
        let texts = glossText(words)
        HStack(alignment: .top, spacing: 8) {
            Text(transcriptStamp(line)).font(.body.monospaced()).foregroundStyle(.secondary).padding(.top, annotated && glossed ? 13 : 0)
            if annotated {
                FlowLayout {
                    ForEach(Array(words.enumerated()), id: \.offset) { index, word in
                        WordCell(word: word, gloss: texts[index], showGloss: glossed)
                    }
                }
            } else {
                Text(line.text)
            }
        }
    }
}

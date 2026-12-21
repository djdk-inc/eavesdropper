import Foundation

public let whisperRate = 16_000.0

public struct SpeechChunk: Equatable, Sendable {
    public var start: Int
    public var end: Int

    public init(start: Int, end: Int) {
        self.start = start
        self.end = end
    }
}

public func speechChunks(_ samples: [Float], maxSeconds: Double = 28, gapSeconds: Double = 0.5, padSeconds: Double = 0.2) -> [SpeechChunk] {
    let frame = Int(whisperRate / 50)
    let count = samples.count / frame
    guard count > 0 else { return [] }
    var energy = [Float](repeating: 0, count: count)
    for index in 0..<count {
        var sum: Float = 0
        for sample in samples[index * frame..<(index + 1) * frame] { sum += sample * sample }
        energy[index] = (sum / Float(frame)).squareRoot()
    }
    let sorted = energy.sorted()
    let threshold = max(0.003, sorted[Int(Double(count - 1) * 0.9)] * 0.08)
    let gap = Int(gapSeconds * 50), pad = Int(padSeconds * 50), longest = Int(maxSeconds * 50)
    var spans = [(Int, Int)]()
    var begin: Int?
    var last = 0
    for (index, level) in energy.enumerated() where level > threshold {
        if let open = begin, index - last > gap {
            spans.append((open, last))
            begin = nil
        }
        if begin == nil { begin = index }
        last = index
    }
    if let open = begin { spans.append((open, last)) }
    var chunks = [SpeechChunk]()
    for (open, close) in spans {
        var from = max(0, open - pad)
        let to = min(count, close + pad + 1)
        while to - from > longest {
            let window = (from + longest - 300)..<(from + longest)
            let cut = window.min { energy[$0] < energy[$1] } ?? from + longest
            chunks.append(SpeechChunk(start: from * frame, end: cut * frame))
            from = cut
        }
        if to - from >= 15 { chunks.append(SpeechChunk(start: from * frame, end: to * frame)) }
    }
    return chunks
}

public func speechWindows(_ chunks: [SpeechChunk], maxSeconds: Double = 28) -> [SpeechChunk] {
    let longest = Int(maxSeconds * whisperRate)
    var windows = [SpeechChunk]()
    for chunk in chunks {
        if let last = windows.last, chunk.end - last.start <= longest {
            windows[windows.count - 1].end = chunk.end
        } else {
            windows.append(chunk)
        }
    }
    return windows
}

public func uncovered(_ chunks: [SpeechChunk], by lines: [TranscriptLine], minSeconds: Double = 0.8, share: Double = 0.3) -> [SpeechChunk] {
    chunks.filter { chunk in
        let from = Double(chunk.start) / whisperRate, to = Double(chunk.end) / whisperRate
        guard to - from >= minSeconds else { return false }
        let covered = lines.reduce(0.0) { total, line in
            total + max(0, min(to, line.end ?? line.start) - max(from, line.start))
        }
        return covered < (to - from) * share
    }
}

public func dropLoops(_ lines: [TranscriptLine], minLength: Int = 8, repeats: Int = 3) -> [TranscriptLine] {
    var seen = [String: Int]()
    for line in lines where line.text.count >= minLength { seen[line.text, default: 0] += 1 }
    return lines.filter { line in line.text.count < minLength || seen[line.text, default: 0] < repeats }
}

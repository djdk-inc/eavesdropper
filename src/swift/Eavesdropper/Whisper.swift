import AVFoundation
import whisper
import EavesdropperCore

func whisperModelURL() -> URL? {
    let folder = Bundle.main.resourceURL?.appendingPathComponent("WhisperModel")
    let names = (try? FileManager.default.contentsOfDirectory(atPath: folder?.path ?? "")) ?? []
    return names.first { $0.hasSuffix(".bin") }.flatMap { folder?.appendingPathComponent($0) }
}

func whisperThreads() -> Int32 {
    var cores: Int32 = 0
    var size = MemoryLayout<Int32>.size
    sysctlbyname("hw.perflevel0.physicalcpu", &cores, &size, nil, 0)
    return max(2, cores - 2)
}

func whisperPrompt() -> String {
    Bundle.main.object(forInfoDictionaryKey: "EavesdropperWhisperPrompt") as? String ?? ""
}

func whisperLanguages() -> [String] {
    Bundle.main.object(forInfoDictionaryKey: "EavesdropperWhisperLanguages") as? [String] ?? ["en"]
}

func loadSamples(_ file: URL) throws -> [Float] {
    let source = try AVAudioFile(forReading: file)
    guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: whisperRate, channels: 1, interleaved: false),
          let converter = AVAudioConverter(from: source.processingFormat, to: format) else { return [] }
    var samples = [Float]()
    let input = AVAudioPCMBuffer(pcmFormat: source.processingFormat, frameCapacity: 1 << 16)!
    let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1 << 16)!
    var finished = false
    while !finished {
        output.frameLength = 0
        var failure: NSError?
        let status = converter.convert(to: output, error: &failure) { _, state in
            do {
                try source.read(into: input)
            } catch {
                state.pointee = .endOfStream
                return nil
            }
            if input.frameLength == 0 {
                state.pointee = .endOfStream
                return nil
            }
            state.pointee = .haveData
            return input
        }
        if let failure { throw failure }
        if let data = output.floatChannelData, output.frameLength > 0 {
            samples.append(contentsOf: UnsafeBufferPointer(start: data[0], count: Int(output.frameLength)))
        }
        finished = status == .endOfStream || status == .error
    }
    return samples
}

actor WhisperEngine {
    static let shared = WhisperEngine()
    private var context: OpaquePointer?

    private func load(_ model: URL) throws -> OpaquePointer {
        if let context { return context }
        var params = whisper_context_default_params()
        params.use_gpu = true
        params.flash_attn = false
        params.dtw_token_timestamps = true
        params.dtw_aheads_preset = WHISPER_AHEADS_LARGE_V3_TURBO
        guard let loaded = whisper_init_from_file_with_params(model.path, params) else {
            throw NSError(domain: "Whisper", code: 1, userInfo: [NSLocalizedDescriptionKey: "cannot load \(model.lastPathComponent)"])
        }
        context = loaded
        return loaded
    }

    func transcribe(_ file: URL, speaker: String, model: URL) throws -> [TranscriptLine] {
        let ctx = try load(model)
        let samples = try loadSamples(file)
        let prompt = whisperPrompt()
        let chunks = speechChunks(samples)
        var lines = [TranscriptLine]()
        for window in speechWindows(chunks) {
            let piece = Array(samples[window.start..<window.end])
            lines += try decode(ctx, piece, offset: Double(window.start) / whisperRate, speaker: speaker, prompt: prompt)
        }
        for chunk in uncovered(chunks, by: lines) {
            let piece = Array(samples[chunk.start..<chunk.end])
            lines += try decode(ctx, piece, offset: Double(chunk.start) / whisperRate, speaker: speaker, prompt: prompt, minConfidence: 0.6)
        }
        return dropLoops(snapToSpeech(lines, chunks: chunks).sorted { $0.start < $1.start })
    }

    private func spokenSpan(_ ctx: OpaquePointer, _ segment: Int32) -> (Int64, Int64) {
        let from = whisper_full_get_segment_t0(ctx, segment), to = whisper_full_get_segment_t1(ctx, segment)
        let eot = whisper_token_eot(ctx)
        let times = (0..<whisper_full_n_tokens(ctx, segment)).compactMap { token -> (Int64, Int64)? in
            let data = whisper_full_get_token_data(ctx, segment, token)
            return data.id < eot ? (data.t_dtw >= 0 ? data.t_dtw : data.t0, data.t1) : nil
        }
        guard let first = times.first, let last = times.last else { return (from, to) }
        return (min(max(first.0, from), to), max(min(last.1, to), min(max(first.0, from), to)))
    }

    private func confidence(_ ctx: OpaquePointer, _ segment: Int32) -> Float {
        let eot = whisper_token_eot(ctx)
        var total: Float = 0
        var count: Float = 0
        for token in 0..<whisper_full_n_tokens(ctx, segment) where whisper_full_get_token_id(ctx, segment, token) < eot {
            total += whisper_full_get_token_p(ctx, segment, token)
            count += 1
        }
        return count > 0 ? total / count : 0
    }

    private func unsure(_ ctx: OpaquePointer, _ segment: Int32) -> [String] {
        let eot = whisper_token_eot(ctx)
        let tokens = (0..<whisper_full_n_tokens(ctx, segment)).compactMap { token -> WordToken? in
            guard whisper_full_get_token_id(ctx, segment, token) < eot, let raw = whisper_full_get_token_text(ctx, segment, token) else { return nil }
            return WordToken(bytes: Array(UnsafeBufferPointer(start: UnsafeRawPointer(raw).assumingMemoryBound(to: UInt8.self), count: strlen(raw))), probability: whisper_full_get_token_p(ctx, segment, token))
        }
        return unsureWords(tokens)
    }

    private func decode(_ ctx: OpaquePointer, _ piece: [Float], offset: Double, speaker: String, prompt: String, minConfidence: Float = 0.35) throws -> [TranscriptLine] {
        let plain = try decodeOnce(ctx, piece, offset: offset, speaker: speaker, prompt: "", minConfidence: minConfidence)
        guard whisperLanguages().contains(plain.language) else {
            return try decodeOnce(ctx, piece, offset: offset, speaker: speaker, prompt: "", minConfidence: minConfidence, language: "en").lines
        }
        guard plain.language == "ko", !prompt.isEmpty else { return plain.lines }
        let prompted = try decodeOnce(ctx, piece, offset: offset, speaker: speaker, prompt: prompt, minConfidence: minConfidence)
        return prompted.lines.isEmpty ? plain.lines : prompted.lines
    }

    private func decodeOnce(_ ctx: OpaquePointer, _ piece: [Float], offset: Double, speaker: String, prompt: String, minConfidence: Float, language forced: String = "auto") throws -> (lines: [TranscriptLine], language: String) {
        var params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
        params.n_threads = whisperThreads()
        params.print_progress = false
        params.print_realtime = false
        params.print_special = false
        params.print_timestamps = false
        params.translate = false
        params.no_context = true
        params.single_segment = false
        params.no_speech_thold = 0.6
        params.suppress_blank = true
        params.token_timestamps = true
        let status: Int32 = forced.withCString { language in
            prompt.withCString { initial in
                params.language = language
                params.initial_prompt = initial
                return piece.withUnsafeBufferPointer { whisper_full(ctx, params, $0.baseAddress, Int32($0.count)) }
            }
        }
        guard status == 0 else {
            throw NSError(domain: "Whisper", code: Int(status), userInfo: [NSLocalizedDescriptionKey: "whisper_full failed (\(status))"])
        }
        var lines = [TranscriptLine]()
        for index in 0..<whisper_full_n_segments(ctx) {
            guard whisper_full_get_segment_no_speech_prob(ctx, index) < 0.6, let raw = whisper_full_get_segment_text(ctx, index) else { continue }
            let text = String(cString: raw).replacingOccurrences(of: "\u{FFFD}", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty || isSoundEffect(text) || confidence(ctx, index) < minConfidence { continue }
            let (first, last) = spokenSpan(ctx, index)
            let start = offset + Double(first) / 100
            let end = offset + Double(last) / 100
            let flagged = unsure(ctx, index)
            lines.append(TranscriptLine(start: start, end: end, speaker: speaker, text: text, unsure: flagged.isEmpty ? nil : flagged))
        }
        return (lines, String(cString: whisper_lang_str(whisper_full_lang_id(ctx))))
    }
}

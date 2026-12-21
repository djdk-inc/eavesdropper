import AVFoundation
import EavesdropperCore
import Speech

func transcribeApple(_ file: URL, speaker: String) async throws -> [TranscriptLine] {
    guard FileManager.default.fileExists(atPath: file.path) else { return [] }
    let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale.current) ?? Locale(identifier: "en-US")
    let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
    if let install = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
        log("downloading speech model for \(locale.identifier)")
        try await install.downloadAndInstall()
    }

    let analyzer = SpeechAnalyzer(modules: [transcriber])
    let collect = Task {
        var lines = [TranscriptLine]()
        for try await result in transcriber.results where result.isFinal {
            let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { lines.append(TranscriptLine(start: result.range.start.seconds, end: result.range.end.seconds, speaker: speaker, text: text)) }
        }
        return lines
    }
    let audio = try AVAudioFile(forReading: file)
    if let end = try await analyzer.analyzeSequence(from: audio) {
        try await analyzer.finalizeAndFinish(through: end)
    } else {
        await analyzer.cancelAndFinishNow()
    }
    return try await collect.value
}

func transcribe(_ file: URL, speaker: String) async throws -> [TranscriptLine] {
    guard FileManager.default.fileExists(atPath: file.path) else { return [] }
    guard let model = whisperModelURL() else {
        log("whisper model missing; using Apple speech")
        return try await transcribeApple(file, speaker: speaker)
    }
    return try await WhisperEngine.shared.transcribe(file, speaker: speaker, model: model)
}

func transcribeIsolated(_ file: URL, speaker: String, speakers: Bool) async throws -> [TranscriptLine] {
    guard FileManager.default.fileExists(atPath: file.path) else { return [] }
    guard let binary = Bundle.main.executableURL else { throw NSError(domain: "Transcribe", code: 1) }
    let process = Process()
    process.executableURL = binary
    process.arguments = ["--transcribe", file.path, "--json", "--as", speaker] + (speakers ? ["--speakers"] : [])
    process.environment = ProcessInfo.processInfo.environment.merging(["EAVESDROPPER_OWN_PERMISSIONS": "1"]) { $1 }
    let output = Pipe()
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    try process.run()
    let data = try await Task.detached { output.fileHandleForReading.readDataToEndOfFile() }.value
    process.waitUntilExit()
    let marker = "EAVESDROPPER_JSON "
    guard let line = String(decoding: data, as: UTF8.self).split(separator: "\n").first(where: { $0.hasPrefix(marker) }) else {
        throw NSError(domain: "Transcribe", code: Int(process.terminationStatus), userInfo: [NSLocalizedDescriptionKey: "transcription child exited \(process.terminationStatus) with no result"])
    }
    return try JSONDecoder().decode([TranscriptLine].self, from: Data(line.dropFirst(marker.count).utf8))
}

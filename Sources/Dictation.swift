import AVFoundation
import Speech

enum Dictation {
    static func transcribe(_ file: URL, locale: Locale) async throws -> String {
        guard #available(macOS 26,*),
              let installed = await DictationTranscriber.installedLocales.first(where: {
                  $0.language.languageCode == locale.language.languageCode &&
                  ($0.region == locale.region || locale.region == nil)
              }) else { throw Problem("No installed local dictation model for this language.") }
        let module = DictationTranscriber(locale:installed, preset:.longDictation)
        let analyzer = SpeechAnalyzer(modules:[module])
        let audio = try AVAudioFile(forReading:file)
        guard Double(audio.length) / audio.processingFormat.sampleRate <= 45 else {
            throw Problem("Choose an audio clip of 45 seconds or less.")
        }
        let results = Task {
            var words = ""
            for try await result in module.results where result.isFinal {
                words += String(result.text.characters)
            }
            return words.trimmingCharacters(in:.whitespacesAndNewlines)
        }
        defer { results.cancel() }
        _ = try await analyzer.analyzeSequence(from:audio)
        try await analyzer.finalizeAndFinishThroughEndOfInput()
        let transcript = try await results.value
        guard !transcript.isEmpty else { throw Problem("No speech was recognized.") }
        return transcript
    }
}

import AVFoundation
import Speech

enum Dictation {
    static func matching(_ locale:Locale, in choices:[Locale]) -> Locale? {
        let compatible = choices.filter {
            $0.language.languageCode == locale.language.languageCode &&
            $0.language.script == locale.language.script
        }
        let standard = ["zh":"CN","en":"US"][locale.language.languageCode?.identifier ?? ""]
        return compatible.first(where:{ $0.region == locale.region }) ??
            compatible.first(where:{ $0.region?.identifier == standard }) ?? compatible.first
    }

    @available(macOS 26,*)
    static func installed(for locale:Locale) async -> Locale? {
        matching(locale,in:await DictationTranscriber.installedLocales)
    }

    @available(macOS 26,*)
    static func prepare(_ locale:Locale) async throws -> Locale {
        guard let language=await installed(for:locale) else {
            throw Problem("No local speech model for this language. Choose an installed language in Settings.")
        }
        try Task.checkCancellation()
        // Only reserve the existing on-device asset. Never request a download.
        do { _ = try await AssetInventory.reserve(locale:language) }
        catch { throw Problem("Could not reserve local speech recognition for \(language.identifier). Try another voice language in Settings.") }
        try Task.checkCancellation()
        return language
    }

    static func transcribe(_ file: URL, locale: Locale) async throws -> String {
        guard #available(macOS 26,*) else { throw Problem("Local file dictation needs macOS 26.") }
        let installed = try await prepare(locale)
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

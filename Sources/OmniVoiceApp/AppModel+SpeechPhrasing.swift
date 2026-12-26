import Foundation
import OmniVoiceCore

extension AppModel {
    func preservePhrasing(_ text: String, samples: [Float], transcript: TranscribeResult) async -> String {
        let mode = preferences.nextGenVoice.speechPhrasing
        guard mode != .off, !Task.isCancelled else { return text }
        let provider = mode == .astra ? preferences.textLLMConfiguration(for: TextLLMProviderKind.openAI) : nil
        let result = await AudioPunctuation.format(
            text, samples: samples, words: transcript.timingWords, mode: mode, provider: provider
        )
        return preferences.nextGenVoice.speechPhrasing == mode ? result : text
    }
}

import Foundation
import Speech
import AVFoundation

struct ScriptChunk: Identifiable {
    let id: Int
    let text: String
    let range: Range<Int>
}

/// Holds the script and the reader's position in it, and moves that position
/// to wherever the spoken words match.
final class Teleprompter: ObservableObject {
    @Published var script: String {
        didSet {
            UserDefaults.standard.set(script, forKey: "script")
            rebuild()
        }
    }
    @Published private(set) var chunks: [ScriptChunk] = []
    @Published var position = 0

    private var words: [String] = []

    init() {
        script = UserDefaults.standard.string(forKey: "script") ?? Teleprompter.sample
        rebuild()
    }

    static let sample = """
    Welcome to Field Camera. Paste or import your own script with the Script button. \
    When Listen is on, this text follows your voice. Pause and it waits. \
    Skip ahead and it finds you. Tap any line to jump there.
    """

    var currentChunk: Int {
        chunks.firstIndex { $0.range.contains(position) } ?? max(0, chunks.count - 1)
    }

    static func normalize(_ text: String) -> [String] {
        text.lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .map { String($0.filter { $0.isLetter || $0.isNumber }) }
            .filter { !$0.isEmpty }
    }

    func restart() { position = 0 }

    private func rebuild() {
        var newWords: [String] = []
        var newChunks: [ScriptChunk] = []
        var display: [String] = []
        var chunkStart = 0

        func closeChunk() {
            guard !display.isEmpty else { return }
            newChunks.append(ScriptChunk(id: newChunks.count, text: display.joined(separator: " "),
                                         range: chunkStart..<newWords.count))
            display = []
            chunkStart = newWords.count
        }

        for line in script.components(separatedBy: .newlines) {
            for token in line.split(whereSeparator: { $0.isWhitespace }).map(String.init) {
                let clean = token.lowercased().filter { $0.isLetter || $0.isNumber }
                if clean.isEmpty {
                    // Punctuation on its own: show it, but it is not a spoken word.
                    if display.isEmpty { display.append(token) } else { display[display.count - 1] += " " + token }
                    continue
                }
                display.append(token)
                newWords.append(clean)
                let count = newWords.count - chunkStart
                let endsSentence = token.hasSuffix(".") || token.hasSuffix("?") || token.hasSuffix("!")
                if count >= 9 || (endsSentence && count >= 4) { closeChunk() }
            }
            closeChunk()
        }
        words = newWords
        chunks = newChunks
        position = min(position, words.count)
    }

    /// Updates the position from the most recent recognised words.
    func hear(_ spoken: [String]) {
        guard !words.isEmpty, let last = spoken.last else { return }
        let tail = Array(spoken.suffix(4))
        let low = max(0, position - 25)
        let high = min(words.count, position + 60)
        guard low < high else { return }

        var bestIndex: Int?
        var bestScore = 0
        var bestDistance = Int.max
        for j in low..<high where words[j] == last {
            var score = 1
            var k = 1
            while k < tail.count, j - k >= 0, words[j - k] == tail[tail.count - 1 - k] {
                score += 1
                k += 1
            }
            let target = j + 1
            // One matching word is only trusted when it is the very next word.
            // Going backwards needs a longer match so common words don't cause jumps.
            let needed: Int
            if target == position + 1 { needed = 1 }
            else if target > position { needed = 2 }
            else { needed = 3 }
            guard score >= needed else { continue }
            let distance = abs(target - position)
            if score > bestScore || (score == bestScore && distance < bestDistance) {
                bestIndex = target
                bestScore = score
                bestDistance = distance
            }
        }
        if let bestIndex, bestIndex != position { position = bestIndex }
    }
}

/// Streams microphone audio from the capture session into on-device speech
/// recognition and reports the words heard so far.
final class SpeechFollower: NSObject, ObservableObject {
    @Published var isListening = false
    @Published var heard = ""
    @Published var problem: String?

    /// Normalised words of the current utterance. Called on the main queue.
    var onWords: (([String]) -> Void)?

    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private let lock = NSLock()
    private var wanted = false
    private var generation = 0

    func toggle() {
        if wanted { stop() } else { start() }
    }

    func start() {
        SFSpeechRecognizer.requestAuthorization { status in
            DispatchQueue.main.async {
                guard status == .authorized else {
                    self.problem = "Speech recognition is off. Turn it on in Settings > Field Camera."
                    return
                }
                self.wanted = true
                self.begin()
            }
        }
    }

    func stop() {
        wanted = false
        generation += 1
        endRequest()
        task?.cancel()
        task = nil
        isListening = false
    }

    /// Feed audio from the capture session. Safe to call from any queue.
    func append(_ buffer: CMSampleBuffer) {
        lock.lock()
        let current = request
        lock.unlock()
        current?.appendAudioSampleBuffer(buffer)
    }

    private func endRequest() {
        lock.lock()
        let current = request
        request = nil
        lock.unlock()
        current?.endAudio()
    }

    private func begin() {
        guard wanted else { return }
        guard let recognizer, recognizer.isAvailable else {
            problem = "Speech recognition is not available right now."
            isListening = false
            return
        }
        let newRequest = SFSpeechAudioBufferRecognitionRequest()
        newRequest.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition { newRequest.requiresOnDeviceRecognition = true }
        generation += 1
        let mine = generation
        lock.lock()
        request = newRequest
        lock.unlock()
        task = recognizer.recognitionTask(with: newRequest) { [weak self] result, error in
            DispatchQueue.main.async {
                guard let self, self.generation == mine else { return }
                if let result {
                    let text = result.bestTranscription.formattedString
                    self.heard = text
                    self.onWords?(Teleprompter.normalize(text))
                }
                if error != nil || (result?.isFinal ?? false) {
                    // Recognition ends after long pauses; start a fresh pass.
                    self.generation += 1
                    self.endRequest()
                    self.task = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.begin() }
                }
            }
        }
        isListening = true
        problem = nil
    }
}

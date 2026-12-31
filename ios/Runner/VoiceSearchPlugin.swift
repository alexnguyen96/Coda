import AVFoundation
import Flutter
import Speech

/// Turns what the person says into the words to search for, with the
/// system's speech recognition. The app shows the page: `heard` tells it the
/// words so far, and `listen` answers with the last ones once the person
/// stops talking, or nil when nothing was heard or the page was closed.
final class VoiceSearchPlugin {
    /// How long to wait for the first word, and after the last one.
    private static let patience: TimeInterval = 6
    private static let pause: TimeInterval = 1.5

    private let channel: FlutterMethodChannel
    private var answer: FlutterResult?
    /// Tells a late callback that its turn is over.
    private var turn = 0
    private var engine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var silence: Timer?
    private var heard = ""

    init(messenger: FlutterBinaryMessenger) {
        channel = FlutterMethodChannel(name: "com.zarz.mornye/voice_search", binaryMessenger: messenger)
        channel.setMethodCallHandler { [weak self] call, result in
            guard let self else { return }
            switch call.method {
            case "listen":
                self.listen(result)
            case "stop":
                self.end(with: self.heard)
                result(nil)
            case "cancel":
                self.end(with: "")
                result(nil)
            default:
                result(FlutterMethodNotImplemented)
            }
        }
    }

    private func listen(_ result: @escaping FlutterResult) {
        guard answer == nil else {
            result(FlutterError(code: "failed", message: "Already listening", details: nil))
            return
        }
        turn += 1
        let turn = turn
        answer = result
        heard = ""
        SFSpeechRecognizer.requestAuthorization { status in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.turn == turn, self.answer != nil else { return }
                guard status == .authorized else {
                    self.fail("permission")
                    return
                }
                AVAudioSession.sharedInstance().requestRecordPermission { granted in
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.turn == turn, self.answer != nil else { return }
                        if granted { self.start(turn) } else { self.fail("permission") }
                    }
                }
            }
        }
    }

    private func start(_ turn: Int) {
        guard let recognizer = SFSpeechRecognizer(), recognizer.isAvailable else {
            fail("unavailable")
            return
        }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.taskHint = .search
        let engine = AVAudioEngine()
        // Whatever fails from here on, `close` lets the others play on.
        self.engine = engine
        self.request = request
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .measurement, options: [.duckOthers, .defaultToSpeaker])
            try session.setActive(true, options: .notifyOthersOnDeactivation)
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else {
                fail("failed")
                return
            }
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
                request.append(buffer)
            }
            engine.prepare()
            try engine.start()
        } catch {
            fail("failed")
            return
        }
        task = recognizer.recognitionTask(with: request) { result, error in
            let words = result?.bestTranscription.formattedString
            let last = result?.isFinal == true || error != nil
            DispatchQueue.main.async { [weak self] in
                guard let self, self.turn == turn, self.answer != nil else { return }
                if let words, !words.isEmpty, words != self.heard {
                    self.heard = words
                    self.channel.invokeMethod("heard", arguments: words)
                    self.wait(Self.pause)
                }
                if last { self.end(with: self.heard) }
            }
        }
        wait(Self.patience)
    }

    private func wait(_ seconds: TimeInterval) {
        silence?.invalidate()
        silence = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.end(with: self.heard)
        }
    }

    private func end(with words: String) {
        close()
        answer?(words.isEmpty ? nil : words)
        answer = nil
    }

    private func fail(_ code: String) {
        close()
        answer?(FlutterError(code: code, message: nil, details: nil))
        answer = nil
    }

    private func close() {
        silence?.invalidate()
        silence = nil
        if let engine {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
            // The player sets its own category again as it next plays.
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        engine = nil
        request?.endAudio()
        request = nil
        task?.cancel()
        task = nil
    }
}

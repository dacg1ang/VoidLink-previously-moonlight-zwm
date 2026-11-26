import AVFoundation
import Speech

final class RemoteSpeechCapture {
    enum Language: String, CaseIterable {
        case mandarin = "zh-CN"
        case cantonese = "yue-HK"

        var title: String {
            switch self {
            case .mandarin: return "普通话"
            case .cantonese: return "廣東話"
            }
        }

        func recognizer() -> SFSpeechRecognizer? {
            let supported = SFSpeechRecognizer.supportedLocales()
            // Some iOS releases expose Hong Kong Cantonese under zh-HK.
            let identifiers = self == .cantonese ? ["yue-HK", "zh-HK"] : [rawValue]
            let recognizers = identifiers.compactMap { identifier -> SFSpeechRecognizer? in
                let desired = Locale(identifier: identifier)
                let locale = supported.first {
                    $0.identifier.replacingOccurrences(of: "_", with: "-")
                        .caseInsensitiveCompare(identifier) == .orderedSame
                } ?? supported.first {
                    $0.languageCode == desired.languageCode && $0.regionCode == desired.regionCode
                }
                guard let locale = locale else { return nil }
                return SFSpeechRecognizer(locale: locale)
            }
            return recognizers.first { $0.supportsOnDeviceRecognition && $0.isAvailable }
                ?? recognizers.first { $0.supportsOnDeviceRecognition }
                ?? recognizers.first
        }
    }

    enum State {
        case idle, requestingPermission, recording, finishing
    }

    private(set) var state: State = .idle
    var onState: ((State) -> Void)?
    var onTranscript: ((String) -> Void)?
    var onMessage: ((String) -> Void)?

    private let session = AVAudioSession.sharedInstance()
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var engine: AVAudioEngine?
    private var hasTap = false
    private var audioSessionBeforeCapture: (category: AVAudioSession.Category, mode: AVAudioSession.Mode, options: AVAudioSession.CategoryOptions)?
    private var captureOptions: AVAudioSession.CategoryOptions = []
    private var deadline: DispatchWorkItem?
    private var operation = UUID()
    private var hasTranscript = false
    private var interruptionObserver: NSObjectProtocol?

    init() {
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: session, queue: .main
        ) { [weak self] note in
            guard let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  type == AVAudioSession.InterruptionType.began.rawValue,
                  let self = self, self.state == .recording || self.state == .finishing else { return }
            self.complete(message: "录音被中断，已保留当前识别结果。")
        }
    }

    deinit {
        if let observer = interruptionObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        reset()
    }

    func start(language: Language, canUseMicrophone: @escaping () -> Bool) {
        guard state == .idle else { return }
        guard canUseMicrophone() else {
            onMessage?("串流麦克风重定向已启用。关闭重定向并重新连接后可使用语音输入。")
            return
        }
        guard let recognizer = language.recognizer(), recognizer.supportsOnDeviceRecognition else {
            onMessage?("这台设备上的所选语言不支持设备端识别。可切换语言或使用系统键盘听写。")
            return
        }
        let currentOperation = operation
        setState(.requestingPermission)
        authorizeSpeech { [weak self] authorized in
            guard let self = self, self.operation == currentOperation else { return }
            guard authorized else {
                self.complete(message: "语音识别权限不可用。可在系统设置中检查 VoidLink 的权限。")
                return
            }
            self.session.requestRecordPermission { [weak self] allowed in
                DispatchQueue.main.async {
                    guard let self = self, self.operation == currentOperation else { return }
                    guard allowed else {
                        self.complete(message: "麦克风权限不可用。可在系统设置中检查 VoidLink 的权限。")
                        return
                    }
                    guard canUseMicrophone() else {
                        self.complete(message: "麦克风已由串流占用。")
                        return
                    }
                    guard recognizer.isAvailable else {
                        self.complete(message: "当前无法启动设备端识别，请稍后再试或切换语言。")
                        return
                    }
                    self.beginRecording(with: recognizer, operation: currentOperation)
                }
            }
        }
    }

    func finish() {
        guard state == .recording else { return }
        setState(.finishing)
        stopAudio()
        request?.endAudio()
        let currentOperation = operation
        scheduleDeadline(after: 2) { capture in
            guard capture.operation == currentOperation else { return }
            capture.complete(message: capture.hasTranscript ? nil : "没有识别到语音。")
        }
    }

    func cancel() {
        complete(message: nil)
    }

    private func authorizeSpeech(_ completion: @escaping (Bool) -> Void) {
        if SFSpeechRecognizer.authorizationStatus() == .notDetermined {
            SFSpeechRecognizer.requestAuthorization { status in
                DispatchQueue.main.async { completion(status == .authorized) }
            }
        } else {
            completion(SFSpeechRecognizer.authorizationStatus() == .authorized)
        }
    }

    private func beginRecording(with recognizer: SFSpeechRecognizer, operation currentOperation: UUID) {
        do {
            var options: AVAudioSession.CategoryOptions = [.defaultToSpeaker, .allowBluetooth, .allowBluetoothA2DP]
            if session.categoryOptions.contains(.duckOthers) {
                options.insert(.duckOthers)
            } else if session.categoryOptions.contains(.mixWithOthers) {
                options.insert(.mixWithOthers)
            }
            let previous = (session.category, session.mode, session.categoryOptions)
            try session.setCategory(.playAndRecord, mode: .default, options: options)
            audioSessionBeforeCapture = previous
            captureOptions = session.categoryOptions
            try session.setActive(true)

            let engine = AVAudioEngine()
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else {
                complete(message: "当前音频设备没有可用的麦克风。")
                return
            }

            let request = SFSpeechAudioBufferRecognitionRequest()
            request.requiresOnDeviceRecognition = true
            request.shouldReportPartialResults = true
            request.taskHint = .dictation
            self.recognizer = recognizer
            self.request = request
            self.engine = engine
            task = recognizer.recognitionTask(with: request) { [weak self] result, error in
                DispatchQueue.main.async {
                    guard let self = self, self.operation == currentOperation else { return }
                    if let text = result?.bestTranscription.formattedString, !text.isEmpty {
                        self.hasTranscript = true
                        self.onTranscript?(text)
                    }
                    if result?.isFinal == true {
                        self.complete(message: self.hasTranscript ? nil : "没有识别到语音。")
                    } else if error != nil {
                        let message = self.hasTranscript ? "语音识别已停止，已保留当前结果。" : "语音识别中断。请重试或切换语言。"
                        self.complete(message: message)
                    }
                }
            }
            input.installTap(onBus: 0, bufferSize: 1_024, format: format) { buffer, _ in
                request.append(buffer)
            }
            hasTap = true
            engine.prepare()
            try engine.start()
            setState(.recording)
            scheduleDeadline(after: 50) { $0.finish() }
        } catch {
            complete(message: "无法开始录音。请检查麦克风与音频设备后重试。")
        }
    }

    private func scheduleDeadline(after seconds: TimeInterval, action: @escaping (RemoteSpeechCapture) -> Void) {
        deadline?.cancel()
        let item = DispatchWorkItem { [weak self] in
            if let self = self { action(self) }
        }
        deadline = item
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    private func setState(_ state: State) {
        self.state = state
        onState?(state)
    }

    private func complete(message: String?) {
        reset()
        setState(.idle)
        if let message = message { onMessage?(message) }
    }

    private func stopAudio() {
        if let engine = engine {
            engine.stop()
            if hasTap { engine.inputNode.removeTap(onBus: 0) }
        }
        hasTap = false
        engine = nil
        if let previous = audioSessionBeforeCapture,
           session.category == .playAndRecord, session.mode == .default,
           session.categoryOptions == captureOptions {
            // Keep the stream's playback session active.
            try? session.setCategory(previous.category, mode: previous.mode, options: previous.options)
        }
        audioSessionBeforeCapture = nil
    }

    private func reset() {
        operation = UUID()
        deadline?.cancel()
        deadline = nil
        stopAudio()
        task?.cancel()
        task = nil
        request = nil
        recognizer = nil
        hasTranscript = false
    }
}

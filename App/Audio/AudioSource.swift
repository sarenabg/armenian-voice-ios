import AVFoundation
import Foundation

/// Produces 16 kHz mono Int16 PCM. Callbacks may arrive on any thread.
protocol AudioSource: AnyObject {
    var onPCM: ((Data) -> Void)? { get set }
    /// Called when the system stops capture, such as for a phone call.
    var onInterrupted: (() -> Void)? { get set }
    func start() throws
    func stop()
}

enum AudioSourceFactory {
    static func make() -> AudioSource {
        #if targetEnvironment(simulator)
        // The Simulator is not a reliable microphone, so mock dictation uses generated silence.
        return SyntheticAudioSource()
        #else
        return MicrophoneAudioSource()
        #endif
    }
}

/// Emits real-time silence in the same format as the microphone.
final class SyntheticAudioSource: AudioSource {
    var onPCM: ((Data) -> Void)?
    var onInterrupted: (() -> Void)?

    private var timer: DispatchSourceTimer?
    private let frame = Data(count: Int(PCMAudioFormat.sampleRate * 0.1) * PCMAudioFormat.bytesPerSample)

    func start() throws {
        guard timer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
        timer.schedule(deadline: .now(), repeating: .milliseconds(100))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.onPCM?(self.frame)
        }
        timer.resume()
        self.timer = timer
    }

    func stop() {
        timer?.cancel()
        timer = nil
    }
}

enum MicrophoneError: Error {
    case noInput
    case converterUnavailable
}

/// Captures the microphone with AVAudioEngine and converts it to 16 kHz mono Int16.
/// Must first be started while the app is in the foreground.
final class MicrophoneAudioSource: AudioSource {
    var onPCM: ((Data) -> Void)?
    var onInterrupted: (() -> Void)?

    private let engine = AVAudioEngine()
    private var converter: AVAudioConverter?
    private var observers: [NSObjectProtocol] = []
    private let targetFormat = AVAudioFormat(
        commonFormat: .pcmFormatInt16,
        sampleRate: PCMAudioFormat.sampleRate,
        channels: AVAudioChannelCount(PCMAudioFormat.channelCount),
        interleaved: true
    )!

    func start() throws {
        guard !engine.isRunning else { return }

        let session = AVAudioSession.sharedInstance()
        // Mixing keeps the user's music playing while the mic stays ready between dictations.
        try session.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothHFP])
        try session.setActive(true)

        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else { throw MicrophoneError.noInput }
        guard let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            throw MicrophoneError.converterUnavailable
        }
        self.converter = converter

        let bufferSize = AVAudioFrameCount(inputFormat.sampleRate * 0.05)
        input.installTap(onBus: 0, bufferSize: bufferSize, format: inputFormat) { [weak self] buffer, _ in
            self?.convert(buffer)
        }

        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw error
        }
        observeInterruptions()
    }

    func stop() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
        converter = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func observeInterruptions() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            if raw.flatMap(AVAudioSession.InterruptionType.init) == .began {
                self?.onInterrupted?()
            }
        })
        observers.append(center.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] _ in
            // A route change invalidates the tap format. Ending the session is safer than
            // streaming wrongly converted audio.
            self?.onInterrupted?()
        })
    }

    private func convert(_ buffer: AVAudioPCMBuffer) {
        guard let converter else { return }
        let ratio = targetFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
        guard let output = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return }

        var consumed = false
        var conversionError: NSError?
        let status = converter.convert(to: output, error: &conversionError) { _, inputStatus in
            if consumed {
                inputStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            inputStatus.pointee = .haveData
            return buffer
        }

        guard status != .error, conversionError == nil, output.frameLength > 0,
              let samples = output.int16ChannelData?[0]
        else { return }
        onPCM?(Data(bytes: samples, count: Int(output.frameLength) * PCMAudioFormat.bytesPerSample))
    }
}

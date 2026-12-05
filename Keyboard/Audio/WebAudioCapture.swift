import UIKit
import WebKit

/// Records the microphone from inside the keyboard, so dictation needs no trip to the app.
///
/// Keyboard extensions cannot run `AVAudioEngine` reliably, but WebKit captures audio in its
/// own processes. A hidden web view calls `getUserMedia` and streams 16 kHz mono Int16 PCM to
/// native code. It must stay in the window, because WebKit throttles a detached view.
///
/// If native code stops sending heartbeats, the page turns the microphone off by itself.
/// Technique: see `docs/THIRD_PARTY_NOTICES.md`.
@MainActor
final class WebAudioCapture: NSObject {
    enum EndReason: Equatable {
        case stopped
        /// Capture never began, so the caller should use the app instead.
        case blocked
        case interrupted
    }

    var onStarted: (() -> Void)?
    var onAudio: ((Data) -> Void)?
    /// Loudness of the latest audio buffer, as RMS from 0 to 1.
    var onLevel: ((Double) -> Void)?
    var onEnded: ((EndReason) -> Void)?

    private static let startTimeout: Duration = .seconds(4)
    private static let stopTimeout: Duration = .milliseconds(400)

    private var webView: WKWebView?
    private var isPageReady = false
    private var wantsCapture = false
    private var didStart = false
    private var heartbeat: Timer?
    private var watchdog: Task<Void, Never>?

    /// Adds the hidden web view to the keyboard. Safe to call again.
    func attach(to host: UIView) {
        if let webView {
            if webView.superview !== host { host.insertSubview(webView, at: 0) }
            return
        }
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.add(CaptureMessageProxy(self), name: "capture")

        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), configuration: configuration)
        view.uiDelegate = self
        view.navigationDelegate = self
        view.alpha = 0.01
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        host.insertSubview(view, at: 0)
        webView = view
        isPageReady = false
        // The address is never fetched. It gives the page the secure origin the mic requires.
        view.loadHTMLString(Self.page, baseURL: URL(string: "https://keyboard-capture.invalid/"))
    }

    func start() {
        guard !wantsCapture else { return }
        wantsCapture = true
        didStart = false
        watchdog?.cancel()
        watchdog = Task { [weak self] in
            try? await Task.sleep(for: Self.startTimeout)
            guard !Task.isCancelled, let self, self.wantsCapture, !self.didStart else { return }
            self.webView?.evaluateJavaScript("stopCapture(); 0", completionHandler: nil)
            self.finish(.blocked)
        }
        if isPageReady { beginCapture() }
    }

    /// Stops the mic. The last buffered audio arrives before `onEnded`.
    func stop() {
        guard wantsCapture else { return }
        guard didStart else {
            webView?.evaluateJavaScript("stopCapture(); 0")
            finish(.stopped)
            return
        }
        webView?.evaluateJavaScript("stopCapture(); 0")
        watchdog?.cancel()
        watchdog = Task { [weak self] in
            try? await Task.sleep(for: Self.stopTimeout)
            guard !Task.isCancelled else { return }
            self?.finish(.stopped)
        }
    }

    /// Releases the web view, which also guarantees the microphone is off.
    func tearDown() {
        if wantsCapture {
            webView?.evaluateJavaScript("stopCapture(); 0")
            finish(.stopped)
        }
        webView?.stopLoading()
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "capture")
        webView?.removeFromSuperview()
        webView = nil
        isPageReady = false
    }

    private func beginCapture() {
        heartbeat?.invalidate()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.webView?.evaluateJavaScript("captureHeartbeat(); 0") }
        }
        RunLoop.main.add(timer, forMode: .common)
        heartbeat = timer
        webView?.evaluateJavaScript("startCapture(); 0") { [weak self] _, error in
            guard error != nil else { return }
            MainActor.assumeIsolated { self?.finish(.blocked) }
        }
    }

    private func finish(_ reason: EndReason) {
        heartbeat?.invalidate()
        heartbeat = nil
        watchdog?.cancel()
        watchdog = nil
        guard wantsCapture else { return }
        wantsCapture = false
        onEnded?(reason)
    }

    fileprivate func handle(_ body: Any) {
        guard let message = body as? [String: Any], let type = message["type"] as? String else { return }
        switch type {
        case "ready":
            SpeechDiagnostics.mark("capture page ready")
            isPageReady = true
            if wantsCapture { beginCapture() }
        case "mark":
            SpeechDiagnostics.mark(message["step"] as? String ?? "capture step")
        case "started":
            guard wantsCapture else { return }
            SpeechDiagnostics.mark("capture live")
            didStart = true
            watchdog?.cancel()
            watchdog = nil
            onStarted?()
        case "audio":
            guard wantsCapture, let text = message["data"] as? String,
                  let data = Data(base64Encoded: text) else { return }
            onAudio?(data)
        case "level":
            guard wantsCapture, let rms = message["rms"] as? Double else { return }
            onLevel?(rms)
        case "stopped":
            finish(.stopped)
        case "interrupted":
            // Says which safeguard turned the microphone off: the heartbeat, WebKit, or iOS.
            SpeechDiagnostics.record("capture interrupted: \(message["reason"] as? String ?? "unknown")")
            finish(didStart ? .interrupted : .blocked)
        case "log":
            SpeechDiagnostics.record("capture: \(message["message"] as? String ?? "unknown")")
        case "failed":
            finish(.blocked)
        default:
            break
        }
    }

    private static let page = """
    <!doctype html><html><head>
    <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'">
    </head><body><script>
    const targetRate = 16000;
    const frameSamples = 1600;
    const post = message => window.webkit.messageHandlers.capture.postMessage(message);
    const encode = samples => {
      const bytes = new Uint8Array(samples.buffer, samples.byteOffset, samples.length * 2);
      let binary = '';
      for (let i = 0; i < bytes.length; i += 0x8000) {
        binary += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000));
      }
      return btoa(binary);
    };
    let lastHeartbeat = performance.now();
    let stopActive = () => {};
    window.captureHeartbeat = () => { lastHeartbeat = performance.now(); };
    window.stopCapture = () => stopActive('stopped');
    window.startCapture = async () => {
      let ended = false, stream, context, source, processor, sink, watchdog;
      const frame = new Int16Array(frameSamples);
      let filled = 0;
      const session = navigator.audioSession;
      const previousType = session?.type ?? 'auto';
      const end = (type, reason) => {
        if (ended) return;
        ended = true;
        clearInterval(watchdog);
        if (processor) { processor.onaudioprocess = null; processor.disconnect(); }
        source?.disconnect();
        sink?.disconnect();
        stream?.getTracks().forEach(track => track.stop());
        context?.close().catch(() => {});
        try { if (session) session.type = previousType; } catch (_) {}
        if (filled > 0) post({ type: 'audio', data: encode(frame.subarray(0, filled)) });
        filled = 0;
        post(reason ? { type, reason } : { type });
      };
      stopActive = end;
      try {
        try { if (session) session.type = 'play-and-record'; } catch (_) {}
        stream = await navigator.mediaDevices.getUserMedia({
          audio: { echoCancellation: true, noiseSuppression: true, autoGainControl: true }
        });
        if (ended) { stream.getTracks().forEach(track => track.stop()); return; }
        post({ type: 'mark', step: 'microphone open' });
        stream.getAudioTracks()[0].onended = () => end('interrupted', 'track ended');
        context = new AudioContext({ latencyHint: 'interactive' });
        await context.resume();
        // Stopped while the audio context was starting: never report a capture that is over.
        if (ended) return;
        post({ type: 'mark', step: 'audio context running' });
        processor = context.createScriptProcessor(2048, 1, 1);
        sink = context.createGain();
        sink.gain.value = 0;
        processor.connect(sink);
        sink.connect(context.destination);
        source = context.createMediaStreamSource(stream);
        source.connect(processor);
        context.onstatechange = () => { if (context.state !== 'running') end('interrupted', 'audio context ' + context.state); };
        if (session) session.onstatechange = () => { if (session.state === 'interrupted') end('interrupted', 'audio session interrupted'); };
        lastHeartbeat = performance.now();
        watchdog = setInterval(() => { if (performance.now() - lastHeartbeat > 3000) end('interrupted', 'heartbeat lost'); }, 500);
        const step = context.sampleRate / targetRate;
        let position = 0, sum = 0, count = 0;
        processor.onaudioprocess = event => {
          const input = event.inputBuffer.getChannelData(0);
          let energy = 0;
          for (const sample of input) {
            energy += sample * sample;
            sum += sample; count += 1; position += 1;
            if (position >= step) {
              position -= step;
              frame[filled++] = Math.max(-1, Math.min(1, sum / count)) * 32767;
              sum = 0; count = 0;
              if (filled === frameSamples) { post({ type: 'audio', data: encode(frame) }); filled = 0; }
            }
          }
          // Loudness only, sent more often than the audio so the waveform can follow the voice.
          post({ type: 'level', rms: Math.sqrt(energy / input.length) });
        };
        post({ type: 'started' });
      } catch (error) {
        post({ type: 'log', message: `${error?.name}: ${error?.message}` });
        end('failed');
      }
    };
    addEventListener('pagehide', () => stopActive('interrupted', 'page hidden'));
    post({ type: 'ready' });
    </script></body></html>
    """
}

extension WebAudioCapture: WKUIDelegate, WKNavigationDelegate {
    func webView(
        _ webView: WKWebView,
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType,
        decisionHandler: @escaping (WKPermissionDecision) -> Void
    ) {
        // Skips only WebKit's page prompt. The app's iOS microphone permission still applies.
        decisionHandler(type == .microphone ? .grant : .deny)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        finish(didStart ? .interrupted : .blocked)
        tearDown()
    }
}

/// Keeps `WKUserContentController` from retaining the capture object.
private final class CaptureMessageProxy: NSObject, WKScriptMessageHandler {
    private weak var target: WebAudioCapture?

    init(_ target: WebAudioCapture) {
        self.target = target
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        MainActor.assumeIsolated { target?.handle(message.body) }
    }
}

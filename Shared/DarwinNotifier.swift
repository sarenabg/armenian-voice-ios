import Foundation

/// Thin wrapper over the Darwin notify center.
///
/// Darwin notifications carry no payload and can coalesce, so they only mean
/// "go read the shared file". Every reader must tolerate missed or repeated signals.
final class DarwinNotifier {
    static let shared = DarwinNotifier()

    private let lock = NSLock()
    private var handlers: [String: [UUID: () -> Void]] = [:]

    private init() {}

    func post(_ name: String) {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(name as CFString),
            nil,
            nil,
            true
        )
    }

    /// Handlers run on the main queue. Keep the returned token alive to stay subscribed.
    func observe(_ name: String, handler: @escaping () -> Void) -> DarwinObservation {
        let id = UUID()
        lock.lock()
        let isFirst = handlers[name, default: [:]].isEmpty
        handlers[name, default: [:]][id] = handler
        lock.unlock()

        if isFirst {
            CFNotificationCenterAddObserver(
                CFNotificationCenterGetDarwinNotifyCenter(),
                Unmanaged.passUnretained(self).toOpaque(),
                darwinNotificationCallback,
                name as CFString,
                nil,
                .deliverImmediately
            )
        }
        return DarwinObservation { [weak self] in self?.remove(id, name: name) }
    }

    fileprivate func fire(_ name: String) {
        lock.lock()
        let current = handlers[name].map { Array($0.values) } ?? []
        lock.unlock()
        DispatchQueue.main.async { current.forEach { $0() } }
    }

    private func remove(_ id: UUID, name: String) {
        lock.lock()
        handlers[name]?[id] = nil
        let isEmpty = handlers[name]?.isEmpty ?? true
        if isEmpty { handlers[name] = nil }
        lock.unlock()

        if isEmpty {
            CFNotificationCenterRemoveObserver(
                CFNotificationCenterGetDarwinNotifyCenter(),
                Unmanaged.passUnretained(self).toOpaque(),
                CFNotificationName(name as CFString),
                nil
            )
        }
    }
}

final class DarwinObservation {
    private let cancel: () -> Void
    init(cancel: @escaping () -> Void) { self.cancel = cancel }
    deinit { cancel() }
}

private let darwinNotificationCallback: CFNotificationCallback = { _, observer, name, _, _ in
    guard let observer, let name else { return }
    Unmanaged<DarwinNotifier>.fromOpaque(observer).takeUnretainedValue().fire(name.rawValue as String)
}

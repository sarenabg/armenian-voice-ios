import Foundation

/// These must match `project.yml`.
enum AppIdentifiers {
    static let appGroup = "group.com.sarenabgaryan.armenianvoice"
    static let urlScheme = "armenianvoice"

    /// Keyboard -> app: a new command is waiting in `command.json`.
    static let commandNotification = "com.sarenabgaryan.armenianvoice.command"
    /// App -> keyboard: `host-state.json` changed.
    static let stateNotification = "com.sarenabgaryan.armenianvoice.state"
    /// Keyboard -> app: `keyboard-status.json` changed.
    static let keyboardStatusNotification = "com.sarenabgaryan.armenianvoice.keyboard-status"

    static func dictationURL(requestID: UUID) -> URL {
        var components = URLComponents()
        components.scheme = urlScheme
        components.host = "dictate"
        components.queryItems = [URLQueryItem(name: "id", value: requestID.uuidString)]
        return components.url!
    }

    static func requestID(fromDictationURL url: URL) -> UUID? {
        guard url.scheme == urlScheme, url.host == "dictate",
              let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "id" })?.value
        else { return nil }
        return UUID(uuidString: value)
    }
}

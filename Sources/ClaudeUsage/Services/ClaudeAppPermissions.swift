import AppKit

enum ClaudeAppPrivacyPane: String, CaseIterable, Identifiable {
    case accessibility = "Privacy_Accessibility"
    case screenCapture = "Privacy_ScreenCapture"
    case microphone = "Privacy_Microphone"
    case allFiles = "Privacy_AllFiles"

    var id: String { rawValue }
    var url: URL { URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?\(rawValue)")! }
    var title: String {
        switch self {
        case .accessibility: String(localized: "Accessibility")
        case .screenCapture: String(localized: "Screen & System Audio Recording")
        case .microphone: String(localized: "Microphone")
        case .allFiles: String(localized: "Full Disk Access")
        }
    }
    var explanation: String {
        switch self {
        case .accessibility: String(localized: "Let Claude click and type for you.")
        case .screenCapture: String(localized: "See your screen and hear system audio.")
        case .microphone: String(localized: "Let Claude hear you when you speak.")
        case .allFiles: String(localized: "Optional · Work with protected files.")
        }
    }
}

@MainActor
enum ClaudeAppPermissions {
    static func open(_ pane: ClaudeAppPrivacyPane = .accessibility, bundle: URL) throws {
        guard FileManager.default.fileExists(atPath: bundle.path) else {
            throw ClaudeAppFailure(String(localized: "The managed Claude app is missing or invalid. Reinstall it with the CLI."))
        }
        NSWorkspace.shared.activateFileViewerSelecting([bundle])
        guard NSWorkspace.shared.open(pane.url) else {
            throw ClaudeAppFailure(String(localized: "Could not open Privacy & Security settings."))
        }
    }
}

import Foundation
import Darwin

public enum AdminKeyError: Error, LocalizedError {
    case invalidAccount, invalidKey, storage

    public var errorDescription: String? {
        switch self {
        case .invalidAccount: String(localized: "This account has no valid Admin API key location.")
        case .invalidKey: String(localized: "Enter an Admin API key without spaces or line breaks.")
        case .storage: String(localized: "Could not save the Admin API key. Check the local folder permissions.")
        }
    }
}

public enum AdminKeyPath {
    /// Colons are intentional: app-added accounts use the existing widget:<id> ledger namespace.
    public static func filename(ledgerAccount: String) throws -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.-:")
        guard !ledgerAccount.isEmpty, ledgerAccount.utf8.count <= 180,
              !ledgerAccount.contains(".."),
              ledgerAccount.unicodeScalars.allSatisfy({ allowed.contains($0) }),
              ledgerAccount.first?.isLetter == true || ledgerAccount.first?.isNumber == true else {
            throw AdminKeyError.invalidAccount
        }
        return ledgerAccount + "-admin.key"
    }

    public static func url(ledgerAccount: String, directory: URL) throws -> URL {
        directory.appendingPathComponent(try filename(ledgerAccount: ledgerAccount), isDirectory: false)
    }
}

/// The caller supplies the directory. QA uses no store; tests use retained temporary folders.
/// Keys never enter request models, diagnostics, UserDefaults, or the localization catalog.
public struct AdminKeyStore: Sendable {
    public let directory: URL
    public init(directory: URL) { self.directory = directory }

    public func contains(ledgerAccount: String) -> Bool {
        guard let name = try? AdminKeyPath.filename(ledgerAccount: ledgerAccount),
              let descriptor = try? openDirectory(create: false) else { return false }
        defer { close(descriptor) }
        var info = stat()
        return fstatat(descriptor, name, &info, AT_SYMLINK_NOFOLLOW) == 0 &&
            info.st_mode & S_IFMT == S_IFREG
    }

    public func set(_ key: String, ledgerAccount: String) throws {
        let name = try AdminKeyPath.filename(ledgerAccount: ledgerAccount)
        guard !key.isEmpty, key.utf8.count <= 4096,
              !key.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.union(.controlCharacters).contains($0) }) else {
            throw AdminKeyError.invalidKey
        }
        let directoryFD = try openDirectory(create: true)
        defer { close(directoryFD) }
        // Create with restrictive permissions from the first byte, even under a permissive umask.
        let staging = ".pending-" + UUID().uuidString
        let file = openat(directoryFD, staging, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard file >= 0 else { throw AdminKeyError.storage }
        defer { close(file) }
        let data = Array(key.utf8)
        try data.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let written = Darwin.write(file, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
                if written < 0 && errno == EINTR { continue }
                guard written > 0 else { throw AdminKeyError.storage }
                offset += written
            }
        }
        guard fchmod(file, 0o600) == 0, fsync(file) == 0 else { throw AdminKeyError.storage }
        // Preserve the previous key on replacement too. Failed staging files remain private.
        try archive(name, in: directoryFD)
        guard renameatx_np(directoryFD, staging, directoryFD, name, UInt32(RENAME_EXCL)) == 0 else { throw AdminKeyError.storage }
    }

    public func remove(ledgerAccount: String) throws {
        let name = try AdminKeyPath.filename(ledgerAccount: ledgerAccount)
        let descriptor = try openDirectory(create: false)
        defer { close(descriptor) }
        try archive(name, in: descriptor)
    }

    private func archive(_ name: String, in descriptor: Int32) throws {
        var info = stat()
        if fstatat(descriptor, name, &info, AT_SYMLINK_NOFOLLOW) != 0 {
            guard errno == ENOENT else { throw AdminKeyError.storage }
            return
        }
        guard info.st_mode & S_IFMT == S_IFREG else { throw AdminKeyError.storage }
        let existing = openat(descriptor, name, O_RDONLY | O_NOFOLLOW)
        guard existing >= 0 else { throw AdminKeyError.storage }
        defer { close(existing) }
        guard fchmod(existing, 0o600) == 0 else { throw AdminKeyError.storage }
        if mkdirat(descriptor, "removed", 0o700) != 0 && errno != EEXIST { throw AdminKeyError.storage }
        let removed = openat(descriptor, "removed", O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard removed >= 0 else { throw AdminKeyError.storage }
        defer { close(removed) }
        guard fchmod(removed, 0o700) == 0 else { throw AdminKeyError.storage }
        let destination = name + "-" + String(Int(Date().timeIntervalSince1970)) + "-" + UUID().uuidString
        guard renameat(descriptor, name, removed, destination) == 0 else { throw AdminKeyError.storage }
    }

    private func openDirectory(create: Bool) throws -> Int32 {
        // Walk using directory descriptors so neither the key nor any parent can redirect through a symlink.
        var descriptor = open("/", O_RDONLY | O_DIRECTORY)
        guard descriptor >= 0 else { throw AdminKeyError.storage }
        // Foundation canonicalizes macOS temporary URLs to /var or /tmp; these
        // two system aliases are fixed, unlike user-controlled directory links.
        let path = directory.path
        let absolute = path.hasPrefix("/var/") || path.hasPrefix("/tmp/") ? "/private" + path : path
        for component in absolute.split(separator: "/").map(String.init) {
            var child = openat(descriptor, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            if child < 0 && errno == ENOENT && create {
                if mkdirat(descriptor, component, 0o700) != 0 && errno != EEXIST {
                    close(descriptor); throw AdminKeyError.storage
                }
                child = openat(descriptor, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            }
            close(descriptor)
            guard child >= 0 else { throw AdminKeyError.storage }
            descriptor = child
        }
        if create && fchmod(descriptor, 0o700) != 0 { close(descriptor); throw AdminKeyError.storage }
        return descriptor
    }
}

public enum SettingsAttention: Equatable, Sendable {
    case stale, signedOut, error

    public init?(_ state: AccountState) {
        switch state {
        case .ok: return nil
        case .stale: self = .stale
        case .tokenRejected: self = .signedOut
        case .error: self = .error
        }
    }

    public var title: String {
        switch self {
        case .stale: String(localized: "Stale")
        case .signedOut: String(localized: "Signed out")
        case .error: String(localized: "Error")
        }
    }
}

public enum CreditSettingsFormatting {
    public static func balance(_ value: Double?, estimated: Bool) -> String {
        guard let value, value.isFinite else { return "—" }
        return (estimated ? "≈" : "") + String(format: "$%.2f", locale: Locale(identifier: "en_US_POSIX"), value)
    }

    public static func expiry(_ provider: CreditProvider, locale: Locale = .current) -> String? {
        guard let expiry = provider.renews ?? provider.nextExpiry,
              let date = CreditFormatting.date(expiry.date) else { return nil }
        let label = CreditFormatting.shortDate(date, locale: locale, timeZone: CreditProviderDraft.expiryTimeZone)
        return provider.renews != nil ? String(localized: "Renews \(label)", locale: locale) : label
    }
}

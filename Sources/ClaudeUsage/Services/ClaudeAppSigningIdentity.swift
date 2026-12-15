import CryptoKit
import Foundation
import Security
import UsageKit

struct ClaudeAppSigningChoice: Sendable {
    let identity: ClaudeAppSigning.Identity?
    var fallbackReason: String?
    var mode: String { identity?.mode ?? "adhoc" }
    var argument: String { identity?.sha1 ?? "-" }

    /// The operation must both sign and strictly verify before it succeeds.
    func sign(using operation: (String) throws -> Void) throws -> Self {
        do {
            try operation(argument)
            return self
        } catch {
            guard identity != nil else { throw error }
            let reason = error.localizedDescription
            try operation("-")
            return Self(identity: nil, fallbackReason: reason)
        }
    }
}

enum ClaudeAppSigningIdentity {
    static let team = "FP62793T7J"

    static func resolve(preference: String, command: ([String]) throws -> String = {
        try ClaudeAppCommand.run("/usr/bin/security", $0, includeStandardError: false)
    }) throws -> ClaudeAppSigningChoice {
        if preference == "adhoc" { return ClaudeAppSigningChoice(identity: nil) }
        guard preference == "auto" || ClaudeAppSigning.isSHA1(preference) else {
            throw ClaudeAppFailure(String(localized: "Choose auto, adhoc, or a 40-character signing certificate SHA-1 for claudeAppsSigning."))
        }
        do {
            // -v excludes revoked, expired and otherwise invalid identities.
            let output = try command(["find-identity", "-v", "-p", "codesigning"])
            let identities = ClaudeAppSigning.validIdentities(in: output)
            if preference != "auto" {
                guard let identity = identities.first(where: { $0.sha1 == preference.uppercased() }) else {
                    return ClaudeAppSigningChoice(identity: nil, fallbackReason: String(localized: "The selected signing certificate is unavailable or invalid. Used ad-hoc signing."))
                }
                return ClaudeAppSigningChoice(identity: identity)
            }
            for identity in identities {
                // Common names are not unique. Match the exact leaf fingerprint
                // before reading its OU; never infer the team from its name.
                guard let pem = try? command(["find-certificate", "-a", "-c", identity.name, "-p"]) else { continue }
                for der in certificates(in: pem) {
                    let fingerprint = Insecure.SHA1.hash(data: der).map { String(format: "%02X", $0) }.joined()
                    guard fingerprint == identity.sha1,
                          let certificate = SecCertificateCreateWithData(nil, der as CFData),
                          organizationalUnits(in: certificate).contains(team) else { continue }
                    return ClaudeAppSigningChoice(identity: identity)
                }
            }
            return ClaudeAppSigningChoice(identity: nil)
        } catch {
            return ClaudeAppSigningChoice(identity: nil, fallbackReason: error.localizedDescription)
        }
    }

    private static func certificates(in pem: String) -> [Data] {
        pem.components(separatedBy: "-----BEGIN CERTIFICATE-----").dropFirst().compactMap { block in
            guard let end = block.range(of: "-----END CERTIFICATE-----") else { return nil }
            return Data(base64Encoded: String(block[..<end.lowerBound]), options: .ignoreUnknownCharacters)
        }
    }

    private static func organizationalUnits(in certificate: SecCertificate) -> [String] {
        guard let values = SecCertificateCopyValues(certificate, [kSecOIDX509V1SubjectName] as CFArray, nil) as? [String: Any],
              let subject = values[kSecOIDX509V1SubjectName as String] as? [String: Any],
              let fields = subject[kSecPropertyKeyValue as String] as? [[String: Any]] else { return [] }
        return fields.compactMap { field in
            guard field[kSecPropertyKeyLabel as String] as? String == kSecOIDOrganizationalUnitName as String else { return nil }
            return field[kSecPropertyKeyValue as String] as? String
        }
    }
}

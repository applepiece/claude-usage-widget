import Foundation
import CryptoKit
import UsageKit

/// Console-only verification harness, using the production CLI and service files.
/// QA is unconditional: it cannot inspect or mutate installed apps or profiles.
@main
struct ClaudeAppsCLICheck {
    @MainActor static func main() async {
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "check-signing" {
            do {
                try checkSigning(at: URL(fileURLWithPath: CommandLine.arguments[2]))
                print("Signing selection passed: exact leaf OU/fingerprint, first valid identity, pinned SHA-1, revoked/expired exclusion, verified-signing fallback; no keychain access or codesign.")
                exit(0)
            } catch {
                FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
                exit(1)
            }
        }
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "check-iconset" {
            do {
                let destination = URL(fileURLWithPath: CommandLine.arguments[2])
                let icon = try ClaudeAppIcon.icns(badge: .glyph("star-fill"), colorHex: "FF8A00", isQA: true)
                try icon.write(to: destination)
                let largest = try ClaudeAppIcon.largestImage(at: destination)
                guard largest.width == 1024, largest.height == 1024 else { exit(1) }
                print("QA iconutil conversion passed; largest ICNS representation is 1024×1024.")
                exit(0)
            } catch {
                FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
                exit(1)
            }
        }
        exit(await ClaudeAppCLI.run(Array(CommandLine.arguments.dropFirst()), isQA: true))
    }

    private static func checkSigning(at directory: URL) throws {
        func require(_ condition: Bool, _ message: String = "Signing selection assertion failed") throws {
            if !condition { throw ClaudeAppFailure(message) }
        }
        let names = ["wrong-team", "first", "second"]
        let pems = try names.map { try String(contentsOf: directory.appendingPathComponent("\($0).pem"), encoding: .utf8) }
        let hashes = try names.map { name in
            let der = try Data(contentsOf: directory.appendingPathComponent("\(name).der"))
            return Insecure.SHA1.hash(data: der).map { String(format: "%02X", $0) }.joined()
        }
        let output = hashes.enumerated().map { "  \($0.offset + 1)) \($0.element) \"Claude Apps QA (FP62793T7J)\"" }.joined(separator: "\n")
        func command(_ arguments: [String]) throws -> String {
            if arguments == ["find-identity", "-v", "-p", "codesigning"] { return output }
            try require(arguments == ["find-certificate", "-a", "-c", "Claude Apps QA (FP62793T7J)", "-p"])
            return pems.joined(separator: "\n")
        }
        let automatic = try ClaudeAppSigningIdentity.resolve(preference: "auto", command: command)
        try require(automatic.identity?.sha1 == hashes[1], "Must select the first valid leaf with the required OU")
        let pinned = try ClaudeAppSigningIdentity.resolve(preference: hashes[2].lowercased(), command: command)
        try require(pinned.identity?.sha1 == hashes[2])
        let adhoc = try ClaudeAppSigningIdentity.resolve(preference: "adhoc", command: { _ in throw ClaudeAppFailure("adhoc must not query keychains") })
        try require(adhoc.mode == "adhoc" && adhoc.fallbackReason == nil)
        let absent = try ClaudeAppSigningIdentity.resolve(preference: String(repeating: "0", count: 40), command: command)
        try require(absent.mode == "adhoc" && absent.fallbackReason != nil)
        let invalidOutput = "1) \(hashes[1]) \"Revoked\" (CSSMERR_TP_CERT_REVOKED)\n2) \(hashes[2]) \"Expired\" (CSSMERR_TP_CERT_EXPIRED)"
        let noValid = try ClaudeAppSigningIdentity.resolve(preference: "auto", command: { _ in invalidOutput })
        try require(noValid.mode == "adhoc")
        let wrongTeam = try ClaudeAppSigningIdentity.resolve(preference: "auto", command: { args in
            args.first == "find-identity" ? "1) \(hashes[0]) \"Claude Apps QA (FP62793T7J)\"" : pems[0]
        })
        try require(wrongTeam.mode == "adhoc", "A team string in the common name is not the certificate OU")
        let mismatchedLeaf = try ClaudeAppSigningIdentity.resolve(preference: "auto", command: { args in
            args.first == "find-identity" ? "1) \(hashes[0]) \"Claude Apps QA (FP62793T7J)\"" : pems[1]
        })
        try require(mismatchedLeaf.mode == "adhoc", "Same-name certificates must match the identity fingerprint")
        let unavailable = try ClaudeAppSigningIdentity.resolve(preference: "auto", command: { _ in throw CocoaError(.fileReadNoPermission) })
        try require(unavailable.mode == "adhoc" && unavailable.fallbackReason != nil)
        var attempts: [String] = []
        let success = try automatic.sign { attempts.append($0) }
        try require(success.mode == automatic.mode && attempts == [hashes[1]])
        attempts = []
        let fallback = try automatic.sign { argument in
            attempts.append(argument)
            if argument != "-" { throw CocoaError(.fileReadNoPermission) }
        }
        try require(fallback.mode == "adhoc" && fallback.fallbackReason != nil && attempts == [hashes[1], "-"])
        attempts = []
        do {
            _ = try automatic.sign { argument in
                attempts.append(argument)
                throw CocoaError(.fileReadNoPermission)
            }
            throw ClaudeAppFailure("An unverified ad-hoc fallback must not be accepted")
        } catch is CocoaError { }
        try require(attempts == [hashes[1], "-"])
        attempts = []
        do {
            _ = try adhoc.sign { argument in
                attempts.append(argument)
                throw CocoaError(.fileReadNoPermission)
            }
            throw ClaudeAppFailure("Ad-hoc signing failures must propagate")
        } catch is CocoaError { }
        try require(attempts == ["-"])
        do {
            _ = try ClaudeAppSigningIdentity.resolve(preference: "invalid", command: command)
            throw CocoaError(.validationMissingMandatoryProperty)
        } catch is ClaudeAppFailure { }
    }

}

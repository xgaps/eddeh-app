import Foundation
import Security

/// Why a program on the Mac can't be vouched for, read from its code
/// signature and where it runs from. It says "unverified", never
/// "malware": an unsigned tool you built yourself is flagged too, and a
/// signed program can still misbehave. Checks use the signature only
/// (not every resource), so they're quick, and run off the main thread.
enum CodeTrust {
    /// Reasons to look twice, or an empty list when the program is signed
    /// by Apple, notarized, or from the Mac App Store and runs from a normal place.
    static func issues(for path: String) -> [String] {
        var issues: [String] = []
        var weakSignature = false

        var staticCode: SecStaticCode?
        if SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &staticCode) != errSecSuccess
            || staticCode == nil {
            issues.append("Its signature can't be read")
            weakSignature = true
        } else if let code = staticCode {
            let quick = SecCSFlags(rawValue: 1 << 2)  // kSecCSDoNotValidateResources
            let status = SecStaticCodeCheckValidity(code, quick, nil)
            if status == -67062 {  // errSecCSUnsigned
                issues.append("Not signed")
                weakSignature = true
            } else if status != errSecSuccess {
                issues.append("Its signature doesn't match the program")
                weakSignature = true
            } else if isAdHoc(code) {
                issues.append("Signed ad hoc, by no known developer")
                weakSignature = true
            } else if let requirement = trusted, SecStaticCodeCheckValidity(code, quick, requirement) != errSecSuccess {
                issues.append("Not notarized by Apple")
                weakSignature = true
            }
        }

        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if ["/tmp/", "/private/tmp/", "/var/tmp/", "/private/var/tmp/"].contains(where: path.hasPrefix) {
            issues.append("Runs from a temporary folder")
        } else if path.hasPrefix(home + "/Downloads/") {
            issues.append("Runs from Downloads")
        } else if weakSignature, path.hasPrefix(home + "/"),
                  path.dropFirst(home.count + 1).split(separator: "/").dropLast().contains(where: { $0.hasPrefix(".") }) {
            issues.append("Runs from a hidden folder")
        }
        return issues
    }

    private static func isAdHoc(_ code: SecStaticCode) -> Bool {
        var info: CFDictionary?
        // kSecCSSigningInformation
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: 1 << 1), &info) == errSecSuccess,
              let dict = info as? [String: Any],
              let flags = dict[kSecCodeInfoFlags as String] as? NSNumber else { return false }
        return flags.uint32Value & 0x0002 != 0  // kSecCodeSignatureAdhoc
    }

    /// Apple's own code, notarized code, or code from the Mac App Store.
    private static let trusted: SecRequirement? = {
        let text = "anchor apple or notarized or (anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.9] exists)"
        var requirement: SecRequirement?
        if SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess { return requirement }
        // Older requirement language without "notarized".
        SecRequirementCreateWithString("anchor apple generic" as CFString, [], &requirement)
        return requirement
    }()
}

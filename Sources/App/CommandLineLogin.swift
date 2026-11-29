import Foundation
import Security

/// The login Claude Code keeps for every copy of it run outside Claude: the
/// account in `~/.claude.json`, and the token in the keychain item
/// `Claude Code-credentials`, or in `~/.claude/.credentials.json` when the
/// keychain would not take it. Only the token's digest is kept, which is how the
/// relay knows a request came from the command line; nothing is written back.
enum CommandLineLogin {
    struct Account: Equatable {
        var account: String
        var organization: String?
        var email: String?
        var organizationName: String?

        var allowance: Allowance { Allowance(account: account, organization: organization) }

        /// A personal account's organization is named after its address, and
        /// would only push the address out of the line.
        var signedIn: String {
            guard let email else { return L10n.text("Signed in") }
            guard let organizationName, !organizationName.contains(email) else {
                return L10n.format("Signed in as %@", email)
            }
            return L10n.format("Signed in as %@ · %@", email, organizationName)
        }
    }

    enum Token: Equatable {
        case found(digest: String, expires: Date?)
        case signedOut
        /// The keychain is locked, or the read failed: nothing is decided.
        case unreadable
    }

    static let service = "Claude Code-credentials"

    /// Where Claude Code writes the login when the keychain refuses it, as it
    /// does when signed in over SSH.
    static var credentialsFile: URL {
        CommandLineEnvironment.settingsFile.deletingLastPathComponent().appending(path: ".credentials.json")
    }

    /// Nil when the command line has never signed in on this Mac.
    static func account() -> Account? {
        guard let data = try? Data(contentsOf: Graft.claudeConfigFile),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let oauth = root["oauthAccount"] as? [String: Any],
              let account = oauth["accountUuid"] as? String, !account.isEmpty
        else { return nil }
        return Account(account: account, organization: oauth["organizationUuid"] as? String,
                       email: oauth["emailAddress"] as? String,
                       organizationName: oauth["organizationName"] as? String)
    }

    /// Claude Code makes and reads its item through `/usr/bin/security`, so the
    /// item trusts that binary: a read through it is as silent as Claude Code's
    /// own, where one from this process would put up the keychain dialog. A
    /// locked keychain is left alone, since unlocking it asks for the password.
    static func token() -> Token {
        guard keychainIsOpen() else { return .unreadable }
        let user = ProcessInfo.processInfo.environment["USER"].flatMap { $0.isEmpty ? nil : $0 } ?? NSUserName()
        return token(fromKeychain: run(["find-generic-password", "-a", user, "-w", "-s", service]))
    }

    /// Claude Code reads its file only when the keychain holds no item, so a
    /// stale file beside a live item is never taken for the login.
    static func token(fromKeychain read: (status: Int32, output: Data)?) -> Token {
        guard let read else { return .unreadable }
        // errSecItemNotFound, as `security` reports it.
        if read.status == 44 {
            guard let file = try? Data(contentsOf: credentialsFile) else { return .signedOut }
            return token(in: file) ?? .signedOut
        }
        guard read.status == 0 else { return .unreadable }
        return token(in: read.output) ?? .signedOut
    }

    static func token(in secret: Data) -> Token? {
        var text = secret
        while text.last == 0x0A { text.removeLast() }
        guard let object = try? JSONSerialization.jsonObject(with: text) as? [String: Any],
              let oauth = object["claudeAiOauth"] as? [String: Any],
              let access = oauth["accessToken"] as? String, !access.isEmpty
        else { return nil }
        let expires = (oauth["expiresAt"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) }
        return .found(digest: UsagePool.digest(access), expires: expires)
    }

    private static func keychainIsOpen() -> Bool {
        var status = SecKeychainStatus()
        guard SecKeychainGetStatus(nil, &status) == errSecSuccess else { return false }
        return status & SecKeychainStatus(kSecUnlockStateStatus) != 0
    }

    /// A keychain that wedges must not hold up a pass, so the read has five seconds.
    private static func run(_ arguments: [String]) -> (status: Int32, output: Data)? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) {
            if process.isRunning { process.terminate() }
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, data)
    }
}

import AppKit

/// Opening must follow the selected profile even when its app was renamed in
/// Finder. Installation still uses the requested name when updating a bundle.
enum ProfileOpener {
    enum Destination: Equatable {
        case main
        case shortcut(URL)
    }

    enum Failure: LocalizedError, Equatable {
        case missingShortcut
        case invalidSource(String)
        case couldNotOpen

        var errorDescription: String? {
            switch self {
            case .missingShortcut:
                return L10n.text("This profile's shortcut could not be found. Open Claude Graft and update the shortcut, then try again.")
            case .invalidSource(let path):
                return L10n.format("This shortcut's chat source is invalid. Check %@ and update the shortcut in Claude Graft.", path)
            case .couldNotOpen:
                return L10n.text("The selected profile could not be opened. Try again after any Claude update finishes.")
            }
        }
    }

    /// The same lookup the repairs and Delete use, so what Open reaches is
    /// the app they keep up to date.
    ///
    /// `shortcuts` is the whole list, as they pass it: without it, a shortcut
    /// not yet created on another's folder was handed that one's app, read as
    /// created, and Open started the other account's Claude.
    static func bundle(for shortcut: Shortcut, among shortcuts: [Shortcut] = []) -> URL? {
        Installer.installedBundle(for: shortcut, among: shortcuts)
    }

    static func destination(profile: URL, shortcut: Shortcut?,
                            among shortcuts: [Shortcut] = []) throws -> Destination {
        if let shortcut, shortcut.availableProfile == nil { throw ProfileBase.Problem.unavailable }
        if let shortcut, GraftConfig(profileDir: shortcut.profileDir.path).validForShortcut,
           Graft.samePath(shortcut.profileDir, profile),
           let bundle = bundle(for: shortcut, among: shortcuts),
           let config = Installer.configuration(of: bundle),
           Graft.samePath(URL(fileURLWithPath: config.profileDir), profile) {
            guard config.validForShortcut else {
                if let source = config.sourceDir, !source.isEmpty,
                   GraftConfig(profileDir: config.profileDir).validForShortcut {
                    throw Failure.invalidSource(source)
                }
                throw Failure.missingShortcut
            }
            return .shortcut(bundle)
        }
        guard shortcut == nil, Graft.samePath(profile, Graft.mainProfile) else {
            throw Failure.missingShortcut
        }
        return .main
    }

    /// The launcher checks for an existing Claude on this exact profile. Letting
    /// LaunchServices reuse an instance can skip that check and the graft itself.
    static func open(profile: URL, shortcut: Shortcut?, among shortcuts: [Shortcut] = [],
                     completion: @escaping (Error?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            func finish(_ error: Error?) {
                if let error {
                    Diagnostics.note("profile.open-failed", ["profile": profile.lastPathComponent,
                                                             "reason": error.localizedDescription])
                }
                DispatchQueue.main.async { completion(error) }
            }
            do {
                switch try destination(profile: profile, shortcut: shortcut, among: shortcuts) {
                case .main:
                    finish(Graft.open(profile: profile) ? nil : Failure.couldNotOpen)
                case .shortcut(let bundle):
                    Diagnostics.note("profile.open", ["profile": profile.lastPathComponent, "bundle": bundle.path])
                    DispatchQueue.main.async {
                        let configuration = NSWorkspace.OpenConfiguration()
                        configuration.createsNewApplicationInstance = true
                        NSWorkspace.shared.openApplication(at: bundle, configuration: configuration) { _, error in
                            finish(error)
                        }
                    }
                }
            } catch { finish(error) }
        }
    }
}

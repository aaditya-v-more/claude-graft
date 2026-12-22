import Foundation

/// A location chosen for one new shortcut, not a general exception to profile validation.
struct ProfileBase: Codable, Hashable {
    let owner: UUID
    let path: String
    private let volume: String
    private let directory: UInt64

    var url: URL { URL(fileURLWithPath: path, isDirectory: true) }

    private struct Receipt: Codable, Equatable {
        let base: ProfileBase
        let folder: String
        let directory: UInt64
    }

    private static let marker = ".claude-graft-profile"

    enum Problem: LocalizedError {
        case invalidBase, occupied, unavailable

        var errorDescription: String? {
            switch self {
            case .invalidBase:
                return L10n.text("Choose a writable folder outside Application Support and other profiles, without symbolic links.")
            case .occupied:
                return L10n.text("This location already contains that folder or its update settings. Choose a new folder name.")
            case .unavailable:
                return L10n.text("Graft could not verify the custom profile. Reconnect its drive or restore the original folder.")
            }
        }
    }

    // A remounted drive can have a different device number. Its volume UUID and file numbers persist.
    private static func identity(_ url: URL) -> (String, UInt64)? {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              url.resolvingSymlinksInPath().path == url.path,
              let values = try? url.resourceValues(forKeys: [.volumeUUIDStringKey, .volumeIsLocalKey]),
              values.volumeIsLocal == true, let uuid = values.volumeUUIDString else { return nil }
        return (uuid, UInt64(info.st_ino))
    }

    init(choosing folder: URL, owner: UUID) throws {
        guard folder.isFileURL, !Graft.isSymlink(folder) else { throw Problem.invalidBase }
        let parent = folder.resolvingSymlinksInPath()
        guard !parent.path.contains("\0"), let identity = Self.identity(parent),
              Graft.fm.isWritableFile(atPath: parent.path) else { throw Problem.invalidBase }
        self.owner = owner
        path = parent.path
        volume = identity.0
        directory = identity.1
        guard available else { throw Problem.invalidBase }
    }

    var available: Bool {
        guard path.hasPrefix("/"), path != "/", !path.contains("\0"), url.path == path,
              !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
              let current = Self.identity(url), current == (volume, directory) else { return false }
        let support = Graft.applicationSupport.resolvingSymlinksInPath().path
        var ancestor = url
        for _ in url.pathComponents.dropFirst() {
            if Graft.isNamed(ancestor.path, support) || Graft.exists(ancestor.appending(path: Self.marker)) {
                return false
            }
            ancestor.deleteLastPathComponent()
        }
        return true
    }

    private func receipt(_ profile: URL) -> Receipt? {
        guard Graft.validateFolder(profile.lastPathComponent) == nil,
              profile.deletingLastPathComponent().path == path, available,
              let (disk, number) = Self.identity(profile), disk == volume else { return nil }
        return Receipt(base: self, folder: profile.lastPathComponent, directory: number)
    }

    func owns(_ profile: URL) -> Bool {
        let file = profile.appending(path: Self.marker)
        guard let expected = receipt(profile), !Graft.isSymlink(file),
              let attributes = try? Graft.fm.attributesOfItem(atPath: file.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? NSNumber, size.intValue < 16384,
              let data = try? Data(contentsOf: file) else { return false }
        return (try? JSONDecoder().decode(Receipt.self, from: data)) == expected
    }

    /// Never adopt or recursively erase an arbitrary folder outside Application Support.
    func create(_ profile: URL) throws {
        let name = profile.lastPathComponent
        guard available, profile.deletingLastPathComponent().path == path,
              Graft.validateFolder(name) == nil else { throw Problem.invalidBase }
        guard !name.lowercased().hasSuffix("-3p"),
              !Graft.exists(profile), !Graft.exists(url.appending(path: name + "-3p")) else {
            throw Problem.occupied
        }
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw Problem.unavailable }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, UInt64(info.st_ino) == directory, available,
              mkdirat(fd, name, 0o700) == 0 else { throw Problem.unavailable }
        do {
            guard let proof = receipt(profile) else { throw Problem.unavailable }
            try JSONEncoder().encode(proof).write(to: profile.appending(path: Self.marker), options: .withoutOverwriting)
        } catch {
            _ = unlinkat(fd, name, AT_REMOVEDIR)
            throw error
        }
    }

    func undoCreation(_ profile: URL) {
        guard owns(profile), (try? Graft.fm.contentsOfDirectory(atPath: profile.path)) == [Self.marker] else { return }
        try? Graft.fm.removeItem(at: profile.appending(path: Self.marker))
        _ = rmdir(profile.path)
    }
}

extension Graft {
    // A launcher cannot authorize a path just because somebody put it in a bundle.
    private struct Registration: Decodable {
        let id: UUID?
        let folder: String
        let installedName: String?
        let profileBase: ProfileBase?
    }

    private static func registrations() -> [Registration] {
        guard !isSymlink(shortcutsFile), let data = try? Data(contentsOf: shortcutsFile),
              let list = try? JSONDecoder().decode([Registration].self, from: data) else { return [] }
        return list
    }

    static func customBase(for profile: URL) -> ProfileBase? {
        for item in registrations() where item.folder == profile.lastPathComponent && item.installedName != nil {
            if let base = item.profileBase, base.owner == item.id, base.owns(profile) { return base }
        }
        return nil
    }

    static func isStandardProfile(_ profile: URL) -> Bool {
        let parent = profile.deletingLastPathComponent().path
        return parent == applicationSupport.path || parent == applicationSupport.resolvingSymlinksInPath().path
    }

    static func hasProfileParent(_ profile: URL) -> Bool {
        isStandardProfile(profile) || customBase(for: profile) != nil
    }

    static func registeredProfiles(customOnly: Bool = false) -> [URL] {
        registrations().compactMap { item in
            guard validateFolder(item.folder) == nil else { return nil }
            if let base = item.profileBase {
                let profile = base.url.appending(path: item.folder)
                guard item.installedName != nil, base.owner == item.id, base.owns(profile) else { return nil }
                return profile
            }
            return customOnly ? nil : applicationSupport.appending(path: item.folder)
        }
    }
}

import Foundation

/// Where BookReader keeps things on disk.
///
/// Book files live in Documents, which is visible in the Files app ("On My iPhone › BookReader")
/// and in the Apple Devices app on Windows, so people can copy manga in over USB.
enum AppPaths {
    static var documents: URL {
        if AppEnvironment.isDemo {
            return FileManager.default.temporaryDirectory.appendingPathComponent("DemoDocuments", isDirectory: true)
        }
        return FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    static var support: URL {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(AppEnvironment.isDemo ? "Demo" : "BookReader", isDirectory: true)
        return url.ensuringDirectory()
    }

    /// First-page thumbnails made at import.
    static var thumbnails: URL { support.appendingPathComponent("Thumbnails", isDirectory: true).ensuringDirectory() }

    /// Downloaded covers (AniList, MangaDex) and other remote images.
    static var remoteImages: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("RemoteImages", isDirectory: true).ensuringDirectory()
    }

    static func thumbnail(for volumeID: UUID) -> URL {
        thumbnails.appendingPathComponent(volumeID.uuidString + ".jpg")
    }

    /// Path of a file relative to Documents, used as its stable key in the library.
    static func relativePath(of url: URL) -> String {
        let base = documents.standardizedFileURL.resolvingSymlinksInPath().path
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        if path.hasPrefix(base) {
            return String(path.dropFirst(base.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }
        return url.lastPathComponent
    }

    static func url(forRelativePath path: String) -> URL {
        documents.appendingPathComponent(path)
    }

    /// A destination in Documents that doesn't overwrite an existing file: "Name 2.cbz", "Name 3.cbz"…
    static func uniqueDestination(for name: String, in folder: URL? = nil) -> URL {
        let dir = (folder ?? documents).ensuringDirectory()
        var candidate = dir.appendingPathComponent(name)
        let ext = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent(ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)")
            n += 1
        }
        return candidate
    }
}

extension URL {
    @discardableResult
    func ensuringDirectory() -> URL {
        if !FileManager.default.fileExists(atPath: path) {
            try? FileManager.default.createDirectory(at: self, withIntermediateDirectories: true)
        }
        return self
    }

    var isDirectory: Bool {
        (try? resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
    }

    /// Size on disk of a file, or of everything inside a folder.
    var allocatedSize: Int64 {
        if isDirectory {
            var total: Int64 = 0
            let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey]
            if let e = FileManager.default.enumerator(at: self, includingPropertiesForKeys: keys) {
                for case let u as URL in e {
                    let v = try? u.resourceValues(forKeys: Set(keys))
                    total += Int64(v?.totalFileAllocatedSize ?? v?.fileAllocatedSize ?? 0)
                }
            }
            return total
        }
        let v = try? resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey])
        return Int64(v?.totalFileAllocatedSize ?? v?.fileAllocatedSize ?? v?.fileSize ?? 0)
    }
}

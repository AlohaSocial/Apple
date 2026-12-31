// SPDX-License-Identifier: MIT

import AlohaNetwork
import Foundation
import OSLog

/// Keeps the Aloha Directory's signed files in the app's own container.
///
/// Files rather than rows of the SwiftData store: they belong to no account,
/// are needed before there is one, and outlive signing out. Application
/// Support rather than Caches, because the system may empty the latter, and
/// with the kept list goes the serial an older one is refused by.
public struct DirectoryListFiles: DirectoryListStorage {
    private let folder: URL

    public init(
        folder: URL = URL.applicationSupportDirectory.appending(path: "AlohaDirectory")
    ) {
        self.folder = folder
    }

    public func envelope(of list: DirectoryListName) -> Data? {
        try? Data(contentsOf: file(of: list))
    }

    public func keep(_ envelope: Data?, of list: DirectoryListName) {
        let manager = FileManager.default
        do {
            if let envelope {
                try manager.createDirectory(at: folder, withIntermediateDirectories: true)
                try envelope.write(to: file(of: list), options: .atomic)
            } else if manager.fileExists(atPath: file(of: list).path) {
                try manager.removeItem(at: file(of: list))
            }
        } catch {
            Logger(subsystem: "social.aloha.app.store", category: "directory").error(
                "could not keep \(list.rawValue, privacy: .public).json: \(String(describing: error), privacy: .public)"
            )
        }
    }

    private func file(of list: DirectoryListName) -> URL {
        folder.appending(path: "\(list.rawValue).json")
    }
}

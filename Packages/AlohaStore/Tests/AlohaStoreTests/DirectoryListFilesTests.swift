// SPDX-License-Identifier: MIT

import AlohaNetwork
import Foundation
import Testing

@testable import AlohaStore

@Suite("The directory's files on disk")
struct DirectoryListFilesTests {
    @Test("A kept file is read back by the next launch, and a dropped one is gone")
    func roundTrip() throws {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "aloha-directory-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

        let files = DirectoryListFiles(folder: folder)
        #expect(files.envelope(of: .servers) == nil)
        files.keep(nil, of: .servers)

        files.keep(Data("first".utf8), of: .servers)
        files.keep(Data("second".utf8), of: .servers)
        files.keep(Data("keys".utf8), of: .keys)
        #expect(DirectoryListFiles(folder: folder).envelope(of: .servers) == Data("second".utf8))

        files.keep(nil, of: .servers)
        #expect(DirectoryListFiles(folder: folder).envelope(of: .servers) == nil)
        #expect(DirectoryListFiles(folder: folder).envelope(of: .keys) == Data("keys".utf8))
    }
}

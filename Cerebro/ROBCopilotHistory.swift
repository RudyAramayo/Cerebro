import CryptoKit
import Darwin
import Foundation

/// A bounded text checkpoint for one signed-in account. The model only sees its contents as historical user input.
struct ROBCopilotHistory {
    struct Exchange: Codable {
        let id: UUID
        let date: Date
        let operatorText: String
        let reply: String
    }
    struct Checkpoint: Codable {
        var version = 1
        var remembered: [String] = []
        var earlier: [Exchange] = []
        var recent: [Exchange] = []
    }
    enum StorageError: Error { case lockUnavailable, unsupportedCheckpoint }

    static let defaultDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Cerebro/CopilotHistory", isDirectory: true)
    let directory: URL

    private func file(for account: String) -> URL {
        let digest = SHA256.hash(data: Data(account.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(digest + ".json")
    }

    private func load(_ url: URL) throws -> Checkpoint {
        let data: Data
        do { data = try Data(contentsOf: url) }
        catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
            return Checkpoint()
        }
        guard data.count <= 96_000 else { throw StorageError.unsupportedCheckpoint }
        let checkpoint = try JSONDecoder().decode(Checkpoint.self, from: data)
        guard checkpoint.version == 1, checkpoint.recent.count <= 6, checkpoint.earlier.count <= 12,
              checkpoint.remembered.count <= 8 else { throw StorageError.unsupportedCheckpoint }
        return checkpoint
    }

    func recall(account: String) throws -> String? {
        let checkpoint = try load(file(for: account))
        guard !checkpoint.recent.isEmpty || !checkpoint.earlier.isEmpty || !checkpoint.remembered.isEmpty else { return nil }
        return String(decoding: try JSONEncoder().encode(checkpoint), as: UTF8.self)
    }

    /// Preserve both the subject and outcome when shortening a long turn. Limits are UTF-8 bytes.
    private func excerpt(_ text: String, limit: Int) -> String {
        let words = text.unicodeScalars.split(whereSeparator: {
            CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0)
        }).map(String.init).joined(separator: " ")
        guard words.utf8.count > limit else { return words }
        let bytes = words.utf8
        func fragment(_ slice: String.UTF8View.SubSequence) -> String {
            String(decoding: slice, as: UTF8.self).trimmingCharacters(in: CharacterSet(charactersIn: "� "))
        }
        return fragment(bytes.prefix(limit * 2 / 3 - 5)) + " … " + fragment(bytes.suffix(limit / 3))
    }

    func append(id: UUID, date: Date = Date(), operatorText: String, reply: String, account: String) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let url = file(for: account)
        let lock = Darwin.open(url.appendingPathExtension("lock").path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard lock >= 0 else { throw StorageError.lockUnavailable }
        defer { Darwin.close(lock) }
        guard flock(lock, LOCK_EX) == 0 else { throw StorageError.lockUnavailable }
        var checkpoint = try load(url)
        guard !(checkpoint.recent + checkpoint.earlier).contains(where: { $0.id == id }) else { return }
        let request = excerpt(operatorText, limit: 1_200)
        let normalized = request.lowercased()
        if ["remember ", "from now on ", "from now on, ", "i prefer "].contains(where: normalized.hasPrefix) {
            let preference = excerpt(request, limit: 300)
            checkpoint.remembered.removeAll { $0.caseInsensitiveCompare(preference) == .orderedSame }
            checkpoint.remembered = Array((checkpoint.remembered + [preference]).suffix(8))
        }
        checkpoint.recent.append(Exchange(id: id, date: date, operatorText: request, reply: excerpt(reply, limit: 1_200)))
        if checkpoint.recent.count > 6 {
            let old = checkpoint.recent.removeFirst()
            checkpoint.earlier.append(Exchange(id: old.id, date: old.date, operatorText: excerpt(old.operatorText, limit: 160),
                                                reply: excerpt(old.reply, limit: 200)))
            checkpoint.earlier = Array(checkpoint.earlier.suffix(12))
        }
        // Set permissions before rename so even a replacement has no broadly readable interval.
        let temp = directory.appendingPathComponent(UUID().uuidString)
        guard manager.createFile(atPath: temp.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        defer { try? manager.removeItem(at: temp) }
        try JSONEncoder().encode(checkpoint).write(to: temp)
        guard Darwin.rename(temp.path, url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
}

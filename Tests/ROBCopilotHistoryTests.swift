import Foundation

@main
enum ROBCopilotHistoryTests {
    static func main() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let history = ROBCopilotHistory(directory: root)
        let coldStart = try history.recall(account: "operator")
        precondition(coldStart == nil)
        let id = UUID()
        try history.append(id: id, operatorText: "Remember I call the bucket Mango.", reply: "Understood.", account: "operator")
        try history.append(id: id, operatorText: "Duplicate", reply: "Duplicate", account: "operator")
        for i in 1...35 {
            let detail = String(repeating: "dynamic observation 🦾 ", count: 120)
            try history.append(id: UUID(), operatorText: "Turn \(i) \(detail)End \(i)",
                               reply: "Receipt \(i). \(detail)Outcome \(i)", account: "operator")
        }
        let restarted = ROBCopilotHistory(directory: root)
        let restored = try restarted.recall(account: "operator")!
        let archive = try JSONDecoder().decode(ROBCopilotHistory.Checkpoint.self, from: Data(restored.utf8))
        precondition(archive.recent.count == 6 && archive.earlier.count == 12)
        precondition(archive.remembered == ["Remember I call the bucket Mango."])
        precondition(archive.earlier.first!.operatorText.hasPrefix("Turn 18 ") && archive.earlier.last!.reply.hasSuffix("Outcome 29"))
        precondition(archive.recent.first!.operatorText.hasPrefix("Turn 30 ") && archive.recent.last!.reply.hasSuffix("Outcome 35"))
        precondition(restored.utf8.count < 26_000 && !restored.contains("Duplicate"))
        let otherAccount = try restarted.recall(account: "someone else")
        precondition(otherAccount == nil)
        let file = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).first { $0.pathExtension == "json" }!
        let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
        precondition(attrs[.posixPermissions] as? Int == 0o600 && !file.lastPathComponent.contains("operator"))
        let malformed = Data("damaged bytes".utf8)
        try malformed.write(to: file)
        do {
            try history.append(id: UUID(), operatorText: "New request", reply: "New reply", account: "operator")
            fatalError("Overwrote unreadable history")
        } catch {
            let preserved = try Data(contentsOf: file)
            precondition(preserved == malformed)
        }
        print("Cold start, account isolation, compacted history, retained training, restart, permissions and corruption preservation passed.")
    }
}

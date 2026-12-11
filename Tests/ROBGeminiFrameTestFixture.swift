import Foundation

// Compile with ROBGeminiFrameTest.swift. Only synthetic envelopes and photos enter this process.
enum ROBAstraCopilot { static let frameTestPrompt = "Fixture shared visual prompt." }
enum ROBProviderCredentialStore {
    enum Provider { case gemini }
    static func apiKey(for provider: Provider) -> String? { fatalError("Real credential read in fixture") }
}
final class ROBLocalObservationStore {
    static let shared = ROBLocalObservationStore()
    func captureFront(owner: UUID, maximumAge: Double, maximumVisualEdge: Int?, completion: @escaping (Result<[String: Any], Error>) -> Void) {
        fatalError("Real camera in fixture")
    }
    func cancelFrontCapture(owner: UUID) { fatalError("Real camera in fixture") }
}
enum ROBCameraPower { static let isStandby = false }

private final class Socket: ROBGeminiFrameSocket {
    typealias Object = [String: Any]
    var events: [Object]
    var sent = [Object]()
    var closed = false
    var closeReason: String?
    var closeCode = 0
    var httpStatus: Int?
    var receiveError: Error?
    init(_ events: [Object]) { self.events = events }
    func send(_ object: Object) async throws { sent.append(object) }
    func receive() async throws -> Object {
        if let receiveError { throw receiveError }
        guard !events.isEmpty else { throw URLError(.networkConnectionLost) }
        return events.removeFirst()
    }
    func close() { closed = true }
}

@main private enum Fixture {
    typealias Object = [String: Any]
    @MainActor static func main() async {
        let setup: Object = ["setupComplete": [:]]
        let audio: Object = ["modelTurn": ["parts": [["inlineData": ["mimeType": "audio/pcm;rate=24000", "data": "AQI="]]]]]
        let first: Object = ["serverContent": audio.merging(["outputTranscription": ["text": "A fixture"]]) { _, new in new }]
        let last: Object = ["serverContent": ["outputTranscription": ["text": " card."], "turnComplete": true],
                            "usageMetadata": ["totalTokenCount": 40, "promptTokenCount": 29, "responseTokenCount": 11,
                                              "thoughtsTokenCount": 2, "promptTokensDetails": [["modality":"IMAGE","tokenCount":21]],
                                              "responseTokensDetails":[["modality":"AUDIO","tokenCount":11]]]]
        let unknown: Object = ["error": ["code": 404, "message": "models/example is not found for BidiGenerateContent"]]
        let liveCatalog: Object = ["models": [["name":"models/gemini-3.8-live","supportedGenerationMethods":["bidiGenerateContent"]]]]
        func test(_ sockets: [Socket], key: String? = "fixture", old: Bool = false,
                  camera: String = "front", standby: Bool = false, catalog: Object? = nil,
                  http: Int = 200, reads expected: Int = 0, catalogError: Error? = nil) async -> (String, Int) {
            var remaining = sockets, frames = 0, releases = 0, reads = 0
            let client = ROBGeminiFrameTest(credentials: { key }, connect: { request in
                precondition(request.url?.host == "generativelanguage.googleapis.com" && request.url?.query == nil)
                precondition(request.value(forHTTPHeaderField: "x-goog-api-key") == "fixture")
                precondition(!remaining.isEmpty, "Unexpected connection after submission")
                return remaining.removeFirst()
            }, listModels: { request in
                precondition(request.url?.absoluteString == "https://generativelanguage.googleapis.com/v1beta/models?pageSize=1000")
                precondition(request.value(forHTTPHeaderField: "x-goog-api-key") == "fixture")
                reads += 1
                if let catalogError { throw catalogError }
                return (try JSONSerialization.data(withJSONObject: catalog ?? liveCatalog), http)
            }, capture: { _, done in
                frames += 1
                done(.success(["camera": camera, "timestamp_kind": "sensor_capture", "jpeg_base64": "/9j/AA==",
                               "captured_at_ms": Date().timeIntervalSince1970*1000 - (old ? 2_000 : 230)]))
            }, release: { _ in releases += 1 }, standby: { standby })
            let reply = await withCheckedContinuation { continuation in
                client.begin { continuation.resume(returning: $0) }
            }
            precondition(!client.busy && releases == (standby ? 0 : 1) && remaining.isEmpty)
            precondition(sockets.allSatisfy(\.closed) && reads == expected)
            return (reply, frames)
        }
        let normal = Socket([setup, first, last])
        let (receipt, frames) = await test([normal])
        precondition(frames == 1 && receipt.contains("gemini-4-live") && receipt.contains("A fixture card."))
        precondition(receipt.contains("Frame to first audio") && receipt.contains("Frame to complete turn") && receipt.contains("40 total tokens"))
        let sentSetup = normal.sent.first!["setup"] as! Object
        precondition(sentSetup["tools"] == nil && sentSetup["inputAudioTranscription"] == nil)
        let config = sentSetup["generationConfig"] as! Object
        precondition(config["responseModalities"] as? [String] == ["AUDIO"] && config["thinkingConfig"] == nil)
        precondition(config["maxOutputTokens"] as? Int == 128)
        precondition(receipt.contains("Input image 21.") && receipt.contains("Output audio 11.") && receipt.contains("Thoughts 2."))
        precondition(normal.sent.count == 2)
        let input = normal.sent[1]["clientContent"] as! Object
        let turns = input["turns"] as! [Object]
        let parts = turns.first!["parts"] as! [Object]
        precondition(input["turnComplete"] as? Bool == true && turns.count == 1 && turns.first!["role"] as? String == "user")
        precondition(parts.count == 2 && (parts[0]["inlineData"] as! Object)["mimeType"] as? String == "image/jpeg")
        precondition(parts[1]["text"] as? String == ROBAstraCopilot.frameTestPrompt)
        let empty = Socket([setup, ["serverContent":["turnComplete":true]]])
        let noReply = await test([empty])
        precondition(noReply.0.contains("without audio or an output transcript") && !noReply.0.contains("Frame to complete turn"))
        let fallback = Socket([unknown]), accepted = Socket([setup, first, last])
        let second = await test([fallback, accepted], reads: 1)
        precondition(second.0.contains("gemini-3.8-live") && second.1 == 1 && fallback.sent.count == 1)
        let denied = Socket([["error": ["code": 403, "message": "Permission denied"]]])
        let blocked = await test([denied], reads: 1)
        precondition(blocked.1 == 0 && denied.sent.count == 1)
        let unaware = Socket([])
        unaware.httpStatus = 400
        unaware.closeReason = "requested model not found"
        unaware.closeCode = 1008
        let legacy = Socket([setup, first, last])
        let catalog: Object = ["models": [
            ["name":"models/gemini-4-live","supportedGenerationMethods":["generateContent"]],
            ["name":"models/gemini-3.1-flash-live-preview","supportedGenerationMethods":["bidiGenerateContent"]],
            ["name":"models/other","supportedGenerationMethods":["bidiGenerateContent"]]]]
        let discovered = await test([unaware, legacy], catalog: catalog, reads: 1)
        precondition(discovered.0.contains("gemini-3.1-flash-live-preview") && discovered.1 == 1)
        let all: Object = ["models": [
            ["name":"models/gemini-4-live","supportedGenerationMethods":["bidiGenerateContent"]],
            ["name":"models/gemini-3.8-live","supportedGenerationMethods":["bidiGenerateContent"]]]]
        func internalClose(_ detail: String) -> Socket {
            let socket = Socket([])
            socket.httpStatus = 101
            socket.closeCode = 1011
            socket.closeReason = detail
            return socket
        }
        let primaryInternal = internalClose("Internal error encountered.")
        let older = Socket([setup, first, last])
        let afterInternal = await test([primaryInternal, older], catalog: all, reads: 1)
        precondition(afterInternal.0.contains("gemini-3.8-live") && afterInternal.1 == 1 && primaryInternal.sent.count == 1)
        let exhausted = await test([internalClose(""), internalClose("internal server error")], catalog: all, reads: 1)
        precondition(exhausted.1 == 0 && exhausted.0.contains("internal Live server error") && exhausted.0.contains("WebSocket upgrade succeeded"))
        precondition(!exhausted.0.contains("HTTP 101"))
        let serviceUnavailable = Socket([]); serviceUnavailable.httpStatus = 503
        let upgraded = await test([serviceUnavailable, Socket([setup, first, last])], catalog: all, reads: 1)
        precondition(upgraded.1 == 1 && upgraded.0.contains("gemini-3.8-live"))
        for message in ["Your API key was reported as leaked", "API key has been revoked", "permission denied",
                        "API key restriction", "rate limit reached", "your request contains an invalid argument"] {
            let socket = internalClose(message)
            let result = await test([socket], catalog: all, reads: 1)
            precondition(result.1 == 0 && socket.sent.count == 1 && !result.0.contains("internal Live server error"))
        }
        let unsupported = internalClose("maxOutputTokens is not supported by this model")
        let minimal = Socket([setup, first, last])
        let simplified = await test([unsupported, minimal], catalog: all, reads: 1)
        let simpleSetup = minimal.sent[0]["setup"] as! Object
        precondition((simpleSetup["generationConfig"] as! Object)["maxOutputTokens"] == nil && simpleSetup["tools"] == nil)
        precondition(simpleSetup["outputAudioTranscription"] != nil && simpleSetup["model"] as? String == "models/gemini-4-live")
        precondition(simplified.1 == 1 && simplified.0.contains("Google used its default output limit."))
        let forbidden = Socket([]); forbidden.httpStatus = 403
        let invalid: Object = ["error":["status":"INVALID_ARGUMENT","message":"private fixture data",
                                             "details":[["reason":"API_KEY_INVALID","metadata":["secret":"fixture-private"]]]]]
        let badKey = await test([forbidden], catalog: invalid, http: 400, reads: 1)
        precondition(badKey.0.contains("API_KEY_INVALID") && badKey.0.contains("HTTP 400") && badKey.0.contains("HTTP 403"))
        precondition(!badKey.0.contains("private") && badKey.1 == 0)
        let down = Socket([]); down.receiveError = URLError(.cannotFindHost)
        let network = await test([down], reads: 1, catalogError: URLError(.notConnectedToInternet))
        precondition(network.0.contains("DNS") && network.0.contains("no Internet") && network.1 == 0)
        let quota = Socket([unknown])
        let quotaResult = await test([quota], catalog: ["error":["status":"RESOURCE_EXHAUSTED"]], http: 429, reads: 1)
        precondition(quotaResult.0.contains("RESOURCE_EXHAUSTED") && quotaResult.1 == 0)
        let onlyText = Socket([unknown])
        let none = await test([onlyText], catalog: ["models":[["name":"models/gemini-4-live","supportedGenerationMethods":["generateContent"]]]], reads: 1)
        precondition(none.0.contains("no compatible Live model") && none.1 == 0)
        let rejectedSetting = Socket([])
        rejectedSetting.closeReason = "maxOutputTokens is invalid"
        rejectedSetting.closeCode = 1008
        let invalidSetup = await test([rejectedSetting], reads: 1)
        precondition(invalidSetup.0.contains("maxOutputTokens") && invalidSetup.0.contains("WebSocket close 1008") && invalidSetup.1 == 0)
        let lost = Socket([setup, unknown])
        let failed = await test([lost])
        precondition(failed.1 == 1 && failed.0.contains("failed") && lost.sent.count == 2)
        for (old, source) in [(true,"front"),(false,"panorama")] {
            let socket=Socket([setup])
            let result = await test([socket], old: old, camera: source)
            precondition(result.0.contains("fresh") && socket.sent.count == 1)
        }
        let beforeKey = await test([], key: nil)
        precondition(beforeKey.1 == 0 && beforeKey.0 == ROBGeminiFrameTest.missingKey)
        let inStandby = await test([], standby: true)
        precondition(inStandby.1 == 0 && inStandby.0.contains("standby"))
        for cancel in [true, false] {
            var late: ((Result<Object, Error>) -> Void)?
            let socket = Socket([setup])
            let client = ROBGeminiFrameTest(credentials: { "fixture" }, connect: { _ in socket },
                                             capture: { _, done in late = done }, release: { _ in },
                                             standby: { false }, timeLimit: cancel ? 5 : 0.15)
            var results = [String]()
            client.begin { results.append($0) }
            while late == nil { await Task.yield() }
            if cancel { client.cancel() }
            while results.isEmpty { try? await Task.sleep(nanoseconds: 10_000_000) }
            late?(.success([:]))
            await Task.yield()
            precondition(results.count == 1 && !client.busy && socket.closed && socket.sent.count == 1)
        }
        print("PASS Gemini one-frame setup, authority, provenance, timing, output/usage, fallback, cancellation, timeout and no replay.")
    }
}

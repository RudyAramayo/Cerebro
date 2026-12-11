import Foundation

/// An operator-started, single-image Live session. No background sensor subscription or tool connection.
@MainActor
final class ROBGeminiFrameTest {
    static let shared = ROBGeminiFrameTest()
    nonisolated static let missingKey = "Gemini API key unavailable. Save a Google AI Studio key with Cerebro’s Scripts/set-gemini-api-key.sh, then run the test again."
    typealias Frame = [String: Any]
    typealias Capture = (UUID, @escaping (Result<Frame, Error>) -> Void) -> Void
    private let credentials: () -> String?
    private let listModels: (URLRequest) async throws -> (Data, Int)
    private let connect: (URLRequest) -> ROBGeminiFrameSocket
    private let capture: Capture
    private let release: (UUID) -> Void
    private let standby: () -> Bool
    private let timeLimit: TimeInterval
    private var owner: UUID?
    private var finished: ((String) -> Void)?
    private var socket: ROBGeminiFrameSocket?
    private var deadline: DispatchWorkItem?
    private var work: Task<Void, Never>?
    var busy: Bool { owner != nil }

    init(credentials: @escaping () -> String? = {
        let environment = ProcessInfo.processInfo.environment
        if let key = environment["GEMINI_API_KEY"]?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty { return key }
        return ROBProviderCredentialStore.apiKey(for: .gemini)
    }, connect: @escaping (URLRequest) -> ROBGeminiFrameSocket = { ROBGeminiFrameWebSocket(request: $0) },
         listModels: @escaping (URLRequest) async throws -> (Data, Int) = ROBGeminiFrameWebSocket.listModels,
         capture: @escaping Capture = { owner, done in
             ROBLocalObservationStore.shared.captureFront(owner: owner, maximumAge: 1200, maximumVisualEdge: 640, completion: done)
         }, release: @escaping (UUID) -> Void = { ROBLocalObservationStore.shared.cancelFrontCapture(owner: $0) },
         standby: @escaping () -> Bool = { ROBCameraPower.isStandby }, timeLimit: TimeInterval = 45) {
        self.credentials = credentials
        self.connect = connect
        self.listModels = listModels
        self.capture = capture
        self.release = release
        self.standby = standby
        self.timeLimit = timeLimit
    }

    func begin(prompt: String = ROBAstraCopilot.frameTestPrompt, completion: @escaping (String) -> Void) {
        guard !busy else { completion("A Gemini one-frame test is already running."); return }
        guard prompt == ROBAstraCopilot.frameTestPrompt else { completion("Use the standard one-frame comparison prompt."); return }
        guard !standby() else { completion("Cameras are in standby."); return }
        let id = UUID()
        owner = id
        finished = completion
        let timeout = DispatchWorkItem { [weak self] in self?.finish(id, "Gemini Live timed out before a complete reply.") }
        deadline = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + timeLimit, execute: timeout)
        let readKey = credentials
        work = Task {
            let key = await Task.detached(priority: .userInitiated) { readKey() }.value
            guard owner == id else { return }
            guard let key, !key.isEmpty else { finish(id, Self.missingKey); return }
            await open(id: id, key: key, model: "gemini-4-live")
        }
    }

    func cancel() {
        if let owner { finish(owner, "Gemini one-frame test stopped.") }
    }

    private func open(id: UUID, key: String, model: String, alternatives: [String]? = nil, omitted: Set<String> = []) async {
        guard owner == id else { return }
        let url = URL(string: "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent")!
        var request = URLRequest(url: url)
        request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        let connection = connect(request)
        socket = connection
        do {
            var config: Frame = ["responseModalities": ["AUDIO"]]
            if !omitted.contains("maxOutputTokens") { config["maxOutputTokens"] = 128 }
            var setup: Frame = ["model": "models/" + model, "generationConfig": config]
            if !omitted.contains("outputAudioTranscription") { setup["outputAudioTranscription"] = Frame() }
            try await connection.send(["setup": setup])
            while owner == id {
                let event = try await connection.receive()
                guard owner == id else { return }
                try Self.check(event)
                if event["setupComplete"] is [String: Any] {
                    guard !standby() else { finish(id, "Cameras are in standby."); return }
                    capture(id) { [weak self] result in
                        guard let self, self.owner == id else { return }
                        switch result {
                        case .failure(let error): self.finish(id, error.localizedDescription)
                        case .success(let frame):
                            self.work = Task { await self.sendFrame(frame, id: id, model: model, omitted: omitted, over: connection) }
                        }
                    }
                    return
                }
            }
        } catch {
            guard owner == id else { return }
            let failure = ROBGeminiLiveFailure(error, socket: connection)
            connection.close()
            socket = nil
            let issue = "\(model) setup failed. " + failure.summary
            func recover(_ remaining: [String], currentListed: Bool, detail: String) async {
                if let field = failure.unsupportedField, currentListed, !omitted.contains(field) {
                    // Retry only a specifically unsupported optional setup field, before capture.
                    await open(id: id, key: key, model: model, alternatives: remaining, omitted: omitted.union([field]))
                } else if !failure.blocksFallback, failure.mayUseAlternative || !currentListed, let next = remaining.first {
                    await open(id: id, key: key, model: next, alternatives: Array(remaining.dropFirst()))
                } else {
                    finish(id, issue + detail)
                }
            }
            if let alternatives {
                await recover(alternatives, currentListed: true, detail: "")
                return
            }
            // Ask the same Google project which models actually support Live. Only setup can fall back.
            var catalogRequest = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/models?pageSize=1000")!)
            catalogRequest.setValue(key, forHTTPHeaderField: "x-goog-api-key")
            do {
                let (data, status) = try await listModels(catalogRequest)
                guard owner == id else { return }
                guard data.count <= 4_000_000 else { finish(id, issue + " The Google model list exceeded the size limit."); return }
                let catalog = (try? JSONSerialization.jsonObject(with: data)) as? Frame
                guard (200...299).contains(status) else {
                    let apiError = ROBGeminiLiveFailure.googleError(catalog?["error"] as? Frame, http: status)
                    finish(id, "Google model list failed. " + apiError.summary + " Earlier setup: " + failure.summary)
                    return
                }
                guard let models = catalog?["models"] as? [Frame] else {
                    finish(id, issue + " Google returned an unreadable model list."); return
                }
                let available = Self.supportedModels(models)
                let remaining = available.filter { $0 != model }
                let reported = available.isEmpty ? " Google listed no compatible Live model on this page." :
                    " Google lists " + available.joined(separator: ", ") + " for Live."
                await recover(remaining, currentListed: available.contains(model), detail: reported)
            } catch {
                let catalogIssue = ROBGeminiLiveFailure(error, socket: nil)
                finish(id, issue + " Model list: " + catalogIssue.summary)
            }
        }
    }

    private func sendFrame(_ frame: Frame, id: UUID, model: String, omitted: Set<String>, over connection: ROBGeminiFrameSocket) async {
        guard owner == id else { return }
        do {
            guard !standby() else { finish(id, "Cameras are in standby."); return }
            let now = Date().timeIntervalSince1970 * 1000
            guard frame["camera"] as? String == "front", frame["timestamp_kind"] as? String == "sensor_capture",
                  let timestamp = frame["captured_at_ms"] as? Double, (0...1200).contains(now - timestamp),
                  let jpeg = frame["jpeg_base64"] as? String, jpeg.hasPrefix("/9j/"), jpeg.utf8.count <= 6_000_000 else {
                finish(id, "The front camera did not provide a fresh, sensor-timed JPEG."); return
            }
            let sensorUptime = ProcessInfo.processInfo.systemUptime - (now - timestamp) / 1000
            let parts: [Frame] = [
                ["inlineData": ["mimeType": "image/jpeg", "data": jpeg]],
                ["text": ROBAstraCopilot.frameTestPrompt]
            ]
            // A discrete user turn keeps the short prompt and its single photo together.
            try await connection.send(["clientContent": ["turns": [["role": "user", "parts": parts]], "turnComplete": true]])
            var transcript = "", firstAudio: Int?
            var usage = Frame()
            while owner == id {
                let event = try await connection.receive()
                let elapsed = Int(((ProcessInfo.processInfo.systemUptime - sensorUptime) * 1000).rounded())
                guard owner == id else { return }
                try Self.check(event)
                if let metadata = event["usageMetadata"] as? Frame {
                    usage.merge(metadata) { _, latest in latest }
                }
                guard let content = event["serverContent"] as? Frame else { continue }
                if content["interrupted"] as? Bool == true { finish(id, "Gemini Live interrupted the one-frame reply."); return }
                if firstAudio == nil, let turn = content["modelTurn"] as? Frame, let parts = turn["parts"] as? [Frame],
                   parts.contains(where: Self.hasAudio) { firstAudio = elapsed }
                if let output = content["outputTranscription"] as? Frame, let text = output["text"] as? String {
                    guard transcript.utf8.count + text.utf8.count <= 32_768 else {
                        finish(id, "Gemini Live exceeded the one-frame transcript limit."); return
                    }
                    transcript += text
                }
                if content["turnComplete"] as? Bool == true, content["interactionStatus"] as? String != "IN_PROGRESS" {
                    let reply = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard firstAudio != nil || !reply.isEmpty else {
                        finish(id, "\(model) ended the turn without audio or an output transcript.")
                        return
                    }
                    var receipt = "\(model). " + (firstAudio.map { "Frame to first audio \($0) ms." } ?? "First audio unavailable.")
                    receipt += " Frame to complete turn \(elapsed) ms." + Self.usageSummary(usage)
                    if omitted.contains("maxOutputTokens") { receipt += " Google used its default output limit." }
                    receipt += reply.isEmpty ? " Output transcript unavailable." : " " + reply
                    finish(id, receipt)
                    return
                }
            }
        } catch {
            guard owner == id else { return }
            finish(id, "\(model) one-frame turn failed. " + ROBGeminiLiveFailure(error, socket: connection).summary)
        }
    }

    private static func count(_ value: Any?) -> Int? {
        guard let value = value as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(), value.intValue >= 0 else { return nil }
        return value.intValue
    }
    private static func usageSummary(_ usage: Frame) -> String {
        var text = count(usage["totalTokenCount"]).map { " Google reported \($0) total tokens." } ?? ""
        for (key, label) in [("promptTokenCount", "Input"), ("responseTokenCount", "Output"), ("thoughtsTokenCount", "Thoughts")] {
            if let number = count(usage[key]) { text += " \(label) \(number)." }
        }
        for (key, label) in [("promptTokensDetails", "Input"), ("responseTokensDetails", "Output")] {
            guard let details = usage[key] as? [Frame] else { continue }
            for detail in details {
                guard let modality = detail["modality"] as? String, ["TEXT", "AUDIO", "IMAGE", "VIDEO"].contains(modality),
                      let number = count(detail["tokenCount"]) else { continue }
                text += " \(label) \(modality.lowercased()) \(number)."
            }
        }
        return text
    }
    private static func hasAudio(_ part: Frame) -> Bool {
        guard let inline = part["inlineData"] as? Frame, let mime = inline["mimeType"] as? String,
              mime.hasPrefix("audio/"), let data = inline["data"] as? String,
              let bytes = Data(base64Encoded: data), !bytes.isEmpty else { return false }
        return true
    }
    private static func check(_ event: Frame) throws {
        if let error = event["error"] as? Frame {
            throw ROBGeminiLiveFailure.googleError(error, http: nil)
        }
        if event["toolCall"] != nil || event["goAway"] != nil {
            throw NSError(domain: "GeminiLive", code: -2, userInfo: [NSLocalizedDescriptionKey: "unexpected session event"])
        }
    }
    private static func supportedModels(_ models: [Frame]) -> [String] {
        let live: Set<String> = Set(models.compactMap { entry in
            guard let methods = entry["supportedGenerationMethods"] as? [String],
                  methods.contains(where: { $0.caseInsensitiveCompare("bidiGenerateContent") == .orderedSame }),
                  let name = entry["name"] as? String, name.hasPrefix("models/") else { return nil }
            return String(name.dropFirst("models/".count))
        })
        let preferences = ["gemini-4-live", "gemini-3.8-live", "gemini-3.1-flash-live-preview",
                           "gemini-2.5-flash-native-audio-preview-12-2025", "gemini-2.5-flash-native-audio-preview-09-2025"]
        return preferences.filter(live.contains)
    }
    private func finish(_ id: UUID, _ result: String) {
        guard owner == id else { return }
        owner = nil
        work?.cancel()
        work = nil
        deadline?.cancel()
        deadline = nil
        release(id)
        socket?.close()
        socket = nil
        let completion = finished
        finished = nil
        completion?(result)
    }
}

protocol ROBGeminiFrameSocket: AnyObject {
    func send(_ envelope: [String: Any]) async throws
    func receive() async throws -> [String: Any]
    var closeReason: String? { get }
    var closeCode: Int { get }
    var httpStatus: Int? { get }
    func close()
}

private final class ROBGeminiFrameWebSocket: ROBGeminiFrameSocket {
    private let session: URLSession
    private let task: URLSessionWebSocketTask

    init(request: URLRequest) {
        session = Self.privateSession()
        task = session.webSocketTask(with: request)
        task.maximumMessageSize = 4 * 1024 * 1024
        task.resume()
    }
    private static func privateSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 12
        return URLSession(configuration: config, delegate: RefuseRedirects(), delegateQueue: nil)
    }
    static func listModels(_ request: URLRequest) async throws -> (Data, Int) {
        let session = privateSession()
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http.statusCode)
    }
    var closeCode: Int { task.closeCode.rawValue }
    var httpStatus: Int? { (task.response as? HTTPURLResponse)?.statusCode }
    private final class RefuseRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    }
    var closeReason: String? { task.closeReason.flatMap { String(data: $0, encoding: .utf8) } }
    func send(_ envelope: [String: Any]) async throws {
        let data = try JSONSerialization.data(withJSONObject: envelope)
        try await task.send(.string(String(decoding: data, as: UTF8.self)))
    }
    func receive() async throws -> [String: Any] {
        let data: Data
        switch try await task.receive() {
        case .data(let value): data = value
        case .string(let value): data = Data(value.utf8)
        @unknown default: throw URLError(.cannotParseResponse)
        }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw URLError(.cannotParseResponse) }
        return object
    }
    func close() {
        task.cancel(with: .normalClosure, reason: nil)
        session.invalidateAndCancel()
    }
}

/// Whitelist the diagnostics shown to the operator. Request URLs, Google messages and ErrorInfo metadata may contain secrets.
private struct ROBGeminiLiveFailure: Error {
    var summary: String
    var mayUseAlternative: Bool
    var blocksFallback: Bool
    var unsupportedField: String?

    init(_ error: Error, socket: ROBGeminiFrameSocket?) {
        let ns = error as NSError
        let http = socket?.httpStatus.flatMap { $0 >= 300 ? $0 : nil }
        if let known = error as? Self { self = known }
        else if let reason = socket?.closeReason, !reason.isEmpty {
            self = Self.googleError(["message": reason], http: http)
        } else if let http, http >= 300 {
            self = Self.googleError(nil, http: http)
        } else if ns.domain == NSURLErrorDomain {
            let reason: String
            switch URLError.Code(rawValue: ns.code) {
            case .cannotFindHost, .dnsLookupFailed: reason = "DNS could not resolve the Google host."
            case .cannotConnectToHost: reason = "The connection to the Google host was refused."
            case .networkConnectionLost: reason = "The connection to Google closed unexpectedly."
            case .notConnectedToInternet: reason = "macOS reports no Internet connection."
            case .timedOut: reason = "The connection to Google timed out."
            case .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted,
                 .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid: reason = "macOS could not verify the secure connection to Google."
            case .badServerResponse: reason = "Google did not accept the network request."
            default: reason = "The Google network request failed."
            }
            self.init(summary: "\(reason) URL error \(ns.code).", mayUseAlternative: false, blocksFallback: false)
        } else {
            self.init(summary: "The connection ended (code \(ns.code)).", mayUseAlternative: false, blocksFallback: false)
        }
        if let socket, socket.closeCode != 0 {
            if socket.closeCode == 1011, !blocksFallback, unsupportedField == nil {
                summary = "Google reported an internal Live server error."
                mayUseAlternative = true
            }
            summary += " WebSocket close \(socket.closeCode)."
        }
        if socket?.httpStatus == 101 { summary += " WebSocket upgrade succeeded." }
        if let http, http != 0, !summary.contains("HTTP \(http)") { summary += " HTTP \(http)." }
    }

    private init(summary: String, mayUseAlternative: Bool, blocksFallback: Bool, unsupportedField: String? = nil) {
        self.unsupportedField = unsupportedField
        self.summary = summary
        self.mayUseAlternative = mayUseAlternative
        self.blocksFallback = blocksFallback
    }

    static func googleError(_ error: [String: Any]?, http: Int?) -> Self {
        let code = http ?? error?["code"] as? Int
        let raw = (error?["message"] as? String ?? "").lowercased()
        let statuses = ["INVALID_ARGUMENT", "FAILED_PRECONDITION", "UNAUTHENTICATED", "PERMISSION_DENIED",
                        "RESOURCE_EXHAUSTED", "NOT_FOUND", "UNIMPLEMENTED", "UNAVAILABLE", "INTERNAL", "DEADLINE_EXCEEDED"]
        let status = (error?["status"] as? String).flatMap { statuses.contains($0) ? $0 : nil }
        let allowedReasons = ["API_KEY_INVALID", "API_KEY_EXPIRED", "API_KEY_SERVICE_BLOCKED", "API_KEY_IP_ADDRESS_BLOCKED",
                              "API_KEY_HTTP_REFERRER_BLOCKED", "API_KEY_ANDROID_APP_BLOCKED", "API_KEY_IOS_APP_BLOCKED",
                              "SERVICE_DISABLED", "BILLING_DISABLED", "CONSUMER_SUSPENDED", "RATE_LIMIT_EXCEEDED", "QUOTA_EXCEEDED"]
        let reasons = (error?["details"] as? [[String: Any]] ?? []).compactMap { $0["reason"] as? String }
        let reason = reasons.first(where: allowedReasons.contains)
        let unsupported = ["not supported", "unsupported", "unknown field", "unknown name", "unrecognized field",
                           "does not support", "not enabled for this model"].contains(where: raw.contains)
        var blocks = true, unavailable = false
        var field: String?
        let instruction: String
        if raw.contains("key"), raw.contains("leak") || raw.contains("revok") || raw.contains("compromised") {
            instruction = "Google reported a leaked or revoked API key. Replace it with a new Google AI Studio key in Cerebro’s login Keychain."
        } else if reason == "API_KEY_INVALID" || reason == "API_KEY_EXPIRED" || raw.contains("api key not valid") || raw.contains("api key expired") || raw.contains("invalid api key") || raw.contains("unauthenticated") || code == 401 {
            instruction = "Replace the Gemini API key in Cerebro’s login Keychain with an active Google AI Studio key."
        } else if reason == "SERVICE_DISABLED" || raw.contains("api has not been used in project") || raw.contains("api is disabled") {
            instruction = "Enable the Generative Language API in the key’s Google Cloud project."
        } else if reason == "BILLING_DISABLED" || reason == "CONSUMER_SUSPENDED" {
            instruction = "Check billing and project status in Google Cloud."
        } else if reason?.hasPrefix("API_KEY_") == true || code == 403 || status == "PERMISSION_DENIED" ||
                    ["permission denied", "permission_denied", "api key restriction", "requests from this", "not authorized", "forbidden"].contains(where: raw.contains) {
            instruction = "Check the key’s API and application restrictions and the Google project’s Live access."
        } else if code == 429 || status == "RESOURCE_EXHAUSTED" || reason?.contains("QUOTA") == true || reason == "RATE_LIMIT_EXCEEDED" || raw.contains("quota") || raw.contains("rate limit") || raw.contains("resource exhausted") {
            instruction = "Google reported a quota or rate limit. Check Gemini API usage for this project."
        } else if raw.contains("maxoutputtokens") || raw.contains("max_output_tokens") {
            instruction = "Google rejected the maxOutputTokens setting for this model."
            if unsupported { field = "maxOutputTokens" }
        } else if raw.contains("outputaudiotranscription") || raw.contains("output_audio_transcription") {
            instruction = "Google rejected output audio transcription for this model."
            if unsupported { field = "outputAudioTranscription" }
        } else if raw.contains("turncoverage") || raw.contains("turn_coverage") {
            instruction = "Google rejected the turnCoverage setting for this model."
        } else if raw.contains("model") && ["not found", "unknown model", "not supported", "does not exist"].contains(where: raw.contains)
                    || status == "NOT_FOUND" || code == 404 {
            instruction = "Google did not offer the requested Live model."
            blocks = false
            unavailable = true
        } else if code == 400 || status == "INVALID_ARGUMENT" || raw.contains("invalid argument") || raw.contains("invalid request") {
            instruction = "Google reported an invalid request."
        } else if code.map({ (500...599).contains($0) }) == true || status == "INTERNAL" || status == "UNAVAILABLE" ||
                    ["internal error", "server error", "internal server", "service unavailable", "temporarily unavailable"].contains(where: raw.contains) {
            instruction = "Google reported an internal Live server error."
            blocks = false
            unavailable = true
        } else {
            instruction = "Google closed the request without a recognized diagnostic."
            blocks = false
        }
        let tags = [(code.map { "HTTP \($0)" }), status, reason].compactMap { $0 }.joined(separator: ", ")
        return Self(summary: tags.isEmpty ? instruction : "\(instruction) (\(tags))", mayUseAlternative: unavailable, blocksFallback: blocks, unsupportedField: field)
    }
}

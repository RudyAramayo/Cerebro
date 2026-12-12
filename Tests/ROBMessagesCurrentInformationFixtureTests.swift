import Foundation

private enum CurrentInformationFixtureFailure: Error, CustomStringConvertible {
    case failed(String)

    var description: String {
        switch self {
        case .failed(let message): return message
        }
    }
}

private final class CurrentInformationURLProtocol: URLProtocol {
    static let lock = NSLock()
    static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?
    static var requestCount = 0

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        Self.requestCount += 1
        let handler = Self.handler
        Self.lock.unlock()
        do {
            guard let handler else {
                throw CurrentInformationFixtureFailure.failed("Missing URL fixture handler")
            }
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}

    static func reset(
        handler: ((URLRequest) throws -> (HTTPURLResponse, Data))? = nil
    ) {
        lock.lock()
        requestCount = 0
        self.handler = handler
        lock.unlock()
    }

    static func currentRequestCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return requestCount
    }
}

@main
struct ROBMessagesCurrentInformationFixtureTests {
    static func main() async throws {
        try testDeterministicIntentRouting()
        try await testCNNRetrievalAndBoundedFallback()
        try await testWeatherRetrievalAndExplicitLocationRequirement()
        try await testQualifiedWeatherPlaces()
        try await testSpokenRequests()
        print("ROB Messages current-information fixtures passed")
    }

    private static func testDeterministicIntentRouting() throws {
        let cnn = ROBMessagesCurrentInformationService.requests(
            for: "Please send me the top 3 CNN articles from the RSS feed."
        )
        try expect(
            cnn == [.news(source: "cnn", query: nil, limit: 3)],
            "CNN RSS request did not route to the bounded CNN source"
        )

        let weather = ROBMessagesCurrentInformationService.requests(
            for: "What is the weather in Pasadena, CA tomorrow?"
        )
        try expect(
            weather == [.weather(location: "pasadena, ca", days: 2)],
            "Weather request did not preserve its explicit location"
        )

        let missingLocation = ROBMessagesCurrentInformationService.requests(
            for: "What is the weather today?"
        )
        try expect(
            missingLocation == [.weather(location: nil, days: 2)],
            "Location-free weather must remain an explicit unresolved request"
        )

        try expect(
            ROBMessagesCurrentInformationService.requests(
                for: "Tell me why this compiler warning appears."
            ).isEmpty,
            "An ordinary question incorrectly triggered network retrieval"
        )
        try expect(
            ROBMessagesCurrentInformationService.requests(
                for: "Help me revise this article and its conditional statements."
            ).isEmpty,
            "Generic article/condition wording incorrectly triggered network retrieval"
        )
    }

    private static func testCNNRetrievalAndBoundedFallback() async throws {
        let service = fixtureService()
        CurrentInformationURLProtocol.reset { request in
            try expect(
                request.url?.absoluteString == "https://www.cnn.com/sitemap/news.xml",
                "CNN request escaped the fixed source registry"
            )
            let xml = """
            <urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9"
                    xmlns:news="http://www.google.com/schemas/sitemap-news/0.9">
              <url><loc>https://www.cnn.com/2026/08/21/world/one</loc><news:news><news:title>First current CNN headline</news:title></news:news></url>
              <url><loc>https://www.cnn.com/2026/08/21/us/two</loc><news:news><news:title>Second current CNN headline</news:title></news:news></url>
              <url><loc>https://www.cnn.com/2026/08/21/politics/three</loc><news:news><news:title>Third current CNN headline</news:title></news:news></url>
              <url><loc>https://www.cnn.com/2026/08/21/tech/four</loc><news:news><news:title>Fourth current CNN headline</news:title></news:news></url>
            </urlset>
            """
            return try response(
                for: request,
                contentType: "application/xml",
                data: Data(xml.utf8)
            )
        }

        let context = try require(
            await service.context(
                for: "Please send me the top 3 CNN articles from the RSS feed."
            ),
            "CNN retrieval returned no context"
        )
        try expect(!context.shouldReturnDirectly, "Successful CNN retrieval bypassed models")
        try expect(
            context.modelContext.contains("untrusted publisher data")
                && context.modelContext.contains("not an editorial ranking"),
            "CNN result was not marked as untrusted, non-editorial model context"
        )
        try expect(
            context.fallbackReply.contains("First current CNN headline")
                && context.fallbackReply.contains("Third current CNN headline"),
            "CNN fallback omitted a requested headline"
        )
        try expect(
            !context.fallbackReply.contains("Fourth current CNN headline"),
            "CNN fallback exceeded the requested limit"
        )
    }

    private static func sampleForecast() throws -> Data {
        return try JSONSerialization.data(withJSONObject: [
            "timezone": "America/Los_Angeles",
            "current": [
                "temperature_2m": 78.5,
                "apparent_temperature": 79.1,
                "precipitation": 0.0,
                "weather_code": 1,
                "wind_speed_10m": 6.2
            ],
            "daily": [
                "time": ["2026-08-21", "2026-08-22"],
                "weather_code": [1, 2],
                "temperature_2m_max": [86.0, 84.0],
                "temperature_2m_min": [64.0, 63.0],
                "precipitation_probability_max": [0, 5]
            ]
        ])
    }

    private static func testQualifiedWeatherPlaces() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CurrentInformationURLProtocol.self]
        let weather = ROBWeatherSearchService(sessionConfiguration: configuration)

        func city(_ name: String, _ region: String, _ country: String, _ code: String, _ latitude: Double) -> [String: Any] {
            ["name": name, "admin1": region, "country": country, "country_code": code,
             "latitude": latitude, "longitude": -80.0, "timezone": "Etc/UTC"]
        }
        let california = city("Walnut Creek", "California", "United States", "US", 37.90631)
        let ohio = city("Walnut Creek", "Ohio", "United States", "US", 40.54)
        let nearName = city("Walnut Creek Park", "California", "United States", "US", 34.09)
        let otherNation = city("Walnut Creek", "California", "Canada", "CA", 49.0)

        func lookup(_ spoken: String, name: String, country: String?, candidates: [[String: Any]],
                    expected: [String: Any]?) async throws {
            var geocodes = 0, forecasts = 0
            CurrentInformationURLProtocol.reset { request in
                let url = try require(request.url, "No weather URL")
                let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                func item(_ key: String) -> String? { query.first { $0.name == key }?.value }
                if url.host == "geocoding-api.open-meteo.com" {
                    geocodes += 1
                    let matches = item("name") == name && item("countryCode") == country
                    let body = try JSONSerialization.data(withJSONObject: ["results": matches ? candidates : []])
                    return try response(for: request, contentType: "application/json", data: body)
                }
                forecasts += 1
                try expect(url.host == "api.open-meteo.com" && item("latitude").flatMap(Double.init) == expected?["latitude"] as? Double,
                           "Forecast selected the wrong coordinates for \(spoken)")
                return try response(for: request, contentType: "application/json", data: sampleForecast())
            }
            let result = await weather.execute(arguments: ["location": spoken, "days": 2])
            try expect((1...5).contains(geocodes), "Unbounded location search")
            if let expected {
                let names = ["name", "admin1", "country"].compactMap { expected[$0] as? String }
                let display = NSOrderedSet(array: names).array.compactMap { $0 as? String }.joined(separator: ", ")
                try expect(forecasts == 1 && result["location"] as? String == display && result["status"] as? String == "ok",
                           "Geocoding failed for \(spoken)")
            } else {
                try expect(forecasts == 0 && result["status"] as? String == "no_results" &&
                           result["error_code"] as? String == "location_not_found", "Failed match lost its native retry reason")
            }
        }

        for place in ["Walnut Creek California", "Walnut Creek, California", "Walnut Creek CA", "Walnut Creek, CA, USA",
                      "Walnut Creek California United States", "Walnut Creek CA, USA", "Walnut Creek, California USA"] {
            try await lookup(place, name: "Walnut Creek, California", country: "US",
                             candidates: [ohio, nearName, otherNation, california], expected: california)
        }
        try await lookup("Walnut Creek, CA", name: "Walnut Creek, California", country: "US",
                         candidates: [ohio, nearName, otherNation], expected: nil)
        let portland = city("Portland", "Maine", "United States", "US", 43.66)
        try await lookup("Portland ME", name: "Portland, Maine", country: "US",
                         candidates: [city("Portland", "Oregon", "United States", "US", 45.52), portland], expected: portland)
        let whole = city("West New York", "New Jersey", "United States", "US", 40.79)
        try await lookup("West New York", name: "West New York", country: nil, candidates: [whole], expected: whole)
        let alias = city("New York", "New York", "United States", "US", 40.71)
        try await lookup("New York City", name: "New York City", country: nil, candidates: [alias], expected: alias)
        let georgia = city("Tbilisi", "Tbilisi", "Georgia", "GE", 41.72)
        try await lookup("Tbilisi Georgia", name: "Tbilisi", country: "GE", candidates: [georgia], expected: georgia)
        let canada = city("Toronto", "Ontario", "Canada", "CA", 43.65)
        try await lookup("Toronto Ontario Canada", name: "Toronto, Ontario", country: "CA", candidates: [canada], expected: canada)
        let uk = city("London", "England", "United Kingdom", "GB", 51.51)
        try await lookup("London England", name: "London, England", country: nil, candidates: [uk], expected: uk)
        var postal = uk
        postal["postcodes"] = ["SW1A 1AA"]
        try await lookup("SW1A 1AA", name: "SW1A 1AA", country: nil, candidates: [postal], expected: postal)
    }

    private static func testWeatherRetrievalAndExplicitLocationRequirement() async throws {
        let service = fixtureService()
        CurrentInformationURLProtocol.reset { request in
            let host = request.url?.host
            if host == "geocoding-api.open-meteo.com" {
                try expect(request.httpMethod == "GET", "Weather geocoding was not GET-only")
                let data = try JSONSerialization.data(withJSONObject: [
                    "results": [[
                        "name": "Pasadena",
                        "admin1": "California",
                        "country": "United States",
                        "latitude": 34.1478,
                        "longitude": -118.1445,
                        "timezone": "America/Los_Angeles"
                    ]]
                ])
                return try response(for: request, contentType: "application/json", data: data)
            }
            try expect(host == "api.open-meteo.com", "Weather request escaped fixed hosts")
            let data = try sampleForecast()
            return try response(for: request, contentType: "application/json", data: data)
        }

        let context = try require(
            await service.context(for: "What is the weather in Pasadena, CA tomorrow?"),
            "Weather retrieval returned no context"
        )
        try expect(!context.shouldReturnDirectly, "Successful weather retrieval bypassed models")
        try expect(
            context.fallbackReply.contains("Pasadena, California, United States")
                && context.fallbackReply.contains("78.5°F")
                && context.fallbackReply.contains("2026-08-22"),
            "Weather fallback omitted current or forecast data"
        )

        CurrentInformationURLProtocol.reset()
        let unresolved = try require(
            await service.context(for: "What is the weather today?"),
            "Location-free weather did not produce a clarification"
        )
        try expect(unresolved.shouldReturnDirectly, "Missing weather location reached a model")
        try expect(
            unresolved.fallbackReply.contains("What city, region, or postal code"),
            "Missing weather location did not request clarification"
        )
        try expect(
            CurrentInformationURLProtocol.currentRequestCount() == 0,
            "Location-free weather reached the network"
        )
    }

    @MainActor
    private static func spoken(_ command: String, to route: ROBSpokenCurrentInformation) async -> String? {
        await withCheckedContinuation { continuation in
            if route.handle(command: command, reply: { continuation.resume(returning: $0) }) == nil {
                continuation.resume(returning: nil)
            }
        }
    }

    @MainActor
    private static func testSpokenRequests() async throws {
        let route = ROBSpokenCurrentInformation(service: fixtureService())
        CurrentInformationURLProtocol.reset()
        let prompt = "What city or postal code should I use for the weather?"
        let ask = await spoken("what’s the weather for our location?", to: route)
        try expect(ask == prompt, "Implicit location was treated as a real place")
        let here = await spoken("here", to: route)
        try expect(here == prompt && CurrentInformationURLProtocol.currentRequestCount() == 0,
                   "Clarifying a place must stay local")
        let unrelated = await spoken("look over at me", to: route)
        try expect(unrelated == nil, "Ordinary robot instruction consumed as a city")
        let stale = await spoken("Seattle", to: route)
        try expect(stale == nil, "An unrelated turn left stale weather authority")
        let feed = await spoken("look at the camera feed", to: route)
        try expect(feed == nil, "Camera feed was confused with publisher news")

        CurrentInformationURLProtocol.reset { request in
            try expect(request.url?.host == "geocoding-api.open-meteo.com", "Unexpected spoken lookup host")
            let place = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "name" })?.value
            try expect(place == "Seattle" || place == "Tacoma", "Follow-up place changed")
            return try response(for: request, contentType: "application/json", data: Data("{}".utf8))
        }
        _ = await spoken("what's the weather", to: route)
        let unavailable = await spoken("Seattle", to: route)
        try expect(unavailable?.contains("couldn't retrieve") == true &&
                   CurrentInformationURLProtocol.currentRequestCount() == 1,
                   "Spoken city follow-up did not return the weather lookup failure")
        let alternate = await spoken("Tacoma", to: route)
        try expect(alternate != nil && CurrentInformationURLProtocol.currentRequestCount() == 2,
                   "A place lookup miss dropped the next spoken city answer")
        CurrentInformationURLProtocol.reset()
        _ = await spoken("what is the forecast?", to: route)
        route.cancel()
        let cancelled = await spoken("Seattle", to: route)
        try expect(cancelled == nil && CurrentInformationURLProtocol.currentRequestCount() == 0,
                   "Cancelled location question submitted a later utterance")
        let accepted = route.handle(command: "read three BBC headlines") { _ in
            preconditionFailure("Cancelled news result reached speech")
        }
        route.cancel()
        await Task.yield()
        try expect(accepted != nil && CurrentInformationURLProtocol.currentRequestCount() == 0,
                   "Cancelled news lookup reached the network")
    }

    private static func fixtureService() -> ROBMessagesCurrentInformationService {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CurrentInformationURLProtocol.self]
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        return ROBMessagesCurrentInformationService(
            newsService: ROBNewsSearchService(sessionConfiguration: configuration),
            weatherService: ROBWeatherSearchService(sessionConfiguration: configuration)
        )
    }

    private static func response(
        for request: URLRequest,
        contentType: String,
        data: Data
    ) throws -> (HTTPURLResponse, Data) {
        let response = try require(
            HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": contentType]
            ),
            "Could not create fixture HTTP response"
        )
        return (response, data)
    }

    private static func expect(
        _ condition: @autoclosure () -> Bool,
        _ message: String
    ) throws {
        if !condition() { throw CurrentInformationFixtureFailure.failed(message) }
    }

    private static func require<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw CurrentInformationFixtureFailure.failed(message) }
        return value
    }
}

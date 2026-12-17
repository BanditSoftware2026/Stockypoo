//
//   LondonStrategicEdgeMCPSession .swift
//  Stockypoo
//
//  Created by graeme carmichael on 17/12/2026.
//

import Foundation

/// One MCP conversation: owns the session ID and JSON-RPC request IDs.
final class LondonStrategicEdgeMCPSession {
    private static let endpoint = URL(string: "https://mcp.londonstrategicedge.com/mcp")!
    private static let protocolVersion = "2025-03-26"
    private static let gateKey = "london-strategic-edge-mcp"
    private static let requestGate = ProviderRequestGate(minimumInterval: 1.05)

    private let apiKey: String
    private let urlSession: URLSession
    private var sessionID: String?
    private var nextRequestID = 1

    init(apiKey: String, urlSession: URLSession) {
        self.apiKey = apiKey
        self.urlSession = urlSession
    }

    // MARK: - MCP operations

    func initialize() async throws {
        _ = try await request(
            method: "initialize",
            params: [
                "protocolVersion": Self.protocolVersion,
                "capabilities": [String: Any](),
                "clientInfo": ["name": "Stockypoo", "version": "1.0"]
            ]
        )
        // Notifications have no ID.
        _ = try await post(["jsonrpc": "2.0", "method": "notifications/initialized"])
    }

    /// Calls a tool and returns its JSON object result.
    func callTool(_ name: String, arguments: [String: Any]) async throws -> [String: Any] {
        let response = try await request(
            method: "tools/call",
            params: ["name": name, "arguments": arguments]
        )
        guard let result = response["result"] as? [String: Any] else {
            throw LondonStrategicEdgeError.invalidMCPResponse(
                "MCP tools/call \(name) returned no result object. Keys: \(response.keys.sorted().joined(separator: ", "))."
            )
        }

        let content = result["content"] as? [[String: Any]]

        if (result["isError"] as? Bool) == true {
            let message = content?
                .compactMap { $0["text"] as? String }
                .joined(separator: " ")
            throw LondonStrategicEdgeError.invalidMCPResponse(
                "MCP tool \(name) reported an error: \(message ?? "No detail supplied.")"
            )
        }

        if let structured = result["structuredContent"] as? [String: Any] {
            return structured
        }

        let textItem = content?.first { $0["type"] as? String == "text" }
        guard let text = textItem?["text"] as? String,
              let decoded = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
            throw LondonStrategicEdgeError.invalidMCPResponse(
                "MCP tool \(name) did not return a JSON object in structuredContent or text content."
            )
        }
        return decoded
    }

    // MARK: - Transport

    private func request(method: String, params: [String: Any]) async throws -> [String: Any] {
        let id = nextRequestID
        nextRequestID += 1
        return try await post(["jsonrpc": "2.0", "id": id, "method": method, "params": params])
    }

    private func post(_ message: [String: Any]) async throws -> [String: Any] {
        try Task.checkCancellation()
        try await Self.requestGate.waitTurn(for: Self.gateKey)

        let urlRequest = try makeURLRequest(for: message)
        let (data, response) = try await urlSession.data(for: urlRequest)

        guard let http = response as? HTTPURLResponse else {
            throw LondonStrategicEdgeError.invalidResponse
        }
        if let returnedSessionID = http.value(forHTTPHeaderField: "Mcp-Session-Id") {
            sessionID = returnedSessionID
        }
        try await validateStatus(of: http, data: data)

        // Notifications are one-way and may return an empty 202.
        guard !data.isEmpty else { return [:] }

        let method = message["method"] as? String ?? "unknown"
        return try decode(data, from: http, method: method, expectedRequestID: message["id"])
    }

    private func makeURLRequest(for message: [String: Any]) throws -> URLRequest {
        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.setValue(apiKey, forHTTPHeaderField: "X-API-Key")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue(Self.protocolVersion, forHTTPHeaderField: "MCP-Protocol-Version")
        if let sessionID {
            request.setValue(sessionID, forHTTPHeaderField: "Mcp-Session-Id")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: message)
        return request
    }

    private func validateStatus(of http: HTTPURLResponse, data: Data) async throws {
        switch http.statusCode {
        case 200..<300:
            return
        case 401:
            throw LondonStrategicEdgeError.invalidAPIKey
        case 429:
            let error = MarketDataProviderError.rateLimited(
                message: LondonStrategicEdgeError.rateLimitExceeded.localizedDescription,
                retryAfter: MarketDataProviderError.retryDate(from: http)
            )
            await Self.requestGate.record(error, for: Self.gateKey)
            throw error
        default:
            throw LondonStrategicEdgeError.httpStatus(
                http.statusCode,
                String(data: data, encoding: .utf8) ?? "MCP request failed."
            )
        }
    }

    // MARK: - Decoding

    /// Streamable HTTP may answer with plain JSON or an event stream.
    private func decode(
        _ data: Data,
        from http: HTTPURLResponse,
        method: String,
        expectedRequestID: Any?
    ) throws -> [String: Any] {
        let contentType = http.value(forHTTPHeaderField: "Content-Type") ?? "unknown"
        let body = String(data: data, encoding: .utf8) ?? ""
        let isEventStream = contentType.localizedCaseInsensitiveContains("text/event-stream")
        var responseObject: [String: Any]?

        if isEventStream {
            // SSE events are separated by blank lines. Ignore progress events
            // and select the JSON-RPC response matching this request's ID.
            let lines = body.components(separatedBy: .newlines)
            var eventLines: [String] = []
            var events: [String] = []

            for line in lines {
                if line.trimmingCharacters(in: .whitespaces).isEmpty {
                    if !eventLines.isEmpty {
                        events.append(eventLines.joined(separator: "\n"))
                        eventLines.removeAll(keepingCapacity: true)
                    }
                } else {
                    eventLines.append(line)
                }
            }
            if !eventLines.isEmpty {
                events.append(eventLines.joined(separator: "\n"))
            }

            for event in events {
                let dataLines = event.components(separatedBy: .newlines).compactMap { line -> String? in
                    let trimmed = line.trimmingCharacters(in: .whitespaces)
                    guard trimmed.hasPrefix("data:") else { return nil }
                    return String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                }
                guard !dataLines.isEmpty else { continue }
                let payload = Data(dataLines.joined(separator: "\n").utf8)
                guard let candidate = (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any],
                      Self.requestID(candidate["id"], matches: expectedRequestID) else {
                    continue
                }
                responseObject = candidate
                break
            }

            guard responseObject != nil else {
                throw LondonStrategicEdgeError.invalidMCPResponse(
                    "The MCP \(method) event stream contained no response matching request ID \(String(describing: expectedRequestID)). HTTP \(http.statusCode), Content-Type: \(contentType). Response: \(body.prefix(500))"
                )
            }
        } else {
            guard let decoded = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                throw LondonStrategicEdgeError.invalidMCPResponse(
                    "The MCP \(method) response was not a JSON-RPC object (HTTP \(http.statusCode), Content-Type: \(contentType)). Response: \(body.prefix(500))"
                )
            }
            responseObject = decoded
        }

        guard let object = responseObject else {
            throw LondonStrategicEdgeError.invalidResponse
        }
        if let error = object["error"] {
            throw LondonStrategicEdgeError.invalidMCPResponse(
                "The MCP \(method) JSON-RPC error was: \(error)."
            )
        }
        return object
    }

    private static func requestID(_ responseID: Any?, matches requestID: Any?) -> Bool {
        guard let responseID, let requestID else { return false }
        if let responseNumber = responseID as? NSNumber,
           let requestNumber = requestID as? NSNumber {
            return responseNumber == requestNumber
        }
        return String(describing: responseID) == String(describing: requestID)
    }
}

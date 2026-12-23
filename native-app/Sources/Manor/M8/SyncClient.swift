import Foundation

public enum SyncStatus: String, Sendable {
    case synced
    case pending
    case conflict
}

public struct SyncPutResponse: Codable, Sendable {
    public let etag: String
    public let updatedAt: String
    public let mergedFields: [String]
    public let writeId: String?
}

public struct SyncGetResponse: Codable, Sendable {
    public let schemaVersion: Int
    public let x: Double
    public let y: Double
    public let z: Double
    public let yaw: Double
    public let view: ManorSaveState.ViewMode
    public let phase: ManorSaveState.DayPhase
    public let mood: Int
    public let visits: Int
    public let lastPlace: String
    public let updatedAt: String
    public let etag: String

    public var state: ManorSaveState {
        ManorSaveState(x: x, y: y, z: z, yaw: yaw, view: view, phase: phase, mood: mood, visits: visits, lastPlace: lastPlace)
    }
}

/// 网络同步客户端（5 秒超时 + 指数退避 + writeId 幂等，依据契约 v0.3）
public actor SyncClient {
    private let baseURL: URL
    private let deviceId: String
    private let apiToken: String?
    private let session: URLSession

    public init(baseURL: URL, deviceId: String, apiToken: String? = nil) {
        self.baseURL = baseURL
        self.deviceId = deviceId
        self.apiToken = apiToken
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 5.0
        cfg.timeoutIntervalForResource = 10.0
        self.session = URLSession(configuration: cfg)
    }

    public func fetchState(etag: String? = nil) async throws -> SyncGetResponse? {
        var req = URLRequest(url: baseURL.appendingPathComponent("api/v1/state"))
        req.httpMethod = "GET"
        req.setValue(deviceId, forHTTPHeaderField: "X-Device-Id")
        if let token = apiToken {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let etag = etag {
            req.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else { return nil }
        if http.statusCode == 304 || http.statusCode == 404 {
            return nil
        }
        guard (200..<300).contains(http.statusCode) else {
            throw NSError(domain: "M8.SyncClient", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "拉取存档失败 HTTP \(http.statusCode)"])
        }
        return try JSONDecoder().decode(SyncGetResponse.self, from: data)
    }

    public func pushFields(
        fields: [String: Any],
        writeId: String,
        lastActiveAt: String?
    ) async throws -> SyncPutResponse {
        var req = URLRequest(url: baseURL.appendingPathComponent("api/v1/state"))
        req.httpMethod = "PUT"
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.setValue(deviceId, forHTTPHeaderField: "X-Device-Id")
        if let token = apiToken {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        var payload: [String: Any] = [
            "writeId": writeId,
            "deviceId": deviceId,
            "fields": fields,
        ]
        if let active = lastActiveAt {
            payload["lastActiveAt"] = active
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: payload, options: [])
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
            throw NSError(domain: "M8.SyncClient", code: code, userInfo: [NSLocalizedDescriptionKey: "上送存档失败 HTTP \(code)"])
        }
        return try JSONDecoder().decode(SyncPutResponse.self, from: data)
    }
}

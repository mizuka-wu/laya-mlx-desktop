import Foundation

/// Model download service: manages download tasks via Python admin API.
///
/// Polls task progress every 500ms while any task is active.
public actor ModelDownloadService {

    /// Download source.
    public enum Source: String, Codable, Sendable {
        case huggingface
        case modelscope
    }

    /// Download task status.
    public enum Status: String, Codable, Sendable {
        case pending
        case downloading
        case completed
        case failed
        case cancelled
    }

    /// A download task.
    public struct DownloadTask: Codable, Sendable, Identifiable {
        public let id: String
        public let repoId: String
        public let source: Source
        public var status: Status
        public var progress: Double  // 0-100
        public var totalSize: Int
        public var downloadedSize: Int
        public var speedBps: Double
        public var etaSeconds: Int?
        public var error: String
        public let files: [String]?
        public let createdAt: Double
        public var startedAt: Double
        public var completedAt: Double

        enum CodingKeys: String, CodingKey {
            case id = "task_id"
            case repoId = "repo_id"
            case source
            case status
            case progress
            case totalSize = "total_size"
            case downloadedSize = "downloaded_size"
            case speedBps = "speed_bps"
            case etaSeconds = "eta_seconds"
            case error
            case files
            case createdAt = "created_at"
            case startedAt = "started_at"
            case completedAt = "completed_at"
        }
    }

    /// Admin API configuration.
    public struct Config: Codable, Sendable {
        public var huggingface: HuggingFaceConfig
        public var modelscope: ModelScopeConfig
        public var defaultSource: Source
        public var modelCache: String

        enum CodingKeys: String, CodingKey {
            case huggingface
            case modelscope
            case defaultSource = "default_source"
            case modelCache = "model_cache"
        }

        public struct HuggingFaceConfig: Codable, Sendable {
            public var endpoint: String
            public var token: String

            enum CodingKeys: String, CodingKey {
                case endpoint
                case token
            }
        }

        public struct ModelScopeConfig: Codable, Sendable {
            public var endpoint: String

            enum CodingKeys: String, CodingKey {
                case endpoint
            }
        }

        public init() {
            huggingface = HuggingFaceConfig(endpoint: "", token: "")
            modelscope = ModelScopeConfig(endpoint: "")
            defaultSource = .huggingface
            modelCache = ""
        }
    }

    // MARK: - Request bodies

    private struct DownloadRequest: Encodable {
        let repoId: String
        let files: [String]?
        let token: String?

        enum CodingKeys: String, CodingKey {
            case repoId = "repo_id"
            case files
            case token
        }
    }

    private struct EmptyBody: Encodable {}

    /// Cancel response: `{"task_id": "...", "status": "..."}`.
    private struct CancelResponse: Decodable {
        let taskId: String
        let status: String

        enum CodingKeys: String, CodingKey {
            case taskId = "task_id"
            case status
        }
    }

    // MARK: - State

    private let baseURL: URL
    private let session: URLSession
    private var tasks: [String: DownloadTask] = [:]
    private var pollTask: Task<Void, Never>?

    // MARK: - Init

    /// Create a service for the given base URL (e.g., "http://127.0.0.1:8000").
    public init(baseURL: URL, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.session = session
    }

    // MARK: - Public API

    /// Start a download.
    ///
    /// - Parameters:
    ///   - repoId: Model repository ID (e.g., "mlx-community/Qwen2.5-7B-Instruct-4bit")
    ///   - source: Download source. Defaults to .huggingface.
    ///   - files: Optional list of specific files to download.
    ///   - token: Optional HF token (overrides config).
    /// - Returns: The created task.
    public func startDownload(
        repoId: String,
        source: Source? = nil,
        files: [String]? = nil,
        token: String? = nil
    ) async throws -> DownloadTask {
        let source = source ?? .huggingface
        let endpoint: String

        switch source {
        case .huggingface:
            endpoint = "/admin/download/hf"
        case .modelscope:
            endpoint = "/admin/download/ms"
        }

        let body = DownloadRequest(repoId: repoId, files: files, token: token)

        let task: DownloadTask = try await post(endpoint, body: body)
        tasks[task.id] = task
        startPolling()
        return task
    }

    /// Cancel a download.
    public func cancel(taskId: String) async throws {
        let response: CancelResponse = try await post("/admin/download/cancel/\(taskId)", body: EmptyBody())
        if var task = tasks[taskId] {
            task.status = Status(rawValue: response.status) ?? .cancelled
            tasks[taskId] = task
        }
    }

    /// List all tasks.
    public func listTasks() async throws -> [DownloadTask] {
        struct Response: Codable { let tasks: [DownloadTask] }
        let response: Response = try await get("/admin/download/tasks")
        tasks = Dictionary(uniqueKeysWithValues: response.tasks.map { ($0.id, $0) })
        return response.tasks.sorted { $0.createdAt > $1.createdAt }
    }

    /// Get a specific task.
    public func getTask(taskId: String) async throws -> DownloadTask {
        let task: DownloadTask = try await get("/admin/download/tasks/\(taskId)")
        tasks[task.id] = task
        return task
    }

    /// Get current configuration.
    public func getConfig() async throws -> Config {
        try await get("/admin/config")
    }

    /// Update configuration.
    public func updateConfig(_ config: Config) async throws {
        let updated: Config = try await post("/admin/config", body: config)
        _ = updated
    }

    // MARK: - Polling

    private func startPolling() {
        guard pollTask == nil else { return }

        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled else { return }
                await self?.pollTasks()
            }
        }
    }

    private func pollTasks() async {
        do {
            _ = try await listTasks()
        } catch {
            // Log but don't fail: polling is best-effort
            print("ModelDownloadService: poll failed: \(error)")
        }
    }

    /// Stop polling (call when no tasks are active).
    public func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    // MARK: - HTTP helpers

    private func get<T: Decodable>(_ path: String) async throws -> T {
        let url = baseURL.appendingPathComponent(path)
        let (data, response) = try await session.data(from: url)

        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }

        guard (200...299).contains(http.statusCode) else {
            let error = try? JSONDecoder().decode([String: String].self, from: data)
            throw NSError(
                domain: "ModelDownloadService",
                code: http.statusCode,
                userInfo: [NSLocalizedDescriptionKey: error?["detail"] ?? "HTTP \(http.statusCode)"]
            )
        }

        return try JSONDecoder().decode(T.self, from: data)
    }

    private func post<T: Decodable, U: Encodable>(_ path: String, body: U) async throws -> T {
        let url = baseURL.appendingPathComponent(path)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)

        let (data, response) = try await session.data(for: request)

        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }

        guard (200...299).contains(http.statusCode) else {
            let error = try? JSONDecoder().decode([String: String].self, from: data)
            throw NSError(
                domain: "ModelDownloadService",
                code: http.statusCode,
                userInfo: [NSLocalizedDescriptionKey: error?["detail"] ?? "HTTP \(http.statusCode)"]
            )
        }

        return try JSONDecoder().decode(T.self, from: data)
    }
}
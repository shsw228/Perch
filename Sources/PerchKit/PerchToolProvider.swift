import Foundation

public struct PerchToolSummary: Codable, Hashable, Sendable {
    /// SF Symbols の名前。
    public var symbol: String
    public var text: String
    public var detail: String?
    /// 今の状態で意味のある操作だけを返す。
    public var actions: [PerchToolAction]
    /// スクリプトが読む値。キーの意味はツールごとに決める。
    public var values: [String: String]

    public init(
        symbol: String,
        text: String,
        detail: String? = nil,
        actions: [PerchToolAction] = [],
        values: [String: String] = [:]
    ) {
        self.symbol = symbol
        self.text = text
        self.detail = detail
        self.actions = actions
        self.values = values
    }
}

public struct PerchToolAction: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String

    public init(id: String, title: String) {
        self.id = id
        self.title = title
    }
}

public struct PerchToolError: LocalizedError, Sendable {
    public var message: String

    public init(_ message: String) {
        self.message = message
    }

    public var errorDescription: String? { message }
}

public protocol PerchToolProvider: Sendable {
    func summary() async -> PerchToolSummary
    func perform(_ actionID: String) async throws
}

// MARK: - XPC

@objc public protocol PerchToolXPC {
    func summary(reply: @escaping (Data?) -> Void)
    func perform(_ actionID: String, reply: @escaping (String?) -> Void)
}

final class PerchToolExporter<Provider: PerchToolProvider>: NSObject, PerchToolXPC {
    private let provider: Provider

    init(provider: Provider) {
        self.provider = provider
    }

    func summary(reply: @escaping (Data?) -> Void) {
        Task {
            reply(try? JSONEncoder().encode(await provider.summary()))
        }
    }

    func perform(_ actionID: String, reply: @escaping (String?) -> Void) {
        Task {
            do {
                try await provider.perform(actionID)
                reply(nil)
            } catch {
                reply(error.localizedDescription)
            }
        }
    }
}

public struct PerchToolClient {
    private let connection: NSXPCConnection

    public init(connection: NSXPCConnection) {
        connection.remoteObjectInterface = NSXPCInterface(with: PerchToolXPC.self)
        connection.resume()
        self.connection = connection
    }

    public func invalidate() {
        connection.invalidate()
    }

    public func summary() async throws -> PerchToolSummary {
        let data: Data = try await call { proxy, resume in
            proxy.summary { data in
                if let data { resume(.success(data)) } else { resume(.failure(PerchToolError("要約を受け取れませんでした"))) }
            }
        }
        return try JSONDecoder().decode(PerchToolSummary.self, from: data)
    }

    public func perform(_ actionID: String) async throws {
        let _: Void = try await call { proxy, resume in
            proxy.perform(actionID) { error in
                if let error { resume(.failure(PerchToolError(error))) } else { resume(.success(())) }
            }
        }
    }

    private func call<T: Sendable>(
        _ body: (PerchToolXPC, @escaping @Sendable (Result<T, Error>) -> Void) -> Void
    ) async throws -> T {
        // XPC は 1 回の呼び出しで、返信かエラーハンドラのどちらか一方だけを呼ぶ。
        try await withCheckedThrowingContinuation { continuation in
            let proxy = connection.remoteObjectProxyWithErrorHandler { error in
                continuation.resume(throwing: error)
            } as! PerchToolXPC
            body(proxy) { continuation.resume(with: $0) }
        }
    }
}

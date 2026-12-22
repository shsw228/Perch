import PerchKit
import ExtensionFoundation
import Observation

@MainActor
@Observable
final class ToolSummaries {
    private(set) var summaries: [AppExtensionIdentity: PerchToolSummary] = [:]
    private(set) var errorMessage: String?

    @ObservationIgnored private var connections: [AppExtensionIdentity: (process: AppExtensionProcess, client: PerchToolClient)] = [:]

    func refresh(_ tools: [AppExtensionIdentity]) async {
        for tool in connections.keys where !tools.contains(tool) {
            disconnect(tool)
        }
        for tool in tools {
            await refresh(tool)
        }
    }

    private func refresh(_ tool: AppExtensionIdentity) async {
        do {
            let client = try await client(for: tool)
            summaries[tool] = try await Self.withTimeout { try await client.summary() }
        } catch {
            disconnect(tool)
        }
    }

    private struct TimeoutError: Error {}

    /// 拡張が返事をしないと XPC の呼び出しは終わらないので、上限を過ぎたら諦める（呼び出し元で接続を切ると、呼び出しも終わる）。
    private static func withTimeout<T: Sendable>(
        _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        let (results, continuation) = AsyncStream<Result<T, Error>>.makeStream()
        let work = Task {
            do {
                continuation.yield(.success(try await operation()))
            } catch {
                continuation.yield(.failure(error))
            }
        }
        let timer = Task {
            try? await Task.sleep(for: .seconds(5))
            continuation.yield(.failure(TimeoutError()))
        }
        defer {
            work.cancel()
            timer.cancel()
            continuation.finish()
        }
        for await result in results {
            return try result.get()
        }
        throw TimeoutError()
    }

    func perform(_ action: PerchToolAction, on tool: AppExtensionIdentity) async {
        do {
            let client = try await client(for: tool)
            try await Self.withTimeout { try await client.perform(action.id) }
            errorMessage = nil
        } catch {
            errorMessage = "\(tool.localizedName)：\(action.title) に失敗しました（\(error.localizedDescription)）"
        }
        await refresh(tool)
    }

    func disconnectAll() {
        for tool in Array(connections.keys) {
            disconnect(tool)
        }
    }

    private func client(for tool: AppExtensionIdentity) async throws -> PerchToolClient {
        if let connection = connections[tool] { return connection.client }
        let process = try await AppExtensionProcess(configuration: .init(appExtensionIdentity: tool) { [weak self] in
            Task { @MainActor in self?.disconnect(tool) }
        })
        let client = PerchToolClient(connection: try process.makeXPCConnection())
        connections[tool] = (process, client)
        return client
    }

    private func disconnect(_ tool: AppExtensionIdentity) {
        connections[tool]?.client.invalidate()
        connections[tool]?.process.invalidate()
        connections[tool] = nil
        summaries[tool] = nil
    }
}

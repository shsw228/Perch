import PerchKit
import ExtensionFoundation
import Observation

@MainActor
@Observable
final class ToolSummaries {
    /// ツールの要約。まだ読んでいないときと、読めなかったときを分ける。
    enum SummaryState {
        case loading
        case loaded(PerchToolSummary)
        case unavailable(String)

        var symbol: String {
            switch self {
            case .loading: "puzzlepiece"
            case .loaded(let summary): summary.symbol
            case .unavailable: "exclamationmark.triangle"
            }
        }
    }

    private var states: [AppExtensionIdentity: SummaryState] = [:]

    func state(of tool: AppExtensionIdentity) -> SummaryState {
        states[tool] ?? .loading
    }
    private(set) var errorMessage: String?

    /// ツールが変化を知らせてくるか。知らせないツールは、ダッシュボードを開いたときに読み直す。
    private enum Updates {
        case pushed
        case polled
    }

    private struct Connection {
        let process: AppExtensionProcess
        let client: PerchToolClient
        let updates: Updates
    }

    @ObservationIgnored private var connections: [AppExtensionIdentity: Connection] = [:]

    /// 読み直す範囲。ツールが増減したときはすべて、ダッシュボードを開いたときは変化を知らせないツールだけ。
    enum Scope: Equatable {
        case all
        case polledOnly
    }

    /// 読み直しは 1 つずつ行う（重なると同じツールに 2 つ接続する）。読み直し中に頼まれたら、済んでから最新の一覧でもう一度読む。
    private enum RefreshState {
        case idle
        case running
        case runningAgain([AppExtensionIdentity], Scope)
    }

    @ObservationIgnored private var refreshState = RefreshState.idle

    func refresh(_ tools: [AppExtensionIdentity], scope: Scope = .all) async {
        switch refreshState {
        case .runningAgain(_, .all) where scope == .polledOnly:
            refreshState = .runningAgain(tools, .all)
            return
        case .running, .runningAgain:
            refreshState = .runningAgain(tools, scope)
            return
        case .idle:
            refreshState = .running
        }
        var (tools, scope) = (tools, scope)
        while true {
            for tool in connections.keys where !tools.contains(tool) {
                disconnect(tool)
            }
            for tool in states.keys where !tools.contains(tool) {
                states[tool] = nil
            }
            for tool in tools {
                if case .polledOnly = scope, case .pushed = connections[tool]?.updates { continue }
                await refresh(tool)
            }
            guard case .runningAgain(let next, let nextScope) = refreshState else { break }
            (tools, scope) = (next, nextScope)
            refreshState = .running
        }
        refreshState = .idle
    }

    private func refresh(_ tool: AppExtensionIdentity) async {
        do {
            let client = try await client(for: tool)
            states[tool] = .loaded(try await Self.withTimeout { try await client.summary() })
        } catch {
            disconnect(tool)
            states[tool] = .unavailable(error is TimeoutError ? "応答がありません" : error.localizedDescription)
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
            errorMessage = "\(action.title) に失敗しました（\(error.localizedDescription)）"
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
        var (process, client) = try await connect(tool)
        // 知らせてくるツールは、そのたびにそのツールだけ読み直す。
        let updates: Updates
        do {
            let pushed = try await Self.withTimeout {
                try await client.observe { [weak self] in
                    Task { @MainActor in await self?.refresh(tool) }
                }
            }
            updates = pushed ? .pushed : .polled
        } catch {
            // PerchKit 1.3.0 より前のツールは observe を知らず、接続ごと切れる。つなぎ直して、ダッシュボードを開いたときに読む。
            client.invalidate()
            process.invalidate()
            (process, client) = try await connect(tool)
            updates = .polled
        }
        connections[tool] = Connection(process: process, client: client, updates: updates)
        return client
    }

    private func connect(_ tool: AppExtensionIdentity) async throws -> (AppExtensionProcess, PerchToolClient) {
        let process = try await AppExtensionProcess(configuration: .init(appExtensionIdentity: tool) { [weak self] in
            Task { @MainActor in self?.disconnect(tool) }
        })
        return (process, PerchToolClient(connection: try process.makeXPCConnection()))
    }

    private func disconnect(_ tool: AppExtensionIdentity) {
        connections[tool]?.client.invalidate()
        connections[tool]?.process.invalidate()
        connections[tool] = nil
    }
}

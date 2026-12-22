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
            summaries[tool] = try await client(for: tool).summary()
        } catch {
            disconnect(tool)
        }
    }

    func perform(_ action: PerchToolAction, on tool: AppExtensionIdentity) async {
        do {
            try await client(for: tool).perform(action.id)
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

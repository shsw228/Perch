import ExtensionFoundation
import Observation

@MainActor
@Observable
final class ToolStore {
    private(set) var tools: [AppExtensionIdentity] = []
    private(set) var errorMessage: String?

    private var monitor: AppExtensionPoint.Monitor?

    func start() async {
        do {
            let monitor = try await AppExtensionPoint.Monitor(appExtensionPoint: .tool)
            self.monitor = monitor
            for await identities in Observations({ monitor.identities }) {
                tools = identities.sorted { $0.localizedName < $1.localizedName }
            }
        } catch {
            errorMessage = "拡張点を監視できませんでした: \(error.localizedDescription)"
        }
    }
}

import ExtensionFoundation
import Observation

@MainActor
@Observable
final class ToolStore {
    /// 有効なツールだけが入る。別のアプリに入った拡張は、本人が有効にするまで入らない。
    /// 監視は、始めたあとに新しく登録された拡張を拾わない（有効・無効の切り替えは拾う）。
    private(set) var tools: [AppExtensionIdentity] = []
    private(set) var errorMessage: String?

    @ObservationIgnored private var started = false

    /// 拡張点は Launch Services の登録が戻るまで見つからないことがあるので、見つかるまでやり直す。
    func start() async {
        guard !started else { return }
        started = true
        while !Task.isCancelled {
            do {
                let monitor = try await AppExtensionPoint.Monitor(appExtensionPoint: .tool)
                errorMessage = nil
                for await identities in Observations({ monitor.identities }) {
                    tools = identities.sorted { $0.localizedName < $1.localizedName }
                }
                return
            } catch {
                errorMessage = "拡張点を監視できませんでした: \(error.localizedDescription)"
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }
}

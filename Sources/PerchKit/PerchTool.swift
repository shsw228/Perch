import ExtensionFoundation
import ExtensionKit
import SwiftUI

/// 拡張点への結び付け（`@AppExtensionPoint.Bind`）は文字列リテラルが要るので、プロトコルではなく各拡張に書く。
public protocol PerchTool: AppExtension {
    associatedtype Settings: View
    associatedtype Provider: PerchToolProvider

    @MainActor @ViewBuilder var settings: Settings { get }
    var provider: Provider { get }
}

public enum PerchToolScene {
    public static let settingsID = "settings"
}

public extension PerchTool {
    var configuration: AppExtensionSceneConfiguration {
        AppExtensionSceneConfiguration(
            PerchSettingsScene { self.settings },
            configuration: PerchToolConnection(provider: provider)
        )
    }
}

public struct PerchSettingsScene<Content: View>: AppExtensionScene {
    private let content: () -> Content

    public init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    public var body: some AppExtensionScene {
        PrimitiveAppExtensionScene(id: PerchToolScene.settingsID) {
            content()
        }
    }
}

struct PerchToolConnection<Provider: PerchToolProvider>: AppExtensionConfiguration {
    let provider: Provider

    func accept(connection: NSXPCConnection) -> Bool {
        connection.exportedInterface = NSXPCInterface(with: PerchToolXPC.self)
        connection.exportedObject = PerchToolExporter(provider: provider)
        connection.resume()
        return true
    }
}

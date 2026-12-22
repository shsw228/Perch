import AppKit
import Foundation
import Security
import ServiceManagement

/// ツールの常駐プロセス（`SMAppService.agent` で登録する LaunchAgent）。
/// 拡張はサンドボックスで権限の要る処理ができないので、ツールのアプリをこの形で起動して XPC で頼む。
public enum PerchAgent {
    /// launchd から起動されたときに呼ぶ。戻らない。
    /// 接続してくる相手は、自分と同じチームの署名を持つものだけを受け付ける。
    @MainActor
    public static func run(
        machServiceName: String,
        interface: Protocol,
        exportedObject: AnyObject,
        onStart: @MainActor () -> Void = {}
    ) -> Never {
        guard let requirement = sameTeamRequirement() else {
            FileHandle.standardError.write(Data("署名のチーム ID を読めないので、常駐プロセスを起動しない\n".utf8))
            exit(1)
        }
        // launchd が直接起動したプロセスは Launch Services に登録されず、アプリに付いた許可（位置情報など）が効かない。
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let appDelegate = AgentAppDelegate()
        app.delegate = appDelegate

        let delegate = ListenerDelegate(interface: interface, exportedObject: exportedObject)
        let listener = NSXPCListener(machServiceName: machServiceName)
        listener.setConnectionCodeSigningRequirement(requirement)
        listener.delegate = delegate
        listener.resume()

        onStart()
        withExtendedLifetime((delegate, listener, appDelegate)) {
            app.run()
        }
        exit(0)
    }

    private static let disabledByUserKey = "PerchAgentDisabledByUser"

    /// 常駐プロセスは既定でオン。未登録なら登録する。ユーザーが `setEnabled(false)` で外したときは登録し直さない。
    /// ツールのアプリが起動したとき（画面でも CLI でも）に呼ぶ。拡張からは登録できない。
    public static func registerIfNeeded(plistName: String) {
        let service = SMAppService.agent(plistName: plistName)
        guard !UserDefaults.standard.bool(forKey: disabledByUserKey), service.status == .notRegistered else { return }
        try? service.register()
    }

    public static func setEnabled(_ enabled: Bool, plistName: String) throws {
        let service = SMAppService.agent(plistName: plistName)
        if enabled {
            try service.register()
        } else {
            try service.unregister()
        }
        UserDefaults.standard.set(!enabled, forKey: disabledByUserKey)
    }

    static func sameTeamRequirement() -> String? {
        var code: SecCode?
        var staticCode: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let team = (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
        else { return nil }
        return #"anchor apple generic and certificate leaf[subject.OU] = "\#(team)""#
    }
}

/// 常駐プロセスも Launch Services にはアプリとして載るので、アプリを開く操作がこちらに届く。
/// 画面のあるほうのアプリに回す。
private final class AgentAppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        let me = ProcessInfo.processInfo.processIdentifier
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
            .filter { $0.processIdentifier != me && $0.activationPolicy != .prohibited }
        if let app = others.first {
            app.activate()
        } else {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.createsNewApplicationInstance = true
            NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration)
        }
        return false
    }
}

private final class ListenerDelegate: NSObject, NSXPCListenerDelegate {
    let interface: Protocol
    let exportedObject: AnyObject

    init(interface: Protocol, exportedObject: AnyObject) {
        self.interface = interface
        self.exportedObject = exportedObject
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.exportedInterface = NSXPCInterface(with: interface)
        connection.exportedObject = exportedObject
        connection.resume()
        return true
    }
}

public struct PerchAgentUnavailableError: LocalizedError, Sendable {
    public let machServiceName: String
    public var errorDescription: String? { "常駐プロセス（\(machServiceName)）に接続できません" }
}

/// 常駐プロセスを呼ぶ側（拡張など）。1 回の呼び出しごとに接続し、終わったら切る。
public struct PerchAgentConnection<Proxy>: @unchecked Sendable {
    public let machServiceName: String
    private let interface: Protocol

    public init(machServiceName: String, interface: Protocol) {
        self.machServiceName = machServiceName
        self.interface = interface
    }

    /// `body` で `Proxy` のメソッドを呼び、返信を `resume` に渡す。
    /// 常駐プロセスにつながらなければ `PerchAgentUnavailableError` を投げる。
    public func call<T: Sendable>(
        _ body: (Proxy, @escaping @Sendable (Result<T, Error>) -> Void) -> Void
    ) async throws -> T {
        let connection = NSXPCConnection(machServiceName: machServiceName, options: [])
        connection.remoteObjectInterface = NSXPCInterface(with: interface)
        connection.resume()
        defer { connection.invalidate() }
        let unavailable = PerchAgentUnavailableError(machServiceName: machServiceName)
        // XPC は 1 回の呼び出しで、返信かエラーハンドラのどちらか一方だけを呼ぶ。
        return try await withCheckedThrowingContinuation { continuation in
            let proxy = connection.remoteObjectProxyWithErrorHandler { _ in
                continuation.resume(throwing: unavailable)
            } as! Proxy
            body(proxy) { continuation.resume(with: $0) }
        }
    }
}

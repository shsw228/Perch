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
    /// ダッシュボードに出す状態。`PerchToolProvider.status()` の結果を Perch が入れるので、ツールは設定しない。
    public internal(set) var status: [PerchToolStatusItem] = []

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

    // status を持たない古いツールの要約も読めるようにする。
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        symbol = try container.decode(String.self, forKey: .symbol)
        text = try container.decode(String.self, forKey: .text)
        detail = try container.decodeIfPresent(String.self, forKey: .detail)
        actions = try container.decodeIfPresent([PerchToolAction].self, forKey: .actions) ?? []
        values = try container.decodeIfPresent([String: String].self, forKey: .values) ?? [:]
        status = try container.decodeIfPresent([PerchToolStatusItem].self, forKey: .status) ?? []
    }
}

/// ダッシュボードに並べる状態の 1 行（例: 「upfrontier」「VPN 不要」）。
public struct PerchToolStatusItem: Codable, Hashable, Sendable, Identifiable {
    public enum Tone: String, Codable, Sendable {
        case neutral, good, warning, bad
    }

    public var id: String
    public var label: String
    public var value: String
    /// SF Symbols の名前。
    public var symbol: String?
    public var tone: Tone

    public init(id: String? = nil, label: String, value: String, symbol: String? = nil, tone: Tone = .neutral) {
        self.id = id ?? label
        self.label = label
        self.value = value
        self.symbol = symbol
        self.tone = tone
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        label = try container.decode(String.self, forKey: .label)
        value = try container.decode(String.self, forKey: .value)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? label
        symbol = try container.decodeIfPresent(String.self, forKey: .symbol)
        tone = (try? container.decodeIfPresent(Tone.self, forKey: .tone)) ?? .neutral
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
    /// メニューに出す 1 行と操作。
    func summary() async -> PerchToolSummary
    /// ダッシュボードに出す状態。既定では何も出さない。
    func status() async -> [PerchToolStatusItem]
    /// 要約と状態をまとめて返す。同じ時点の値から作りたいとき（取得に時間がかかるときなど）に実装する。
    /// 既定では summary() と status() を順に呼ぶ。
    func report() async -> (summary: PerchToolSummary, status: [PerchToolStatusItem])
    func perform(_ actionID: String) async throws
    /// 要約や状態が変わるたびに値を流す。Perch はそのたびに読み直す。
    /// nil を返すツールは、Perch が一定の間隔で読み直す。
    func changes() -> AsyncStream<Void>?
}

public extension PerchToolProvider {
    func status() async -> [PerchToolStatusItem] { [] }

    func changes() -> AsyncStream<Void>? { nil }

    func report() async -> (summary: PerchToolSummary, status: [PerchToolStatusItem]) {
        (await summary(), await status())
    }
}

extension PerchToolProvider {
    /// Perch に渡す要約。XPC の形を変えないよう、状態は要約に入れて送る。
    func summaryWithStatus() async -> PerchToolSummary {
        var (summary, status) = await report()
        summary.status = status
        return summary
    }
}

// MARK: - XPC

@objc public protocol PerchToolXPC {
    func summary(reply: @escaping (Data?) -> Void)
    func perform(_ actionID: String, reply: @escaping (String?) -> Void)
    /// 変化を `observer` に知らせてもらう。返信は、知らせられるか（`changes()` を実装しているか）。PerchKit 1.3.0 から。
    func observe(_ observer: PerchToolObserverXPC, reply: @escaping (Bool) -> Void)
}

/// ツールから Perch に、変わったことを知らせる。
@objc public protocol PerchToolObserverXPC {
    func toolDidChange()
}

enum PerchToolInterface {
    /// `observe` の引数は、受け取った側から呼び返すオブジェクトとして送る。
    static func make() -> NSXPCInterface {
        let interface = NSXPCInterface(with: PerchToolXPC.self)
        interface.setInterface(
            NSXPCInterface(with: PerchToolObserverXPC.self),
            for: #selector(PerchToolXPC.observe(_:reply:)),
            argumentIndex: 0,
            ofReply: false
        )
        return interface
    }
}

final class PerchToolExporter<Provider: PerchToolProvider>: NSObject, PerchToolXPC {
    private let provider: Provider

    init(provider: Provider) {
        self.provider = provider
    }

    func summary(reply: @escaping (Data?) -> Void) {
        Task {
            reply(try? JSONEncoder().encode(await provider.summaryWithStatus()))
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

    func observe(_ observer: PerchToolObserverXPC, reply: @escaping (Bool) -> Void) {
        guard let changes = provider.changes() else { return reply(false) }
        reply(true)
        let task = Task {
            for await _ in changes {
                observer.toolDidChange()
            }
        }
        // Perch との接続が切れたら、知らせるのをやめる。
        _ = (observer as? NSXPCProxyCreating)?.remoteObjectProxyWithErrorHandler { _ in task.cancel() }
    }
}

public struct PerchToolClient {
    private let connection: NSXPCConnection

    public init(connection: NSXPCConnection) {
        connection.remoteObjectInterface = PerchToolInterface.make()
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

    /// ツールの変化を知らせてもらう。知らせないツール（PerchKit 1.3.0 より前、`changes()` が nil）なら false を返す。
    public func observe(_ onChange: @escaping @Sendable () -> Void) async throws -> Bool {
        let observer = Observer(onChange)
        return try await call { proxy, resume in
            proxy.observe(observer) { resume(.success($0)) }
        }
    }

    private final class Observer: NSObject, PerchToolObserverXPC {
        private let onChange: @Sendable () -> Void

        init(_ onChange: @escaping @Sendable () -> Void) {
            self.onChange = onChange
        }

        func toolDidChange() {
            onChange()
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

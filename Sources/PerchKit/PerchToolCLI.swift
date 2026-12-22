import Foundation

/// 位置情報などの許可はアプリに付くので、実行ファイルを直接起動せず `open -W -n --stdout <FILE> -b <バンドル ID> --args …` で起動する（置き場所に頼らない）。
public enum PerchToolCLI {
    /// `--summary` か `--perform` があれば処理して終わる。どちらもなければ何もせず戻る。
    public static func handle(_ arguments: [String], provider: some PerchToolProvider) {
        if arguments.contains("--summary") {
            respond { await provider.summaryWithStatus() }
        }
        if let index = arguments.firstIndex(of: "--perform") {
            guard arguments.indices.contains(index + 1) else {
                fail("--perform には操作の ID を渡す")
            }
            let actionID = arguments[index + 1]
            run { try await provider.perform(actionID) }
        }
    }

    /// ツール独自のオプションで、結果を `--summary` と同じ形の JSON で出して終わる。
    public static func respond<T: Encodable>(_ body: @escaping @Sendable () async throws -> T) -> Never {
        run {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            let data = try encoder.encode(await body())
            print(String(decoding: data, as: UTF8.self))
        }
    }

    private static func run(_ body: @escaping @Sendable () async throws -> Void) -> Never {
        Task.detached {
            do {
                try await body()
                exit(0)
            } catch {
                fail(error.localizedDescription)
            }
        }
        // dispatchMain() では RunLoop が回らず、CoreLocation などのデリゲートが呼ばれない。
        while true {
            RunLoop.main.run(mode: .default, before: .distantFuture)
        }
    }

    private static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(1)
    }
}

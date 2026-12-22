# Perch

メニューバーに常駐し、ツール（ExtensionKit の拡張）の状態と操作をまとめて出すアプリ。

- `Perch/`: アプリ本体。`project.yml` から XcodeGen で `Perch.xcodeproj` を作る。
- `Sources/PerchKit/`: ツールが使うパッケージ PerchKit。リポジトリのルートの `Package.swift` で提供する。

## PerchKit

Perch にツールを載せるための決まり（v1）と、その実装。

### ツールが守ること

1. **アプリは単独でも動く。** Perch がなくても、ツールのアプリだけで設定と操作ができる。
2. **ExtensionKit の拡張を 1 つ持つ。**
   - ターゲットの種類は ExtensionKit extension（`Contents/Extensions` に入る）。サンドボックス必須。
   - `EX_ENABLE_EXTENSION_POINT_GENERATION = YES` を設定する。
   - `@main` の型を `PerchTool` に準拠させ、拡張点 `com.shsw228.perch` / `tool.v1` に結び付ける。
3. **`PerchTool` で次の 2 つを返す。**
   - `settings`: Perch のウィンドウに出す設定画面（シーン ID `settings`）。
   - `provider`: `PerchToolProvider`。メニューバーに出す要約（アイコン・1 行の状態・説明・操作・値）と、操作の実行。
4. **アプリは CLI を受け付ける。** `main` で `PerchToolCLI.handle(CommandLine.arguments, provider:)` を呼ぶ。
   - `--summary`: 要約を JSON で出す。
   - `--perform <操作 ID>`: 操作を実行する。
   - 要約の `values` に、スクリプトが読む値を入れる。キーの意味はツールの README に書く。
5. **リポジトリのルートに `perch-tool.json` を置く。** Perch が git から取り込むときに読む。

```json
{
  "schemaVersion": 1,
  "name": "VPN Access",
  "project": "VPNAccess.xcodeproj",
  "scheme": "VPNAccess",
  "product": "VPN Access.app",
  "launchAgents": ["com.shsw228.vpnaccess.agent"]
}
```

| キー | 意味 |
|---|---|
| `project` | ルートからの Xcode プロジェクトのパス。ルートに `project.yml` があれば、取り込むときに XcodeGen で作る |
| `scheme` | Release でビルドするスキーム |
| `product` | ビルドしてできるアプリの名前。`~/Applications` に入れる |
| `launchAgents` | 省略可。入れ替える前に止める LaunchAgent のラベル |

6. **PerchKit は SwiftPM の URL で参照する。** 取り込みはツールのリポジトリだけを取得するので、相対パスでは解決できない。

```yaml
packages:
  Perch:
    url: https://github.com/shsw228/Perch.git
    from: 1.0.0

targets:
  MyTool:
    dependencies:
      - package: Perch
        product: PerchKit
```

### 拡張の制約（守らないと動かない）

- 拡張はサンドボックスで動くので、権限が要る処理（SSID・ネットワーク設定・任意のファイルなど）はできない。ツールのアプリを常駐プロセス（`SMAppService.agent` で登録する LaunchAgent）として起動し、XPC で頼む。
- 位置情報などの許可を求めるのは、画面を持つアプリ本体。常駐プロセスや拡張は確認を出せない。

### 常駐プロセス（`PerchAgent`）

常駐プロセスの待ち受けと呼び出しは PerchKit に入っている。ツールが書くのは、XPC のプロトコルとその実装だけ。

- 常駐プロセス側: `PerchAgent.run(machServiceName:interface:exportedObject:onStart:)`。`--agent` などの引数で起動されたときに呼ぶ。
  - `NSApplication` を Dock に出さずに立ち上げ、Launch Services に登録させる。launchd が直接起動したプロセスは登録されず、アプリに付いた許可が効かないため。
  - 接続してくる相手は、自分と同じチームの署名を持つものだけを受け付ける。
- 呼ぶ側（拡張など）: `PerchAgentConnection<Proxy>(machServiceName:interface:)` の `call`。つながらなければ `PerchAgentUnavailableError` を投げる。
- launchd の plist はアプリの `Contents/Library/LaunchAgents` に入れ、`BundleProgram` と `MachServices` を書く。例は VPN Access の `LaunchAgents/`。
- 拡張の entitlements に、Mach サービス名の `com.apple.security.temporary-exception.mach-lookup.global-name` を足す。

### 入れ方

Perch のメニューの「git から取り込む…」にリポジトリの URL を入れる。取得・ビルド・`~/Applications` への配置・登録まで行う。入れたツールは、「ツールを管理…」で有効にする。

手で入れるときは、ツールのアプリを `~/Applications` に置き、ビルドした側の登録を `lsregister -u` で外してから、「ツールを管理…」で有効にする。

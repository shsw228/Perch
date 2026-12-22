# Perch

メニューバーに常駐し、ツール（ExtensionKit の拡張）の状態と操作をまとめて出すアプリ。ウィンドウのサイドバーには、各ツールの状態を並べる「ダッシュボード」と、ツールごとの設定を開く「アプリケーション」の一覧がある。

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
     - `status()` でダッシュボードに出す状態（`PerchToolStatusItem` の配列。項目名・値・アイコン・`tone` は `neutral` / `good` / `warning` / `bad`）を返せる。省略すると要約の説明を出す。PerchKit 1.1.0 から。
     - 要約と状態を同じ時点の値から作るときは `report()` を実装する（既定は `summary()` と `status()` を順に呼ぶ）。PerchKit 1.2.0 から。
     - 要約や状態が変わるたびに `changes()` で値を流すと、Perch はそのたびにそのツールだけ読み直す。実装しない（nil を返す）ツールは、ダッシュボードを開いたときに読み直す。PerchKit 1.3.0 から。
4. **アプリは CLI を受け付ける。** `main` で `PerchToolCLI.handle(CommandLine.arguments, provider:)` を呼ぶ。
   - `--summary`: 要約を JSON で出す。`status` に `status()` の結果が入る。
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
  "launchAgents": ["com.shsw228.vpnaccess.agent"],
  "postInstallArguments": ["--register-agent"]
}
```

| キー | 意味 |
|---|---|
| `project` | ルートからの Xcode プロジェクトのパス。ルートに `project.yml` があれば、取り込むときに XcodeGen で作る |
| `scheme` | Release でビルドするスキーム |
| `product` | ビルドしてできるアプリの名前 |
| `launchAgents` | 省略可。入れ替える前に止める LaunchAgent のラベル |
| `postInstallArguments` | 省略可。入れたあと、この引数でアプリを一度起動する（常駐プロセスの登録など） |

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
- 拡張からツールのアプリを開くときは、アプリに URL スキームを持たせてその URL を開く。サンドボックスからはアプリのパスを開けない（Perch で取り込んだアプリは `~/Library/Application Support/Perch/Tools/` にある）。

### 常駐プロセス（`PerchAgent`）

常駐プロセスの待ち受けと呼び出しは PerchKit に入っている。ツールが書くのは、XPC のプロトコルとその実装だけ。

- 常駐プロセス側: `PerchAgent.run(machServiceName:interface:exportedObject:onStart:)`。`--agent` などの引数で起動されたときに呼ぶ。
  - `NSApplication` を Dock に出さずに立ち上げ、Launch Services に登録させる。launchd が直接起動したプロセスは登録されず、アプリに付いた許可が効かないため。
  - 接続してくる相手は、自分と同じチームの署名を持つものだけを受け付ける。
- 登録: 常駐プロセスは既定でオン。ツールのアプリが起動したとき（画面でも CLI でも）に `PerchAgent.registerIfNeeded(plistName:)` を呼ぶ。画面の有効・無効は `PerchAgent.setEnabled(_:plistName:)` を使う（外したら自動では登録し直さない）。拡張からは登録できないので、`perch-tool.json` の `postInstallArguments` で、取り込んだ直後にアプリを起動して登録させる。
- 呼ぶ側（拡張など）: `PerchAgentConnection<Proxy>(machServiceName:interface:)` の `call`。つながらなければ `PerchAgentUnavailableError` を投げる。
- launchd の plist はアプリの `Contents/Library/LaunchAgents` に入れ、`BundleProgram` と `MachServices` を書く。例は VPN Access の `LaunchAgents/`。
- 拡張の entitlements に、Mach サービス名の `com.apple.security.temporary-exception.mach-lookup.global-name` を足す。

### 入れ方

- **Perch のツールとして入れる**: Perch のウィンドウの「git から取り込む…」にリポジトリを入れる（`github.com/owner/repo`・`owner/repo`（GitHub）・https・ssh・ローカルのパス）。取得・Release ビルド・登録まで行い、アプリは `~/Library/Application Support/Perch/Tools/` に置く（`~/Applications` には置かない）。
  - バージョンは SwiftPM の依存と同じ考え方で指定する: 次のメジャーまで（Up to Next Major）・次のマイナーまで（Up to Next Minor）・タグの完全一致（Exact）・既定ブランチの最新・ブランチ・コミット。範囲の指定では、プレリリース（`-` を含むタグ）は選ばない。
  - Perch は設定の間隔（既定は 1 日）で `git ls-remote` を使って更新を調べる。「自動で更新する」がオンのツールは取り込み直し、オフのツールはメニューに「アップデートがあります」と出して、そこから更新できる。コミットを指定したものは更新しない。
- **単体のアプリとして入れる**: ツールのアプリを `/Applications` か `~/Applications` に置く。Perch が無くても、アプリの画面と CLI で使える。

有効・無効は、Perch の設定の「ツール」タブで切り替える（システムの画面で、Perch から直接は変えられない）。取り込み元・版の指定・自動更新は、ツールの画面の見出しのメニュー「取り込みの設定…」で変える。動いている Perch は、あとから登録した拡張や入れ替えた拡張の画面を出せない。そのため、更新は用意だけして次に Perch を起動したときに入れ替え、初めて取り込んだツールは次の起動から使える。すぐ反映したいときは、メニューの「Perch を再起動して反映」を使う。同じツールを両方に入れない（バンドル ID が同じなので、どちらが使われるか決まらない）。

スクリプトからツールを呼ぶときは、置き場所に頼らずバンドル ID で起動する（`open -W -n --stdout <FILE> -b <バンドル ID> --args …`）。

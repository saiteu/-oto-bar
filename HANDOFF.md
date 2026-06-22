# NowPlayingBar Handoff

## Project Location

正式な作業フォルダはここです。

```text
/Users/koukisaitou/developer/oto-bar
```

macOS / Finder / shell 上では `developer` が `Developer` と表示される場合がありますが、同じ場所です。

古い誤配置フォルダ `/Users/koukisaitou/Documents/oto-bar` は削除済みです。そのため、古いチャットでは Codex UI に「現在の作業ディレクトリがありません」と表示されることがあります。

## Current Goal

macOS SwiftUI menu bar app named `NowPlayingBar`.

Spotify の現在再生中の曲を macOS メニューバーに表示します。

表示仕様:

```text
♪ Artist - Track Title
```

Spotify が起動していない場合:

```text
Spotify not running
```

Spotify が起動しているが再生中でない場合:

```text
Not playing
```

## Current Implementation

Main source:

```text
Sources/NowPlayingBar/NowPlayingBarApp.swift
```

現在は `MenuBarExtra` ではなく、`NSStatusItem + SwiftUI NSPopover` 構成です。

理由:

- メニューバーに小さいジャケット画像を表示しやすい
- クリック時に SwiftUI の詳細 popover を出しやすい
- テキストと画像を同時に扱いやすい

実装済み:

- Spotify を AppleScript / `NSAppleScript` で2秒ごとにポーリング
- メニューバーに短い再生情報を表示
- 長いメニューバーテキストは一定幅にして marquee 風にスクロール
- メニューバー表示は `NSStatusItem.variableLength` 任せにせず、短い文字列も計測した幅に固定
- `NSStatusBarButton` のセルは単一行 + clipping に設定し、長い曲名で2行化しないようにしている
- ジャケット画像の横ブレ対策として、標準の `button.image + button.title` レイアウトではなく、`NSStatusBarButton` 内に固定配置の `NowPlayingStatusView` を載せている
- メニューバー文字は `NSTextField` ではなく `NowPlayingStatusView.draw(_:)` で描画し、縦位置を少し下げている
- popover からメニューバー最大幅を `160...280` の範囲で調整可能。値は `UserDefaults` の `menuBarWidth` に保存
- Spotify 非起動時の表示
- 非再生時の表示
- `artwork url of current track` を取得
- 取得できた場合、メニューバーに小さいジャケット画像を表示
- クリック時 popover で大きめのジャケット表示
- popover に曲名、アーティスト、アルバム、再生状態を表示
- popover の再生状態を小さなステータス pill として表示
- メニューバー表示幅は曲名の長短に関係なく設定値を維持
- 文字数ではなく実際の描画幅を基準に marquee スクロールを開始
- 操作中も止まりにくいよう marquee タイマーを common RunLoop mode で実行
- 曲が変わった時、約1.5秒の強い緑フラッシュ、横切るシャイン、ジャケットの大きめバウンス、
  曲名のスライドイン、光の粒12個を一度だけ再生
- SF Symbols のアイコン操作ボタン
  - previous track
  - playpause
  - next track
- Spotify アプリを開くボタン
- Spotify Web API のPKCE接続
  - Client ID は `UserDefaults` に保存
  - access token / refresh token は、発行時のClient IDとOAuth scopesと一緒にKeychainに保存
  - token refresh時は設定欄の現在値ではなく、tokenに紐づくClient IDを使う
  - access token は自動更新するが、Spotifyのrefresh token自体は6ヶ月で失効するため、完全な永久接続は不可
  - refresh token失効時は `Reconnect required: Spotify session expired` を維持し、次回ポーリングで `Not connected` に上書きしない
  - 旧Keychain形式は、設定欄にClient IDが残っている場合だけ移行する
  - 新しいAPI権限が増えた時は `Reconnect required: Spotify permissions updated` を表示
  - Redirect URI は `nowplayingbar://spotify-callback`
- Web API接続時、popover に再生位置、shuffle/repeat、人気度、リリース年、explicit、アーティスト画像、
  ジャンル、フォロワー数、アーティスト人気度を表示
- Web API接続時、Genre Tags、Artist Orbit、Saved track状態、Followed artist状態を表示
- Saved track / Follow artist はポップオーバー下部の小さいトグルボタンから操作可能
- Saved track と Followed artist の状態確認はSpotify推奨の `/me/library` endpoint を使う。
  旧 `/me/tracks` 系と旧 `/me/following` 系はDeprecated扱い
- Artist follow/unfollow は `/me/library` を優先し、失敗時だけ旧 `/me/following` endpoint にフォールバック
- 権限不足や再認証が必要な時は、設定画面だけでなくpopover内にも短い通知を出す
- popover は `430 x 430` のジャケット正方形に合わせ、曲情報・再生操作・補助操作を前面HUDとして直接オーバーレイ
- 再生操作と補助操作は丸いmaterialアイコンボタン。hover時に明るくなり、軽く拡大する
- popover のジャケットとアーティストカードからSpotifyを開ける
- Spotify API設定とMenu Bar幅設定はpopover内のDisclosureGroupではなく、歯車ボタンから開く別ウィンドウに移動
- popover 下部は小さなアイコンボタンだけに整理
  - Open Spotify
  - Settings
- Refresh と Quit はpopoverから外し、設定ウィンドウ内に配置
- Spotify が操作不可の状態では操作ボタンを disabled
- メニューバーのジャケット画像を中央クロップ + 角丸で表示

AppleScript controls:

- `playpause`
- `next track`
- `previous track`

## Build / Run

作業フォルダへ移動:

```sh
cd /Users/koukisaitou/developer/oto-bar
```

ビルド:

```sh
make build
```

起動:

```sh
make run
```

アプリとして `/Applications` に登録して起動:

```sh
make install
```

インストール先:

```text
/Applications/NowPlayingBar.app
```

アンインストール:

```sh
make uninstall
```

## Verified So Far

以下は前チャットで確認済みです。

- `make build` 成功
- `make install` 成功
- `/Applications/NowPlayingBar.app` 存在確認済み
- `Info.plist` は `plutil -lint` OK

今回の続きで確認済み:

- `make build` 成功
- popover の幅を `400`、ジャケットを `136x136` に調整
- 操作ボタンを `42x42` に拡大
- メニューバー用ジャケットの縮小処理を中央クロップ + 角丸に変更
- 曲名が長い場合、メニューバーの表示幅を `280` に固定して文字列をスクロール
- 長いタイトルで一瞬2行化・横幅が不定長化する問題への対策として、attributed title と単一行 clipping を使用
- `make install` 成功、`/Applications/NowPlayingBar.app` を修正版へ入れ替え済み
- ジャケット画像がスクロール中に左右へブレる問題への対策として、画像とテキストを固定フレームの custom subview に分離
- `make build` 成功、`make install` 成功
- 文字が上側に見える問題への対策として、メニューバー文字を自前描画へ変更
- 他アプリのメニューを潰しにくいよう、長い曲名のデフォルト幅を `220` に縮小
- popover に `Menu bar width` スライダーを追加
- `Resources/AppIcon.svg` と `Resources/NowPlayingBar.icns` を追加
- `Info.plist` に `CFBundleIconFile` を追加
- `make install` 成功、`/Applications/NowPlayingBar.app` を修正版へ入れ替え済み

プロセス確認の `pgrep -fl NowPlayingBar` は、この Codex 環境では `sysmond service not found` で失敗しました。アプリのビルドや install の失敗ではありません。

## Permissions Notes

`Info.plist` に以下を入れています。

```text
NSAppleEventsUsageDescription
```

NowPlayingBar は AppleScript / Apple Events で Spotify を読む・操作するため、初回実行時に macOS の Automation 権限が出る可能性があります。

拒否した場合はここで再許可します。

```text
System Settings > Privacy & Security > Automation > NowPlayingBar > Spotify
```

コード内にも AppleScript 権限に関するコメントを入れています。

## Important User Context

ユーザーは最初にこの AppleScript が Mac で動作確認済みと共有しています。

```sh
osascript -e 'tell application "Spotify" to if it is running then artist of current track & " - " & name of current track'
```

返却例:

```text
ano - 鯨の骨
```

この確認済みパターンに寄せて、Spotify の running 判定も `tell application "Spotify"` 内で扱う方針です。

## Current Git State

`/Users/koukisaitou/developer/oto-bar` は `git init` 済みです。

ただし、まだ初回 commit はしていません。現状のファイルは未追跡です。

主なファイル:

```text
.gitignore
Info.plist
Makefile
Package.swift
README.md
Sources/NowPlayingBar/NowPlayingBarApp.swift
HANDOFF.md
```

## Good Next Steps

優先度順:

1. 実機で `/Applications/NowPlayingBar.app` の UI を目視確認
2. 必要なら実機で見ながらメニューバーテキストのスクロール速度、表示文字数、縦位置を微調整
3. アプリアイコンのデザインを本番向けに詰める
4. ログイン時自動起動が必要なら `SMAppService` を検討
5. Bundle Identifier を正式なものへ変更
6. 必要なら初回 commit

## Known Caveats

- `NSStatusItem` の画像は `18x18` に縮小しています。現在は中央クロップ + 角丸にしていますが、実機で粗く見える場合はサイズや補間を再調整してください。
- artwork URL が取れない曲では SF Symbols の `music.note` を表示します。
- Swift Package から簡易 `.app` バンドルを作っているため、Xcode プロジェクトはまだありません。
- `/Applications` への install は `make install` で行います。

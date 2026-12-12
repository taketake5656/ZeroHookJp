# ZeroHook 日本語版（非公式）

[ZeroHook](https://github.com/GS-ZeroHook/ZeroHook) の画面を日本語にした、非公式のフォークです。
本家のコードには手を加えず、ビルドするときに辞書で英語の文字列を日本語に置き換えています。

- 本家：[GS-ZeroHook/ZeroHook](https://github.com/GS-ZeroHook/ZeroHook)（英語版。[README（英語）](../README.md)）
- 元にしたバージョン：v1.3.9
- このフォークは GS（本家の作者）とは関係ありません。日本語版についての問い合わせを本家に送らないでください

![ZeroHook の画面（本家の英語版）](../assets/preview.png)

## ZeroHook とは

Windows 10 / 11 向けの、無料でオープンソースの PowerShell 製ツールです。

- ゲームに入り込むオーバーレイの DLL（Steam、Discord、NVIDIA、AMD など）、Vulkan のレイヤ、Xbox Game Bar の録画、テレメトリ、プレイ中も裏で動き続ける RGB やマザーボードのソフトを見つけてブロックします
- 実行中のゲームに、どのフックの DLL が読み込まれているかをリアルタイムで表示します（ライブ DLL フック）
- PC の設定、DPC/ISR の遅延、MSI モードを読み取り専用で確認します（PC 診断）
- Windows が記録したクラッシュやドライバのエラーを、分かりやすく説明します（Windows のエラー）
- ゲームを Windows Defender の除外に追加できます
- ファイルを削除したり書き換えたりしないので、「すべて元に戻す」でいつでも元の状態に戻せます

詳しい機能、効果の測定結果、ブロックの対象の一覧は、本家の [README（英語）](../README.md) を見てください。

## 日本語版の入手方法

今のところ、配布用の exe はありません。下の手順で、自分の PC でビルドしてください。

### 必要なもの

- Windows 10 / 11
- Windows PowerShell 5.1（Windows に標準で入っています）
- C# コンパイラ：.NET SDK か Visual Studio があればそれを使います。なければ Windows 標準の .NET Framework 4.x の `csc.exe` を使います

### ビルドの手順

1. このリポジトリをクローンするか、ZIP でダウンロードして展開します
2. ZeroHook を起動している場合は閉じます
3. `Build-Japanese.cmd` をダブルクリックします（または PowerShell で次を実行します）

   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File .\tools\i18n\Build-Japanese.ps1
   ```

4. `out\ja\ZeroHook.exe` ができます。起動すると管理者の権限を求められます

## 本家との違い

- 画面に表示される文字列を日本語にしています（メイン画面、各タブ、ダイアログ、ログ欄の本文など）
- 日本語のフォントで表示されるように、フォントの指定に Yu Gothic UI と BIZ UDGothic を加えています
- 更新の確認先を、本家ではなくこのフォークにしています。英語版で上書きされないようにするためです。起動時の更新の確認は、既定でオフです

## 英語のまま残しているもの

- 診断ログ、バグ報告、システムスキャン：本家（GS）に送るためのものです
- 更新履歴の本文：量が多く、リリースごとに変わるためです
- ログ欄の先頭のバッジ（`[BLOCKED]`、`[TIP]` など）：プログラムがこの文字で判定しているためです
- アプリ名、サービス名、DLL 名、他社アプリのメニュー名
- DPC と遅延のチェックのレポート本文：AI に貼り付けて読ませるための技術的なレポートです

## 不具合を見つけたら

- 翻訳の誤りや、日本語版だけで起きる不具合は、このリポジトリの Issues に書いてください
- ZeroHook 自体の不具合と思われる場合は、英語の公式版で再現することを確かめてから、本家に報告してください。日本語版のログには日本語が混ざるためです

## ライセンス

本家と同じ [GNU General Public License v3.0](../LICENSE) です。

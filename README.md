# MSX AirDeck

<img src="docs/images/icon.png" width="96" alt="MSX AirDeck のアイコン">

**SCC / FM / PSG music player for ESERAM Air**

MSX 実機を音楽プレーヤーにする Windows アプリです。PC で曲を選ぶと、[ESERAMair](https://github.com/t-bucchi/ESERAMair) 経由の WiFi で MSX に送られ、**スナッチャー / SD スナッチャー付属のサウンドカートリッジ（SCC）** や **MSX-MUSIC（FM 音源）** で鳴ります。SD カードやフロッピーの抜き差しは要りません。

<p>
<img src="docs/images/msx-scc.png" width="400" alt="MSX 側の画面 (SCC の曲)">
<img src="docs/images/msx-fm.png" width="400" alt="MSX 側の画面 (FM 音源の曲)">
</p>

<sub>MSX 実機の画面（Sony HB-F1XV）。左: SCC の曲（SD スナッチャー）、右: FM 音源の曲</sub>

<img width="996" height="703" alt="image" src="https://github.com/user-attachments/assets/decbc408-dad9-4746-b50f-fee9f37fb430" />



## 特長

- **MSX 実機の音源で鳴らす** … SCC（スナッチャー付属・SD スナッチャー付属のどちらのカートにも対応）、PSG、MSX-MUSIC（FM 音源）
- **カートがなくても FM と PSG は鳴る** … サウンドカートリッジを挿していないときは、メモリマッパー（SD Mapper など）に曲を読み込み、FM 音源と PSG だけで鳴らします（SCC の音は出ません）
- **PC から曲を選ぶだけ** … ESERAMair の WiFi 経由で MSX に送るので、メディアの抜き差しは不要
- **VGM / VGZ をそのまま使える** … PC 側で MSX 向けの軽い形式に変換して送ります。64KB を超える長い曲も、MSX 側で読み足しながら再生します
- **音楽プレーヤーらしいアプリ** … ゲームごとのアルバム表示、複数のプレイリスト、連続再生（ループ回数を指定）、検索、再生中の表示

## 必要なもの

- MSX2 / MSX2+ / turboR（Disk BASIC が動くもの）
- [ESERAMair](https://github.com/t-bucchi/ESERAMair)（Nextor で RAM ディスクとして使える状態にしたもの）
- スナッチャー付属 または SD スナッチャー付属のサウンドカートリッジ（本体のスロットに直接挿す）。SCC の曲を鳴らすときに必要
- カートがないときは、空きが 128KB 以上あるメモリマッパー（SD Mapper などで、Nextor が MSX-DOS2 として動いているもの）。FM と PSG の曲だけ鳴ります
- FM 音源の曲を鳴らす場合は、MSX-MUSIC 内蔵の機種または FM-PAC
- Windows 10 / 11 の PC（.NET Framework 4.x。Windows に最初から入っています）と 2.4GHz の WiFi
- 再生したい曲の VGM / VGZ ファイル（付属していません）

## ダウンロード

[Releases](../../releases) から `MSX-AirDeck-v1.3.1.zip` をダウンロードして展開してください。中身は次の 2 つです。

- `AirDeck.exe` … アプリ本体（MSX 側のプレイヤーも入っています）
- `はじめにお読みください.txt` … 準備・使い方・困ったときの説明書（[docs/user-guide.txt](docs/user-guide.txt) と同じ内容）

インストールは不要です。署名をしていないアプリなので、初回の起動で「Windows によって PC が保護されました」と出たら「詳細情報」→「実行」を押してください。

## 使い方（概要）

1. ESERAMair を Nextor で使える状態にする（ESERAMair の公式ドキュメント参照）
2. `AirDeck.exe` を起動して「接続確認」（アドレス欄は最初から ESERAMair の名前 `eseram.local` になっています。つながらないときは ESERAMair の IP アドレスを入れる）
3. 「MSX側を準備…」でサウンドカートリッジのスロットを選ぶと、MSX 側のプレイヤーと自動起動の設定が ESERAMair に書き込まれる
4. MSX を再起動すると、コンポ風の画面で「WAITING FOR PC」と表示される
5. アプリに VGM / VGZ をドラッグ＆ドロップし、ダブルクリックで再生

作者が開発中のランチャー AirDesk が ESERAMair に入っているときは、「MSX側を準備…」は `AUTOEXEC.BAS` を書き換えず、ランチャーに AirDeck を登録します。ランチャーから起動した AirDeck は、ESC か、PC の AirDesk の「■ アプリを終わらせる」で終わり、ランチャーに戻ります。

詳しくは [docs/user-guide.txt](docs/user-guide.txt) をご覧ください。

## 仕組み

```
Windows アプリ ──WiFi (REST API)──▶ ESERAMair (Nextor RAM ディスク)
  VGM を .scm に変換して送る           曲ファイル + 再生依頼 (AIRDECK.REQ)
                                              │
MSX: AIRDECK.BIN ── 2 秒ごとに再生依頼を確認 ─┘
  曲をサウンドカートの RAM (64KB) に読み込み、画面更新の割り込みで
  SCC / PSG / MSX-MUSIC のレジスタに 1/60 秒ずつ書き込んで演奏する
  (カートがないときは、メモリマッパーのセグメント 8 つに読み込み、PSG / MSX-MUSIC だけ)
```

## 注意

- 曲データ（VGM / VGZ）は付属していません。著作権のある曲の扱いはご自身の責任でお願いします
- ESERAMair は同人ハードウェアです。公式ドキュメントの注意事項もご確認ください
- MSX がディスクを読んでいる最中に PC から大きなファイルを書き込むと、ESERAMair が止まることがあります。止まったときは MSX の電源を入れ直してください（アプリは、長い曲から切り替えるときに一度停止してから送るなど、重ならないようにしています）
- 動作確認: Sony HB-F1XV（MSX2+、MSX-MUSIC 内蔵）+ ESERAMair + スナッチャー / SD スナッチャー付属カート
- カートがないときは、MSX の画面の一番下に「NO SCC CART  FM PSG ONLY」と出ます。メモリマッパーが借りられないとき（MSX-DOS1 や、内蔵の 64KB だけのとき）は「NO SCC CART」のままで、曲は鳴りません

## 謝辞

- PC と MSX を WiFi でつなぐ [ESERAMair](https://github.com/t-bucchi/ESERAMair)（ぶっちさん）がなければ、このアプリは生まれませんでした。
- 動作確認には、[File-Hunter](https://www.file-hunter.com/) の VGM アーカイブ（https://download.file-hunter.com/Music/VGM/）の VGM ファイルを使わせていただきました。MSX の音楽を保存・公開してくださっていることに感謝します。
- MSX 側のプログラムは [sjasmplus](https://github.com/z00m128/sjasmplus) でアセンブルしています。

## ライセンス

[PolyForm Noncommercial License 1.0.0](LICENSE.md) です。要点は次のとおりです（正式な条件は英語の本文が優先します）。

- **個人での利用・改造・再配布は自由**です（趣味、研究、教育、非営利団体での利用など）
- **販売など、商用での利用はできません**
- 再配布するときは、ライセンスの本文（または URL）と、LICENSE.md の先頭にある `Required Notice:` の行を一緒に渡してください

同梱しているアセンブラ sjasmplus（`tools/sjasmplus/`）には、元の BSD 3-Clause ライセンスが適用されます（[THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md)）。

## 開発者向け

ビルド・テスト・ソースの構成・ファイル形式は [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md) にまとめています。必要なものはすべてリポジトリに入っていて、`.\build.ps1` でビルドできます（アセンブラ sjasmplus を同梱、C# は Windows 付属の .NET Framework のコンパイラを使用）。

# MSX AirDeck 開発者向けドキュメント

MSX 実機の SCC（スナッチャー / SDスナッチャー付属サウンドカートリッジ）・FM 音源（MSX-MUSIC）・PSG で、PC から送った VGM を再生する音楽プレーヤーです。利用者向けの説明書は [docs/user-guide.txt](user-guide.txt)（配布 zip では「はじめにお読みください.txt」）です。

## 開発を再開するとき（環境の再現）

このフォルダ（`msx-airdeck`。GitHub のリポジトリ名と同じ）が正本です。ソース・ビルド用ツール・テストがすべて入っていて、ほかに入れるものはありません（アセンブラ sjasmplus は `tools\sjasmplus\` に同梱、C# コンパイラは Windows 付属の .NET Framework 4.x のもの）。

変更の履歴は git で記録しています（Git for Windows）。sjasmplus 1.24.1 は https://github.com/z00m128/sjasmplus の公式リリース（BSD 3-Clause ライセンス）です。

1. **ビルド:** `.\build.ps1` → `build\AIRDECK.BIN`（MSX 側）、`build\AirDeck.exe`（Windows アプリ。AIRDECK.BIN を同梱）など
2. **テスト:**
   - `.\tests\test-converter.ps1` … VGM→SCM 変換（SCC/PSG/FM、ループ、FM の鳴らし直し）
   - `.\tests\test-rest.ps1` / `.\tests\test-app.ps1` … ESERAMair を模したサーバーで送受信（PowerShell 版 / アプリ）
   - `.\tests\run-emulator-tests.ps1 [-BigScm 長い曲.scm]` … Z80 エミュレータで MSX 側を検証（画面のプレビュー、演奏、読み足し再生、起動時の動作）
3. **ESERAMair を開発用の状態に戻す:**
   - Nextor で使える状態にする（docs/user-guide.txt の「ESERAMair の準備」）
   - アプリの「MSX側を準備…」（または `.\airdeck.ps1 setup -HostName <IP>`）で AIRDECK.BIN と AUTOEXEC.BAS を書き込む
   - ほかの用途に使う前に、ESERAMair のブラウザ画面「ROM Image Operation → Download」で中身全体（1MB）を保存しておけば、同じ画面の Upload で丸ごと戻せる
4. **配布用 zip:** `.\tools\make-dist.ps1` → `dist\MSX-AirDeck-v<版>.zip`（版は `app\MainForm.cs` の `AppVersion`）
5. **実機での確認に使った構成:** Sony HB-F1XV（MSX2+、MSX-MUSIC 内蔵）、スロット1 = ESERAMair、スロット2 = SDスナッチャー付属カート（スナッチャー付属カートでも確認済み）

## 構成

- `src/airdeck.asm` … MSX 側プレイヤー（SCREEN 2 のコンポ風画面、VSYNC 割り込みで演奏、読み足し再生、MSX-MUSIC 検出）
- `src/scc.asm` … SCC / SCC-I の検出・制御ライブラリ
- `src/scctest.asm` / `src/sccdiag.asm` … 開発初期のテスト演奏・検出の診断（配布には不要）
- `tools/SccConvert.cs` … VGM → SCM 変換（アプリと PowerShell 版で共用）
- `app/` … Windows アプリ（`MainForm.cs` 画面、`EseramClient.cs` ESERAMair との通信、`AirDeck.ico` アイコン）
- `tools/MakeIcon.cs` … アイコン（`app/AirDeck.ico` と `docs/images/icon.png`）を MSX の 512 色の範囲のドット絵として作る。作り直すときは `csc /r:System.Drawing.dll /out:build\MakeIcon.exe tools\MakeIcon.cs` → `build\MakeIcon.exe .`
- `airdeck.ps1` … PowerShell 版のツール（play / stop / convert / setup / status）
- `tests/` … テスト一式と Z80 エミュレータ（`tests/preview/`）
- `demo/` … オリジナルのデモ曲「Neon Corridor」とその生成スクリプト
- `docs/user-guide.txt` … 利用者向けの説明書

## SCC プレイヤー（ESERAMair 連携）

PC から曲を指定すると、MSX 実機のサウンドカートリッジで鳴ります。SD カードの抜き差しは要りません。

```
PC: airdeck.ps1 ──WiFi/REST──▶ ESERAMair (スロット1, Nextor RAMディスク)
                                   │  AD0001.SCM (曲) / AIRDECK.REQ (再生依頼)
MSX: AIRDECK.BIN ── 2秒ごとに AIRDECK.REQ を確認 ──▶ 曲をカートの RAM 64KB に読み込み
                                   └──▶ SCC カート (スロット2) + 本体 PSG で演奏
```

### Windows アプリ（AirDeck.exe）

`build\AirDeck.exe` をダブルクリックで起動します。インストールは不要で、Windows に入っている .NET Framework 4.x で動きます。

- **ライブラリ:** 「曲を追加…」「フォルダを追加…」、またはエクスプローラーから VGM / VGZ / SCM をドラッグ＆ドロップすると、ライブラリに入ります。
- **左のツリー:** 「すべての曲」「アルバム」（ゲーム名ごと。ゲーム名がなければフォルダ名）「プレイリスト」。選んだものの曲が右の一覧に出ます。一覧の上の検索欄で絞り込めます（Ctrl+F）。
- **プレイリスト:** 「＋ プレイリスト」やツリーの右クリックで作成・名前変更・削除。一覧の右クリックで「プレイリストに追加」、プレイリスト表示中は ▲▼ で並べ替え、Delete で外せます。アルバムを右クリックすると、そのアルバムをまとめてプレイリストにできます。プレイリストを表示中に追加した曲は、そのプレイリストにも入ります。
- **再生:** 曲をダブルクリック（または Enter）で MSX に送ります。その曲を含むアルバム／プレイリストの中を「|◀ 前」「次 ▶|」と連続再生で進みます。
- **再生中の表示:** 上部にゲーム名、曲名、進行バー、経過時間、次に流れる曲を表示します。
- **連続再生:** チェックを入れると、ループ曲は指定した回数ループしたところで次の曲へ進みます（PC 側の時計で計るので、多少前後します）。
- **MSX側を準備…:** AIRDECK.BIN（exe に同梱）と AUTOEXEC.BAS を書き込みます。SCC カートのスロットも選べます。ESERAMair に AirDesk のランチャー（`AIRDESK.CAT`）があるときは、AUTOEXEC.BAS には触らず、ランチャーに AirDeck を登録します（`AIRDECK.APP` を書き込み、ランチャーの一覧に追加）。
- 設定・ライブラリ・プレイリストは `%APPDATA%\AirDeck`（settings.txt / library.txt / playlists\*.m3u）に保存されます。前の版の playlist.m3u は、ライブラリとプレイリスト「メイン」に引き継がれます。起動時に `--data <フォルダ>` を付けると保存場所を変えられます（動作確認用）。

コマンドで操作したい場合は、下の `airdeck.ps1` も使えます（AIRDECK.REQ の形式が同じなので混ぜて使えます）。

### 初回の準備

1. ESERAMair を公式の Getting Started どおり Nextor で使える状態にする（BASIC で `FILES` が通る状態）。
2. PC と ESERAMair を同じ WiFi につなぐ（既定のホスト名は `eseram.local`）。
3. PC で:

```powershell
.\build.ps1
```

```powershell
.\airdeck.ps1 setup
```

`AIRDECK.BIN` と、それを自動起動する `AUTOEXEC.BAS`（SCC カートはスロット 2）が ESERAMair に書き込まれます。すでに `AUTOEXEC.BAS` がある場合は止まるので、上書きしてよければ `-Force` を付けます。ランチャー（AirDesk）があるときは、`AUTOEXEC.BAS` には触らずランチャーに登録します。

4. MSX を再起動すると `Waiting for PC...` と表示されて待機します。

### 再生

```powershell
.\airdeck.ps1 play "C:\music\song.vgz"
```

```powershell
.\airdeck.ps1 stop
```

- `play` は VGM / VGZ を変換して送ります。MSX は 2 秒以内に切り替わります。
- `convert` は変換だけを行い、`.scm` を作ります。`play` には `.scm` も渡せます。
- `status` は ESERAMair の状態、ファイル一覧、再生依頼を表示します。
- IP で指定する場合は `-HostName 192.168.1.50` を付けます。
- MSX 側は ESC で BASIC に戻ります。

### MSX 側の画面

90 年代初期の黒いミニコンポ風の画面です（SCREEN 2 のタイルで描画し、MSX2 以降はパレットも独自の色にします）。つや消しの黒いボディにシルバーの文字、濃紺の表示窓にシアンの文字、経過時間はアンバー、メーターは青→シアン→オレンジの配色です。

- **表示管の窓:** 状態（WAITING / LOADING / PLAYING / STOPPED / END / エラー）、経過時間（大きい数字）、曲の長さ、音源（SCC / PSG）、ループの有無、曲名（1 行。28 文字を超えると 2 秒止まってから右から左へ流れます）、ゲーム名（曲名の下の行）。.scm は曲名 48 文字・ゲーム名 32 文字まで入る SCM2 形式です（旧形式の SCM1 も読めます）
- **レベルメーター:** SCC 5ch と PSG 3ch の音量レジスタの値をもとにしたバー（緑→黄→赤）。発音の瞬間に少し跳ね上がり、ピークを 40 フレーム保持します。本物の周波数分析ではありません。
- **ランプ:** PLAY（演奏中）、LOAD（読み込み中）、DISK（AIRDECK.REQ を確認中）
- **パネル:** カートの種類とスロット
- **曲の長さ:** PC 側で変換するときに、.scm のヘッダー（+12）に書き込みます。以前の .scm では `--:--` と表示されます。
- **メモリ配置:** A000h〜BFFFh に画面とファイル処理、C000h〜 に割り込み演奏などの常駐部を置きます。そのため AUTOEXEC.BAS は `CLEAR 200,&HA000` を使います（`setup` で書き込まれます）。
- 拡張スロットに挿したカートには対応していません（割り込みの中で拡張スロットを切り替えられないため）。

`tests\preview\` には小さな Z80 エミュレータが入っています。プレイヤーの画面処理を PC 上で動かして PNG に描き出せるほか、演奏処理の結果を変換ツールの結果と比べられます（実機用のフォントの代わりに Windows のフォントを使います）。カートの RAM のバンク切り替えと BDOS のファイル読み込みも真似ているので、AIRDECK.REQ を受け取ってから 64KB を超える曲を読み足しながら最後まで演奏する流れも検証できます（わざと壊れたデータを混ぜて、2 回読みの照合も確認します）。

### 仕組みと制限

- **変換:** VGM の SCC と PSG への書き込みを PC 側で 1/60 秒単位にまとめ、変化した分だけを残します（`.scm` 形式、仕様は `src/airdeck.asm` の先頭）。ループ位置では全レジスタを書き直すので、2 周目以降も音色が崩れません。
- **容量:** 曲はサウンドカートの RAM（64KB）に読み込みます。そのため SCC 単体のゲームカートでは動きません。
- **64KB を超える曲（読み足し方式）:** カートの RAM をリングバッファにして、16KB たまったら演奏を始め、使い終わった分に 512 バイトずつ続きを読み足します（1 秒に 1 回程度）。最後まで読んだらループ位置から読み直して後ろに続けます。読み込みのたびにファイルを開き直し、同じ場所を 2 回読んで一致を確かめます（5 回続けて失敗したら停止）。状態表示は `PLAYING (STREAM)` になります。変換後のサイズの上限は 1MB です。
- **SCC+ の曲:** SCC 互換モードで鳴らすので、ch4 と ch5 は同じ波形になります。
- **FM 音源 (MSX-MUSIC / YM2413):** VGM の YM2413 の書き込みも変換します（.scm のオペコード A0h-DFh）。キーオフ→キーオンの鳴らし直しが消えないよう、FM の書き込みはフレーム内の順番を保ちます。MSX 側は起動時に内蔵 MSX-MUSIC（4018h の "APRLOPLL"）か FM-PAC（401Ch の "PAC2OPLL"、7FF6h の bit0 で I/O を有効化）を探し、見つかるとパネルに `FM` と表示します。メーターは曲の音源に合わせて並びが変わります（SCC: S1-S5 PA-PC / FM: F1-F9 / SCC+FM: S1-S5 F1-F4）。
- **PSG:** R#7 の I/O ビットは MSX 用に固定します（ジョイスティックポートを守るため）。
- **送信の順序:** 前の曲が 64KB 超（MSX が読み足し再生中かもしれない）なら、まず停止を依頼して 3.5 秒待ちます。次に古い曲ファイルを消し、新しい曲を書き、最後に `AIRDECK.REQ` を書き換えます。MSX のディスク読み込みと PC からの大きな書き込みが重なると、ESERAMair の Pico が止まることがあったためです（その場合は MSX の電源を入れ直します。MSX のリセットでは Pico は再起動しません）。曲はチェックサムで確認し、転送途中のものを読んだときは次の確認時に読み直します。
- **演奏のタイミング:** 拡張されていない基本スロットにカートを挿した場合は、VSYNC 割り込み (H.TIMI) で 1/60 秒ごとに演奏します（起動時に `Mode: interrupt` と表示）。割り込みの中で PPI (A8h) を使ってページ 1/2 を一時的にカートへ切り替え、書き込んだらすぐ元に戻します。これで AIRDECK.REQ を読んでいる間も音が止まりません。拡張スロットの場合は従来どおりメインループで演奏し（`Mode: main loop`）、2 秒ごとに一瞬もたつきます。
- 公式ドキュメントには「MSX がアクセス中に PC から操作しないほうが無難」とあります。MSX 側は 2 秒ごとに小さなファイルを読むだけですが、タイミングが重なる可能性はゼロではありません。
- ESERAMair 公式の制約: 2.4GHz の WiFi のみ。同時に 1 リクエストしか受け付けません。
- 50Hz 機では 6/5 倍遅く再生されます（変換は 60Hz 前提）。

### テスト

```powershell
.\tests\test-converter.ps1
```

```powershell
.\tests\test-rest.ps1
```

- `test-converter.ps1`: 変換結果を MSX 側と同じ手順で解釈し、元の VGM とフレームごとのレジスタ状態が一致するかを比べます（ループ 2 周目まで）。
- `test-rest.ps1`: ESERAMair を模したローカルサーバーを相手に、play / stop / setup の送受信を確認します。
- `test-app.ps1`: AirDeck.exe の中の通信処理と曲の読み込みを、同じ模擬サーバーで確認します。

- `src/scc.asm` … SCC 検出・制御ライブラリ（アプリ本体から `include` して使う）
- `src/scctest.asm` … 検出結果を表示してテスト曲を 3ch で演奏するサンプル
- `disk/AUTOEXEC.BAS` … ディスクを入れて起動すると自動実行されるローダー
- `tools/make-dsk.ps1` … 720KB MSX ディスクイメージ作成
- `build.ps1` … ビルド（`build/SCCTEST.BIN` と `build/scctest.dsk` ができる）

## ビルド

```powershell
.\build.ps1
```

アセンブラは `tools/sjasmplus/`（sjasmplus 1.24.1）を使います。

## 実機での動かし方

1. MSX2 + ディスクドライブ。サウンドカートリッジはどのスロットに挿してもよい（拡張スロットも可）。
2. ディスクの用意（どれか）
   - Gotek / HxC などに `build/scctest.dsk` を入れる
   - PC で 720KB(2DD) にフォーマットしたフロッピーに `disk/AUTOEXEC.BAS` と `build/SCCTEST.BIN` をコピー
3. ディスクを入れて電源 ON → 自動で検出・演奏。何かキーを押すと BASIC に戻る。

BASIC から手動で起動する場合: `CLEAR 200,&HC000:BLOAD"SCCTEST.BIN",R`

## 2 つのカートリッジの違いと、両対応の考え方

どちらも中身は同じ **SCC-I (052539, いわゆる SCC+)** + **SRAM 64KB** です。違いは RAM が載っている位置だけです。

| カートリッジ | 音源 | RAM の位置（8KB ブロック番号） |
|---|---|---|
| スナッチャー | SCC-I | 0〜7 |
| SDスナッチャー | SCC-I | 8〜15 |

（ゲーム同士で付属カートを流用できないのはこのため）

このライブラリは:

- **音源は SCC 互換モードで使う** … SCC-I でも、通常の SCC 搭載ゲームカートでも同じレジスタ（9800h〜）なので、1 つのコードで全部鳴る。
- **RAM は位置を自動判定** … `scc_type` の `SCCT_RAMLO`（スナッチャー型）/`SCCT_RAMHI`（SDスナッチャー型）を見て、使うブロック番号に 0 か 8 を足せばよい。

## 検出の手順（`scc_detect`）

全スロット（拡張スロット含む）について:

1. 9000h=00h で SCC を隠した状態で 9800h が書ける → 普通の RAM。書いた番地を戻して対象外。
2. 9000h=3Fh で 9800h が書ける → SCC あり。
3. モードレジスタ BFFEh=20h（SCC+ モード）、B000h=80h で B800h が書ける → SCC-I。
4. SCC-I なら、BFFEh=01h（バンク0を RAM 書き込み可）にしてブロック 0 とブロック 8 に書けるかを調べる。

いま使っている RAM のスロット（ページ 2/3）は調べません。サウンドカートは通常の SCC カートより優先されます。

## アプリを作るときの約束

- **コード・変数・スタックはページ 3（C000h〜）に置く。** SCC のレジスタはページ 2 にあるので、鳴らしている間はページ 2 がカートリッジに切り替わり、BASIC の RAM（とスタック）が見えなくなります。サンプルでは自前のスタックを持っています。
- 使い方: `scc_detect` → `scc_select`（ページ 2 をカートに切替）→ `SCC_FREQ` / `SCC_VOL` / `SCC_ENABLE` / `scc_set_wave` で直接操作 → 終了時に `scc_release`。
- 周期 = 3579545 / (32 × 周波数) − 1（12bit）。ch4 と ch5 は互換モードでは波形を共有します。
- 割り込み（H.TIMI など）から鳴らす場合も、フックのハンドラはページ 3 に置いてください。

## 確認状況

- アセンブル、BLOAD ヘッダ、ディスクイメージの FAT とディレクトリ構造までは確認済み。
- プレイヤー: VGM 変換の検証テストと、模擬サーバー相手の REST テストは通過。
- 実機確認 (2026-11-28): Sony HB-F1XV (MSX2+)、スロット1 に ESERAMair、スロット2 にスナッチャー付属カートの構成で、検出とテスト曲の再生を確認。
- 実機の SCC-I は電源投入直後、変形レジスタの値によって波形レジスタに書き込めないことがあった。そのため検出前と消音時に、変形レジスタ (98C0h/98E0h, SCC+ は B8C0h) を 0 にしている。
- 実機確認 (2026-11-28): AirDeck.exe の連続再生で、実際の VGM（SCC+PSG）を多数続けて再生できた。割り込み方式にしてから、2 秒ごとのもたつきは無くなった。
- 実機確認 (2026-11-28): SDスナッチャー付属カートでも検出・再生できた。黒いコンポ風の画面、曲名の横スクロール、64KB を超える曲（約 16 分、460KB）の読み足し再生とループを確認。
- 実機確認 (2026-11-28): 読み足し再生中の曲から別の曲（長い曲同士を含む）へ切り替えても、ESERAMair が止まらないことを確認（停止してから送る・空き容量を確かめてから書く方式）。MSX の起動時に前回の曲が勝手に流れないことも確認。
- 実機確認 (2026-11-28): HB-F1XV の内蔵 MSX-MUSIC を検出し（パネルに `FM` 表示）、FM 音源の VGM（FM+PSG）を再生できた。メーターも F1-F9 の並びで動作。
- 拡張スロットに挿したカートには非対応（割り込みの中で拡張スロットを切り替えられないため）。
- ディスクエラーを「無視」で返すエラー処理（DISKVE）は、Nextor の BASIC 環境での挙動を未確認。
- 実機・エミュレータでの動作は未確認。openMSX で試す場合は MSX2 の本体 ROM（Disk BASIC 入り）が必要で、拡張に `scc+`（128KB 版）を指定するか、ROM タイプ `Snatcher` / `SDSnatcher` を使います。

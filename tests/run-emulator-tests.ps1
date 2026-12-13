# MSX 側プレイヤー (AIRDECK.BIN) を PC 上の Z80 エミュレータで検証する
#  - 画面のプレビュー (build\preview-*.png)
#  - 演奏処理: テスト曲 (SCC+FM+PSG) を 2000 フレーム、変換ツールの結果と照合
#  - 読み足し方式とカートなしのメモリマッパー演奏: -BigScm に 64KB を超える .scm (なければ FM・PSG のテスト曲を作る) を渡すと、最後まで演奏してループに入るまで照合
#    (例: .\airdeck.ps1 convert 長い曲.vgz -Out big.scm で作る)
#  - 起動時に前回の依頼を実行しないこと
param([string]$BigScm)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root
New-Item -ItemType Directory -Force build | Out-Null

& .\tools\sjasmplus\sjasmplus.exe --nologo --msg=war --lst=build/airdeck.lst --sym=build/airdeck.sym src/airdeck.asm
if ($LASTEXITCODE -ne 0) { throw 'assemble failed' }
& (Join-Path $PSScriptRoot 'make-test-vgm.ps1') -Out (Join-Path $root 'build\test.vgm') | Out-Null
& .\airdeck.ps1 convert build\test.vgm -Out build\test.scm | Out-Null

$csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
& $csc /nologo /codepage:65001 /optimize+ /nowarn:675 /out:build\Preview.exe /r:System.Drawing.dll `
    tests\preview\Z80.cs tests\preview\Preview.cs tools\SccConvert.cs
if ($LASTEXITCODE -ne 0) { throw 'Preview.exe build failed' }

$a = @('build\AIRDECK.BIN', 'build\airdeck.sym', 'build', 'build\test.scm')
# 64KB を超える曲: 指定がなければ FM・PSG の長いテスト曲を作る (読み足し方式と、カートなしのメモリマッパー演奏で使う)
if (-not $BigScm) {
    & (Join-Path $PSScriptRoot 'make-big-fm-vgm.ps1') -Out (Join-Path $root 'build\big-fm.vgm') | Out-Null
    & .\airdeck.ps1 convert build\big-fm.vgm -Out build\big-fm.scm | Out-Null
    $BigScm = 'build\big-fm.scm'
}
$a += (Resolve-Path $BigScm).Path
& .\build\Preview.exe @a
if ($LASTEXITCODE -ne 0) { Write-Host 'emulator tests FAILED' -ForegroundColor Red; exit 1 }
Write-Host 'emulator tests passed (画面: build\preview-*.png)' -ForegroundColor Green

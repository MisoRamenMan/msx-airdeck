# テスト用の長い VGM (FM 3ch + PSG 2ch、ループあり、変換後 64KB 超え) を作る
#  SCC カートが無いときのメモリマッパー演奏の読み足し方式を試すため (run-emulator-tests.ps1 が使う)
param([string]$Out = (Join-Path $PSScriptRoot 'big-fm.vgm'))
$ErrorActionPreference = 'Stop'

$ms = New-Object IO.MemoryStream
$w = New-Object IO.BinaryWriter $ms
$w.Write([byte[]](New-Object byte[] 0x100))      # ヘッダは後で埋める

function PSG([int]$r, [int]$d) { $w.Write([byte]0xA0); $w.Write([byte]$r); $w.Write([byte]$d) }
function FM([int]$r, [int]$d) { $w.Write([byte]0x51); $w.Write([byte]$r); $w.Write([byte]$d) }

PSG 7 0x3C
$frames = 7200
$loopFrame = 600
$loopPos = 0
for ($f = 0; $f -lt $frames; $f++) {
    if ($f -eq $loopFrame) { $loopPos = $ms.Position }
    $a = ($f * 7) % 251
    $b = ($f * 13) % 241
    PSG 0 $a; PSG 1 ($f % 4); PSG 2 $b; PSG 8 ($f % 16); PSG 9 (15 - ($f % 16))
    FM 0x10 $a; FM 0x30 (($f % 16) * 16 + ($f % 16)); FM 0x20 (0x10 + ($f % 2) * 0x05)
    FM 0x11 $b; FM 0x31 (0x40 + ($f % 16)); FM 0x21 (0x14 + ((($f -shr 1) % 2) * 0x01))
    FM 0x12 (($f * 3) % 256); FM 0x22 (0x10 * (($f -shr 2) % 2))
    $w.Write([byte]0x62)
}
$w.Write([byte]0x66)

$gd3Start = $ms.Position
$strs = 'Big FM Test', '', 'MSX AirDeck Test', '', '', '', '', '', '', '', ''
$body = New-Object IO.MemoryStream
foreach ($s in $strs) { $bb = [Text.Encoding]::Unicode.GetBytes($s + [char]0); $body.Write($bb, 0, $bb.Length) }
$w.Write([Text.Encoding]::ASCII.GetBytes('Gd3 ')); $w.Write([uint32]0x100); $w.Write([uint32]$body.Length); $w.Write($body.ToArray())

$w.Flush()
$bytes = $ms.ToArray()
function Put32([int]$o, [long]$v) { for ($i = 0; $i -lt 4; $i++) { $script:bytes[$o + $i] = [byte](($v -shr (8 * $i)) -band 0xFF) } }
[Array]::Copy([Text.Encoding]::ASCII.GetBytes('Vgm '), 0, $bytes, 0, 4)
Put32 0x04 ($bytes.Length - 4)
Put32 0x08 0x161
Put32 0x10 3579545
Put32 0x14 ($gd3Start - 0x14)
Put32 0x18 ($frames * 735)
Put32 0x1C ($loopPos - 0x1C)
Put32 0x20 (($frames - $loopFrame) * 735)
Put32 0x34 (0x100 - 0x34)
Put32 0x74 1789773
[IO.File]::WriteAllBytes($Out, $bytes)
Write-Host "created $Out ($($bytes.Length) bytes)"

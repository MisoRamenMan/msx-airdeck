# テスト用の VGM (SCC 3ch + PSG 1ch, ループあり) を作る
param([string]$Out = (Join-Path $PSScriptRoot 'test.vgm'))
$ErrorActionPreference = 'Stop'

$ms = New-Object IO.MemoryStream
$w = New-Object IO.BinaryWriter $ms
$w.Write([byte[]](New-Object byte[] 0x100))      # ヘッダは後で埋める

function D2([int]$pp, [int]$aa, [int]$dd) { $w.Write([byte]0xD2); $w.Write([byte]$pp); $w.Write([byte]$aa); $w.Write([byte]($dd -band 0xFF)) }
function PSG([int]$r, [int]$d) { $w.Write([byte]0xA0); $w.Write([byte]$r); $w.Write([byte]$d) }
function FM([int]$r, [int]$d) { $w.Write([byte]0x51); $w.Write([byte]$r); $w.Write([byte]$d) }
function WaitFrames([int]$n) { for ($i = 0; $i -lt $n; $i++) { $w.Write([byte]0x62) } }

# 波形
for ($i = 0; $i -lt 32; $i++) { D2 0 $i ($(if ($i -lt 16) { 80 } else { -80 })) }
for ($i = 0; $i -lt 32; $i++) { D2 0 (32 + $i) ([int](100 * [math]::Sin(2 * [math]::PI * $i / 32))) }
for ($i = 0; $i -lt 32; $i++) { D2 0 (64 + $i) (-96 + 6 * $i) }
D2 3 0 0x07
PSG 7 0x3E      # ch A トーン ON (I/O ビットはわざと 0 にしておく -> 変換で直るはず)

$notes = 0x1AB, 0x17C, 0x152, 0x13F, 0x11C, 0x0FD, 0x0E1, 0x0D5
$loopPos = 0
for ($n = 0; $n -lt 16; $n++) {
    if ($n -eq 4) { $loopPos = $ms.Position }
    $p = $notes[$n % 8]
    D2 1 0 ($p -band 0xFF); D2 1 1 ($p -shr 8)
    D2 1 2 (($p * 2) -band 0xFF); D2 1 3 (($p * 2) -shr 8)
    D2 2 0 15; D2 2 1 12; D2 2 2 10
    PSG 0 ($p -band 0xFF); PSG 1 ($p -shr 8); PSG 8 12
    if ($n % 4 -eq 0) { PSG 13 9 }   # 同じ値でも毎回書く (エンベロープ再始動)
    # FM ch1: 楽器 3・音量、F-Number、キーオフ -> キーオン (同じフレーム内で鳴らし直し)
    FM 0x30 0x32; FM 0x10 (0xAB + $n); FM 0x20 0x00; FM 0x20 0x15
    FM 0x31 (0x50 + ($n % 8)); FM 0x11 0x81; FM 0x21 (0x13 + (($n % 2) * 0x10))
    WaitFrames 3
    D2 2 0 11                          # 同じフレーム内で 2 回書く -> 最後の値だけ残るはず
    D2 2 0 9
    WaitFrames 9
    D2 2 1 12                          # 同じ値の書き直し -> 省略されるはず
    WaitFrames 40                      # 長い待ち (E0-FD の範囲を超える)
}
$w.Write([byte]0x66)
$dataEnd = $ms.Position

# GD3
$gd3Start = $ms.Position
$strs = 'Test Track', '', 'MSX AirDeck Test', '', '', '', '', '', '', '', ''
$body = New-Object IO.MemoryStream
foreach ($s in $strs) { $b = [Text.Encoding]::Unicode.GetBytes($s + [char]0); $body.Write($b, 0, $b.Length) }
$w.Write([Text.Encoding]::ASCII.GetBytes('Gd3 ')); $w.Write([uint32]0x100); $w.Write([uint32]$body.Length); $w.Write($body.ToArray())

$total = 16 * (3 + 9 + 40) * 735
$loopSamples = 12 * (3 + 9 + 40) * 735
$w.Flush()
$bytes = $ms.ToArray()
function Put32([int]$o, [long]$v) { for ($i = 0; $i -lt 4; $i++) { $script:bytes[$o + $i] = [byte](($v -shr (8 * $i)) -band 0xFF) } }
[Array]::Copy([Text.Encoding]::ASCII.GetBytes('Vgm '), 0, $bytes, 0, 4)
Put32 0x04 ($bytes.Length - 4)
Put32 0x08 0x161
Put32 0x10 3579545
Put32 0x14 ($gd3Start - 0x14)
Put32 0x18 $total
Put32 0x1C ($loopPos - 0x1C)
Put32 0x20 $loopSamples
Put32 0x34 (0x100 - 0x34)
Put32 0x74 1789773
Put32 0x9C 1789773
[IO.File]::WriteAllBytes($Out, $bytes)
Write-Host "created $Out ($($bytes.Length) bytes)"

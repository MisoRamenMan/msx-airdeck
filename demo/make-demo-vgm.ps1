# オリジナルのデモ曲 "Neon Corridor" を VGM (SCC + PSG, MSX 用) で生成する
#  SCC ch1 リード / ch2 対旋律 / ch3 アルペジオ / ch4 ベース / ch5 ベースのオクターブ上
#  PSG A キック / B スネア / C ハイハット
#  2 小節のイントロ + 16 小節 (A 8 + B 8) をループ
param([string]$Out = (Join-Path $PSScriptRoot 'neon-corridor.vgm'))
$ErrorActionPreference = 'Stop'

$StepFrames = 7                 # 16 分音符 = 7 フレーム (約 128 BPM)
$SamplesPerFrame = 735          # 44100 / 60

# ---------------------------------------------------------------- 音名
$pcTable = @{ C = 0; D = 2; E = 4; F = 5; G = 7; A = 9; B = 11 }
function Get-Midi([string]$n) {
    if ($n -notmatch '^([A-G])(#|b)?(\d)$') { throw "bad note $n" }
    $m = $pcTable[$Matches[1]] + 12 * ([int]$Matches[3] + 1)
    if ($Matches[2] -eq '#') { $m++ } elseif ($Matches[2] -eq 'b') { $m-- }
    $m
}
function Get-Freq([int]$m) { 440.0 * [math]::Pow(2, ($m - 69) / 12.0) }
function Get-SccPeriod([int]$m) { [int][math]::Round(3579545 / (32 * (Get-Freq $m)) - 1) }

# "E5 4 A5 4 - 2" 形式 (音名 長さ[16分]) -> イベント列
function Add-Phrase($list, [int]$startStep, [string]$text) {
    $t = $text.Trim() -split '\s+'
    $s = $startStep
    for ($i = 0; $i -lt $t.Count; $i += 2) {
        $len = [int]$t[$i + 1]
        if ($t[$i] -ne '-') { $list.Add([pscustomobject]@{ Start = $s; Len = $len; Midi = (Get-Midi $t[$i]) }) }
        $s += $len
    }
    $s
}

# ---------------------------------------------------------------- 曲データ
$chordDef = @{
    Am = @(9, 3, 7); F = @(5, 4, 7); G = @(7, 4, 7); Em = @(4, 3, 7)
    E = @(4, 4, 7); Dm = @(2, 3, 7); C = @(0, 4, 7)
}
$introChords = 'Am', 'Am'
$aChords = 'Am', 'F', 'G', 'Em', 'Am', 'F', 'G', 'E'
$bChords = 'F', 'G', 'Em', 'Am', 'Dm', 'G', 'C', 'E'
$chords = @($introChords + $aChords + $bChords)
$introBars = $introChords.Count
$bars = $chords.Count

$leadA = @'
E5 4 A5 4 C6 2 B5 2 A5 4
C6 6 A5 2 F5 4 A5 4
B5 4 D6 4 G5 4 B5 2 D6 2
E6 8 D6 4 B5 4
A5 2 B5 2 C6 4 E6 4 D6 2 C6 2
D6 4 C6 2 A5 2 F5 8
G5 2 A5 2 B5 4 D6 4 B5 4
G#5 8 B5 4 E6 4
'@
$leadB = @'
A5 4 C6 4 F6 6 E6 2
D6 4 B5 4 G5 4 D6 4
E6 6 D6 2 B5 4 G5 4
A5 12 - 4
F5 2 A5 2 D6 4 F6 4 E6 2 D6 2
D6 4 B5 4 G5 2 A5 2 B5 4
C6 4 E6 4 G6 4 E6 4
E6 4 D6 2 C6 2 B5 4 G#5 4
'@
$padA = 'C5 8 E5 8 A4 8 C5 8 B4 8 D5 8 G4 8 B4 8 C5 8 E5 8 A4 8 F4 8 D5 8 B4 8 B4 8 G#4 8'
$padB = 'C5 8 A4 8 B4 8 D5 8 B4 8 G4 8 C5 8 E5 8 A4 8 F4 8 B4 8 D5 8 E5 8 G5 8 G#4 8 B4 8'

$lead = New-Object System.Collections.Generic.List[object]
$pad = New-Object System.Collections.Generic.List[object]
$arp = New-Object System.Collections.Generic.List[object]
$bass = New-Object System.Collections.Generic.List[object]
$s = $introBars * 16
$s = Add-Phrase $lead $s $leadA
$null = Add-Phrase $lead $s $leadB
$s = $introBars * 16
$s = Add-Phrase $pad $s $padA
$null = Add-Phrase $pad $s $padB

$bassPattern = 0, 0, 12, 0, 0, 12, 7, 12           # 8 分音符
$arpPattern = 0, 1, 2, 3, 2, 1, 0, 1, 2, 3, 2, 1, 0, 1, 2, 3   # 和音の構成音インデックス
for ($b = 0; $b -lt $bars; $b++) {
    $c = $chordDef[$chords[$b]]
    $rootBass = 36 + $c[0]; if ($c[0] -lt 4) { $rootBass += 12 }   # E2..D#3 の範囲
    for ($k = 0; $k -lt 8; $k++) {
        $bass.Add([pscustomobject]@{ Start = $b * 16 + $k * 2; Len = 2; Midi = $rootBass + $bassPattern[$k] })
    }
    if ($b -ge 1) {
        $rootArp = 60 + $c[0]
        $tones = $rootArp, ($rootArp + $c[1]), ($rootArp + $c[2]), ($rootArp + 12)
        for ($k = 0; $k -lt 16; $k++) {
            $arp.Add([pscustomobject]@{ Start = $b * 16 + $k; Len = 1; Midi = $tones[$arpPattern[$k]] })
        }
    }
}

# ドラム (ステップ -> 種類)
$kick = @{}; $snare = @{}; $hat = @{}
for ($b = 0; $b -lt $bars; $b++) {
    $o = $b * 16
    foreach ($k in 0, 8) { $kick[$o + $k] = $true }
    if ($b % 2 -eq 1) { $kick[$o + 10] = $true }
    if ($b -ge 1) { foreach ($k in 4, 12) { $snare[$o + $k] = $true } }
    if ($b % 8 -eq 7) { foreach ($k in 13, 14, 15) { $snare[$o + $k] = $true } }   # フィル
    for ($k = 0; $k -lt 16; $k += 2) { if (-not $snare[$o + $k]) { $hat[$o + $k] = $true } }
}

# ---------------------------------------------------------------- 波形
function Normalize([double[]]$w) {
    $max = ($w | ForEach-Object { [math]::Abs($_) } | Measure-Object -Maximum).Maximum
    [int[]]($w | ForEach-Object { [int][math]::Round($_ / $max * 110) })
}
$waves = @()
$w = New-Object double[] 32; for ($i = 0; $i -lt 32; $i++) { $w[$i] = if ($i -lt 11) { 1.0 } else { -0.6 } }
$sm = New-Object double[] 32; for ($i = 0; $i -lt 32; $i++) { $sm[$i] = ($w[($i + 31) % 32] + 2 * $w[$i] + $w[($i + 1) % 32]) / 4 }
$waves += , (Normalize $sm)                                                      # ch1: なめらかなパルス
$w = New-Object double[] 32; for ($i = 0; $i -lt 32; $i++) { $x = 2 * [math]::PI * $i / 32; $w[$i] = [math]::Sin($x) + 0.45 * [math]::Sin(2 * $x) + 0.2 * [math]::Sin(3 * $x) }
$waves += , (Normalize $w)                                                       # ch2: やわらかい鋸歯
$w = New-Object double[] 32; for ($i = 0; $i -lt 32; $i++) { $x = 2 * [math]::PI * $i / 32; $w[$i] = [math]::Sin($x) + 0.5 * [math]::Sin(2 * $x) + 0.35 * [math]::Sin(4 * $x) }
$waves += , (Normalize $w)                                                       # ch3: オルガン
$w = New-Object double[] 32; for ($i = 0; $i -lt 32; $i++) { $tri = if ($i -lt 16) { -1 + $i / 8.0 } else { 3 - $i / 8.0 }; $sq = if ($i -lt 16) { 1 } else { -1 }; $w[$i] = 0.7 * $tri + 0.3 * $sq }
$waves += , (Normalize $w)                                                       # ch4/5: ベース

# ---------------------------------------------------------------- 各フレームのレジスタ状態
# ステップ -> 鳴っているイベント の表を先に作る
function New-StepMap($list, [int]$steps) {
    $map = New-Object object[] $steps
    foreach ($e in $list) { for ($k = $e.Start; $k -lt $e.Start + $e.Len -and $k -lt $steps; $k++) { $map[$k] = $e } }
    , $map
}
$totalSteps = $bars * 16
$mapLead = New-StepMap $lead $totalSteps
$mapPad = New-StepMap $pad $totalSteps
$mapArp = New-StepMap $arp $totalSteps
$mapBass = New-StepMap $bass $totalSteps
function Last-Hit($table, [int]$step) {
    for ($k = $step; $k -ge [math]::Max(0, $step - 3); $k--) { if ($table[$k]) { return $k } }
    -1
}

$totalFrames = $bars * 16 * $StepFrames
$introFrames = $introBars * 16 * $StepFrames

$ms = New-Object IO.MemoryStream
$bw = New-Object IO.BinaryWriter $ms
$bw.Write([byte[]](New-Object byte[] 0x100))
$sccState = @{}; $psgState = @{}
function Scc([int]$pp, [int]$aa, [int]$dd) {
    $key = "$pp/$aa"
    if ($sccState[$key] -eq $dd) { return }
    $sccState[$key] = $dd
    $bw.Write([byte]0xD2); $bw.Write([byte]$pp); $bw.Write([byte]$aa); $bw.Write([byte]($dd -band 0xFF))
}
function Psg([int]$r, [int]$d) {
    if ($psgState[$r] -eq $d) { return }
    $psgState[$r] = $d
    $bw.Write([byte]0xA0); $bw.Write([byte]$r); $bw.Write([byte]$d)
}

for ($c = 0; $c -lt 4; $c++) { for ($i = 0; $i -lt 32; $i++) { Scc 0 ($c * 32 + $i) $waves[$c][$i] } }
Scc 3 0 0x1F
$loopPos = 0

for ($f = 0; $f -lt $totalFrames; $f++) {
    if ($f -eq $introFrames) { $loopPos = $ms.Position }
    $step = [math]::Floor($f / $StepFrames)

    # --- SCC: 各チャンネルの (イベント, 音量関数, ビブラート)
    $chs = @(
        @{ Map = $mapLead; Ch = 0 }, @{ Map = $mapPad; Ch = 1 }, @{ Map = $mapArp; Ch = 2 },
        @{ Map = $mapBass; Ch = 3 }, @{ Map = $mapBass; Ch = 4 }
    )
    foreach ($x in $chs) {
        $e = $x.Map[$step]
        $vol = 0; $period = -1
        if ($e) {
            $age = $f - $e.Start * $StepFrames
            $nf = $e.Len * $StepFrames
            $midi = $e.Midi
            switch ($x.Ch) {
                0 {
                    $vol = if ($age -lt 2) { 13 } else { [math]::Max(10, 13 - [math]::Floor(($age - 2) / 6)) }
                    if ($age -ge $nf - 1 -and $e.Len -gt 1) { $vol -= 3 }
                }
                1 { $vol = [math]::Min(9, 5 + [math]::Floor($age / 3)); if ($age -ge $nf - 1) { $vol = 6 } }
                2 { $vol = [math]::Max(6, 11 - [math]::Floor($age / 2)) }
                3 { $vol = [math]::Max(9, 13 - [math]::Floor($age / 3)) }
                4 { $vol = [math]::Max(4, 8 - [math]::Floor($age / 3)); $midi += 12 }
            }
            $period = Get-SccPeriod $midi
            if ($x.Ch -eq 0 -and $age -ge 14) {
                $depth = [math]::Max(1, [math]::Round($period * 0.006))
                $period += [int][math]::Round($depth * [math]::Sin(2 * [math]::PI * [math]::Floor($age / 2) / 6))
            }
        }
        if ($period -ge 0) { Scc 1 ($x.Ch * 2) ($period -band 0xFF); Scc 1 ($x.Ch * 2 + 1) ($period -shr 8) }
        Scc 2 $x.Ch $vol
    }

    # --- PSG ドラム
    $mix = 0xBF
    $volA = 0; $volB = 0; $volC = 0; $noise = -1
    $k = Last-Hit $kick $step
    if ($k -ge 0) {
        $age = $f - $k * $StepFrames
        if ($age -lt 8) {
            $p = [math]::Min(0xFFF, 0x200 + $age * 0xC0)
            Psg 0 ($p -band 0xFF); Psg 1 ($p -shr 8)
            $volA = [math]::Max(0, 15 - $age * 2); $mix = $mix -band (-bnot 0x01)
        }
    }
    $k = Last-Hit $snare $step
    if ($k -ge 0) {
        $age = $f - $k * $StepFrames
        if ($age -lt 10) {
            Psg 2 0x00; Psg 3 0x02
            $volB = [math]::Max(0, 13 - [math]::Floor($age * 1.5)); $mix = $mix -band (-bnot 0x12); $noise = 7
        }
    }
    $k = Last-Hit $hat $step
    if ($k -ge 0) {
        $age = $f - $k * $StepFrames
        if ($age -lt 4) {
            $volC = (10, 7, 4, 0)[$age]; $mix = $mix -band (-bnot 0x20)
            if ($noise -lt 0) { $noise = 1 }
        }
    }
    if ($noise -ge 0) { Psg 6 $noise }
    Psg 7 $mix; Psg 8 $volA; Psg 9 $volB; Psg 10 $volC

    $bw.Write([byte]0x62)
}
$bw.Write([byte]0x66)

# ---------------------------------------------------------------- GD3 / ヘッダ
$gd3Start = $ms.Position
$strs = 'Neon Corridor', '', 'MSX AirDeck Demo', '', 'MSX', '', 'msx-scc', '', '2026', 'make-demo-vgm.ps1', ''
$body = New-Object IO.MemoryStream
foreach ($t in $strs) { $b = [Text.Encoding]::Unicode.GetBytes($t + [char]0); $body.Write($b, 0, $b.Length) }
$bw.Write([Text.Encoding]::ASCII.GetBytes('Gd3 ')); $bw.Write([uint32]0x100); $bw.Write([uint32]$body.Length); $bw.Write($body.ToArray())
$bw.Flush()
$bytes = $ms.ToArray()
function Put32([int]$o, [long]$v) { for ($i = 0; $i -lt 4; $i++) { $script:bytes[$o + $i] = [byte](($v -shr (8 * $i)) -band 0xFF) } }
[Array]::Copy([Text.Encoding]::ASCII.GetBytes('Vgm '), 0, $bytes, 0, 4)
Put32 0x04 ($bytes.Length - 4)
Put32 0x08 0x161
Put32 0x14 ($gd3Start - 0x14)
Put32 0x18 ($totalFrames * $SamplesPerFrame)
Put32 0x1C ($loopPos - 0x1C)
Put32 0x20 (($totalFrames - $introFrames) * $SamplesPerFrame)
Put32 0x34 (0x100 - 0x34)
Put32 0x74 1789773
Put32 0x9C 1789773
[IO.File]::WriteAllBytes($Out, $bytes)
Write-Host ("created {0} ({1} bytes, {2:N1} sec, loop from {3:N1} sec)" -f $Out, $bytes.Length, ($totalFrames / 60), ($introFrames / 60))

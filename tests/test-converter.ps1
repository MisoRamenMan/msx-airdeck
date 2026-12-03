# VGM -> SCM 変換の検証
#  元の VGM を素直に解釈したフレームごとのレジスタ状態と、
#  SCM を MSX 側と同じ手順で解釈した状態が一致するかを比べる (ループ 2 周目まで)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
if (-not ('SccConvert' -as [type])) { Add-Type -Path (Join-Path $root 'tools\SccConvert.cs') }

$vgmPath = Join-Path $PSScriptRoot 'test.vgm'
& (Join-Path $PSScriptRoot 'make-test-vgm.ps1') -Out $vgmPath | Out-Null
$v = [SccConvert]::LoadVgmFile($vgmPath)
$song = [SccConvert]::FromVgm($v, 'fallback', 60)
$d = $song.Data

$fail = 0
function Check([bool]$cond, [string]$msg) { if ($cond) { Write-Host "  ok   $msg" } else { Write-Host "  FAIL $msg" -ForegroundColor Red; $script:fail++ } }

Write-Host "SCM: $($d.Length) bytes, frames=$($song.Frames), loop=$($song.LoopFrame), title='$($song.Title)'"
Check ([Text.Encoding]::ASCII.GetString($d, 0, 4) -eq 'SCM2') 'magic'
Check (($d[4] + 256 * $d[5]) -eq $d.Length) 'size field'
$sum = 0; for ($i = 96; $i -lt $d.Length; $i++) { $sum = ($sum + $d[$i]) -band 0xFF }
Check ($sum -eq $d[10]) 'checksum'
Check ($song.Title -eq 'Test Track' -and $song.Game -eq 'MSX AirDeck Test') 'GD3 title / game'
Check ([SccConvert]::ScmTitle($d) -eq 'MSX AirDeck Test - Test Track') 'title stored in header'
Check ($song.LoopFrame -eq 4 * 52) 'loop frame'
Check ($d[$d.Length - 1] -eq 0xFF) 'end marker'

# --- 期待値: VGM を直接解釈 ---
$expected = New-Object 'System.Collections.Generic.List[int[]]'
$reg = New-Object int[] 0xE0; for ($i = 0; $i -lt 0xE0; $i++) { $reg[$i] = -1 }
$p = 0x100
while ($v[$p] -ne 0x66) {
    $c = $v[$p]
    if ($c -eq 0x62) { $expected.Add($reg.Clone()); $p++ }
    elseif ($c -eq 0xD2) {
        $pp = $v[$p + 1]; $aa = $v[$p + 2]; $dd = $v[$p + 3]
        switch ($pp) { 0 { $reg[$aa] = $dd } 1 { $reg[0x80 + $aa] = $dd } 2 { $reg[0x8A + $aa] = $dd -band 15 } 3 { $reg[0x8F] = $dd -band 31 } }
        $p += 4
    }
    elseif ($c -eq 0x51) { $reg[0xA0 + $v[$p + 1]] = $v[$p + 2]; $p += 3 }
    elseif ($c -eq 0xA0) {
        $aa = $v[$p + 1]; $dd = $v[$p + 2]; if ($aa -eq 7) { $dd = ($dd -band 0x3F) -bor 0x80 }
        $reg[0x90 + $aa] = $dd; $p += 3
    }
    else { throw "unexpected $c" }
}
$end = $expected.Count
$loop = $song.LoopFrame
$total = $end + ($end - $loop) + 10
$sim = [SccConvert]::Simulate($d, $total)
Check ($sim.Count -eq $total) "simulate length ($($sim.Count))"

$mismatch = 0
for ($f = 0; $f -lt $total; $f++) {
    $ef = if ($f -lt $end) { $f } else { $loop + (($f - $end) % ($end - $loop)) }
    $e = $expected[$ef]; $s = $sim[$f]
    for ($r = 0; $r -lt 0xE0; $r++) {
        if ($e[$r] -ge 0 -and $e[$r] -ne $s[$r]) {
            if ($mismatch -lt 5) { Write-Host ("    frame {0} reg {1:X2}: expected {2} got {3}" -f $f, $r, $e[$r], $s[$r]) }
            $mismatch++
        }
    }
}
Check ($mismatch -eq 0) "register state matches VGM for $total frames (incl. 2nd loop)"

# エンベロープ形状 (R#13) は同じ値でも毎回出力されているか
$count13 = 0; $p = 96
while ($p -lt $d.Length) {
    $c = $d[$p]
    if ($c -lt 0x9E) { if ($c -eq 0x9D) { $count13++ }; $p += 2 }
    elseif ($c -eq 0xFE) { $p += 2 } else { $p++ }
}
Check ($count13 -ge 4) "PSG R13 written every time ($count13)"
Check (($sim[0][0x97]) -eq 0xBE) 'PSG R7 I/O bits forced (0x3E -> 0xBE)'
Check (($d[8] -band 4) -ne 0) 'FM flag in header'

# FM のキーオフ -> キーオン (同じフレーム内の鳴らし直し) が消えずに残っているか
function Count-KeyOn([int[]]$writes) { $n = 0; $prev = @{}; for ($i = 0; $i -lt $writes.Count; $i += 2) { $r = $writes[$i]; $v = $writes[$i + 1]; if ($r -ge 0xC0 -and $r -le 0xC8) { if (($v -band 0x10) -and -not ($prev[$r] -band 0x10)) { $n++ }; $prev[$r] = $v } }; $n }
$vw = New-Object System.Collections.Generic.List[int]; $p = 0x100
while ($v[$p] -ne 0x66) { $c = $v[$p]; if ($c -eq 0x51) { $vw.Add(0xA0 + $v[$p + 1]); $vw.Add($v[$p + 2]); $p += 3 } elseif ($c -eq 0xD2) { $p += 4 } elseif ($c -eq 0xA0) { $p += 3 } else { $p++ } }
$sw = New-Object System.Collections.Generic.List[int]; $p = 96
while ($d[$p] -ne 0xFF) { $c = $d[$p]; if ($c -lt 0x9E -or ($c -ge 0xA0 -and $c -lt 0xE0)) { $sw.Add($c); $sw.Add($d[$p + 1]); $p += 2 } elseif ($c -eq 0xFE) { $p += 2 } else { $p++ } }
$kv = Count-KeyOn $vw.ToArray(); $ks = Count-KeyOn $sw.ToArray()
Check ($kv -gt 0 -and $ks -ge $kv) "FM key-on retriggers kept (VGM $kv, SCM $ks)"

if ($fail) { Write-Host "$fail test(s) failed" -ForegroundColor Red; exit 1 } else { Write-Host 'all passed' -ForegroundColor Green }

# 720KB (2DD) MSX ディスクイメージを作成し、ファイルを書き込む
# usage: make-dsk.ps1 -Out build\scctest.dsk -Files disk\AUTOEXEC.BAS,build\SCCTEST.BIN
param(
    [Parameter(Mandatory)] [string]   $Out,
    [Parameter(Mandatory)] [string[]] $Files
)
$ErrorActionPreference = 'Stop'

$SECT = 512; $TOTAL = 1440; $SPC = 2; $FATSECT = 3; $ROOTENT = 112
$fatStart  = 1
$rootStart = $fatStart + 2 * $FATSECT                 # 7
$dataStart = $rootStart + ($ROOTENT * 32 / $SECT)     # 14
$clusterBytes = $SPC * $SECT
$img = New-Object byte[] ($SECT * $TOTAL)

function Put16([int]$o, [int]$v) { $img[$o] = $v -band 0xFF; $img[$o+1] = ($v -shr 8) -band 0xFF }
function Put32([int]$o, [long]$v) { for ($i=0; $i -lt 4; $i++) { $img[$o+$i] = ($v -shr (8*$i)) -band 0xFF } }

# --- ブートセクタ (起動コードは RET のみ = Disk BASIC へ) ---
$img[0] = 0xEB; $img[1] = 0xFE; $img[2] = 0x90
$oem = [Text.Encoding]::ASCII.GetBytes('SCCTEST ')
[Array]::Copy($oem, 0, $img, 3, 8)
Put16 0x0B $SECT; $img[0x0D] = $SPC; Put16 0x0E 1; $img[0x10] = 2
Put16 0x11 $ROOTENT; Put16 0x13 $TOTAL; $img[0x15] = 0xF9
Put16 0x16 $FATSECT; Put16 0x18 9; Put16 0x1A 2; Put16 0x1C 0
$img[0x1E] = 0xC9
$img[0x1FE] = 0x55; $img[0x1FF] = 0xAA

# --- FAT12 ---
$maxCl = 2 + [int](($TOTAL - $dataStart) / $SPC)
$fat = New-Object int[] $maxCl
$fat[0] = 0xFF9; $fat[1] = 0xFFF
$nextCl = 2

$now = Get-Date
$fdate = (($now.Year - 1980) -shl 9) -bor ($now.Month -shl 5) -bor $now.Day
$ftime = ($now.Hour -shl 11) -bor ($now.Minute -shl 5) -bor [int]($now.Second / 2)

$entry = 0
foreach ($f in $Files) {
    $data = [IO.File]::ReadAllBytes((Resolve-Path $f).Path)
    $name = [IO.Path]::GetFileNameWithoutExtension($f).ToUpper()
    $ext  = [IO.Path]::GetExtension($f).TrimStart('.').ToUpper()
    if ($name.Length -gt 8 -or $ext.Length -gt 3) { throw "8.3 形式でないファイル名: $f" }
    $n = [Math]::Max(1, [int][Math]::Ceiling($data.Length / $clusterBytes))
    $first = $nextCl
    for ($i = 0; $i -lt $n; $i++) {
        $cl = $nextCl + $i
        $fat[$cl] = if ($i -eq $n - 1) { 0xFFF } else { $cl + 1 }
    }
    $nextCl += $n
    if ($nextCl -gt $maxCl) { throw 'ディスク容量不足' }
    [Array]::Copy($data, 0, $img, ($dataStart + ($first - 2) * $SPC) * $SECT, $data.Length)

    $o = $rootStart * $SECT + $entry * 32
    $nm = [Text.Encoding]::ASCII.GetBytes($name.PadRight(8) + $ext.PadRight(3))
    [Array]::Copy($nm, 0, $img, $o, 11)
    $img[$o + 11] = 0x20
    Put16 ($o + 22) $ftime; Put16 ($o + 24) $fdate
    Put16 ($o + 26) $first; Put32 ($o + 28) $data.Length
    $entry++
}

for ($copy = 0; $copy -lt 2; $copy++) {
    $base = ($fatStart + $copy * $FATSECT) * $SECT
    for ($cl = 0; $cl -lt $maxCl; $cl += 2) {
        $a = $fat[$cl]; $b = if ($cl + 1 -lt $maxCl) { $fat[$cl + 1] } else { 0 }
        $o = $base + ($cl / 2) * 3
        $img[$o]   = $a -band 0xFF
        $img[$o+1] = (($a -shr 8) -band 0x0F) -bor (($b -band 0x0F) -shl 4)
        $img[$o+2] = ($b -shr 4) -band 0xFF
    }
}

$Out = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Out)
New-Item -ItemType Directory -Force (Split-Path -Parent $Out) | Out-Null
[IO.File]::WriteAllBytes($Out, $img)
Write-Host "created $Out ($($Files.Count) files)"

# ビルド: build\SCCTEST.BIN, build\scctest.dsk, build\AIRDECK.BIN
$ErrorActionPreference = 'Stop'
Set-Location $PSScriptRoot

$asm = Join-Path $PSScriptRoot 'tools\sjasmplus\sjasmplus.exe'
if (-not (Test-Path $asm)) {
    $cmd = Get-Command sjasmplus -ErrorAction SilentlyContinue
    if (-not $cmd) { throw 'sjasmplus が見つかりません (tools\sjasmplus\ に置くか PATH を通してください)' }
    $asm = $cmd.Source
}

New-Item -ItemType Directory -Force build | Out-Null
foreach ($name in 'scctest', 'airdeck', 'sccdiag') {
    & $asm --nologo --msg=war "--lst=build/$name.lst" "src/$name.asm"
    if ($LASTEXITCODE -ne 0) { throw "assemble failed: $name ($LASTEXITCODE)" }
}

# Windows アプリ (AIRDECK.BIN を埋め込む)。.NET Framework 4.x 付属の csc を使う
$csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path $csc)) { $csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe' }
& $csc /nologo /codepage:65001 /target:winexe /optimize+ /out:build\AirDeck.exe /win32icon:app\AirDeck.ico `
    /r:System.Windows.Forms.dll /r:System.Drawing.dll /r:System.Web.Extensions.dll `
    /resource:build\AIRDECK.BIN,AIRDECK.BIN `
    app\MainForm.cs app\EseramClient.cs tools\SccConvert.cs
if ($LASTEXITCODE -ne 0) { throw "AirDeck.exe build failed ($LASTEXITCODE)" }

& (Join-Path $PSScriptRoot 'tools\make-dsk.ps1') -Out build\scctest.dsk -Files disk\AUTOEXEC.BAS, build\SCCTEST.BIN
Get-Item build\SCCTEST.BIN, build\scctest.dsk, build\AIRDECK.BIN, build\SCCDIAG.BIN, build\AirDeck.exe | Select-Object Name, Length

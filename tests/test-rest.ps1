# airdeck.ps1 の REST 操作をモックサーバー相手に検証する
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$port = 18080
$tool = Join-Path $root 'airdeck.ps1'
$vgm = Join-Path $PSScriptRoot 'test.vgm'
if (-not (Test-Path $vgm)) { & (Join-Path $PSScriptRoot 'make-test-vgm.ps1') -Out $vgm | Out-Null }

$job = Start-Job -FilePath (Join-Path $PSScriptRoot 'mock-eseram.ps1') -ArgumentList $port
Start-Sleep -Seconds 2
$fail = 0
function Check([bool]$cond, [string]$msg) { if ($cond) { Write-Host "  ok   $msg" } else { Write-Host "  FAIL $msg" -ForegroundColor Red; $script:fail++ } }
function Run([string[]]$a) { & powershell -NoProfile -ExecutionPolicy Bypass -File $tool @a -HostName localhost -Port $port | Out-Host; $LASTEXITCODE }
function Dump { (Invoke-WebRequest "http://localhost:$port/__dump" -UseBasicParsing).Content | ConvertFrom-Json }
function FileText($d, $n) { [Text.Encoding]::ASCII.GetString([Convert]::FromBase64String($d.files.$n)) }

try {
    Write-Host '--- play x3'
    Run 'play', $vgm | Out-Host
    Run 'play', $vgm | Out-Host
    Run 'play', $vgm | Out-Host
    $d = Dump
    $names = @($d.files.PSObject.Properties.Name)
    Check ((FileText $d 'AIRDECK.REQ').Trim() -eq 'AIRDECK 3 PLAY AD0003.SCM') "AIRDECK.REQ = $((FileText $d 'AIRDECK.REQ').Trim())"
    Check (($names -contains 'AD0003.SCM') -and ($names -contains 'AD0002.SCM') -and -not ($names -contains 'AD0001.SCM')) "old songs cleaned: $($names -join ',')"
    $scm = [Convert]::FromBase64String($d.files.'AD0003.SCM')
    Check ([Text.Encoding]::ASCII.GetString($scm, 0, 4) -eq 'SCM2') 'uploaded SCM is valid'
    Check (-not ($d.log | Where-Object { $_ -match 'expect=100' })) 'no Expect: 100-continue header'
    $log = @($d.log); $i1 = -1; $i2 = -1
    for ($k = 0; $k -lt $log.Count; $k++) {
        if ($i1 -lt 0 -and $log[$k] -match 'POST /fat/files/AD0003.SCM') { $i1 = $k }
        if ($log[$k] -match 'POST /fat/files/AIRDECK.REQ') { $i2 = $k }
    }
    Check ($i1 -ge 0 -and $i1 -lt $i2) 'song uploaded before AIRDECK.REQ'

    Write-Host '--- stop'
    Run 'stop' | Out-Host
    $d = Dump
    Check ((FileText $d 'AIRDECK.REQ').Trim() -eq 'AIRDECK 4 STOP') "AIRDECK.REQ = $((FileText $d 'AIRDECK.REQ').Trim())"

    Write-Host '--- setup'
    Check ((Run 'setup') -eq 0) 'setup succeeded'
    $d = Dump
    $bas = FileText $d 'AUTOEXEC.BAS'
    Check ($bas -match 'POKE &HC003,&H02') 'AUTOEXEC.BAS sets slot 2'
    Check ([Convert]::FromBase64String($d.files.'AIRDECK.BIN').Length -eq (Get-Item (Join-Path $root 'build\AIRDECK.BIN')).Length) 'AIRDECK.BIN uploaded'
    Write-Host '--- setup again (own AUTOEXEC.BAS: overwrite without asking)'
    Check ((Run 'setup') -eq 0) 'setup over own AUTOEXEC.BAS succeeded'
    Write-Host '--- user AUTOEXEC.BAS: refuse without -Force, back up with -Force'
    Invoke-WebRequest -Method Post -Uri "http://localhost:$port/fat/files/AUTOEXEC.BAS" -Body ([Text.Encoding]::ASCII.GetBytes("10 PRINT `"MINE`"`r`n")) -ContentType 'application/octet-stream' -UseBasicParsing | Out-Null
    $ErrorActionPreference = 'Continue'
    $rc = Run 'setup' 2>$null
    $ErrorActionPreference = 'Stop'
    Check ($rc -ne 0) 'setup refuses to overwrite user AUTOEXEC.BAS'
    Check ((Run 'setup', '-Force') -eq 0) 'setup -Force succeeded'
    $d = Dump
    Check ((FileText $d 'AUTOEXEC.BAK') -match 'MINE') 'user AUTOEXEC.BAS kept as AUTOEXEC.BAK'
    Check ((FileText $d 'AUTOEXEC.BAS') -match 'AIRDECK') 'AUTOEXEC.BAS replaced'

    Write-Host '--- shelf (AirDesk): register without touching AUTOEXEC.BAS'
    $sj = [Text.Encoding]::GetEncoding(932)
    Invoke-WebRequest -Method Post -Uri "http://localhost:$port/fat/files/AUTOEXEC.BAS" -Body ([Text.Encoding]::ASCII.GetBytes("10 RUN `"AIRDESK.BAS`"`r`n")) -ContentType 'application/octet-stream' -UseBasicParsing | Out-Null
    Invoke-WebRequest -Method Post -Uri "http://localhost:$port/fat/files/AIRDESK.CAT" -Body ($sj.GetBytes("AIRDESK1`r`n`r`n3`r`n")) -ContentType 'application/octet-stream' -UseBasicParsing | Out-Null
    Check ((Run 'setup') -eq 0) 'setup with shelf succeeded'
    Check ((Run 'setup') -eq 0) 'setup with shelf again succeeded'
    $d = Dump
    Check ((FileText $d 'AUTOEXEC.BAS') -eq "10 RUN `"AIRDESK.BAS`"`r`n") 'shelf: AUTOEXEC.BAS untouched'
    Check ((FileText $d 'AIRDECK.APP') -match 'POKE &HC003,&H02:DEFUSR=&HC000:A=USR\(0\)\r\n20 ON ERROR GOTO 30:OPEN "AIRDESK\.MEM" FOR INPUT AS #1:INPUT #1,H!:CLOSE #1:CLEAR 200,H!:RUN "AIRDESK\.BAS"\r\n30 RUN "AIRDESK\.BAS"\r\n') 'shelf: AIRDECK.APP'
    $cat = $sj.GetString([Convert]::FromBase64String($d.files.'AIRDESK.CAT'))
    Check ($cat -eq "AIRDESK1`r`n`r`n3`r`nAIRDECK,AirDeck  SCC ﾌﾟﾚｲﾔｰ`r`n") "shelf: one catalog entry ($cat)"

    Write-Host '--- status'
    Run 'status' | Out-Host
}
finally {
    try { Invoke-WebRequest "http://localhost:$port/__quit" -UseBasicParsing | Out-Null } catch {}
    Wait-Job $job -Timeout 5 | Out-Null
    Receive-Job $job -ErrorAction SilentlyContinue | Out-Null
    Remove-Job $job -Force
}
if ($fail) { Write-Host "$fail test(s) failed" -ForegroundColor Red; exit 1 } else { Write-Host 'all passed' -ForegroundColor Green }

# AirDeck.exe 内部 (EseramClient / SongEntry) をモックサーバー相手に検証する
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$port = 18081
$exe = Join-Path $root 'build\AirDeck.exe'
[void][Reflection.Assembly]::LoadFile($exe)

$fail = 0
function Check([bool]$cond, [string]$msg) { if ($cond) { Write-Host "  ok   $msg" } else { Write-Host "  FAIL $msg" -ForegroundColor Red; $script:fail++ } }

Write-Host '--- SongEntry'
$demo = Join-Path $root 'demo\neon-corridor.vgm'
$e = [SongEntry]::Load($demo)
Check ($null -eq $e.Error) "load VGM ($($e.Error))"
Check ($e.Title -eq 'MSX AirDeck Demo - Neon Corridor') "title: $($e.Title)"
Check ($e.Frames -eq 2016 -and $e.LoopFrame -eq 224) "frames=$($e.Frames) loop=$($e.LoopFrame)"
Check ([math]::Abs($e.PlaySeconds(2) - (224 + 1792 * 2) / 60.0) -lt 0.01) "PlaySeconds(2)=$($e.PlaySeconds(2))"
$scmPath = Join-Path $root 'demo\neon-corridor.scm'
[IO.File]::WriteAllBytes($scmPath, $e.Data)
$s = [SongEntry]::Load($scmPath)
Check ($null -eq $s.Error -and $s.Frames -eq $e.Frames -and $s.LoopFrame -eq $e.LoopFrame) "load SCM: frames=$($s.Frames) loop=$($s.LoopFrame) title=$($s.Title)"
$bad = [SongEntry]::Load((Join-Path $root 'README.md'))
Check ($null -ne $bad.Error) "bad file reports error: $($bad.Error)"

Write-Host '--- EseramClient (mock)'
$job = Start-Job -FilePath (Join-Path $PSScriptRoot 'mock-eseram.ps1') -ArgumentList $port
Start-Sleep -Seconds 2
try {
    $c = New-Object EseramClient "localhost:$port"
    Check ($c.BaseUrl -eq "http://localhost:$port") "BaseUrl $($c.BaseUrl)"
    Check ((New-Object EseramClient '192.168.1.50').BaseUrl -eq 'http://192.168.1.50:8080') 'default port 8080'
    $n1 = $c.Play($e.Data); $n2 = $c.Play($e.Data); $n3 = $c.Play($e.Data)
    Check ($n3 -eq 'AD0003.SCM') "play names $n1 $n2 $n3"
    $files = $c.ListFiles()
    Check (($files -contains 'AD0002.SCM') -and ($files -contains 'AD0003.SCM') -and -not ($files -contains 'AD0001.SCM')) "cleanup: $($files -join ',')"
    Check ($c.GetRequest().Text -eq 'AIRDECK 3 PLAY AD0003.SCM') "AIRDECK.REQ: $($c.GetRequest().Text)"
    $c.Stop()
    Check ($c.GetRequest().Text -eq 'AIRDECK 4 STOP') "stop: $($c.GetRequest().Text)"
    $bin = [IO.File]::ReadAllBytes((Join-Path $root 'build\AIRDECK.BIN'))
    Check (-not $c.FileExists('AUTOEXEC.BAS')) 'AUTOEXEC.BAS absent before setup'
    Check ($c.AutoexecState() -eq 'none') 'AutoexecState none'
    Check ($null -eq $c.Setup($bin, 2)) 'setup without existing AUTOEXEC.BAS (no backup)'
    Check ($c.AutoexecState() -eq 'ours') 'AutoexecState ours'
    $c.PutFile('AUTOEXEC.BAS', [Text.Encoding]::ASCII.GetBytes("10 PRINT `"MINE`"`r`n"))
    Check ($c.AutoexecState() -eq 'other') 'AutoexecState other'
    Check ($c.Setup($bin, 2) -eq 'AUTOEXEC.BAK') 'user AUTOEXEC.BAS backed up'
    Check ($c.AutoexecState() -eq 'ours') 'AUTOEXEC.BAS replaced'
    # 前の名前のファイル (SCCPLAY.BIN / PLAY.REQ / S0001.SCM) は「MSX側を準備」で片付ける
    $c.PutFile('SCCPLAY.BIN', $bin); $c.PutFile('PLAY.REQ', [Text.Encoding]::ASCII.GetBytes("SCCP 9 PLAY S0001.SCM`r`n")); $c.PutFile('S0001.SCM', $e.Data)
    [void]$c.Setup($bin, 2)
    $left = @($c.ListFiles() | Where-Object { $_ -in 'SCCPLAY.BIN', 'PLAY.REQ', 'S0001.SCM' })
    Check ($left.Count -eq 0) "legacy files removed by setup (left: $($left -join ','))"
    Check ($c.FileExists('AIRDECK.BIN')) 'AIRDECK.BIN present'
    $dump = (Invoke-WebRequest "http://localhost:$port/__dump" -UseBasicParsing).Content | ConvertFrom-Json
    $bas = [Text.Encoding]::ASCII.GetString([Convert]::FromBase64String($dump.files.'AUTOEXEC.BAS'))
    Check ($bas -match 'POKE &HC003,&H02') 'AUTOEXEC.BAS slot 2'
    Check ([Convert]::FromBase64String($dump.files.'AIRDECK.BIN').Length -eq $bin.Length) 'AIRDECK.BIN uploaded'
    Check (-not ($dump.log | Where-Object { $_ -match 'expect=100' })) 'no Expect: 100-continue'
    Check ($c.Status() -match 'FAT12') 'status'

    # AirDesk のランチャーがあれば AUTOEXEC.BAS に触らずランチャーに登録する
    $sj = [Text.Encoding]::GetEncoding(932)
    $deskAuto = [Text.Encoding]::ASCII.GetBytes("10 RUN `"AIRDESK.BAS`"`r`n")
    $c.PutFile('AUTOEXEC.BAS', $deskAuto)
    $c.PutFile('AIRDESK.CAT', $sj.GetBytes("AIRDESK1`r`nKEYCHK`r`n3`r`nKEYCHK,KEY`r`n"))
    Check ($c.AutoexecState() -eq 'shelf') 'AutoexecState shelf'
    Check ($c.Setup($bin, 0x82) -eq 'SHELF') 'setup registers to the shelf'
    $dump = (Invoke-WebRequest "http://localhost:$port/__dump" -UseBasicParsing).Content | ConvertFrom-Json
    Check ([Text.Encoding]::ASCII.GetString([Convert]::FromBase64String($dump.files.'AUTOEXEC.BAS')) -eq "10 RUN `"AIRDESK.BAS`"`r`n") 'shelf: AUTOEXEC.BAS untouched'
    $app = [Text.Encoding]::ASCII.GetString([Convert]::FromBase64String($dump.files.'AIRDECK.APP'))
    Check ($app -eq "10 CLEAR 200,&HA000:BLOAD`"AIRDECK.BIN`":POKE &HC003,&H82:DEFUSR=&HC000:A=USR(0)`r`n20 ON ERROR GOTO 30:OPEN `"AIRDESK.MEM`" FOR INPUT AS #1:INPUT #1,H!:CLOSE #1:CLEAR 200,H!:RUN `"AIRDESK.BAS`"`r`n30 RUN `"AIRDESK.BAS`"`r`n" + [char]0x1A) 'shelf: AIRDECK.APP (slot 2-0, back to shelf)'
    $cat = $sj.GetString([Convert]::FromBase64String($dump.files.'AIRDESK.CAT'))
    Check ($cat -eq "AIRDESK1`r`nKEYCHK`r`n3`r`nKEYCHK,KEY`r`nAIRDECK,AirDeck  SCC ﾌﾟﾚｲﾔｰ`r`n") "shelf: catalog entry added ($cat)"
    $c.PutFile('AIRDESK.CAT', $sj.GetBytes("AIRDESK1`r`nAIRDECK`r`n5`r`nAIRDECK,My Deck`r`n"))
    [void]$c.Setup($bin, 2)
    $dump = (Invoke-WebRequest "http://localhost:$port/__dump" -UseBasicParsing).Content | ConvertFrom-Json
    Check ($sj.GetString([Convert]::FromBase64String($dump.files.'AIRDESK.CAT')) -eq "AIRDESK1`r`nAIRDECK`r`n5`r`nAIRDECK,My Deck`r`n") 'shelf: existing entry and auto start kept'
    [void]$c.Request('DELETE', '/fat/files/AIRDESK.CAT', $null)

    # 64KB 超の曲の後に次の曲を送ると: 停止依頼 -> 待つ -> 古い曲を削除 -> 新しい曲 -> AIRDECK.REQ の順
    $c.StopWaitMs = 200
    $bigData = New-Object byte[] 70000
    $nb = $c.Play($bigData)
    $before = @(((Invoke-WebRequest "http://localhost:$port/__dump" -UseBasicParsing).Content | ConvertFrom-Json).log).Count
    $msgs = New-Object System.Collections.Generic.List[string]
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $ns = $c.Play($e.Data, [Action[string]]{ param($m) $msgs.Add($m) })
    $elapsed = $sw.ElapsedMilliseconds
    $log = @(((Invoke-WebRequest "http://localhost:$port/__dump" -UseBasicParsing).Content | ConvertFrom-Json).log)
    $log = $log[$before..($log.Count - 1)]      # 2 回目の Play で増えた分だけ
    $iStop = -1; $iDel = -1; $iPut = -1; $iReq = -1
    for ($k = 0; $k -lt $log.Count; $k++) {
        if ($log[$k] -match 'POST /fat/files/AIRDECK.REQ') { if ($iStop -lt 0) { $iStop = $k } else { $iReq = $k } }
        if ($log[$k] -match 'GET /fat/files expect' -and $iDel -lt 0) { $iDel = $k }    # 掃除のための一覧取得 (削除はこの後)
        if ($log[$k] -match "POST /fat/files/$ns") { $iPut = $k }
    }
    Check ($msgs.Count -eq 1) "progress message: $($msgs -join ',')"
    Check ($iStop -ge 0 -and $iStop -lt $iDel -and $iDel -lt $iPut -and $iPut -lt $iReq) "order: stop=$iStop cleanup=$iDel put=$iPut req=$iReq ($($log -join ' | '))"
    Check ($elapsed -ge 200) "waited after stop ($elapsed ms)"
    $req = $c.GetRequest()
    Check ($req.Text -match "PLAY $ns$") "AIRDECK.REQ after big: $($req.Text)"
    # 小さい曲の後は待たない
    $sw = [Diagnostics.Stopwatch]::StartNew(); $msgs.Clear()
    [void]$c.Play($e.Data, [Action[string]]{ param($m) $msgs.Add($m) })
    Check ($msgs.Count -eq 0) 'no stop after small song'
    # 長い曲 -> 長い曲: 止めた曲のファイルも消して空きを作る (RAM ディスクは約 896KB)
    $c.StopWaitMs = 100
    [void]$c.Play((New-Object byte[] 500000))
    $n2 = $c.Play((New-Object byte[] 500000))
    Check ($c.GetRequest().Text -match "PLAY $n2$") "big -> big fits: $($c.GetRequest().Text)"
    Check (@($c.ListFiles() | Where-Object { $_ -match '^AD\d{4}\.SCM$' }).Count -eq 1) "only the new song remains: $($c.ListFiles() -join ',')"
    # 空き容量が足りない曲は書き込みを試さない
    $err = $null
    try { [void]$c.Play((New-Object byte[] 950000)) } catch { $err = $_.Exception.Message }
    Check ($err -match '空き容量') "insufficient space reported: $err"
    $log = @(((Invoke-WebRequest "http://localhost:$port/__dump" -UseBasicParsing).Content | ConvertFrom-Json).log)
    Check (-not ($log | Where-Object { $_ -match 'len=950000' })) 'no write attempted when space is short'
}
finally {
    try { Invoke-WebRequest "http://localhost:$port/__quit" -UseBasicParsing | Out-Null } catch {}
    Wait-Job $job -Timeout 5 | Out-Null
    Remove-Job $job -Force
}

Write-Host '--- embedded resource'
$asm = [Reflection.Assembly]::LoadFile($exe)
$st = $asm.GetManifestResourceStream('AIRDECK.BIN')
Check ($null -ne $st -and $st.Length -eq (Get-Item (Join-Path $root 'build\AIRDECK.BIN')).Length) 'AIRDECK.BIN embedded'

if ($fail) { Write-Host "$fail test(s) failed" -ForegroundColor Red; exit 1 } else { Write-Host 'all passed' -ForegroundColor Green }

<#
  SCC プレイヤー PC 側ツール (ESERAMair 経由)

  .\airdeck.ps1 play  song.vgm        VGM/VGZ/SCM を変換して送り、MSX で再生
  .\airdeck.ps1 stop                  再生停止
  .\airdeck.ps1 convert song.vgm      変換だけ (song.scm を作る)
  .\airdeck.ps1 setup                 AIRDECK.BIN と AUTOEXEC.BAS を ESERAMair に書き込む
                                      (ランチャー AirDesk があれば AUTOEXEC.BAS に触らずランチャーに登録する)
  .\airdeck.ps1 status                ESERAMair の状態と再生依頼を表示

  共通オプション: -HostName eseram.local (IP でも可)  -Port 8080
#>
param(
    [Parameter(Position = 0, Mandatory)]
    [ValidateSet('play', 'stop', 'convert', 'setup', 'status')]
    [string] $Command,
    [Parameter(Position = 1)] [string] $Path,
    [string] $HostName = 'eseram.local',
    [int]    $Port = 8080,
    [string] $Out,
    [int]    $Slot = 2,          # setup: SCC カートのスロット (2, 0x82=2-0, 0xFF=自動)
    [int]    $Rate = 60,
    [switch] $Force
)
$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot

if (-not ('SccConvert' -as [type])) {
    Add-Type -Path (Join-Path $root 'tools\SccConvert.cs')
}
[Net.ServicePointManager]::Expect100Continue = $false   # Pico の簡易サーバー向け
$base = "http://${HostName}:$Port"

function Invoke-Eseram([string]$Method, [string]$UrlPath, [byte[]]$Body) {
    $req = [Net.HttpWebRequest]::Create($base + $UrlPath)
    $req.Method = $Method
    $req.Timeout = 20000
    $req.KeepAlive = $false          # 同時に 1 リクエストしか受け付けないため
    if ($null -ne $Body) {
        $req.ContentType = 'application/octet-stream'
        $req.ContentLength = $Body.Length
        $s = $req.GetRequestStream(); $s.Write($Body, 0, $Body.Length); $s.Close()
    } elseif ($Method -ne 'GET') {
        $req.ContentLength = 0
    }
    try { $res = $req.GetResponse() }
    catch {
        $ex = $_.Exception
        while ($ex -and -not ($ex -is [Net.WebException])) { $ex = $ex.InnerException }
        if ($ex -and $ex.Response) { $res = $ex.Response }
        else { throw "ESERAMair ($base) が応答しません: $($_.Exception.Message)。続くときは ESERAMair の Pico が止まっている可能性があるので、MSX の電源を入れ直してください (MSX のリセットでは Pico は再起動しません)" }
    }
    $ms = New-Object IO.MemoryStream
    $res.GetResponseStream().CopyTo($ms)
    $code = [int]$res.StatusCode
    $res.Close()
    $bytes = $ms.ToArray()
    [pscustomobject]@{ Status = $code; Bytes = $bytes; Text = [Text.Encoding]::UTF8.GetString($bytes) }
}

function Assert-Ok($r, [string]$what) {
    if ($r.Status -lt 200 -or $r.Status -ge 300) { throw "$what に失敗しました (HTTP $($r.Status)): $($r.Text)" }
}

function Send-File([string]$Name, [byte[]]$Data) {
    $r = Invoke-Eseram 'POST' "/fat/files/$Name" $Data
    Assert-Ok $r "$Name の書き込み"
}

function Get-Request {
    $r = Invoke-Eseram 'GET' '/fat/files/AIRDECK.REQ' $null
    $info = [pscustomobject]@{ Seq = 0; File = $null; Text = $null }
    if ($r.Status -eq 200) {
        $info.Text = $r.Text.Trim()
        if ($info.Text -match '^AIRDECK (\d+)') { $info.Seq = [int]$Matches[1] }
        if ($info.Text -match '^AIRDECK \d+ PLAY (\S+)') { $info.File = $Matches[1] }
    }
    $info
}

function Send-Request([string]$Line) {
    Send-File 'AIRDECK.REQ' ([Text.Encoding]::ASCII.GetBytes("$Line`r`n"))
}

function Convert-Song([string]$File) {
    $full = (Resolve-Path $File).Path
    if ([IO.Path]::GetExtension($full) -ieq '.scm') {
        return [pscustomobject]@{ Data = [IO.File]::ReadAllBytes($full); Title = [IO.Path]::GetFileNameWithoutExtension($full); Info = 'SCM' }
    }
    $vgm = [SccConvert]::LoadVgmFile($full)
    $song = [SccConvert]::FromVgm($vgm, [IO.Path]::GetFileNameWithoutExtension($full), $Rate)
    foreach ($w in $song.Warnings) { Write-Warning $w }
    $sec = [math]::Round($song.Frames / $Rate, 1)
    $loop = if ($song.LoopFrame -ge 0) { "ループあり ($([math]::Round($song.LoopFrame / $Rate, 1)) 秒から)" } else { 'ループなし' }
    $chips = @(); if ($song.UsesScc) { $chips += 'SCC' }; if ($song.UsesFm) { $chips += 'FM' }; if ($song.UsesPsg) { $chips += 'PSG' }
    [pscustomobject]@{
        Data  = $song.Data
        Title = $song.FullTitle
        Info  = "$($chips -join '+') / $sec 秒 / $loop / $($song.Data.Length) バイト"
    }
}

switch ($Command) {
    'convert' {
        if (-not $Path) { throw '変換する VGM ファイルを指定してください' }
        $s = Convert-Song $Path
        if (-not $Out) { $Out = [IO.Path]::ChangeExtension((Resolve-Path $Path).Path, '.scm') }
        $Out = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Out)
        [IO.File]::WriteAllBytes($Out, $s.Data)
        Write-Host "$($s.Title)"
        Write-Host "  $($s.Info)"
        Write-Host "  -> $Out"
    }
    'play' {
        if (-not $Path) { throw '再生するファイルを指定してください' }
        $s = Convert-Song $Path
        Write-Host "$($s.Title)"
        Write-Host "  $($s.Info)"
        # MSX のディスク読み込みと PC からの書き込みが重なると ESERAMair の Pico が止まることがあるので、
        # 前の曲が 64KB 超 (読み足し再生中かもしれない) なら先に止めて待ち、古い曲を消してから新しい曲を置く。
        $prev = Get-Request
        $seq = $prev.Seq
        $keep = $prev.File
        if ($prev.File) {
            $st = Invoke-Eseram 'GET' "/fat/files/$($prev.File)?stat=true" $null
            if ($st.Status -eq 200 -and ($st.Text | ConvertFrom-Json).size -ge 0x10000) {
                Write-Host '  読み足し再生中の曲を止めてから送ります (約 3.5 秒)'
                $seq = ($seq % 9999) + 1
                Send-Request "AIRDECK $seq STOP"
                Start-Sleep -Milliseconds 3500
                $keep = $null      # 止めたので、もう MSX は読まない
            }
        }
        $seq = ($seq % 9999) + 1
        $name = 'AD{0:D4}.SCM' -f $seq
        function Remove-OldSongs([string]$Keep) {
            $list = Invoke-Eseram 'GET' '/fat/files' $null
            Assert-Ok $list 'ファイル一覧の取得'
            foreach ($f in ($list.Text | ConvertFrom-Json)) {
                if ($f.type -eq 'file' -and (($f.name -match '^(AD|S)\d{4}\.SCM$' -and $f.name -ine $Keep) -or $f.name -ieq 'PLAY.REQ')) {
                    $null = Invoke-Eseram 'DELETE' "/fat/files/$($f.name)" $null
                }
            }
        }
        function Get-Free { ((Invoke-Eseram 'GET' '/fat/status' $null).Text | ConvertFrom-Json).free_size }
        Remove-OldSongs $keep
        # 空きが足りなければ直前の曲も消す。それでも足りなければ書き込まない
        # (容量不足で書き込みに失敗すると ESERAMair が不安定になることがあったため)
        $need = $s.Data.Length + 16KB
        if ((Get-Free) -lt $need -and $keep) { Remove-OldSongs $null }
        $free = Get-Free
        if ($free -lt $need) { throw "ESERAMair の空き容量が足りません (空き $([int]($free / 1KB))KB / 必要 $([int]($need / 1KB))KB)。不要なファイルを消してください" }
        # 曲を先に置き、最後に依頼ファイルを書き換える (MSX は依頼を見てから曲を読む)
        Send-File $name $s.Data
        Send-Request "AIRDECK $seq PLAY $name"
        Write-Host "  -> $base に $name を送りました。MSX は数秒以内に再生を始めます。"
    }
    'stop' {
        $prev = Get-Request
        $seq = ($prev.Seq % 9999) + 1
        Send-Request "AIRDECK $seq STOP"
        Write-Host '停止を依頼しました。'
    }
    'setup' {
        $bin = Join-Path $root 'build\AIRDECK.BIN'
        if (-not (Test-Path $bin)) { throw "$bin がありません。先に .\build.ps1 を実行してください" }
        $slotText = if ($Slot -eq 0xFF) { '&HFF' } else { '&H{0:X2}' -f $Slot }
        # AirDesk のランチャーがあれば AUTOEXEC.BAS に触らず、ランチャーに登録する
        $cat = Invoke-Eseram 'GET' '/fat/files/AIRDESK.CAT' $null
        if ($cat.Status -eq 200) {
            $sjis = [Text.Encoding]::GetEncoding(932)
            $lines = @($sjis.GetString($cat.Bytes).TrimEnd([char]0x1A) -split "`r?`n")
            while ($lines.Count -gt 0 -and $lines[-1] -eq '') { $lines = @($lines[0..($lines.Count - 2)]) }
            if ($lines.Count -lt 3 -or $lines[0] -ne 'AIRDESK1') { throw 'AIRDESK.CAT の形式が違います' }
            $app = "10 CLEAR 200,&HA000:BLOAD`"AIRDECK.BIN`":POKE &HC003,$($slotText):DEFUSR=&HC000:A=USR(0)`r`n20 ON ERROR GOTO 30:OPEN `"AIRDESK.MEM`" FOR INPUT AS #1:INPUT #1,H!:CLOSE #1:CLEAR 200,H!:RUN `"AIRDESK.BAS`"`r`n30 RUN `"AIRDESK.BAS`"`r`n"
            Send-File 'AIRDECK.BIN' ([IO.File]::ReadAllBytes($bin))
            Send-File 'AIRDECK.APP' ([Text.Encoding]::ASCII.GetBytes($app) + [byte]0x1A)
            if (-not ($lines | Select-Object -Skip 3 | Where-Object { $_.StartsWith('AIRDECK,') })) {
                $lines += 'AIRDECK,AirDeck  SCC ﾌﾟﾚｲﾔｰ'    # すでにランチャーにあればタイトルは利用者のものを残す
                Send-File 'AIRDESK.CAT' ($sjis.GetBytes(($lines -join "`r`n") + "`r`n"))
            }
            Write-Host "AIRDECK.BIN を書き込み、AirDesk のランチャーに AirDeck を登録しました (SCC スロット $slotText)。MSX のランチャーから起動してください。"
            break
        }
        # 利用者が作った AUTOEXEC.BAS があれば、-Force のときだけ AUTOEXEC.BAK として残してから書き込む
        $cur = Invoke-Eseram 'GET' '/fat/files/AUTOEXEC.BAS' $null
        if ($cur.Status -eq 200 -and [Text.Encoding]::ASCII.GetString($cur.Bytes) -notmatch '(AIRDECK|SCCPLAY)\.BIN') {
            if (-not $Force) { throw 'ESERAMair に別の AUTOEXEC.BAS があります。AUTOEXEC.BAK として残して書き込むなら -Force を付けてください' }
            if ((Invoke-Eseram 'GET' '/fat/files/AUTOEXEC.BAK?stat=true' $null).Status -ne 200) {
                Send-File 'AUTOEXEC.BAK' $cur.Bytes
                Write-Host '元の AUTOEXEC.BAS を AUTOEXEC.BAK として残しました。'
            }
        }
        $bas ="10 CLEAR 200,&HA000`r`n20 BLOAD `"AIRDECK.BIN`"`r`n30 POKE &HC003,$slotText`r`n40 DEFUSR=&HC000:A=USR(0)`r`n"
        Send-File 'AIRDECK.BIN' ([IO.File]::ReadAllBytes($bin))
        Send-File 'AUTOEXEC.BAS' ([Text.Encoding]::ASCII.GetBytes($bas) + [byte]0x1A)
        # 前の名前 (SCC Player for ESERAMair) のファイルを片付ける: SCCPLAY.BIN / PLAY.REQ / S0000.SCM
        $all = Invoke-Eseram 'GET' '/fat/files' $null
        if ($all.Status -eq 200) {
            foreach ($f in ($all.Text | ConvertFrom-Json)) {
                if ($f.type -eq 'file' -and ($f.name -ieq 'SCCPLAY.BIN' -or $f.name -ieq 'PLAY.REQ' -or $f.name -match '^S\d{4}\.SCM$')) {
                    $null = Invoke-Eseram 'DELETE' "/fat/files/$($f.name)" $null
                }
            }
        }
        Write-Host "AIRDECK.BIN と AUTOEXEC.BAS (SCC スロット $slotText) を書き込みました。MSX を再起動してください。"
    }
    'status' {
        $st = Invoke-Eseram 'GET' '/fat/status' $null
        Write-Host "FAT: $($st.Text)"
        $list = Invoke-Eseram 'GET' '/fat/files' $null
        if ($list.Status -eq 200) {
            $list.Text | ConvertFrom-Json | Format-Table name, size, date, type -AutoSize | Out-String | Write-Host
        }
        $req = Get-Request
        Write-Host "AIRDECK.REQ: $(if ($req.Text) { $req.Text } else { '(なし)' })"
    }
}

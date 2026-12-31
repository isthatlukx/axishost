param([string]$PanelDir, [string]$Root, [string]$ScriptsDir, [switch]$NoBrowser)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Net.Http
$PanelDir = $PanelDir.TrimEnd('\', '/')
$Src = $ScriptsDir
if (-not $Root) { $Root = [IO.Path]::Combine([IO.Path]::GetDirectoryName($PanelDir), 'runtime') }
if (-not $Src) { $Src = [IO.Path]::Combine($Root, 'server-data', 'resources', '[axis]') }
$Data = [IO.Path]::Combine($Root, 'server-data')
$Res  = [IO.Path]::Combine($Data, 'resources')
$Exe  = [IO.Path]::Combine($Root, 'server', 'FXServer.exe')
$Cfg  = [IO.Path]::Combine($Data, 'server.cfg')
$DbExe = [IO.Path]::Combine($Root, 'mariadb', 'bin', 'mariadbd.exe')
$Port = 40150
$Token = [Guid]::NewGuid().ToString('N')
$Utf8 = New-Object Text.UTF8Encoding($false)
if (-not [IO.File]::Exists($Cfg)) { throw "Nenasel jsem $Cfg - nejdriv musi dobehnout instalace (AXIS.bat)" }

$S = @{ proc = $null; out = $null; err = $null; started = $null; stopAt = $null; restart = $false; db = $null; exit = $false
        cpu = 0.0; lastCpu = 0.0; lastT = [DateTime]::UtcNow; infoT = $null; playT = $null; running = @(); players = 0; nextPoll = [DateTime]::UtcNow
        pcTotal = 0; pcUsed = 0; nextPc = [DateTime]::UtcNow }
$Log = New-Object Collections.Generic.List[object]
$Hitches = New-Object Collections.Generic.List[DateTime]
$script:Seq = 0
$LogFile = [IO.Path]::Combine($Root, 'logs', 'console.log')
$SetFile = [IO.Path]::Combine($Root, 'panel-auto.txt')
$W = @{ known = $null; pending = @{}; stamp = @{}; dirty = @{}; auto = [IO.File]::Exists($SetFile); next = [DateTime]::UtcNow }
$script:PList = @()
$Http = New-Object Net.Http.HttpClient
$Http.Timeout = [TimeSpan]::FromSeconds(2)

. ([ScriptBlock]::Create([IO.File]::ReadAllText([IO.Path]::Combine($PanelDir, 'host.ps1'))))

# ---- sber chyb (server i hra) ----
$Errs = [ordered]@{}
$F8 = New-Object Collections.Generic.List[string]
$F8v = @{ n = 0 }
$E = @{ ver = 0; saved = 0; last = $null; next = [DateTime]::UtcNow; file = ''; pos = 0L; local = $false; since = [DateTime]::UtcNow
        dir = $(if ($env:AXIS_FXLOGS) { $env:AXIS_FXLOGS } else { "$env:LOCALAPPDATA\FiveM\FiveM.app\logs" }) }
function Add-Error($line, $src) {
    $tag = ''; $msg = $line
    if ($src -eq 'hra') { $msg = $line -replace '^\[\s*\d+\]\s*\[[^\]]*\]\s*(\S+\s+)??\S*/\s', '' }
    if ($msg -match '^\[\s*([^\]]+?)\s*\]\s?(.*)$') { $tag = $Matches[1]; $msg = $Matches[2] }
    $msg = $msg.TrimEnd()
    # radky s cestou k chybe patri k predchozi chybe
    if ($E.last -and $msg -match '^\s*(>|at )?.*\(@[\w\-]+/') { if ($E.last.detail.Count -lt 8 -and -not $E.last.detail.Contains($msg.Trim())) { $E.last.detail.Add($msg.Trim()); $E.ver++ }; return }
    if ($msg -match 'Server list query returned an error|OnConnectionError|^> |^panel') { $E.last = $null; return }
    $level = $null
    if ($msg -match 'SCRIPT ERROR|Error loading script|Error running|Error parsing|Couldn.t start resource|Could not find dependency|was unable to execute|^\s*(\[ERROR\]|ERROR\b|Error:)|attempt to (index|call|compare|perform)') { $level = 'err' }
    elseif ($msg -match 'Failed to load script @(WaveShield|mara_anticheat)') { $level = 'info' }
    elseif ($msg -match 'Failed to load script') { $level = 'err' }
    elseif ($msg -match 'could not find file|^Warning:' -and $msg -notmatch '_panel') { $level = 'warn' }
    if (-not $level) { $E.last = $null; return }
    $script = ''
    if ($msg -match 'Could not find dependency \S+ for resource ([\w\-]+)') { $script = $Matches[1] }
    elseif ($msg -match 'Couldn.t start resource ([\w\-]+)') { $script = $Matches[1] }
    elseif ($tag -match '^(?:script|resources):(.+)$') { $script = $Matches[1] }
    elseif ($msg -match '@([\w\-]+)/') { $script = $Matches[1] }
    if ($msg -match 'SCRIPT ERROR: @([\w\-]+)/') { $script = $Matches[1] }
    if ($msg -match 'Failed to load script @') { $script = 'anticheat / cizi soubor' }
    if (-not $script) { $script = 'ostatni' }
    $key = "$src|$script|$($msg -replace '\d{4,}', 'N')"
    if ($Errs.Contains($key)) { $x = $Errs[$key]; $x.count++; $x.time = (Get-Date -Format 'HH:mm:ss') }
    else {
        if ($Errs.Count -ge 200) { return }
        $x = @{ script = $script; msg = $msg; level = $level; src = $src; count = 1; time = (Get-Date -Format 'HH:mm:ss'); detail = New-Object Collections.Generic.List[string] }
        $Errs[$key] = $x
    }
    $E.last = $x; $E.ver++
}
# chyby ze hry (to, co je v F8) - jen z pripojeni na tenhle localhost
function Get-GameLog {
    if (-not [IO.Directory]::Exists($E.dir)) { return }
    [IO.DirectoryInfo]::new($E.dir).GetFiles('CitizenFX_log_*.log') | Sort-Object Name | Select-Object -Last 1
}
# pri startu serveru: co uz v herním logu je, patri k minulemu behu
function Set-GameLogStart {
    $E.file = ''; $E.pos = 0L; $E.local = $false; $E.base = 0L
    $f = Get-GameLog
    if (-not $f) { return }
    try { $fs = New-Object IO.FileStream($f.FullName, 'Open', 'Read', 'ReadWrite'); $E.base = $fs.Length; $fs.Close() } catch { return }
    $E.file = $f.FullName; $E.pos = $E.base
}
function Read-GameLog {
    if (-not [IO.Directory]::Exists($E.dir)) { return }
    # Windows u otevreneho souboru neaktualizuje cas zmeny, proto se vybira podle nazvu (je v nem datum)
    $f = Get-GameLog
    if (-not $f) { return }
    if ($f.FullName -ne $E.file) { $E.file = $f.FullName; $E.pos = 0L; $E.base = 0L; $E.local = $false }
    $fs = New-Object IO.FileStream($f.FullName, 'Open', 'Read', 'ReadWrite')
    try {
        if ($fs.Length -le $E.pos) { return }
        [void]$fs.Seek($E.pos, 'Begin')
        $buf = New-Object byte[] ([Math]::Min(2MB, $fs.Length - $E.pos))
        $n = $fs.Read($buf, 0, $buf.Length)
    } finally { $fs.Close() }
    $end = [Array]::LastIndexOf($buf, [byte]10, $n - 1)
    if ($end -lt 0) { return }
    $E.pos += $end + 1
    $text = $Utf8.GetString($buf, 0, $end + 1)
    if (-not $E.local -and $text -match '127\.0\.0\.1|localhost:30120|script environments for tx\b|axis_devgate') {
        # poznali jsme nas server: precist log znovu od zacatku, at nic nechybi
        $E.local = $true; $E.pos = $E.base; return
    }
    if (-not $E.local) { return }
    foreach ($l in ($text -split "`n")) {
        if ($l -notmatch 'MainThrd/.*(\^1|\^3|SCRIPT ERROR|\berror\b|warning|failed|could ?not|exception|\(@[\w\-]+/)|DumpServer\].*(An error at|GTA5_b\d+\.exe|crash hash)') { continue }
        if ($l -match 'unknown font') { continue }
        $F8.Add((($l -replace '^\[\s*\d+\]\s*\[[^\]]*\].*?/\s', '') -replace '\^[0-9]', '').TrimEnd()); $F8v.n++
    }
    if ($F8.Count -gt 500) { $F8.RemoveRange(0, $F8.Count - 500) }
    $E.last = $null
    foreach ($m in [regex]::Matches($text, '(?m)^.*(SCRIPT ERROR|Error loading script|Failed to load script|Error running|Error parsing).*$(\n.*\(@[\w\-]+/.*$){0,8}')) {
        foreach ($l in ($m.Value -split "`n")) { Add-Error ($l -replace '\^[0-9]', '').TrimEnd() 'hra' }
    }
}
function Save-Errors {
    if ($E.saved -eq $E.ver) { return }
    $E.saved = $E.ver
    $out = foreach ($x in $Errs.Values) { if ($x.level -ne 'info') { "[$($x.level)] [$($x.src)] $($x.script) (x$($x.count), $($x.time)): $($x.msg)"; foreach ($d in $x.detail) { "      $d" } } }
    try { [IO.File]::WriteAllLines([IO.Path]::Combine($Root, 'logs', 'chyby.txt'), [string[]]@($out)) } catch { }
}

function Add-Log($line) {
    $line = $line -replace '\x1b\[[0-9;]*m', '' -replace '\^[0-9]', ''
    if (Add-LoginLine $line) { return }
    $script:Seq++
    $Log.Add(@{ i = $script:Seq; t = $line })
    if ($Log.Count -gt 1500) { $Log.RemoveRange(0, $Log.Count - 1500) }
    try { [IO.File]::AppendAllText($LogFile, "$line`r`n") } catch { }
    Add-Error $line 'server'
    if ($line -match 'hitch warning') { $Hitches.Add([DateTime]::UtcNow) }
}
function Test-Port($p) {
    $c = New-Object Net.Sockets.TcpClient
    try { $c.Connect('127.0.0.1', $p); return $true } catch { return $false } finally { $c.Close() }
}
function Is-Running { return ($null -ne $S.proc -and -not $S.proc.HasExited) }

# seznam resourcu (i pres odkaz [axis]); slozky zacinajici _ se preskakuji
$Meta = @{}
function Read-Manifest($dir) {
    $f = [IO.Path]::Combine($dir, 'fxmanifest.lua')
    $t = [IO.File]::GetLastWriteTimeUtc($f).Ticks
    if ($Meta[$dir] -and $Meta[$dir].t -eq $t) { return $Meta[$dir] }
    $x = [IO.File]::ReadAllText($f) -replace '(?s)--\[\[.*?\]\]', '' -replace '(?m)--.*$', ''
    $m = @{ t = $t; ver = ''; author = ''; desc = ''; deps = @(); refs = @(); provides = @() }
    foreach ($k in @(@('ver', 'version'), @('author', 'author'), @('desc', 'description'))) {
        if ($x -match "(?m)^\s*$($k[1])\s*\(?\s*(['`"])(.*?)\1") { $m[$k[0]] = $Matches[2] }
    }
    $deps = @()
    foreach ($b in [regex]::Matches($x, '(?s)\bdependencies\s*\{(.*?)\}')) { foreach ($q in [regex]::Matches($b.Groups[1].Value, '[''"]([^''"]+)[''"]')) { $deps += $q.Groups[1].Value } }
    foreach ($q in [regex]::Matches($x, '\bdependency\s*\(?\s*[''"]([^''"]+)[''"]')) { $deps += $q.Groups[1].Value }
    $m.deps = @($deps | Where-Object { -not $_.StartsWith('/') } | Select-Object -Unique)
    $m.refs = @([regex]::Matches($x, '[''"]@([\w\-\.]+)/') | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique)
    $m.provides = @([regex]::Matches($x, '(?m)^\s*provide\s*\(?\s*[''"]([^''"]+)[''"]') | ForEach-Object { $_.Groups[1].Value })
    $Meta[$dir] = $m
    return $m
}
function Get-Resources {
    $list = New-Object Collections.Generic.List[object]
    function Scan($dir, $cat) {
        if ([IO.File]::Exists([IO.Path]::Combine($dir, 'fxmanifest.lua'))) {
            try { $m = Read-Manifest $dir } catch { $m = @{ ver = ''; author = ''; desc = ''; deps = @(); refs = @(); provides = @() } }
            $list.Add(@{ name = [IO.Path]::GetFileName($dir); cat = $cat; path = $dir; ver = $m.ver; author = $m.author; desc = $m.desc; deps = $m.deps; refs = $m.refs; provides = $m.provides; miss = @(); warn = @() }); return
        }
        foreach ($d in [IO.Directory]::GetDirectories($dir)) {
            $n = [IO.Path]::GetFileName($d)
            if (-not $n.StartsWith('_')) { Scan $d $(if ($n.StartsWith('[')) { "$cat/$n".TrimStart('/') } else { $cat }) }
        }
    }
    Scan $Res ''
    $have = @{}
    foreach ($r in $list) { $have[$r.name] = 1; foreach ($p in $r.provides) { $have[$p] = 1 } }
    foreach ($r in $list) {
        $r.miss = @($r.deps | Where-Object { -not $have[$_] })
        $r.warn = @($r.refs | Where-Object { -not $have[$_] -and $r.miss -notcontains $_ })
    }
    return $list
}

# poradi: zavislosti vzdy pred tim, kdo je potrebuje
function Get-LoadOrder($all) {
    $skip = @()
    $mine = @($all | Where-Object { $_.cat.StartsWith('[axis]') -and $skip -notcontains $_.name } | Sort-Object { $_.name })
    $by = @{}
    foreach ($r in $mine) { $by[$r.name] = $r }
    foreach ($r in $mine) { foreach ($p in $r.provides) { if (-not $by[$p]) { $by[$p] = $r } } }
    $seen = @{}
    $order = New-Object Collections.Generic.List[string]
    function Visit($r) {
        if ($seen[$r.name]) { return }
        $seen[$r.name] = 1
        foreach ($d in @($r.deps) + @($r.refs)) { if ($d -and $by[$d]) { Visit $by[$d] } }
        $order.Add($r.name)
    }
    foreach ($n in 'ox_lib', 'axis_fonts', 'axis_notify', 'ox_target', 'ox_inventory') { if ($by[$n]) { Visit $by[$n] } }
    foreach ($r in $mine) { if ($r.cat -match '\[mlo\]' -or $r.name -eq 'lek_mapa') { Visit $r } }
    foreach ($n in 'axis_appearance', 'axis_multicharacter', 'axis_core') { if ($by[$n]) { Visit $by[$n] } }
    foreach ($r in $mine) { Visit $r }
    return $order
}
function Get-Icon {
    foreach ($rel in 'axis_loadingscreen', '[Luke]/axis_loadingscreen') {
        if ([IO.File]::Exists([IO.Path]::Combine($Src, $rel, 'icon.png'))) { return $rel }
    }
    return $null
}
function Write-AxisCfg {
    $all = @(Get-Resources)
    $mine = @($all | Where-Object { $_.cat.StartsWith('[axis]') } | ForEach-Object { $_.name })
    foreach ($n in $mine) {
        foreach ($g in '[ox]','[esx]','[cfx]') {
            $p = [IO.Path]::Combine($Res, $g, $n)
            if ([IO.Directory]::Exists($p)) {
                [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($Root, 'disabled'))
                [IO.Directory]::Move($p, [IO.Path]::Combine($Root, 'disabled', "$n-$(Get-Date -Format yyyyMMddHHmmss)"))
            }
        }
    }
    $lines = @(Get-LoadOrder @(Get-Resources) | ForEach-Object { "ensure $_" })
    # ikona serveru: oprava cesty, kdyz se loadingscreen presune
    $icon = Get-Icon
    if ($icon) {
        $cfgText = [IO.File]::ReadAllText($Cfg)
        $new = [regex]::Replace($cfgText, '(?m)^load_server_icon .*?(?=\r?$)', "load_server_icon `"resources/[axis]/$icon/icon.png`"")
        if ($new -ne $cfgText) { [IO.File]::Copy($Cfg, "$Cfg.bak", $true); [IO.File]::WriteAllText($Cfg, $new, $Utf8) }
    }
    # poradi scriptu generuje panel
    [IO.File]::WriteAllLines([IO.Path]::Combine($Data, 'axis.cfg'), [string[]]$lines)
}

# nove .sql soubory ve skriptech se naimportuji samy (jen jednou, nikdy ne ty, co mazou data)
function Import-NewSql {
    $client = [IO.Path]::Combine($Root, 'mariadb', 'bin', 'mariadb.exe')
    if (-not [IO.File]::Exists($client)) { return }
    $files = @(foreach ($r in @(Get-Resources | Where-Object { $_.cat.StartsWith('[axis]') -and $_.cat -notmatch '\[ox\]' })) {
        Get-ChildItem -LiteralPath $r.path -Recurse -File -Filter *.sql -ErrorAction SilentlyContinue | Where-Object { $_.FullName.Substring($r.path.Length) -notmatch '[\\/]_' } | ForEach-Object { $_.FullName }
    })
    $state = [IO.Path]::Combine($Root, 'sql-done.txt')
    if (-not [IO.File]::Exists($state)) { [IO.File]::WriteAllLines($state, [string[]]$files); return }
    $done = @([IO.File]::ReadAllLines($state))
    $db = 'axis'
    if ([IO.File]::ReadAllText($Cfg) -match 'mysql_connection_string\s+"mysql://[^"]*?/([\w]+)[?"]') { $db = $Matches[1] }
    foreach ($f in $files) {
        if ($done -contains $f) { continue }
        $name = [IO.Path]::GetFileName($f)
        $sql = [IO.File]::ReadAllText($f)
        if (($sql -replace '(?i)ON (DELETE|UPDATE) \w+', '') -match '(?i)\b(DROP|TRUNCATE|DELETE)\b') {
            Add-Log "panel: POZOR $name maze data, neimportuju ho automaticky"
        } else {
            $i = New-Object Diagnostics.ProcessStartInfo
            $i.FileName = $client
            $i.Arguments = "-h127.0.0.1 -P3307 -uroot --force --default-character-set=utf8mb4 $db"
            $i.UseShellExecute = $false; $i.CreateNoWindow = $true; $i.RedirectStandardInput = $true
            $p = [Diagnostics.Process]::Start($i)
            $b = $Utf8.GetBytes($sql)
            $p.StandardInput.BaseStream.Write($b, 0, $b.Length); $p.StandardInput.Close()
            if (-not $p.WaitForExit(30000)) { $p.Kill() }
            Add-Log "panel: naimportovano SQL $name"
        }
        [IO.File]::AppendAllText($state, "$f`r`n")
    }
}

# hlidani slozek: nove skripty zapne, smazane vypne, po ulozeni volitelne restartuje
function Get-Stamp($dir) {
    $max = 0L
    foreach ($f in [IO.Directory]::EnumerateFiles($dir, '*', [IO.SearchOption]::AllDirectories)) {
        if ($f -match '\.(lua|js|html|css)$' -and $f -notmatch 'node_modules|[\\/]_') {
            $t = [IO.File]::GetLastWriteTimeUtc($f).Ticks
            if ($t -gt $max) { $max = $t }
        }
    }
    return $max
}
function Watch-Resources {
    $all = @(Get-Resources | Where-Object { $_.cat.StartsWith('[axis]') })
    $now = @{}
    foreach ($r in $all) { $now[$r.name] = $r }
    if ($null -eq $W.known) { $W.known = @{}; foreach ($n in $now.Keys) { $W.known[$n] = 1 } }
    $fresh = $false
    foreach ($n in @($now.Keys)) {
        if ($W.known[$n]) { continue }
        # pockat, az se dokopiruje
        $st = Get-Stamp $now[$n].path
        $sig = "$st/$([IO.Directory]::GetFiles($now[$n].path, '*', [IO.SearchOption]::AllDirectories).Count)"
        if ($W.pending[$n] -ne $sig) { $W.pending[$n] = $sig; continue }
        $W.pending.Remove($n); $W.known[$n] = 1; $fresh = $true
        Add-Log "panel: novy script $n, zapinam"
        Import-NewSql
        [void](Send-Command 'refresh'); [void](Send-Command "ensure $n")
    }
    foreach ($n in @($W.known.Keys)) {
        if (-not $now[$n]) { $W.known.Remove($n); $fresh = $true; Add-Log "panel: script $n zmizel, vypinam"; [void](Send-Command "stop $n"); [void](Send-Command 'refresh') }
    }
    if ($fresh) { Write-AxisCfg }
    if (-not $W.auto) { $W.stamp.Clear(); $W.dirty.Clear(); return }
    foreach ($r in $all) {
        if ($r.cat -match '\[ox\]' -or $S.running -notcontains $r.name) { continue }
        $st = Get-Stamp $r.path
        if (-not $W.stamp[$r.path]) { $W.stamp[$r.path] = $st; continue }
        if ($st -ne $W.stamp[$r.path]) { $W.stamp[$r.path] = $st; $W.dirty[$r.path] = 1; continue }
        if ($W.dirty[$r.path]) {
            $W.dirty.Remove($r.path)
            Add-Log "panel: zmena v $($r.name), restartuju"
            [void](Send-Command 'refresh'); [void](Send-Command "restart $($r.name)")
        }
    }
}

function Start-Server {
    if (Is-Running) { return 'Server už běží' }
    if (Test-Port 30120) { return 'Na portu 30120 už něco běží (jiný FiveM server?)' }
    if (-not (Test-Port 3307) -and [IO.File]::Exists($DbExe)) {
        $ini = [IO.Path]::Combine($Root, 'db-data', 'my.ini')
        $S.db = Start-Process $DbExe -ArgumentList "--defaults-file=`"$ini`"" -WindowStyle Hidden -PassThru
        foreach ($i in 1..40) { if (Test-Port 3307) { break }; Start-Sleep -Milliseconds 250 }
    }
    try { Import-NewSql } catch { Add-Log "panel: SQL import selhal: $($_.Exception.Message)" }
    Write-AxisCfg
    Write-AccessCfg
    $W.known = $null; $W.stamp.Clear(); $W.pending.Clear(); $W.dirty.Clear()
    try { [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($LogFile)); if ([IO.File]::Exists($LogFile)) { [IO.File]::Copy($LogFile, "$LogFile.old", $true) }; [IO.File]::WriteAllText($LogFile, '') } catch { }
    $Errs.Clear(); $F8.Clear(); $F8v.n++; $E.ver++; $E.last = $null; $E.since = [DateTime]::UtcNow; Set-GameLogStart
    $i = New-Object Diagnostics.ProcessStartInfo
    $i.FileName = $Exe
    $i.Arguments = '+set onesync on +exec server.cfg'
    $i.WorkingDirectory = $Data
    $i.UseShellExecute = $false
    $i.CreateNoWindow = $true
    $i.RedirectStandardInput = $true
    $i.RedirectStandardOutput = $true
    $i.RedirectStandardError = $true
    $i.StandardOutputEncoding = $Utf8
    $i.StandardErrorEncoding = $Utf8
    $S.proc = [Diagnostics.Process]::Start($i)
    $S.out = $S.proc.StandardOutput.ReadLineAsync()
    $S.err = $S.proc.StandardError.ReadLineAsync()
    $S.started = [DateTime]::UtcNow; $S.stopAt = $null; $S.lastCpu = 0; $Hitches.Clear()
    Add-Log '--- panel: server startuje ---'
    return 'Startuju server'
}
function Send-Command($cmd) {
    if (-not (Is-Running)) { return 'Server neběží (nebo nebyl spuštěn z panelu)' }
    $cmd = ($cmd -replace '[\r\n]', ' ').Trim()
    $b = $Utf8.GetBytes($cmd + "`n")
    $S.proc.StandardInput.BaseStream.Write($b, 0, $b.Length)
    $S.proc.StandardInput.BaseStream.Flush()
    Add-Log "> $cmd"
    return "Odesláno: $cmd"
}
function Stop-Server {
    if (-not (Is-Running)) { return 'Server neběží' }
    [void](Send-Command 'quit')
    $S.stopAt = [DateTime]::UtcNow.AddSeconds(15)
    return 'Vypínám server'
}

function Update-State {
    foreach ($k in 'out', 'err') {
        $n = 0
        while ($S[$k] -and $S[$k].IsCompleted -and $n -lt 300) {
            $line = $S[$k].Result; $n++
            if ($null -eq $line) { $S[$k] = $null; break }
            Add-Log $line
            $S[$k] = if ($k -eq 'out') { $S.proc.StandardOutput.ReadLineAsync() } else { $S.proc.StandardError.ReadLineAsync() }
        }
    }
    if ($S.stopAt -and (Is-Running) -and [DateTime]::UtcNow -gt $S.stopAt) { $S.proc.Kill() }
    if ($S.proc -and $S.proc.HasExited -and -not $S.out -and -not $S.err) {
        $S.proc = $null; $S.stopAt = $null; $S.running = @(); $S.players = 0; $S.cpu = 0; $script:PList = @()
        Add-Log '--- panel: server vypnuty ---'
        if ($S.restart) { $S.restart = $false; [void](Start-Server) }
    }
    $now = [DateTime]::UtcNow
    if ($S.infoT -and $S.infoT.IsCompleted) {
        if ($S.infoT.Status -eq 'RanToCompletion') { $S.running = @(($S.infoT.Result | ConvertFrom-Json).resources) }
        $S.infoT = $null
    }
    if ($S.playT -and $S.playT.IsCompleted) {
        if ($S.playT.Status -eq 'RanToCompletion') { $p = $S.playT.Result | ConvertFrom-Json; $script:PList = @($p | Where-Object { $_ } | ForEach-Object { @{ id = $_.id; name = $_.name; ping = $_.ping } }); $S.players = $script:PList.Count }
        $S.playT = $null
    }
    if ($now -ge $S.nextPoll) {
        $S.nextPoll = $now.AddSeconds(2)
        if (Is-Running) {
            $S.proc.Refresh()
            $used = $S.proc.TotalProcessorTime.TotalSeconds
            if ($S.lastCpu -gt 0) { $S.cpu = [Math]::Round(100 * ($used - $S.lastCpu) / ($now - $S.lastT).TotalSeconds / [Environment]::ProcessorCount, 1) }
            $S.lastCpu = $used; $S.lastT = $now
            if (-not $S.infoT) { $S.infoT = $Http.GetStringAsync('http://127.0.0.1:30120/info.json') }
            if (-not $S.playT) { $S.playT = $Http.GetStringAsync('http://127.0.0.1:30120/players.json') }
        }
    }
    if ($now -ge $W.next -and (Is-Running) -and -not $S.stopAt -and $S.running.Count -and ($now - $S.started).TotalSeconds -gt 25) {
        $W.next = $now.AddSeconds(3)
        Watch-Resources
    }
    if ($now -ge $E.next) {
        $E.next = $now.AddSeconds(2)
        try { Read-GameLog } catch { }
        Save-Errors
    }
    if ($now -ge $S.nextPc) {
        $S.nextPc = $now.AddSeconds(10)
        try { $os = Get-CimInstance Win32_OperatingSystem; $S.pcTotal = [Math]::Round($os.TotalVisibleMemorySize / 1MB, 1); $S.pcUsed = [Math]::Round(($os.TotalVisibleMemorySize - $os.FreePhysicalMemory) / 1MB, 1) } catch { }
    }
}

function Send-Response($ctx, $code, $type, [byte[]]$bytes) {
    $ctx.Response.StatusCode = $code
    $ctx.Response.ContentType = $type
    $ctx.Response.Headers.Add('Cache-Control', 'no-store')
    $ctx.Response.Headers.Add('X-Frame-Options', 'DENY')
    $ctx.Response.ContentLength64 = $bytes.Length
    $ctx.Response.OutputStream.Write($bytes, 0, $bytes.Length)
    $ctx.Response.Close()
}
function Send-Json($ctx, $obj, $code = 200) { Send-Response $ctx $code 'application/json; charset=utf-8' $Utf8.GetBytes((ConvertTo-Json $obj -Depth 5 -Compress)) }

function Invoke-Request($ctx) {
    $req = $ctx.Request
    $path = $req.Url.AbsolutePath
    # jen z tohoto PC nebo pres Tailscale
    if (-not (Test-Origin $req)) { Send-Json $ctx @{ error = 'host' } 403; return }
    # cizi web v prohlizeci nesmi nic posilat
    $origin = $req.Headers['Origin']
    if ($origin -and $origin -ne "http://$($req.UserHostName)") { Send-Json $ctx @{ error = 'origin' } 403; return }
    # nahravani souboru cte telo po kouscich, ne jako JSON
    if ($req.HttpMethod -eq 'POST' -and $path -eq '/api/upload') {
        if (-not (Get-Session $ctx) -or $req.Headers['X-Token'] -ne $Token) { Send-Json $ctx @{ error = 'token' } 403; return }
        Start-Upload $ctx; return
    }
    $body = $null
    if ($req.HttpMethod -eq 'POST') {
        if ($req.ContentLength64 -gt 5MB) { Send-Json $ctx @{ msg = 'Moc velký požadavek' } 413; return }
        $r = New-Object IO.StreamReader($req.InputStream, $Utf8)
        $body = $r.ReadToEnd() | ConvertFrom-Json
    }
    if ($req.HttpMethod -eq 'POST' -and $path -like '/auth/*') { Invoke-Auth $ctx $path $body; return }
    $session = Get-Session $ctx
    if ($path -eq '/') {
        if (-not $session) { $session = Resume-Session $ctx }
        if ($session) { $page = [IO.File]::ReadAllText([IO.Path]::Combine($PanelDir, 'index.html')).Replace('__TOKEN__', $Token) }
        else { $page = [IO.File]::ReadAllText([IO.Path]::Combine($PanelDir, 'login.html')).Replace('__DISCORD__', (Get-Access).discordApp) }
        Send-Response $ctx 200 'text/html; charset=utf-8' $Utf8.GetBytes($page); return
    }
    if ($path -eq '/manifest.json') {
        $m = '{"id":"/","name":"AXIS","short_name":"AXIS","start_url":"/","display":"standalone","display_override":["window-controls-overlay"],"background_color":"#141414","theme_color":"#141414","icons":[{"src":"/icon-192.png","sizes":"192x192","type":"image/png"},{"src":"/icon-512.png","sizes":"512x512","type":"image/png"}]}'
        Send-Response $ctx 200 'application/manifest+json' $Utf8.GetBytes($m); return
    }
    if ($path -match '^/icon-(192|512)\.png$') { Send-Response $ctx 200 'image/png' ([IO.File]::ReadAllBytes([IO.Path]::Combine($PanelDir, "icon-$($Matches[1]).png"))); return }
    if ($path -eq '/logo.png') { Send-Response $ctx 200 'image/png' ([IO.File]::ReadAllBytes([IO.Path]::Combine($PanelDir, 'icon-192.png'))); return }
    if (-not $session -or $req.Headers['X-Token'] -ne $Token) { Send-Json $ctx @{ error = 'token' } 403; return }
    if (Invoke-HostRoute $ctx $path $body $session) { return }
    switch ("$($req.HttpMethod) $path") {
        'GET /api/state' {
            $since = [int]$req.QueryString['since']
            $cut = [DateTime]::UtcNow.AddMinutes(-5)
            [void]$Hitches.RemoveAll([Predicate[DateTime]]{ param($d) $d -lt $cut })
            $ram = 0; if (Is-Running) { $ram = [Math]::Round($S.proc.WorkingSet64 / 1MB) }
            $dbRam = 0; Get-Process mariadbd -ErrorAction SilentlyContinue | ForEach-Object { $dbRam += [Math]::Round($_.WorkingSet64 / 1MB) }
            $up = 0; if (Is-Running) { $up = [int]([DateTime]::UtcNow - $S.started).TotalSeconds }
            $state = 'off'; if (Is-Running) { $state = if ($S.stopAt) { 'stopping' } elseif ($S.running.Count) { 'on' } else { 'starting' } }
            Send-Json $ctx @{ state = $state; cpu = $S.cpu; ram = $ram; dbRam = $dbRam; uptime = $up; players = $S.players; hitches = $Hitches.Count
                              pcTotal = $S.pcTotal; pcUsed = $S.pcUsed; ver = 2; f8Ver = $F8v.n; errVer = $E.ver; errCount = @($Errs.Values | Where-Object { $_.level -eq 'err' }).Count; running = @($S.running); auto = $W.auto; plist = @($script:PList)
                              log = @($Log | Where-Object { $_.i -gt $since }); seq = $script:Seq
                              requests = @(if ($session.local) { Get-Pending }) }
        }
        'GET /api/resources' { Send-Json $ctx @{ list = @(Get-Resources | ForEach-Object { @{ name = $_.name; cat = $_.cat; ver = $_.ver; author = $_.author; desc = $_.desc; miss = @($_.miss); warn = @($_.warn) } }) } }
        'GET /api/errors' { Send-Json $ctx @{ list = @($Errs.Values | ForEach-Object { @{ script = $_.script; msg = $_.msg; level = $_.level; src = $_.src; count = $_.count; time = $_.time; detail = @($_.detail) } }) } }
        'POST /api/errors' { $Errs.Clear(); $E.ver++; $E.last = $null; Send-Json $ctx @{ msg = 'Chyby vymazány' } }
        'GET /api/f8' { Send-Json $ctx @{ list = @($F8) } }
        'POST /api/f8' { $F8.Clear(); $F8v.n++; Send-Json $ctx @{ msg = 'F8 vymazáno' } }
        'POST /api/auto' {
            $W.auto = [bool]$body.on
            if ($W.auto) { [IO.File]::WriteAllText($SetFile, '1') } else { [IO.File]::Delete($SetFile) }
            Send-Json $ctx @{ msg = $(if ($W.auto) { 'Auto-restart po uložení zapnutý' } else { 'Auto-restart vypnutý' }) }
        }
        'POST /api/open' {
            if (-not [Net.IPAddress]::IsLoopback($req.RemoteEndPoint.Address)) { Send-Json $ctx @{ msg = 'Složku nejde otevřít odsud. Na to je záložka Soubory' }; return }
            $r = Get-Resources | Where-Object { $_.name -eq $body.name } | Select-Object -First 1
            if ($r) { Start-Process explorer.exe -ArgumentList "`"$($r.path)`"" }
            Send-Json $ctx @{ msg = $(if ($r) { 'Otvírám složku' } else { 'Nenalezeno' }) }
        }
        'POST /api/power' {
            $msg = switch ($body.action) {
                'start'   { Start-Server }
                'stop'    { $S.restart = $false; Stop-Server }
                'restart' { if (Is-Running) { $S.restart = $true; Stop-Server } else { Start-Server } }
                'exit'    { if ($session.local) { $S.exit = $true; 'Panel se zavírá' } else { 'Panel může ukončit jen hostitel' } }
                default   { 'Neznámá akce' }
            }
            Send-Json $ctx @{ msg = "$msg" }
        }
        'POST /api/res' {
            if ($body.name -notmatch '^[\w\-\.]+$') { Send-Json $ctx @{ msg = 'Špatný název' } 400; return }
            $msg = switch ($body.action) {
                'start'   { [void](Send-Command 'refresh'); Send-Command "ensure $($body.name)" }
                'restart' { [void](Send-Command 'refresh'); Send-Command "restart $($body.name)" }
                'stop'    { Send-Command "stop $($body.name)" }
                default   { 'Neznámá akce' }
            }
            Send-Json $ctx @{ msg = "$msg" }
        }
        'POST /api/cmd' { Send-Json $ctx @{ msg = "$(Send-Command $body.cmd)" } }
        'GET /api/cfg'  { Send-Json $ctx @{ text = [IO.File]::ReadAllText($Cfg) } }
        'POST /api/cfg' {
            if ([string]::IsNullOrWhiteSpace($body.text)) { Send-Json $ctx @{ msg = 'Prázdný soubor neuložím' } 400; return }
            [IO.File]::Copy($Cfg, "$Cfg.bak", $true)
            [IO.File]::WriteAllText($Cfg, $body.text, $Utf8)
            Send-Json $ctx @{ msg = 'Uloženo (záloha je server.cfg.bak). Projeví se po restartu serveru.' }
        }
        default { Send-Json $ctx @{ error = 'nenalezeno' } 404 }
    }
}

# panel jako samostatne okno v Cometu (bez adresniho radku) + zastupce na plose
function Find-Browser {
    $paths = @(Get-Process comet -ErrorAction SilentlyContinue | ForEach-Object { try { $_.Path } catch { } })
    $paths += "$env:LOCALAPPDATA\Perplexity\Comet\Application\comet.exe", "$env:ProgramFiles\Perplexity\Comet\Application\comet.exe", "${env:ProgramFiles(x86)}\Perplexity\Comet\Application\comet.exe"
    foreach ($k in 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\comet.exe', 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\comet.exe') {
        try { $paths += (Get-ItemProperty -Path $k -ErrorAction Stop).'(default)' } catch { }
    }
    return $paths | Where-Object { $_ -and [IO.File]::Exists($_) } | Select-Object -First 1
}
function Open-Window {
    # kdyz uz okno panelu je, jen ho vytahnout dopredu
    try { $w = New-Object -ComObject WScript.Shell; if ($w.AppActivate('AXIS panel') -or $w.AppActivate('AXIS - AXIS panel')) { return } } catch { }
    $url = "http://127.0.0.1:$Port/"
    # vlastni okno bez horni listy (kdyz to nejde, window.ps1 otevre prohlizec)
    $env:AXIS_WIN = [IO.Path]::Combine($PanelDir, 'window.ps1')
    $env:AXIS_URL = $url
    $env:AXIS_ICO = [IO.Path]::Combine($PanelDir, 'axis_app.ico')
    $env:AXIS_BROWSER = "$(Find-Browser)"
    Start-Process conhost.exe -ArgumentList '--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "& ([ScriptBlock]::Create([IO.File]::ReadAllText($env:AXIS_WIN))) -Url $env:AXIS_URL -Icon $env:AXIS_ICO -Browser $env:AXIS_BROWSER"'
}
if (-not $NoBrowser) {
    try {
        # zastupce spousti panel rovnou bez cerneho okna
        $sc = (New-Object -ComObject WScript.Shell).CreateShortcut([IO.Path]::Combine([Environment]::GetFolderPath('Desktop'), 'AXIS panel.lnk'))
        $sc.TargetPath = "$env:SystemRoot\System32\conhost.exe"
        $sc.Arguments = "--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$PanelDir\start.ps1`""
        $sc.WorkingDirectory = $PanelDir
        $sc.IconLocation = [IO.Path]::Combine($PanelDir, 'axis_app.ico')
        $sc.Save()
    } catch { }
}

function New-Listener {
    # "+" = i pres Tailscale (povoleni prida instalace); bez nej jen z tohoto PC
    try { $l = New-Object Net.HttpListener; $l.Prefixes.Add("http://+:$Port/"); $l.Start(); return $l } catch { }
    $l = New-Object Net.HttpListener
    $l.Prefixes.Add("http://127.0.0.1:$Port/")
    $l.Prefixes.Add("http://localhost:$Port/")
    $l.Start()
    return $l
}
$listener = $null
try { $listener = New-Listener } catch { }
if (-not $listener) { if (-not $NoBrowser) { Open-Window }; return }
if (-not $NoBrowser) { Open-Window; try { [void](Start-Server) } catch { Add-Log "panel: $($_.Exception.Message)" } }
$next = $listener.GetContextAsync()
try {
    while (-not $S.exit) {
        try { Update-State } catch { Add-Log "panel chyba: $($_.Exception.Message)" }
        try { Complete-Uploads } catch { Add-Log "panel chyba: $($_.Exception.Message)" }
        if ($next.Wait($(if ($Uploads.Count) { 3 } else { 50 }))) {
            $ctx = $next.Result
            $next = $listener.GetContextAsync()
            try { Invoke-Request $ctx } catch { try { Send-Json $ctx @{ msg = "Chyba: $($_.Exception.Message)" } 500 } catch { } }
        }
    }
} finally {
    if (Is-Running) { [void](Send-Command 'quit'); if (-not $S.proc.WaitForExit(10000)) { $S.proc.Kill() } }
    if ($S.db -and -not $S.db.HasExited) {
        & ([IO.Path]::Combine($Root, 'mariadb', 'bin', 'mariadb-admin.exe')) -h127.0.0.1 -P3307 -uroot shutdown 2>$null
    }
    $listener.Stop()
}

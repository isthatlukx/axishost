# AXIS Host: pristup do panelu, soubory, databaze a kdo smi na server
# Hesla nejsou. Hostitel (tento PC) je prihlaseny sam. Kdokoli dalsi musi byt potvrzeny hostitelem,
# mit kod ze hry (CFX) nebo se prihlasit pres Discord. Zarizeni si panel pak pamatuje.
$DevFile = [IO.Path]::Combine($Root, 'devices.json')
$AccessFile = [IO.Path]::Combine($Root, 'access.json')
$Sessions = @{}
$Fails = @{}
$Codes = @{}
$Requests = [ordered]@{}
$Uploads = New-Object Collections.Generic.List[object]

function Read-Json($file, $default) {
    if (-not [IO.File]::Exists($file)) { return $default }
    return ([IO.File]::ReadAllText($file) | ConvertFrom-Json)
}
function New-Random($n) {
    $b = New-Object byte[] $n
    $r = [Security.Cryptography.RandomNumberGenerator]::Create()
    $r.GetBytes($b); $r.Dispose()
    return ([BitConverter]::ToString($b) -replace '-', '').ToLower()
}
function Get-Sha($text) {
    $h = [Security.Cryptography.SHA256]::Create()
    $x = [Convert]::ToBase64String($h.ComputeHash($Utf8.GetBytes([string]$text))); $h.Dispose()
    return $x
}
# Discord ID, fivem:123, license:..., steam:... -> jeden tvar "druh:hodnota", jinak nic
function Get-Ident($v) {
    $v = "$v".Trim().ToLower()
    if ($v -match '^\d{15,21}$') { return "discord:$v" }
    if ($v -match '^(discord:\d{15,21}|fivem:\d{1,12}|license2?:[0-9a-f]{40}|steam:[0-9a-f]{15,17})$') { return $v }
    return $null
}
function Get-Name($v) {
    $n = ("$v" -replace '[^\p{L}\p{Nd} _\.\-]', '').Trim()
    if ($n.Length -gt 24) { $n = $n.Substring(0, 24) }
    return $n
}

# ---- zapamatovana zarizeni ----
function Get-Devices { return @((Read-Json $DevFile ([pscustomobject]@{ list = @() })).list | Where-Object { $_ }) }
function Save-Devices($list) { [IO.File]::WriteAllText($DevFile, (ConvertTo-Json ([pscustomobject]@{ list = @($list) }) -Depth 4), $Utf8) }

function Test-Tailnet([string]$ip) {
    # pristup jen z tohoto PC nebo pres Tailscale (100.64.0.0/10)
    if ($ip -match '^100\.(\d+)\.\d+\.\d+$') { return ([int]$Matches[1] -ge 64 -and [int]$Matches[1] -le 127) }
    return $false
}
function Test-Local($req) { return [Net.IPAddress]::IsLoopback($req.RemoteEndPoint.Address) }
function Test-Origin($req) {
    $hostName = $req.Url.Host
    if (Test-Local $req) { return ($hostName -eq '127.0.0.1' -or $hostName -eq 'localhost') }
    return ((Test-Tailnet "$($req.RemoteEndPoint.Address)") -and (Test-Tailnet $hostName))
}

function New-Session($ctx, $name, $local, $device) {
    $id = New-Random 24
    $Sessions[$id] = @{ name = $name; local = [bool]$local; device = "$device"; until = [DateTime]::UtcNow.AddDays(7) }
    $ctx.Response.AppendHeader('Set-Cookie', "axis=$id; Path=/; HttpOnly; SameSite=Strict; Max-Age=604800")
    return $Sessions[$id]
}
function Add-Device($ctx, $name, $ids) {
    $token = New-Random 24
    $hash = Get-Sha $token
    Save-Devices (@(Get-Devices) + [pscustomobject]@{ id = (New-Random 4); name = $name; hash = $hash; ids = @($ids | Where-Object { $_ }); added = (Get-Date -Format 'd.M.yyyy HH:mm') })
    [void](New-Session $ctx $name $false $hash)
    $ctx.Response.AppendHeader('Set-Cookie', "axisdev=$token; Path=/; HttpOnly; SameSite=Strict; Max-Age=31536000")
}
function Get-Session($ctx) {
    $c = $ctx.Request.Cookies['axis']
    if ($c) { $s = $Sessions[$c.Value]; if ($s -and $s.until -gt [DateTime]::UtcNow) { return $s } }
    return $null
}
# nova session pro hostitele nebo zname zarizeni
function Resume-Session($ctx) {
    if (Test-Local $ctx.Request) { return (New-Session $ctx 'Hostitel' $true '') }
    $c = $ctx.Request.Cookies['axisdev']
    if (-not $c) { return $null }
    $hash = Get-Sha $c.Value
    $d = Get-Devices | Where-Object { $_.hash -eq $hash } | Select-Object -First 1
    if (-not $d) { return $null }
    return (New-Session $ctx $d.name $false $hash)
}
function Remove-Device($hash) {
    Save-Devices @(Get-Devices | Where-Object { $_.hash -ne $hash })
    foreach ($k in @($Sessions.Keys)) { if ($Sessions[$k].device -eq $hash) { $Sessions.Remove($k) } }
}

# radek z konzole serveru s jednorazovym kodem ze hry. $true = je to nas radek (do logu nepatri)
function Get-PanelKey {
    $f = [IO.Path]::Combine($Root, 'panelkey.txt')
    if (-not [IO.File]::Exists($f)) { [IO.File]::WriteAllText($f, (New-Random 16)) }
    return [IO.File]::ReadAllText($f).Trim()
}
function Add-LoginLine($line) {
    if ($line -notmatch '^\[\s*script:axis_panel\]\s*AXISLOGIN (\S+) ([A-Z0-9]{8}) (\S+) (.*)$') { return $false }
    if ($Matches[1] -ne (Get-PanelKey)) { return $true }
    $Codes[$Matches[2]] = @{ ids = @($Matches[3] -split ','); name = $Matches[4].Trim(); until = [DateTime]::UtcNow.AddMinutes(5) }
    return $true
}

function Add-Fail($from) {
    $f = $Fails[$from]
    if (-not $f -or $f.until -lt [DateTime]::UtcNow) { $f = @{ n = 0; until = [DateTime]::UtcNow } }
    $f.n++; $f.until = [DateTime]::UtcNow.AddMinutes(5)
    $Fails[$from] = $f
}
function Clear-Requests {
    foreach ($k in @($Requests.Keys)) { if ($Requests[$k].until -lt [DateTime]::UtcNow) { $Requests.Remove($k) } }
}
function Get-Pending {
    Clear-Requests
    return @($Requests.Keys | Where-Object { $Requests[$_].state -eq 'wait' } | ForEach-Object { @{ match = $Requests[$_].match; name = $Requests[$_].name; ip = $Requests[$_].ip } })
}
# Discord: token musi byt vydany pro nasi aplikaci a ucet musi byt mezi adminy
function Get-DiscordUser($token) {
    $api = $(if ($env:AXIS_DISCORD_API) { $env:AXIS_DISCORD_API } else { 'https://discord.com/api' })
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $client = New-Object Net.Http.HttpClient
    $client.Timeout = [TimeSpan]::FromSeconds(8)
    $m = New-Object Net.Http.HttpRequestMessage([Net.Http.HttpMethod]::Get, "$api/oauth2/@me")
    $m.Headers.Authorization = New-Object Net.Http.Headers.AuthenticationHeaderValue('Bearer', $token)
    $t = $client.SendAsync($m)
    if (-not $t.Wait(8000)) { return $null }
    if (-not $t.Result.IsSuccessStatusCode) { return $null }
    return ($t.Result.Content.ReadAsStringAsync().Result | ConvertFrom-Json)
}

# prihlaseni (bez session)
function Invoke-Auth($ctx, $path, $body) {
    $from = "$($ctx.Request.RemoteEndPoint.Address)"
    $f = $Fails[$from]
    if ($f -and $f.n -ge 8 -and $f.until -gt [DateTime]::UtcNow) { Send-Json $ctx @{ error = 'Moc pokusů, zkus to za 5 minut' } 429; return }
    switch ($path) {
        '/auth/request' {
            $name = Get-Name $body.name
            if (-not $name) { Send-Json $ctx @{ error = 'Napiš svoje jméno' } 400; return }
            Clear-Requests
            # z jedne adresy ceka vzdy jen jedna zadost
            foreach ($k in @($Requests.Keys)) { if ($Requests[$k].ip -eq $from) { $Requests.Remove($k) } }
            if ($Requests.Count -ge 10) { Send-Json $ctx @{ error = 'Moc žádostí, zkus to za chvíli' } 429; return }
            $rid = New-Random 24
            $match = "$([Convert]::ToInt32((New-Random 2), 16) % 9000 + 1000)"
            $Requests[$rid] = @{ name = $name; ip = $from; match = $match; state = 'wait'; until = [DateTime]::UtcNow.AddMinutes(5) }
            Send-Json $ctx @{ rid = $rid; match = $match }
        }
        '/auth/poll' {
            Clear-Requests
            $rid = "$($body.rid)"
            $r = $(if ($rid) { $Requests[$rid] })
            if (-not $r) { Send-Json $ctx @{ state = 'gone' }; return }
            if ($r.state -eq 'ok') { $Requests.Remove($rid); Add-Device $ctx $r.name @() }
            elseif ($r.state -eq 'no') { $Requests.Remove($rid) }
            Send-Json $ctx @{ state = $r.state }
        }
        '/auth/code' {
            $code = ("$($body.code)" -replace '[^A-Za-z0-9]', '').ToUpper()
            $c = $(if ($code) { $Codes[$code] })
            # kod plati jen pro toho, kdo je v seznamu adminu i ted
            $admins = (Get-Access).admins
            if (-not $c -or $c.until -lt [DateTime]::UtcNow -or -not @($c.ids | Where-Object { $admins -contains $_ }).Count) { Add-Fail $from; Send-Json $ctx @{ error = 'Kód neplatí. Napiš ve hře znovu: panel' } 401; return }
            $Codes.Remove($code)
            $Fails.Remove($from)
            Add-Device $ctx $c.name $c.ids
            Send-Json $ctx @{ ok = $true }
        }
        '/auth/discord' {
            $x = Get-Access
            $token = "$($body.token)"
            $me = $null
            if ($x.discordApp -and $token -match '^[\w\.\-]{10,200}$') { try { $me = Get-DiscordUser $token } catch { } }
            if (-not $me -or "$($me.application.id)" -ne $x.discordApp) { Add-Fail $from; Send-Json $ctx @{ error = 'Přihlášení přes Discord se nepovedlo' } 401; return }
            $ident = "discord:$($me.user.id)"
            if ($x.admins -notcontains $ident) { Add-Fail $from; Send-Json $ctx @{ error = "Discord $($me.user.username) zatím nemá přístup. Hostitel tě musí přidat mezi adminy: $($me.user.id)" } 403; return }
            Add-Device $ctx (Get-Name $me.user.username) @($ident)
            Send-Json $ctx @{ ok = $true }
        }
        default { Send-Json $ctx @{ error = 'Neznámá akce' } 404 }
    }
}

# ---- soubory: jen uvnitr slozky se skripty ----
function Resolve-Safe($rel) {
    $base = [IO.Path]::GetFullPath($Src).TrimEnd('\', '/')
    $full = [IO.Path]::GetFullPath([IO.Path]::Combine($base, "$rel".Replace('\', '/').TrimStart('/'))).TrimEnd('\', '/')
    if ($full -ne $base -and -not $full.StartsWith($base + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) { throw 'Mimo složku se skripty' }
    return $full
}
function Get-Files($rel) {
    $dir = Resolve-Safe $rel
    $list = @()
    foreach ($d in [IO.Directory]::GetDirectories($dir)) { $list += @{ name = [IO.Path]::GetFileName($d); dir = $true; size = 0; time = [IO.Directory]::GetLastWriteTime($d).ToString('d.M.yyyy HH:mm'); stamp = [IO.Directory]::GetLastWriteTimeUtc($d).Ticks / 10000000 } }
    foreach ($f in [IO.Directory]::GetFiles($dir)) { $i = New-Object IO.FileInfo($f); $list += @{ name = $i.Name; dir = $false; size = $i.Length; time = $i.LastWriteTime.ToString('d.M.yyyy HH:mm'); stamp = $i.LastWriteTimeUtc.Ticks / 10000000 } }
    return $list
}
# ve kterem resource slozka lezi (nejblizsi slozka s manifestem)
function Get-ResourceOf($rel) {
    $base = Resolve-Safe ''
    $d = Resolve-Safe $rel
    while ($d.Length -gt $base.Length) {
        if ([IO.File]::Exists([IO.Path]::Combine($d, 'fxmanifest.lua')) -or [IO.File]::Exists([IO.Path]::Combine($d, '__resource.lua'))) { return [IO.Path]::GetFileName($d) }
        $d = [IO.Path]::GetDirectoryName($d)
    }
    return ''
}
# nahravani: binarne, bez base64, a panel pritom dal bezi
function Start-Upload($ctx) {
    $to = Resolve-Safe $ctx.Request.QueryString['p']
    if ($to -eq (Resolve-Safe '') -or [IO.Directory]::Exists($to)) { Send-Json $ctx @{ msg = 'Špatný název souboru' } 400; return }
    if ($ctx.Request.ContentLength64 -lt 0 -or $ctx.Request.ContentLength64 -gt 1GB) { Send-Json $ctx @{ msg = 'Soubor je větší než 1 GB' } 413; return }
    $tmpDir = [IO.Path]::Combine($Root, 'upload-tmp')
    [void][IO.Directory]::CreateDirectory($tmpDir)
    $tmp = [IO.Path]::Combine($tmpDir, (New-Random 8))
    $out = [IO.File]::Create($tmp)
    $Uploads.Add(@{ ctx = $ctx; out = $out; tmp = $tmp; to = $to; size = $ctx.Request.ContentLength64; task = $ctx.Request.InputStream.CopyToAsync($out) })
}
function Complete-Uploads {
    for ($i = $Uploads.Count - 1; $i -ge 0; $i--) {
        $u = $Uploads[$i]
        if (-not $u.task.IsCompleted) { continue }
        $Uploads.RemoveAt($i)
        try {
            $len = $u.out.Length; $u.out.Dispose()
            if ($u.task.IsFaulted -or $len -ne $u.size) { throw 'Přenos se přerušil' }
            [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($u.to))
            if ([IO.File]::Exists($u.to)) { [IO.File]::Delete($u.to) }
            [IO.File]::Move($u.tmp, $u.to)
            Send-Json $u.ctx @{ ok = $true }
        } catch {
            try { if ([IO.File]::Exists($u.tmp)) { [IO.File]::Delete($u.tmp) }; Send-Json $u.ctx @{ msg = "Chyba: $($_.Exception.Message)" } 500 } catch { }
        }
    }
}

function Invoke-FileAction($body) {
    $p = Resolve-Safe $body.p
    if ($p -eq (Resolve-Safe '')) { throw 'Vyber soubor nebo složku' }
    switch ($body.action) {
        'mkdir'  { [void][IO.Directory]::CreateDirectory($p); return 'Složka vytvořena' }
        'rename' {
            $to = Resolve-Safe $body.to
            if ([IO.File]::Exists($to) -or [IO.Directory]::Exists($to)) { throw 'Cíl už existuje' }
            if ([IO.Directory]::Exists($p)) { [IO.Directory]::Move($p, $to) } else { [IO.File]::Move($p, $to) }
            return 'Přejmenováno'
        }
        'delete' {
            # nic se nemaze natrvalo, jde to do kose
            $bin = [IO.Path]::Combine($Root, 'trash', "$(Get-Date -Format yyyyMMdd-HHmmss)-$(New-Random 3)")
            [void][IO.Directory]::CreateDirectory($bin)
            $to = [IO.Path]::Combine($bin, [IO.Path]::GetFileName($p))
            if ([IO.Directory]::Exists($p)) { [IO.Directory]::Move($p, $to) } else { [IO.File]::Move($p, $to) }
            return 'Přesunuto do koše (runtime/trash)'
        }
        default { throw 'Neznámá akce' }
    }
}

# ---- databaze pres mariadb klienta ----
function Invoke-Db($sql) {
    $i = New-Object Diagnostics.ProcessStartInfo
    $i.FileName = $(if ($env:AXIS_DBCLIENT) { $env:AXIS_DBCLIENT } else { [IO.Path]::Combine($Root, 'mariadb', 'bin', 'mariadb.exe') })
    $i.Arguments = '-h127.0.0.1 -P3307 -uroot -B --column-names --default-character-set=utf8mb4 --select-limit=500 axis'
    $i.UseShellExecute = $false; $i.CreateNoWindow = $true
    $i.RedirectStandardInput = $true; $i.RedirectStandardOutput = $true; $i.RedirectStandardError = $true
    $i.StandardOutputEncoding = $Utf8; $i.StandardErrorEncoding = $Utf8
    $p = [Diagnostics.Process]::Start($i)
    $out = $p.StandardOutput.ReadToEndAsync(); $err = $p.StandardError.ReadToEndAsync()
    $b = $Utf8.GetBytes("$sql;`n")
    $p.StandardInput.BaseStream.Write($b, 0, $b.Length); $p.StandardInput.Close()
    if (-not $p.WaitForExit(15000)) { $p.Kill(); throw 'Databáze neodpovídá' }
    if ($p.ExitCode -ne 0) { throw $err.Result.Trim() }
    $lines = @($out.Result -split "`n" | ForEach-Object { $_.TrimEnd("`r") } | Where-Object { $_ -ne '' })
    $rows = New-Object Collections.Generic.List[object]
    for ($n = 1; $n -lt $lines.Count; $n++) { $rows.Add([string[]]@($lines[$n] -split "`t" | ForEach-Object { [regex]::Replace($_, '\\(.)', [Text.RegularExpressions.MatchEvaluator]{ param($m) switch -CaseSensitive ($m.Groups[1].Value) { 't' { "`t" } 'n' { "`n" } '0' { '' } default { $m.Groups[1].Value } } }) })) }
    $cols = @(); if ($lines.Count) { $cols = @($lines[0] -split "`t") }
    return @{ cols = $cols; rows = $rows.ToArray() }
}
function Get-SqlName($n) { if ($n -notmatch '^[\w\$]+$') { throw 'Špatný název' }; return "``$n``" }
function Get-SqlValue($v) {
    if ($null -eq $v) { return 'NULL' }
    $hex = ([BitConverter]::ToString($Utf8.GetBytes([string]$v)) -replace '-', '')
    return "CONVERT(X'$hex' USING utf8mb4)"
}
function Get-Table($t, $page) {
    $name = Get-SqlName $t
    $r = Invoke-Db "SELECT * FROM $name LIMIT 100 OFFSET $([Math]::Max(0, [int]$page) * 100)"
    $k = Invoke-Db "SHOW KEYS FROM $name WHERE Key_name = 'PRIMARY'"
    $at = [Array]::IndexOf([string[]]$k.cols, 'Column_name')
    $r.keys = @($k.rows | ForEach-Object { $_[$at] })
    return $r
}
function Set-Cell($body) {
    $where = @($body.key.PSObject.Properties | ForEach-Object { "$(Get-SqlName $_.Name) = $(Get-SqlValue $_.Value)" })
    if (-not $where.Count) { throw 'Tabulka nemá primární klíč, použij SQL' }
    [void](Invoke-Db "UPDATE $(Get-SqlName $body.table) SET $(Get-SqlName $body.col) = $(Get-SqlValue $body.value) WHERE $($where -join ' AND ') LIMIT 1")
}

# ---- kdo smi na server ----
function Get-Access {
    $x = Read-Json $AccessFile ([pscustomobject]@{ mode = 'dev'; note = ''; admins = @(); allow = @(); discordApp = '' })
    $title = "$($x.title)"; if (-not $title) { $title = 'FiveM Server' }
    return @{ title = $title; mode = "$($x.mode)"; note = "$($x.note)"; admins = @($x.admins | ForEach-Object { Get-Ident $_ } | Where-Object { $_ }); allow = @($x.allow | ForEach-Object { Get-Ident $_ } | Where-Object { $_ }); discordApp = "$($x.discordApp)" }
}
function Save-Access($body) {
    $mode = "$($body.mode)"
    if ('open', 'whitelist', 'dev' -notcontains $mode) { throw 'Neznámý režim' }
    $note = ("$($body.note)" -replace '["\r\n;\\]', '')
    if ($note.Length -gt 90) { $note = $note.Substring(0, 90) }
    $title = ("$($body.title)" -replace '["\r\n;\\]', '').Trim()
    if ($title.Length -gt 28) { $title = $title.Substring(0, 28) }
    if (-not $title) { $title = 'FiveM Server' }
    $admins = @($body.admins | ForEach-Object { Get-Ident $_ } | Where-Object { $_ } | Select-Object -Unique)
    $allow = @($body.allow | ForEach-Object { Get-Ident $_ } | Where-Object { $_ } | Select-Object -Unique)
    $old = @((Get-Access).admins)
    $app = "$($body.discordApp)".Trim()
    if ($app -and $app -notmatch '^\d{15,21}$') { throw 'Discord Client ID je jen číslo' }
    [IO.File]::WriteAllText($AccessFile, (ConvertTo-Json ([pscustomobject]@{ title = $title; mode = $mode; note = $note; admins = $admins; allow = $allow; discordApp = $app }) -Depth 3), $Utf8)
    Write-AccessCfg
    # zarizeni prihlasene pres CFX/Discord, ktere uz nepatri adminovi, o pristup prijde
    foreach ($d in @(Get-Devices)) {
        $ids = @($d.ids | Where-Object { $_ })
        if ($ids.Count -and -not @($ids | Where-Object { $admins -contains $_ }).Count) { Remove-Device $d.hash }
    }
    if (Is-Running) {
        [void](Send-Command "set axis_name `"$title`""); [void](Send-Command "set axis_mode `"$mode`""); [void](Send-Command "set axis_note `"$note`""); [void](Send-Command "set axis_allow `"$($allow -join ',')`"")
        foreach ($id in @($old | Where-Object { $admins -notcontains $_ })) { [void](Send-Command "remove_principal identifier.$id group.admin") }
        foreach ($id in $admins) { [void](Send-Command "add_principal identifier.$id group.admin") }
    }
    $bad = @(@($body.admins) + @($body.allow) | Where-Object { "$_".Trim() -and -not (Get-Ident $_) })
    if ($bad.Count) { return "Uloženo, ale tohle jsem nepoznal a vynechal: $($bad -join ', ')" }
    return 'Uloženo'
}
function Write-AccessCfg {
    $x = Get-Access
    $lines = @("set axis_name `"$($x.title)`"", "sets sv_projectName `"$($x.title)`"", "set axis_mode `"$($x.mode)`"", "set axis_note `"$($x.note)`"", "set axis_allow `"$($x.allow -join ',')`"")
    $lines += @($x.admins | ForEach-Object { "add_principal identifier.$_ group.admin" })
    # prihlasovaci prikaz "panel" do panelu
    $from = [IO.Path]::Combine([IO.Path]::GetDirectoryName($PanelDir), 'template', 'axis_panel')
    if ([IO.Directory]::Exists($from)) {
        $to = [IO.Path]::Combine($Res, '[dev]', 'axis_panel')
        [void][IO.Directory]::CreateDirectory($to)
        foreach ($f in [IO.Directory]::GetFiles($from)) { [IO.File]::Copy($f, [IO.Path]::Combine($to, [IO.Path]::GetFileName($f)), $true) }
        $lines += "set axis_panel_key `"$(Get-PanelKey)`""
        $lines += 'ensure axis_panel'
    }
    [IO.File]::WriteAllLines([IO.Path]::Combine($Data, 'access.cfg'), [string[]]$lines)
}

# vrati $true, kdyz pozadavek obslouzil
function Invoke-HostRoute($ctx, $path, $body, $session) {
    $req = $ctx.Request
    switch ("$($req.HttpMethod) $path") {
        'GET /api/files'  { Send-Json $ctx @{ list = @(Get-Files $req.QueryString['p']); res = (Get-ResourceOf $req.QueryString['p']) } }
        'GET /api/raw'    {
            $f = Resolve-Safe $req.QueryString['p']
            if ((New-Object IO.FileInfo($f)).Length -gt 200MB) { Send-Json $ctx @{ msg = 'Na stažení je moc velký' } 400; return $true }
            Send-Response $ctx 200 'application/octet-stream' ([IO.File]::ReadAllBytes($f))
        }
        'GET /api/file'   {
            $f = Resolve-Safe $req.QueryString['p']
            if ((New-Object IO.FileInfo($f)).Length -gt 1MB) { Send-Json $ctx @{ msg = 'Soubor je moc velký na úpravu' } 400; return $true }
            Send-Json $ctx @{ text = [IO.File]::ReadAllText($f) }
        }
        'POST /api/file'  { [IO.File]::WriteAllText((Resolve-Safe $body.p), [string]$body.text, $Utf8); Send-Json $ctx @{ msg = 'Uloženo' } }
        'POST /api/fs'    { Send-Json $ctx @{ msg = "$(Invoke-FileAction $body)" } }
        'GET /api/db'     { Send-Json $ctx @{ tables = @((Invoke-Db 'SHOW TABLES').rows | ForEach-Object { $_[0] }) } }
        'GET /api/db/table' { Send-Json $ctx (Get-Table $req.QueryString['t'] $req.QueryString['page']) }
        'POST /api/db/cell' { Set-Cell $body; Send-Json $ctx @{ msg = 'Uloženo' } }
        'POST /api/db/sql'  { Send-Json $ctx (Invoke-Db ([string]$body.sql)) }
        'GET /api/access' {
            $x = Get-Access
            $x.host = $session.local
            $x.devices = @(Get-Devices | ForEach-Object { @{ id = $_.id; name = $_.name; added = $_.added; how = $(if (@($_.ids | Where-Object { $_ }).Count) { @($_.ids)[0] } else { 'potvrdil hostitel' }) } })
            Send-Json $ctx $x
        }
        'POST /api/access' { Send-Json $ctx @{ msg = "$(Save-Access $body)" } }
        'POST /api/requests' {
            # o tom, kdo smi do panelu, rozhoduje jen hostitel
            if (-not $session.local) { Send-Json $ctx @{ msg = 'Tohle může jen hostitel' } 403; return $true }
            Clear-Requests
            $r = $Requests.Values | Where-Object { $_.match -eq "$($body.match)" -and $_.state -eq 'wait' } | Select-Object -First 1
            if (-not $r) { Send-Json $ctx @{ msg = 'Žádost už neplatí' } 400; return $true }
            $r.state = $(if ($body.allow -eq $true) { 'ok' } else { 'no' })
            Send-Json $ctx @{ msg = $(if ($r.state -eq 'ok') { "$($r.name) má přístup" } else { 'Zamítnuto' }) }
        }
        'POST /api/devices/delete' {
            if (-not $session.local) { Send-Json $ctx @{ msg = 'Tohle může jen hostitel' } 403; return $true }
            $d = Get-Devices | Where-Object { $_.id -eq "$($body.id)" } | Select-Object -First 1
            if ($d) { Remove-Device $d.hash }
            Send-Json $ctx @{ msg = 'Přístup odebrán' }
        }
        default { return $false }
    }
    return $true
}

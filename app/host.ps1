# AXIS Host: ucty, soubory, databaze a pristup na server
$AccFile = [IO.Path]::Combine($Root, 'accounts.json')
$AccessFile = [IO.Path]::Combine($Root, 'access.json')
$Sessions = @{}
$Fails = @{}
$Codes = @{}

# Discord ID, fivem:123, license:..., steam:... -> jeden tvar "druh:hodnota", jinak nic
function Get-Ident($v) {
    $v = "$v".Trim().ToLower()
    if ($v -match '^\d{15,21}$') { return "discord:$v" }
    if ($v -match '^(discord:\d{15,21}|fivem:\d{1,12}|license2?:[0-9a-f]{40}|steam:[0-9a-f]{15,17})$') { return $v }
    return $null
}
function Get-PanelKey {
    $f = [IO.Path]::Combine($Root, 'panelkey.txt')
    if (-not [IO.File]::Exists($f)) { [IO.File]::WriteAllText($f, (New-Random 16)) }
    return [IO.File]::ReadAllText($f).Trim()
}
# radek z konzole serveru s jednorazovym kodem ze hry. $true = je to nas radek (do logu nepatri)
function Add-LoginLine($line) {
    if ($line -notmatch '^\[\s*script:axis_panel\]\s*AXISLOGIN (\S+) ([A-Z0-9]{8}) (\S+) (.*)$') { return $false }
    if ($Matches[1] -ne (Get-PanelKey)) { return $true }
    $Codes[$Matches[2]] = @{ ids = @($Matches[3] -split ','); name = $Matches[4].Trim(); until = [DateTime]::UtcNow.AddMinutes(5) }
    return $true
}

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
function Get-Hash($pass, $salt) {
    $k = New-Object Security.Cryptography.Rfc2898DeriveBytes -ArgumentList $pass, ([Text.Encoding]::UTF8.GetBytes($salt)), 100000, ([Security.Cryptography.HashAlgorithmName]::SHA256)
    return [Convert]::ToBase64String($k.GetBytes(32))
}
function Get-Accounts {
    $a = Read-Json $AccFile $null
    if (-not $a) { $a = [pscustomobject]@{ invite = (New-Random 6); users = @() }; Save-Accounts $a }
    return $a
}
function Save-Accounts($a) { [IO.File]::WriteAllText($AccFile, (ConvertTo-Json ([pscustomobject]@{ invite = $a.invite; users = @($a.users) }) -Depth 4), $Utf8) }

# pristup jen z tohoto PC nebo pres Tailscale (100.64.0.0/10)
function Test-Tailnet([string]$ip) {
    if ($ip -match '^100\.(\d+)\.\d+\.\d+$') { return ([int]$Matches[1] -ge 64 -and [int]$Matches[1] -le 127) }
    return $false
}
function Test-Origin($req) {
    $from = $req.RemoteEndPoint.Address
    $hostName = $req.Url.Host
    if ([Net.IPAddress]::IsLoopback($from)) { return ($hostName -eq '127.0.0.1' -or $hostName -eq 'localhost') }
    return ((Test-Tailnet "$from") -and (Test-Tailnet $hostName))
}
function Get-Session($req) {
    $c = $req.Cookies['axis']
    if (-not $c) { return $null }
    $s = $Sessions[$c.Value]
    if ($s -and $s.until -gt [DateTime]::UtcNow) { return $s }
    return $null
}
function New-Session($ctx, $name, $ids) {
    $id = New-Random 24
    $Sessions[$id] = @{ name = $name; ids = @($ids | Where-Object { $_ }); until = [DateTime]::UtcNow.AddDays(7) }
    $ctx.Response.Headers.Add('Set-Cookie', "axis=$id; Path=/; HttpOnly; SameSite=Strict; Max-Age=604800")
}

# prihlaseni a registrace (bez session)
function Invoke-Auth($ctx, $path, $body) {
    $from = "$($ctx.Request.RemoteEndPoint.Address)"
    $local = [Net.IPAddress]::IsLoopback($ctx.Request.RemoteEndPoint.Address)
    $f = $Fails[$from]
    if ($f -and $f.n -ge 8 -and $f.until -gt [DateTime]::UtcNow) { Send-Json $ctx @{ error = 'Moc pokusů, zkus to za 5 minut' } 429; return }
    if ($path -eq '/auth/code') {
        $code = ("$($body.code)" -replace '[^A-Za-z0-9]', '').ToUpper()
        $c = $Codes[$code]
        # kod plati jen pro toho, kdo je v seznamu adminu i ted
        $admins = (Get-Access).admins
        if (-not $code -or -not $c -or $c.until -lt [DateTime]::UtcNow -or -not @($c.ids | Where-Object { $admins -contains $_ }).Count) { Add-Fail $from; Send-Json $ctx @{ error = 'Kód neplatí. Napiš ve hře znovu: panel' } 401; return }
        $Codes.Remove($code)
        $Fails.Remove($from)
        New-Session $ctx $c.name $c.ids
        Send-Json $ctx @{ ok = $true }
        return
    }
    $a = Get-Accounts
    $name = "$($body.name)".Trim()
    $pass = "$($body.pass)"
    $u = @($a.users) | Where-Object { $_.name -eq $name } | Select-Object -First 1
    if ($path -eq '/auth/register') {
        $first = @($a.users).Count -eq 0
        $err = $null
        if ($first -and -not $local) { $err = 'Prvni ucet musi vytvorit ten, kdo hostuje' }
        elseif (-not $first -and -not $local -and "$($body.invite)".Trim() -ne $a.invite) { $err = 'Spatny zvaci kod (najdes ho u hostitele v zalozce Pristup)' }
        elseif ($name -notmatch '^[\w\-\. ]{3,24}$') { $err = 'Jmeno: 3 az 24 znaku' }
        elseif ($pass.Length -lt 8) { $err = 'Heslo: aspon 8 znaku' }
        elseif ($u) { $err = 'Tohle jmeno uz existuje' }
        if ($err) { Add-Fail $from; Send-Json $ctx @{ error = $err } 400; return }
        $salt = New-Random 16
        $a.users = @($a.users) + [pscustomobject]@{ name = $name; salt = $salt; hash = (Get-Hash $pass $salt) }
        # kazdy zvaci kod plati jednou
        $a.invite = New-Random 6
        Save-Accounts $a
    } elseif (-not $u -or (Get-Hash $pass $u.salt) -ne $u.hash) {
        Add-Fail $from; Send-Json $ctx @{ error = 'Špatné jméno nebo heslo' } 401; return
    }
    $Fails.Remove($from)
    New-Session $ctx $name
    Send-Json $ctx @{ ok = $true }
}
function Add-Fail($from) {
    $f = $Fails[$from]
    if (-not $f -or $f.until -lt [DateTime]::UtcNow) { $f = @{ n = 0; until = [DateTime]::UtcNow } }
    $f.n++; $f.until = [DateTime]::UtcNow.AddMinutes(5)
    $Fails[$from] = $f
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
    foreach ($d in [IO.Directory]::GetDirectories($dir)) { $list += @{ name = [IO.Path]::GetFileName($d); dir = $true; size = 0 } }
    foreach ($f in [IO.Directory]::GetFiles($dir)) { $list += @{ name = [IO.Path]::GetFileName($f); dir = $false; size = (New-Object IO.FileInfo($f)).Length } }
    return $list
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
    $x = Read-Json $AccessFile ([pscustomobject]@{ mode = 'dev'; note = ''; admins = @(); allow = @() })
    $title = "$($x.title)"; if (-not $title) { $title = 'FiveM Server' }
    return @{ title = $title; mode = "$($x.mode)"; note = "$($x.note)"; admins = @($x.admins | ForEach-Object { Get-Ident $_ } | Where-Object { $_ }); allow = @($x.allow | ForEach-Object { Get-Ident $_ } | Where-Object { $_ }) }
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
    [IO.File]::WriteAllText($AccessFile, (ConvertTo-Json ([pscustomobject]@{ title = $title; mode = $mode; note = $note; admins = $admins; allow = $allow }) -Depth 3), $Utf8)
    Write-AccessCfg
    # kdo uz neni admin, je z panelu odhlaseny
    foreach ($k in @($Sessions.Keys)) {
        $ids = @($Sessions[$k].ids)
        if ($ids.Count -and -not @($ids | Where-Object { $admins -contains $_ }).Count) { $Sessions.Remove($k) }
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
        'GET /api/files'  { Send-Json $ctx @{ list = @(Get-Files $req.QueryString['p']) } }
        'GET /api/file'   {
            $f = Resolve-Safe $req.QueryString['p']
            if ((New-Object IO.FileInfo($f)).Length -gt 1MB) { Send-Json $ctx @{ msg = 'Soubor je moc velký na úpravu' } 400; return $true }
            Send-Json $ctx @{ text = [IO.File]::ReadAllText($f) }
        }
        'POST /api/file'  { [IO.File]::WriteAllText((Resolve-Safe $body.p), [string]$body.text, $Utf8); Send-Json $ctx @{ msg = 'Uloženo' } }
        'POST /api/upload' {
            $f = Resolve-Safe $body.p
            [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($f))
            [IO.File]::WriteAllBytes($f, [Convert]::FromBase64String([string]$body.data))
            Send-Json $ctx @{ ok = $true }
        }
        'POST /api/fs'    { Send-Json $ctx @{ msg = "$(Invoke-FileAction $body)" } }
        'GET /api/db'     { Send-Json $ctx @{ tables = @((Invoke-Db 'SHOW TABLES').rows | ForEach-Object { $_[0] }) } }
        'GET /api/db/table' { Send-Json $ctx (Get-Table $req.QueryString['t'] $req.QueryString['page']) }
        'POST /api/db/cell' { Set-Cell $body; Send-Json $ctx @{ msg = 'Uloženo' } }
        'POST /api/db/sql'  { Send-Json $ctx (Invoke-Db ([string]$body.sql)) }
        'GET /api/access' {
            $a = Get-Accounts
            $x = Get-Access
            $x.invite = $a.invite; $x.users = @($a.users | ForEach-Object { $_.name }); $x.me = $session.name
            Send-Json $ctx $x
        }
        'POST /api/access' { Send-Json $ctx @{ msg = "$(Save-Access $body)" } }
        'POST /api/users/delete' {
            if ($body.name -eq $session.name) { Send-Json $ctx @{ msg = 'Sám sebe smazat nemůžeš' } 400; return $true }
            $a = Get-Accounts
            $a.users = @($a.users | Where-Object { $_.name -ne $body.name }); Save-Accounts $a
            foreach ($k in @($Sessions.Keys)) { if ($Sessions[$k].name -eq $body.name) { $Sessions.Remove($k) } }
            Send-Json $ctx @{ msg = 'Účet smazán' }
        }
        default { return $false }
    }
    return $true
}

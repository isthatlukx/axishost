# Prvni spusteni hostitele: stahne server z oficialnich zdroju a pripravi ho
param([string]$Base)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$Utf8 = New-Object Text.UTF8Encoding($false)
$Run = [IO.Path]::Combine($Base, 'runtime')
$Data = [IO.Path]::Combine($Run, 'server-data')
$Res = [IO.Path]::Combine($Data, 'resources')
$Axis = [IO.Path]::Combine($Res, '[axis]')
$Dl = [IO.Path]::Combine($Run, 'downloads')
foreach ($d in $Run, $Data, $Res, $Axis, $Dl, "$Run\logs") { [void][IO.Directory]::CreateDirectory($d) }

function Step($t) { Write-Host "`n> $t" -ForegroundColor Cyan }
function Get-File($url, $name) {
    $to = [IO.Path]::Combine($Dl, $name)
    Write-Host "  stahuju $url"
    Invoke-WebRequest -Uri $url -OutFile $to -UseBasicParsing
    return $to
}
function Expand-To($file, $dir) {
    [void][IO.Directory]::CreateDirectory($dir)
    & "$env:SystemRoot\System32\tar.exe" -xf $file -C $dir
    if ($LASTEXITCODE) { throw "Nejde rozbalit $file" }
}

if (-not [IO.File]::Exists("$Run\server\FXServer.exe")) {
    Step 'FXServer (doporucena verze)'
    $v = Invoke-RestMethod 'https://changelogs-live.fivem.net/api/changelog/versions/win32/server'
    $url = $v.recommended_download
    Expand-To (Get-File $url ([IO.Path]::GetFileName($url))) "$Run\server"
}
if (-not [IO.File]::Exists("$Run\mariadb\bin\mariadbd.exe")) {
    Step 'MariaDB 11.4 (databaze)'
    $m = Invoke-RestMethod 'https://downloads.mariadb.org/rest-api/mariadb/11.4/latest/'
    $files = @($m.releases.PSObject.Properties.Value.files) + @($m.release_data.PSObject.Properties.Value.files)
    $z = $files | Where-Object { $_.file_name -match '^mariadb-[\d\.]+-winx64\.zip$' } | Select-Object -First 1
    if (-not $z) { throw 'Nenasel jsem MariaDB ke stazeni' }
    $tmp = "$Dl\mariadb-x"
    Expand-To (Get-File $z.file_download_url $z.file_name) $tmp
    Move-Item -LiteralPath (Get-ChildItem $tmp -Directory | Select-Object -First 1).FullName -Destination "$Run\mariadb"
}
if (-not [IO.Directory]::Exists("$Run\db-data\mysql")) {
    Step 'Zakladam databazi'
    & "$Run\mariadb\bin\mariadb-install-db.exe" "--datadir=$Run\db-data" --port=3307
    if ($LASTEXITCODE) { throw 'Databazi se nepodarilo zalozit' }
    # databaze je dostupna jen z tohoto PC
    $ini = [IO.File]::ReadAllText("$Run\db-data\my.ini") -replace '\[mysqld\]', "[mysqld]`r`nbind-address=127.0.0.1"
    [IO.File]::WriteAllText("$Run\db-data\my.ini", $ini, $Utf8)
}
$db = Start-Process "$Run\mariadb\bin\mariadbd.exe" -ArgumentList "--defaults-file=`"$Run\db-data\my.ini`"" -WindowStyle Hidden -PassThru
Start-Sleep -Seconds 6
& "$Run\mariadb\bin\mariadb.exe" -h127.0.0.1 -P3307 -uroot -e "CREATE DATABASE IF NOT EXISTS axis CHARACTER SET utf8mb4"
if ($LASTEXITCODE) { throw 'Databaze nebezi (neni uz zapnuty jiny server na portu 3307?)' }
& "$Run\mariadb\bin\mariadb-admin.exe" -h127.0.0.1 -P3307 -uroot shutdown

Step 'Zakladni resources'
if (-not [IO.Directory]::Exists("$Axis\[core]\oxmysql")) {
    Expand-To (Get-File 'https://github.com/CommunityOx/oxmysql/releases/latest/download/oxmysql.zip' 'oxmysql.zip') "$Axis\[core]"
}
if (-not [IO.Directory]::Exists("$Axis\[mlo]\bob74_ipl")) {
    $tmp = "$Dl\bob74-x"
    Expand-To (Get-File 'https://github.com/Bob74/bob74_ipl/archive/refs/heads/master.zip' 'bob74_ipl.zip') $tmp
    [void][IO.Directory]::CreateDirectory("$Axis\[mlo]")
    Move-Item -LiteralPath (Get-ChildItem $tmp -Directory | Select-Object -First 1).FullName -Destination "$Axis\[mlo]\bob74_ipl"
}
function Copy-Template($name, $into) {
    if ([IO.Directory]::Exists("$into\$name")) { return }
    [void][IO.Directory]::CreateDirectory($into)
    Copy-Item -LiteralPath "$Base\template\$name" -Destination $into -Recurse
}
Copy-Template 'axis_queue' "$Axis\[core]"
Copy-Template 'axis_spawn' "$Res\[dev]"
Copy-Template 'tx' "$Res\[dev]"

if (-not [IO.File]::Exists("$Data\server.cfg")) {
    Step 'Nastaveni'
    Write-Host '  Licencni klic zdarma: https://portal.cfx.re (Server Keys)'
    do { $key = (Read-Host '  Vloz licencni klic (cfxk_...)').Trim() } until ($key -match '^cfxk_[\w\-]+$')
    Write-Host '  Tvoje Discord ID (Discord > Nastaveni > Pokrocile > Vyvojarsky rezim, pak pravym na sebe > Kopirovat ID)'
    do { $me = (Read-Host '  Discord ID').Trim() } until ($me -match '^\d{15,21}$')
    [IO.File]::WriteAllText("$Run\access.json", "{`"mode`":`"dev`",`"note`":`"`",`"admins`":[`"$me`"],`"allow`":[]}", $Utf8)
    [IO.File]::WriteAllText("$Data\access.cfg", "set axis_mode `"dev`"`r`nadd_principal identifier.discord:$me group.admin`r`n", $Utf8)
    $cfg = @"
endpoint_add_tcp "0.0.0.0:30120"
endpoint_add_udp "0.0.0.0:30120"
set sv_master1 ""

sv_hostname "FiveM Server"
sets sv_projectName "FiveM Server"
sets sv_projectDesc "Development server"
sv_licenseKey $key
sv_maxclients 8
sv_enforceGameBuild 3258

set mysql_connection_string "mysql://root@127.0.0.1:3307/axis?charset=utf8mb4"

add_principal group.admin group.user
add_ace group.admin command allow
add_ace group.admin command.quit deny
add_ace group.admin axis.tx allow
exec access.cfg

ensure axis_spawn
ensure oxmysql

# skripty ze zalozky Soubory (generuje panel)
exec axis.cfg

ensure tx
"@
    [IO.File]::WriteAllText("$Data\server.cfg", $cfg, $Utf8)
}

Step 'Povoleni pro pripojeni pres Tailscale (Windows se zepta na spravce)'
$user = "$env:USERDOMAIN\$env:USERNAME"
$admin = @"
netsh http add urlacl url=http://+:40150/ user="$user"
netsh advfirewall firewall add rule name="AXIS panel" dir=in action=allow protocol=TCP localport=40150 remoteip=100.64.0.0/10
netsh advfirewall firewall add rule name="AXIS game TCP" dir=in action=allow protocol=TCP localport=30120 remoteip=100.64.0.0/10
netsh advfirewall firewall add rule name="AXIS game UDP" dir=in action=allow protocol=UDP localport=30120 remoteip=100.64.0.0/10
"@
try {
    $enc = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($admin))
    Start-Process powershell.exe -Verb RunAs -Wait -ArgumentList "-NoProfile -EncodedCommand $enc"
} catch { Write-Host '  Nepovoleno: panel pojede jen na tomto PC.' -ForegroundColor Yellow }
[IO.File]::WriteAllText("$Run\installed.txt", '1')
Write-Host "`nHotovo." -ForegroundColor Green

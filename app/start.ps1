# AXIS: hostovat server, nebo se pripojit na cizi
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing, Microsoft.VisualBasic
$App = $PSScriptRoot
$Base = [IO.Path]::GetDirectoryName($App)
$Run = [IO.Path]::Combine($Base, 'runtime')
[void][IO.Directory]::CreateDirectory($Run)
$ModeFile = [IO.Path]::Combine($Run, 'mode.txt')

function Show-Choice {
    [Windows.Forms.Application]::EnableVisualStyles()
    $gray = [Drawing.Color]::FromArgb(143, 143, 143)
    $f = New-Object Windows.Forms.Form
    $f.Text = 'AXIS'; $f.ClientSize = New-Object Drawing.Size(360, 300); $f.StartPosition = 'CenterScreen'
    $f.FormBorderStyle = 'FixedSingle'; $f.MaximizeBox = $false
    $f.BackColor = [Drawing.Color]::FromArgb(16, 16, 16); $f.ForeColor = [Drawing.Color]::White
    $f.Icon = New-Object Drawing.Icon([IO.Path]::Combine($App, 'axis_app.ico'))
    $logo = New-Object Windows.Forms.PictureBox
    $logo.Image = [Drawing.Image]::FromFile([IO.Path]::Combine($App, 'icon-192.png'))
    $logo.SizeMode = 'Zoom'; $logo.SetBounds(144, 20, 72, 72); $f.Controls.Add($logo)
    $y = 100
    foreach ($o in @(@('A X I S', 13, [Drawing.Color]::White), @('Co chceš udělat?', 9, $gray))) {
        $l = New-Object Windows.Forms.Label
        $l.Text = $o[0]; $l.TextAlign = 'MiddleCenter'; $l.ForeColor = $o[2]
        $l.Font = New-Object Drawing.Font('Segoe UI', $o[1])
        $l.SetBounds(0, $y, 360, 26); $f.Controls.Add($l); $y += 28
    }
    $y = 168
    foreach ($o in @(@('Hostovat server', 'Yes', 232, 16), @('Připojit se', 'No', 30, 232))) {
        $b = New-Object Windows.Forms.Button
        $b.Text = $o[0]; $b.DialogResult = $o[1]; $b.FlatStyle = 'Flat'; $b.Cursor = 'Hand'
        $b.BackColor = [Drawing.Color]::FromArgb($o[2], $o[2], $o[2]); $b.ForeColor = [Drawing.Color]::FromArgb($o[3], $o[3], $o[3])
        $b.FlatAppearance.BorderSize = 0
        $b.Font = New-Object Drawing.Font('Segoe UI Semibold', 10)
        $b.SetBounds(30, $y, 300, 46); $f.Controls.Add($b); $y += 58
    }
    return "$($f.ShowDialog())"
}

try {
    $mode = if ([IO.File]::Exists($ModeFile)) { [IO.File]::ReadAllText($ModeFile).Trim() } else { '' }
    if (-not $mode) {
        switch (Show-Choice) { 'Yes' { $mode = 'host' } 'No' { $mode = 'client' } default { return } }
    }
    if ($mode -eq 'client') {
        $addrFile = [IO.Path]::Combine($Run, 'host.txt')
        $addr = if ([IO.File]::Exists($addrFile)) { [IO.File]::ReadAllText($addrFile).Trim() } else { '' }
        if (-not $addr) {
            $addr = [Microsoft.VisualBasic.Interaction]::InputBox('Tailscale IP hostitele (začíná 100.)', 'AXIS', '100.').Trim()
            if ($addr -notmatch '^100\.\d+\.\d+\.\d+$') { return }
            [IO.File]::WriteAllText($addrFile, $addr)
        }
        [IO.File]::WriteAllText($ModeFile, $mode)
        $sc = (New-Object -ComObject WScript.Shell).CreateShortcut([IO.Path]::Combine([Environment]::GetFolderPath('Desktop'), 'AXIS panel.lnk'))
        $sc.TargetPath = "$env:SystemRoot\System32\conhost.exe"
        $sc.Arguments = "--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$App\start.ps1`""
        $sc.IconLocation = [IO.Path]::Combine($App, 'axis_app.ico'); $sc.Save()
        $url = "http://${addr}:40150/"
        $env:AXIS_WIN = [IO.Path]::Combine($App, 'window.ps1')
        $env:AXIS_URL = $url
        $env:AXIS_ICO = [IO.Path]::Combine($App, 'axis_app.ico')
        Start-Process conhost.exe -ArgumentList '--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "& ([ScriptBlock]::Create([IO.File]::ReadAllText($env:AXIS_WIN))) -Url $env:AXIS_URL -Icon $env:AXIS_ICO"'
        return
    }
    [IO.File]::WriteAllText($ModeFile, $mode)
    if (-not [IO.File]::Exists([IO.Path]::Combine($Run, 'installed.txt'))) {
        # instalace potrebuje viditelne okno
        $p = Start-Process conhost.exe -ArgumentList "powershell.exe -NoProfile -ExecutionPolicy Bypass -Command `"try { & '$($App.Replace("'", "''"))\setup.ps1' -Base '$($Base.Replace("'", "''"))' } catch { Write-Host `$_ -ForegroundColor Red; Read-Host 'Enter zavre okno' }`"" -Wait -PassThru
        if (-not [IO.File]::Exists([IO.Path]::Combine($Run, 'installed.txt'))) { return }
    }
    Start-Process conhost.exe -ArgumentList "--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$App\panel.ps1`" -PanelDir `"$App`""
} catch {
    [void][Windows.Forms.MessageBox]::Show("$($_.Exception.Message)", 'AXIS')
}

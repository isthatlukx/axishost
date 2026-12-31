# okno programu: opravdu se otevre a neco ukazuje?
$env:AXIS_DATA = "$PWD\wdata"
$p = Start-Process target\release\axis-host.exe -PassThru
Start-Sleep 15
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
$b = [Windows.Forms.Screen]::PrimaryScreen.Bounds
$i = New-Object Drawing.Bitmap $b.Width, $b.Height
[Drawing.Graphics]::FromImage($i).CopyFromScreen(0, 0, 0, 0, $i.Size)
$i.Save("$PWD\window.png")
"okno: $($p.MainWindowTitle) handle $($p.MainWindowHandle) konec: $($p.HasExited)"
$j = Get-Content "$PWD\wdata\app.json" | ConvertFrom-Json
Invoke-RestMethod "$($j.url)hub/quit" -Method Post -Body '{}' -Headers @{ 'X-Token' = $j.token }
if (-not $p.WaitForExit(20000)) { throw 'program se nezavrel' }
"navratovy kod $($p.ExitCode)"

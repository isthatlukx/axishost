# okno programu: opravdu se otevre a neco ukazuje?
$env:AXIS_DATA = "$PWD\wdata"
$p = Start-Process target\release\axis-host.exe -PassThru
Start-Sleep 15
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
$b = [Windows.Forms.Screen]::PrimaryScreen.Bounds
$i = New-Object Drawing.Bitmap $b.Width, $b.Height
[Drawing.Graphics]::FromImage($i).CopyFromScreen(0, 0, 0, 0, $i.Size)
$i.Save("$PWD\window.png")
$green = 0; $white = 0; $dark = 0; $n = 0
for ($x = 0; $x -lt $b.Width; $x += 2) { for ($y = 0; $y -lt $b.Height; $y += 2) { $c = $i.GetPixel($x, $y); $n++
    if ($c.G -gt 170 -and $c.R -lt 90) { $green++ } elseif ($c.R -gt 200 -and $c.G -gt 200 -and $c.B -gt 200) { $white++ } elseif ($c.R -lt 40 -and $c.G -lt 40 -and $c.B -lt 40) { $dark++ } } }
"obrazovka $($b.Width)x$($b.Height) tmava $([int](100*$dark/$n)) % zelena $green bila $white"
if ($green -lt 20 -or $dark / $n -lt 0.4) { throw 'okno nic neukazuje' }
"okno: $($p.MainWindowTitle) handle $($p.MainWindowHandle) konec: $($p.HasExited)"
$j = Get-Content "$PWD\wdata\app.json" | ConvertFrom-Json
Invoke-RestMethod "$($j.url)hub/quit" -Method Post -Body '{}' -Headers @{ 'X-Token' = $j.token }
if (-not $p.WaitForExit(20000)) { throw 'program se nezavrel' }
"navratovy kod $($p.ExitCode)"
# ikona, jak ji vidi Windows a prohlizece
$ic = [Drawing.Icon]::ExtractAssociatedIcon("$PWD\target\release\axis-host.exe").ToBitmap()
$dk = 0; $wh = 0
for ($x = 0; $x -lt $ic.Width; $x++) { for ($y = 0; $y -lt $ic.Height; $y++) { $c = $ic.GetPixel($x, $y); if ($c.A -gt 200) { if ($c.R -lt 40 -and $c.B -lt 40) { $dk++ } elseif ($c.R -gt 180 -and $c.G -gt 180 -and $c.B -gt 180) { $wh++ } } } }
"ikona $($ic.Width)x$($ic.Height) tmava $dk bila $wh"
if ($dk -lt 300 -or $wh -lt 60) { throw 'ikona neni nase logo' }

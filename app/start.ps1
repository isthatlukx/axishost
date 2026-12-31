# AXIS: hostovat server, nebo se pripojit na cizi
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms
$App = $PSScriptRoot
$Base = [IO.Path]::GetDirectoryName($App)
$Run = [IO.Path]::Combine($Base, 'runtime')
[void][IO.Directory]::CreateDirectory($Run)
$ModeFile = [IO.Path]::Combine($Run, 'mode.txt')
$AddrFile = [IO.Path]::Combine($Run, 'host.txt')

$Xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="AXIS" Width="420" Height="500" WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        WindowStartupLocation="CenterScreen" ResizeMode="CanMinimize" FontFamily="Segoe UI" UseLayoutRounding="True">
  <Window.Resources>
    <Style x:Key="Card" TargetType="Button">
      <Setter Property="Foreground" Value="#EDEDED"/>
      <Setter Property="Background" Value="#171717"/>
      <Setter Property="BorderBrush" Value="#2A2A2A"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Margin" Value="0,0,0,12"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="b" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="12" Padding="18,14">
              <ContentPresenter/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="b" Property="BorderBrush" Value="#34D399"/>
                <Setter TargetName="b" Property="Background" Value="#1C1F1D"/>
              </Trigger>
              <Trigger Property="IsKeyboardFocused" Value="True">
                <Setter TargetName="b" Property="BorderBrush" Value="#34D399"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="Flat" TargetType="Button">
      <Setter Property="Foreground" Value="#8F8F8F"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="b" Background="Transparent" CornerRadius="8" Padding="10,6">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="b" Property="Background" Value="#222222"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
  </Window.Resources>
  <Border x:Name="Root" Background="#101010" BorderBrush="#262626" BorderThickness="1" CornerRadius="18">
    <Grid>
      <Button x:Name="Close" Style="{StaticResource Flat}" Content="&#x2715;" HorizontalAlignment="Right" VerticalAlignment="Top" Margin="0,12,12,0"/>
      <StackPanel Margin="34,44,34,24">
        <Image x:Name="Logo" Width="84" Height="84"/>
        <TextBlock Text="A X I S" Foreground="#FFFFFF" FontSize="20" HorizontalAlignment="Center" Margin="0,10,0,0"/>
        <TextBlock x:Name="Sub" Text="Co chceš dělat?" Foreground="#8F8F8F" FontSize="13" HorizontalAlignment="Center" Margin="0,4,0,26"/>
        <StackPanel x:Name="Pick">
          <Button x:Name="Host" Style="{StaticResource Card}">
            <StackPanel>
              <TextBlock Text="Hostovat server" FontSize="15" FontWeight="SemiBold"/>
              <TextBlock Text="Server poběží na tomhle počítači" FontSize="12" Foreground="#8F8F8F" Margin="0,3,0,0"/>
            </StackPanel>
          </Button>
          <Button x:Name="Join" Style="{StaticResource Card}">
            <StackPanel>
              <TextBlock Text="Připojit se k hostingu" FontSize="15" FontWeight="SemiBold"/>
              <TextBlock Text="Spravuj server, který běží u kámoše" FontSize="12" Foreground="#8F8F8F" Margin="0,3,0,0"/>
            </StackPanel>
          </Button>
        </StackPanel>
        <StackPanel x:Name="Addr" Visibility="Collapsed">
          <TextBlock Text="Tailscale IP hostitele" Foreground="#C3C6CC" FontSize="12" Margin="2,0,0,8"/>
          <Border Background="#171717" BorderBrush="#2A2A2A" BorderThickness="1" CornerRadius="12" Padding="14,11">
            <TextBox x:Name="Ip" Background="Transparent" BorderThickness="0" Foreground="#FFFFFF" CaretBrush="#FFFFFF" FontSize="17" MaxLength="15"/>
          </Border>
          <TextBlock x:Name="Err" Foreground="#F87171" FontSize="12" TextWrapping="Wrap" MinHeight="34" Margin="2,8,0,4"/>
          <Button x:Name="Go" Style="{StaticResource Card}" IsDefault="True" Margin="0,0,0,6">
            <TextBlock Text="Připojit" FontSize="15" FontWeight="SemiBold" HorizontalAlignment="Center"/>
          </Button>
          <Button x:Name="Back" Style="{StaticResource Flat}" Content="Zpět" HorizontalAlignment="Center"/>
        </StackPanel>
      </StackPanel>
    </Grid>
  </Border>
</Window>
'@

function Test-Panel($ip) {
    $c = New-Object Net.Sockets.TcpClient
    try { return ($c.ConnectAsync($ip, 40150).Wait(4000) -and $c.Connected) } catch { return $false } finally { $c.Close() }
}

# vraci @{ mode = 'host' } nebo @{ mode = 'client'; ip = '...' }, pri zavreni $null
function Show-Choice($startAtJoin, $ip, $message) {
    $w = [Windows.Markup.XamlReader]::Parse($Xaml)
    $ui = @{}
    foreach ($n in 'Root', 'Close', 'Logo', 'Sub', 'Pick', 'Host', 'Join', 'Addr', 'Ip', 'Err', 'Go', 'Back') { $ui[$n] = $w.FindName($n) }
    $icon = [IO.Path]::Combine($App, 'axis_app.ico')
    $w.Icon = [Windows.Media.Imaging.BitmapFrame]::Create((New-Object Uri($icon)))
    $ui.Logo.Source = [Windows.Media.Imaging.BitmapFrame]::Create((New-Object Uri([IO.Path]::Combine($App, 'icon-192.png'))))
    $state = @{ result = $null }
    $join = {
        $ui.Pick.Visibility = 'Collapsed'; $ui.Addr.Visibility = 'Visible'; $ui.Sub.Text = 'Připojení k hostingu'
        if (-not $ui.Ip.Text) { $ui.Ip.Text = '100.' }
        [void]$ui.Ip.Focus(); $ui.Ip.CaretIndex = $ui.Ip.Text.Length
    }
    $ui.Root.Add_MouseLeftButtonDown({ try { $w.DragMove() } catch { } })
    $ui.Close.Add_Click({ $w.Close() })
    $ui.Host.Add_Click({ $state.result = @{ mode = 'host' }; $w.Close() })
    $ui.Join.Add_Click({ & $join })
    $ui.Back.Add_Click({ $ui.Addr.Visibility = 'Collapsed'; $ui.Pick.Visibility = 'Visible'; $ui.Sub.Text = 'Co chceš dělat?'; $ui.Err.Text = '' })
    $ui.Go.Add_Click({
        $a = $ui.Ip.Text.Trim()
        if ($a -notmatch '^100\.(\d{1,3})\.\d{1,3}\.\d{1,3}$') { $ui.Err.Text = 'To není Tailscale IP, začíná číslem 100.'; return }
        $ui.Err.Text = 'Zkouším se spojit…'
        $w.Dispatcher.Invoke([Action] { }, [Windows.Threading.DispatcherPriority]::Background)
        if (Test-Panel $a) { $state.result = @{ mode = 'client'; ip = $a }; $w.Close() }
        else { $ui.Err.Text = 'Hostitel neodpovídá. Běží mu AXIS, máte oba zapnutý Tailscale a nasdílel ti počítač?' }
    })
    if ($ip) { $ui.Ip.Text = $ip }
    if ($message) { $ui.Err.Text = $message }
    if ($startAtJoin) { $w.Add_ContentRendered({ & $join }) }
    [void]$w.ShowDialog()
    return $state.result
}

try {
    $mode = if ([IO.File]::Exists($ModeFile)) { [IO.File]::ReadAllText($ModeFile).Trim() } else { '' }
    $addr = if ([IO.File]::Exists($AddrFile)) { [IO.File]::ReadAllText($AddrFile).Trim() } else { '' }
    $pick = $null
    if (-not $mode) { $pick = Show-Choice $false '' ''; if (-not $pick) { return } }
    elseif ($mode -eq 'client' -and -not ($addr -and (Test-Panel $addr))) {
        # hostitel nebezi nebo se zmenila adresa
        $pick = Show-Choice $true $addr 'Hostitel teď neodpovídá. Zkontroluj, že mu běží AXIS a Tailscale.'
        if (-not $pick) { return }
    }
    if ($pick) {
        $mode = $pick.mode
        if ($pick.ip) { $addr = $pick.ip; [IO.File]::WriteAllText($AddrFile, $addr) }
    }

    if ($mode -eq 'client') {
        [IO.File]::WriteAllText($ModeFile, $mode)
        $sc = (New-Object -ComObject WScript.Shell).CreateShortcut([IO.Path]::Combine([Environment]::GetFolderPath('Desktop'), 'AXIS panel.lnk'))
        $sc.TargetPath = "$env:SystemRoot\System32\conhost.exe"
        $sc.Arguments = "--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$App\start.ps1`""
        $sc.IconLocation = [IO.Path]::Combine($App, 'axis_app.ico'); $sc.Save()
        $env:AXIS_WIN = [IO.Path]::Combine($App, 'window.ps1')
        $env:AXIS_URL = "http://${addr}:40150/"
        $env:AXIS_ICO = [IO.Path]::Combine($App, 'axis_app.ico')
        Start-Process conhost.exe -ArgumentList '--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "& ([ScriptBlock]::Create([IO.File]::ReadAllText($env:AXIS_WIN))) -Url $env:AXIS_URL -Icon $env:AXIS_ICO"'
        return
    }
    [IO.File]::WriteAllText($ModeFile, $mode)
    if (-not [IO.File]::Exists([IO.Path]::Combine($Run, 'installed.txt'))) {
        # instalace potrebuje viditelne okno
        [void](Start-Process conhost.exe -ArgumentList "powershell.exe -NoProfile -ExecutionPolicy Bypass -Command `"try { & '$($App.Replace("'", "''"))\setup.ps1' -Base '$($Base.Replace("'", "''"))' } catch { Write-Host `$_ -ForegroundColor Red; Read-Host 'Enter zavre okno' }`"" -Wait -PassThru)
        if (-not [IO.File]::Exists([IO.Path]::Combine($Run, 'installed.txt'))) { return }
    }
    Start-Process conhost.exe -ArgumentList "--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$App\panel.ps1`" -PanelDir `"$App`""
} catch {
    [void][Windows.Forms.MessageBox]::Show("$($_.Exception.Message)", 'AXIS')
}

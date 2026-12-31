# AXIS: vlastni okno panelu bez horni listy (WebView2). Kdyz to nejde, otevre se panel v prohlizeci.
param([string]$Url = 'http://127.0.0.1:40150/', [string]$Icon = '', [string]$Browser = '')
$ErrorActionPreference = 'Stop'
$Dir = [IO.Path]::Combine($env:LOCALAPPDATA, 'AXIS', 'webview2')
$Ver = '1.0.4402.50'

function Open-Fallback {
    if ($Browser -and [IO.File]::Exists($Browser)) { Start-Process $Browser -ArgumentList "--app=$Url"; return }
    $b = "$env:LOCALAPPDATA\Perplexity\Comet\Application\comet.exe", "$env:ProgramFiles\Perplexity\Comet\Application\comet.exe", "${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe", "$env:ProgramFiles\Microsoft\Edge\Application\msedge.exe" | Where-Object { [IO.File]::Exists($_) } | Select-Object -First 1
    if ($b) { Start-Process $b -ArgumentList "--app=$Url" } else { Start-Process $Url }
}

try {
    Add-Type -AssemblyName System.Windows.Forms, System.Drawing
    $need = @{ 'Microsoft.Web.WebView2.Core.dll' = 'lib/net462/'; 'Microsoft.Web.WebView2.WinForms.dll' = 'lib/net462/'; 'WebView2Loader.dll' = 'runtimes/win-x64/native/' }
    if (@($need.Keys | Where-Object { -not [IO.File]::Exists([IO.Path]::Combine($Dir, $_)) }).Count) {
        $skip = [IO.Path]::Combine($Dir, 'ne.txt')
        if ([IO.File]::Exists($skip)) { Open-Fallback; return }
        [void][IO.Directory]::CreateDirectory($Dir)
        $a = [Windows.Forms.MessageBox]::Show("Pro okno bez horní lišty je potřeba jednou stáhnout knihovnu Microsoft WebView2 $Ver z nuget.org (několik MB).`n`nStáhnout?", 'AXIS', 'YesNo', 'Question')
        if ("$a" -ne 'Yes') { [IO.File]::WriteAllText($skip, '1'); Open-Fallback; return }
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
        $zip = [IO.Path]::Combine($Dir, 'webview2.nupkg')
        (New-Object Net.WebClient).DownloadFile("https://www.nuget.org/api/v2/package/Microsoft.Web.WebView2/$Ver", $zip)
        $z = [IO.Compression.ZipFile]::OpenRead($zip)
        try {
            foreach ($n in $need.Keys) {
                $e = $z.GetEntry($need[$n] + $n)
                if (-not $e) { throw "V balíčku chybí $n" }
                [IO.Compression.ZipFileExtensions]::ExtractToFile($e, [IO.Path]::Combine($Dir, $n), $true)
            }
        } finally { $z.Dispose() }
        [IO.File]::Delete($zip)
    }
    $core = [IO.Path]::Combine($Dir, 'Microsoft.Web.WebView2.Core.dll')
    $wf = [IO.Path]::Combine($Dir, 'Microsoft.Web.WebView2.WinForms.dll')
    [void][Reflection.Assembly]::LoadFrom($core)
    [void][Reflection.Assembly]::LoadFrom($wf)
    Add-Type -ReferencedAssemblies 'System.dll', 'System.Drawing.dll', 'System.Windows.Forms.dll', $core, $wf -TypeDefinition @'
using System;
using System.Drawing;
using System.IO;
using System.Runtime.InteropServices;
using System.Windows.Forms;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.WinForms;

public class AxisWindow : Form
{
    public static bool Failed;
    [DllImport("user32.dll")] static extern bool SetProcessDPIAware();
    [DllImport("user32.dll")] static extern int GetSystemMetrics(int n);
    [DllImport("user32.dll")] static extern bool IsZoomed(IntPtr h);
    [DllImport("user32.dll")] static extern bool ReleaseCapture();
    [DllImport("user32.dll")] static extern IntPtr SendMessage(IntPtr h, int m, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h, IntPtr a, int x, int y, int cx, int cy, uint f);
    [DllImport("dwmapi.dll")] static extern int DwmSetWindowAttribute(IntPtr h, int attr, ref int v, int size);
    [DllImport("shell32.dll", CharSet = CharSet.Unicode)] static extern int SetCurrentProcessExplicitAppUserModelID(string id);
    [StructLayout(LayoutKind.Sequential)] struct RECT { public int L, T, R, B; }

    WebView2 web;
    Uri home;

    public AxisWindow(string url, string icon, string data)
    {
        home = new Uri(url);
        Text = "AXIS panel";
        BackColor = Color.FromArgb(20, 20, 20);
        StartPosition = FormStartPosition.CenterScreen;
        Rectangle area = Screen.PrimaryScreen.WorkingArea;
        Size = new Size(Math.Min(1500, area.Width - 80), Math.Min(940, area.Height - 60));
        MinimumSize = new Size(960, 620);
        if (File.Exists(icon)) Icon = new Icon(icon);
        web = new WebView2();
        web.Dock = DockStyle.Fill;
        web.DefaultBackgroundColor = BackColor;
        CoreWebView2CreationProperties p = new CoreWebView2CreationProperties();
        p.UserDataFolder = data;
        web.CreationProperties = p;
        web.CoreWebView2InitializationCompleted += Ready;
        Controls.Add(web);
        web.Source = home;
    }

    void Ready(object sender, CoreWebView2InitializationCompletedEventArgs e)
    {
        if (!e.IsSuccess) { Failed = true; BeginInvoke(new MethodInvoker(Close)); return; }
        web.CoreWebView2.Settings.IsStatusBarEnabled = false;
        web.CoreWebView2.Settings.AreDevToolsEnabled = false;
        web.CoreWebView2.WebMessageReceived += Message_;
        web.CoreWebView2.NavigationStarting += Navigating;
        web.CoreWebView2.NewWindowRequested += NewWindow;
        web.CoreWebView2.NavigationCompleted += Loaded_;
    }

    static bool IsDiscord(Uri u) { return u.Host == "discord.com" || u.Host.EndsWith(".discord.com"); }

    // okno ukazuje jen panel
    void Navigating(object sender, CoreWebView2NavigationStartingEventArgs e)
    {
        Uri u;
        // jen panel a prihlaseni pres Discord
        if (Uri.TryCreate(e.Uri, UriKind.Absolute, out u) && u.Scheme != "data" && u.Authority != home.Authority && !(u.Scheme == "https" && IsDiscord(u))) e.Cancel = true;
    }
    // kdyz panel neodpovida, at jde okno porad zavrit
    void Loaded_(object sender, CoreWebView2NavigationCompletedEventArgs e)
    {
        // na strance Discordu neni nase okenni tlacitko, pridame cestu zpet
        if (web.Source != null && IsDiscord(web.Source))
            web.CoreWebView2.ExecuteScriptAsync("if(!document.getElementById('axisBack')){var a=document.createElement('a');a.id='axisBack';a.textContent='\\u2190 Zp\\u011bt do AXIS';a.href='" + home.AbsoluteUri + "';a.style.cssText='position:fixed;left:14px;top:14px;z-index:999999;background:#111;color:#fff;padding:9px 14px;border-radius:10px;font:13px Segoe UI;text-decoration:none';document.body.appendChild(a)}");
        if (e.IsSuccess) return;
        web.CoreWebView2.NavigateToString("<meta charset='utf-8'><body style='margin:0;height:100vh;display:grid;place-items:center;background:#141414;color:#e8e8e8;font:15px Segoe UI;text-align:center'><div>Panel neodpov\u00edd\u00e1.<br><br>" +
            "<a style='color:#34d399;margin-right:18px' href='" + home.AbsoluteUri + "'>Zkusit znovu</a>" +
            "<a style='color:#f87171;cursor:pointer' onclick=\"chrome.webview.postMessage('close')\">Zav\u0159\u00edt</a></div></body>");
    }

    void NewWindow(object sender, CoreWebView2NewWindowRequestedEventArgs e) { e.Handled = true; }

    void Message_(object sender, CoreWebView2WebMessageReceivedEventArgs e)
    {
        string m = e.TryGetWebMessageAsString();
        BeginInvoke(new MethodInvoker(delegate
        {
            if (m == "min") WindowState = FormWindowState.Minimized;
            else if (m == "max") WindowState = WindowState == FormWindowState.Maximized ? FormWindowState.Normal : FormWindowState.Maximized;
            else if (m == "close") Close();
            else if (m == "drag") { ReleaseCapture(); SendMessage(Handle, 0xA1, (IntPtr)2, IntPtr.Zero); }
        }));
    }

    protected override void OnShown(EventArgs e)
    {
        base.OnShown(e);
        int dark = 1;
        try { DwmSetWindowAttribute(Handle, 20, ref dark, 4); } catch { }
        SetWindowPos(Handle, IntPtr.Zero, 0, 0, 0, 0, 0x27);
        Activate();
    }

    // bez horni listy, ale boky a spodek dal jdou roztahovat
    protected override void WndProc(ref Message m)
    {
        if (m.Msg == 0x83 && m.WParam != IntPtr.Zero)
        {
            int top = ((RECT)Marshal.PtrToStructure(m.LParam, typeof(RECT))).T;
            base.WndProc(ref m);
            RECT r = (RECT)Marshal.PtrToStructure(m.LParam, typeof(RECT));
            r.T = top + (IsZoomed(Handle) ? GetSystemMetrics(33) + GetSystemMetrics(92) : 0);
            Marshal.StructureToPtr(r, m.LParam, false);
            return;
        }
        base.WndProc(ref m);
    }

    public static void Run(string url, string icon, string data)
    {
        Failed = false;
        try { SetProcessDPIAware(); SetCurrentProcessExplicitAppUserModelID("AXIS.Panel"); } catch { }
        Application.EnableVisualStyles();
        Application.Run(new AxisWindow(url, icon, data));
    }
}
'@
    [Microsoft.Web.WebView2.Core.CoreWebView2Environment]::SetLoaderDllFolderPath($Dir)
    [AxisWindow]::Run($Url, $Icon, [IO.Path]::Combine($env:LOCALAPPDATA, 'AXIS', 'profil'))
    if ([AxisWindow]::Failed) { Open-Fallback }
} catch {
    try { [IO.File]::WriteAllText([IO.Path]::Combine($env:LOCALAPPDATA, 'AXIS', 'okno.log'), "$($_.Exception)") } catch { }
    Open-Fallback
}

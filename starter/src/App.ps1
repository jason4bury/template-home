<#
.SYNOPSIS
    {{APP_NAME}} - {{TAGLINE}}

.DESCRIPTION
    {{DESCRIPTION}}.

    Project layout (house style):
        <project>\Source\               the git repo (this script is in Source\src\)
        <project>\Source\assets\        icon (.ico) and logo (.png)
        <project>\Builds\               "{{APP_NAME}} v<version>\" release folders, their zips and
                                        "{{APP_NAME}}.lnk", made by Build.cmd (no exe)
    Settings and data: {{DATA_LOCATION_PLAIN}}

.NOTES
    Author:    {{AUTHOR}}
    Copyright: (c) {{YEAR}} {{AUTHOR}} - MIT licence (see LICENSE)
    Version:   see $script:AppVersion below and CHANGELOG.md
    Runs in Windows PowerShell 5.1 on an STA thread (WPF needs it).
#>

#Requires -Version 5.1

$ErrorActionPreference = 'Stop'

# The version lives here and in CHANGELOG.md; Build.cmd stops if they disagree.
# Two-digit minor: 1.00, 1.01 ... 1.10. The release folder is "{{APP_NAME}} v<version>".
$script:AppName     = '{{APP_NAME}}'
$script:AppVersion  = '1.00'
$script:Description = '{{DESCRIPTION}}'
$script:Copyright   = 'Copyright (c) {{YEAR}} {{AUTHOR}}'
$script:RepoUrl     = 'https://github.com/{{GITHUB_USER}}/{{APP_SLUG}}'
$script:IsPrivate   = ${{PRIVATE}}   # private tools keep their data in <project>\Data, inside the vault
$script:AppId       = '{{APP_ID}}'   # taskbar ID; the shortcut made by {{SHORTCUT_SCRIPT}} uses the same one

# ---------------------------------------------------------------------------
#  Where is everything? No exe: this script runs from Source\src\ (while
#  developing) or from a release folder, Builds\{{APP_NAME}} v<version>\ (or
#  wherever the release zip was unpacked), with assets\ beside it.
# ---------------------------------------------------------------------------
# WPF needs an STA thread. Started any other way, restart in Windows PowerShell with -STA.
if ([Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') {
    $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    Start-Process -FilePath $ps -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-WindowStyle', 'Hidden', '-File', "`"$PSCommandPath`"")
    return
}

# One taskbar button with the tool's own icon (not PowerShell's), and pinning it pins the tool.
try {
    Add-Type -Namespace 'HomeTool' -Name 'Shell' -MemberDefinition '[DllImport("shell32.dll", CharSet = CharSet.Unicode)] public static extern int SetCurrentProcessExplicitAppUserModelID(string appId);'
    [void][HomeTool.Shell]::SetCurrentProcessExplicitAppUserModelID($script:AppId)
} catch { Write-Verbose "No taskbar ID: $($_.Exception.Message)" }

$script:ProgramDir = Split-Path -Parent $PSCommandPath
$script:AssetsDir  = @((Join-Path $script:ProgramDir 'assets'), (Join-Path (Split-Path -Parent $script:ProgramDir) 'assets')) |
    Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (-not $script:AssetsDir) { $script:AssetsDir = Join-Path $script:ProgramDir 'assets' }

function Get-DataDir {
    <# Public tools: %APPDATA%\<App Name>. Private tools: <project>\Data, beside Source\ and
       Builds\, so nothing is written to the unencrypted drive. Never inside Source\ (keeps
       personal data out of git) or a release folder (each version has its own, so data kept
       there would be left behind by the next version). #>
    if (-not $script:IsPrivate) { return (Join-Path $env:APPDATA $script:AppName) }
    $up = Split-Path -Parent $script:ProgramDir
    # Source\src\<script> or Builds\<App> v<x.yy>\<script>: <project> is two levels up.
    if (@('Source', 'Builds') -contains (Split-Path -Leaf $up)) { return (Join-Path (Split-Path -Parent $up) 'Data') }
    return (Join-Path $script:ProgramDir 'Data')   # an unpacked release zip somewhere else
}
$script:DataDir      = Get-DataDir
$script:SettingsPath = Join-Path $script:DataDir 'settings.json'
$script:LogPath      = Join-Path $script:DataDir "$($script:AppName).log"
if (-not (Test-Path -LiteralPath $script:DataDir)) { New-Item -ItemType Directory -Path $script:DataDir -Force | Out-Null }

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase

# Folder picker: when this tool needs the user to choose a folder, use
#   $dlg = New-Object HomeTools.FolderDialog; $dlg.Description = '...'; if ($dlg.ShowDialog() -eq 'OK') { $dlg.SelectedPath }
# (Windows' own Explorer-style box), never System.Windows.Forms.FolderBrowserDialog.
# ---------------------------------------------------------------------------
#  Home Tools folder picker (shared helper, v1.00)
#
#  Windows' own Explorer-style "Select Folder" box (IFileOpenDialog with
#  FOS_PICKFOLDERS) in place of the old "Browse For Folder" tree.
#
#  HomeTools.FolderDialog has the same members as
#  System.Windows.Forms.FolderBrowserDialog, so a tool swaps
#      New-Object System.Windows.Forms.FolderBrowserDialog
#  for
#      New-Object HomeTools.FolderDialog
#  and keeps the rest of its code (Description, SelectedPath, ShowDialog,
#  Dispose, the "-eq 'OK'" checks).
#
#  - Description becomes the box's title; SelectedPath is where it opens
#    (or the nearest folder above it that still exists).
#  - ShowDialog() / ShowDialog($owner): $owner can be a WinForms form, a WPF
#    window, a window handle or nothing (then the active window owns it).
#  - Returns [System.Windows.Forms.DialogResult] OK / Cancel when WinForms is
#    loaded, or the text 'OK' / 'Cancel' when it isn't (compares the same).
#  - No generic collections, so it compiles in Windows PowerShell 5.1 and
#    PowerShell 7 alike.
#
#  Canonical copy: E:\Created\_shared\Folder-Picker\Folder-Picker.ps1.
#  Tools are single-file builds, so each tool carries its own copy of this block.
# ---------------------------------------------------------------------------
if (-not ('HomeTools.FolderDialog' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
namespace HomeTools {
    [ComImport, Guid("DC1C5A9C-E88A-4dde-A5A1-60F82A20AEF7")] internal class FileOpenDialogCom { }
    [ComImport, Guid("43826D1E-E718-42EE-BC55-A1E261C37BFE"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IShellItem {
        void BindToHandler(IntPtr pbc, ref Guid bhid, ref Guid riid, out IntPtr ppv);
        void GetParent(out IShellItem ppsi);
        void GetDisplayName(uint sigdnName, [MarshalAs(UnmanagedType.LPWStr)] out string ppszName);
        void GetAttributes(uint sfgaoMask, out uint psfgaoAttribs);
        void Compare(IShellItem psi, uint hint, out int piOrder);
    }
    [ComImport, Guid("42f85136-db7e-439c-85f1-e4075d135fc8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IFileOpenDialog {
        [PreserveSig] int Show(IntPtr parent);
        void SetFileTypes(uint cFileTypes, IntPtr rgFilterSpec);
        void SetFileTypeIndex(uint iFileType);
        void GetFileTypeIndex(out uint piFileType);
        void Advise(IntPtr pfde, out uint pdwCookie);
        void Unadvise(uint dwCookie);
        void SetOptions(uint fos);
        void GetOptions(out uint pfos);
        void SetDefaultFolder(IShellItem psi);
        void SetFolder(IShellItem psi);
        void GetFolder(out IShellItem ppsi);
        void GetCurrentSelection(out IShellItem ppsi);
        void SetFileName([MarshalAs(UnmanagedType.LPWStr)] string pszName);
        void GetFileName([MarshalAs(UnmanagedType.LPWStr)] out string pszName);
        void SetTitle([MarshalAs(UnmanagedType.LPWStr)] string pszTitle);
        void SetOkButtonLabel([MarshalAs(UnmanagedType.LPWStr)] string pszText);
        void SetFileNameLabel([MarshalAs(UnmanagedType.LPWStr)] string pszLabel);
        void GetResult(out IShellItem ppsi);
    }
    public class FolderDialog : IDisposable {
        [DllImport("shell32.dll", CharSet = CharSet.Unicode, PreserveSig = false)]
        private static extern void SHCreateItemFromParsingName(string pszPath, IntPtr pbc, ref Guid riid, out IShellItem ppv);
        [DllImport("user32.dll")] private static extern IntPtr GetActiveWindow();

        public string Description = "";
        public string SelectedPath = "";
        public string InitialDirectory = "";
        public string OkButtonLabel = "";
        public bool ShowNewFolderButton = true;      // kept for FolderBrowserDialog code; the new box always has New folder
        public bool UseDescriptionForTitle = true;
        public bool AutoUpgradeEnabled = true;      // kept for FolderBrowserDialog code; always the new box
        public object RootFolder;                    // kept for FolderBrowserDialog code; not used
        public object Tag;

        public object ShowDialog() { return ShowDialog(null); }

        public object ShowDialog(object owner) {
            IFileOpenDialog dlg = (IFileOpenDialog)new FileOpenDialogCom();
            try {
                uint options;
                dlg.GetOptions(out options);
                dlg.SetOptions(options | 0x20 | 0x40 | 0x800);   // pick folders, file system only, must exist
                if (!string.IsNullOrEmpty(Description)) { dlg.SetTitle(Description.Replace("\r", " ").Replace("\n", " ")); }
                if (!string.IsNullOrEmpty(OkButtonLabel)) { dlg.SetOkButtonLabel(OkButtonLabel); }
                string start = NearestFolder(string.IsNullOrEmpty(SelectedPath) ? InitialDirectory : SelectedPath);
                if (start != null) {
                    try { Guid g = typeof(IShellItem).GUID; IShellItem item; SHCreateItemFromParsingName(start, IntPtr.Zero, ref g, out item); dlg.SetFolder(item); }
                    catch (Exception) { }  // best effort: the picker opens in its usual folder instead
                }
                if (dlg.Show(OwnerHandle(owner)) != 0) { return Result("Cancel"); }
                IShellItem result;
                dlg.GetResult(out result);
                string path;
                result.GetDisplayName(0x80058000, out path);   // SIGDN_FILESYSPATH
                SelectedPath = path;
                return Result("OK");
            } finally { Marshal.ReleaseComObject(dlg); }
        }

        public void Reset() { Description = ""; SelectedPath = ""; InitialDirectory = ""; OkButtonLabel = ""; }
        public void Dispose() { }

        private static string NearestFolder(string path) {
            try {
                string p = string.IsNullOrEmpty(path) ? null : path.Trim().Trim('"');
                while (!string.IsNullOrEmpty(p)) {
                    if (Directory.Exists(p)) { return p; }
                    p = Path.GetDirectoryName(p);
                }
            } catch (Exception) { }  // best effort: a path Windows can't check has no nearest folder
            return null;
        }

        private static IntPtr OwnerHandle(object owner) {
            try {
                if (owner is IntPtr) { return (IntPtr)owner; }
                if (owner != null) {
                    PropertyInfo h = owner.GetType().GetProperty("Handle");
                    if (h != null && h.PropertyType == typeof(IntPtr)) { return (IntPtr)h.GetValue(owner, null); }
                    Type helper = FindType("System.Windows.Interop.WindowInteropHelper");   // WPF window
                    if (helper != null) {
                        object w = Activator.CreateInstance(helper, new object[] { owner });
                        return (IntPtr)helper.GetProperty("Handle").GetValue(w, null);
                    }
                }
            } catch (Exception) { }  // best effort: the active window is used as the owner instead
            return GetActiveWindow();
        }

        private static object Result(string name) {
            Type t = FindType("System.Windows.Forms.DialogResult");
            if (t != null) { return Enum.Parse(t, name); }
            return name;
        }

        private static Type FindType(string fullName) {
            foreach (Assembly a in AppDomain.CurrentDomain.GetAssemblies()) {
                Type t = a.GetType(fullName, false);
                if (t != null) { return t; }
            }
            return null;
        }
    }
}
'@
}

# ---------------------------------------------------------------------------
#  Small helpers
# ---------------------------------------------------------------------------
function Write-AppLog {
    param([string]$Message)
    try { Add-Content -LiteralPath $script:LogPath -Value ('{0}  {1}' -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'), $Message) -Encoding UTF8 }
    catch { Write-Verbose "Couldn't write the log: $($_.Exception.Message)" }
}

function Show-AppMessage([string]$Text) {
    <# A plain message box over whichever of this tool's windows is in front. #>
    [void][Windows.MessageBox]::Show($Text, $script:AppName, 'OK', 'Warning')
}

function Invoke-Safely([scriptblock]$Action) {
    <# Wrap every event handler in this: $btn.Add_Click({ Invoke-Safely { ... } }).
       If a click or key goes wrong, the tool says so and writes the log, instead of closing. #>
    try { & $Action }
    catch {
        Write-AppLog "Error: $($_.Exception.Message) $($_.InvocationInfo.PositionMessage)"
        Show-AppMessage "Something went wrong:`n`n$($_.Exception.Message)"
    }
}

# ---------------------------------------------------------------------------
#  Web look-ups with a time limit (house rule)
#  Never ask a website for anything without a time limit: a server that
#  connects but never answers would otherwise hang the tool for ever.
#    - quick look-ups (an API answer, a version number): 15 s, the default
#    - bigger pages (a whole web page, a long list):     -TimeoutSec 30
#    - downloads: Save-AppWebDownload keeps going however long a big file takes,
#      but gives up after 60 s with no data at all
#  A time-out throws a TimeoutException with a plain message ("<site> didn't
#  answer within 15 seconds. ..."), so Invoke-Safely shows it as it is. Other
#  failures (no connection, 404) throw the usual WebException. Run look-ups
#  that may take a while in a background runspace so the window never freezes.
#    $json = Invoke-AppWebRequest 'https://api.example.org/v1/thing' | ConvertFrom-Json
#    $page = Invoke-AppWebRequest $url -TimeoutSec $script:WebPageSec
#    Save-AppWebDownload $url (Join-Path $env:TEMP 'setup.zip')
#  Delete this block if the tool never goes online.
# ---------------------------------------------------------------------------
$script:WebQuickSec = 15   # quick look-ups
$script:WebPageSec  = 30   # bigger pages
$script:WebStallSec = 60   # downloads: no data for this long

function Test-AppWebTimedOut($Err) {
    <# True when an exception (or one inside it) is a web or network time-out. #>
    for ($e = $Err; $e; $e = $e.InnerException) {
        if ($e -is [TimeoutException]) { return $true }
        if ($e -is [Net.WebException] -and $e.Status -eq [Net.WebExceptionStatus]::Timeout) { return $true }
        if ($e -is [Net.Sockets.SocketException] -and $e.SocketErrorCode -eq [Net.Sockets.SocketError]::TimedOut) { return $true }
    }
    return $false
}

function New-AppWebRequest([string]$Url, [int]$Seconds) {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $rq = [Net.HttpWebRequest][Net.WebRequest]::Create($Url)
    $rq.UserAgent = "$($script:AppName -replace '\s', '')/$script:AppVersion"
    $rq.Timeout = $Seconds * 1000            # waiting for the server to start answering
    $rq.ReadWriteTimeout = $Seconds * 1000   # waiting for each part of the answer
    return $rq
}

function New-AppWebTimeout([string]$Url, [int]$Seconds, $Inner) {
    $site = try { ([Uri]$Url).Host } catch { 'The website' }   # a bad address still gets a plain message
    New-Object TimeoutException("$site didn't answer within $Seconds seconds. Check your connection, then try again.", $Inner)
}

function Invoke-AppWebRequest {
    <# A web page or API answer as text, given up after -TimeoutSec seconds in all
       (15 by default; 30 for bigger pages), even if the server keeps sending slowly. #>
    param(
        [Parameter(Mandatory)][string]$Url,
        [ValidateRange(1, 600)][int]$TimeoutSec = $script:WebQuickSec
    )
    $clock = [Diagnostics.Stopwatch]::StartNew()
    try {
        $rs = (New-AppWebRequest $Url $TimeoutSec).GetResponse()
        try {
            $rd = New-Object IO.StreamReader($rs.GetResponseStream(), [Text.Encoding]::UTF8)
            try {
                $sb = New-Object Text.StringBuilder
                $buf = New-Object char[] 16384
                while (($n = $rd.Read($buf, 0, $buf.Length)) -gt 0) {
                    [void]$sb.Append($buf, 0, $n)
                    if ($clock.Elapsed.TotalSeconds -gt $TimeoutSec) { throw (New-AppWebTimeout $Url $TimeoutSec $null) }
                }
                return $sb.ToString()
            } finally { $rd.Dispose() }
        } finally { $rs.Close() }
    }
    catch {
        if (Test-AppWebTimedOut $_.Exception) {
            if ($_.Exception -is [TimeoutException]) { throw }
            throw (New-AppWebTimeout $Url $TimeoutSec $_.Exception)
        }
        throw
    }
}

function Save-AppWebDownload {
    <# Downloads a file however long it takes, but gives up if no data comes for
       -StallSec seconds (60 by default). It downloads to "<Path>.part" and only
       renames it to <Path> when the whole file is there. #>
    param(
        [Parameter(Mandatory)][string]$Url,
        [Parameter(Mandatory)][string]$Path,
        [ValidateRange(1, 600)][int]$StallSec = $script:WebStallSec
    )
    $part = "$Path.part"
    try {
        $rs = (New-AppWebRequest $Url $StallSec).GetResponse()
        try {
            $in = $rs.GetResponseStream()
            $out = [IO.File]::Create($part)
            try {
                $buf = New-Object byte[] 65536
                while (($n = $in.Read($buf, 0, $buf.Length)) -gt 0) { $out.Write($buf, 0, $n) }
            } finally { $out.Dispose(); $in.Dispose() }
        } finally { $rs.Close() }
        Move-Item -LiteralPath $part -Destination $Path -Force
    }
    catch {
        $err = $_
        if (Test-Path -LiteralPath $part) {
            try { Remove-Item -LiteralPath $part -Force } catch { Write-AppLog "Couldn't remove $part`: $($_.Exception.Message)" }
        }
        if ((Test-AppWebTimedOut $err.Exception) -and $err.Exception -isnot [TimeoutException]) {
            throw (New-AppWebTimeout $Url $StallSec $err.Exception)
        }
        throw $err
    }
}

function Get-AssetBytes {
    <# An asset by file name, from assets\ (beside the script in a release, Source\assets\ in the repo). #>
    param([string]$Name)
    $path = Join-Path $script:AssetsDir $Name
    if (Test-Path -LiteralPath $path) { return [IO.File]::ReadAllBytes($path) }
    return $null
}

function Get-AssetImage {
    <# A frozen BitmapImage for a WPF Image or window Icon, or $null if the asset is missing. #>
    param([string]$Name)
    $bytes = Get-AssetBytes $Name
    if (-not $bytes) { return $null }
    if ($Name -like '*.ico') { return [Windows.Media.Imaging.BitmapFrame]::Create((New-Object IO.MemoryStream (, $bytes)), 'None', 'OnLoad') }   # every size of the .ico, so the taskbar and title bar get a sharp, full-size icon
    $img = New-Object Windows.Media.Imaging.BitmapImage
    $img.BeginInit()
    $img.StreamSource = New-Object IO.MemoryStream (, $bytes)
    $img.CacheOption  = 'OnLoad'
    $img.EndInit(); $img.Freeze()
    return $img
}

function Get-AppSetting {
    <# Settings from settings.json in the data folder; $null where unset. #>
    if (Test-Path -LiteralPath $script:SettingsPath) {
        try { return (Get-Content -LiteralPath $script:SettingsPath -Raw -Encoding UTF8 | ConvertFrom-Json) }
        catch { Write-AppLog "settings.json couldn't be read: $($_.Exception.Message)" }
    }
    return [pscustomobject]@{}
}

function Save-AppSetting {
    param([Parameter(Mandatory)][object]$Settings)
    $Settings | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $script:SettingsPath -Encoding UTF8
}

function New-XamlWindow {
    param([Parameter(Mandatory)][string]$Xaml)
    $reader = New-Object System.Xml.XmlNodeReader ([xml]$Xaml)
    return [Windows.Markup.XamlReader]::Load($reader)
}

#region ABOUT-BOX
# ---------------------------------------------------------------------------
#  About box (house style)
#  Every Home tool's About shows: logo, name, version, the one-line description,
#  the copyright and MIT licence, the repo link and where settings live.
#  House style sets WHAT it says, not how it looks: restyle the XAML to match the
#  app's own window (colours, fonts, buttons), or move these lines onto an existing
#  About tab. Keep the wording.
# ---------------------------------------------------------------------------
$script:AboutXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        SizeToContent="WidthAndHeight" ResizeMode="NoResize" ShowInTaskbar="False"
        WindowStartupLocation="CenterOwner" FontFamily="Segoe UI" FontSize="13">
    <StackPanel Margin="22" MaxWidth="440">
        <StackPanel Orientation="Horizontal">
            <Image x:Name="AboutLogo" Width="64" Height="64" Margin="0,0,16,0" RenderOptions.BitmapScalingMode="HighQuality"/>
            <StackPanel VerticalAlignment="Center">
                <TextBlock x:Name="AboutName" FontSize="20" FontWeight="SemiBold"/>
                <TextBlock x:Name="AboutVersion" Opacity="0.75"/>
            </StackPanel>
        </StackPanel>
        <TextBlock x:Name="AboutDescription" TextWrapping="Wrap" Margin="0,14,0,0"/>
        <TextBlock x:Name="AboutData" TextWrapping="Wrap" Margin="0,10,0,0" Opacity="0.75"/>
        <TextBlock Margin="0,10,0,0"><Hyperlink x:Name="AboutRepo"><Run x:Name="AboutRepoText"/></Hyperlink></TextBlock>
        <TextBlock x:Name="AboutCopyright" Margin="0,4,0,0" Opacity="0.75"/>
        <Button x:Name="AboutClose" Content="Close" HorizontalAlignment="Right" MinWidth="80" Padding="10,4" Margin="0,16,0,0" IsDefault="True" IsCancel="True"/>
    </StackPanel>
</Window>
'@

function Show-About {
    param([Windows.Window]$Owner)
    $w = New-XamlWindow $script:AboutXaml
    if ($Owner) { $w.Owner = $Owner; $w.Icon = $Owner.Icon }
    $w.Title = "About $script:AppName"
    $w.FindName('AboutLogo').Source       = Get-AssetImage '{{APP_SLUG}}.png'
    $w.FindName('AboutName').Text         = $script:AppName
    $w.FindName('AboutVersion').Text      = "Version $script:AppVersion"
    $w.FindName('AboutDescription').Text  = $script:Description
    $w.FindName('AboutData').Text         = "Settings and data: $script:DataDir"
    $w.FindName('AboutRepoText').Text     = $script:RepoUrl
    $w.FindName('AboutRepo').NavigateUri  = [Uri]$script:RepoUrl
    $w.FindName('AboutRepo').Add_RequestNavigate({ param($s, $e) $e.Handled = $true; Invoke-Safely { Start-Process $e.Uri.AbsoluteUri } })
    $w.FindName('AboutCopyright').Text    = "$script:Copyright  ·  MIT licence"
    $w.FindName('AboutClose').Add_Click({ [Windows.Window]::GetWindow($this).Close() })
    [void]$w.ShowDialog()
}
#endregion ABOUT-BOX

# ---------------------------------------------------------------------------
#  Main window (a placeholder: replace with the app's own design)
# ---------------------------------------------------------------------------
$mainXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="720" Height="460" MinWidth="480" MinHeight="320"
        WindowStartupLocation="CenterScreen" FontFamily="Segoe UI" FontSize="13">
    <DockPanel Margin="16">
        <StackPanel DockPanel.Dock="Bottom" Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,12,0,0">
            <Button x:Name="BtnAbout" Content="About" MinWidth="80" Padding="10,4" Margin="0,0,8,0"/>
            <Button x:Name="BtnClose" Content="Close" MinWidth="80" Padding="10,4" IsCancel="True"/>
        </StackPanel>
        <TextBlock x:Name="TxtHello" TextWrapping="Wrap" VerticalAlignment="Center" HorizontalAlignment="Center" FontSize="16"/>
    </DockPanel>
</Window>
'@

try {
    $window = New-XamlWindow $mainXaml
    $window.Title = "$script:AppName v$script:AppVersion"   # name and version, so the title bar always shows which build is running
    $icon = Get-AssetImage '{{APP_SLUG}}.ico'
    if ($icon) { $window.Icon = $icon }
    $window.FindName('TxtHello').Text = "$script:AppName v$script:AppVersion`n`nReplace this window with your tool."
    $window.FindName('BtnAbout').Add_Click({ Invoke-Safely { Show-About -Owner $window } })
    $window.FindName('BtnClose').Add_Click({ $window.Close() })
    Write-AppLog "Started v$script:AppVersion from $script:ProgramDir"
    [void]$window.ShowDialog()
} catch {
    Write-AppLog "Error: $($_.Exception.Message)"
    [void][Windows.MessageBox]::Show("$script:AppName couldn't start:`n`n$($_.Exception.Message)`n`nDetails are in $script:LogPath", $script:AppName, 'OK', 'Error')
    exit 1
}

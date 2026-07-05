# PrimarySwapConfig.ps1 - GUI that generates primary_<name>.lnk launchers which
# switch the primary monitor via PrimarySwap.exe (icons are preserved by the exe).
# Launchers are shortcuts, not bats: the exe is a windowless winexe, so a .lnk
# launch shows nothing at all, while a .bat always flashes a console window.
#
# Modes:
#   (default)                 launch the GUI
#   -Probe                    CLI: list attached monitors
#   -Presets "name=key,..."   CLI export, no GUI
#   -SmokeTest [-Shot <png>]  build the GUI without showing it (self-check)
#   -Theme dark|light         override the auto-detected theme
#
# UI: WPF, monochrome graphite (tokens ported from Prism v1.1 theme.css),
# real acrylic glass on Windows 11 via DWM system backdrop (solid fallback).
# This file lives in src\; exported files go to <root>\out\.
# Compatible with Windows PowerShell 5.1 (ships with Windows). Keep this file ASCII-only.

param(
    [switch]$Probe,
    [switch]$SmokeTest,
    [string]$Shot,
    [ValidateSet('', 'dark', 'light')][string]$Theme = '',
    [string]$Presets
)

$ErrorActionPreference = 'Stop'
$script:ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$script:RootDir = $script:ScriptDir
if ((Split-Path -Leaf $script:ScriptDir) -eq 'src') { $script:RootDir = Split-Path -Parent $script:ScriptDir }
$script:OutDir = Join-Path $script:RootDir 'out'
$script:PresetFile = Join-Path $script:OutDir 'presets.json'
$script:Exe = Join-Path $script:RootDir 'PrimarySwap.exe'

# ---------- PrimarySwap.exe ----------

function Find-Exe {
    if (Test-Path $script:Exe) { return $true }
    $build = Join-Path $script:RootDir 'build.bat'
    if (Test-Path $build) {
        Start-Process -FilePath $build -Wait -WindowStyle Hidden
    }
    return (Test-Path $script:Exe)
}

# /list TSV: display, key, primary, x, y, w, h, name, adapter
function Get-Monitors {
    $f = Join-Path $env:TEMP ('pswap_list_{0}.tsv' -f ([guid]::NewGuid().ToString('N').Substring(0, 8)))
    $p = Start-Process -FilePath $script:Exe -ArgumentList @('/list', ('"{0}"' -f $f)) -Wait -PassThru -WindowStyle Hidden
    if ($p.ExitCode -ne 0 -or -not (Test-Path $f)) { return @() }
    $list = New-Object System.Collections.ArrayList
    foreach ($line in (Get-Content $f)) {
        $c = $line -split "`t"
        if ($c.Count -lt 9) { continue }
        [void]$list.Add([pscustomobject]@{
            Display = $c[0]; Key = $c[1]; Primary = ($c[2] -eq '1')
            X = [int]$c[3]; Y = [int]$c[4]; W = [int]$c[5]; H = [int]$c[6]
            Name = $c[7]; Adapter = $c[8]
            Num = ($c[0] -replace '\D', '')
        })
    }
    Remove-Item $f -ErrorAction SilentlyContinue
    return @($list)
}

function Get-MonitorLabel($m) {
    $tail = $m.Key
    $us = $m.Key.LastIndexOf('_')
    if ($us -gt 0) { $tail = $m.Key.Substring($us + 1) }
    return ('{0}  {1}  ({2})' -f $m.Num, $m.Name, $tail)
}

# ---------- export ----------

function Convert-ToAscii([string]$s) { return ($s -replace '[^\x20-\x7E]', '?') }

function Convert-ToFileName([string]$s) {
    return ($s.Trim() -replace '[\\/:*?"<>|]', '' -replace '\s+', '_').Trim('.')
}

# Empty name falls back to the monitor model, e.g. "DELL U2723QE" -> "u2723qe"
function Resolve-LauncherName([string]$rawName, $mon) {
    $n = Convert-ToFileName $rawName
    if (-not $n) { $n = Suggest-Name $mon @() }
    return $n
}

function Suggest-Name($mon, $taken) {
    $tokens = @($mon.Name -split '\s+' | Where-Object { $_ })
    $base = if ($tokens.Count -gt 1) { $tokens[-1] } elseif ($tokens.Count -eq 1) { $tokens[0] } else { $mon.Key }
    $base = (Convert-ToFileName $base).ToLower()
    if (-not $base) { $base = 'monitor' }
    $n = $base
    $i = 2
    while ($taken -contains $n) { $n = ('{0}_{1}' -f $base, $i); $i++ }
    return $n
}

function Export-Launchers($rows) {
    New-Item -ItemType Directory -Force $script:OutDir | Out-Null
    $old = @(Get-ChildItem -Path $script:OutDir -File -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match '^primary_.*\.(bat|lnk)$' })
    $old | Remove-Item -Force
    $ws = New-Object -ComObject WScript.Shell
    $written = @()
    foreach ($r in $rows) {
        $file = Join-Path $script:OutDir ('primary_{0}.lnk' -f $r.Name)
        $sc = $ws.CreateShortcut($file)
        $sc.TargetPath = $script:Exe
        $sc.Arguments = ('/switch "{0}"' -f $r.Mon.Key)
        $sc.WorkingDirectory = $script:RootDir
        $sc.IconLocation = ('{0},0' -f $script:Exe)
        $sc.Description = (Convert-ToAscii ('make {0} [{1}] the primary monitor' -f $r.Mon.Name, $r.Mon.Key))
        $sc.Save()
        $written += $file
    }
    return @{ Removed = $old.Count; Written = $written }
}

function Save-Presets($rows) {
    New-Item -ItemType Directory -Force $script:OutDir | Out-Null
    $obj = [pscustomobject]@{
        presets = @($rows | ForEach-Object { [pscustomobject]@{ name = $_.Name; key = $_.Mon.Key } })
    }
    $obj | ConvertTo-Json | Set-Content -Path $script:PresetFile -Encoding UTF8
}

function Get-SavedPresets {
    if (-not (Test-Path $script:PresetFile)) { return $null }
    try { return (Get-Content $script:PresetFile -Raw | ConvertFrom-Json) } catch { return $null }
}

# ---------- CLI modes ----------

if (-not (Find-Exe)) { Write-Error ('PrimarySwap.exe not found; run {0}' -f (Join-Path $script:RootDir 'build.bat')); exit 1 }

if ($Probe) {
    foreach ($m in (Get-Monitors)) {
        $p = ''
        if ($m.Primary) { $p = '  [primary]' }
        Write-Output ('{0}  [{1}]  {2}x{3} at {4},{5}{6}' -f (Get-MonitorLabel $m), $m.Key, $m.W, $m.H, $m.X, $m.Y, $p)
    }
    exit 0
}

if ($Presets) {
    $mons = @(Get-Monitors)
    $rows = @()
    foreach ($pair in ($Presets -split ',')) {
        $kv = $pair -split '=', 2
        if ($kv.Count -ne 2) { Write-Error ('bad preset: {0} (use name=key)' -f $pair); exit 1 }
        $mon = $mons | Where-Object { $_.Key -eq $kv[1] } | Select-Object -First 1
        if (-not $mon) { Write-Error ('monitor not found: {0}' -f $kv[1]); exit 1 }
        $rows += @{ Name = (Resolve-LauncherName $kv[0] $mon); Mon = $mon }
    }
    $res = Export-Launchers $rows
    Save-Presets $rows
    Write-Output ('Removed {0} old, wrote {1} launcher(s) in {2}' -f $res.Removed, $res.Written.Count, $script:OutDir)
    exit 0
}

# ---------- theme (monochrome graphite, ported from Prism v1.1 theme.css) ----------

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Xaml

function Test-DarkTheme {
    if ($Theme -eq 'dark') { return $true }
    if ($Theme -eq 'light') { return $false }
    try {
        $v = (Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name AppsUseLightTheme -ErrorAction Stop).AppsUseLightTheme
        return ($v -eq 0)
    } catch { return $false }
}

$script:Dark = Test-DarkTheme
if ($script:Dark) {
    $pal = @{
        TINT    = '#E80F0F11'   # graphite tint over the acrylic backdrop
        SOLID   = '#FF0F0F11'   # fallback / screenshot background
        SURFACE = '#0BFFFFFF'   # rgba(255,255,255,0.045)
        SURFSTR = '#14FFFFFF'   # rgba(255,255,255,0.08)
        HOVER   = '#1BFFFFFF'   # rgba(255,255,255,0.105)
        BORDER  = '#13FFFFFF'   # rgba(255,255,255,0.075)
        INPUTBG = '#52000000'   # rgba(0,0,0,0.32)
        TEXT    = '#FFF4F4F6'
        TEXT2   = '#FF98989F'
        TEXT3   = '#FF6E6E76'
        ACCBG   = '#FFFAFAFA'   # primary = inverse monochrome
        ACCFG   = '#FF17171A'
        POPUP   = '#FF1B1B20'
    }
} else {
    $pal = @{
        TINT    = '#E8F1F1F4'
        SOLID   = '#FFF1F1F4'
        SURFACE = '#9EFFFFFF'
        SURFSTR = '#E6FFFFFF'
        HOVER   = '#FFFFFFFF'
        BORDER  = '#14161620'
        INPUTBG = '#BFFFFFFF'
        TEXT    = '#FF1A1A1F'
        TEXT2   = '#FF6B6B74'
        TEXT3   = '#FF9A9AA2'
        ACCBG   = '#FF1B1B1F'
        ACCFG   = '#FFFFFFFF'
        POPUP   = '#FFFFFFFF'
    }
}

# ---------- GUI (WPF) ----------

$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Primary Swap" Width="478" Height="512"
        WindowStartupLocation="CenterScreen" ResizeMode="CanMinimize"
        Background="Transparent" FontFamily="Segoe UI" FontSize="12.5"
        Foreground="%TEXT%" SnapsToDevicePixels="True" UseLayoutRounding="True">
  <Window.Resources>
    <Style x:Key="Section" TargetType="TextBlock">
      <Setter Property="FontSize" Value="10.5"/>
      <Setter Property="FontWeight" Value="Bold"/>
      <Setter Property="Foreground" Value="%TEXT3%"/>
    </Style>
    <Style x:Key="Card" TargetType="Border">
      <Setter Property="Background" Value="%SURFACE%"/>
      <Setter Property="BorderBrush" Value="%BORDER%"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="CornerRadius" Value="11"/>
    </Style>
    <Style x:Key="Flat" TargetType="Button">
      <Setter Property="Foreground" Value="%TEXT2%"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="bd" Background="%SURFSTR%" BorderBrush="%BORDER%" BorderThickness="1" CornerRadius="7">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="bd" Property="Background" Value="%HOVER%"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
      <Style.Triggers>
        <Trigger Property="IsMouseOver" Value="True">
          <Setter Property="Foreground" Value="%TEXT%"/>
        </Trigger>
      </Style.Triggers>
    </Style>
    <Style x:Key="Primary" TargetType="Button">
      <Setter Property="Foreground" Value="%ACCFG%"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="FontSize" Value="13"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="bd" Background="%ACCBG%" CornerRadius="8">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="bd" Property="Opacity" Value="0.88"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style TargetType="TextBox">
      <Setter Property="Foreground" Value="%TEXT%"/>
      <Setter Property="CaretBrush" Value="%TEXT%"/>
      <Setter Property="FontSize" Value="13.5"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="TextBox">
            <Border x:Name="bd" Background="%INPUTBG%" BorderBrush="%BORDER%" BorderThickness="1" CornerRadius="7">
              <ScrollViewer x:Name="PART_ContentHost" Margin="9,0" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsKeyboardFocused" Value="True">
                <Setter TargetName="bd" Property="BorderBrush" Value="%TEXT3%"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style TargetType="ComboBox">
      <Setter Property="Foreground" Value="%TEXT%"/>
      <Setter Property="Height" Value="32"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ComboBox">
            <Grid>
              <ToggleButton IsChecked="{Binding IsDropDownOpen, Mode=TwoWay, RelativeSource={RelativeSource TemplatedParent}}" ClickMode="Press" Focusable="False">
                <ToggleButton.Template>
                  <ControlTemplate TargetType="ToggleButton">
                    <Border x:Name="bd" Background="%INPUTBG%" BorderBrush="%BORDER%" BorderThickness="1" CornerRadius="7">
                      <Path Data="M0,0 L4,4 L8,0" Stroke="%TEXT2%" StrokeThickness="1.4" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,1,11,0"/>
                    </Border>
                    <ControlTemplate.Triggers>
                      <Trigger Property="IsMouseOver" Value="True">
                        <Setter TargetName="bd" Property="Background" Value="%SURFSTR%"/>
                      </Trigger>
                    </ControlTemplate.Triggers>
                  </ControlTemplate>
                </ToggleButton.Template>
              </ToggleButton>
              <ContentPresenter Content="{TemplateBinding SelectionBoxItem}" Margin="11,0,26,0" VerticalAlignment="Center" IsHitTestVisible="False"/>
              <Popup IsOpen="{TemplateBinding IsDropDownOpen}" AllowsTransparency="True" Placement="Bottom" StaysOpen="False">
                <Border Background="%POPUP%" BorderBrush="%BORDER%" BorderThickness="1" CornerRadius="8" Margin="0,4,10,10" MinWidth="{TemplateBinding ActualWidth}">
                  <Border.Effect>
                    <DropShadowEffect BlurRadius="16" ShadowDepth="2" Opacity="0.35"/>
                  </Border.Effect>
                  <ScrollViewer MaxHeight="230" Margin="4">
                    <ItemsPresenter/>
                  </ScrollViewer>
                </Border>
              </Popup>
            </Grid>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
      <Setter Property="ItemContainerStyle">
        <Setter.Value>
          <Style TargetType="ComboBoxItem">
            <Setter Property="Foreground" Value="%TEXT%"/>
            <Setter Property="Template">
              <Setter.Value>
                <ControlTemplate TargetType="ComboBoxItem">
                  <Border x:Name="bd" Background="Transparent" CornerRadius="5" Padding="9,6">
                    <ContentPresenter/>
                  </Border>
                  <ControlTemplate.Triggers>
                    <Trigger Property="IsHighlighted" Value="True">
                      <Setter TargetName="bd" Property="Background" Value="%HOVER%"/>
                    </Trigger>
                  </ControlTemplate.Triggers>
                </ControlTemplate>
              </Setter.Value>
            </Setter>
          </Style>
        </Setter.Value>
      </Setter>
    </Style>
  </Window.Resources>
  <Grid Background="%TINT%">
    <Grid Margin="20,16,20,18">
      <Grid.RowDefinitions>
        <RowDefinition Height="Auto"/>
        <RowDefinition Height="150"/>
        <RowDefinition Height="Auto"/>
        <RowDefinition Height="*"/>
        <RowDefinition Height="Auto"/>
      </Grid.RowDefinitions>
      <Grid Grid.Row="0" Margin="2,0,0,8">
        <TextBlock Style="{StaticResource Section}" Text="MONITORS" VerticalAlignment="Center" HorizontalAlignment="Left"/>
        <Button x:Name="RescanBtn" Style="{StaticResource Flat}" Content="&#x21BB;" Width="26" Height="22" HorizontalAlignment="Right" ToolTip="rescan monitors"/>
      </Grid>
      <Border Grid.Row="1" Style="{StaticResource Card}">
        <Canvas x:Name="MapCanvas" ClipToBounds="True"/>
      </Border>
      <StackPanel Grid.Row="2" Orientation="Horizontal" Margin="2,18,0,8">
        <TextBlock Style="{StaticResource Section}" Text="LAUNCHERS" VerticalAlignment="Center"/>
        <Button x:Name="AddBtn" Style="{StaticResource Flat}" Content="+" Width="26" Height="22" Margin="10,0,0,0" ToolTip="add launcher"/>
      </StackPanel>
      <Border Grid.Row="3" Style="{StaticResource Card}" Padding="8">
        <ScrollViewer VerticalScrollBarVisibility="Auto">
          <StackPanel x:Name="RowsPanel"/>
        </ScrollViewer>
      </Border>
      <Grid Grid.Row="4" Margin="0,14,0,0">
        <StackPanel Orientation="Horizontal" HorizontalAlignment="Left" VerticalAlignment="Center" Margin="2,0,124,0">
          <Grid x:Name="Spinner" Width="14" Height="14" VerticalAlignment="Center" Visibility="Collapsed" RenderTransformOrigin="0.5,0.5">
            <Grid.RenderTransform>
              <RotateTransform Angle="0"/>
            </Grid.RenderTransform>
            <Ellipse Stroke="%BORDER%" StrokeThickness="2"/>
            <Path Data="M 7,1 A 6,6 0 0 1 13,7" Stroke="%TEXT2%" StrokeThickness="2" StrokeStartLineCap="Round" StrokeEndLineCap="Round"/>
          </Grid>
          <TextBlock x:Name="StatusText" Foreground="%TEXT2%" FontSize="11.5" VerticalAlignment="Center" MaxWidth="300" TextWrapping="Wrap" Margin="8,0,0,0"/>
        </StackPanel>
        <Button x:Name="ExportBtn" Style="{StaticResource Primary}" Content="Export" Width="106" Height="34" HorizontalAlignment="Right" ToolTip="delete out\primary_*.lnk and regenerate from launchers"/>
      </Grid>
    </Grid>
  </Grid>
</Window>
'@

foreach ($k in $pal.Keys) { $xaml = $xaml.Replace(('%{0}%' -f $k), $pal[$k]) }
$win = [Windows.Markup.XamlReader]::Parse($xaml)

$script:Win        = $win
$script:MapCanvas  = $win.FindName('MapCanvas')
$script:RescanBtn  = $win.FindName('RescanBtn')
$script:AddBtn     = $win.FindName('AddBtn')
$script:RowsPanel  = $win.FindName('RowsPanel')
$script:StatusText = $win.FindName('StatusText')
$script:ExportBtn  = $win.FindName('ExportBtn')
$script:Spinner    = $win.FindName('Spinner')
$script:SpinnerRot = $script:Spinner.RenderTransform

$spin = New-Object System.Windows.Media.Animation.DoubleAnimation -ArgumentList 0, 360, ([System.Windows.Duration]([TimeSpan]::FromMilliseconds(900)))
$spin.RepeatBehavior = [System.Windows.Media.Animation.RepeatBehavior]::Forever
$script:SpinnerRot.BeginAnimation([System.Windows.Media.RotateTransform]::AngleProperty, $spin)

$bc = New-Object System.Windows.Media.BrushConverter
$script:BrAccBg   = $bc.ConvertFromString($pal.ACCBG)
$script:BrAccFg   = $bc.ConvertFromString($pal.ACCFG)
$script:BrIdle    = $bc.ConvertFromString($pal.SURFSTR)
$script:BrIdleFg  = $bc.ConvertFromString($pal.TEXT2)
$script:BrBorder  = $bc.ConvertFromString($pal.BORDER)
$script:BrSolid   = $bc.ConvertFromString($pal.SOLID)

# acrylic glass (Win11 22H2+): extend the frame, then ask DWM for the
# transient-window backdrop. If unsupported, fall back to a solid window.
Add-Type -Namespace Win32Native -Name Dwm -MemberDefinition @'
[DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int value, int size);
[StructLayout(LayoutKind.Sequential)] public struct MARGINS { public int l; public int r; public int t; public int b; }
[DllImport("dwmapi.dll")] public static extern int DwmExtendFrameIntoClientArea(IntPtr hwnd, ref MARGINS m);
'@
$win.Add_SourceInitialized({
    $hwnd = (New-Object System.Windows.Interop.WindowInteropHelper -ArgumentList $script:Win).Handle
    $dark = 0
    if ($script:Dark) { $dark = 1 }
    [void][Win32Native.Dwm]::DwmSetWindowAttribute($hwnd, 20, [ref]$dark, 4)
    $m = New-Object 'Win32Native.Dwm+MARGINS'
    $m.l = -1; $m.r = -1; $m.t = -1; $m.b = -1
    [void][Win32Native.Dwm]::DwmExtendFrameIntoClientArea($hwnd, [ref]$m)
    $type = 3   # DWMSBT_TRANSIENTWINDOW (acrylic)
    $hr = [Win32Native.Dwm]::DwmSetWindowAttribute($hwnd, 38, [ref]$type, 4)
    if ($hr -ne 0) { $script:Win.Background = $script:BrSolid }
})

$script:Monitors  = @()
$script:ActiveRow = $null

# safety net: surface handler errors in the status line instead of killing the app
$win.Dispatcher.Add_UnhandledException({
    param($s, $e)
    $e.Handled = $true
    try { $script:StatusText.Text = ('Error: {0}' -f $e.Exception.Message) } catch {}
})

function Set-Status([string]$msg) {
    $script:StatusText.Text = $msg
    $script:Win.Dispatcher.Invoke([action] {}, [System.Windows.Threading.DispatcherPriority]::Render)
}

function Show-Spinner { $script:Spinner.Visibility = [System.Windows.Visibility]::Visible }
function Hide-Spinner { $script:Spinner.Visibility = [System.Windows.Visibility]::Collapsed }

# ---- async switch (test run) ----
# WPF animations tick on the UI thread: launch the exe without waiting and poll
# for exit with a DispatcherTimer so the spinner keeps moving.

$script:Busy      = $false
$script:SwitchCtx = $null
$script:SwitchTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:SwitchTimer.Interval = [TimeSpan]::FromMilliseconds(100)

function Start-Switch($mon) {
    Set-Status ('Switching to {0}...' -f $mon.Name)
    Show-Spinner
    $script:Busy = $true
    $proc = Start-Process -FilePath $script:Exe -ArgumentList @('/switch', ('"{0}"' -f $mon.Key)) -PassThru -WindowStyle Hidden
    $script:SwitchCtx = @{ Proc = $proc; Mon = $mon }
    $script:SwitchTimer.Start()
}

$script:SwitchTimer.Add_Tick({
    $ctx = $script:SwitchCtx
    if (-not $ctx) { $script:SwitchTimer.Stop(); return }
    if (-not $ctx.Proc.HasExited) { return }
    $script:SwitchTimer.Stop()
    $script:SwitchCtx = $null
    $script:Busy = $false
    Hide-Spinner
    if ($ctx.Proc.ExitCode -eq 0) { Set-Status ('Primary: {0}' -f $ctx.Mon.Name) }
    else { Set-Status ('Switch failed (exit {0}), see %LOCALAPPDATA%\PrimarySwap\last.log' -f $ctx.Proc.ExitCode) }
    Update-Monitors
})

# ---- monitor arrangement map (like Windows display settings) ----

function Get-ActiveMonitorIndex {
    if (-not $script:ActiveRow) { return -1 }
    $cb = $script:ActiveRow.Children[1]
    return $cb.SelectedIndex
}

function Update-MapSelection {
    $sel = Get-ActiveMonitorIndex
    foreach ($c in $script:MapCanvas.Children) {
        $stack = $c.Child
        $num = $stack.Children[0]
        $dot = $stack.Children[1]
        if ($c.Tag -eq $sel) {
            $c.Background = $script:BrAccBg
            $c.BorderThickness = New-Object System.Windows.Thickness -ArgumentList 0
            $num.Foreground = $script:BrAccFg
            $dot.Fill = $script:BrAccFg
        } else {
            $c.Background = $script:BrIdle
            $c.BorderBrush = $script:BrBorder
            $c.BorderThickness = New-Object System.Windows.Thickness -ArgumentList 1
            $num.Foreground = $script:BrIdleFg
            $dot.Fill = $script:BrIdleFg
        }
    }
}

function Update-MonitorMap {
    $script:MapCanvas.Children.Clear()
    $cw = $script:MapCanvas.ActualWidth
    $ch = $script:MapCanvas.ActualHeight
    if ($cw -lt 40 -or $ch -lt 40) { return }
    if ($script:Monitors.Count -eq 0) { return }
    $minX = ($script:Monitors | ForEach-Object { $_.X }        | Measure-Object -Minimum).Minimum
    $minY = ($script:Monitors | ForEach-Object { $_.Y }        | Measure-Object -Minimum).Minimum
    $maxX = ($script:Monitors | ForEach-Object { $_.X + $_.W } | Measure-Object -Maximum).Maximum
    $maxY = ($script:Monitors | ForEach-Object { $_.Y + $_.H } | Measure-Object -Maximum).Maximum
    $scale = [Math]::Min(($cw - 24) / ($maxX - $minX), ($ch - 24) / ($maxY - $minY))
    $offX = ($cw - ($maxX - $minX) * $scale) / 2
    $offY = ($ch - ($maxY - $minY) * $scale) / 2
    for ($i = 0; $i -lt $script:Monitors.Count; $i++) {
        $m = $script:Monitors[$i]
        $rect = New-Object System.Windows.Controls.Border
        $rect.Width  = [Math]::Max(28, $m.W * $scale - 5)
        $rect.Height = [Math]::Max(22, $m.H * $scale - 5)
        $rect.CornerRadius = New-Object System.Windows.CornerRadius -ArgumentList 7
        $rect.Cursor = [System.Windows.Input.Cursors]::Hand
        $rect.Tag = $i
        $rect.ToolTip = (Get-MonitorLabel $m)
        $stack = New-Object System.Windows.Controls.StackPanel
        $stack.HorizontalAlignment = [System.Windows.HorizontalAlignment]::Center
        $stack.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
        $num = New-Object System.Windows.Controls.TextBlock
        $num.Text = $m.Num
        $num.FontSize = 15
        $num.FontWeight = [System.Windows.FontWeights]::SemiBold
        $num.HorizontalAlignment = [System.Windows.HorizontalAlignment]::Center
        # the current primary carries a small dot under its number
        $dot = New-Object System.Windows.Shapes.Ellipse
        $dot.Width = 4; $dot.Height = 4
        $dot.Margin = New-Object System.Windows.Thickness -ArgumentList 0, 2, 0, 0
        $dot.HorizontalAlignment = [System.Windows.HorizontalAlignment]::Center
        if (-not $m.Primary) { $dot.Visibility = [System.Windows.Visibility]::Hidden }
        [void]$stack.Children.Add($num)
        [void]$stack.Children.Add($dot)
        $rect.Child = $stack
        # plain scriptblock + sender Tag: GetNewClosure() rebinds the block to a
        # dynamic module where $script:* variables do not resolve (crashes on click)
        $rect.Add_MouseLeftButtonUp({ param($s, $e) Select-MapMonitor ([int]$s.Tag) })
        [System.Windows.Controls.Canvas]::SetLeft($rect, $offX + ($m.X - $minX) * $scale)
        [System.Windows.Controls.Canvas]::SetTop($rect, $offY + ($m.Y - $minY) * $scale)
        [void]$script:MapCanvas.Children.Add($rect)
    }
    Update-MapSelection
}

# map click: point the active launcher row at that monitor
function Select-MapMonitor([int]$index) {
    if ($script:RowsPanel.Children.Count -eq 0) { Add-Row '' $script:Monitors[$index].Key; return }
    if (-not $script:ActiveRow) { $script:ActiveRow = $script:RowsPanel.Children[$script:RowsPanel.Children.Count - 1] }
    $cb = $script:ActiveRow.Children[1]
    $cb.SelectedIndex = $index
    Update-MapSelection
}

# ---- launcher rows ----

function Update-RowMonitors($rowGrid) {
    $cb = $rowGrid.Children[1]
    $prevKey = $null
    if ($cb.SelectedIndex -ge 0 -and $cb.Tag) { $prevKey = $cb.Tag[$cb.SelectedIndex].Key }
    $cb.Items.Clear()
    $cb.Tag = $script:Monitors
    foreach ($m in $script:Monitors) { [void]$cb.Items.Add((Get-MonitorLabel $m)) }
    if ($prevKey) {
        for ($i = 0; $i -lt $script:Monitors.Count; $i++) {
            if ($script:Monitors[$i].Key -eq $prevKey) { $cb.SelectedIndex = $i; break }
        }
    }
    if ($cb.SelectedIndex -lt 0 -and $cb.Items.Count -gt 0) { $cb.SelectedIndex = 0 }
}

function Add-Row([string]$name, $monKey) {
    $grid = New-Object System.Windows.Controls.Grid
    $grid.Margin = New-Object System.Windows.Thickness -ArgumentList 2, 3, 2, 3
    # name : monitor = 4 : 6 via star sizing
    $cols = @(
        (New-Object System.Windows.GridLength -ArgumentList 4, ([System.Windows.GridUnitType]::Star)),
        (New-Object System.Windows.GridLength -ArgumentList 8),
        (New-Object System.Windows.GridLength -ArgumentList 6, ([System.Windows.GridUnitType]::Star)),
        (New-Object System.Windows.GridLength -ArgumentList 8),
        (New-Object System.Windows.GridLength -ArgumentList 30),
        (New-Object System.Windows.GridLength -ArgumentList 6),
        (New-Object System.Windows.GridLength -ArgumentList 30)
    )
    foreach ($w in $cols) {
        $cd = New-Object System.Windows.Controls.ColumnDefinition
        $cd.Width = $w
        $grid.ColumnDefinitions.Add($cd)
    }

    $tb = New-Object System.Windows.Controls.TextBox
    $tb.Height = 30
    $tb.Text = $name
    $tb.ToolTip = 'launcher name -> primary_<name>.bat (empty = monitor model)'
    [System.Windows.Controls.Grid]::SetColumn($tb, 0)

    $cb = New-Object System.Windows.Controls.ComboBox
    $cb.Height = 30
    [System.Windows.Controls.Grid]::SetColumn($cb, 2)
    $cb.Add_SelectionChanged({ Update-MapSelection })

    $run = New-Object System.Windows.Controls.Button
    $run.Content = [char]0x25B6
    $run.FontSize = 9
    $run.Height = 30
    $run.Style = $script:Win.Resources['Flat']
    $run.Tag = $grid
    $run.ToolTip = 'switch now'
    [System.Windows.Controls.Grid]::SetColumn($run, 4)
    $run.Add_Click({
        param($s, $e)
        if ($script:Busy) { return }
        $script:ActiveRow = $s.Tag
        Update-MapSelection
        $cb = $s.Tag.Children[1]
        if ($cb.SelectedIndex -lt 0) { Set-Status 'Select a monitor first'; return }
        Start-Switch $cb.Tag[$cb.SelectedIndex]
    })

    $del = New-Object System.Windows.Controls.Button
    $del.Content = '-'
    $del.Height = 30
    $del.Style = $script:Win.Resources['Flat']
    $del.Tag = $grid
    [System.Windows.Controls.Grid]::SetColumn($del, 6)
    $del.Add_Click({
        param($s, $e)
        if ($script:ActiveRow -eq $s.Tag) { $script:ActiveRow = $null }
        $script:RowsPanel.Children.Remove($s.Tag)
        Update-MapSelection
    })

    $grid.Add_PreviewMouseDown({ param($s, $e) $script:ActiveRow = $s; Update-MapSelection })

    [void]$grid.Children.Add($tb)
    [void]$grid.Children.Add($cb)
    [void]$grid.Children.Add($run)
    [void]$grid.Children.Add($del)
    [void]$script:RowsPanel.Children.Add($grid)
    $script:ActiveRow = $grid
    Update-RowMonitors $grid
    if ($monKey) {
        for ($i = 0; $i -lt $script:Monitors.Count; $i++) {
            if ($script:Monitors[$i].Key -eq $monKey) { $cb.SelectedIndex = $i; break }
        }
    }
    Update-MapSelection
}

function Update-Monitors {
    $script:Monitors = @(Get-Monitors)
    foreach ($row in @($script:RowsPanel.Children)) { Update-RowMonitors $row }
    Update-MonitorMap
    Set-Status ('{0} monitor(s) found' -f $script:Monitors.Count)
}

$script:RescanBtn.Add_Click({ Update-Monitors })

$script:AddBtn.Add_Click({ Add-Row '' $null })

$script:ExportBtn.Add_Click({
    if ($script:Busy) { return }
    $rows = @()
    $names = @()
    foreach ($rowGrid in $script:RowsPanel.Children) {
        $tb = $rowGrid.Children[0]
        $cb = $rowGrid.Children[1]
        if ($cb.SelectedIndex -lt 0) { continue }
        $mon = $cb.Tag[$cb.SelectedIndex]
        $name = Convert-ToFileName $tb.Text
        if (-not $name) { $name = Suggest-Name $mon $names }
        if ($names -contains $name) { Set-Status ('Duplicate launcher name: {0}' -f $name); return }
        $names += $name
        $rows += @{ Name = $name; Mon = $mon }
    }
    if ($rows.Count -eq 0) { Set-Status 'No launchers to export'; return }
    $res = Export-Launchers $rows
    Save-Presets $rows
    Set-Status ('Removed {0} old, wrote {1}: {2}' -f $res.Removed, $res.Written.Count,
        (($res.Written | ForEach-Object { Split-Path $_ -Leaf }) -join ', '))
})

# ---------- startup ----------

$win.Add_ContentRendered({
    Update-Monitors
    $saved = Get-SavedPresets
    if ($saved -and $saved.presets) {
        foreach ($p in @($saved.presets)) { Add-Row ([string]$p.name) ([string]$p.key) }
    } elseif ($script:RowsPanel.Children.Count -eq 0) {
        $taken = @()
        foreach ($m in $script:Monitors) {
            $n = Suggest-Name $m $taken
            $taken += $n
            Add-Row $n $m.Key
        }
    }
})

if ($SmokeTest) {
    function Save-Png([string]$path) {
        # render the content root, not the window: Window.ActualHeight includes
        # the title bar, which would leave an empty band at the bottom
        $root = $script:Win.Content
        $rtb = New-Object System.Windows.Media.Imaging.RenderTargetBitmap -ArgumentList ([int][Math]::Ceiling($root.ActualWidth)), ([int][Math]::Ceiling($root.ActualHeight)), 96, 96, ([System.Windows.Media.PixelFormats]::Pbgra32)
        $rtb.Render($root)
        $enc = New-Object System.Windows.Media.Imaging.PngBitmapEncoder
        $enc.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($rtb))
        $fs = [System.IO.File]::Create($path)
        $enc.Save($fs)
        $fs.Dispose()
    }
    # acrylic is composed by DWM, not WPF, so render over the solid color
    $win.Background = $script:BrSolid
    $win.Content.Background = $script:BrSolid
    $win.WindowStartupLocation = 'Manual'
    $win.Left = -32000
    $win.Top = -32000
    $win.ShowInTaskbar = $false
    $win.Show()
    # ApplicationIdle drains the queue incl. ContentRendered (startup scan)
    $win.Dispatcher.Invoke([action] {}, [System.Windows.Threading.DispatcherPriority]::ApplicationIdle)
    if ($Shot) { Save-Png $Shot }

    # interaction self-test: raise real routed events against the handlers
    try {
        if ($script:RowsPanel.Children.Count -eq 0) { Write-Output 'ROWS FAIL: no default rows' }

        # map click: select a monitor different from the active row's current one
        $target = $null
        foreach ($r in $script:MapCanvas.Children) {
            if ($r.Tag -ne (Get-ActiveMonitorIndex)) { $target = $r; break }
        }
        if ($target) {
            $want = [int]$target.Tag
            $me = New-Object System.Windows.Input.MouseButtonEventArgs -ArgumentList ([System.Windows.Input.Mouse]::PrimaryDevice), 0, ([System.Windows.Input.MouseButton]::Left)
            $me.RoutedEvent = [System.Windows.UIElement]::MouseLeftButtonUpEvent
            $target.RaiseEvent($me)
            if ((Get-ActiveMonitorIndex) -eq $want) { Write-Output 'MAP CLICK OK' }
            else { Write-Output ('MAP CLICK FAIL: selected {0}, wanted {1}' -f (Get-ActiveMonitorIndex), $want) }
        }

        # add + delete row
        $before = $script:RowsPanel.Children.Count
        $script:AddBtn.RaiseEvent((New-Object System.Windows.RoutedEventArgs -ArgumentList ([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
        if ($script:RowsPanel.Children.Count -eq ($before + 1)) { Write-Output 'ROW ADD OK' }
        else { Write-Output 'ROW ADD FAIL' }
        $delBtn = $script:RowsPanel.Children[$script:RowsPanel.Children.Count - 1].Children[3]
        $delBtn.RaiseEvent((New-Object System.Windows.RoutedEventArgs -ArgumentList ([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
        if ($script:RowsPanel.Children.Count -eq $before) { Write-Output 'ROW DELETE OK' }
        else { Write-Output 'ROW DELETE FAIL' }

        # export into a sandbox out dir, with stale launchers that must be swept
        $script:OutDir = Join-Path $env:TEMP ('pswap_smoke_{0}' -f ([guid]::NewGuid().ToString('N').Substring(0, 8)))
        $script:PresetFile = Join-Path $script:OutDir 'presets.json'
        New-Item -ItemType Directory -Force $script:OutDir | Out-Null
        Set-Content -Path (Join-Path $script:OutDir 'primary_stale.bat') -Value '@echo off'
        Set-Content -Path (Join-Path $script:OutDir 'primary_stale.lnk') -Value 'x'
        $script:ExportBtn.RaiseEvent((New-Object System.Windows.RoutedEventArgs -ArgumentList ([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
        $lnks = @(Get-ChildItem -Path $script:OutDir -Filter 'primary_*.lnk' -File | Where-Object { $_.Name -ne 'primary_stale.lnk' })
        $stale = @(Get-ChildItem -Path $script:OutDir -File | Where-Object { $_.Name -match '^primary_stale\.(bat|lnk)$' })
        if ($lnks.Count -eq $script:RowsPanel.Children.Count -and $stale.Count -eq 0) { Write-Output 'EXPORT SWEEP OK' }
        else { Write-Output ('EXPORT SWEEP FAIL: {0} lnk(s), stale={1}' -f $lnks.Count, $stale.Count) }
        $body = ''
        if ($lnks.Count -gt 0) {
            $sc = (New-Object -ComObject WScript.Shell).CreateShortcut($lnks[0].FullName)
            $body = ('{0} {1}' -f $sc.TargetPath, $sc.Arguments)
        }
        if ($body -match '/switch "[^"]+"' -and $body -match 'PrimarySwap\.exe') { Write-Output 'EXPORT BODY OK' }
        else { Write-Output ('EXPORT BODY FAIL: {0}' -f $body) }
        if (Test-Path $script:PresetFile) { Write-Output 'PRESETS OK' }
        else { Write-Output 'PRESETS FAIL' }
        Remove-Item $script:OutDir -Recurse -Force -ErrorAction SilentlyContinue
    } catch {
        Write-Output ('INTERACTION FAIL: {0}' -f $_.Exception.Message)
    }
    $win.Close()
    Write-Output 'SMOKE OK'
    exit 0
}

[void]$win.ShowDialog()

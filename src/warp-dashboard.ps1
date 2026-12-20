<# WARP Auto-Rotate - LABISTA dashboard (WPF, native Windows PowerShell 5.1).

   A live front end over the verified engine:
     - reads real state through warp-status.ps1 -Json (background runspace)
     - ROTATE NOW calls request-rotate.ps1 and tracks rotations.log
     - no console window, no extra dependencies, pure ASCII source

   Installed to %ProgramData%\WarpAutoReset\warp-dashboard.ps1 (read-only for
   users; the engine scripts keep their own ACL). #>
[CmdletBinding()]
param(
    [int]$RefreshSeconds = 5
)

$ErrorActionPreference = 'Stop'

Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase

$here          = $PSScriptRoot
$statusScript  = Join-Path $here 'warp-status.ps1'
$requestScript = Join-Path $here 'request-rotate.ps1'
$iconPath      = Join-Path $here 'warp.ico'
$rotateLog     = Join-Path $here 'rotations.log'
$watcherLog    = Join-Path $env:LOCALAPPDATA 'WarpAutoReset\watcher.log'
$versionFile   = Join-Path $here 'VERSION'
$stateFile     = Join-Path $env:LOCALAPPDATA 'WarpAutoReset\update-state.json'
$checkScript   = Join-Path $here 'warp-update-check.ps1'
$rotateDetail  = Join-Path $here 'rotate-detail.log'
$updateLogFile = Join-Path $here 'update.log'
$settingsFile  = Join-Path $env:LOCALAPPDATA 'WarpAutoReset\settings.json'

if (-not (Test-Path $statusScript)) {
    [void][System.Windows.MessageBox]::Show("WARP Auto-Rotate runtime not found in:`n$here", 'LABISTA')
    exit 1
}

# ---- single instance -------------------------------------------------------
$created = $false
$script:mutex = New-Object System.Threading.Mutex($true, 'Local\WarpAutoResetDashboard', [ref]$created)
if (-not $created) { exit 0 }

# ---- XAML (ASCII only; glyphs are character entities) ----------------------
$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="LABISTA - WARP Auto-Rotate" Width="960" Height="660"
        WindowStyle="None" ResizeMode="NoResize" WindowStartupLocation="CenterScreen"
        FontFamily="Segoe UI" UseLayoutRounding="True" SnapsToDevicePixels="True"
        TextOptions.TextFormattingMode="Display">
  <Window.Background>
    <LinearGradientBrush StartPoint="0,0" EndPoint="1,1">
      <GradientStop Color="#0A1522" Offset="0"/>
      <GradientStop Color="#05090F" Offset="1"/>
    </LinearGradientBrush>
  </Window.Background>
  <Window.Resources>
    <Style x:Key="WinBtn" TargetType="Button">
      <Setter Property="Width" Value="40"/>
      <Setter Property="Height" Value="34"/>
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="Foreground" Value="#8FA6BC"/>
      <Setter Property="FontSize" Value="12"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Focusable" Value="False"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="b" Background="{TemplateBinding Background}" CornerRadius="6">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="b" Property="Background" Value="#16283C"/>
                <Setter Property="Foreground" Value="#FFFFFF"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="WinBtnClose" TargetType="Button" BasedOn="{StaticResource WinBtn}">
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="b" Background="{TemplateBinding Background}" CornerRadius="6">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="b" Property="Background" Value="#E5484D"/>
                <Setter Property="Foreground" Value="#FFFFFF"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="AccentButton" TargetType="Button">
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="b" CornerRadius="12">
              <Border.Background>
                <LinearGradientBrush StartPoint="0,0" EndPoint="1,1">
                  <GradientStop Color="#5AE9FF" Offset="0"/>
                  <GradientStop Color="#2AA6FF" Offset="1"/>
                </LinearGradientBrush>
              </Border.Background>
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="b" Property="Opacity" Value="0.9"/>
              </Trigger>
              <Trigger Property="IsPressed" Value="True">
                <Setter TargetName="b" Property="Opacity" Value="0.78"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter TargetName="b" Property="Opacity" Value="0.45"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="GhostButton" TargetType="Button">
      <Setter Property="Foreground" Value="#8FA9C2"/>
      <Setter Property="FontSize" Value="10.5"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Padding" Value="12,6"/>
      <Setter Property="Focusable" Value="False"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="b" Background="#0D1A28" BorderBrush="#1E3550" BorderThickness="1" CornerRadius="8" Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="b" Property="BorderBrush" Value="#3AA9D8"/>
                <Setter Property="Foreground" Value="#E6F1FB"/>
              </Trigger>
              <Trigger Property="IsPressed" Value="True">
                <Setter TargetName="b" Property="Background" Value="#12283C"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter TargetName="b" Property="Opacity" Value="0.45"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style TargetType="ScrollBar">
      <Setter Property="Width" Value="6"/>
      <Setter Property="MinWidth" Value="6"/>
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ScrollBar">
            <Grid Background="Transparent">
              <Track x:Name="PART_Track" IsDirectionReversed="True">
                <Track.DecreaseRepeatButton>
                  <RepeatButton Command="ScrollBar.PageUpCommand" Focusable="False">
                    <RepeatButton.Template>
                      <ControlTemplate TargetType="RepeatButton"><Border Background="Transparent"/></ControlTemplate>
                    </RepeatButton.Template>
                  </RepeatButton>
                </Track.DecreaseRepeatButton>
                <Track.IncreaseRepeatButton>
                  <RepeatButton Command="ScrollBar.PageDownCommand" Focusable="False">
                    <RepeatButton.Template>
                      <ControlTemplate TargetType="RepeatButton"><Border Background="Transparent"/></ControlTemplate>
                    </RepeatButton.Template>
                  </RepeatButton>
                </Track.IncreaseRepeatButton>
                <Track.Thumb>
                  <Thumb>
                    <Thumb.Template>
                      <ControlTemplate TargetType="Thumb"><Border Background="#24425E" CornerRadius="3" Margin="1,0"/></ControlTemplate>
                    </Thumb.Template>
                  </Thumb>
                </Track.Thumb>
              </Track>
            </Grid>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <DataTemplate x:Key="HistoryRow">
      <Border BorderBrush="#101F30" BorderThickness="0,0,0,1">
        <Grid Height="33">
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="146"/>
            <ColumnDefinition Width="230"/>
            <ColumnDefinition Width="30"/>
            <ColumnDefinition Width="230"/>
            <ColumnDefinition Width="*"/>
          </Grid.ColumnDefinitions>
          <TextBlock Text="{Binding Time}" Foreground="#667F97" FontFamily="Consolas" FontSize="11.5" VerticalAlignment="Center"/>
          <TextBlock Grid.Column="1" Text="{Binding From}" Foreground="#D9E9F8" FontFamily="Consolas" FontSize="12" VerticalAlignment="Center" TextTrimming="CharacterEllipsis"/>
          <TextBlock Grid.Column="2" Text="&#x2192;" Foreground="#3F5C78" FontSize="12" VerticalAlignment="Center" HorizontalAlignment="Center"/>
          <TextBlock Grid.Column="3" Text="{Binding To}" Foreground="#D9E9F8" FontFamily="Consolas" FontSize="12" VerticalAlignment="Center" TextTrimming="CharacterEllipsis"/>
          <Border Grid.Column="4" HorizontalAlignment="Right" VerticalAlignment="Center" Background="{Binding BadgeBg}" BorderBrush="{Binding BadgeBorder}" BorderThickness="1" CornerRadius="9" Padding="9,2">
            <TextBlock Text="{Binding Badge}" Foreground="{Binding BadgeFg}" FontSize="10" FontWeight="SemiBold"/>
          </Border>
        </Grid>
      </Border>
    </DataTemplate>
  </Window.Resources>

  <Border BorderBrush="#1A2E46" BorderThickness="1">
    <Grid>
      <Grid.RowDefinitions>
        <RowDefinition Height="54"/>
        <RowDefinition Height="Auto"/>
        <RowDefinition Height="Auto"/>
        <RowDefinition Height="Auto"/>
        <RowDefinition Height="*"/>
        <RowDefinition Height="34"/>
      </Grid.RowDefinitions>

      <Border x:Name="TitleBar" Grid.Row="0" Background="#08131F" BorderBrush="#132335" BorderThickness="0,0,0,1">
        <Grid>
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="Auto"/>
            <ColumnDefinition Width="*"/>
            <ColumnDefinition Width="Auto"/>
            <ColumnDefinition Width="Auto"/>
          </Grid.ColumnDefinitions>
          <StackPanel Grid.Column="0" Orientation="Horizontal" Margin="18,0,0,0" VerticalAlignment="Center">
            <Canvas Width="24" Height="24" VerticalAlignment="Center">
              <Path Data="M12,2 L22,12 L12,22 L2,12 Z" Stroke="#45E3FF" StrokeThickness="1.7" StrokeLineJoin="Round" Fill="#0E2233"/>
              <Ellipse Width="6" Height="6" Fill="#45E3FF" Canvas.Left="9" Canvas.Top="9"/>
            </Canvas>
            <TextBlock Text="L A B I S T A" Foreground="#F2F8FF" FontSize="15" FontWeight="Bold" Margin="10,0,0,0" VerticalAlignment="Center"/>
            <Rectangle Width="1" Height="16" Fill="#1E3550" Margin="14,0,0,0" VerticalAlignment="Center"/>
            <TextBlock Text="WARP AUTO-ROTATE" Foreground="#647E97" FontSize="10.5" FontWeight="SemiBold" Margin="12,0,0,0" VerticalAlignment="Center"/>
          </StackPanel>
          <Border x:Name="StatusPill" Grid.Column="2" CornerRadius="11" Background="#12202E" BorderBrush="#22384F" BorderThickness="1" Padding="11,5" Margin="0,0,10,0" VerticalAlignment="Center">
            <StackPanel Orientation="Horizontal">
              <Ellipse x:Name="StatusDot" Width="7" Height="7" Fill="#6E869D" VerticalAlignment="Center"/>
              <TextBlock x:Name="StatusText" Text="WAITING" Foreground="#8FA9C2" FontSize="10.5" FontWeight="Bold" Margin="7,0,0,0"/>
            </StackPanel>
          </Border>
          <StackPanel Grid.Column="3" Orientation="Horizontal" Margin="0,0,8,0" VerticalAlignment="Center">
            <Button x:Name="MinBtn" Style="{StaticResource WinBtn}" Content="&#x2014;" ToolTip="Minimize"/>
            <Button x:Name="CloseBtn" Style="{StaticResource WinBtnClose}" Content="&#x2715;" Margin="4,0,0,0" ToolTip="Close"/>
          </StackPanel>
        </Grid>
      </Border>

      <Border Grid.Row="1" Margin="22,20,22,0" Background="#0B141F" BorderBrush="#172A3F" BorderThickness="1" CornerRadius="14" Padding="22,16,22,14">
        <Grid>
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="*"/>
            <ColumnDefinition Width="Auto"/>
          </Grid.ColumnDefinitions>
          <StackPanel Grid.Column="0">
            <TextBlock Text="CURRENT EGRESS IP" Foreground="#6E869D" FontSize="10.5" FontWeight="SemiBold"/>
            <TextBlock x:Name="EgressIp" Text="checking..." Foreground="#F2F8FF" FontFamily="Consolas" FontSize="38" FontWeight="Bold" Margin="0,2,0,8"/>
            <StackPanel Orientation="Horizontal">
              <Border x:Name="RouteBadge" Background="#0E1B29" BorderBrush="#22384F" BorderThickness="1" CornerRadius="10" Padding="10,4">
                <StackPanel Orientation="Horizontal">
                  <Ellipse x:Name="RouteDot" Width="6" Height="6" Fill="#6E869D" VerticalAlignment="Center"/>
                  <TextBlock x:Name="RouteText" Text="ROUTE ..." Foreground="#8FA9C2" FontSize="10.5" FontWeight="SemiBold" Margin="6,0,0,0"/>
                </StackPanel>
              </Border>
              <Border x:Name="WarpChip" Background="#0E1B29" BorderBrush="#22384F" BorderThickness="1" CornerRadius="10" Padding="10,4" Margin="8,0,0,0">
                <StackPanel Orientation="Horizontal">
                  <Ellipse x:Name="WarpDot" Width="6" Height="6" Fill="#6E869D" VerticalAlignment="Center"/>
                  <TextBlock x:Name="WarpText" Text="WARP ..." Foreground="#8FA9C2" FontSize="10.5" FontWeight="SemiBold" Margin="6,0,0,0"/>
                </StackPanel>
              </Border>
              <Button x:Name="CopyBtn" Style="{StaticResource GhostButton}" Content="COPY IP" Margin="10,0,0,0" Padding="10,4" ToolTip="Copy the current egress IP"/>
            </StackPanel>
          </StackPanel>
          <StackPanel Grid.Column="1" VerticalAlignment="Center" Margin="24,0,0,0">
            <Button x:Name="RotateBtn" Style="{StaticResource AccentButton}" Width="212" Height="56">
              <TextBlock x:Name="RotateLabel" Text="ROTATE NOW" Foreground="#04131D" FontSize="15" FontWeight="Bold"/>
            </Button>
            <TextBlock x:Name="RotateHint" Text="fresh exit IP - takes about 30s" Foreground="#6E869D" FontSize="11.5" Margin="0,8,0,0" HorizontalAlignment="Center" TextAlignment="Center" Width="236" TextWrapping="Wrap" MinHeight="30"/>
          </StackPanel>
        </Grid>
      </Border>

      <Grid Grid.Row="2" Margin="22,14,22,0">
        <Grid.ColumnDefinitions>
          <ColumnDefinition Width="*"/>
          <ColumnDefinition Width="*"/>
          <ColumnDefinition Width="*"/>
          <ColumnDefinition Width="1.25*"/>
        </Grid.ColumnDefinitions>

        <Border Grid.Column="0" Margin="0,0,12,0" Background="#0B141F" BorderBrush="#172A3F" BorderThickness="1" CornerRadius="12" Padding="16,11">
          <StackPanel>
            <TextBlock Text="ROTATIONS" Foreground="#6E869D" FontSize="10.5" FontWeight="SemiBold"/>
            <TextBlock x:Name="StatTotal" Text="0" Foreground="#F2F8FF" FontSize="26" FontWeight="Bold" Margin="0,1,0,0"/>
            <TextBlock Text="all time" Foreground="#5F7891" FontSize="11" TextTrimming="CharacterEllipsis"/>
          </StackPanel>
        </Border>

        <Border Grid.Column="1" Margin="0,0,12,0" Background="#0B141F" BorderBrush="#172A3F" BorderThickness="1" CornerRadius="12" Padding="16,11">
          <StackPanel>
            <TextBlock Text="TODAY" Foreground="#6E869D" FontSize="10.5" FontWeight="SemiBold"/>
            <TextBlock x:Name="StatToday" Text="0" Foreground="#F2F8FF" FontSize="26" FontWeight="Bold" Margin="0,1,0,0"/>
            <TextBlock Text="since midnight" Foreground="#5F7891" FontSize="11" TextTrimming="CharacterEllipsis"/>
          </StackPanel>
        </Border>

        <Border Grid.Column="2" Margin="0,0,12,0" Background="#0B141F" BorderBrush="#172A3F" BorderThickness="1" CornerRadius="12" Padding="16,11">
          <StackPanel>
            <TextBlock Text="WATCHER" Foreground="#6E869D" FontSize="10.5" FontWeight="SemiBold"/>
            <TextBlock x:Name="StatWatcher" Text="..." Foreground="#8FA9C2" FontSize="20" FontWeight="Bold" Margin="0,4,0,1"/>
            <TextBlock x:Name="StatWatcherSub" Text="checking" Foreground="#5F7891" FontSize="11" TextTrimming="CharacterEllipsis"/>
          </StackPanel>
        </Border>

        <Border Grid.Column="3" Background="#0B141F" BorderBrush="#172A3F" BorderThickness="1" CornerRadius="12" Padding="16,11">
          <StackPanel>
            <TextBlock Text="LAST ROTATION" Foreground="#6E869D" FontSize="10.5" FontWeight="SemiBold"/>
            <TextBlock x:Name="StatLast" Text="-" Foreground="#F2F8FF" FontFamily="Consolas" FontSize="18" FontWeight="Bold" Margin="0,4,0,2"/>
            <TextBlock x:Name="StatLastSub" Text="none yet" Foreground="#5F7891" FontSize="11" TextTrimming="CharacterEllipsis"/>
          </StackPanel>
        </Border>
      </Grid>

      <Grid Grid.Row="3" Margin="22,12,22,0">
        <Grid.ColumnDefinitions>
          <ColumnDefinition Width="Auto"/>
          <ColumnDefinition Width="*"/>
        </Grid.ColumnDefinitions>
        <StackPanel Grid.Column="0" Orientation="Horizontal">
          <Border x:Name="TaskRotateChip" Background="#0A1622" BorderBrush="#16293D" BorderThickness="1" CornerRadius="10" Padding="10,4">
            <StackPanel Orientation="Horizontal">
              <Ellipse x:Name="TaskRotateDot" Width="6" Height="6" Fill="#6E869D" VerticalAlignment="Center"/>
              <TextBlock x:Name="TaskRotateText" Text="WarpRotate ..." Foreground="#8FA9C2" FontSize="11" Margin="6,0,0,0"/>
            </StackPanel>
          </Border>
          <Border x:Name="TaskWatcherChip" Background="#0A1622" BorderBrush="#16293D" BorderThickness="1" CornerRadius="10" Padding="10,4" Margin="8,0,0,0">
            <StackPanel Orientation="Horizontal">
              <Ellipse x:Name="TaskWatcherDot" Width="6" Height="6" Fill="#6E869D" VerticalAlignment="Center"/>
              <TextBlock x:Name="TaskWatcherText" Text="WarpAutoReset ..." Foreground="#8FA9C2" FontSize="11" Margin="6,0,0,0"/>
            </StackPanel>
          </Border>
        </StackPanel>
        <TextBlock Grid.Column="1" Text="auto-rotates on limit - types continue after a fresh IP" Foreground="#4F657B" FontSize="11" HorizontalAlignment="Right" VerticalAlignment="Center"/>
      </Grid>

      <Border Grid.Row="4" Margin="22,12,22,0" Background="#0B141F" BorderBrush="#172A3F" BorderThickness="1" CornerRadius="14" Padding="20,12,12,10">
        <Grid>
          <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
          </Grid.RowDefinitions>
          <Grid Grid.Row="0" Margin="0,0,8,8">
            <TextBlock Text="ROTATION HISTORY" Foreground="#6E869D" FontSize="10.5" FontWeight="SemiBold"/>
            <TextBlock x:Name="HistoryMeta" Text="" Foreground="#42586E" FontSize="10.5" HorizontalAlignment="Right"/>
          </Grid>
          <ScrollViewer Grid.Row="1" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled" Padding="0,0,6,0">
            <Grid>
              <ItemsControl x:Name="HistoryList" ItemTemplate="{StaticResource HistoryRow}"/>
              <TextBlock x:Name="HistoryEmpty" Text="No rotations recorded yet. Hit ROTATE NOW to pull a fresh exit IP." Foreground="#5F7891" FontSize="12" HorizontalAlignment="Center" VerticalAlignment="Center" Visibility="Collapsed"/>
            </Grid>
          </ScrollViewer>
        </Grid>
      </Border>

      <Grid Grid.Row="5" Margin="24,0,16,0">
        <TextBlock x:Name="FooterBrand" Text="LABISTA  &#x00B7;  WARP AUTO-ROTATE" Foreground="#42586E" FontSize="10" VerticalAlignment="Center"/>
        <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" VerticalAlignment="Center">
          <TextBlock x:Name="UpdateText" Text="" Foreground="#5F7891" FontSize="10" VerticalAlignment="Center" Margin="0,0,8,0"/>
          <Button x:Name="FeedbackBtn" Style="{StaticResource GhostButton}" Content="FEEDBACK" Padding="8,3" Margin="0,0,8,0" ToolTip="Open the results and feedback thread on GitHub" VerticalAlignment="Center"/>
          <Button x:Name="DiagBtn" Style="{StaticResource GhostButton}" Content="DIAGNOSE" Padding="8,3" Margin="0,0,8,0" ToolTip="Copy diagnostics to clipboard (version, tasks, logs)" VerticalAlignment="Center"/>
          <Button x:Name="CheckBtn" Style="{StaticResource GhostButton}" Content="CHECK" Padding="8,3" Margin="0,0,12,0" ToolTip="Check for updates" VerticalAlignment="Center"/>
          <TextBlock x:Name="FooterUpdated" Text="starting..." Foreground="#42586E" FontSize="10" VerticalAlignment="Center"/>
        </StackPanel>
      </Grid>
    </Grid>
  </Border>
</Window>
'@

$win = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader ([xml]$xaml)))
if (Test-Path $iconPath) {
    # OnLoad reads the icon into memory and closes the file: the dashboard must
    # never hold warp.ico open, or a silent update could not replace it.
    try {
        $icoStream = [System.IO.File]::OpenRead($iconPath)
        try {
            $icoFrame = [System.Windows.Media.Imaging.BitmapFrame]::Create($icoStream,
                [System.Windows.Media.Imaging.BitmapCreateOptions]::None,
                [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad)
            $icoFrame.Freeze()
            $win.Icon = $icoFrame
        } finally { $icoStream.Dispose() }
    } catch { }
}

function Ui([string]$name) { return $win.FindName($name) }

# ---- brushes + palette -----------------------------------------------------
$script:bc = New-Object System.Windows.Media.BrushConverter
$script:BrushCache = @{}
function Br([string]$hex) {
    if (-not $script:BrushCache.ContainsKey($hex)) {
        $b = $script:bc.ConvertFromString($hex)
        if ($b -is [System.Windows.Freezable]) { $b.Freeze() }
        $script:BrushCache[$hex] = $b
    }
    return $script:BrushCache[$hex]
}
$script:C = @{
    Green = '#37E6A4'; GreenBg = '#0C2A22'; GreenBorder = '#1F6B52'
    Amber = '#FFB547'; AmberBg = '#2B2210'; AmberBorder = '#6B5220'
    Red   = '#FF5E6C'; RedBg   = '#2B1218'; RedBorder   = '#6B2632'
    Cyan  = '#45E3FF'
    Muted = '#8FA9C2'; Sub = '#5F7891'; ChipBg  = '#0E1B29'; ChipBorder  = '#22384F'
}

$script:appVersion = '0.0.0'
try { if (Test-Path -LiteralPath $versionFile) { $script:appVersion = ([IO.File]::ReadAllText($versionFile)).Trim() } } catch { }
if ($script:appVersion) {
    (Ui 'FooterBrand').Text = "LABISTA  $([char]0x00B7)  WARP AUTO-ROTATE  $([char]0x00B7)  v$($script:appVersion)"
}

function Set-Pill($border, $dot, $tb, [string]$text, [string]$fg, [string]$bg, [string]$brd) {
    $border.Background = Br $bg
    $border.BorderBrush = Br $brd
    if ($dot) { $dot.Fill = Br $fg }
    $tb.Text = $text
    $tb.Foreground = Br $fg
}

function Read-Rotations {
    $rows = @()
    if (Test-Path $rotateLog) {
        try {
            foreach ($line in [IO.File]::ReadAllLines($rotateLog)) {
                if ($line -match '^(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d)\s+(\S+)\s+->\s+(\S+)\s*$') {
                    $rows += [pscustomobject]@{ Time = $matches[1]; From = $matches[2]; To = $matches[3] }
                }
            }
        } catch { }
    }
    return $rows
}

function Get-WatcherLogLines {
    if (-not (Test-Path $watcherLog)) { return @() }
    try { return @([IO.File]::ReadAllLines($watcherLog)) } catch { return @() }
}

function Add-TailLines {
    param($List, [string]$Path, [int]$Count)
    if (-not (Test-Path -LiteralPath $Path)) { [void]$List.Add('(missing)'); return }
    try {
        $lines = @([IO.File]::ReadAllLines($Path))
        $skip = [Math]::Max(0, $lines.Count - $Count)
        foreach ($l in @($lines | Select-Object -Skip $skip)) { [void]$List.Add([string]$l) }
    } catch { [void]$List.Add('(unreadable)') }
}

function Get-DiagnosticsText {
    $o = New-Object System.Collections.Generic.List[string]
    [void]$o.Add('WARP AutoReset diagnostics')
    [void]$o.Add(("generated : {0}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')))
    [void]$o.Add(("version   : {0}" -f $script:appVersion))
    try {
        $cv = Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction Stop
        [void]$o.Add(("windows   : {0} (build {1})" -f [string]$cv.ProductName, [string]$cv.CurrentBuild))
    } catch {
        [void]$o.Add(("windows   : {0}" -f [Environment]::OSVersion.VersionString))
    }
    $s = $script:lastSnap
    if ($s) {
        $w = if ($null -ne $s.WatcherPid) { "running pid $($s.WatcherPid) up $($s.WatcherUp)" } else { 'not running' }
        [void]$o.Add(("watcher   : {0}" -f $w))
        [void]$o.Add(("egress    : {0}  route={1}  warp={2}" -f $s.Egress, $s.WarpRoute, $s.Warp))
        [void]$o.Add(("tasks     : WarpRotate={0} WarpAutoReset={1}" -f $s.RotateTask, $s.WatcherTask))
        [void]$o.Add(("rotations : total={0} today={1} week={2} last={3} {4}->{5}" -f $s.TotalRotates, $s.TodayRotates, $s.WeekRotates, $s.LastRotate, $s.LastFrom, $s.LastTo))
    } else {
        [void]$o.Add('watcher   : snapshot not ready')
    }
    try { [void]$o.Add(("update    : WarpUpdateApply={0}" -f (Get-ScheduledTask -TaskName 'WarpUpdateApply' -ErrorAction Stop).State)) }
    catch { [void]$o.Add('update    : WarpUpdateApply=missing') }
    [void]$o.Add('')
    [void]$o.Add('--- update-state.json')
    if (Test-Path -LiteralPath $stateFile) {
        try { [void]$o.Add(([IO.File]::ReadAllText($stateFile)).Trim()) } catch { [void]$o.Add('(unreadable)') }
    } else { [void]$o.Add('(missing)') }
    [void]$o.Add('')
    [void]$o.Add('--- watcher.log (last 15)')
    $wl = @(Get-WatcherLogLines)
    $skip = [Math]::Max(0, $wl.Count - 15)
    foreach ($l in @($wl | Select-Object -Skip $skip)) { [void]$o.Add([string]$l) }
    [void]$o.Add('')
    [void]$o.Add('--- rotations.log (last 8)')
    Add-TailLines $o $rotateLog 8
    [void]$o.Add('')
    [void]$o.Add('--- rotate-detail.log (last 12)')
    Add-TailLines $o $rotateDetail 12
    [void]$o.Add('')
    [void]$o.Add('--- update.log (last 10)')
    Add-TailLines $o $updateLogFile 10
    [void]$o.Add('')
    [void]$o.Add('--- settings.json')
    if (Test-Path -LiteralPath $settingsFile) {
        try { [void]$o.Add(([IO.File]::ReadAllText($settingsFile)).Trim()) } catch { [void]$o.Add('(unreadable)') }
    } else { [void]$o.Add('(missing)') }
    return ($o -join "`r`n")
}

# ---- state -----------------------------------------------------------------
$script:lastSnap      = $null
$script:ps            = $null
$script:async         = $null
$script:nextSnap      = [datetime]::MinValue
$script:rotating      = $false
$script:rotateStart   = $null
$script:rotateBaseline = 0
$script:rotateLogStart = 0
$script:copyResetAt   = $null
$script:diagResetAt   = $null
$script:statusCode    = [IO.File]::ReadAllText($statusScript)
$script:checking      = $false
$script:checkUntil    = $null
$script:checkStateRaw = ''
$script:nextBadge     = [datetime]::MinValue
$script:frame         = 0

# ---- snapshot runspace -----------------------------------------------------
function Start-Snapshot {
    if ($script:ps) { return }
    $ps = $null
    try {
        $ps = [powershell]::Create()
        [void]$ps.AddScript('param($code, $dir) & ([scriptblock]::Create($code)) -Json -BaseDir $dir').AddArgument($script:statusCode).AddArgument($here)
        $script:async = $ps.BeginInvoke()
        $script:ps = $ps
    } catch {
        if ($ps) { try { $ps.Dispose() } catch { } }
        $script:ps = $null
        $script:nextSnap = (Get-Date).AddSeconds(3)
    }
}

function Complete-Snapshot {
    $ps = $script:ps
    $out = ''
    try { $out = ($ps.EndInvoke($script:async) | Out-String).Trim() }
    catch { $out = '' }
    finally {
        try { $ps.Dispose() } catch { }
        $script:ps = $null
        $script:async = $null
    }
    if ($out) {
        try {
            $snap = $out | ConvertFrom-Json
            Apply-Snapshot $snap
            return $true
        } catch {
            try { (Ui 'FooterUpdated').Text = 'status error: ' + $_.Exception.Message } catch { }
        }
    }
    return $false
}

# ---- footer update badge ---------------------------------------------------
function Update-FooterBadge {
    if ($script:checking) {
        (Ui 'UpdateText').Text = 'checking...'
        (Ui 'UpdateText').Foreground = Br $script:C.Cyan
        return
    }
    $txt = ''
    $color = $script:C.Sub
    if (Test-Path -LiteralPath $stateFile) {
        try {
            $st = [IO.File]::ReadAllText($stateFile) | ConvertFrom-Json
            $ver = [string]$st.LatestVersion
            switch ([string]$st.State) {
                'applying'  { if ($ver) { $txt = "updating to v$ver..."; $color = $script:C.Cyan } }
                'available' { if ($ver) { $txt = "update v$ver ready"; $color = $script:C.Amber } }
                'failed'    { if ($st.FailedVersion) { $txt = "update v$($st.FailedVersion) failed"; $color = $script:C.Red } }
                'manual'    { if ($ver) { $txt = "manual update required: v$ver"; $color = $script:C.Amber } }
                default {
                    if ($st.LastResult -eq 'ok' -and $st.LastResultVersion) {
                        $txt = "updated to v$($st.LastResultVersion)"
                        $color = $script:C.Green
                    } elseif ($ver -and $ver -eq $script:appVersion) {
                        $txt = 'up to date'
                        $color = $script:C.Sub
                    }
                }
            }
        } catch { }
    }
    (Ui 'UpdateText').Text = $txt
    (Ui 'UpdateText').Foreground = Br $color
}

# ---- apply snapshot to the UI ----------------------------------------------
function Apply-Snapshot($s) {
    $script:lastSnap = $s

    # health pill
    $alive = ($null -ne $s.WatcherPid)
    $tasksOk = ($s.RotateTask -ne 'missing' -and $s.WatcherTask -ne 'missing')
    if ($alive -and $tasksOk) {
        Set-Pill (Ui 'StatusPill') (Ui 'StatusDot') (Ui 'StatusText') 'LIVE' $script:C.Green $script:C.GreenBg $script:C.GreenBorder
    } elseif ($alive) {
        Set-Pill (Ui 'StatusPill') (Ui 'StatusDot') (Ui 'StatusText') 'PARTIAL' $script:C.Amber $script:C.AmberBg $script:C.AmberBorder
    } else {
        Set-Pill (Ui 'StatusPill') (Ui 'StatusDot') (Ui 'StatusText') 'STOPPED' $script:C.Red $script:C.RedBg $script:C.RedBorder
    }

    # egress ip
    $ip = [string]$s.Egress
    $ipEl = Ui 'EgressIp'
    if (-not $ip -or $ip -eq 'unknown') { $ipEl.Text = 'unreachable'; $ipEl.FontSize = 30; $ipEl.Foreground = Br $script:C.Amber }
    else {
        $ipEl.Text = $ip
        $ipEl.Foreground = Br '#F2F8FF'
        if ($ip.Length -le 16) { $ipEl.FontSize = 38 } elseif ($ip.Length -le 27) { $ipEl.FontSize = 31 } else { $ipEl.FontSize = 24 }
    }

    # route pill
    if ($s.WarpRoute -eq 'on') {
        Set-Pill (Ui 'RouteBadge') (Ui 'RouteDot') (Ui 'RouteText') 'VIA WARP' $script:C.Green $script:C.GreenBg $script:C.GreenBorder
    } elseif ($s.WarpRoute -eq 'off') {
        Set-Pill (Ui 'RouteBadge') (Ui 'RouteDot') (Ui 'RouteText') 'DIRECT' $script:C.Amber $script:C.AmberBg $script:C.AmberBorder
    } else {
        Set-Pill (Ui 'RouteBadge') (Ui 'RouteDot') (Ui 'RouteText') 'ROUTE UNKNOWN' $script:C.Muted $script:C.ChipBg $script:C.ChipBorder
    }

    # warp pill
    switch ([string]$s.Warp) {
        'Connected'    { Set-Pill (Ui 'WarpChip') (Ui 'WarpDot') (Ui 'WarpText') 'WARP Connected'    $script:C.Green $script:C.GreenBg $script:C.GreenBorder }
        'Disconnected' { Set-Pill (Ui 'WarpChip') (Ui 'WarpDot') (Ui 'WarpText') 'WARP Disconnected' $script:C.Red   $script:C.RedBg   $script:C.RedBorder }
        'Unable'       { Set-Pill (Ui 'WarpChip') (Ui 'WarpDot') (Ui 'WarpText') 'WARP Unable'       $script:C.Amber $script:C.AmberBg $script:C.AmberBorder }
        default        { Set-Pill (Ui 'WarpChip') (Ui 'WarpDot') (Ui 'WarpText') ("WARP " + [string]$s.Warp) $script:C.Amber $script:C.AmberBg $script:C.AmberBorder }
    }

    # stats
    (Ui 'StatTotal').Text = [string]$s.TotalRotates
    (Ui 'StatToday').Text = [string]$s.TodayRotates

    $sw = Ui 'StatWatcher'; $sws = Ui 'StatWatcherSub'
    if ($alive) {
        $sw.Text = 'ONLINE'; $sw.Foreground = Br $script:C.Green
        $sub = "pid $($s.WatcherPid)"
        if ($s.WatcherUp) { $sub += "  -  up $($s.WatcherUp)" }
        $sws.Text = $sub; $sws.Foreground = Br $script:C.Sub
    } else {
        $sw.Text = 'OFFLINE'; $sw.Foreground = Br $script:C.Red
        $sws.Text = 'process not found'; $sws.Foreground = Br $script:C.Red
    }

    $sl = Ui 'StatLast'; $sls = Ui 'StatLastSub'
    if ($s.LastRotate) {
        try {
            $dt = [datetime]::ParseExact([string]$s.LastRotate, 'yyyy-MM-dd HH:mm:ss', $null)
            $sl.Text = $dt.ToString('HH:mm:ss')
            if ($s.LastTo -eq 'not-connected') { $word = 'failed'; $fc = $script:C.Red }
            elseif ($s.LastFrom -ne $s.LastTo) { $word = 'new ip'; $fc = $script:C.Green }
            else { $word = 'same edge'; $fc = $script:C.Amber }
            $sls.Text = "$($dt.ToString('yyyy-MM-dd'))  -  $word"
            $sls.Foreground = Br $fc
        } catch { $sl.Text = '-'; $sls.Text = 'parse error' }
    } else {
        $sl.Text = '-'
        $sls.Text = 'none yet'; $sls.Foreground = Br $script:C.Sub
    }

    # task chips
    $trState = [string]$s.RotateTask
    $trColor = if ($trState -eq 'missing') { $script:C.Red } elseif ($trState -eq 'Running') { $script:C.Cyan } elseif ($trState -eq 'Ready') { $script:C.Green } else { $script:C.Amber }
    (Ui 'TaskRotateDot').Fill = Br $trColor
    (Ui 'TaskRotateText').Foreground = Br $trColor
    (Ui 'TaskRotateText').Text = "WarpRotate  $trState"

    $twState = [string]$s.WatcherTask
    $twColor = if ($twState -eq 'missing') { $script:C.Red } elseif ($twState -eq 'Running') { $script:C.Green } else { $script:C.Amber }
    (Ui 'TaskWatcherDot').Fill = Br $twColor
    (Ui 'TaskWatcherText').Foreground = Br $twColor
    (Ui 'TaskWatcherText').Text = "WarpAutoReset  $twState"

    # history rows (latest first, max 8)
    $rows = @()
    $hist = @($s.History)
    if ($hist.Count -gt 0) {
        $shown = @($hist | Select-Object -Last 8)
        [array]::Reverse($shown)
        foreach ($r in $shown) {
            if ($r.To -eq 'not-connected') {
                $badge = 'FAILED'; $fg = $script:C.Red; $bg = $script:C.RedBg; $bd = $script:C.RedBorder
            } elseif ($r.From -ne $r.To) {
                $badge = 'NEW IP'; $fg = $script:C.Green; $bg = $script:C.GreenBg; $bd = $script:C.GreenBorder
            } else {
                $badge = 'SAME EDGE'; $fg = $script:C.Amber; $bg = $script:C.AmberBg; $bd = $script:C.AmberBorder
            }
            $rows += [pscustomobject]@{
                Time        = [string]$r.Time
                From        = [string]$r.From
                To          = [string]$r.To
                Badge       = $badge
                BadgeFg     = (Br $fg)
                BadgeBg     = (Br $bg)
                BadgeBorder = (Br $bd)
            }
        }
    }
    (Ui 'HistoryList').ItemsSource = $rows
    (Ui 'HistoryEmpty').Visibility = if ($rows.Count -gt 0) { [Windows.Visibility]::Collapsed } else { [Windows.Visibility]::Visible }
    (Ui 'HistoryMeta').Text = if ($rows.Count -gt 0) { "latest $($rows.Count)" } else { '' }

    $taken = [string]$s.TakenAt
    $clock = if ($taken.Length -ge 19) { $taken.Substring(11, 8) } else { $taken }
    (Ui 'FooterUpdated').Text = "updated $clock  -  auto-refresh ${RefreshSeconds}s"
    Update-FooterBadge
}

# ---- rotation (request-rotate + rotations.log tracking) --------------------
function Start-Rotate {
    if ($script:rotating) { return }
    $script:rotating = $true
    $script:rotateStart = Get-Date
    $script:rotateBaseline = @(Read-Rotations).Count
    $script:rotateLogStart = @(Get-WatcherLogLines).Count
    (Ui 'RotateBtn').IsEnabled = $false
    (Ui 'RotateLabel').Text = 'ROTATING...'
    (Ui 'RotateHint').Foreground = Br $script:C.Cyan
    (Ui 'RotateHint').Text = 'asking the watcher to rotate WARP...'
    try {
        Start-Process powershell.exe -WindowStyle Hidden -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$requestScript`"")
    } catch {
        $script:rotating = $false
        (Ui 'RotateBtn').IsEnabled = $true
        (Ui 'RotateLabel').Text = 'ROTATE NOW'
        (Ui 'RotateHint').Foreground = Br $script:C.Red
        (Ui 'RotateHint').Text = 'could not reach the watcher'
        return
    }
    $script:nextSnap = [datetime]::MinValue
}

function Finish-Rotate {
    param([string]$Kind, $Row, [int]$Tries = 1)
    $script:rotating = $false
    (Ui 'RotateBtn').IsEnabled = $true
    (Ui 'RotateLabel').Text = 'ROTATE NOW'
    $hint = Ui 'RotateHint'
    switch ($Kind) {
        'new'     {
            $hint.Foreground = Br $script:C.Green
            if ($Row) {
                $extra = if ($Tries -gt 1) { " (try $Tries)" } else { '' }
                $hint.Text = "new IP: $($Row.From) -> $($Row.To)$extra"
            } else { $hint.Text = 'new IP - limit reset' }
        }
        'same'    {
            $hint.Foreground = Br $script:C.Amber
            $hint.Text = "same edge after $Tries tries - WARP pool kept returning the same IP"
        }
        'failed'  {
            $hint.Foreground = Br $script:C.Red
            $hint.Text = if ($Tries -gt 1) { "rotation failed after $Tries tries - check status" } else { 'WARP did not reconnect - check status' }
        }
        'warpoff' {
            $hint.Foreground = Br $script:C.Red
            $hint.Text = 'WARP stayed disconnected - run ROTATE NOW to re-register'
        }
        'refused' { $hint.Foreground = Br $script:C.Amber; $hint.Text = 'hourly cap reached - try again later' }
        'timeout' { $hint.Foreground = Br $script:C.Red;   $hint.Text = 'rotation timed out - check status' }
        default   { $hint.Foreground = Br $script:C.Muted; $hint.Text = 'fresh exit IP - takes about 30s' }
    }
    $script:nextSnap = [datetime]::MinValue
}

function Invoke-Tick {
    $now = Get-Date
    $script:frame++

    if ($script:ps -and $script:async.IsCompleted) {
        [void](Complete-Snapshot)
        $script:nextSnap = $now.AddSeconds($(if ($script:rotating -or $script:checking) { 1 } else { $RefreshSeconds }))
    }
    if (-not $script:ps -and $now -ge $script:nextSnap) { Start-Snapshot }

    if ($script:checking) {
        if ($now -ge $script:checkUntil) {
            $script:checking = $false
        } else {
            try {
                if (Test-Path -LiteralPath $stateFile) {
                    $raw = [IO.File]::ReadAllText($stateFile)
                    if ($raw -ne $script:checkStateRaw) { $script:checking = $false }
                }
            } catch { }
        }
        if (-not $script:checking) { $script:nextSnap = [datetime]::MinValue }
    }
    if ($now -ge $script:nextBadge) {
        $script:nextBadge = $now.AddSeconds(2)
        Update-FooterBadge
    }

    if ($script:rotating) {
        $elapsed = ($now - $script:rotateStart).TotalSeconds
        if ($elapsed -ge 1.0) {
            $w = @(Get-WatcherLogLines)
            $newW = @($w | Select-Object -Skip $script:rotateLogStart)
            $sig = ($newW -join "`n")
            $res = [regex]::Match($sig, 'rotation result: (ROTATED|same edge|warp-off|unknown) after (\d+) attempt')
            if ($sig -match 'manual rotate refused') {
                Finish-Rotate 'refused' $null 0
            } elseif ($res.Success) {
                $kind = $res.Groups[1].Value
                $tries = [int]$res.Groups[2].Value
                $rows = @(Read-Rotations)
                $last = if ($rows.Count -gt $script:rotateBaseline) { $rows[-1] } else { $null }
                if ($kind -eq 'ROTATED') { Finish-Rotate 'new' $last $tries }
                elseif ($kind -eq 'same edge') { Finish-Rotate 'same' $last $tries }
                elseif ($kind -eq 'warp-off') { Finish-Rotate 'warpoff' $last $tries }
                else { Finish-Rotate 'failed' $last $tries }
            } elseif ($elapsed -gt 480) {
                Finish-Rotate 'timeout' $null 0
            } else {
                $note = ''
                $am = [regex]::Matches($sig, 'attempt (\d+)/(\d+)')
                if ($am.Count -gt 0) { $note = " - try $($am[$am.Count - 1].Groups[1].Value)/$($am[$am.Count - 1].Groups[2].Value)" }
                (Ui 'RotateHint').Foreground = Br $script:C.Cyan
                (Ui 'RotateHint').Text = "rotating WARP... {0:n0}s{1}" -f $elapsed, $note
            }
        }
    }

    if ($script:copyResetAt -and $now -ge $script:copyResetAt) {
        $script:copyResetAt = $null
        (Ui 'CopyBtn').Content = 'COPY IP'
    }
    if ($script:diagResetAt -and $now -ge $script:diagResetAt) {
        $script:diagResetAt = $null
        (Ui 'DiagBtn').Content = 'DIAGNOSE'
    }
}

# ---- events ----------------------------------------------------------------
(Ui 'TitleBar').Add_MouseLeftButtonDown({
    param($s, $e)
    if ($e.ChangedButton -eq [Windows.Input.MouseButton]::Left) {
        try { $win.DragMove() } catch { }
    }
})
(Ui 'MinBtn').Add_Click({ $win.WindowState = [Windows.WindowState]::Minimized })
(Ui 'CloseBtn').Add_Click({ $win.Close() })
(Ui 'RotateBtn').Add_Click({ Start-Rotate })
(Ui 'CopyBtn').Add_Click({
    if ($script:lastSnap -and $script:lastSnap.Egress -and $script:lastSnap.Egress -ne 'unknown') {
        try {
            [Windows.Clipboard]::SetText([string]$script:lastSnap.Egress)
            (Ui 'CopyBtn').Content = 'COPIED'
            $script:copyResetAt = (Get-Date).AddMilliseconds(1300)
        } catch { }
    }
})
(Ui 'FeedbackBtn').Add_Click({
    try { Start-Process 'https://github.com/Brotherhood17/WarpAutoReset/discussions/1' } catch { }
})
(Ui 'DiagBtn').Add_Click({
    try {
        [Windows.Clipboard]::SetText((Get-DiagnosticsText))
        (Ui 'DiagBtn').Content = 'COPIED'
    } catch {
        (Ui 'DiagBtn').Content = 'FAILED'
    }
    $script:diagResetAt = (Get-Date).AddMilliseconds(1600)
})
(Ui 'CheckBtn').Add_Click({
    if ($script:checking) { return }
    if (-not (Test-Path -LiteralPath $checkScript)) { return }
    $script:checking = $true
    $script:checkUntil = (Get-Date).AddSeconds(20)
    $script:checkStateRaw = ''
    try { if (Test-Path -LiteralPath $stateFile) { $script:checkStateRaw = [IO.File]::ReadAllText($stateFile) } } catch { }
    (Ui 'UpdateText').Text = 'checking...'
    (Ui 'UpdateText').Foreground = Br $script:C.Cyan
    try {
        Start-Process powershell.exe -WindowStyle Hidden -ArgumentList @('-NoProfile', '-WindowStyle', 'Hidden', '-ExecutionPolicy', 'Bypass', '-File', "`"$checkScript`"", '-AutoApply') | Out-Null
    } catch { }
    $script:nextSnap = [datetime]::MinValue
})
$win.Add_KeyDown({
    param($s, $e)
    if ($e.Key -eq [Windows.Input.Key]::Escape) { $win.Close() }
    elseif ($e.Key -eq [Windows.Input.Key]::F5) { Start-Rotate }
})

$script:timer = New-Object System.Windows.Threading.DispatcherTimer
$script:timer.Interval = [TimeSpan]::FromMilliseconds(250)
$script:timer.Add_Tick({ Invoke-Tick })

$win.Add_Closed({
    try { $script:timer.Stop() } catch { }
    if ($script:ps) {
        try { $script:ps.Stop() } catch { }
        try { $script:ps.Dispose() } catch { }
        $script:ps = $null
    }
    try { $script:mutex.ReleaseMutex() } catch { }
})

Start-Snapshot
$script:timer.Start()
[void]$win.ShowDialog()

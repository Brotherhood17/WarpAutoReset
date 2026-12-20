<# WARP Auto-Rotate - LABISTA dashboard (WPF, native Windows PowerShell 5.1).

   A live front end over the verified engine:
     - reads real state through warp-status.ps1 -Json (background runspace)
     - ROTATE NOW calls request-rotate.ps1 and tracks rotations.log
     - speedometer cluster: the needle rests on WARP health (trace warp=on +
       Connected) and revs to the redline while a rotation is running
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

# OpenCode window discovery helpers (shared with the auto-continue library;
# the prompt-inject button uses the window title to pick the live session)
$continueLib = Join-Path $here 'warp-continue.ps1'
if (Test-Path -LiteralPath $continueLib) {
    try { . $continueLib } catch { }
}

# ---- XAML (ASCII only; glyphs are character entities) ----------------------
$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="LABISTA - WARP Auto-Rotate" Width="960" Height="700"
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
            <Border x:Name="b" CornerRadius="14">
              <Border.Background>
                <LinearGradientBrush StartPoint="0,0" EndPoint="1,1">
                  <GradientStop Color="#5AE9FF" Offset="0"/>
                  <GradientStop Color="#2AA6FF" Offset="1"/>
                </LinearGradientBrush>
              </Border.Background>
              <Border.Effect>
                <DropShadowEffect Color="#45E3FF" BlurRadius="18" ShadowDepth="0" Opacity="0.38"/>
              </Border.Effect>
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
    <Style x:Key="InjectButton" TargetType="Button" BasedOn="{StaticResource GhostButton}">
      <Setter Property="Foreground" Value="#45E3FF"/>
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
            <ColumnDefinition Width="*"/>
            <ColumnDefinition Width="30"/>
            <ColumnDefinition Width="*"/>
            <ColumnDefinition Width="Auto"/>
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

      <Grid Grid.Row="1" Margin="22,14,22,0" Height="350">
        <Grid.ColumnDefinitions>
          <ColumnDefinition Width="372"/>
          <ColumnDefinition Width="*"/>
        </Grid.ColumnDefinitions>

        <StackPanel Grid.Column="0" HorizontalAlignment="Center" VerticalAlignment="Top">
          <Canvas x:Name="Gauge" Width="316" Height="316" HorizontalAlignment="Center" VerticalAlignment="Top">
            <Ellipse x:Name="RimGlow" Width="312" Height="312" Canvas.Left="2" Canvas.Top="2" Stroke="#45E3FF" StrokeThickness="5" Opacity="0.22"/>
            <Ellipse x:Name="RimRing" Width="316" Height="316" Canvas.Left="0" Canvas.Top="0" Stroke="#1E3550" StrokeThickness="1.5"/>
            <Ellipse x:Name="DialFace" Width="304" Height="304" Canvas.Left="6" Canvas.Top="6" Stroke="#22384F" StrokeThickness="2">
              <Ellipse.Fill>
                <RadialGradientBrush GradientOrigin="0.5,0.38" Center="0.5,0.46" RadiusX="0.62" RadiusY="0.62">
                  <GradientStop Color="#13273C" Offset="0"/>
                  <GradientStop Color="#0A1624" Offset="0.62"/>
                  <GradientStop Color="#050B12" Offset="1"/>
                </RadialGradientBrush>
              </Ellipse.Fill>
            </Ellipse>
            <Canvas x:Name="GaugeTicks" Width="316" Height="316" Canvas.Left="0" Canvas.Top="0" IsHitTestVisible="False"/>
            <Canvas x:Name="NeedleLayer" Width="316" Height="316" Canvas.Left="0" Canvas.Top="0" IsHitTestVisible="False">
              <Canvas.RenderTransform>
                <RotateTransform Angle="-120" CenterX="158" CenterY="158"/>
              </Canvas.RenderTransform>
              <Polygon Points="155.4,172 158,48 160.6,172">
                <Polygon.Fill>
                  <LinearGradientBrush StartPoint="0,1" EndPoint="0,0">
                    <GradientStop Color="#2EC8EE" Offset="0"/>
                    <GradientStop Color="#F2FBFF" Offset="0.72"/>
                    <GradientStop Color="#FFFFFF" Offset="1"/>
                  </LinearGradientBrush>
                </Polygon.Fill>
              </Polygon>
              <Ellipse Width="24" Height="24" Canvas.Left="146" Canvas.Top="146" Fill="#08131F" Stroke="#45E3FF" StrokeThickness="2.5"/>
              <Ellipse Width="8" Height="8" Canvas.Left="154" Canvas.Top="154" Fill="#EAFBFF"/>
            </Canvas>
            <TextBlock Text="E G R E S S   I P" Canvas.Left="58" Canvas.Top="220" Width="200" TextAlignment="Center" Foreground="#7B95B0" FontSize="9.5" FontWeight="SemiBold"/>
            <TextBlock x:Name="EgressIp" Text="checking..." Canvas.Left="43" Canvas.Top="234" Width="230" TextAlignment="Center" Foreground="#F2F8FF" FontFamily="Consolas" FontSize="18" FontWeight="Bold"/>
          </Canvas>
          <Grid Margin="0,6,0,0" Height="26" Width="360" HorizontalAlignment="Center">
            <StackPanel Orientation="Horizontal" HorizontalAlignment="Left" Margin="2,0,0,0" VerticalAlignment="Center">
              <Ellipse x:Name="HealthDot" Width="8" Height="8" Fill="#6E869D" VerticalAlignment="Center"/>
              <TextBlock Text="WARP HEALTH" Foreground="#5F7891" FontSize="9.5" FontWeight="SemiBold" Margin="7,0,0,0" VerticalAlignment="Center"/>
              <TextBlock x:Name="HealthValue" Text="--" Foreground="#8FA9C2" FontSize="13" FontWeight="Bold" Margin="6,0,0,0" VerticalAlignment="Center"/>
              <TextBlock x:Name="HealthWord" Text="waiting for snapshot" Foreground="#5F7891" FontSize="9.5" FontWeight="SemiBold" Margin="8,0,0,0" VerticalAlignment="Center"/>
            </StackPanel>
            <Button x:Name="CopyBtn" Style="{StaticResource GhostButton}" Content="COPY IP" Padding="8,3" HorizontalAlignment="Right" VerticalAlignment="Center" ToolTip="Copy the current egress IP"/>
          </Grid>
        </StackPanel>

        <Grid Grid.Column="1" Margin="16,0,0,0" VerticalAlignment="Top" Height="348">
          <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
          </Grid.RowDefinitions>

          <Grid Grid.Row="0">
            <Grid.ColumnDefinitions>
              <ColumnDefinition Width="*"/>
              <ColumnDefinition Width="*"/>
            </Grid.ColumnDefinitions>
            <Grid.RowDefinitions>
              <RowDefinition Height="56"/>
              <RowDefinition Height="56"/>
            </Grid.RowDefinitions>
            <Border x:Name="WarpChip" Grid.Row="0" Grid.Column="0" Background="#0B141F" BorderBrush="#172A3F" BorderThickness="1" CornerRadius="12" Padding="14,0" Margin="0,0,8,8">
              <Grid>
                <Grid.ColumnDefinitions>
                  <ColumnDefinition Width="Auto"/>
                  <ColumnDefinition Width="*"/>
                </Grid.ColumnDefinitions>
                <Ellipse x:Name="WarpDot" Width="10" Height="10" Fill="#6E869D" VerticalAlignment="Center"/>
                <StackPanel Grid.Column="1" Margin="12,0,0,0" VerticalAlignment="Center">
                  <TextBlock Text="WARP CLIENT" Foreground="#5F7891" FontSize="9.5" FontWeight="SemiBold"/>
                  <TextBlock x:Name="WarpText" Text="..." Foreground="#8FA9C2" FontSize="14" FontWeight="Bold" Margin="0,1,0,0" TextTrimming="CharacterEllipsis"/>
                </StackPanel>
              </Grid>
            </Border>
            <Border x:Name="RouteBadge" Grid.Row="0" Grid.Column="1" Background="#0B141F" BorderBrush="#172A3F" BorderThickness="1" CornerRadius="12" Padding="14,0" Margin="0,0,0,8">
              <Grid>
                <Grid.ColumnDefinitions>
                  <ColumnDefinition Width="Auto"/>
                  <ColumnDefinition Width="*"/>
                </Grid.ColumnDefinitions>
                <Ellipse x:Name="RouteDot" Width="10" Height="10" Fill="#6E869D" VerticalAlignment="Center"/>
                <StackPanel Grid.Column="1" Margin="12,0,0,0" VerticalAlignment="Center">
                  <TextBlock Text="EGRESS ROUTE" Foreground="#5F7891" FontSize="9.5" FontWeight="SemiBold"/>
                  <TextBlock x:Name="RouteText" Text="..." Foreground="#8FA9C2" FontSize="14" FontWeight="Bold" Margin="0,1,0,0" TextTrimming="CharacterEllipsis"/>
                </StackPanel>
              </Grid>
            </Border>
            <Border x:Name="TaskWatcherChip" Grid.Row="1" Grid.Column="0" Background="#0B141F" BorderBrush="#172A3F" BorderThickness="1" CornerRadius="12" Padding="14,0" Margin="0,0,8,0">
              <Grid>
                <Grid.ColumnDefinitions>
                  <ColumnDefinition Width="Auto"/>
                  <ColumnDefinition Width="*"/>
                </Grid.ColumnDefinitions>
                <Ellipse x:Name="TaskWatcherDot" Width="10" Height="10" Fill="#6E869D" VerticalAlignment="Center"/>
                <StackPanel Grid.Column="1" Margin="12,0,0,0" VerticalAlignment="Center">
                  <TextBlock Text="WATCHER" Foreground="#5F7891" FontSize="9.5" FontWeight="SemiBold"/>
                  <TextBlock x:Name="TaskWatcherText" Text="..." Foreground="#8FA9C2" FontSize="14" FontWeight="Bold" Margin="0,1,0,0" TextTrimming="CharacterEllipsis"/>
                </StackPanel>
              </Grid>
            </Border>
            <Border x:Name="TaskRotateChip" Grid.Row="1" Grid.Column="1" Background="#0B141F" BorderBrush="#172A3F" BorderThickness="1" CornerRadius="12" Padding="14,0">
              <Grid>
                <Grid.ColumnDefinitions>
                  <ColumnDefinition Width="Auto"/>
                  <ColumnDefinition Width="*"/>
                </Grid.ColumnDefinitions>
                <Ellipse x:Name="TaskRotateDot" Width="10" Height="10" Fill="#6E869D" VerticalAlignment="Center"/>
                <StackPanel Grid.Column="1" Margin="12,0,0,0" VerticalAlignment="Center">
                  <TextBlock Text="ROTATE TASK" Foreground="#5F7891" FontSize="9.5" FontWeight="SemiBold"/>
                  <TextBlock x:Name="TaskRotateText" Text="..." Foreground="#8FA9C2" FontSize="14" FontWeight="Bold" Margin="0,1,0,0" TextTrimming="CharacterEllipsis"/>
                </StackPanel>
              </Grid>
            </Border>
          </Grid>

          <Grid Grid.Row="1" Margin="0,10,0,0" Height="82">
            <Grid.ColumnDefinitions>
              <ColumnDefinition Width="*"/>
              <ColumnDefinition Width="*"/>
              <ColumnDefinition Width="1.35*"/>
            </Grid.ColumnDefinitions>
            <Border Grid.Column="0" Background="#060D16" BorderBrush="#172A3F" BorderThickness="1" CornerRadius="12" Padding="14,8" Margin="0,0,8,0">
              <StackPanel>
                <TextBlock Text="TOTAL" Foreground="#5F7891" FontSize="9.5" FontWeight="SemiBold"/>
                <TextBlock x:Name="StatTotal" Text="0" Foreground="#F2F8FF" FontFamily="Consolas" FontSize="26" FontWeight="Bold" Margin="0,0,0,0"/>
                <TextBlock Text="all rotations" Foreground="#42586E" FontSize="9.5"/>
              </StackPanel>
            </Border>
            <Border Grid.Column="1" Background="#060D16" BorderBrush="#172A3F" BorderThickness="1" CornerRadius="12" Padding="14,8" Margin="0,0,8,0">
              <StackPanel>
                <TextBlock Text="TODAY" Foreground="#5F7891" FontSize="9.5" FontWeight="SemiBold"/>
                <TextBlock x:Name="StatToday" Text="0" Foreground="#F2F8FF" FontFamily="Consolas" FontSize="26" FontWeight="Bold" Margin="0,0,0,0"/>
                <TextBlock Text="since midnight" Foreground="#42586E" FontSize="9.5"/>
              </StackPanel>
            </Border>
            <Border Grid.Column="2" Background="#060D16" BorderBrush="#172A3F" BorderThickness="1" CornerRadius="12" Padding="14,8">
              <StackPanel>
                <TextBlock Text="LAST ROTATION" Foreground="#5F7891" FontSize="9.5" FontWeight="SemiBold"/>
                <TextBlock x:Name="StatLast" Text="-" Foreground="#F2F8FF" FontFamily="Consolas" FontSize="17" FontWeight="Bold" Margin="0,3,0,1"/>
                <TextBlock x:Name="StatLastSub" Text="none yet" Foreground="#42586E" FontSize="9.5" TextTrimming="CharacterEllipsis"/>
              </StackPanel>
            </Border>
          </Grid>

          <StackPanel Grid.Row="2" Margin="0,10,0,0">
            <Button x:Name="RotateBtn" Style="{StaticResource AccentButton}" Height="56">
              <TextBlock x:Name="RotateLabel" Text="ROTATE NOW" Foreground="#04131D" FontSize="16" FontWeight="Bold"/>
            </Button>
            <TextBlock x:Name="RotateHint" Text="fresh exit IP - takes about 30s" Foreground="#6E869D" FontSize="11.5" Margin="0,8,0,0" HorizontalAlignment="Center" TextAlignment="Center" TextWrapping="Wrap" MinHeight="30"/>
          </StackPanel>
        </Grid>
      </Grid>

      <Border Grid.Row="2" Margin="22,12,22,0" Background="#0B141F" BorderBrush="#172A3F" BorderThickness="1" CornerRadius="14" Padding="20,12,12,10">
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

      <Grid Grid.Row="3" Margin="24,0,16,0">
        <TextBlock x:Name="FooterBrand" Text="LABISTA  &#x00B7;  WARP AUTO-ROTATE" Foreground="#42586E" FontSize="10" VerticalAlignment="Center"/>
        <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" VerticalAlignment="Center">
          <TextBlock x:Name="UpdateText" Text="" Foreground="#5F7891" FontSize="10" VerticalAlignment="Center" Margin="0,0,8,0"/>
          <Button x:Name="InjectBtn" Style="{StaticResource InjectButton}" Content="INJECT PROMPT" Padding="8,3" Margin="0,0,8,0" ToolTip="Send a prompt file straight into the active OpenCode session" VerticalAlignment="Center"/>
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
    Muted = '#8FA9C2'; Sub = '#5F7891'; ChipBg  = '#0E1B29'; ChipBorder = '#22384F'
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

# ---- speedometer geometry --------------------------------------------------
$script:gxC = 158.0
$script:gyC = 158.0

function AngleForValue([double]$v) {
    return -120.0 + ([double]$v / 100.0) * 240.0
}

function PointAt([double]$deg, [double]$r) {
    $rad = $deg * [Math]::PI / 180.0
    return @{ X = $script:gxC + $r * [Math]::Sin($rad); Y = $script:gyC - $r * [Math]::Cos($rad) }
}

function Add-ZoneArc($canvas, [double]$a1, [double]$a2, [double]$r, [string]$hex, [double]$thick, [double]$opacity) {
    $p1 = PointAt $a1 $r
    $p2 = PointAt $a2 $r
    $fig = New-Object System.Windows.Media.PathFigure
    $fig.StartPoint = [System.Windows.Point]::new($p1.X, $p1.Y)
    $seg = New-Object System.Windows.Media.ArcSegment
    $seg.Point = [System.Windows.Point]::new($p2.X, $p2.Y)
    $seg.Size = [System.Windows.Size]::new($r, $r)
    $seg.IsLargeArc = (($a2 - $a1) -gt 180.0)
    $seg.SweepDirection = [System.Windows.Media.SweepDirection]::Clockwise
    $seg.RotationAngle = 0
    [void]$fig.Segments.Add($seg)
    $geo = New-Object System.Windows.Media.PathGeometry
    [void]$geo.Figures.Add($fig)
    $path = New-Object System.Windows.Shapes.Path
    $path.Data = $geo
    $path.Stroke = Br $hex
    $path.StrokeThickness = $thick
    $path.StrokeStartLineCap = [System.Windows.Media.PenLineCap]::Round
    $path.StrokeEndLineCap = [System.Windows.Media.PenLineCap]::Round
    $path.Opacity = $opacity
    [void]$canvas.Children.Add($path)
}

function Initialize-Gauge {
    $cv = Ui 'GaugeTicks'
    # dim full-sweep track, then the three health zones: red 0-35, amber 35-70, green 70-100
    Add-ZoneArc $cv -120.0 120.0 147.0 '#13273A' 6.0 1.0
    Add-ZoneArc $cv (AngleForValue 0)  (AngleForValue 35)  147.0 $script:C.Red   5.0 0.95
    Add-ZoneArc $cv (AngleForValue 35) (AngleForValue 70)  147.0 $script:C.Amber 5.0 0.95
    Add-ZoneArc $cv (AngleForValue 70) (AngleForValue 100) 147.0 $script:C.Green 5.0 0.95

    for ($v = 0; $v -le 100; $v += 5) {
        $a = AngleForValue $v
        if (($v % 20) -eq 0)      { $r1 = 128.0; $r2 = 140.0; $col = '#C8DCEF'; $th = 2.4 }
        elseif (($v % 10) -eq 0)  { $r1 = 132.0; $r2 = 140.0; $col = '#7B95B0'; $th = 1.7 }
        else                      { $r1 = 135.0; $r2 = 140.0; $col = '#3D5975'; $th = 1.1 }
        $p1 = PointAt $a $r1
        $p2 = PointAt $a $r2
        $ln = New-Object System.Windows.Shapes.Line
        $ln.X1 = $p1.X; $ln.Y1 = $p1.Y; $ln.X2 = $p2.X; $ln.Y2 = $p2.Y
        $ln.Stroke = Br $col
        $ln.StrokeThickness = $th
        $ln.StrokeStartLineCap = [System.Windows.Media.PenLineCap]::Round
        $ln.StrokeEndLineCap = [System.Windows.Media.PenLineCap]::Round
        [void]$cv.Children.Add($ln)

        if (($v % 20) -eq 0) {
            $pn = PointAt $a 116.0
            $tb = New-Object System.Windows.Controls.TextBlock
            $tb.Text = [string]$v
            $tb.Width = 36
            $tb.TextAlignment = [System.Windows.TextAlignment]::Center
            $tb.Foreground = Br '#8FA9C2'
            $tb.FontSize = 11.5
            $tb.FontWeight = [System.Windows.FontWeights]::SemiBold
            [System.Windows.Controls.Canvas]::SetLeft($tb, ($pn.X - 18.0))
            [System.Windows.Controls.Canvas]::SetTop($tb, ($pn.Y - 9.0))
            [void]$cv.Children.Add($tb)
        }
    }
}

# ---- gauge motion ----------------------------------------------------------
$script:needleMode   = 'init'   # init | idle | rev
$script:needleTarget = $null
$script:health       = $null

function Animate-Needle([double]$to, [int]$ms) {
    $rt = (Ui 'NeedleLayer').RenderTransform
    $cur = [double]$rt.GetValue([System.Windows.Media.RotateTransform]::AngleProperty)
    if ([double]::IsNaN($cur)) { $cur = $to }
    $rt.BeginAnimation([System.Windows.Media.RotateTransform]::AngleProperty, $null)
    $rt.Angle = $cur
    $a = New-Object System.Windows.Media.Animation.DoubleAnimation
    $a.From = $cur
    $a.To = $to
    $a.Duration = New-Object System.Windows.Duration -ArgumentList ([TimeSpan]::FromMilliseconds($ms))
    $e = New-Object System.Windows.Media.Animation.CubicEase
    $e.EasingMode = [System.Windows.Media.Animation.EasingMode]::EaseOut
    $a.EasingFunction = $e
    $a.FillBehavior = [System.Windows.Media.Animation.FillBehavior]::HoldEnd
    $rt.BeginAnimation([System.Windows.Media.RotateTransform]::AngleProperty, $a)
}

function Start-NeedleRev {
    $script:needleMode = 'rev'
    $rt = (Ui 'NeedleLayer').RenderTransform
    $cur = [double]$rt.GetValue([System.Windows.Media.RotateTransform]::AngleProperty)
    if ([double]::IsNaN($cur)) { $cur = 0.0 }
    $rt.BeginAnimation([System.Windows.Media.RotateTransform]::AngleProperty, $null)
    $rt.Angle = $cur
    $a = New-Object System.Windows.Media.Animation.DoubleAnimation
    $a.From = 52.0
    $a.To = 124.0
    $a.Duration = New-Object System.Windows.Duration -ArgumentList ([TimeSpan]::FromMilliseconds(300))
    $a.AutoReverse = $true
    $a.RepeatBehavior = [System.Windows.Media.Animation.RepeatBehavior]::Forever
    $e = New-Object System.Windows.Media.Animation.SineEase
    $e.EasingMode = [System.Windows.Media.Animation.EasingMode]::EaseInOut
    $a.EasingFunction = $e
    $rt.BeginAnimation([System.Windows.Media.RotateTransform]::AngleProperty, $a)

    $glow = Ui 'RimGlow'
    $glow.Stroke = Br $script:C.Cyan
    $g = New-Object System.Windows.Media.Animation.DoubleAnimation
    $g.From = 0.22
    $g.To = 0.85
    $g.Duration = New-Object System.Windows.Duration -ArgumentList ([TimeSpan]::FromMilliseconds(380))
    $g.AutoReverse = $true
    $g.RepeatBehavior = [System.Windows.Media.Animation.RepeatBehavior]::Forever
    $glow.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $g)
}

function Set-GaugeRest([string]$hex, [int]$value) {
    $target = AngleForValue $value
    $rt = (Ui 'NeedleLayer').RenderTransform
    $glow = Ui 'RimGlow'
    if ($script:needleMode -eq 'init') {
        $rt.BeginAnimation([System.Windows.Media.RotateTransform]::AngleProperty, $null)
        $rt.Angle = $target
        $script:needleTarget = $target
        $script:needleMode = 'idle'
    } elseif ($script:needleMode -eq 'rev') {
        $cur = [double]$rt.GetValue([System.Windows.Media.RotateTransform]::AngleProperty)
        $rt.BeginAnimation([System.Windows.Media.RotateTransform]::AngleProperty, $null)
        $rt.Angle = $cur
        $glow.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $null)
        $script:needleMode = 'idle'
        $script:needleTarget = $target
        Animate-Needle $target 520
    } elseif ([Math]::Abs($target - $script:needleTarget) -gt 0.3) {
        $script:needleTarget = $target
        Animate-Needle $target 520
    }
    $glow.Stroke = Br $hex
    $glow.Opacity = 0.30
}

function Get-WarpHealth($s) {
    $warp  = [string]$s.Warp
    $route = [string]$s.WarpRoute
    $eg    = [string]$s.Egress
    $C = $script:C
    if ($route -eq 'on' -and $warp -eq 'Connected') {
        return @{ Value = 100; Fg = $C.Green; Bg = $C.GreenBg; Bd = $C.GreenBorder; Word = 'ROUTING VIA WARP' }
    }
    if ($route -eq 'on') {
        return @{ Value = 75; Fg = $C.Green; Bg = $C.GreenBg; Bd = $C.GreenBorder; Word = 'WARP ROUTE ON' }
    }
    if ($warp -eq 'Connected') {
        if ($eg -eq 'unknown' -or -not $eg) {
            return @{ Value = 50; Fg = $C.Amber; Bg = $C.AmberBg; Bd = $C.AmberBorder; Word = 'TUNNEL UP - NO TRACE' }
        }
        return @{ Value = 55; Fg = $C.Amber; Bg = $C.AmberBg; Bd = $C.AmberBorder; Word = 'TUNNEL UP - NOT ROUTING' }
    }
    if ($warp -eq 'Disconnected') {
        return @{ Value = 12; Fg = $C.Red; Bg = $C.RedBg; Bd = $C.RedBorder; Word = 'WARP OFF - DIRECT IP' }
    }
    if ($warp -eq 'Unable') {
        return @{ Value = 25; Fg = $C.Red; Bg = $C.RedBg; Bd = $C.RedBorder; Word = 'WARP UNABLE' }
    }
    if ($warp -eq 'not installed') {
        return @{ Value = 8; Fg = $C.Red; Bg = $C.RedBg; Bd = $C.RedBorder; Word = 'NOT INSTALLED' }
    }
    return @{ Value = 20; Fg = $C.Red; Bg = $C.RedBg; Bd = $C.RedBorder; Word = 'STATUS UNKNOWN' }
}

function Set-Health($s) {
    $h = Get-WarpHealth $s
    $script:health = $h
    (Ui 'HealthValue').Text = ("{0}%" -f $h.Value)
    (Ui 'HealthValue').Foreground = Br $h.Fg
    (Ui 'HealthWord').Text = $h.Word
    (Ui 'HealthWord').Foreground = Br $h.Fg
    (Ui 'HealthDot').Fill = Br $h.Fg
    if ($script:needleMode -ne 'rev') { Set-GaugeRest $h.Fg $h.Value }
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
        [void]$o.Add(("health    : {0}" -f $(if ($script:health) { "$($script:health.Value)% $($script:health.Word)" } else { 'n/a' })))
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

# ---- prompt injection (OpenCode v2 local service API) ----------------------
# The prompt file is resolved in this order:
#   1. settings.json inject_prompt_path (also written by PICK PROMPT)
#   2. drop-in file %LOCALAPPDATA%\WarpAutoReset\prompt.txt
# inject_session_id optionally pins one session; otherwise the session shown in
# the OpenCode window title is used, falling back to newest.
function Get-InjectConfig {
    $raw = $null
    if (Test-Path -LiteralPath $settingsFile) {
        try { $raw = [IO.File]::ReadAllText($settingsFile, [Text.Encoding]::UTF8) | ConvertFrom-Json } catch { $raw = $null }
    }
    $path = ''
    $sid = ''
    $title = '(?i)^(OC\b|OpenCode\b)'
    if ($raw) {
        if ($null -ne $raw.PSObject.Properties['inject_prompt_path']) { $path = ([string]$raw.inject_prompt_path).Trim() }
        if ($null -ne $raw.PSObject.Properties['inject_session_id']) { $sid = ([string]$raw.inject_session_id).Trim() }
        if ($null -ne $raw.PSObject.Properties['window_title']) {
            $t = ([string]$raw.window_title).Trim()
            if ($t) { $title = $t }
        }
    }
    if ((-not $path) -or (-not (Test-Path -LiteralPath $path -PathType Leaf))) {
        $dropIn = Join-Path (Split-Path -Parent $settingsFile) 'prompt.txt'
        if (Test-Path -LiteralPath $dropIn -PathType Leaf) { $path = $dropIn }
    }
    return [pscustomobject]@{ Path = $path; SessionId = $sid; WindowTitle = $title }
}

function Save-InjectPath {
    param([string]$Path)
    if (-not $Path) { return $false }
    $dir = Split-Path -Parent $settingsFile
    try {
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    } catch { return $false }
    $raw = $null
    if (Test-Path -LiteralPath $settingsFile) {
        try {
            $txt = [IO.File]::ReadAllText($settingsFile, [Text.Encoding]::UTF8)
            if ($txt.Trim()) { $raw = $txt | ConvertFrom-Json }
        } catch { return $false }
    }
    if (-not $raw) { $raw = New-Object psobject }
    if ($null -eq $raw.PSObject.Properties['inject_prompt_path']) {
        $raw | Add-Member -NotePropertyName 'inject_prompt_path' -NotePropertyValue $Path
    } else {
        $raw.inject_prompt_path = $Path
    }
    try {
        $json = ($raw | ConvertTo-Json -Depth 8) + "`n"
        [IO.File]::WriteAllText($settingsFile, $json, (New-Object Text.UTF8Encoding($false)))
        return $true
    } catch { return $false }
}

function Clear-InjectPath {
    if (-not (Test-Path -LiteralPath $settingsFile)) { return }
    $raw = $null
    try {
        $txt = [IO.File]::ReadAllText($settingsFile, [Text.Encoding]::UTF8)
        if ($txt.Trim()) { $raw = $txt | ConvertFrom-Json }
    } catch { return }
    if (-not $raw) { return }
    if ($null -eq $raw.PSObject.Properties['inject_prompt_path']) { return }
    try {
        $raw.PSObject.Properties.Remove('inject_prompt_path')
        $json = ($raw | ConvertTo-Json -Depth 8) + "`n"
        [IO.File]::WriteAllText($settingsFile, $json, (New-Object Text.UTF8Encoding($false)))
    } catch { }
}

function Select-PromptFile {
    try {
        $dlg = New-Object Microsoft.Win32.OpenFileDialog
        $dlg.Title = 'Choose the prompt file to inject'
        $dlg.Filter = 'Text files (*.txt)|*.txt|All files (*.*)|*.*'
        $dlg.CheckFileExists = $true
        $dlg.Multiselect = $false
        $ok = $false
        try { $ok = $dlg.ShowDialog($win) } catch { $ok = $dlg.ShowDialog() }
        if ($ok -and $dlg.FileName) { return [string]$dlg.FileName }
    } catch { }
    return $null
}

function Update-InjectIdle {
    param([switch]$Force)
    if ($script:injectBusy -or $script:injectResetAt) { return }
    $cfg = Get-InjectConfig
    $has = $false
    if ($cfg -and $cfg.Path) { $has = Test-Path -LiteralPath $cfg.Path -PathType Leaf }
    if ($has) {
        $label = 'INJECT PROMPT'
        $tip   = "Send $(Split-Path -Leaf $cfg.Path) straight into the active OpenCode session (right-click to change)"
    } else {
        $label = 'PICK PROMPT'
        $tip   = 'Choose a text file to send into the active OpenCode session (right-click to change)'
    }
    $key = $label + '|' + $tip
    $ib = Ui 'InjectBtn'
    if (-not $Force -and $script:injectIdleKey -eq $key -and [string]$ib.Content -eq $label -and [string]$ib.ToolTip -eq $tip) { return }
    $script:injectIdleKey = $key
    $ib.Content = $label
    $ib.Foreground = Br $script:C.Cyan
    $ib.ToolTip = $tip
}

function Get-OpenCodeService {
    $stateDir = Join-Path $env:USERPROFILE '.local\state\opencode'
    if ($env:XDG_STATE_HOME) { $stateDir = Join-Path $env:XDG_STATE_HOME 'opencode' }
    $svcFile = Join-Path $stateDir 'service.json'
    if (-not (Test-Path -LiteralPath $svcFile)) { return $null }
    try {
        $svc = [IO.File]::ReadAllText($svcFile) | ConvertFrom-Json
        $url = ([string]$svc.url).Trim().TrimEnd('/')
        $pass = [string]$svc.password
        if (-not $url -or -not $pass) { return $null }
        $u = $null
        if (-not [Uri]::TryCreate($url, [UriKind]::Absolute, [ref]$u)) { return $null }
        if (-not $u.IsLoopback) { return $null }
        if ($u.Scheme -ne 'http' -and $u.Scheme -ne 'https') { return $null }
        $auth = 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes('opencode:' + $pass))
        return [pscustomobject]@{ Url = $url; Auth = $auth }
    } catch { return $null }
}

function Resolve-InjectSession {
    param($Svc, $Cfg)
    if ($Cfg.SessionId) { return [pscustomobject]@{ Id = $Cfg.SessionId; Title = '(pinned)'; How = 'pinned' } }

    $wantTitle = ''
    try {
        $w = Get-WarpContinueWindow -Pattern $Cfg.WindowTitle
        if ($w -and $w.Title) {
            $parts = ([string]$w.Title).Split('|')
            if ($parts.Count -gt 1) { $wantTitle = $parts[$parts.Count - 1].Trim() }
        }
    } catch { }

    $resp = $null
    try {
        $resp = Invoke-RestMethod -Uri ($Svc.Url + '/api/session?limit=50&order=desc') -Headers @{ Authorization = $Svc.Auth } -Method Get -TimeoutSec 10 -ErrorAction Stop
    } catch { return $null }
    $items = @($resp.data)
    if ($items.Count -eq 0) { return $null }
    if ($wantTitle) {
        foreach ($it in $items) {
            if ([string]$it.title -eq $wantTitle) {
                return [pscustomobject]@{ Id = [string]$it.id; Title = [string]$it.title; How = 'title' }
            }
        }
    }
    return [pscustomobject]@{ Id = [string]$items[0].id; Title = [string]$items[0].title; How = 'newest' }
}

function Send-InjectPrompt {
    $cfg = Get-InjectConfig
    if (-not $cfg -or -not $cfg.Path) { return 'nofile' }
    if (-not (Test-Path -LiteralPath $cfg.Path -PathType Leaf)) { return 'nofile' }
    $text = ''
    try { $text = [IO.File]::ReadAllText($cfg.Path, [Text.Encoding]::UTF8) } catch { return 'failed' }
    if (-not $text -or -not $text.Trim()) { return 'failed' }

    $svc = Get-OpenCodeService
    if (-not $svc) { return 'nooc' }
    $target = Resolve-InjectSession $svc $cfg
    if (-not $target -or -not $target.Id) { return 'nooc' }

    try {
        $body = @{ text = $text } | ConvertTo-Json -Compress -Depth 3
        $bytes = [Text.Encoding]::UTF8.GetBytes($body)
        $uri = "{0}/api/session/{1}/prompt" -f $svc.Url, [Uri]::EscapeDataString($target.Id)
        $r = Invoke-RestMethod -Uri $uri -Headers @{ Authorization = $svc.Auth } -Method Post -ContentType 'application/json; charset=utf-8' -Body $bytes -TimeoutSec 15 -ErrorAction Stop
        if ($r -and $r.data -and $r.data.id) { return 'ok' }
        return 'failed'
    } catch { return 'failed' }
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
$script:injectBusy    = $false
$script:injectDue     = $null
$script:injectResetAt = $null
$script:injectIdleKey = ''
$script:injectProbeAt = [datetime]::MinValue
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
    $C = $script:C

    # health pill (title bar)
    $alive = ($null -ne $s.WatcherPid)
    $tasksOk = ($s.RotateTask -ne 'missing' -and $s.WatcherTask -ne 'missing')
    if ($alive -and $tasksOk) {
        Set-Pill (Ui 'StatusPill') (Ui 'StatusDot') (Ui 'StatusText') 'LIVE' $C.Green $C.GreenBg $C.GreenBorder
    } elseif ($alive) {
        Set-Pill (Ui 'StatusPill') (Ui 'StatusDot') (Ui 'StatusText') 'PARTIAL' $C.Amber $C.AmberBg $C.AmberBorder
    } else {
        Set-Pill (Ui 'StatusPill') (Ui 'StatusDot') (Ui 'StatusText') 'STOPPED' $C.Red $C.RedBg $C.RedBorder
    }

    # egress ip inside the dial (font auto-fits IPv4 and 39-char IPv6)
    $ip = [string]$s.Egress
    $ipEl = Ui 'EgressIp'
    if (-not $ip -or $ip -eq 'unknown') {
        $ipEl.Text = 'unreachable'; $ipEl.FontSize = 17; $ipEl.Foreground = Br $C.Amber
    } else {
        $ipEl.Text = $ip
        $ipEl.Foreground = Br '#F2F8FF'
        $len = $ip.Length
        if ($len -le 15)      { $ipEl.FontSize = 22 }
        elseif ($len -le 18)  { $ipEl.FontSize = 19 }
        elseif ($len -le 24)  { $ipEl.FontSize = 14 }
        elseif ($len -le 30)  { $ipEl.FontSize = 11.5 }
        else                  { $ipEl.FontSize = 9 }
    }

    # route tell-tale
    if ($s.WarpRoute -eq 'on') {
        Set-Pill (Ui 'RouteBadge') (Ui 'RouteDot') (Ui 'RouteText') 'VIA WARP' $C.Green $C.GreenBg $C.GreenBorder
    } elseif ($s.WarpRoute -eq 'off') {
        Set-Pill (Ui 'RouteBadge') (Ui 'RouteDot') (Ui 'RouteText') 'DIRECT' $C.Amber $C.AmberBg $C.AmberBorder
    } else {
        Set-Pill (Ui 'RouteBadge') (Ui 'RouteDot') (Ui 'RouteText') 'UNKNOWN' $C.Muted $C.ChipBg $C.ChipBorder
    }

    # warp tell-tale
    switch ([string]$s.Warp) {
        'Connected'    { Set-Pill (Ui 'WarpChip') (Ui 'WarpDot') (Ui 'WarpText') 'Connected'    $C.Green $C.GreenBg $C.GreenBorder }
        'Disconnected' { Set-Pill (Ui 'WarpChip') (Ui 'WarpDot') (Ui 'WarpText') 'Disconnected' $C.Red   $C.RedBg   $C.RedBorder }
        'Unable'       { Set-Pill (Ui 'WarpChip') (Ui 'WarpDot') (Ui 'WarpText') 'Unable'       $C.Amber $C.AmberBg $C.AmberBorder }
        default        { Set-Pill (Ui 'WarpChip') (Ui 'WarpDot') (Ui 'WarpText') ([string]$s.Warp) $C.Amber $C.AmberBg $C.AmberBorder }
    }

    # watcher tell-tale
    if ($alive) {
        $wtxt = "ONLINE  -  pid $($s.WatcherPid)"
        Set-Pill (Ui 'TaskWatcherChip') (Ui 'TaskWatcherDot') (Ui 'TaskWatcherText') $wtxt $C.Green $C.GreenBg $C.GreenBorder
    } else {
        Set-Pill (Ui 'TaskWatcherChip') (Ui 'TaskWatcherDot') (Ui 'TaskWatcherText') 'OFFLINE' $C.Red $C.RedBg $C.RedBorder
    }

    # rotate task tell-tale
    $trState = [string]$s.RotateTask
    if ($trState -eq 'Ready') {
        Set-Pill (Ui 'TaskRotateChip') (Ui 'TaskRotateDot') (Ui 'TaskRotateText') 'Ready' $C.Green $C.GreenBg $C.GreenBorder
    } elseif ($trState -eq 'Running') {
        Set-Pill (Ui 'TaskRotateChip') (Ui 'TaskRotateDot') (Ui 'TaskRotateText') 'Running' $C.Cyan '#0E2233' '#1F5A78'
    } elseif ($trState -eq 'missing') {
        Set-Pill (Ui 'TaskRotateChip') (Ui 'TaskRotateDot') (Ui 'TaskRotateText') 'missing' $C.Red $C.RedBg $C.RedBorder
    } else {
        Set-Pill (Ui 'TaskRotateChip') (Ui 'TaskRotateDot') (Ui 'TaskRotateText') $trState $C.Amber $C.AmberBg $C.AmberBorder
    }

    # odometer counters
    (Ui 'StatTotal').Text = [string]$s.TotalRotates
    (Ui 'StatToday').Text = [string]$s.TodayRotates

    $sl = Ui 'StatLast'; $sls = Ui 'StatLastSub'
    if ($s.LastRotate) {
        try {
            $dt = [datetime]::ParseExact([string]$s.LastRotate, 'yyyy-MM-dd HH:mm:ss', $null)
            $sl.Text = $dt.ToString('HH:mm:ss')
            if ($s.LastTo -eq 'not-connected') { $word = 'failed'; $fc = $C.Red }
            elseif ($s.LastFrom -ne $s.LastTo) { $word = 'new ip'; $fc = $C.Green }
            else { $word = 'same edge'; $fc = $C.Amber }
            $sls.Text = "$($dt.ToString('yyyy-MM-dd'))  -  $word"
            $sls.Foreground = Br $fc
        } catch { $sl.Text = '-'; $sls.Text = 'parse error' }
    } else {
        $sl.Text = '-'
        $sls.Text = 'none yet'; $sls.Foreground = Br $C.Sub
    }

    # history rows (latest first, max 8)
    $rows = @()
    $hist = @($s.History)
    if ($hist.Count -gt 0) {
        $shown = @($hist | Select-Object -Last 8)
        [array]::Reverse($shown)
        foreach ($r in $shown) {
            if ($r.To -eq 'not-connected') {
                $badge = 'FAILED'; $fg = $C.Red; $bg = $C.RedBg; $bd = $C.RedBorder
            } elseif ($r.From -ne $r.To) {
                $badge = 'NEW IP'; $fg = $C.Green; $bg = $C.GreenBg; $bd = $C.GreenBorder
            } else {
                $badge = 'SAME EDGE'; $fg = $C.Amber; $bg = $C.AmberBg; $bd = $C.AmberBorder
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

    # speedometer needle + health caption
    Set-Health $s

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
    try { Start-NeedleRev } catch { }
    try {
        Start-Process powershell.exe -WindowStyle Hidden -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$requestScript`"")
    } catch {
        $script:rotating = $false
        (Ui 'RotateBtn').IsEnabled = $true
        (Ui 'RotateLabel').Text = 'ROTATE NOW'
        (Ui 'RotateHint').Foreground = Br $script:C.Red
        (Ui 'RotateHint').Text = 'could not reach the watcher'
        Restore-Gauge
        return
    }
    $script:nextSnap = [datetime]::MinValue
}

function Restore-Gauge {
    if ($script:health) { Set-GaugeRest $script:health.Fg $script:health.Value }
    else { Set-GaugeRest $script:C.Sub 0 }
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
    Restore-Gauge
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
    if ($script:injectBusy -and $script:injectDue -and $now -ge $script:injectDue) {
        $script:injectDue = $null
        $res = 'failed'
        try { $res = Send-InjectPrompt } catch { $res = 'failed' }
        $script:injectBusy = $false
        $ib = Ui 'InjectBtn'
        switch ($res) {
            'ok'     { $ib.Content = 'INJECTED';       $ib.Foreground = Br $script:C.Green }
            'nooc'   { $ib.Content = 'NO OPENCODE';    $ib.Foreground = Br $script:C.Amber }
            'nofile' { $ib.Content = 'NO PROMPT FILE'; $ib.Foreground = Br $script:C.Amber }
            default  { $ib.Content = 'FAILED';         $ib.Foreground = Br $script:C.Red }
        }
        $ib.IsEnabled = $true
        $script:injectResetAt = (Get-Date).AddMilliseconds(1700)
    }
    if ($script:injectResetAt -and $now -ge $script:injectResetAt) {
        $script:injectResetAt = $null
        if (-not $script:injectBusy) { Update-InjectIdle }
    }
    if (-not $script:injectBusy -and -not $script:injectResetAt -and $now -ge $script:injectProbeAt) {
        $script:injectProbeAt = $now.AddSeconds(2)
        try { Update-InjectIdle } catch { }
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
(Ui 'InjectBtn').Add_Click({
    if ($script:injectBusy) { return }
    $ib = Ui 'InjectBtn'
    $cfg = Get-InjectConfig
    $has = ($cfg -and $cfg.Path -and (Test-Path -LiteralPath $cfg.Path -PathType Leaf))
    if (-not $has) {
        $picked = Select-PromptFile
        if (-not $picked) { Update-InjectIdle -Force; return }
        if (-not (Save-InjectPath $picked)) {
            $ib.Content = 'FAILED'
            $ib.Foreground = Br $script:C.Red
            $script:injectResetAt = (Get-Date).AddMilliseconds(1700)
            return
        }
    }
    $script:injectBusy = $true
    $script:injectDue = (Get-Date).AddMilliseconds(120)
    $script:injectResetAt = $null
    $ib.IsEnabled = $false
    $ib.Content = 'INJECTING...'
    $ib.Foreground = Br $script:C.Cyan
})
try {
    $imenu = New-Object System.Windows.Controls.ContextMenu
    $ipick = New-Object System.Windows.Controls.MenuItem
    $ipick.Header = 'Change prompt file...'
    $ipick.Add_Click({
        if ($script:injectBusy) { return }
        $picked = Select-PromptFile
        if ($picked) {
            [void](Save-InjectPath $picked)
            try { Update-InjectIdle -Force } catch { }
        }
    })
    $iclear = New-Object System.Windows.Controls.MenuItem
    $iclear.Header = 'Clear prompt file'
    $iclear.Add_Click({
        if ($script:injectBusy) { return }
        Clear-InjectPath
        try { Update-InjectIdle -Force } catch { }
    })
    [void]$imenu.Items.Add($ipick)
    [void]$imenu.Items.Add($iclear)
    (Ui 'InjectBtn').ContextMenu = $imenu
} catch { }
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

try { Update-InjectIdle -Force } catch { }
try { Initialize-Gauge } catch {
    try { (Ui 'FooterUpdated').Text = 'gauge init error: ' + $_.Exception.Message } catch { }
}
Start-Snapshot
$script:timer.Start()
[void]$win.ShowDialog()

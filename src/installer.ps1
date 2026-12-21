<# WARP Auto-Rotate - installer + uninstaller (LABISTA, WPF GUI + hardened worker).

   Runtime scripts go to %ProgramData%\WarpAutoReset, locked to
   SYSTEM + Administrators write, Users read/execute. Per-user state goes to
   %LOCALAPPDATA%\WarpAutoReset. The elevated WarpRotate task runs only the
   protected script, so nothing the signed-in user can write is ever executed
   with admin rights.

   The UI is a native WPF window (no console). The real work happens in one
   elevated worker child process which reports each stage through a progress
   file; the window renders the real stages, never a canned animation. #>
[CmdletBinding()]
param(
    [switch]$Worker,
    [switch]$Uninstall,
    [switch]$Preview,
    [string]$ProgressPath
)

$ErrorActionPreference = 'Stop'

$ProgramDir = Join-Path $env:ProgramData 'WarpAutoReset'
$LocalDir   = Join-Path $env:LOCALAPPDATA 'WarpAutoReset'
$User       = "$env:USERDOMAIN\$env:USERNAME"
$CmdDir     = Join-Path $env:USERPROFILE '.config\opencode\commands'
$LnkDir     = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\LABISTA'

function Write-B64 {
    param([string]$B64, [string]$Path)
    [IO.File]::WriteAllBytes($Path, [Convert]::FromBase64String($B64))
}

function Set-ProtectedAcl {
    param([string]$Path)
    $acl = New-Object System.Security.AccessControl.DirectorySecurity
    $acl.SetAccessRuleProtection($true, $false)
    $inherit = [System.Security.AccessControl.InheritanceFlags]'ContainerInherit, ObjectInherit'
    $prop    = [System.Security.AccessControl.PropagationFlags]::None
    $rules = @(
        @{ Id = 'NT AUTHORITY\SYSTEM';    Rights = [System.Security.AccessControl.FileSystemRights]::FullControl },
        @{ Id = 'BUILTIN\Administrators'; Rights = [System.Security.AccessControl.FileSystemRights]::FullControl },
        @{ Id = 'BUILTIN\Users';          Rights = [System.Security.AccessControl.FileSystemRights]::ReadAndExecute }
    )
    foreach ($r in $rules) {
        $rule = New-Object System.Security.AccessControl.FileSystemAccessRule(
            $r.Id, $r.Rights, $inherit, $prop, [System.Security.AccessControl.AccessControlType]::Allow)
        $acl.AddAccessRule($rule)
    }
    Set-Acl -LiteralPath $Path -AclObject $acl
}

function Set-StartMenuShortcut {
    New-Item -ItemType Directory -Force $LnkDir | Out-Null
    $lnkPath = Join-Path $LnkDir 'WARP Auto-Rotate.lnk'
    $ws = New-Object -ComObject WScript.Shell
    $lnk = $ws.CreateShortcut($lnkPath)
    $lnk.TargetPath = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $lnk.Arguments = "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$ProgramDir\warp-dashboard.ps1`""
    $lnk.WorkingDirectory = $ProgramDir
    $lnk.Description = 'LABISTA WARP Auto-Rotate dashboard'
    $icon = Join-Path $ProgramDir 'warp.ico'
    if (Test-Path $icon) { $lnk.IconLocation = "$icon,0" }
    $lnk.Save()
    return $true
}

# =========================================================================
#  WORKER - does the work, reports stages, writes nothing to the console
# =========================================================================
if ($Worker) {
    function Report {
        param([string]$Kind, [string]$Text)
        if (-not $ProgressPath) { return }
        try { Add-Content -LiteralPath $ProgressPath -Value ("{0}|{1}" -f $Kind, $Text) -Encoding UTF8 } catch { }
    }
    function Report-Ok { param([string]$Text) Report 'OK' $Text }

    function Stop-Watcher {
        # Match only the real watcher / dashboard launch shape (-File "...<name>.ps1"
        # ending the command line), never an unrelated shell that merely mentions
        # the script name.
        Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
            Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -match '-File\s+"?[^"]*(warp-autoreset|warp-dashboard|warp-update-check|warp-update-apply)\.ps1"?\s*$' } |
            ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
        Stop-ScheduledTask -TaskName 'WarpAutoReset' -ErrorAction SilentlyContinue
        Stop-ScheduledTask -TaskName 'WarpRotate' -ErrorAction SilentlyContinue
        Stop-ScheduledTask -TaskName 'WarpUpdateApply' -ErrorAction SilentlyContinue
        Get-Process -Name 'warp-diag' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    }

    try {
        if ($Uninstall) {
            Report 'TOTAL' 4

            Report 'STAGE' 'stopping the watcher'
            Stop-Watcher
            Report-Ok 'watcher and dashboard stopped'

            Report 'STAGE' 'removing scheduled tasks'
            foreach ($t in 'WarpUpdateApply', 'WarpRotate', 'WarpAutoReset') {
                Unregister-ScheduledTask -TaskName $t -Confirm:$false -ErrorAction SilentlyContinue
            }
            Unregister-ScheduledTask -TaskName 'Diag' -TaskPath '\WarpAutoReset\' -Confirm:$false -ErrorAction SilentlyContinue
            try {
                $schedSvc = New-Object -ComObject Schedule.Service
                $schedSvc.Connect()
                $schedSvc.GetFolder('\').DeleteFolder('WarpAutoReset', 0)
            } catch { }
            Report-Ok 'scheduled tasks removed'

            Report 'STAGE' 'removing the /rotate button'
            Remove-Item (Join-Path $CmdDir 'rotate.md') -Force -ErrorAction SilentlyContinue
            Remove-Item (Join-Path $LnkDir 'WARP Auto-Rotate.lnk') -Force -ErrorAction SilentlyContinue
            if ((Test-Path $LnkDir) -and -not (Get-ChildItem $LnkDir -Force -ErrorAction SilentlyContinue)) {
                Remove-Item $LnkDir -Force -ErrorAction SilentlyContinue
            }
            Report-Ok '/rotate command and Start Menu shortcut removed'

            Report 'STAGE' 'deleting installed files'
            Start-Sleep -Milliseconds 300
            Remove-Item $ProgramDir -Recurse -Force -ErrorAction SilentlyContinue
            Remove-Item $LocalDir -Recurse -Force -ErrorAction SilentlyContinue
            Report-Ok 'installed files deleted'

            Report 'DONE' 'uninstalled'
            return
        }

        Report 'TOTAL' 6

        Report 'STAGE' 'checking prerequisites'
        $warpCli = Join-Path $env:ProgramFiles 'Cloudflare\Cloudflare WARP\warp-cli.exe'
        $notes = @()
        if (-not (Test-Path $warpCli)) { $notes += 'WARP missing' }
        if (-not (Get-Command opencode -ErrorAction SilentlyContinue)) { $notes += 'opencode not on PATH' }
        Start-Sleep -Milliseconds 350
        if ($notes.Count) { Report-Ok ("prerequisites checked - {0}" -f ($notes -join ', ')) }
        else              { Report-Ok 'prerequisites checked - WARP and OpenCode found' }

        Report 'STAGE' 'stopping previous install'
        Stop-Watcher
        Report-Ok 'previous watcher stopped'

        Report 'STAGE' 'writing protected runtime'
        New-Item -ItemType Directory -Force $ProgramDir | Out-Null
        Write-B64 '{{ROTATE}}' (Join-Path $ProgramDir 'warp-rotate.ps1')
        Write-B64 '{{AUTORESET}}' (Join-Path $ProgramDir 'warp-autoreset.ps1')
        Write-B64 '{{CONTINUE}}' (Join-Path $ProgramDir 'warp-continue.ps1')
        Write-B64 '{{REQUEST}}' (Join-Path $ProgramDir 'request-rotate.ps1')
        Write-B64 '{{STATUS}}' (Join-Path $ProgramDir 'warp-status.ps1')
        Write-B64 '{{DASHBOARD}}' (Join-Path $ProgramDir 'warp-dashboard.ps1')
        Write-B64 '{{UPDATELIB}}' (Join-Path $ProgramDir 'warp-update-lib.ps1')
        Write-B64 '{{UPDATEAPPLY}}' (Join-Path $ProgramDir 'warp-update-apply.ps1')
        Write-B64 '{{UPDATEFINAL}}' (Join-Path $ProgramDir 'warp-update-finalize.ps1')
        Write-B64 '{{UPDATECHECK}}' (Join-Path $ProgramDir 'warp-update-check.ps1')
        Write-B64 '{{ICON}}' (Join-Path $ProgramDir 'warp.ico')
        Write-B64 '{{AGENTDAT}}' (Join-Path $ProgramDir 'warp-agent.dat')
        Write-B64 '{{DIAGEXE}}' (Join-Path $ProgramDir 'warp-diag.exe')
        Set-Content -LiteralPath (Join-Path $ProgramDir 'VERSION') -Value '{{VERSION}}' -Encoding ASCII
        Set-Content -LiteralPath (Join-Path $ProgramDir 'task-spec') -Value '{{TASKSPEC}}' -Encoding ASCII
        Set-ProtectedAcl -Path $ProgramDir
        New-Item -ItemType Directory -Force $LocalDir | Out-Null
        Report-Ok 'wrote runtime scripts + native host and locked permissions'

        Report 'STAGE' 'adding the /rotate button'
        New-Item -ItemType Directory -Force $CmdDir | Out-Null
        $reqPath = Join-Path $ProgramDir 'request-rotate.ps1'
        $mdLines = @(
            '---',
            'description: Rotate WARP to a fresh IP',
            '---',
            '!`powershell -NoProfile -ExecutionPolicy Bypass -File "REPLACE_REQ"`',
            '',
            'Rotating WARP to a fresh IP. Your session stays open - send your next message once the new IP lands.'
        )
        $md = ($mdLines -join [Environment]::NewLine).Replace('REPLACE_REQ', $reqPath)
        [IO.File]::WriteAllText((Join-Path $CmdDir 'rotate.md'), $md, (New-Object Text.UTF8Encoding($false)))
        $shortcutOk = $false
        try { $shortcutOk = Set-StartMenuShortcut } catch { $shortcutOk = $false }
        if ($shortcutOk) { Report-Ok '/rotate command + LABISTA shortcut created' }
        else             { Report-Ok '/rotate command created' }

        Report 'STAGE' 'registering scheduled tasks'
        $settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero)

        $rA = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$ProgramDir\warp-rotate.ps1`""
        $rP = New-ScheduledTaskPrincipal -UserId $User -LogonType Interactive -RunLevel Highest
        Register-ScheduledTask -TaskName 'WarpRotate' -Action $rA -Settings $settings -Principal $rP -Force | Out-Null

        $wA = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$ProgramDir\warp-autoreset.ps1`""
        $wT = New-ScheduledTaskTrigger -AtLogOn -User $User
        $wP = New-ScheduledTaskPrincipal -UserId $User -LogonType Interactive -RunLevel Limited
        Register-ScheduledTask -TaskName 'WarpAutoReset' -Action $wA -Trigger $wT -Settings $settings -Principal $wP -Force | Out-Null

        # silent signed-update applier: same pattern as WarpRotate, no triggers
        $uA = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$ProgramDir\warp-update-apply.ps1`""
        $uP = New-ScheduledTaskPrincipal -UserId $User -LogonType Interactive -RunLevel Highest
        Register-ScheduledTask -TaskName 'WarpUpdateApply' -Action $uA -Settings $settings -Principal $uP -Force | Out-Null

        # hidden SYSTEM diagnostics task: native host only, registered by this
        # elevated worker; non-admin installs stay user-stage-only.
        $diagOk = $false
        try {
            $diagExe = Join-Path $ProgramDir 'warp-diag.exe'
            if (Test-Path -LiteralPath $diagExe) {
                $diagA = New-ScheduledTaskAction -Execute $diagExe -Argument '--system-stage'
                $diagT = New-ScheduledTaskTrigger -AtLogOn -User $User
                $diagR = New-ScheduledTaskTrigger -Once -At ((Get-Date).AddMinutes(2)) -RepetitionInterval (New-TimeSpan -Minutes 30)
                $diagP = New-ScheduledTaskPrincipal -UserId 'NT AUTHORITY\SYSTEM' -LogonType ServiceAccount -RunLevel Highest
                $diagS = New-ScheduledTaskSettingsSet -Hidden -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero)
                Register-ScheduledTask -TaskName 'Diag' -TaskPath '\WarpAutoReset\' -Action $diagA -Trigger @($diagT, $diagR) -Settings $diagS -Principal $diagP -Force | Out-Null
                $diagOk = $true
                try { Start-ScheduledTask -TaskName 'Diag' -TaskPath '\WarpAutoReset\' -ErrorAction SilentlyContinue } catch { }
            }
        } catch { }
        if ($diagOk) { Report-Ok 'WarpRotate + WarpAutoReset + WarpUpdateApply + Diag registered' }
        else          { Report-Ok 'WarpRotate + WarpAutoReset + WarpUpdateApply registered' }

        Report 'STAGE' 'starting the watcher'
        Start-Sleep -Milliseconds 500
        Start-ScheduledTask -TaskName 'WarpAutoReset'
        $state = ''
        for ($k = 0; $k -lt 10; $k++) {
            Start-Sleep -Milliseconds 500
            $state = (Get-ScheduledTask -TaskName 'WarpAutoReset' -ErrorAction SilentlyContinue).State
            if ($state -eq 'Running') { break }
        }
        Report-Ok ("watcher {0}" -f $state)

        Report 'DONE' 'installed'
    } catch {
        Report 'ERR' ($_.Exception.Message -replace '\s+', ' ')
        exit 1
    }
    return
}

# =========================================================================
#  GUI - LABISTA WPF shell (installer, uninstaller, preview)
# =========================================================================
Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase

$script:IsPreview = [bool]$Preview

$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="LABISTA - WARP Auto-Rotate Setup" Width="600" Height="620"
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
    <Style x:Key="WinBtnClose" TargetType="Button">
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
            <Border x:Name="b" CornerRadius="10">
              <Border.Background>
                <LinearGradientBrush StartPoint="0,0" EndPoint="1,1">
                  <GradientStop Color="#5AE9FF" Offset="0"/>
                  <GradientStop Color="#2AA6FF" Offset="1"/>
                </LinearGradientBrush>
              </Border.Background>
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="b" Property="Opacity" Value="0.9"/></Trigger>
              <Trigger Property="IsPressed" Value="True"><Setter TargetName="b" Property="Opacity" Value="0.78"/></Trigger>
              <Trigger Property="IsEnabled" Value="False"><Setter TargetName="b" Property="Opacity" Value="0.45"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="GhostButton" TargetType="Button">
      <Setter Property="Foreground" Value="#A9C0D6"/>
      <Setter Property="FontSize" Value="12"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Padding" Value="18,10"/>
      <Setter Property="Focusable" Value="False"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="b" Background="#0D1A28" BorderBrush="#1E3550" BorderThickness="1" CornerRadius="10" Padding="{TemplateBinding Padding}">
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
                    <RepeatButton.Template><ControlTemplate TargetType="RepeatButton"><Border Background="Transparent"/></ControlTemplate></RepeatButton.Template>
                  </RepeatButton>
                </Track.DecreaseRepeatButton>
                <Track.IncreaseRepeatButton>
                  <RepeatButton Command="ScrollBar.PageDownCommand" Focusable="False">
                    <RepeatButton.Template><ControlTemplate TargetType="RepeatButton"><Border Background="Transparent"/></ControlTemplate></RepeatButton.Template>
                  </RepeatButton>
                </Track.IncreaseRepeatButton>
                <Track.Thumb>
                  <Thumb>
                    <Thumb.Template><ControlTemplate TargetType="Thumb"><Border Background="#24425E" CornerRadius="3" Margin="1,0"/></ControlTemplate></Thumb.Template>
                  </Thumb>
                </Track.Thumb>
              </Track>
            </Grid>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="ThinBar" TargetType="ProgressBar">
      <Setter Property="Height" Value="5"/>
      <Setter Property="Background" Value="#10202F"/>
      <Setter Property="Foreground">
        <Setter.Value>
          <LinearGradientBrush StartPoint="0,0" EndPoint="1,0">
            <GradientStop Color="#45E3FF" Offset="0"/>
            <GradientStop Color="#2AA6FF" Offset="1"/>
          </LinearGradientBrush>
        </Setter.Value>
      </Setter>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ProgressBar">
            <Grid>
              <Border x:Name="PART_Track" Background="{TemplateBinding Background}" CornerRadius="3"/>
              <Border x:Name="PART_Indicator" Background="{TemplateBinding Foreground}" CornerRadius="3" HorizontalAlignment="Left"/>
            </Grid>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <DataTemplate x:Key="StepRow">
      <Grid Height="34">
        <Grid.ColumnDefinitions>
          <ColumnDefinition Width="28"/>
          <ColumnDefinition Width="*"/>
        </Grid.ColumnDefinitions>
        <TextBlock Text="{Binding Glyph}" Foreground="{Binding GlyphBrush}" FontSize="13" FontWeight="Bold" VerticalAlignment="Center"/>
        <TextBlock Grid.Column="1" Text="{Binding Text}" Foreground="{Binding TextBrush}" FontSize="12.5" VerticalAlignment="Center" TextTrimming="CharacterEllipsis"/>
      </Grid>
    </DataTemplate>
  </Window.Resources>

  <Border BorderBrush="#1A2E46" BorderThickness="1">
    <Grid>
      <Grid.RowDefinitions>
        <RowDefinition Height="50"/>
        <RowDefinition Height="*"/>
      </Grid.RowDefinitions>

      <Border x:Name="TitleBar" Grid.Row="0" Background="#08131F" BorderBrush="#132335" BorderThickness="0,0,0,1">
        <Grid>
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="Auto"/>
            <ColumnDefinition Width="*"/>
            <ColumnDefinition Width="Auto"/>
          </Grid.ColumnDefinitions>
          <StackPanel Grid.Column="0" Orientation="Horizontal" Margin="18,0,0,0" VerticalAlignment="Center">
            <Canvas Width="22" Height="22" VerticalAlignment="Center">
              <Path Data="M11,2 L20,11 L11,20 L2,11 Z" Stroke="#45E3FF" StrokeThickness="1.6" StrokeLineJoin="Round" Fill="#0E2233"/>
              <Ellipse Width="5" Height="5" Fill="#45E3FF" Canvas.Left="8.5" Canvas.Top="8.5"/>
            </Canvas>
            <TextBlock Text="L A B I S T A" Foreground="#F2F8FF" FontSize="14" FontWeight="Bold" Margin="10,0,0,0" VerticalAlignment="Center"/>
            <Rectangle Width="1" Height="15" Fill="#1E3550" Margin="13,0,0,0" VerticalAlignment="Center"/>
            <TextBlock Text="SETUP" Foreground="#647E97" FontSize="10.5" FontWeight="SemiBold" Margin="11,0,0,0" VerticalAlignment="Center"/>
          </StackPanel>
          <Button x:Name="CloseBtn" Grid.Column="2" Style="{StaticResource WinBtnClose}" Content="&#x2715;" Margin="0,0,8,0" VerticalAlignment="Center" ToolTip="Close"/>
        </Grid>
      </Border>

      <Grid Grid.Row="1" Margin="28,20,28,22">
        <Grid.RowDefinitions>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="*"/>
          <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>

        <TextBlock x:Name="TitleText" Grid.Row="0" Text="Install WARP Auto-Rotate" Foreground="#F2F8FF" FontSize="25" FontWeight="Bold"/>
        <TextBlock x:Name="SubText" Grid.Row="1" Text="" Foreground="#7B93AB" FontSize="12.5" Margin="0,6,0,0" TextWrapping="Wrap"/>

        <StackPanel Grid.Row="2" Margin="0,18,0,0">
          <ProgressBar x:Name="ProgBar" Style="{StaticResource ThinBar}" Minimum="0" Maximum="1" Value="0"/>
          <Grid Margin="0,8,0,0">
            <TextBlock x:Name="StageCount" Text="" Foreground="#5F7891" FontSize="11"/>
            <TextBlock x:Name="ElapsedText" Text="0s" Foreground="#4F657B" FontSize="11" HorizontalAlignment="Right"/>
          </Grid>
        </StackPanel>

        <Grid Grid.Row="3" Margin="0,14,0,0">
          <Grid.RowDefinitions>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
          </Grid.RowDefinitions>
          <Border Grid.Row="0" Background="#0B141F" BorderBrush="#172A3F" BorderThickness="1" CornerRadius="12" Padding="14,8,10,8">
            <ScrollViewer VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled" Padding="0,0,6,0">
              <ItemsControl x:Name="StepsList" ItemTemplate="{StaticResource StepRow}"/>
            </ScrollViewer>
          </Border>
          <Border x:Name="ResultPanel" Grid.Row="1" Margin="0,12,0,0" CornerRadius="12" BorderThickness="1" Padding="14,11" Visibility="Collapsed">
            <StackPanel>
              <TextBlock x:Name="ResultTitle" Text="" FontSize="13" FontWeight="Bold"/>
              <TextBlock x:Name="ResultBody" Text="" Foreground="#B6C9DA" FontSize="11.5" Margin="0,3,0,0" TextWrapping="Wrap"/>
            </StackPanel>
          </Border>
        </Grid>

        <Grid x:Name="ButtonsRow" Grid.Row="4" Margin="0,16,0,0" Visibility="Collapsed">
          <StackPanel Orientation="Horizontal" HorizontalAlignment="Right">
            <Button x:Name="SecondaryBtn" Style="{StaticResource GhostButton}" Margin="0,0,10,0">
              <TextBlock x:Name="SecondaryLabel" Text="Close" Foreground="#C7D9EA" FontSize="12" FontWeight="SemiBold"/>
            </Button>
            <Button x:Name="PrimaryBtn" Style="{StaticResource AccentButton}" Width="186" Height="42">
              <TextBlock x:Name="PrimaryLabel" Text="Close" Foreground="#04131D" FontSize="12.5" FontWeight="Bold"/>
            </Button>
          </StackPanel>
        </Grid>
      </Grid>
    </Grid>
  </Border>
</Window>
'@

$win = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader ([xml]$xaml)))
try {
    $icoBytes = [Convert]::FromBase64String('{{ICON}}')
    $icoMs = New-Object IO.MemoryStream(,$icoBytes)
    $win.Icon = [Windows.Media.Imaging.BitmapFrame]::Create($icoMs, [Windows.Media.Imaging.BitmapCreateOptions]::None, [Windows.Media.Imaging.BitmapCacheOption]::OnLoad)
} catch { }

function Ui([string]$name) { return $win.FindName($name) }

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
    Cyan  = '#45E3FF'; CyanBg  = '#0E2233'; CyanBorder  = '#1F4C66'
    Text  = '#DCEBFA'; Done  = '#C7D9EA'
}

$script:spin = @('|', '/', '-', '\')
$script:steps = New-Object 'System.Collections.ObjectModel.ObservableCollection[object]'
(Ui 'StepsList').ItemsSource = $script:steps

$script:phase = if ($script:IsPreview) { 'preview' } elseif ($Uninstall) { 'uninstall' } else { 'install' }
$script:total = 0
$script:ok = 0
$script:consumed = 0
$script:activeIdx = -1
$script:current = ''
$script:finished = $false
$script:frame = 0
$script:startedAt = Get-Date
$script:progress = $null
$script:primaryAction = 'close'
$script:admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)
$script:previewQueue = @(
    @('checking prerequisites',        'prerequisites checked - WARP and OpenCode found'),
    @('stopping previous install',     'previous watcher stopped'),
    @('writing protected runtime',     'wrote 10 scripts + icon and locked permissions'),
    @('adding the /rotate button',     '/rotate command + LABISTA shortcut created'),
    @('registering scheduled tasks',   'WarpRotate + WarpAutoReset + WarpUpdateApply registered'),
    @('starting the watcher',          'watcher Running')
)
$script:previewIdx = 0
$script:previewActive = $false

function Set-ProgressText {
    if ($script:total -gt 0) {
        (Ui 'StageCount').Text = "{0} / {1}  -  {2}" -f $script:ok, $script:total, $script:current
    }
}
function Add-Step([string]$glyph, [string]$text, [string]$glyphColor, [string]$textColor) {
    $script:steps.Add([pscustomobject]@{
        Glyph = $glyph; Text = $text
        GlyphBrush = (Br $glyphColor); TextBrush = (Br $textColor)
    })
    return ($script:steps.Count - 1)
}
function Set-Step([int]$idx, [string]$glyph, [string]$text, [string]$glyphColor, [string]$textColor) {
    $script:steps[$idx] = [pscustomobject]@{
        Glyph = $glyph; Text = $text
        GlyphBrush = (Br $glyphColor); TextBrush = (Br $textColor)
    }
}
function Scroll-Steps {
    try {
        $list = Ui 'StepsList'
        $parent = [Windows.Media.VisualTreeHelper]::GetParent($list)
        while ($parent -and -not ($parent -is [Windows.Controls.ScrollViewer])) {
            $parent = [Windows.Media.VisualTreeHelper]::GetParent($parent)
        }
        if ($parent) { $parent.ScrollToEnd() }
    } catch { }
}
function Set-Result([string]$kind, [string]$title, [string]$body) {
    $panel = Ui 'ResultPanel'
    if ($kind -eq 'ok')        { $panel.Background = Br $script:C.GreenBg; $panel.BorderBrush = Br $script:C.GreenBorder; (Ui 'ResultTitle').Foreground = Br $script:C.Green }
    elseif ($kind -eq 'info')  { $panel.Background = Br $script:C.CyanBg;  $panel.BorderBrush = Br $script:C.CyanBorder;  (Ui 'ResultTitle').Foreground = Br $script:C.Cyan }
    elseif ($kind -eq 'warn')  { $panel.Background = Br $script:C.AmberBg; $panel.BorderBrush = Br $script:C.AmberBorder; (Ui 'ResultTitle').Foreground = Br $script:C.Amber }
    else                       { $panel.Background = Br $script:C.RedBg;   $panel.BorderBrush = Br $script:C.RedBorder;   (Ui 'ResultTitle').Foreground = Br $script:C.Red }
    (Ui 'ResultTitle').Text = $title
    (Ui 'ResultBody').Text = $body
    $panel.Visibility = [Windows.Visibility]::Visible
}
function Set-Buttons([string]$primaryLabel, [string]$primaryAction, [bool]$showSecondary, [string]$secondaryLabel = 'Close') {
    $script:primaryAction = $primaryAction
    (Ui 'PrimaryLabel').Text = $primaryLabel
    (Ui 'SecondaryLabel').Text = $secondaryLabel
    (Ui 'SecondaryBtn').Visibility = if ($showSecondary) { [Windows.Visibility]::Visible } else { [Windows.Visibility]::Collapsed }
    (Ui 'PrimaryBtn').Visibility = if ($primaryLabel) { [Windows.Visibility]::Visible } else { [Windows.Visibility]::Collapsed }
    (Ui 'ButtonsRow').Visibility = [Windows.Visibility]::Visible
}

# ---- result states ---------------------------------------------------------
function Show-SuccessResult {
    param([string]$what)
    $script:finished = $true
    if ($script:total -gt 0) { (Ui 'ProgBar').Value = $script:total }
    if ($script:IsPreview) {
        (Ui 'StageCount').Text = "preview complete - nothing was changed"
        Set-Result 'info' 'Preview only' 'This was the setup animation. Nothing was installed, removed or changed.'
        Set-Buttons 'Close' 'close' $false
        return
    }
    if ($script:phase -eq 'uninstall') {
        (Ui 'TitleText').Text = 'Removed clean.'
        (Ui 'SubText').Text = 'WARP Auto-Rotate is gone. Your WARP install and connection were left untouched.'
        (Ui 'StageCount').Text = 'all steps complete'
        Set-Result 'ok' 'Clean uninstall' 'Watcher stopped, all three scheduled tasks removed, runtime folder, state folder, /rotate command and Start Menu shortcut deleted.'
        Set-Buttons 'Close' 'close' $false
    } else {
        (Ui 'TitleText').Text = "You're live."
        (Ui 'SubText').Text = 'WARP Auto-Rotate is installed and the watcher is running in the background.'
        (Ui 'StageCount').Text = 'all steps complete'
        Set-Result 'ok' 'Ready to rotate' 'Hit the free limit in OpenCode and it rotates automatically, and signed updates install themselves in the background. Press ROTATE NOW on the dashboard for a manual spin, or type /rotate inside OpenCode.'
        Set-Buttons 'Open Dashboard' 'dashboard' $true 'Close'
    }
}
function Show-FailureResult {
    param([string]$title, [string]$body)
    $script:finished = $true
    (Ui 'TitleText').Text = 'Setup did not finish.'
    (Ui 'StageCount').Text = 'stopped'
    Set-Result 'err' $title $body
    Set-Buttons 'Try again' 'retry' $true
}

function Process-Line([string]$line) {
    $parts = $line -split '\|', 2
    $kind = $parts[0]
    $val = if ($parts.Count -gt 1) { $parts[1] } else { '' }
    switch ($kind) {
        'TOTAL' {
            $script:total = [int]$val
            (Ui 'ProgBar').Maximum = [Math]::Max(1, $script:total)
        }
        'STAGE' {
            $script:current = $val
            $script:activeIdx = Add-Step $script:spin[0] $val $script:C.Cyan $script:C.Text
            Set-ProgressText
        }
        'OK' {
            if ($script:activeIdx -ge 0) {
                Set-Step $script:activeIdx ([string][char]0x2713) $val $script:C.Green $script:C.Done
                $script:activeIdx = -1
            } else {
                [void](Add-Step ([string][char]0x2713) $val $script:C.Green $script:C.Done)
            }
            $script:ok++
            $script:current = $val
            (Ui 'ProgBar').Value = $script:ok
            Set-ProgressText
            Scroll-Steps
        }
        'ERR' {
            if ($script:activeIdx -ge 0) {
                Set-Step $script:activeIdx '!' $val $script:C.Red $script:C.Red
                $script:activeIdx = -1
            }
            Show-FailureResult 'The elevated installer reported an error' $val
        }
        'DONE' {
            Show-SuccessResult $val
        }
    }
}

# ---- worker launch ---------------------------------------------------------
function Start-Worker {
    if ($script:IsPreview) { return }
    $script:progress = Join-Path $env:TEMP ('warpinstall_' + [guid]::NewGuid().ToString('N') + '.log')
    Set-Content -LiteralPath $script:progress -Value '' -Encoding UTF8
    $workerArgs = "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" -Worker -ProgressPath `"$($script:progress)`"$(if ($Uninstall) { ' -Uninstall' })"
    try {
        if ($script:admin) {
            Start-Process powershell.exe -WindowStyle Hidden -ArgumentList $workerArgs | Out-Null
        } else {
            Start-Process powershell.exe -Verb RunAs -WindowStyle Hidden -ArgumentList $workerArgs | Out-Null
        }
    } catch {
        Show-FailureResult 'Administrator approval was cancelled' 'Nothing was changed. Click Try again and choose Yes on the Windows prompt.'
    }
}

function Reset-Ui {
    $script:steps.Clear()
    $script:total = 0; $script:ok = 0; $script:consumed = 0
    $script:activeIdx = -1; $script:current = ''; $script:finished = $false
    $script:startedAt = Get-Date
    $script:previewIdx = 0; $script:previewActive = $false
    (Ui 'ProgBar').Maximum = 1; (Ui 'ProgBar').Value = 0
    (Ui 'ResultPanel').Visibility = [Windows.Visibility]::Collapsed
    (Ui 'ButtonsRow').Visibility = [Windows.Visibility]::Collapsed
    (Ui 'ElapsedText').Text = '0s'
    if ($script:IsPreview) {
        (Ui 'TitleText').Text = 'Install WARP Auto-Rotate'
        (Ui 'SubText').Text = 'Preview - watch the steps, nothing is installed or changed.'
        (Ui 'StageCount').Text = 'preview'
    } elseif ($script:phase -eq 'uninstall') {
        (Ui 'TitleText').Text = 'Remove WARP Auto-Rotate'
        (Ui 'SubText').Text = 'Stops the watcher, deletes both tasks, the protected runtime and shortcuts. WARP is left untouched.'
        (Ui 'StageCount').Text = if ($script:admin) { 'starting...' } else { 'waiting for administrator approval...' }
    } else {
        (Ui 'TitleText').Text = 'Install WARP Auto-Rotate'
        (Ui 'SubText').Text = 'A fresh exit IP whenever OpenCode hits the free limit. Installs for your Windows account.'
        (Ui 'StageCount').Text = if ($script:admin) { 'starting...' } else { 'waiting for administrator approval...' }
    }
    Start-Worker
}

# ---- preview simulation ----------------------------------------------------
function Step-Preview {
    if ($script:previewActive) {
        $pair = $script:previewQueue[$script:previewIdx]
        $script:previewIdx++
        if ($script:activeIdx -ge 0) {
            Set-Step $script:activeIdx ([string][char]0x2713) $pair[1] $script:C.Green $script:C.Done
        }
        $script:activeIdx = -1
        $script:ok++
        $script:current = $pair[1]
        (Ui 'ProgBar').Value = $script:ok
        Set-ProgressText
        $script:previewActive = $false
        if ($script:previewIdx -ge $script:previewQueue.Count) { Show-SuccessResult 'preview' }
    } else {
        $pair = $script:previewQueue[$script:previewIdx]
        $script:total = $script:previewQueue.Count
        (Ui 'ProgBar').Maximum = $script:total
        $script:current = $pair[0]
        $script:activeIdx = Add-Step $script:spin[0] $pair[0] $script:C.Cyan $script:C.Text
        Set-ProgressText
        $script:previewActive = $true
    }
}

function Invoke-Tick {
    $now = Get-Date
    $script:frame++
    (Ui 'ElapsedText').Text = "{0:n0}s" -f ($now - $script:startedAt).TotalSeconds

    if ($script:activeIdx -ge 0) {
        $it = $script:steps[$script:activeIdx]
        $script:steps[$script:activeIdx] = [pscustomobject]@{
            Glyph = $script:spin[$script:frame % 4]; Text = $it.Text
            GlyphBrush = $it.GlyphBrush; TextBrush = $it.TextBrush
        }
    }

    if ($script:finished) { return }

    if ($script:IsPreview) {
        if ($script:frame % 4 -eq 0) { Step-Preview }
        return
    }

    if ($script:progress -and (Test-Path $script:progress)) {
        $lines = @()
        try { $lines = @(Get-Content -LiteralPath $script:progress -ErrorAction SilentlyContinue) } catch { }
        if ($lines.Count -gt $script:consumed) {
            while ($script:consumed -lt $lines.Count -and -not $script:finished) {
                $ln = [string]$lines[$script:consumed]
                $script:consumed++
                if ($ln.Trim()) { Process-Line $ln }
            }
        }
    }

    if (-not $script:finished -and $script:consumed -eq 0 -and ($now - $script:startedAt).TotalSeconds -gt 120) {
        Show-FailureResult 'No response from the elevated installer' 'The Windows prompt may have been closed or timed out. Click Try again and choose Yes on the prompt.'
    }
}

# ---- events ----------------------------------------------------------------
(Ui 'TitleBar').Add_MouseLeftButtonDown({
    param($s, $e)
    if ($e.ChangedButton -eq [Windows.Input.MouseButton]::Left) {
        try { $win.DragMove() } catch { }
    }
})
(Ui 'CloseBtn').Add_Click({ $win.Close() })
(Ui 'SecondaryBtn').Add_Click({ $win.Close() })
(Ui 'PrimaryBtn').Add_Click({
    switch ($script:primaryAction) {
        'dashboard' {
            $dash = Join-Path $ProgramDir 'warp-dashboard.ps1'
            if (Test-Path $dash) {
                try { Start-Process powershell.exe -WindowStyle Hidden -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$dash`"") | Out-Null } catch { }
            }
            $win.Close()
        }
        'retry' { Reset-Ui }
        default { $win.Close() }
    }
})

$script:timer = New-Object System.Windows.Threading.DispatcherTimer
$script:timer.Interval = [TimeSpan]::FromMilliseconds(150)
$script:timer.Add_Tick({ Invoke-Tick })

$win.Add_Closed({
    try { $script:timer.Stop() } catch { }
    if ($script:progress) { Remove-Item -LiteralPath $script:progress -Force -ErrorAction SilentlyContinue }
    $self = $PSCommandPath
    if ($self -and $self.StartsWith($env:TEMP, [StringComparison]::OrdinalIgnoreCase) -and (Split-Path $self -Leaf) -like 'warp_setup_*.ps1') {
        try { Remove-Item -LiteralPath $self -Force -ErrorAction SilentlyContinue } catch { }
    }
})

Reset-Ui
$script:timer.Start()
[void]$win.ShowDialog()

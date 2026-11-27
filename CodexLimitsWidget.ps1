param(
    [string] $CodexExe,
    [switch] $Check, [switch] $Launch
)

$ErrorActionPreference = 'Stop'


if ($Launch) {
    $arguments = '-NoProfile -STA -ExecutionPolicy RemoteSigned -File "{0}"' -f $PSCommandPath
    if ($CodexExe) { $arguments += ' -CodexExe "{0}"' -f $CodexExe }
    $launchInfo = [Diagnostics.ProcessStartInfo]::new((Join-Path $PSHOME 'powershell.exe'), $arguments)
    $launchInfo.UseShellExecute = $false
    $launchInfo.CreateNoWindow = $true
    $widget = [Diagnostics.Process]::Start($launchInfo)
    $widget.Dispose()
    return
}
$readLimits = {
    param([string] $Executable, [string] $ProfileHome)
    $ErrorActionPreference = 'Stop'

    if (!$Executable) { throw 'Codex не найден.' }
    if (!(Test-Path -LiteralPath $ProfileHome -PathType Container)) { throw 'Профиль Codex не найден.' }
    $start = if ([IO.Path]::GetExtension($Executable) -eq '.cmd') {
        $launcher = [Diagnostics.ProcessStartInfo]::new((Join-Path $env:SystemRoot 'System32\cmd.exe'), '/d /s /c ""%CODEX_WIDGET_COMMAND%" app-server"')
        $launcher.UseShellExecute = $false
        $launcher.EnvironmentVariables['CODEX_WIDGET_COMMAND'] = $Executable
        $launcher
    } else {
        [Diagnostics.ProcessStartInfo]::new($Executable, 'app-server')
    }
    $start.UseShellExecute = $false
    $start.EnvironmentVariables['CODEX_HOME'] = $ProfileHome
    $start.CreateNoWindow = $true
    $start.RedirectStandardInput = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $start.StandardOutputEncoding = [Text.Encoding]::UTF8
    $process = [Diagnostics.Process]::Start($start)

    try {
        $null = $process.StandardError.ReadToEndAsync()
        $process.StandardInput.AutoFlush = $true
        $process.StandardInput.WriteLine('{"id":1,"method":"initialize","params":{"clientInfo":{"name":"codex_limits_widget","version":"1.0.0"}}}')
        $deadline = [DateTime]::UtcNow.AddSeconds(15)

        while ($true) {
            $remaining = $deadline - [DateTime]::UtcNow
            $line = $process.StandardOutput.ReadLineAsync()
            if ($remaining.TotalMilliseconds -le 0 -or !$line.Wait($remaining)) {
                throw 'Codex не ответил вовремя.'
            }
            if ($null -eq $line.Result) { throw 'Codex завершил соединение.' }
            $message = $line.Result | ConvertFrom-Json

            switch ($message.id) {
                1 {
                    if ($message.error) { throw 'Не удалось подключиться к Codex.' }
                    $process.StandardInput.WriteLine('{"method":"initialized"}')
                    $process.StandardInput.WriteLine('{"id":2,"method":"account/rateLimits/read"}')
                }
                2 {
                    if ($message.error -or !$message.result) { throw 'Codex не вернул лимиты.' }
                    $limits = $message.result.rateLimitsByLimitId.codex
                    if (!$limits) { $limits = $message.result.rateLimits }
                    $windows = foreach ($windowLimit in @($limits.primary, $limits.secondary)) {
                        if ($null -ne $windowLimit.usedPercent -and $windowLimit.windowDurationMins -in 300, 10080) {
                            [pscustomobject]@{
                                Minutes = [int] $windowLimit.windowDurationMins
                                Percent = [Math]::Max(0, [Math]::Min(100, 100 - [int] $windowLimit.usedPercent))
                                Reset = if ($windowLimit.resetsAt -gt 0) {
                                    [DateTimeOffset]::FromUnixTimeSeconds($windowLimit.resetsAt).LocalDateTime
                                }
                            }
                        }
                    }
                    $resets = $message.result.rateLimitResetCredits
                    $available = foreach ($credit in $resets.credits) {
                        if ($credit.status -eq 'available') {
                            [pscustomobject]@{
                                Expires = if ($credit.expiresAt -gt 0) {
                                    [DateTimeOffset]::FromUnixTimeSeconds($credit.expiresAt).LocalDateTime
                                }
                            }
                        }
                    }
                    [pscustomobject]@{
                        Plan = $limits.planType
                        Windows = @($windows | Where-Object { $_ })
                        ResetCount = $resets.availableCount
                        ResetCredits = @($available | Where-Object { $_ })
                    }
                    return
                }
            }
        }
    } finally {
        try {
            if (!$process.HasExited) {
                $process.StandardInput.Close()
                if (!$process.WaitForExit(400)) {
                    if ($start.FileName -ne $Executable) {
                        $killer = [Diagnostics.ProcessStartInfo]::new((Join-Path $env:SystemRoot 'System32\taskkill.exe'), "/PID $($process.Id) /T /F")
                        $killer.UseShellExecute = $false
                        $killer.CreateNoWindow = $true
                        $killer.RedirectStandardOutput = $true
                        $killer.RedirectStandardError = $true
                        $terminator = [Diagnostics.Process]::Start($killer)
                        try { $null = $terminator.WaitForExit(2000) } finally { $terminator.Dispose() }
                    } else {
                        $process.Kill()
                    }
                }
            }
        } catch [InvalidOperationException] {}
        finally { $process.Dispose() }
    }
}

function Read-WidgetSettings {
    $defaults = @{ Compact = $false; Topmost = $false; Scale = 100; SecondProfile = '' }
    try {
        if (Test-Path -LiteralPath $settingsPath -PathType Leaf) {
            $saved = [IO.File]::ReadAllText($settingsPath) | ConvertFrom-Json
            if ($saved.Compact -is [bool]) { $defaults.Compact = $saved.Compact }
            if ($saved.Topmost -is [bool]) { $defaults.Topmost = $saved.Topmost }
            if ($saved.Scale -in 75,100,125,150) { $defaults.Scale = [int] $saved.Scale }
            if ($saved.SecondProfile -is [string] -and [IO.Path]::IsPathRooted($saved.SecondProfile)) {
                $defaults.SecondProfile = [IO.Path]::GetFullPath($saved.SecondProfile)
            }
        }
    } catch {
        Write-Warning 'Не удалось прочитать настройки виджета.'
    }
    return $defaults
}

function Find-Codex {
    if ($CodexExe -and (Test-Path -LiteralPath $CodexExe -PathType Leaf)) {
        return (Get-Item -LiteralPath $CodexExe).FullName
    }

    $command = Get-Command codex.exe,codex.cmd -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($command) { return $command.Source }

    $package = Get-AppxPackage -Name OpenAI.Codex -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($package.InstallLocation) {
        $embedded = Join-Path $package.InstallLocation 'app\resources\codex.exe'
        if (Test-Path -LiteralPath $embedded -PathType Leaf) { return $embedded }
    }
}

$settingsPath = Join-Path (Join-Path $env:LOCALAPPDATA 'CodexLimitsWidget') 'settings.json'
$defaults = Read-WidgetSettings
$primaryHome = if ($env:CODEX_HOME) {
    [IO.Path]::GetFullPath($env:CODEX_HOME)
} else {
    Join-Path $env:USERPROFILE '.codex'
}
if ($defaults.SecondProfile.TrimEnd('\','/') -eq $primaryHome.TrimEnd('\','/')) { $defaults.SecondProfile = '' }
$CodexExe = Find-Codex

$profiles = @(
    [pscustomobject]@{ Name = 'Desktop'; Home = $primaryHome }
    [pscustomobject]@{ Name = 'Cli'; Home = $defaults.SecondProfile }
)

if ($Check) {
    foreach ($profile in ($profiles | Where-Object Home)) {
        $snapshot = & $readLimits $CodexExe $profile.Home
        [pscustomobject]@{
            Profile = $profile.Name
            Plan = $snapshot.Plan
            Limits = $snapshot.Windows
            AvailableResets = $snapshot.ResetCount
            Expiry = @($snapshot.ResetCredits | ForEach-Object Expires)
        }
    }
    return
}

$mutex = [Threading.Mutex]::new($false, 'Local\CodexLimitsWidget')
$showRequest = [Threading.EventWaitHandle]::new($false, [Threading.EventResetMode]::AutoReset, 'Local\CodexLimitsWidgetShow')
try { $ownsMutex = $mutex.WaitOne(0) }
catch [Threading.AbandonedMutexException] { $ownsMutex = $true }
if (!$ownsMutex) {
    $null = $showRequest.Set()
    $showRequest.Dispose()
    $mutex.Dispose()
    return
}

Add-Type -AssemblyName PresentationFramework, System.Windows.Forms
[xml] $layout = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Лимиты Codex" SizeToContent="WidthAndHeight" WindowStyle="None"
        ResizeMode="NoResize" AllowsTransparency="True" Background="Transparent"
        ShowInTaskbar="True" FontFamily="Segoe UI" UseLayoutRounding="True">
    <Window.Resources>
        <Style TargetType="Button">
            <Setter Property="Width" Value="25"/>
            <Setter Property="Height" Value="25"/>
            <Setter Property="Foreground" Value="#D5DAE7"/>
            <Setter Property="Background" Value="#282F42"/>
            <Setter Property="FontSize" Value="16"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border x:Name="Surface" Background="{TemplateBinding Background}" CornerRadius="8">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="Surface" Property="Background" Value="#3C4660"/>
                            </Trigger>
                            <Trigger Property="IsEnabled" Value="False">
                                <Setter TargetName="Surface" Property="Opacity" Value="0.45"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>
        <Style x:Key="Card" TargetType="Border">
            <Setter Property="Background" Value="#212738"/>
            <Setter Property="CornerRadius" Value="12"/>
            <Setter Property="Padding" Value="8"/>

        </Style>
        <Style x:Key="Percent" TargetType="TextBlock">
            <Setter Property="Foreground" Value="#F5F6FC"/>
            <Setter Property="FontSize" Value="17"/>
            <Setter Property="FontWeight" Value="SemiBold"/>
        </Style>
        <Style x:Key="Reset" TargetType="TextBlock">
            <Setter Property="Foreground" Value="#AEB8CD"/>
            <Setter Property="FontSize" Value="10"/>
            <Setter Property="Margin" Value="0,3,0,0"/>
        </Style>
        <Style TargetType="ProgressBar">
            <Setter Property="Height" Value="4"/>
            <Setter Property="Margin" Value="0,2,0,0"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="ProgressBar">
                        <Grid>
                            <Border x:Name="PART_Track" Background="#3A445B" CornerRadius="3"/>
                            <Border x:Name="PART_Indicator" HorizontalAlignment="Left"
                                    Background="{TemplateBinding Foreground}" CornerRadius="3"/>
                        </Grid>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>
    </Window.Resources>
    <Border x:Name="WidgetRoot" Width="288" Background="#151A28" BorderBrush="#354058" BorderThickness="1" CornerRadius="13" Padding="9">
        <StackPanel TextBlock.Foreground="#EDF0F8" TextBlock.FontSize="12">
            <DockPanel x:Name="MainHeader" Margin="0,0,0,8">
                <Button x:Name="CloseButton" DockPanel.Dock="Right" Content="&#x00D7;"
                        ToolTip="Закрыть" AutomationProperties.Name="Закрыть"/>
                <Button x:Name="RefreshButton" DockPanel.Dock="Right" Content="&#x21BB;" Margin="0,0,5,0"
                        ToolTip="Обновить лимиты" AutomationProperties.Name="Обновить лимиты"/>
                <Button x:Name="SettingsButton" DockPanel.Dock="Right" Content="&#x2699;" Margin="0,0,5,0"
                        ToolTip="Настройки виджета" AutomationProperties.Name="Настройки виджета"/>
                <Border x:Name="DragHandle" Background="Transparent" Cursor="SizeAll">
                    <TextBlock x:Name="WidgetTitle" Text="Лимиты Codex" Margin="2,0,0,0"
                               VerticalAlignment="Center" FontSize="16" FontWeight="SemiBold"/>
                </Border>
            </DockPanel>
            <Border x:Name="SettingsPanel" Visibility="Collapsed" Style="{StaticResource Card}" Margin="0,0,0,8">
                <StackPanel>
                    <TextBlock Text="Настройки" FontWeight="SemiBold" Margin="0,0,0,6"/>
                    <CheckBox x:Name="CompactSetting" Content="Компактный режим" Foreground="#EDF0F8" Margin="0,0,0,5"/>
                    <CheckBox x:Name="TopmostSetting" Content="Поверх окон" Foreground="#EDF0F8"/>
                    <DockPanel Margin="0,9,0,2">
                        <TextBlock x:Name="ScaleValue" DockPanel.Dock="Right" Foreground="#EDF0F8"/>
                        <TextBlock Text="Масштаб"/>
                    </DockPanel>
                    <Slider x:Name="ScaleSetting" Minimum="75" Maximum="150" TickFrequency="25" IsSnapToTickEnabled="True"
                            SmallChange="25" LargeChange="25" AutomationProperties.Name="Масштаб виджета"/>
                    <TextBlock Text="Второй профиль" Margin="0,7,0,2"/>
                    <TextBlock x:Name="SecondProfilePath" Foreground="#AEB8CD" FontSize="10"
                               TextTrimming="CharacterEllipsis" Margin="0,0,0,4"/>
                    <StackPanel Orientation="Horizontal" Margin="0,0,0,1">
                        <Button x:Name="ChooseProfileButton" Width="85" Height="23" FontSize="11" Content="Выбрать…" Margin="0,0,5,0"/>
                        <Button x:Name="ClearProfileButton" Width="52" Height="23" FontSize="11" Content="Убрать"/>
                    </StackPanel>
                </StackPanel>
            </Border>
            <Grid>
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition x:Name="ProfileGap" Width="8"/>
                    <ColumnDefinition x:Name="SecondProfileColumn" Width="*"/>
                </Grid.ColumnDefinitions>

                <StackPanel Grid.Column="0" AutomationProperties.Name="Основной профиль">
                    <TextBlock x:Name="DesktopPlan" Text="Тариф —" Foreground="#AEB8CD" FontSize="10" Margin="3,0,0,4"/>
                    <Border Style="{StaticResource Card}">
                        <StackPanel>
                            <TextBlock x:Name="DesktopTitle" Text="Основной" FontWeight="SemiBold" Foreground="#F5F6FC" Margin="0,0,0,6"/>
                            <DockPanel>
                                <TextBlock x:Name="DesktopFivePercent" ToolTip="Остаток за 5 часов" DockPanel.Dock="Right" Text="—" Style="{StaticResource Percent}"/>
                                <TextBlock x:Name="DesktopFiveLabel" Text="5 часов" VerticalAlignment="Center"/>
                            </DockPanel>
                            <ProgressBar x:Name="DesktopFiveBar" ToolTip="Остаток за 5 часов" AutomationProperties.Name="Остаток за 5 часов"/>
                            <TextBlock x:Name="DesktopFiveReset" Text="Сброс —" Style="{StaticResource Reset}"/>
                            <DockPanel Margin="0,7,0,0">
                                <TextBlock x:Name="DesktopWeekPercent" ToolTip="Остаток за неделю" DockPanel.Dock="Right" Text="—" Style="{StaticResource Percent}"/>
                                <TextBlock x:Name="DesktopWeekLabel" Text="Неделя" VerticalAlignment="Center"/>
                            </DockPanel>
                            <ProgressBar x:Name="DesktopWeekBar" ToolTip="Остаток за неделю" AutomationProperties.Name="Остаток за неделю"/>
                            <TextBlock x:Name="DesktopWeekReset" Text="Сброс —" Style="{StaticResource Reset}"/>
                            <TextBlock x:Name="DesktopStatus" Text="Загрузка…" Margin="0,8,0,0" Foreground="#AEB8CD" FontSize="10"/>
                        </StackPanel>
                    </Border>
                    <TextBlock x:Name="DesktopResetCount" Text="Доступно сбросов —" FontSize="11" Foreground="#EDF0F8" Margin="3,6,3,0"/>
                    <TextBlock x:Name="DesktopResetExpiry" FontSize="10" Foreground="#AEB8CD" Margin="3,2,3,0" TextWrapping="Wrap"/>
                </StackPanel>

                <StackPanel x:Name="SecondProfileCard" Grid.Column="2" AutomationProperties.Name="CLI">
                    <TextBlock x:Name="CliPlan" Text="Тариф —" Foreground="#AEB8CD" FontSize="10" Margin="3,0,0,4"/>
                    <Border Style="{StaticResource Card}">
                        <StackPanel>
                            <TextBlock x:Name="CliTitle" Text="CLI" FontWeight="SemiBold" Foreground="#F5F6FC" Margin="0,0,0,6"/>
                            <DockPanel>
                                <TextBlock x:Name="CliFivePercent" ToolTip="Остаток за 5 часов" DockPanel.Dock="Right" Text="—" Style="{StaticResource Percent}"/>
                                <TextBlock x:Name="CliFiveLabel" Text="5 часов" VerticalAlignment="Center"/>
                            </DockPanel>
                            <ProgressBar x:Name="CliFiveBar" ToolTip="Остаток за 5 часов" AutomationProperties.Name="Остаток за 5 часов"/>
                            <TextBlock x:Name="CliFiveReset" Text="Сброс —" Style="{StaticResource Reset}"/>
                            <DockPanel Margin="0,7,0,0">
                                <TextBlock x:Name="CliWeekPercent" ToolTip="Остаток за неделю" DockPanel.Dock="Right" Text="—" Style="{StaticResource Percent}"/>
                                <TextBlock x:Name="CliWeekLabel" Text="Неделя" VerticalAlignment="Center"/>
                            </DockPanel>
                            <ProgressBar x:Name="CliWeekBar" ToolTip="Остаток за неделю" AutomationProperties.Name="Остаток за неделю"/>
                            <TextBlock x:Name="CliWeekReset" Text="Сброс —" Style="{StaticResource Reset}"/>
                            <TextBlock x:Name="CliStatus" Text="Загрузка…" Margin="0,8,0,0" Foreground="#AEB8CD" FontSize="10"/>
                        </StackPanel>
                    </Border>
                    <TextBlock x:Name="CliResetCount" Text="Доступно сбросов —" FontSize="11" Foreground="#EDF0F8" Margin="3,6,3,0"/>
                    <TextBlock x:Name="CliResetExpiry" FontSize="10" Foreground="#AEB8CD" Margin="3,2,3,0" TextWrapping="Wrap"/>
                </StackPanel>

            </Grid>
            <Button x:Name="OpenCliButton" Width="112" Height="26" FontSize="11" Content="Открыть CLI"
                    HorizontalAlignment="Right" Margin="0,8,0,0" ToolTip="Открыть Codex CLI под вторым аккаунтом"/>
        </StackPanel>
    </Border>
</Window>
'@

$window = [Windows.Markup.XamlReader]::Load([Xml.XmlNodeReader]::new($layout))
$close = $window.FindName('CloseButton')
$refresh = $window.FindName('RefreshButton')
$openCli = $window.FindName('OpenCliButton')


$widgetRoot = $window.FindName('WidgetRoot')
$mainHeader = $window.FindName('MainHeader')
$settingsButton = $window.FindName('SettingsButton')
$settingsPanel = $window.FindName('SettingsPanel')
$compactSetting = $window.FindName('CompactSetting')
$topmostSetting = $window.FindName('TopmostSetting')
$scaleSetting = $window.FindName('ScaleSetting')
$scaleValue = $window.FindName('ScaleValue')
$accountTitles = @($window.FindName('DesktopTitle'), $window.FindName('CliTitle'))
$detailNames = @(
    'DesktopPlan', 'CliPlan', 'DesktopFiveReset', 'DesktopWeekReset', 'CliFiveReset', 'CliWeekReset',
    'DesktopFiveLabel', 'DesktopWeekLabel', 'CliFiveLabel', 'CliWeekLabel', 'DesktopStatus', 'CliStatus',
    'DesktopResetCount', 'DesktopResetExpiry', 'CliResetCount', 'CliResetExpiry',
    'OpenCliButton', 'WidgetTitle', 'CloseButton', 'RefreshButton'
)
$detailControls = @($detailNames | ForEach-Object { $window.FindName($_) })
$secondProfileCard = $window.FindName('SecondProfileCard')
$profileGap = $window.FindName('ProfileGap')
$secondProfileColumn = $window.FindName('SecondProfileColumn')
$profilePathText = $window.FindName('SecondProfilePath')
$chooseProfile = $window.FindName('ChooseProfileButton')
$clearProfile = $window.FindName('ClearProfileButton')

$compactSetting.IsChecked = $defaults.Compact
$topmostSetting.IsChecked = $defaults.Topmost
$scaleSetting.Value = $defaults.Scale

function Apply-WidgetSettings {
    $compact = [bool] $compactSetting.IsChecked
    $factor = $scaleSetting.Value / 100
    $hasSecond = [bool] $states[1].Home
    $designWidth = if ($hasSecond) {
        if ($compact) { 204 } else { 288 }
    } elseif ($compact) { 136 } else { 180 }
    if ($settingsPanel.Visibility -eq [Windows.Visibility]::Visible) {
        $designWidth = [Math]::Max(188, $designWidth)
    }
    $width = $designWidth * $factor
    if ($window.IsLoaded) {
        $widthChange = $width - ($widgetRoot.Width * $widgetRoot.LayoutTransform.ScaleX)
        $window.Left -= $widthChange
    }
    $widgetRoot.Width = $designWidth
    $widgetRoot.LayoutTransform = [Windows.Media.ScaleTransform]::new($factor, $factor)
    $widgetRoot.Padding = if ($compact) { [Windows.Thickness]::new(6) } else { [Windows.Thickness]::new(9) }
    $mainHeader.Margin = if ($compact) { [Windows.Thickness]::new(0,0,0,3) } else { [Windows.Thickness]::new(0,0,0,8) }
    $accountTitleSize = if ($compact) { 10 } else { 12 }
    foreach ($title in $accountTitles) { $title.FontSize = $accountTitleSize }
    $visibility = if ($compact) { [Windows.Visibility]::Collapsed } else { [Windows.Visibility]::Visible }
    foreach ($control in $detailControls) { $control.Visibility = $visibility }
    $secondProfileCard.Visibility = if ($hasSecond) { [Windows.Visibility]::Visible } else { [Windows.Visibility]::Collapsed }
    $profileGap.Width = [Windows.GridLength]::new([int]$hasSecond * 8)
    $secondProfileColumn.Width = if ($hasSecond) {
        [Windows.GridLength]::new(1, [Windows.GridUnitType]::Star)
    } else { [Windows.GridLength]::new(0) }
    if (!$hasSecond) { $openCli.Visibility = [Windows.Visibility]::Collapsed }
    $profilePathText.Text = if ($hasSecond) { $states[1].Home } else { 'Не выбран' }
    $profilePathText.ToolTip = $profilePathText.Text
    $clearProfile.IsEnabled = $hasSecond
    $window.Topmost = [bool] $topmostSetting.IsChecked
    $scaleValue.Text = "$([int] $scaleSetting.Value)%"
}

function Save-WidgetSettings {
    $saved = [ordered]@{
        Compact = [bool] $compactSetting.IsChecked
        Topmost = [bool] $topmostSetting.IsChecked
        Scale = [int] $scaleSetting.Value
        SecondProfile = $states[1].Home
    }
    try {
        $null = [IO.Directory]::CreateDirectory((Split-Path -Parent $settingsPath))
        $tempPath = $settingsPath + '.tmp'
        [IO.File]::WriteAllText($tempPath, ($saved | ConvertTo-Json))
        if ([IO.File]::Exists($settingsPath)) {
            [IO.File]::Replace($tempPath, $settingsPath, [NullString]::Value)
        } else {
            [IO.File]::Move($tempPath, $settingsPath)
        }
    } catch {
        Write-Warning 'Не удалось сохранить настройки виджета.'
    }
}

$onSettingChanged = {
    Apply-WidgetSettings
    Save-WidgetSettings
}
$compactSetting.Add_Click($onSettingChanged)
$topmostSetting.Add_Click($onSettingChanged)
$scaleSetting.Add_ValueChanged($onSettingChanged)
$settingsButton.Add_Click({
    $settingsPanel.Visibility = if ($settingsPanel.Visibility -eq [Windows.Visibility]::Visible) {
        [Windows.Visibility]::Collapsed
    } else {
        [Windows.Visibility]::Visible
    }
    Apply-WidgetSettings
})

$culture = [Globalization.CultureInfo]::GetCultureInfo('ru-RU')
$states = foreach ($profile in $profiles) {
    $prefix = $profile.Name
    @{
        Home = $profile.Home
        Plan = $window.FindName($prefix + 'Plan')
        ResetCount = $window.FindName($prefix + 'ResetCount')
        ResetExpiry = $window.FindName($prefix + 'ResetExpiry')
        Status = $window.FindName($prefix + 'Status')
        Rows = @{
            300 = @{ Percent = $window.FindName($prefix + 'FivePercent'); Bar = $window.FindName($prefix + 'FiveBar'); Reset = $window.FindName($prefix + 'FiveReset'); ResetAt = $null }
            10080 = @{ Percent = $window.FindName($prefix + 'WeekPercent'); Bar = $window.FindName($prefix + 'WeekBar'); Reset = $window.FindName($prefix + 'WeekReset'); ResetAt = $null }
        }
        Job = $null
        Pending = $null
        NextRead = [DateTime]::MinValue
        LastRead = $null
    }
}


function Show-ResetCredits {
    param($state, $snapshot)

    $count = $snapshot.ResetCount
    $state.ResetCount.Text = if ($null -ne $count) { "Доступно сбросов $count" } else { 'Доступно сбросов —' }
    $state.ResetExpiry.Text = ''
    if (!$count) { return }

    $dates = @(foreach ($credit in $snapshot.ResetCredits) {
        if ($credit.Expires) { $credit.Expires.ToString('dd.MM.yy HH:mm', $culture) }
    })
    $lines = @(foreach ($group in ($dates | Group-Object)) {
        if ($count -gt 1) { "$($group.Count) до $($group.Name)" } else { "До $($group.Name)" }
    })
    if ($count -gt $dates.Count) {
        $lines += if ($dates.Count) { 'Остальные: срок не указан' } else { 'Срок не указан' }
    }
    $state.ResetExpiry.Text = $lines -join [Environment]::NewLine
}

function New-CliLaunchInfo {
    if (!$CodexExe) { throw 'Codex не найден.' }
    $start = [Diagnostics.ProcessStartInfo]::new((Join-Path $env:SystemRoot 'System32\cmd.exe'))
    # START opens an independent window even when the widget's host is hidden.
    $start.Arguments = '/d /v:off /c start "Codex CLI" /normal "%SystemRoot%\System32\cmd.exe" /d /v:on /s /k ""!CODEX_WIDGET_COMMAND!""'
    $start.CreateNoWindow = $true
    $start.UseShellExecute = $false
    $documents = [Environment]::GetFolderPath('MyDocuments')
    if ($documents -and (Test-Path -LiteralPath $documents -PathType Container)) {
        $start.WorkingDirectory = $documents
    }
    $start.EnvironmentVariables['CODEX_HOME'] = $states[1].Home
    $start.EnvironmentVariables['CODEX_WIDGET_COMMAND'] = $CodexExe
    return $start
}

$planLabels = @{
    team = 'Business'
    business = 'Business'
    business_standard = 'Business Standard'
    business_premium = 'Business Premium'
    free = 'Free'
    go = 'Go'
    plus = 'Plus'
    pro = 'Pro'
    enterprise = 'Enterprise'
    edu = 'Edu'
}
$healthy = [Windows.Media.BrushConverter]::new().ConvertFromString('#86E6C1')
$warning = [Windows.Media.BrushConverter]::new().ConvertFromString('#F7CD77')
$critical = [Windows.Media.BrushConverter]::new().ConvertFromString('#FF8994')
$muted = [Windows.Media.BrushConverter]::new().ConvertFromString('#AEB8CD')

function Start-Refresh {
    param($state)
    if (!$state.Home -or $state.Job) { return }
    $state.JobHome = $state.Home
    $state.Job = [PowerShell]::Create().AddScript($readLimits.ToString()).AddArgument($CodexExe).AddArgument($state.Home)
    $state.Pending = $state.Job.BeginInvoke()
}


function Format-LimitCountdown {
    param($resetAt, [DateTime] $now)
    if (!$resetAt) { return 'Сброс —' }

    $remaining = $resetAt.ToUniversalTime() - $now
    if ($remaining.TotalSeconds -le 0) { return 'Ожидаем обновления' }
    if ($remaining.TotalMinutes -lt 1) { return 'Через < 1 мин' }

    $minutes = [int] [Math]::Ceiling($remaining.TotalMinutes)
    $time = [TimeSpan]::FromMinutes($minutes)
    if ($time.Days -gt 0) { return "Через $($time.Days) д $($time.Hours) ч" }
    if ($time.Hours -gt 0) { return "Через $($time.Hours) ч $($time.Minutes) мин" }
    "Через $minutes мин"
}

function Update-Profile {
    param($state)
    if (!$state.Job) {
        if ([DateTime]::UtcNow -ge $state.NextRead) { Start-Refresh $state }
        return
    }
    if (!$state.Pending.IsCompleted) { return }

    try {
        $snapshot = $state.Job.EndInvoke($state.Pending) | Select-Object -First 1
        if ($state.Home -ne $state.JobHome) { return }
        if ($state.Job.HadErrors -or !$snapshot) { throw 'Не удалось обновить лимиты.' }
        $plan = $snapshot.Plan
        $state.Plan.Text = if (!$plan) { 'Тариф —' } elseif ($planLabels.ContainsKey($plan)) {
            $planLabels[$plan]
        } else { $plan }
        Show-ResetCredits $state $snapshot
        $limits = $snapshot.Windows
        foreach ($minutes in $state.Rows.Keys) {
            $row = $state.Rows[$minutes]
            $limit = $limits | Where-Object Minutes -EQ $minutes | Select-Object -First 1
            $row.Percent.Text = if ($limit) { "$($limit.Percent)%" } else { '—' }
            $row.Bar.Value = if ($limit) { $limit.Percent } else { 0 }
            $color = if (!$limit) { $muted } elseif ($limit.Percent -le 10) { $critical }
                elseif ($limit.Percent -le 25) { $warning } else { $healthy }
            $row.Percent.Foreground = $color
            $row.Bar.Foreground = $color
            $row.ResetAt = $limit.Reset
        }
        $state.LastRead = if ($limits.Count) { Get-Date }
        $state.Status.Text = if ($state.LastRead) {
            'Данные на ' + $state.LastRead.ToString('HH:mm')
        } else { 'Нет данных' }
    } catch {
        if ($state.Home -ne $state.JobHome) { return }
        $state.Status.Text = if (!$CodexExe) { 'Codex не найден' } elseif (!(Test-Path -LiteralPath $state.Home -PathType Container)) {
            'Профиль не найден'
        } elseif ($state.LastRead) {
            'Нет связи · ' + $state.LastRead.ToString('HH:mm')
        } else { 'Лимиты недоступны' }
    } finally {
        $state.Job.Dispose()
        $state.Job = $null
        $state.Pending = $null
        $state.NextRead = if ($state.Home -eq $state.JobHome) { [DateTime]::UtcNow.AddMinutes(1) } else { [DateTime]::MinValue }
    }
}


function Set-SecondProfile {
    param([string] $path)
    $state = $states[1]
    if ($state.Home -eq $path) { return }

    # Let a pending read exit normally so its child process is cleaned up.
    $state.Home = $path
    $state.LastRead = $null
    $state.NextRead = [DateTime]::MinValue
    $state.Plan.Text = 'Тариф —'
    $state.Status.Text = 'Загрузка…'
    $state.ResetCount.Text = 'Доступно сбросов —'
    $state.ResetExpiry.Text = ''
    foreach ($row in $state.Rows.Values) {
        $row.Percent.Text = '—'
        $row.Percent.Foreground = $muted
        $row.Bar.Value = 0
        $row.ResetAt = $null
    }
    Apply-WidgetSettings
    Save-WidgetSettings
    Start-Refresh $state
}

$chooseProfile.Add_Click({
    $dialog = [Windows.Forms.FolderBrowserDialog]::new()
    try {
        $dialog.Description = 'Выбери папку CODEX_HOME второго профиля Codex.'
        $dialog.ShowNewFolderButton = $false
        if ($states[1].Home -and (Test-Path -LiteralPath $states[1].Home -PathType Container)) {
            $dialog.SelectedPath = $states[1].Home
        }
        if ($dialog.ShowDialog() -ne [Windows.Forms.DialogResult]::OK) { return }
        $selected = [IO.Path]::GetFullPath($dialog.SelectedPath)
        if ($selected.TrimEnd('\','/') -eq $primaryHome.TrimEnd('\','/')) {
            $null = [Windows.MessageBox]::Show($window, 'Эта папка уже используется первым профилем.', 'Лимиты Codex')
            return
        }
        Set-SecondProfile $selected
    } finally {
        $dialog.Dispose()
    }
})
$clearProfile.Add_Click({ Set-SecondProfile '' })

Apply-WidgetSettings

$timer = [Windows.Threading.DispatcherTimer]::new()
$timer.Interval = [TimeSpan]::FromMilliseconds(400)
$timer.Add_Tick({
    if ($showRequest.WaitOne(0)) { $null = $window.Activate() }
    $now = [DateTime]::UtcNow
    foreach ($state in $states) {
        Update-Profile $state
        foreach ($row in $state.Rows.Values) {
            if ($row.Reset.Visibility -eq [Windows.Visibility]::Visible) {
                $text = Format-LimitCountdown $row.ResetAt $now
                if ($row.Reset.Text -ne $text) { $row.Reset.Text = $text }
            }
        }
    }
    $refresh.IsEnabled = -not ($states | Where-Object { $_.Job })
})

$workArea = [Windows.SystemParameters]::WorkArea
$window.Left = $workArea.Right - ($widgetRoot.Width * $widgetRoot.LayoutTransform.ScaleX) - 24
$window.Top = $workArea.Top + 24
$window.FindName('DragHandle').Add_MouseLeftButtonDown({ $window.DragMove() })
$close.Add_Click({ $window.Close() })
$openCli.Add_Click({
    try {
        $start = New-CliLaunchInfo
        if (!(Test-Path -LiteralPath $start.EnvironmentVariables['CODEX_HOME'] -PathType Container)) {
            throw 'Профиль CLI не найден.'
        }
        $process = [Diagnostics.Process]::Start($start)
        $process.Dispose()
    } catch {
        $null = [Windows.MessageBox]::Show($window, 'Не удалось открыть CLI под вторым аккаунтом.', 'Лимиты Codex')
    }
})
$refresh.Add_Click({
    $refresh.IsEnabled = $false
    foreach ($state in $states) { Start-Refresh $state }
})
$window.Add_Loaded({
    $refresh.IsEnabled = $false
    foreach ($state in $states) { Start-Refresh $state }
    $timer.Start()
})

try { $null = $window.ShowDialog() }
finally {
    $timer.Stop()
    foreach ($state in $states) {
        if ($state.Job) {
            $state.Job.Stop()
            $state.Job.Dispose()
        }
    }
    $showRequest.Dispose()
    $mutex.ReleaseMutex()
    $mutex.Dispose()
}

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, Microsoft.VisualBasic

$ErrorActionPreference = 'SilentlyContinue'
$script:BaseDir    = Split-Path -Parent $MyInvocation.MyCommand.Path
$script:ConfigPath = Join-Path $script:BaseDir 'config.json'
$script:BackupPath = Join-Path $script:BaseDir 'backup_original.json'
$script:BootBat    = Join-Path $script:BaseDir 'boot_manager.bat'
$script:TaskName   = 'CustomBootManager'

# .NET classes for reliable WPF DataGrid binding
class AppItem {
    [bool]$Selected
    [bool]$IsEditable
    [bool]$IsNativeActive
    [string]$Name
    [string]$Scope
    [string]$WindowsState
    [string]$Command
    [string]$ApprovedPath
}

class ServiceItem {
    [bool]$Selected
    [bool]$IsEditable
    [string]$Name
    [string]$DisplayName
    [string]$StartMode
    [string]$ControlStatus
    [string]$State
}

$script:AppsList        = New-Object 'System.Collections.ObjectModel.ObservableCollection[AppItem]'
$script:ServicesList    = New-Object 'System.Collections.ObjectModel.ObservableCollection[ServiceItem]'
$script:UpdatingUI      = $false
$script:ActiveProfIdx   = 0
$script:BannerDismissed = $false

# ------------------------------------------------------------------
# PROTECTION FILTERS (Core Windows Security & Essential Drivers)
# ------------------------------------------------------------------
$script:ProtectedApps = @(
    'SecurityHealth*', '*SecHealthUI*', '*WindowsDefender*', '*WindowsSecurity*',
    'RtkAudUService*', '*Realtek*', '*DTS*', 'CustomBootManager*', 'GerenciadorBoot*'
)

$script:ProtectedServices = @(
    'NVDisplay*', '*Realtek*', 'Rtk*', '*DTS*', '*Audio*', '*SmartSound*', 'IntcAudio*',
    '*RstMw*', '*esif*', '*ipf*', '*dptf*', 'jhi_service', 'LMS', 'WMIRegistrationService',
    '*Killer*', '*MediaTek*', 'mtkbtsvc', '*Synaptics*', '*ETD*', '*Touchpad*',
    '*Defender*', 'WinDefend', 'WdNisSvc', '*Security*', 'Sense', 'MpsSvc', 'WlanSvc', 'BthServ'
)

$script:ManageableExtraServices = @(
    'Everything', 'SbieSvc', 'ClickToRunSvc', 'WSLService',
    'OneApp.IGCC.WinService', '*IntelGraphics*', 'igccservice',
    'NvTelemetryContainer', 'edgeupdate', 'edgeupdatem', 'gupdate', 'gupdatem', 'BraveElevationService'
)

# Rules used to automatically generate the Light and Moderate preset profiles
$script:HeavyAppsLight = @(
    '*edge*', '*brave*', '*chrome*', '*firefox*', '*opera*',
    '*whatsapp*', '*teams*', '*onedrive*', '*phone*', '*crossdevice*',
    '*widget*', '*copilot*', '*office*', '*steam*', '*discord*', '*epic*', '*spotify*'
)

$script:CutServicesLight = @(
    'NvTelemetryContainer', 'edgeupdate*', 'gupdate*', 'BraveElevationService'
)

$script:KeepAppsModerate = @(
    '*LightBulb*', '*f.lux*', '*EarTrumpet*', '*AutoHotkey*', '*PowerToys*'
)

function Matches-Any($text, $patterns) {
    if ([string]::IsNullOrEmpty($text)) { return $false }
    foreach ($p in $patterns) { if ($text -like $p) { return $true } }
    return $false
}

function Test-ApprovedEnabled($regPath, $valName) {
    if (-not (Test-Path -LiteralPath $regPath)) { return $true }
    $bytes = (Get-ItemProperty -LiteralPath $regPath -Name $valName -ErrorAction SilentlyContinue).$valName
    if ($null -eq $bytes -or $bytes.Length -eq 0) { return $true }
    return (($bytes[0] % 2) -eq 0)
}

function Set-ApprovedState($regPath, $valName, [bool]$enable) {
    if ([string]::IsNullOrEmpty($regPath)) { return }
    if (-not (Test-Path -LiteralPath $regPath)) { New-Item -Path $regPath -Force | Out-Null }
    $b = if ($enable) { [byte[]](2,0,0,0,0,0,0,0,0,0,0,0) } else { [byte[]](3,0,0,0,0,0,0,0,0,0,0,0) }
    Set-ItemProperty -LiteralPath $regPath -Name $valName -Value $b -Type Binary -Force
}

function Map-StartType($mode) {
    switch ($mode) {
        'Auto'     { return 'Automatic' }
        'Manual'   { return 'Manual' }
        'Disabled' { return 'Disabled' }
        default    { return 'Manual' }
    }
}

# ------------------------------------------------------------------
# READ WINDOWS STARTUP APPS (CLASSIC + STORE/MSIX) AND SERVICES
# ------------------------------------------------------------------
function Load-WindowsData {
    $script:AppsList.Clear()
    $script:ServicesList.Clear()

    # 1. Classic Registry Run keys (HKCU / HKLM / WOW6432Node)
    $runSources = @(
        @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'; Scope = 'HKCU'; Approved = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run' },
        @{ Path = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Run'; Scope = 'HKLM'; Approved = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run' },
        @{ Path = 'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Run'; Scope = 'HKLM32'; Approved = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run32' }
    )

    foreach ($src in $runSources) {
        if (-not (Test-Path -LiteralPath $src.Path)) { continue }
        $props = (Get-Item -LiteralPath $src.Path).Property
        foreach ($name in $props) {
            if (Matches-Any $name $script:ProtectedApps) { continue }
            $cmd = (Get-ItemProperty -LiteralPath $src.Path -Name $name).$name
            if ([string]::IsNullOrWhiteSpace($cmd)) { continue }
            $isNative = Test-ApprovedEnabled $src.Approved $name
            $item = [AppItem]::new()
            $item.Selected       = $false
            $item.IsEditable     = $true
            $item.IsNativeActive = $isNative
            $item.Name           = $name
            $item.Scope          = $src.Scope
            $item.WindowsState   = if ($isNative) { 'Windows (Always Runs)' } else { 'Disabled' }
            $item.Command        = $cmd
            $item.ApprovedPath   = $src.Approved
            $script:AppsList.Add($item)
        }
    }

    # 2. Startup Folders (Current User and All Users)
    $startupFolders = @(
        @{ Dir = [Environment]::GetFolderPath('Startup');       Scope = 'Startup';  Approved = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\StartupFolder' },
        @{ Dir = [Environment]::GetFolderPath('CommonStartup'); Scope = 'StartupG'; Approved = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\StartupFolder' }
    )
    foreach ($sf in $startupFolders) {
        if ([string]::IsNullOrEmpty($sf.Dir) -or (-not (Test-Path -LiteralPath $sf.Dir))) { continue }
        Get-ChildItem -LiteralPath $sf.Dir -File | Where-Object { $_.Extension -in @('.lnk','.exe','.bat','.cmd') } | ForEach-Object {
            if ($_.Name -like '*boot_manager*' -or $_.Name -like '*gerenciador_boot*') { return }
            $isNative = Test-ApprovedEnabled $sf.Approved $_.Name
            $item = [AppItem]::new()
            $item.Selected       = $false
            $item.IsEditable     = $true
            $item.IsNativeActive = $isNative
            $item.Name           = $_.Name
            $item.Scope          = $sf.Scope
            $item.WindowsState   = if ($isNative) { 'Windows (Always Runs)' } else { 'Disabled' }
            $item.Command        = "`"$($_.FullName)`""
            $item.ApprovedPath   = $sf.Approved
            $script:AppsList.Add($item)
        }
    }

    # 3. Microsoft Store / MSIX Apps (e.g., WhatsApp, Teams, etc.)
    $uwpRoot = 'HKCU:\Software\Classes\Local Settings\Software\Microsoft\Windows\CurrentVersion\AppModel\SystemAppData'
    if (Test-Path -LiteralPath $uwpRoot) {
        $startAppsMap = @{}
        Get-StartApps | ForEach-Object {
            if ($_.AppID -match '^([^!]+)!(.+)$') {
                $pfnKey = $matches[1]
                if (-not $startAppsMap.ContainsKey($pfnKey)) {
                    $startAppsMap[$pfnKey] = [PSCustomObject]@{ DisplayName = $_.Name; AUMID = $_.AppID }
                }
            }
        }

        $installedPfns = @{}
        Get-AppxPackage | ForEach-Object { $installedPfns[$_.PackageFamilyName] = $_ }

        $usedNames = @($script:AppsList | ForEach-Object { $_.Name })

        Get-ChildItem -LiteralPath $uwpRoot | ForEach-Object {
            $pfn = $_.PSChildName
            if (-not $installedPfns.ContainsKey($pfn)) { return }

            Get-ChildItem -LiteralPath $_.PSPath | ForEach-Object {
                $taskId = $_.PSChildName
                $taskRegPath = "$uwpRoot\$pfn\$taskId"
                $props = Get-ItemProperty -LiteralPath $taskRegPath -ErrorAction SilentlyContinue
                if ($null -eq $props -or $null -eq $props.State) { return }
                if ($props.State -isnot [int] -and $props.State -isnot [long]) { return }

                $dispName = ''
                $aumid    = ''
                if ($startAppsMap.ContainsKey($pfn)) {
                    $dispName = $startAppsMap[$pfn].DisplayName
                    $aumid    = $startAppsMap[$pfn].AUMID
                } else {
                    $pkg = $installedPfns[$pfn]
                    $dispName = $pkg.Name
                    $manifest = Get-AppxPackageManifest -Package $pkg -ErrorAction SilentlyContinue
                    $appNode = @($manifest.Package.Applications.Application)[0]
                    if ($null -ne $appNode -and $appNode.Id) {
                        $aumid = "$pfn!$($appNode.Id)"
                    }
                }

                if ([string]::IsNullOrWhiteSpace($dispName) -or [string]::IsNullOrWhiteSpace($aumid)) { return }
                if ((Matches-Any $dispName $script:ProtectedApps) -or (Matches-Any $pfn $script:ProtectedApps)) { return }

                $finalName = $dispName
                if ($usedNames -contains $finalName) { $finalName = "$dispName ($taskId)" }
                $usedNames += $finalName

                $isNative = ([int]$props.State -in @(2, 4))

                $item = [AppItem]::new()
                $item.Selected       = $false
                $item.IsEditable     = $true
                $item.IsNativeActive = $isNative
                $item.Name           = $finalName
                $item.Scope          = 'Store'
                $item.WindowsState   = if ($isNative) { 'Windows (Always Runs)' } else { 'Disabled' }
                $item.Command        = "explorer.exe shell:AppsFolder\$aumid"
                $item.ApprovedPath   = $taskRegPath
                $script:AppsList.Add($item)
            }
        }
    }

    Merge-CustomApps

    # 4. Windows Services (third-party and manageable extras only)
    $srvs = Get-CimInstance Win32_Service | Sort-Object DisplayName
    foreach ($s in $srvs) {
        if ((Matches-Any $s.Name $script:ProtectedServices) -or (Matches-Any $s.DisplayName $script:ProtectedServices)) { continue }

        $rawPath = $s.PathName
        $exePath = ''
        if ($rawPath -match '^"([^"]+)"') { $exePath = $matches[1] }
        elseif ($rawPath -match '^(.+?\.exe)\b') { $exePath = $matches[1] }
        else { $exePath = ($rawPath -split '\s+')[0] }

        $isExtra = (Matches-Any $s.Name $script:ManageableExtraServices) -or (Matches-Any $s.DisplayName $script:ManageableExtraServices)
        $isThirdParty = $false

        if (-not $isExtra) {
            if ([string]::IsNullOrEmpty($exePath)) { continue }
            if ($exePath -like "$env:SystemRoot\*") { continue }
            if ($exePath -like "*\Windows Defender\*") { continue }
            if ($exePath -like "*\Realtek\*" -or $exePath -like "*\DTS\*" -or $exePath -like "*\NVIDIA Corporation\Display.NvContainer\*") { continue }

            $company = ''
            if (Test-Path -LiteralPath $exePath) {
                $company = (Get-Item -LiteralPath $exePath).VersionInfo.CompanyName
            }
            if ($company -like '*Microsoft*') { continue }
            $isThirdParty = $true
        }

        if ($isExtra -or $isThirdParty) {
            $srv = [ServiceItem]::new()
            $srv.Selected      = $false
            $srv.IsEditable    = $true
            $srv.Name          = $s.Name
            $srv.DisplayName   = $s.DisplayName
            $srv.StartMode     = $s.StartMode
            $srv.ControlStatus = if ($s.StartMode -eq 'Auto') { 'Windows (Always Runs)' } elseif ($s.StartMode -eq 'Disabled') { 'Disabled' } else { 'Manual (Off at Boot)' }
            $srv.State         = $s.State
            $script:ServicesList.Add($srv)
        }
    }
}

function Merge-CustomApps {
    if ($null -eq $script:Config) { return }
    $existing = @($script:AppsList | ForEach-Object { $_.Name })
    foreach ($prof in @($script:Config.Profiles)) {
        foreach ($a in @($prof.Apps)) {
            if ($a.Scope -eq 'Custom' -and ($existing -notcontains $a.Name)) {
                $item = [AppItem]::new()
                $item.Selected       = $false
                $item.IsEditable     = $true
                $item.IsNativeActive = $false
                $item.Name           = $a.Name
                $item.Scope          = 'Custom'
                $item.WindowsState   = 'Custom Shortcut'
                $item.Command        = $a.Command
                $item.ApprovedPath   = ''
                $script:AppsList.Add($item)
                $existing += $a.Name
            }
        }
    }
}

# ------------------------------------------------------------------
# PRESET PROFILES, CONFIGURATION & SAFE BACKUP
# ------------------------------------------------------------------
function Build-PresetProfiles {
    $enabledApps  = @($script:AppsList | Where-Object { $_.IsNativeActive })
    $autoServices = @($script:ServicesList | Where-Object { $_.StartMode -eq 'Auto' })

    $toAppObj = {
        param($list)
        @($list | ForEach-Object {
            [PSCustomObject]@{ Name = $_.Name; Command = $_.Command; Scope = $_.Scope }
        })
    }

    # 1. Windows (current intact startup snapshot)
    $pWindows = [PSCustomObject]@{
        Name             = 'Windows'
        IsWindowsProfile = $true
        Locked           = $false
        Apps             = (& $toAppObj $enabledApps)
        Services         = @($autoServices | ForEach-Object { $_.Name })
    }

    # 2. Light (keeps daily utilities, cuts heavy browsers/chat/bloat/telemetry)
    $appsLight = @($enabledApps  | Where-Object { -not (Matches-Any $_.Name $script:HeavyAppsLight) })
    $srvsLight = @($autoServices | Where-Object { -not (Matches-Any $_.Name $script:CutServicesLight) })
    $pLight = [PSCustomObject]@{
        Name             = 'Light'
        IsWindowsProfile = $false
        Locked           = $false
        Apps             = (& $toAppObj $appsLight)
        Services         = @($srvsLight | ForEach-Object { $_.Name })
    }

    # 3. Moderate (lightweight comfort/peripheral utilities only, no extra services)
    $appsMod = @($enabledApps | Where-Object { Matches-Any $_.Name $script:KeepAppsModerate })
    $pModerate = [PSCustomObject]@{
        Name             = 'Moderate'
        IsWindowsProfile = $false
        Locked           = $false
        Apps             = (& $toAppObj $appsMod)
        Services         = @()
    }

    # 4. Aggressive (completely clean startup, protected Windows core + drivers only)
    $pAggressive = [PSCustomObject]@{
        Name             = 'Aggressive'
        IsWindowsProfile = $false
        Locked           = $false
        Apps             = @()
        Services         = @()
    }

    return @($pWindows, $pLight, $pModerate, $pAggressive)
}

function New-AppBackupEntry($app) {
    $bytes = $null
    $state = $null
    if ($app.Scope -eq 'Store') {
        if (Test-Path -LiteralPath $app.ApprovedPath) {
            $rawState = (Get-ItemProperty -LiteralPath $app.ApprovedPath -Name 'State' -ErrorAction SilentlyContinue).State
            if ($null -ne $rawState) { $state = [int]$rawState }
        }
    } else {
        if (Test-Path -LiteralPath $app.ApprovedPath) {
            $raw = (Get-ItemProperty -LiteralPath $app.ApprovedPath -Name $app.Name -ErrorAction SilentlyContinue).($app.Name)
            if ($null -ne $raw) { $bytes = [int[]]$raw }
        }
    }
    return [PSCustomObject]@{
        Name          = $app.Name
        Scope         = $app.Scope
        ApprovedPath  = $app.ApprovedPath
        OriginalBytes = $bytes
        OriginalState = $state
    }
}

function Ensure-Backup([bool]$force = $false) {
    $bApps  = New-Object System.Collections.ArrayList
    $bServs = New-Object System.Collections.ArrayList

    if ((Test-Path -LiteralPath $script:BackupPath) -and (-not $force)) {
        $existing = Get-Content -LiteralPath $script:BackupPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $appKeys = @{}
        $srvKeys = @{}
        foreach ($ea in @($existing.Apps)) {
            [void]$bApps.Add($ea)
            $appKeys["$($ea.Scope)|$($ea.Name)"] = $true
        }
        foreach ($es in @($existing.Services)) {
            [void]$bServs.Add($es)
            $srvKeys[$es.Name] = $true
        }

        $changed = $false
        foreach ($a in $script:AppsList) {
            if ($a.Scope -eq 'Custom') { continue }
            $key = "$($a.Scope)|$($a.Name)"
            if (-not $appKeys.ContainsKey($key)) {
                [void]$bApps.Add((New-AppBackupEntry $a))
                $appKeys[$key] = $true
                $changed = $true
            }
        }
        foreach ($s in $script:ServicesList) {
            if (-not $srvKeys.ContainsKey($s.Name)) {
                [void]$bServs.Add([PSCustomObject]@{
                    Name              = $s.Name
                    DisplayName       = $s.DisplayName
                    OriginalStartType = (Map-StartType $s.StartMode)
                })
                $srvKeys[$s.Name] = $true
                $changed = $true
            }
        }
        if (-not $changed) { return $false }

        $backup = [PSCustomObject]@{
            CreatedAt = if ($existing.CreatedAt) { $existing.CreatedAt } else { (Get-Date).ToString('yyyy-MM-dd HH:mm:ss') }
            UpdatedAt = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
            Apps      = @($bApps)
            Services  = @($bServs)
        }
        $backup | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $script:BackupPath -Encoding UTF8
        return $true
    }

    foreach ($a in $script:AppsList) {
        if ($a.Scope -eq 'Custom') { continue }
        [void]$bApps.Add((New-AppBackupEntry $a))
    }
    foreach ($s in $script:ServicesList) {
        [void]$bServs.Add([PSCustomObject]@{
            Name              = $s.Name
            DisplayName       = $s.DisplayName
            OriginalStartType = (Map-StartType $s.StartMode)
        })
    }

    $backup = [PSCustomObject]@{
        CreatedAt = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
        Apps      = @($bApps)
        Services  = @($bServs)
    }
    $backup | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $script:BackupPath -Encoding UTF8
    return $true
}

function Load-Config {
    if (Test-Path -LiteralPath $script:ConfigPath) {
        $raw = Get-Content -LiteralPath $script:ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $profs = New-Object System.Collections.ArrayList
        foreach ($p in @($raw.Profiles)) {
            $isWin = [bool]($p.IsWindowsProfile -or $p.Name -eq 'Windows')
            [void]$profs.Add([PSCustomObject]@{
                Name             = $p.Name
                IsWindowsProfile = $isWin
                Locked           = [bool]$p.Locked
                Apps             = @($p.Apps)
                Services         = @($p.Services)
            })
        }

        $presets = Build-PresetProfiles
        $existingNames = @($profs | ForEach-Object { $_.Name })
        if (-not ($profs | Where-Object { $_.IsWindowsProfile })) {
            $profs.Insert(0, $presets[0])
            $existingNames += 'Windows'
        }
        $legacyNames = @('Leve', 'Moderado', 'Agressivo')
        $hasAnyPreset = $false
        foreach ($ln in ($legacyNames + @('Light', 'Moderate', 'Aggressive'))) {
            if ($existingNames -contains $ln) { $hasAnyPreset = $true; break }
        }
        if (-not $hasAnyPreset) {
            foreach ($pr in $presets[1..3]) {
                [void]$profs.Add($pr)
            }
        }

        $script:Config = [PSCustomObject]@{
            Theme          = if ($raw.Theme) { $raw.Theme } else { 'Dark' }
            TimeoutSeconds = if ($raw.TimeoutSeconds) { [int]$raw.TimeoutSeconds } else { 15 }
            DefaultProfile = if ($raw.DefaultProfile) { $raw.DefaultProfile } else { 'Windows' }
            BootInstalled  = [bool]$raw.BootInstalled
            Profiles       = $profs
        }
    } else {
        $profs = New-Object System.Collections.ArrayList
        foreach ($pr in (Build-PresetProfiles)) { [void]$profs.Add($pr) }
        $script:Config = [PSCustomObject]@{
            Theme          = 'Dark'
            TimeoutSeconds = 15
            DefaultProfile = 'Windows'
            BootInstalled  = $false
            Profiles       = $profs
        }
    }
}

function Save-ConfigFile {
    $out = [PSCustomObject]@{
        Theme          = $script:Config.Theme
        TimeoutSeconds = [int]$script:Config.TimeoutSeconds
        DefaultProfile = $script:Config.DefaultProfile
        BootInstalled  = [bool]$script:Config.BootInstalled
        Profiles       = @($script:Config.Profiles)
    }
    $out | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $script:ConfigPath -Encoding UTF8
}

# ------------------------------------------------------------------
# WPF INTERFACE (XAML)
# ------------------------------------------------------------------
[xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Windows Startup &amp; Boot Manager"
        Height="650" Width="1040" MinHeight="560" MinWidth="880"
        WindowStartupLocation="CenterScreen"
        Background="{DynamicResource BgBrush}" Foreground="{DynamicResource TextBrush}"
        FontFamily="Segoe UI" FontSize="13">
    <Window.Resources>
        <SolidColorBrush x:Key="BgBrush" Color="#111827"/>
        <SolidColorBrush x:Key="SidebarBrush" Color="#1F2937"/>
        <SolidColorBrush x:Key="CardBrush" Color="#1E293B"/>
        <SolidColorBrush x:Key="TextBrush" Color="#F3F4F6"/>
        <SolidColorBrush x:Key="SubTextBrush" Color="#9CA3AF"/>
        <SolidColorBrush x:Key="BorderBrush" Color="#374151"/>
        <SolidColorBrush x:Key="AccentBrush" Color="#3B82F6"/>
        <SolidColorBrush x:Key="InputBgBrush" Color="#0F172A"/>

        <Style TargetType="Button">
            <Setter Property="Background" Value="{DynamicResource CardBrush}"/>
            <Setter Property="Foreground" Value="{DynamicResource TextBrush}"/>
            <Setter Property="BorderBrush" Value="{DynamicResource BorderBrush}"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="Padding" Value="12,6"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}"
                                BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="5" Padding="{TemplateBinding Padding}">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter Property="Opacity" Value="0.85"/>
                            </Trigger>
                            <Trigger Property="IsEnabled" Value="False">
                                <Setter Property="Opacity" Value="0.4"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <Style TargetType="TabItem">
            <Setter Property="Foreground" Value="{DynamicResource SubTextBrush}"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="TabItem">
                        <Border Name="TabBorder" Background="Transparent" BorderBrush="Transparent"
                                BorderThickness="0,0,0,2" Padding="14,8" Margin="0,0,4,0" Cursor="Hand">
                            <ContentPresenter ContentSource="Header" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsSelected" Value="True">
                                <Setter TargetName="TabBorder" Property="BorderBrush" Value="{DynamicResource AccentBrush}"/>
                                <Setter Property="Foreground" Value="{DynamicResource TextBrush}"/>
                                <Setter Property="FontWeight" Value="SemiBold"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <Style TargetType="DataGridColumnHeader">
            <Setter Property="Background" Value="{DynamicResource SidebarBrush}"/>
            <Setter Property="Foreground" Value="{DynamicResource TextBrush}"/>
            <Setter Property="BorderBrush" Value="{DynamicResource BorderBrush}"/>
            <Setter Property="BorderThickness" Value="0,0,1,1"/>
            <Setter Property="Padding" Value="8,6"/>
            <Setter Property="FontWeight" Value="SemiBold"/>
        </Style>

        <Style TargetType="DataGridCell">
            <Setter Property="Padding" Value="6,4"/>
            <Setter Property="BorderThickness" Value="0"/>
            <Setter Property="Foreground" Value="{DynamicResource TextBrush}"/>
            <Style.Triggers>
                <Trigger Property="IsSelected" Value="True">
                    <Setter Property="Background" Value="#2563EB"/>
                    <Setter Property="Foreground" Value="#FFFFFF"/>
                </Trigger>
            </Style.Triggers>
        </Style>
    </Window.Resources>

    <Grid>
        <Grid.RowDefinitions>
            <RowDefinition Height="56"/>
            <RowDefinition Height="*"/>
            <RowDefinition Height="36"/>
        </Grid.RowDefinitions>

        <!-- Top Bar -->
        <Border Grid.Row="0" Background="{DynamicResource SidebarBrush}" BorderBrush="{DynamicResource BorderBrush}" BorderThickness="0,0,0,1" Padding="16,0">
            <Grid>
                <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                    <TextBlock Text="Windows Startup Manager" FontSize="17" FontWeight="Bold" VerticalAlignment="Center"/>
                    <TextBlock x:Name="txtAdminBadge" Text="  [ADMIN]" FontSize="12" FontWeight="Bold" Foreground="#22C55E" VerticalAlignment="Center"/>
                </StackPanel>
                <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" VerticalAlignment="Center">
                    <TextBlock Text="Countdown (s):" VerticalAlignment="Center" Foreground="{DynamicResource SubTextBrush}" Margin="0,0,6,0"/>
                    <TextBox x:Name="txtTimeout" Width="46" Height="28" VerticalContentAlignment="Center" HorizontalContentAlignment="Center"
                             Background="{DynamicResource InputBgBrush}" Foreground="{DynamicResource TextBrush}" BorderBrush="{DynamicResource BorderBrush}" Margin="0,0,12,0"/>
                    <Button x:Name="btnTheme" Content="Light Theme" Margin="0,0,10,0"/>
                    <Button x:Name="btnSave" Content="Save Config" Background="#2563EB" Foreground="#FFFFFF" BorderThickness="0"/>
                </StackPanel>
            </Grid>
        </Border>

        <!-- Main Body -->
        <Grid Grid.Row="1">
            <Grid.ColumnDefinitions>
                <ColumnDefinition Width="235"/>
                <ColumnDefinition Width="*"/>
            </Grid.ColumnDefinitions>

            <!-- Sidebar: Profiles -->
            <Border Grid.Column="0" Background="{DynamicResource SidebarBrush}" BorderBrush="{DynamicResource BorderBrush}" BorderThickness="0,0,1,0" Padding="12">
                <DockPanel>
                    <TextBlock DockPanel.Dock="Top" Text="BOOT PROFILES" FontSize="11" FontWeight="Bold" Foreground="{DynamicResource SubTextBrush}" Margin="2,0,0,8"/>

                    <StackPanel DockPanel.Dock="Bottom" Margin="0,10,0,0">
                        <Button x:Name="btnNewProfile" Content="+ New Profile" Margin="0,0,0,6"/>
                        <Button x:Name="btnSetDefault" Content="Set as Default" Margin="0,0,0,6"/>
                        <Button x:Name="btnDelProfile" Content="Delete Profile" Foreground="#EF4444"/>
                    </StackPanel>

                    <ListBox x:Name="lstProfiles" Background="{DynamicResource InputBgBrush}" Foreground="{DynamicResource TextBrush}"
                             BorderBrush="{DynamicResource BorderBrush}" Padding="4"/>
                </DockPanel>
            </Border>

            <!-- Main Area: New Items Banner + Tabs -->
            <DockPanel Grid.Column="1" Margin="14,10,14,10">
                <Border x:Name="pnlNewItemsBanner" DockPanel.Dock="Top" Visibility="Collapsed"
                        Background="{DynamicResource CardBrush}" BorderBrush="#F59E0B" BorderThickness="1"
                        CornerRadius="6" Padding="10,8" Margin="0,0,0,8">
                    <DockPanel>
                        <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center" Margin="10,0,0,0">
                            <Button x:Name="btnBannerManage" Content="Add to Profile" Background="#2563EB" Foreground="#FFFFFF" BorderThickness="0" Padding="10,4" Margin="0,0,6,0"/>
                            <Button x:Name="btnBannerBlock" Content="Block Everywhere" Padding="10,4" Margin="0,0,6,0"/>
                            <Button x:Name="btnBannerDismiss" Content="Dismiss" Padding="8,4"/>
                        </StackPanel>
                        <TextBlock x:Name="txtNewItemsBanner" TextWrapping="Wrap" VerticalAlignment="Center" Foreground="{DynamicResource TextBrush}" FontWeight="SemiBold"/>
                    </DockPanel>
                </Border>
                <TabControl Background="Transparent" BorderThickness="0">
                    <!-- TAB 1: APPS -->
                    <TabItem Header="Startup Programs">
                        <DockPanel Margin="0,8,0,0">
                            <StackPanel DockPanel.Dock="Top" Orientation="Horizontal" Margin="0,0,0,8">
                                <TextBlock x:Name="txtProfileHintApps" VerticalAlignment="Center" Foreground="{DynamicResource SubTextBrush}" Margin="0,0,12,0"/>
                                <Button x:Name="btnAddApp" Content="+ Add .exe / .lnk"/>
                            </StackPanel>
                            <DataGrid x:Name="dgApps" AutoGenerateColumns="False" CanUserAddRows="False"
                                      Background="{DynamicResource CardBrush}" RowBackground="{DynamicResource CardBrush}"
                                      AlternatingRowBackground="{DynamicResource SidebarBrush}" BorderBrush="{DynamicResource BorderBrush}"
                                      GridLinesVisibility="Horizontal" HorizontalGridLinesBrush="{DynamicResource BorderBrush}" HeadersVisibility="Column">
                                <DataGrid.Columns>
                                    <DataGridTemplateColumn Header="Profile" Width="56">
                                        <DataGridTemplateColumn.CellTemplate>
                                            <DataTemplate>
                                                <CheckBox IsChecked="{Binding Selected, Mode=TwoWay, UpdateSourceTrigger=PropertyChanged}"
                                                          IsEnabled="{Binding IsEditable}" HorizontalAlignment="Center" VerticalAlignment="Center"/>
                                            </DataTemplate>
                                        </DataGridTemplateColumn.CellTemplate>
                                    </DataGridTemplateColumn>
                                    <DataGridTextColumn Header="Program" Binding="{Binding Name}" Width="185" IsReadOnly="True"/>
                                    <DataGridTextColumn Header="Source" Binding="{Binding Scope}" Width="75" IsReadOnly="True"/>
                                    <DataGridTextColumn Header="Startup Control" Binding="{Binding WindowsState}" Width="155" IsReadOnly="True"/>
                                    <DataGridTextColumn Header="Command" Binding="{Binding Command}" Width="*" IsReadOnly="True"/>
                                </DataGrid.Columns>
                            </DataGrid>
                        </DockPanel>
                    </TabItem>

                    <!-- TAB 2: SERVICES -->
                    <TabItem Header="Windows Services (Admin)">
                        <DockPanel Margin="0,8,0,0">
                            <DockPanel DockPanel.Dock="Top" Margin="0,0,0,8">
                                <StackPanel DockPanel.Dock="Left" Orientation="Horizontal">
                                    <Button x:Name="btnSrvManual" Content="Selected -> Manual" Margin="0,0,8,0"/>
                                    <Button x:Name="btnSrvAuto" Content="Selected -> Automatic" Margin="0,0,8,0"/>
                                    <Button x:Name="btnSrvReload" Content="Reload List"/>
                                </StackPanel>
                                <TextBlock x:Name="txtProfileHintSrvs" HorizontalAlignment="Right" VerticalAlignment="Center" Foreground="{DynamicResource SubTextBrush}"/>
                            </DockPanel>
                            <DataGrid x:Name="dgServices" AutoGenerateColumns="False" CanUserAddRows="False"
                                      Background="{DynamicResource CardBrush}" RowBackground="{DynamicResource CardBrush}"
                                      AlternatingRowBackground="{DynamicResource SidebarBrush}" BorderBrush="{DynamicResource BorderBrush}"
                                      GridLinesVisibility="Horizontal" HorizontalGridLinesBrush="{DynamicResource BorderBrush}" HeadersVisibility="Column">
                                <DataGrid.Columns>
                                    <DataGridTemplateColumn Header="Start" Width="56">
                                        <DataGridTemplateColumn.CellTemplate>
                                            <DataTemplate>
                                                <CheckBox IsChecked="{Binding Selected, Mode=TwoWay, UpdateSourceTrigger=PropertyChanged}"
                                                          IsEnabled="{Binding IsEditable}" HorizontalAlignment="Center" VerticalAlignment="Center"/>
                                            </DataTemplate>
                                        </DataGridTemplateColumn.CellTemplate>
                                    </DataGridTemplateColumn>
                                    <DataGridTextColumn Header="Service" Binding="{Binding Name}" Width="160" IsReadOnly="True"/>
                                    <DataGridTextColumn Header="Display Name" Binding="{Binding DisplayName}" Width="*" IsReadOnly="True"/>
                                    <DataGridTextColumn Header="Startup Control" Binding="{Binding ControlStatus}" Width="155" IsReadOnly="True"/>
                                    <DataGridTextColumn Header="Start Mode" Binding="{Binding StartMode}" Width="75" IsReadOnly="True"/>
                                    <DataGridTextColumn Header="Status" Binding="{Binding State}" Width="75" IsReadOnly="True"/>
                                </DataGrid.Columns>
                            </DataGrid>
                        </DockPanel>
                    </TabItem>

                    <!-- TAB 3: BACKUP & INSTALL -->
                    <TabItem Header="Apply to Windows &amp; Backup">
                        <StackPanel Margin="0,12,0,0">
                            <Border Background="{DynamicResource CardBrush}" BorderBrush="{DynamicResource BorderBrush}" BorderThickness="1" CornerRadius="6" Padding="14" Margin="0,0,0,12">
                                <StackPanel>
                                    <TextBlock Text="1. Take Control of Startup (Recommended)" FontSize="15" FontWeight="Bold" Margin="0,0,0,6"/>
                                    <TextBlock TextWrapping="Wrap" Foreground="{DynamicResource SubTextBrush}" Margin="0,0,0,12"
                                               Text="Automatically creates an intact backup of Windows, locks the 'Windows' profile as the original snapshot, disables managed startup apps natively (including Microsoft Store apps), sets managed auto-start services to Manual, and registers boot_manager.bat to run at logon."/>
                                    <StackPanel Orientation="Horizontal">
                                        <Button x:Name="btnApplyWindows" Content="Apply and Install at Boot" Background="#16A34A" Foreground="#FFFFFF" BorderThickness="0" Margin="0,0,10,0"/>
                                        <Button x:Name="btnTestBat" Content="Test boot_manager.bat"/>
                                    </StackPanel>
                                </StackPanel>
                            </Border>

                            <Border Background="{DynamicResource CardBrush}" BorderBrush="{DynamicResource BorderBrush}" BorderThickness="1" CornerRadius="6" Padding="14">
                                <StackPanel>
                                    <TextBlock Text="2. Safe Backup of Original Settings" FontSize="15" FontWeight="Bold" Margin="0,0,0,6"/>
                                    <TextBlock x:Name="txtBackupStatus" TextWrapping="Wrap" Foreground="{DynamicResource SubTextBrush}" Margin="0,0,0,12"/>
                                    <StackPanel Orientation="Horizontal">
                                        <Button x:Name="btnCreateBackup" Content="Create / Update Backup Now" Margin="0,0,10,0"/>
                                        <Button x:Name="btnRestoreBackup" Content="Restore Original &amp; Uninstall" Background="#DC2626" Foreground="#FFFFFF" BorderThickness="0"/>
                                    </StackPanel>
                                </StackPanel>
                            </Border>
                        </StackPanel>
                    </TabItem>
                </TabControl>
            </DockPanel>
        </Grid>

        <!-- Status Bar -->
        <Border Grid.Row="2" Background="{DynamicResource SidebarBrush}" BorderBrush="{DynamicResource BorderBrush}" BorderThickness="0,1,0,0" Padding="14,0">
            <TextBlock x:Name="txtStatus" Text="Ready." VerticalAlignment="Center" Foreground="{DynamicResource SubTextBrush}"/>
        </Border>
    </Grid>
</Window>
'@

$reader = New-Object System.Xml.XmlNodeReader $xaml
$window = [Windows.Markup.XamlReader]::Load($reader)

# Controls
$txtAdminBadge      = $window.FindName('txtAdminBadge')
$txtTimeout         = $window.FindName('txtTimeout')
$btnTheme           = $window.FindName('btnTheme')
$btnSave            = $window.FindName('btnSave')
$lstProfiles        = $window.FindName('lstProfiles')
$btnNewProfile      = $window.FindName('btnNewProfile')
$btnSetDefault      = $window.FindName('btnSetDefault')
$btnDelProfile      = $window.FindName('btnDelProfile')
$txtProfileHintApps = $window.FindName('txtProfileHintApps')
$txtProfileHintSrvs = $window.FindName('txtProfileHintSrvs')
$btnAddApp          = $window.FindName('btnAddApp')
$dgApps             = $window.FindName('dgApps')
$btnSrvManual       = $window.FindName('btnSrvManual')
$btnSrvAuto         = $window.FindName('btnSrvAuto')
$btnSrvReload       = $window.FindName('btnSrvReload')
$dgServices         = $window.FindName('dgServices')
$btnApplyWindows    = $window.FindName('btnApplyWindows')
$btnTestBat         = $window.FindName('btnTestBat')
$txtBackupStatus    = $window.FindName('txtBackupStatus')
$btnCreateBackup    = $window.FindName('btnCreateBackup')
$btnRestoreBackup   = $window.FindName('btnRestoreBackup')
$txtStatus          = $window.FindName('txtStatus')
$pnlNewItemsBanner  = $window.FindName('pnlNewItemsBanner')
$txtNewItemsBanner  = $window.FindName('txtNewItemsBanner')
$btnBannerManage    = $window.FindName('btnBannerManage')
$btnBannerBlock     = $window.FindName('btnBannerBlock')
$btnBannerDismiss   = $window.FindName('btnBannerDismiss')

function New-Brush($hex) {
    $c = [System.Windows.Media.ColorConverter]::ConvertFromString($hex)
    return [System.Windows.Media.SolidColorBrush]::new($c)
}

function Set-ThemeBrush($key, $hex) {
    $c = [System.Windows.Media.ColorConverter]::ConvertFromString($hex)
    $b = [System.Windows.Media.SolidColorBrush]::new($c)
    $window.Resources[$key] = $b.psobject.BaseObject
}

function Apply-Theme($theme) {
    if ($theme -eq 'Light') {
        Set-ThemeBrush 'BgBrush'      '#F3F4F6'
        Set-ThemeBrush 'SidebarBrush' '#E5E7EB'
        Set-ThemeBrush 'CardBrush'    '#FFFFFF'
        Set-ThemeBrush 'TextBrush'    '#111827'
        Set-ThemeBrush 'SubTextBrush' '#4B5563'
        Set-ThemeBrush 'BorderBrush'  '#CBD5E1'
        Set-ThemeBrush 'InputBgBrush' '#FFFFFF'
        $btnTheme.Content = 'Dark Theme'
    } else {
        Set-ThemeBrush 'BgBrush'      '#111827'
        Set-ThemeBrush 'SidebarBrush' '#1F2937'
        Set-ThemeBrush 'CardBrush'    '#1E293B'
        Set-ThemeBrush 'TextBrush'    '#F3F4F6'
        Set-ThemeBrush 'SubTextBrush' '#9CA3AF'
        Set-ThemeBrush 'BorderBrush'  '#374151'
        Set-ThemeBrush 'InputBgBrush' '#0F172A'
        $btnTheme.Content = 'Light Theme'
    }
    $script:Config.Theme = $theme
}

function Disable-NativeApp($app) {
    if ($app.Scope -eq 'Custom' -or (-not $app.IsNativeActive)) { return $false }
    if ($app.Scope -eq 'Store') {
        Set-ItemProperty -LiteralPath $app.ApprovedPath -Name 'State' -Value 1 -Type DWord -Force
    } else {
        Set-ApprovedState $app.ApprovedPath $app.Name $false
    }
    $app.IsNativeActive = $false
    return $true
}

function Set-ServiceManual($srv) {
    if ($srv.StartMode -ne 'Auto') { return $false }
    Set-Service -Name $srv.Name -StartupType Manual -ErrorAction SilentlyContinue
    if ($?) {
        $srv.StartMode = 'Manual'
        return $true
    }
    return $false
}

function Update-ControlLabels {
    $managedApps = @{}
    $managedSrvs = @{}
    foreach ($p in $script:Config.Profiles) {
        foreach ($a in @($p.Apps))     { $managedApps[$a.Name] = $true }
        foreach ($s in @($p.Services)) { $managedSrvs[$s] = $true }
    }
    foreach ($a in $script:AppsList) {
        if ($a.Scope -eq 'Custom') {
            $a.WindowsState = 'Custom Shortcut'
        } elseif ($a.IsNativeActive) {
            $a.WindowsState = 'Windows (Always Runs)'
        } elseif ($managedApps.ContainsKey($a.Name)) {
            $a.WindowsState = 'Boot Manager'
        } else {
            $a.WindowsState = 'Disabled'
        }
    }
    foreach ($s in $script:ServicesList) {
        if ($s.StartMode -eq 'Auto') {
            $s.ControlStatus = 'Windows (Always Runs)'
        } elseif ($s.StartMode -eq 'Disabled') {
            $s.ControlStatus = 'Disabled'
        } elseif ($managedSrvs.ContainsKey($s.Name)) {
            $s.ControlStatus = 'Boot Manager'
        } else {
            $s.ControlStatus = 'Manual (Off at Boot)'
        }
    }
}

function Update-ActionUI {
    $btnSave.Content = if ($script:Config.BootInstalled) { 'Save & Apply' } else { 'Save Config' }
}

function Refresh-NewItemsBanner {
    if ((-not $script:Config.BootInstalled) -or $script:BannerDismissed) {
        $pnlNewItemsBanner.Visibility = 'Collapsed'
        return
    }
    $activeApps = @($script:AppsList | Where-Object { $_.Scope -ne 'Custom' -and $_.IsNativeActive })
    $autoSrvs   = @($script:ServicesList | Where-Object { $_.StartMode -eq 'Auto' })
    $total = $activeApps.Count + $autoSrvs.Count
    if ($total -eq 0) {
        $pnlNewItemsBanner.Visibility = 'Collapsed'
        return
    }
    $labels = @()
    foreach ($a in $activeApps) { $labels += $a.Name }
    foreach ($s in $autoSrvs)   { $labels += "$($s.Name) (Service)" }
    $preview = (@($labels | Select-Object -First 3)) -join ', '
    if ($total -gt 3) { $preview += " (+$($total - 3) more)" }
    $txtNewItemsBanner.Text = "$total Windows startup item(s) still launch natively (even in Clean/Aggressive mode): $preview"
    $pnlNewItemsBanner.Visibility = 'Visible'
}

function Sync-WindowsState([bool]$registerTask = $false) {
    # 1. Incremental backup before modifying any Windows entry
    Ensure-Backup $false | Out-Null

    # 2. Collect all apps and services managed across profiles
    $managedApps = @{}
    $managedSrvs = @{}
    foreach ($p in $script:Config.Profiles) {
        foreach ($a in @($p.Apps))     { $managedApps[$a.Name] = $true }
        foreach ($s in @($p.Services)) { $managedSrvs[$s] = $true }
    }

    # 3. Disable managed apps in Windows native autorun (Classic + Store/MSIX)
    foreach ($a in $script:AppsList) {
        if ($managedApps.ContainsKey($a.Name)) {
            Disable-NativeApp $a | Out-Null
        }
    }

    # 4. Set managed auto-start services to Manual
    foreach ($s in $script:ServicesList) {
        if ($managedSrvs.ContainsKey($s.Name)) {
            Set-ServiceManual $s | Out-Null
        }
    }

    # 5. Register boot_manager.bat in Task Scheduler when requested
    if ($registerTask) {
        if (Test-Path -LiteralPath $script:BootBat) {
            Unregister-ScheduledTask -TaskName 'GerenciadorBootPersonalizado' -Confirm:$false -ErrorAction SilentlyContinue
            $action    = New-ScheduledTaskAction -Execute 'cmd.exe' -Argument "/c `"$($script:BootBat)`""
            $trigger   = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME
            $principal = New-ScheduledTaskPrincipal -UserId $env:USERNAME -LogonType Interactive -RunLevel Highest
            $settings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Hours 0)
            Register-ScheduledTask -TaskName $script:TaskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Force | Out-Null
        } else {
            [System.Windows.MessageBox]::Show("boot_manager.bat not found in $($script:BaseDir).", 'Warning') | Out-Null
        }
    }

    Update-ControlLabels
    $dgApps.Items.Refresh()
    $dgServices.Items.Refresh()
    Update-BackupLabel
    Update-ActionUI
    Refresh-NewItemsBanner
}

function Update-BackupLabel {
    $bootState = if ($script:Config.BootInstalled) { 'Boot control ACTIVE (Windows profile locked).' } else { 'Boot control not installed yet.' }
    if (Test-Path -LiteralPath $script:BackupPath) {
        $b = Get-Content -LiteralPath $script:BackupPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $txtBackupStatus.Text = "$bootState Original backup saved at $($b.CreatedAt) ($(@($b.Apps).Count) apps and $(@($b.Services).Count) services)."
    } else {
        $txtBackupStatus.Text = "$bootState No backup created yet - it will be generated automatically on install."
    }
}

function Commit-CurrentProfile {
    if ($script:ActiveProfIdx -lt 0 -or $script:ActiveProfIdx -ge $script:Config.Profiles.Count) { return }
    $prof = $script:Config.Profiles[$script:ActiveProfIdx]
    # Immutability guard: never overwrite a locked profile
    if ($prof.Locked) { return }

    $prof.Apps = @($script:AppsList | Where-Object { $_.Selected } | ForEach-Object {
        [PSCustomObject]@{ Name = $_.Name; Command = $_.Command; Scope = $_.Scope }
    })
    $prof.Services = @($script:ServicesList | Where-Object { $_.Selected } | ForEach-Object { $_.Name })
}

function Load-ProfileIntoGrids($idx) {
    if ($idx -lt 0 -or $idx -ge $script:Config.Profiles.Count) { return }
    $prof = $script:Config.Profiles[$idx]
    $editable = (-not [bool]$prof.Locked)
    $appNames = @($prof.Apps | ForEach-Object { $_.Name })
    $srvNames = @($prof.Services)

    foreach ($a in $script:AppsList) {
        $a.Selected   = ($appNames -contains $a.Name)
        $a.IsEditable = $editable
    }
    foreach ($s in $script:ServicesList) {
        $s.Selected   = ($srvNames -contains $s.Name)
        $s.IsEditable = $editable
    }

    $dgApps.Items.Refresh()
    $dgServices.Items.Refresh()

    $btnAddApp.IsEnabled     = $editable
    $btnDelProfile.IsEnabled = (-not [bool]$prof.IsWindowsProfile)

    if ($prof.Locked) {
        $txtProfileHintApps.Text = "[LOCKED] Profile '$($prof.Name)' is locked with the intact pre-install state."
        $txtProfileHintApps.Foreground = New-Brush '#F59E0B'
        $txtProfileHintSrvs.Text = "[Read-only]"
        $txtProfileHintSrvs.Foreground = New-Brush '#F59E0B'
    } elseif ($prof.IsWindowsProfile) {
        $txtProfileHintApps.Text = "Profile 'Windows' (editable until install; automatically locked on backup)."
        $txtProfileHintApps.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'SubTextBrush')
        $txtProfileHintSrvs.Text = "Profile: Windows"
        $txtProfileHintSrvs.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'SubTextBrush')
    } else {
        $txtProfileHintApps.Text = "Selecting startup programs for profile: $($prof.Name)"
        $txtProfileHintApps.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'SubTextBrush')
        $txtProfileHintSrvs.Text = "Profile: $($prof.Name)"
        $txtProfileHintSrvs.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'SubTextBrush')
    }
}

function Refresh-ProfileList($selectIdx = 0) {
    $script:UpdatingUI = $true
    $lstProfiles.Items.Clear()
    foreach ($p in $script:Config.Profiles) {
        $label = $p.Name
        if ($p.Locked) { $label += ' [Locked]' }
        if ($p.Name -eq $script:Config.DefaultProfile) { $label += ' (Default)' }
        [void]$lstProfiles.Items.Add($label)
    }
    if ($selectIdx -ge $script:Config.Profiles.Count) { $selectIdx = 0 }
    $script:ActiveProfIdx = $selectIdx
    $lstProfiles.SelectedIndex = $selectIdx
    $script:UpdatingUI = $false
    Load-ProfileIntoGrids $selectIdx
}

# Initialization
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    $txtAdminBadge.Text = '  [NO ADMIN - services locked]'
    $txtAdminBadge.Foreground = New-Brush '#F59E0B'
}

Load-WindowsData
Load-Config
Merge-CustomApps

Update-ControlLabels
$dgApps.ItemsSource     = $script:AppsList
$dgServices.ItemsSource = $script:ServicesList
$txtTimeout.Text        = "$($script:Config.TimeoutSeconds)"
Apply-Theme $script:Config.Theme
Refresh-ProfileList 0
Update-BackupLabel
Update-ActionUI
Refresh-NewItemsBanner

# ------------------------------------------------------------------
# BUTTON EVENTS
# ------------------------------------------------------------------
$lstProfiles.Add_SelectionChanged({
    if ($script:UpdatingUI -or $lstProfiles.SelectedIndex -lt 0) { return }
    Commit-CurrentProfile
    $script:ActiveProfIdx = $lstProfiles.SelectedIndex
    Load-ProfileIntoGrids $script:ActiveProfIdx
})

$btnTheme.Add_Click({
    $nextTheme = if ($script:Config.Theme -eq 'Dark') { 'Light' } else { 'Dark' }
    Apply-Theme $nextTheme
    Save-ConfigFile
    $txtStatus.Text = "Theme changed to $nextTheme."
})

$btnSave.Add_Click({
    Commit-CurrentProfile
    $t = 15
    if ([int]::TryParse($txtTimeout.Text, [ref]$t) -and $t -ge 3 -and $t -le 120) {
        $script:Config.TimeoutSeconds = $t
    }
    Save-ConfigFile
    if ($script:Config.BootInstalled) {
        if ($isAdmin) {
            Sync-WindowsState $false
            $txtStatus.Text = 'Saved to config.json and synced with Windows.'
        } else {
            Update-ControlLabels
            $dgApps.Items.Refresh()
            $dgServices.Items.Refresh()
            Refresh-NewItemsBanner
            $txtStatus.Text = 'Saved to config.json (run as Admin to sync Windows changes).'
        }
    } else {
        Update-ControlLabels
        $dgApps.Items.Refresh()
        $dgServices.Items.Refresh()
        $txtStatus.Text = 'Settings saved to config.json.'
    }
})

$btnBannerManage.Add_Click({
    $prof = $script:Config.Profiles[$script:ActiveProfIdx]
    if ($prof.Locked) {
        [System.Windows.MessageBox]::Show("The 'Windows' profile is locked. Select an editable profile (e.g., Light) first, or click 'Block Everywhere'.", 'Profile Locked') | Out-Null
        return
    }
    if (-not $isAdmin) {
        [System.Windows.MessageBox]::Show('Please launch via open_configurator.bat as Administrator to modify Windows startup.', 'Permission Required') | Out-Null
        return
    }
    $count = 0
    foreach ($a in $script:AppsList) {
        if ($a.Scope -ne 'Custom' -and $a.IsNativeActive) {
            $a.Selected = $true
            $count++
        }
    }
    foreach ($s in $script:ServicesList) {
        if ($s.StartMode -eq 'Auto') {
            $s.Selected = $true
            $count++
        }
    }
    Commit-CurrentProfile
    Save-ConfigFile
    Sync-WindowsState $false
    $txtStatus.Text = "Added $count item(s) to '$($prof.Name)' and moved them under Boot Manager control."
})

$btnBannerBlock.Add_Click({
    if (-not $isAdmin) {
        [System.Windows.MessageBox]::Show('Please launch via open_configurator.bat as Administrator to modify Windows startup.', 'Permission Required') | Out-Null
        return
    }
    Ensure-Backup $false | Out-Null
    $count = 0
    foreach ($a in $script:AppsList) {
        if (Disable-NativeApp $a) { $count++ }
    }
    foreach ($s in $script:ServicesList) {
        if (Set-ServiceManual $s) { $count++ }
    }
    Update-ControlLabels
    $dgApps.Items.Refresh()
    $dgServices.Items.Refresh()
    Update-BackupLabel
    Refresh-NewItemsBanner
    $txtStatus.Text = "Blocked $count item(s) from launching natively in Windows."
})

$btnBannerDismiss.Add_Click({
    $script:BannerDismissed = $true
    $pnlNewItemsBanner.Visibility = 'Collapsed'
})

$btnNewProfile.Add_Click({
    Commit-CurrentProfile
    $name = [Microsoft.VisualBasic.Interaction]::InputBox('Enter the new profile name (e.g., Gaming, Work):', 'New Profile', '')
    $name = $name.Trim()
    if ([string]::IsNullOrWhiteSpace($name)) { return }
    if (@($script:Config.Profiles | ForEach-Object { $_.Name }) -contains $name) {
        [System.Windows.MessageBox]::Show("A profile named '$name' already exists.", 'Notice') | Out-Null
        return
    }
    [void]$script:Config.Profiles.Add([PSCustomObject]@{
        Name = $name; IsWindowsProfile = $false; Locked = $false; Apps = @(); Services = @()
    })
    Refresh-ProfileList ($script:Config.Profiles.Count - 1)
    Save-ConfigFile
    $txtStatus.Text = "Profile '$name' created."
})

$btnSetDefault.Add_Click({
    if ($script:ActiveProfIdx -lt 0) { return }
    $script:Config.DefaultProfile = $script:Config.Profiles[$script:ActiveProfIdx].Name
    Refresh-ProfileList $script:ActiveProfIdx
    Save-ConfigFile
    $txtStatus.Text = "Default profile set to: $($script:Config.DefaultProfile)."
})

$btnDelProfile.Add_Click({
    $current = $script:Config.Profiles[$script:ActiveProfIdx]
    if ($current.IsWindowsProfile) {
        [System.Windows.MessageBox]::Show("The 'Windows' profile cannot be deleted.", 'Notice') | Out-Null
        return
    }
    if ($script:Config.Profiles.Count -le 1) { return }
    $name = $current.Name
    $script:Config.Profiles.RemoveAt($script:ActiveProfIdx)
    if ($script:Config.DefaultProfile -eq $name) {
        $script:Config.DefaultProfile = $script:Config.Profiles[0].Name
    }
    Refresh-ProfileList 0
    Save-ConfigFile
    $txtStatus.Text = "Profile '$name' deleted."
})

$btnAddApp.Add_Click({
    if ($script:Config.Profiles[$script:ActiveProfIdx].Locked) { return }
    $dlg = New-Object Microsoft.Win32.OpenFileDialog
    $dlg.Filter = 'Programs & Shortcuts (*.exe;*.lnk;*.bat)|*.exe;*.lnk;*.bat|All files (*.*)|*.*'
    if ($dlg.ShowDialog() -eq $true) {
        $name = [System.IO.Path]::GetFileNameWithoutExtension($dlg.FileName)
        $item = [AppItem]::new()
        $item.Selected       = $true
        $item.IsEditable     = $true
        $item.IsNativeActive = $false
        $item.Name           = $name
        $item.Scope          = 'Custom'
        $item.WindowsState   = 'Custom Shortcut'
        $item.Command        = "`"$($dlg.FileName)`""
        $item.ApprovedPath   = ''
        $script:AppsList.Add($item)
        Commit-CurrentProfile
        Save-ConfigFile
        $txtStatus.Text = "Program '$name' added to the current profile."
    }
})

$btnSrvManual.Add_Click({
    $sel = $dgServices.SelectedItem
    if ($null -eq $sel) { return }
    Ensure-Backup $false | Out-Null
    Set-Service -Name $sel.Name -StartupType Manual -ErrorAction SilentlyContinue
    if ($?) {
        $sel.StartMode = 'Manual'
        Update-ControlLabels
        $dgServices.Items.Refresh()
        Update-BackupLabel
        Refresh-NewItemsBanner
        $txtStatus.Text = "Service '$($sel.Name)' set to Manual."
    } else {
        [System.Windows.MessageBox]::Show("Could not modify '$($sel.Name)'. Run as Administrator.", 'Error') | Out-Null
    }
})

$btnSrvAuto.Add_Click({
    $sel = $dgServices.SelectedItem
    if ($null -eq $sel) { return }
    Ensure-Backup $false | Out-Null
    Set-Service -Name $sel.Name -StartupType Automatic -ErrorAction SilentlyContinue
    if ($?) {
        $sel.StartMode = 'Auto'
        Update-ControlLabels
        $dgServices.Items.Refresh()
        Update-BackupLabel
        Refresh-NewItemsBanner
        $txtStatus.Text = "Service '$($sel.Name)' set to Automatic."
    } else {
        [System.Windows.MessageBox]::Show("Could not modify '$($sel.Name)'. Run as Administrator.", 'Error') | Out-Null
    }
})

$btnSrvReload.Add_Click({
    Commit-CurrentProfile
    $script:BannerDismissed = $false
    Load-WindowsData
    Load-ProfileIntoGrids $script:ActiveProfIdx
    Update-ControlLabels
    $dgApps.Items.Refresh()
    $dgServices.Items.Refresh()
    Refresh-NewItemsBanner
    $txtStatus.Text = 'Lists reloaded from Windows.'
})

$btnCreateBackup.Add_Click({
    Ensure-Backup $true | Out-Null
    Update-BackupLabel
    $txtStatus.Text = 'Backup saved to backup_original.json.'
})

$btnApplyWindows.Add_Click({
    if (-not $isAdmin) {
        [System.Windows.MessageBox]::Show('Please launch via open_configurator.bat as Administrator to apply changes.', 'Permission Required') | Out-Null
        return
    }
    Commit-CurrentProfile
    $t = 15
    if ([int]::TryParse($txtTimeout.Text, [ref]$t) -and $t -ge 3 -and $t -le 120) {
        $script:Config.TimeoutSeconds = $t
    }

    # Lock the 'Windows' profile to preserve pre-install configuration
    foreach ($p in $script:Config.Profiles) {
        if ($p.IsWindowsProfile) { $p.Locked = $true }
    }
    $script:Config.BootInstalled = $true
    Save-ConfigFile

    Sync-WindowsState $true
    Refresh-ProfileList $script:ActiveProfIdx
    $txtStatus.Text = 'Applied! Backup created, Windows profile locked, and boot_manager.bat installed at logon.'
    [System.Windows.MessageBox]::Show("Installation complete!`n- Original backup saved`n- 'Windows' profile [Locked]`n- boot_manager.bat active on next logon", 'Done') | Out-Null
})

$btnRestoreBackup.Add_Click({
    if (-not (Test-Path -LiteralPath $script:BackupPath)) {
        [System.Windows.MessageBox]::Show('No backup_original.json file found.', 'Notice') | Out-Null
        return
    }
    $resp = [System.Windows.MessageBox]::Show("Restore all original Windows settings, unlock the 'Windows' profile, and remove the boot manager task?", 'Confirm Restore', 'YesNo', 'Question')
    if ($resp -ne 'Yes') { return }

    $b = Get-Content -LiteralPath $script:BackupPath -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($a in @($b.Apps)) {
        if ([string]::IsNullOrEmpty($a.ApprovedPath)) { continue }
        if ($a.Scope -eq 'Store') {
            if ($null -ne $a.OriginalState -and (Test-Path -LiteralPath $a.ApprovedPath)) {
                Set-ItemProperty -LiteralPath $a.ApprovedPath -Name 'State' -Value ([int]$a.OriginalState) -Type DWord -Force
            }
        } else {
            if ($null -eq $a.OriginalBytes) {
                Remove-ItemProperty -LiteralPath $a.ApprovedPath -Name $a.Name -ErrorAction SilentlyContinue
            } else {
                if (-not (Test-Path -LiteralPath $a.ApprovedPath)) { New-Item -Path $a.ApprovedPath -Force | Out-Null }
                Set-ItemProperty -LiteralPath $a.ApprovedPath -Name $a.Name -Value ([byte[]]$a.OriginalBytes) -Type Binary -Force
            }
        }
    }
    foreach ($s in @($b.Services)) {
        Set-Service -Name $s.Name -StartupType $s.OriginalStartType -ErrorAction SilentlyContinue
    }
    Unregister-ScheduledTask -TaskName $script:TaskName -Confirm:$false -ErrorAction SilentlyContinue
    Unregister-ScheduledTask -TaskName 'GerenciadorBootPersonalizado' -Confirm:$false -ErrorAction SilentlyContinue

    # Unlock the Windows profile again
    foreach ($p in $script:Config.Profiles) {
        if ($p.IsWindowsProfile) { $p.Locked = $false }
    }
    $script:Config.BootInstalled = $false
    Save-ConfigFile

    $script:BannerDismissed = $false
    Load-WindowsData
    Update-ControlLabels
    Refresh-ProfileList $script:ActiveProfIdx
    Update-BackupLabel
    Update-ActionUI
    Refresh-NewItemsBanner
    $txtStatus.Text = "Original backup restored, 'Windows' profile unlocked, and boot task removed."
    [System.Windows.MessageBox]::Show('Original Windows settings restored successfully!', 'Restored') | Out-Null
})

$btnTestBat.Add_Click({
    if (Test-Path -LiteralPath $script:BootBat) {
        Start-Process cmd.exe -ArgumentList "/c `"$($script:BootBat)`""
    } else {
        [System.Windows.MessageBox]::Show("Save boot_manager.bat in $($script:BaseDir) first.", 'Notice') | Out-Null
    }
})

$window.Add_Loaded({
    $window.Activate() | Out-Null
    $window.Focus() | Out-Null
})

try {
    [void]$window.ShowDialog()
} catch {
    [System.Windows.MessageBox]::Show("Failed to open GUI:`n$($_.Exception.Message)", 'Error - Windows Startup Manager') | Out-Null
}

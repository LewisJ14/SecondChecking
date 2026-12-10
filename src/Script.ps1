# Explicitly confirmed Windows Update action, run by the scoped UAC helper.
$ErrorActionPreference = 'Stop'
$script:scMaintenanceExit = 21
if (-not ([Security.Principal.WindowsPrincipal] [Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole] 'Administrator')) {
    throw 'Administrator approval is required.'
}

$machineModules = Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'WindowsPowerShell\Modules'
$systemModules = Join-Path ([Environment]::GetFolderPath('System')) 'WindowsPowerShell\v1.0\Modules'
$env:PSModulePath = "$machineModules;$systemModules"

$script:scMaintenanceExit = 22
if ((Get-ExecutionPolicy) -eq 'Restricted') {
    # Windows clients default to Restricted with no policy configured. Use
    # RemoteSigned only in this helper and honor any explicitly configured policy.
    if (@(Get-ExecutionPolicy -List | Where-Object ExecutionPolicy -ne Undefined).Count) {
        throw 'PowerShell policy blocks loading Windows Update support.'
    }
    Set-ExecutionPolicy -Scope Process -ExecutionPolicy RemoteSigned -Force
    if ((Get-ExecutionPolicy) -ne 'RemoteSigned') {
        throw 'PowerShell policy blocks loading Windows Update support.'
    }
}

function Install-UpdateModule($machineModules) {
    # Pin the reviewed Gallery package. Avoid depending on PowerShellGet,
    # NuGet provider bootstrap, or repositories configured for this account.
    $version = '2.2.1.5'
    $url = "https://www.powershellgallery.com/api/v2/package/PSWindowsUpdate/$version"
    $sha256 = '174E05B1C194377F8D9AE0B004C93304C662EA9B5FC4DAFA19426049D2D5CF50'
    $moduleRoot = Join-Path $machineModules 'PSWindowsUpdate'
    $destination = Join-Path $moduleRoot $version
    $stage = Join-Path $machineModules ('.SecondChecking-' + [Guid]::NewGuid().ToString('N'))
    $package = Join-Path $stage 'package.nupkg'
    $unpacked = Join-Path $stage 'module'
    try {
        [void][IO.Directory]::CreateDirectory($stage)
        $script:scMaintenanceExit = 23
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile $package -TimeoutSec 60
        $script:scMaintenanceExit = 24
        if ((Microsoft.PowerShell.Utility\Get-FileHash -LiteralPath $package -Algorithm SHA256).Hash -ne $sha256) {
            throw 'PSWindowsUpdate package did not match the expected SHA-256.'
        }
        $script:scMaintenanceExit = 25
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        [IO.Compression.ZipFile]::ExtractToDirectory($package, $unpacked)
        [void][IO.Directory]::CreateDirectory($moduleRoot)
        [IO.Directory]::Move($unpacked, $destination)
        Join-Path $destination 'PSWindowsUpdate.psd1'
    } finally {
        Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue
    }
}

$script:scMaintenanceExit = 25
$module = Get-Module -ListAvailable PSWindowsUpdate | Where-Object {
    $_.ModuleBase.StartsWith($machineModules + '\', [StringComparison]::OrdinalIgnoreCase)
} | Sort-Object Version -Descending | Select-Object -First 1
$modulePath = if ($module) { $module.Path } else { Install-UpdateModule $machineModules }
$script:scMaintenanceExit = 26
Import-Module $modulePath -ErrorAction Stop
$script:scMaintenanceExit = 27
PSWindowsUpdate\Get-WindowsUpdate -AcceptAll -Install -IgnoreReboot -ErrorAction Stop

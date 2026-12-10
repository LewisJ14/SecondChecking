# Explicitly confirmed Windows Update action, run by the scoped UAC helper.
$ErrorActionPreference = 'Stop'

$script:scProgressSequence = 0
function Send-UpdateProgress($phase, $title = '', $percent = $null,
                             $completed = 0, $total = $null, $reboot = $false) {
    if (!$scProgressSocket) { return }
    try {
        $script:scProgressSequence++
        $message = @{
            token = $scProgressToken; sequence = $script:scProgressSequence
            phase = $phase; title = $title; percent = $percent
            completed = $completed; total = $total; reboot = $reboot
        } | ConvertTo-Json -Compress
        $bytes = [Text.Encoding]::UTF8.GetBytes($message)
        [void]$scProgressSocket.Send($bytes, $bytes.Length, '127.0.0.1', $scProgressPort)
    } catch {
        # Loss of the display channel must not interrupt Windows maintenance.
    }
}

$script:scMaintenanceExit = 21
if (-not ([Security.Principal.WindowsPrincipal] [Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole] 'Administrator')) {
    throw 'Administrator approval is required.'
}
if ($scProgressPort) {
    try { $scProgressSocket = [Net.Sockets.UdpClient]::new() } catch {}
}
Send-UpdateProgress 'preparing'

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
if (!$module) { Send-UpdateProgress 'setup' }
$modulePath = if ($module) { $module.Path } else { Install-UpdateModule $machineModules }
$script:scMaintenanceExit = 26
Import-Module $modulePath -ErrorAction Stop

# An Automation callback with DISPID 0 satisfies WUA's asynchronous job API.
# Poll the jobs so the progress reader and the COM objects stay on one thread.
Add-Type -TypeDefinition @'
using System.Runtime.InteropServices;
[ComVisible(true)]
[ClassInterface(ClassInterfaceType.AutoDispatch)]
public class SecondCheckingUpdateCallback {
    [DispId(0)] public void Invoke(object job, object args) {}
}
'@

function Invoke-UpdateStep($operation, $phase, $title, $completed, $total) {
    Send-UpdateProgress $phase $title $null $completed $total
    if ($phase -eq 'download') {
        $job = $operation.BeginDownload($callback, $callback, $null)
    } else {
        $job = $operation.BeginInstall($callback, $callback, $null)
    }
    while (!$job.IsCompleted) {
        $percent = $null
        try {
            $reported = $job.GetProgress().CurrentUpdatePercentComplete
            if ($null -ne $reported -and $reported -ge 0 -and $reported -le 100) {
                $percent = [int]$reported
            }
        } catch {
            # Windows can briefly have no progress to report.
        }
        Send-UpdateProgress $phase $title $percent $completed $total
        Start-Sleep -Milliseconds 500
    }
    if ($phase -eq 'download') { return $operation.EndDownload($job) }
    return $operation.EndInstall($job)
}

$script:scMaintenanceExit = 28
Send-UpdateProgress 'checking'
# The cmdlet selects updates from the configured Windows Update service.
$updates = @(PSWindowsUpdate\Get-WindowsUpdate -ErrorAction Stop | ForEach-Object { $_ })
$total = $updates.Count
$completed = 0
$reboot = $false
if ($total -eq 0) {
    Send-UpdateProgress 'finished' '' $null $completed $total
    return
}

$session = New-Object -ComObject Microsoft.Update.Session
$session.ClientApplicationID = 'SecondChecking'
$callback = [SecondCheckingUpdateCallback]::new()
$ready = [Collections.Generic.List[object]]::new()
$script:scMaintenanceExit = 29
foreach ($update in $updates) {
    if (!$update.EulaAccepted) { $update.AcceptEula() }
    if (!$update.IsDownloaded) {
        $downloader = $session.CreateUpdateDownloader()
        $collection = New-Object -ComObject Microsoft.Update.UpdateColl
        [void]$collection.Add($update.PSObject.BaseObject)
        $downloader.Updates = $collection
        $result = Invoke-UpdateStep $downloader 'download' $update.Title $completed $total
        if ($result.GetUpdateResult(0).ResultCode -ne 2) { continue }
    }
    $ready.Add($update)
}

$script:scMaintenanceExit = 27
$failed = $ready.Count -ne $total
foreach ($update in $ready) {
    $installer = $session.CreateUpdateInstaller()
    $collection = New-Object -ComObject Microsoft.Update.UpdateColl
    [void]$collection.Add($update.PSObject.BaseObject)
    $installer.Updates = $collection
    $installer.AllowSourcePrompts = $false
    $installer.ForceQuiet = $true
    if ($installer.RebootRequiredBeforeInstallation) {
        $reboot = $true
        break
    }
    $result = Invoke-UpdateStep $installer 'install' $update.Title $completed $total
    if ($result.GetUpdateResult(0).ResultCode -eq 2) {
        $completed++
    } else {
        $failed = $true
    }
    $reboot = $reboot -or $result.RebootRequired
    Send-UpdateProgress 'install' $update.Title $null $completed $total $reboot
}
Send-UpdateProgress 'finished' '' $null $completed $total $reboot
if ($failed) {
    throw 'One or more Windows updates did not install.'
}

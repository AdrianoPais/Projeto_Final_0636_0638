#
# Invoke-LabHealthCheck.ps1
# Projeto Final 0636/0638 - nabos.local
#
# Health check local de cada VM (CPU, RAM, discos, servicos criticos).
# Complementar ao Zabbix - util para correr offline ou sem agente.
#
# Gera ficheiro texto em C:\LabAutomation\Reports\.
# Pode ser agendado via Ensure-ScheduledTask do Common.ps1.
#

[CmdletBinding()]
param([string]$ConfigPath)

if ([string]::IsNullOrWhiteSpace($ConfigPath)) {
    $ConfigPath = Join-Path $PSScriptRoot '..\Configs\LabConfig.psd1'
}

. (Join-Path $PSScriptRoot 'Common.ps1')
$cfg = Import-LabConfig -ConfigPath $ConfigPath

$reportPath = 'C:\LabAutomation\Reports'
Ensure-Directory -Path $reportPath
$file = Join-Path $reportPath ("health_" + (Get-Date -Format 'yyyyMMdd_HHmmss') + ".txt")

# Thresholds de aviso (nao bloqueiam)
$thCpu  = 85
$thRam  = 90
$thDisk = 90

$cpu     = (Get-Counter "\Processor(_Total)\% Processor Time").CounterSamples[0].CookedValue
$os      = Get-CimInstance Win32_OperatingSystem
$ramPct  = (($os.TotalVisibleMemorySize - $os.FreePhysicalMemory) / $os.TotalVisibleMemorySize) * 100
$disks   = Get-CimInstance Win32_LogicalDisk -Filter 'DriveType = 3'

# Servicos criticos por host (mesmo mapa do 10-Validate-Lab)
$svcMap = @{
    'DC01'   = @('DNS','NTDS','Netlogon','Zabbix Agent 2')
    'DHCP01' = @('DHCPServer','Zabbix Agent 2')
    'WEB01'  = @('W3SVC','Zabbix Agent 2')
    'BKP01'  = @('MSSQLSERVER','DPMRA','ServerManagementGateway','Zabbix Agent 2','LanmanServer')
}

$services = $svcMap[$env:COMPUTERNAME]
if (-not $services) { $services = @('Zabbix Agent 2') }

$lines = @()
$lines += "=== Health Check - $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') ==="
$lines += "Servidor: $env:COMPUTERNAME"
$lines += ''
$lines += (" CPU:       {0,6:N2}%   (aviso >$thCpu%)" -f $cpu)
$lines += (" RAM:       {0,6:N2}%   (aviso >$thRam%)" -f $ramPct)
$lines += ''
$lines += ' Discos:'
foreach ($d in $disks) {
    $usedPct = ((($d.Size - $d.FreeSpace) / $d.Size) * 100)
    $lines += ("   {0} {1,6:N2}%   ({2:N1} GB livres)" -f $d.DeviceID, $usedPct, ($d.FreeSpace/1GB))
}
$lines += ''
$lines += ' Servicos:'
foreach ($s in $services) {
    $svc = Get-Service -Name $s -ErrorAction SilentlyContinue
    $state = if ($svc) { $svc.Status } else { 'nao encontrado' }
    $lines += ("   {0,-30}  {1}" -f $s, $state)
}

$lines | Set-Content -Path $file -Encoding UTF8
Write-Output "Health report: $file"

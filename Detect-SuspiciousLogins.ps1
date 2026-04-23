#
# Detect-SuspiciousLogins.ps1
# Projeto Final 0636/0638 - nabos.local
#
# Executado como scheduled task (SYSTEM) nas VMs.
# Le o Security log pelos ultimos N minutos e se um IP gerou mais que
# -Threshold eventos 4625 (failed logon), cria uma regra de firewall
# AUTO-BLOCK-<IP> a bloquear esse IP em Inbound.
#
# Log-only. Nao escreve noutros logs - o Event Viewer e a fonte de verdade.
#

[CmdletBinding()]
param(
    [int]$WindowMinutes = 30,
    [int]$Threshold     = 10
)

$ErrorActionPreference = 'Stop'

$start = (Get-Date).AddMinutes(-$WindowMinutes)
$events = Get-WinEvent -FilterHashtable @{
    LogName   = 'Security'
    Id        = 4625
    StartTime = $start
} -ErrorAction SilentlyContinue

if (-not $events) { return }

$ips = @()
foreach ($ev in $events) {
    try {
        $ip = $ev.Properties[19].Value
        if ($ip -and $ip -notin @('-', '::1', '127.0.0.1', '0.0.0.0')) {
            $ips += $ip
        }
    } catch { }
}

$suspects = $ips | Group-Object | Where-Object Count -ge $Threshold
foreach ($entry in $suspects) {
    $ip = $entry.Name
    $ruleName = "AUTO-BLOCK-$ip"
    if (-not (Get-NetFirewallRule -DisplayName $ruleName -ErrorAction SilentlyContinue)) {
        New-NetFirewallRule -DisplayName $ruleName `
            -Direction Inbound -Action Block -RemoteAddress $ip `
            -Profile Any | Out-Null
    }
}

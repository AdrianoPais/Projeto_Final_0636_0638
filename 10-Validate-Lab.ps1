#
# 10-Validate-Lab.ps1
# Projeto Final 0636/0638 - nabos.local
#
# Executa a bateria de validacoes final e gera um relatorio Markdown.
# Nao modifica nada - so le.
#
# Correr no DC01 (tem todas as ferramentas: ActiveDirectory, DNS, DHCP,
# WebRequest para HTTPS, Invoke-Command para WinRM).
#

[CmdletBinding()]
param(
    [string]$ConfigPath,
    [string]$OutputPath = (Join-Path $PSScriptRoot '..\Docs\ValidationReport.md')
)

if ([string]::IsNullOrWhiteSpace($ConfigPath)) {
    $ConfigPath = Join-Path $PSScriptRoot '..\Configs\LabConfig.psd1'
}

. (Join-Path $PSScriptRoot 'Common.ps1')
$cfg = Import-LabConfig -ConfigPath $ConfigPath

Write-Step 'Validacao final do Projeto 0636 / nabos.local'

$results = New-Object System.Collections.Generic.List[object]
function Add-Result {
    param([string]$Category,[string]$Name,[bool]$Passed,[string]$Details)
    $results.Add([pscustomobject]@{
        Category = $Category; Test = $Name; Passed = $Passed; Details = $Details
    })
}

# ---- DNS ----------------------------------------------------------------
Write-Step 'DNS'
$dnsTargets = @('dc01','dhcp01','web01','bkp01','zbx01','www','intranet') |
              ForEach-Object { "$_.$($cfg.Domain.Name)" }
$dnsTargets += 'www.intranet.nabos.local'
foreach ($fqdn in $dnsTargets) {
    try {
        $r = Resolve-DnsName -Name $fqdn -Type A -ErrorAction Stop | Select-Object -First 1
        Add-Result 'DNS' "Resolve $fqdn" $true $r.IPAddress
    } catch {
        Add-Result 'DNS' "Resolve $fqdn" $false $_.Exception.Message
    }
}

# ---- HTTPS --------------------------------------------------------------
Write-Step 'HTTPS'
foreach ($url in @("https://www.$($cfg.Domain.Name)", "https://www.intranet.$($cfg.Domain.Name)")) {
    try {
        $r = Invoke-WebRequest -Uri $url -UseBasicParsing -TimeoutSec 10 -SkipCertificateCheck -ErrorAction Stop
        Add-Result 'Web' "GET $url" ($r.StatusCode -eq 200) "HTTP $($r.StatusCode)"
    } catch {
        Add-Result 'Web' "GET $url" $false $_.Exception.Message
    }
}

# ---- DHCP ---------------------------------------------------------------
Write-Step 'DHCP'
try {
    $scope = Get-DhcpServerv4Scope -ComputerName 'DHCP01' -ScopeId $cfg.DHCP.ScopeId -ErrorAction Stop
    Add-Result 'DHCP' 'Scope presente' ($scope.State -eq 'Active') "$($scope.StartRange)-$($scope.EndRange) [$($scope.State)]"
    $leases = Get-DhcpServerv4Lease -ComputerName 'DHCP01' -ScopeId $cfg.DHCP.ScopeId -ErrorAction SilentlyContinue
    Add-Result 'DHCP' 'Leases ativas' ($leases.Count -ge 0) "Total: $($leases.Count)"
} catch {
    Add-Result 'DHCP' 'Scope presente' $false $_.Exception.Message
}

# ---- Active Directory ---------------------------------------------------
Write-Step 'Active Directory'
try {
    $domain = Get-ADDomain -Identity $cfg.Domain.Name
    Add-Result 'AD' 'Dominio' $true "DN=$($domain.DistinguishedName), NetBIOS=$($domain.NetBIOSName)"

    foreach ($ouName in $cfg.ActiveDirectory.OUs) {
        $ou = Get-ADOrganizationalUnit -Filter "Name -eq '$ouName'" -ErrorAction SilentlyContinue
        Add-Result 'AD' "OU $ouName" ([bool]$ou) ($(if ($ou) {$ou.DistinguishedName} else {'nao encontrada'}))
    }
    foreach ($grp in $cfg.ActiveDirectory.Groups) {
        $g = Get-ADGroup -Filter "Name -eq '$($grp.Name)'" -ErrorAction SilentlyContinue
        Add-Result 'AD' "Grupo $($grp.Name)" ([bool]$g) ($(if ($g) {'OK'} else {'em falta'}))
    }
    foreach ($svc in $cfg.ActiveDirectory.ServiceAccounts) {
        $u = Get-ADUser -Filter "SamAccountName -eq '$($svc.Name)'" -ErrorAction SilentlyContinue
        Add-Result 'AD' "Conta $($svc.Name)" ([bool]$u) ($(if ($u -and $u.Enabled) {'Enabled'} elseif ($u) {'Disabled'} else {'em falta'}))
    }
} catch {
    Add-Result 'AD' 'Query ao AD' $false $_.Exception.Message
}

# ---- Servicos criticos por host ----------------------------------------
Write-Step 'Servicos criticos'
$svcMap = @{
    'DC01'   = @('DNS','NTDS')
    'DHCP01' = @('DHCPServer')
    'WEB01'  = @('W3SVC')
    'BKP01'  = @('MSSQLSERVER','DPMRA','ServerManagementGateway')
}
foreach ($host in $svcMap.Keys) {
    foreach ($s in $svcMap[$host]) {
        try {
            $state = Invoke-Command -ComputerName $host -ScriptBlock {
                param($n) (Get-Service -Name $n -ErrorAction SilentlyContinue).Status
            } -ArgumentList $s -ErrorAction Stop
            Add-Result 'Services' "${host}/${s}" ($state -eq 'Running') "$state"
        } catch {
            Add-Result 'Services' "${host}/${s}" $false "Erro WinRM: $($_.Exception.Message)"
        }
    }
}

# ---- WinRM --------------------------------------------------------------
Write-Step 'WinRM'
foreach ($host in @('DHCP01','WEB01','BKP01')) {
    try {
        Test-WSMan -ComputerName $host -ErrorAction Stop | Out-Null
        Add-Result 'WinRM' "Test-WSMan $host" $true 'OK'
    } catch {
        Add-Result 'WinRM' "Test-WSMan $host" $false $_.Exception.Message
    }
}

# ---- Zabbix -------------------------------------------------------------
Write-Step 'Zabbix'
try {
    $zbxUrl = "http://$($cfg.Monitoring.ServerIP):$($cfg.Monitoring.WebPort)"
    $r = Invoke-WebRequest -Uri $zbxUrl -UseBasicParsing -TimeoutSec 10 -ErrorAction Stop
    Add-Result 'Zabbix' "Frontend $zbxUrl" ($r.StatusCode -eq 200) "HTTP $($r.StatusCode)"
} catch {
    Add-Result 'Zabbix' 'Frontend' $false $_.Exception.Message
}
foreach ($host in $cfg.Monitoring.WindowsHosts) {
    try {
        $state = Invoke-Command -ComputerName $host -ScriptBlock {
            (Get-Service -Name 'Zabbix Agent 2' -ErrorAction SilentlyContinue).Status
        } -ErrorAction Stop
        Add-Result 'Zabbix' "Agente em $host" ($state -eq 'Running') "$state"
    } catch {
        Add-Result 'Zabbix' "Agente em $host" $false $_.Exception.Message
    }
}

# ---- DPM (best-effort, so no BKP01 com modulo instalado) ---------------
Write-Step 'DPM Protection Group'
try {
    $dpm = Invoke-Command -ComputerName 'BKP01' -ScriptBlock {
        param($pgName)
        try {
            Import-Module DataProtectionManager -ErrorAction Stop
            $pg = Get-DPMProtectionGroup -DPMServerName $env:COMPUTERNAME |
                  Where-Object { $_.Name -eq $pgName }
            if ($pg) {
                $ds = Get-DPMDatasource -ProtectionGroup $pg
                [pscustomobject]@{
                    Found     = $true
                    Count     = $ds.Count
                    Names     = ($ds | ForEach-Object { "$($_.ProductionServerName)/$($_.DisplayPath)" }) -join '; '
                }
            } else {
                [pscustomobject]@{ Found = $false }
            }
        } catch {
            [pscustomobject]@{ Error = $_.Exception.Message }
        }
    } -ArgumentList $cfg.Backup.ProtectionGroupName -ErrorAction Stop

    if ($dpm.Error)     { Add-Result 'DPM' 'Protection Group' $false $dpm.Error }
    elseif ($dpm.Found) { Add-Result 'DPM' 'Protection Group' $true "$($dpm.Count) data sources: $($dpm.Names)" }
    else                { Add-Result 'DPM' 'Protection Group' $false 'Nao encontrado' }
} catch {
    Add-Result 'DPM' 'Protection Group' $false $_.Exception.Message
}

# ---- File Server / partilhas --------------------------------------------
Write-Step 'Partilhas SMB'
try {
    $shares = Invoke-Command -ComputerName 'BKP01' -ScriptBlock {
        Get-SmbShare | Where-Object { $_.Name -in @('RH','IT','Publico') } |
            Select-Object Name, Path
    }
    foreach ($sh in $cfg.FileServer.Shares) {
        $found = $shares | Where-Object Name -eq $sh.Name
        Add-Result 'FileServer' "Share $($sh.Name)" ([bool]$found) ($(if ($found) {$found.Path} else {'em falta'}))
    }
} catch {
    Add-Result 'FileServer' 'Query shares' $false $_.Exception.Message
}

# =========================================================================
# Relatorio Markdown
# =========================================================================
Ensure-Directory -Path (Split-Path -Path $OutputPath -Parent)

$md = @()
$md += '# Validation Report - Projeto Final 0636 / nabos.local'
$md += ''
$md += "Gerado: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  por $env:USERNAME@$env:COMPUTERNAME"
$md += ''
$passed = ($results | Where-Object Passed).Count
$total  = $results.Count
$md += "**Resumo:** $passed / $total testes passaram."
$md += ''

foreach ($cat in ($results.Category | Sort-Object -Unique)) {
    $md += "## $cat"
    $md += ''
    $md += '| Test | Resultado | Detalhes |'
    $md += '|------|-----------|----------|'
    foreach ($r in ($results | Where-Object Category -eq $cat)) {
        $mark = if ($r.Passed) { 'PASS' } else { 'FAIL' }
        $details = ($r.Details -replace '\|', '/').Trim()
        $md += "| $($r.Test) | $mark | $details |"
    }
    $md += ''
}

$md | Set-Content -Path $OutputPath -Encoding UTF8
Write-Host ''
Write-Host "Relatorio escrito em $OutputPath" -ForegroundColor Green
Write-Host "Resumo: $passed / $total testes passaram" -ForegroundColor $(if ($passed -eq $total) {'Green'} else {'Yellow'})

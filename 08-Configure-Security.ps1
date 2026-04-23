#
# 08-Configure-Security.ps1
# Projeto Final 0636/0638 - nabos.local
#
# Executado no DC01 (ou num membro com RSAT-AD + GPMC).
# Cria a GPO GPO_Seguranca_Base com:
#   - Firewall on nos 3 perfis (Domain, Private, Public)
#   - Auditoria avancada (Credential Validation, Logon, UAM, File System/Share)
#   - GPO DPM_Ports (TCP 135, 445, 5718, 5719)
# Linka a GPO a OU Servidores e forca gpupdate remoto.
# Deploya o Detect-SuspiciousLogins.ps1 como scheduled task em todos os servers.
#

[CmdletBinding()]
param(
    [string]$ConfigPath,
    [string[]]$RemoteComputers = @('DC01','DHCP01','WEB01','BKP01'),
    [string]$AutomationRoot = 'C:\LabAutomation'
)

if ([string]::IsNullOrWhiteSpace($ConfigPath)) {
    $ConfigPath = Join-Path $PSScriptRoot '..\Configs\LabConfig.psd1'
}

. (Join-Path $PSScriptRoot 'Common.ps1')
$cfg = Import-LabConfig -ConfigPath $ConfigPath

Assert-Admin
Import-Module GroupPolicy

Write-Step "Criar/atualizar GPO $($cfg.Security.BaseGpoName)"
$gpoName = $cfg.Security.BaseGpoName
$gpo = Get-GPO -Name $gpoName -ErrorAction SilentlyContinue
if (-not $gpo) {
    $gpo = New-GPO -Name $gpoName -Comment 'Baseline de seguranca - firewall + auditoria avancada'
    Write-Ok "GPO criada: $gpoName"
} else {
    Write-Ok "GPO ja existe: $gpoName"
}

# ---- Firewall nos 3 perfis ----------------------------------------------
# Via chaves de registo (modo que a GPO aplica internamente)
$fwKey = 'HKLM\Software\Policies\Microsoft\WindowsFirewall'
foreach ($profile in @('DomainProfile','PrivateProfile','PublicProfile')) {
    Set-GPRegistryValue -Name $gpoName -Key "$fwKey\$profile" -ValueName 'EnableFirewall' -Type DWord -Value 1
}
Write-Ok 'Firewall ativo nos 3 perfis configurado na GPO.'

# ---- Auditoria avancada -------------------------------------------------
# Ao contrario do auditpol local, via GPO aplica-se o AuditPolicyCsv.
# Formato do CSV aceite pela GPO e publicado em \\<DC>\SYSVOL\...
$auditCsv = @()
$auditCsv += 'Machine Name,Policy Target,Subcategory,Subcategory GUID,Inclusion Setting,Exclusion Setting,Setting Value'
$guidMap = @{
    'Credential Validation'     = '{0CCE923F-69AE-11D9-BED3-505054503030}'
    'User Account Management'   = '{0CCE9235-69AE-11D9-BED3-505054503030}'
    'Logon'                     = '{0CCE9215-69AE-11D9-BED3-505054503030}'
    'File System'               = '{0CCE921D-69AE-11D9-BED3-505054503030}'
    'File Share'                = '{0CCE9224-69AE-11D9-BED3-505054503030}'
}
$flagMap = @{ 'Success' = 1; 'Failure' = 2; 'Success,Failure' = 3 }

foreach ($a in $cfg.Security.AuditSubcategories) {
    $guid = $guidMap[$a.Sub]
    $flag = $flagMap[$a.Mode]
    if ($guid -and $flag) {
        $auditCsv += ",System,$($a.Sub),$guid,$($a.Mode),,$flag"
    }
}

# Localizacao esperada: \\<DOMAIN>\SysVol\<DOMAIN>\Policies\{GPO GUID}\Machine\Microsoft\Windows NT\Audit
$domainName = (Get-ADDomain).DNSRoot
$gpoId      = $gpo.Id.Guid
$auditPath  = "\\$domainName\SysVol\$domainName\Policies\{$gpoId}\Machine\Microsoft\Windows NT\Audit"
Ensure-Directory -Path $auditPath
$auditCsv | Set-Content -Path (Join-Path $auditPath 'audit.csv') -Encoding UTF8
Write-Ok "audit.csv publicado: $auditPath"

# ---- GPO DPM_Ports (TCP 135, 445, 5718, 5719) ---------------------------
Write-Step "Criar/atualizar GPO $($cfg.Backup.DpmPortsGpoName)"
$dpmGpoName = $cfg.Backup.DpmPortsGpoName
$dpmGpo = Get-GPO -Name $dpmGpoName -ErrorAction SilentlyContinue
if (-not $dpmGpo) {
    $dpmGpo = New-GPO -Name $dpmGpoName -Comment 'Abrir portas TCP 135/445/5718/5719 para agentes DPM'
}

# A melhor forma de configurar Firewall Rules por GPO via PS e escrever no
# registo WindowsFirewall FirewallRules.
$dpmRuleKey = 'HKLM\Software\Policies\Microsoft\WindowsFirewall\FirewallRules'
$ports = $cfg.Backup.DpmPortsTcp -join ','
$ruleValue = "v2.30|Action=Allow|Active=TRUE|Dir=In|Protocol=6|LPort=$ports|Profile=Domain|Name=DPM - Protection Agent Ports|"
Set-GPRegistryValue -Name $dpmGpoName -Key $dpmRuleKey -ValueName 'DPM-Agent-Ports' -Type String -Value $ruleValue
Write-Ok "Regra DPM nas portas TCP $ports criada na GPO $dpmGpoName"

# ---- Linkar GPOs --------------------------------------------------------
Write-Step "Linkar GPOs a $($cfg.Security.LinkTarget)"
$target = $cfg.Security.LinkTarget
foreach ($g in @($gpoName, $dpmGpoName)) {
    $existingLinks = (Get-GPInheritance -Target $target).GpoLinks
    if (-not ($existingLinks | Where-Object DisplayName -eq $g)) {
        New-GPLink -Name $g -Target $target -Enforced No | Out-Null
        Write-Ok "GPO '$g' linkada a $target"
    }
}

# Tambem linkar a OU Domain Controllers (necessario para DPM proteger AD)
$dcOu = "OU=Domain Controllers,DC=" + ($cfg.Domain.Name -replace '\.', ',DC=')
$dcLinks = (Get-GPInheritance -Target $dcOu).GpoLinks
if (-not ($dcLinks | Where-Object DisplayName -eq $dpmGpoName)) {
    New-GPLink -Name $dpmGpoName -Target $dcOu -Enforced No | Out-Null
    Write-Ok "GPO '$dpmGpoName' linkada a $dcOu"
}

# ---- Forcar gpupdate remoto ---------------------------------------------
Write-Step 'Forcar gpupdate remoto nos servidores'
foreach ($comp in $RemoteComputers) {
    try {
        Invoke-Command -ComputerName $comp -ScriptBlock { gpupdate /force | Out-Null } -ErrorAction Stop
        Write-Ok "gpupdate /force em $comp"
    } catch {
        Write-WarnMsg "gpupdate remoto falhou em ${comp}: $($_.Exception.Message)"
    }
}

# ---- Deploy do Detect-SuspiciousLogins.ps1 como scheduled task ----------
Write-Step "Deploy do Detect-SuspiciousLogins.ps1 em $($RemoteComputers -join ', ')"
$scriptSrc = Join-Path $PSScriptRoot 'Detect-SuspiciousLogins.ps1'
if (-not (Test-Path $scriptSrc)) {
    Write-WarnMsg "Detect-SuspiciousLogins.ps1 nao encontrado em $PSScriptRoot - saltar deploy."
} else {
    foreach ($comp in $RemoteComputers) {
        try {
            # copiar
            $session = New-PSSession -ComputerName $comp -ErrorAction Stop
            Invoke-Command -Session $session -ScriptBlock {
                param($root)
                if (-not (Test-Path $root)) { New-Item -ItemType Directory -Path $root -Force | Out-Null }
            } -ArgumentList $AutomationRoot

            Copy-Item -Path $scriptSrc -Destination (Join-Path $AutomationRoot 'Detect-SuspiciousLogins.ps1') -ToSession $session -Force

            # registar tarefa
            Invoke-Command -Session $session -ScriptBlock {
                param($path,$win,$thr)
                $a = New-ScheduledTaskAction -Execute 'powershell.exe' `
                       -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$path`" -WindowMinutes $win -Threshold $thr"
                $t = New-ScheduledTaskTrigger -Daily -At '00:05'
                $p = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
                if (Get-ScheduledTask -TaskName 'LAB-DetectSuspiciousLogins' -ErrorAction SilentlyContinue) {
                    Unregister-ScheduledTask -TaskName 'LAB-DetectSuspiciousLogins' -Confirm:$false
                }
                Register-ScheduledTask -TaskName 'LAB-DetectSuspiciousLogins' -Action $a -Trigger $t -Principal $p | Out-Null
            } -ArgumentList (Join-Path $AutomationRoot 'Detect-SuspiciousLogins.ps1'),
                             $cfg.Security.DetectSuspiciousLogins.WindowMinutes,
                             $cfg.Security.DetectSuspiciousLogins.Threshold

            Remove-PSSession $session
            Write-Ok "Detect-SuspiciousLogins.ps1 deployado em $comp"
        } catch {
            Write-WarnMsg "Deploy em ${comp} falhou: $($_.Exception.Message)"
        }
    }
}

Write-Host ''
Write-Host 'Baseline de seguranca aplicada.' -ForegroundColor Green

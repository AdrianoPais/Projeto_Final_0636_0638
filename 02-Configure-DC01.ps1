#
# 02-Configure-DC01.ps1
# Projeto Final 0636/0638 - nabos.local
#
# Configuracao completa do DC01. Executado em TRES fases (devido ao reboot
# obrigatorio apos promotion):
#
#   Fase 1 (pre-promotion):  .\02-Configure-DC01.ps1
#     -> define hostname, timezone, IP estatico da NIC interna,
#        instala AD DS + DNS + RSAT, promove a floresta nabos.local
#        com SYSVOL/NTDS em E:  (requisito do professor - Sessao 1).
#     -> REINICIA sozinho.
#
#   Fase 2 (post-promotion): .\02-Configure-DC01.ps1 -PostPromotion
#     -> cria registos DNS, OUs, grupos, conta SVC-DPM,
#        politica de passwords, GPO de screensaver.
#
#   Fase 3 (NAT):            .\02-Configure-DC01.ps1 -EnableNat
#     -> cria o New-NetNat (LabNAT), ativa IP forwarding, configura
#        a segunda NIC ligada ao vSwitch-External.
#
# Correr na PowerShell elevada do DC01. Podem correr-se as fases em sessoes
# diferentes; sao todas idempotentes.
#

[CmdletBinding()]
param(
    [string]$ConfigPath,
    [securestring]$DSRMPassword,
    [switch]$PostPromotion,
    [switch]$EnableNat,
    [string]$ExternalInterfaceAlias    # usado no -EnableNat se houver mais de uma NIC
)

if ([string]::IsNullOrWhiteSpace($ConfigPath)) {
    $ConfigPath = Join-Path $PSScriptRoot '..\Configs\LabConfig.psd1'
}

. (Join-Path $PSScriptRoot 'Common.ps1')
$cfg = Import-LabConfig -ConfigPath $ConfigPath
$dc  = Get-LabNode -Config $cfg -Name 'DC01'

Assert-Admin

# =============================================================================
# FASE 3 - NAT Gateway (pode correr isolado depois de AD + rede prontos)
# =============================================================================
if ($EnableNat) {
    Write-Step 'Configurar DC01 como NAT Gateway'

    # New-NetNat - o NAT da rede interna 172.16.0.0/24 para a NIC externa.
    # Nota: so pode existir UM New-NetNat ativo no Windows.
    if (-not (Get-NetNat -Name $cfg.Network.NatName -ErrorAction SilentlyContinue)) {
        New-NetNat -Name $cfg.Network.NatName `
                   -InternalIPInterfaceAddressPrefix $cfg.Network.Subnet | Out-Null
        Write-Ok "NAT criado: $($cfg.Network.NatName) -> $($cfg.Network.Subnet)"
    } else {
        Write-Ok "NAT ja existe: $($cfg.Network.NatName)"
    }

    # IPEnableRouter - ativa o IP Forwarding a nivel do Windows.
    # Necessario para que pacotes entre NICs sejam reencaminhados.
    Set-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters' `
                     -Name 'IPEnableRouter' -Value 1 -Type DWord
    Write-Ok 'IPEnableRouter = 1 (reiniciar para aplicar, se ainda nao estava ativo)'

    # Firewall - permitir respostas ICMP para diagnostico (ping)
    if (-not (Get-NetFirewallRule -DisplayName 'ICMPv4-In-Lab' -ErrorAction SilentlyContinue)) {
        New-NetFirewallRule -DisplayName 'ICMPv4-In-Lab' -Protocol ICMPv4 `
            -Direction Inbound -Action Allow -Profile Domain | Out-Null
        Write-Ok 'Regra de firewall ICMPv4 criada.'
    }

    Write-Host ''
    Write-Host 'NAT configurado. Testar de uma VM cliente:  ping 8.8.8.8' -ForegroundColor Green
    return
}

# =============================================================================
# FASE 2 - POST-PROMOTION: DNS + AD + GPOs
# =============================================================================
if ($PostPromotion) {
    Import-Module ActiveDirectory
    Import-Module GroupPolicy
    Import-Module DnsServer

    Write-Step 'Post-promotion: DNS, OUs, Grupos, Politica de Passwords, GPOs'

    $rootDn = 'DC=' + ($cfg.Domain.Name -replace '\.', ',DC=')

    # ---- OUs -----------------------------------------------------------
    Write-Step 'A criar OUs'
    foreach ($ouName in $cfg.ActiveDirectory.OUs) {
        if (-not (Get-ADOrganizationalUnit -LDAPFilter "(ou=$ouName)" -SearchBase $rootDn -ErrorAction SilentlyContinue)) {
            New-ADOrganizationalUnit -Name $ouName -Path $rootDn -ProtectedFromAccidentalDeletion $true | Out-Null
            Write-Ok "OU criada: $ouName"
        } else {
            Write-Ok "OU ja existe: $ouName"
        }
    }

    # ---- Grupos (Grupo_RW / Grupo_RO) ----------------------------------
    Write-Step 'A criar grupos de seguranca'
    $groupsOu = "OU=Grupos,$rootDn"
    foreach ($g in $cfg.ActiveDirectory.Groups) {
        if (-not (Get-ADGroup -Filter "Name -eq '$($g.Name)'" -ErrorAction SilentlyContinue)) {
            New-ADGroup -Name $g.Name -SamAccountName $g.Name `
                        -GroupScope Global -GroupCategory Security `
                        -Path $groupsOu -Description $g.Description | Out-Null
            Write-Ok "Grupo criado: $($g.Name)"
        } else {
            Write-Ok "Grupo ja existe: $($g.Name)"
        }
    }

    # ---- Contas de servico (SVC-DPM) -----------------------------------
    Write-Step 'A criar contas de servico'
    foreach ($svc in $cfg.ActiveDirectory.ServiceAccounts) {
        if (-not (Get-ADUser -Filter "SamAccountName -eq '$($svc.Name)'" -ErrorAction SilentlyContinue)) {
            # Password provisoria - o professor/admin troca depois
            $pwd = Read-Host "Password para $($svc.Name) (nao e visivel)" -AsSecureString
            New-ADUser -Name $svc.Name `
                       -SamAccountName $svc.Name `
                       -UserPrincipalName $svc.UPN `
                       -Path $svc.Path `
                       -AccountPassword $pwd `
                       -PasswordNeverExpires $true `
                       -CannotChangePassword $true `
                       -Enabled $true | Out-Null
            Write-Ok "Conta de servico criada: $($svc.Name)"
        } else {
            Write-Ok "Conta ja existe: $($svc.Name)"
        }

        # Adesao a grupos (em lab - Domain Admins para permitir agent push DPM)
        foreach ($grp in $svc.Memberships) {
            Add-ADGroupMember -Identity $grp -Members $svc.Name -ErrorAction SilentlyContinue
        }
    }

    # ---- Password Policy (Default Domain Policy) ------------------------
    Write-Step 'A aplicar politica de passwords do dominio'
    $pp = $cfg.ActiveDirectory.PasswordPolicy
    Set-ADDefaultDomainPasswordPolicy `
        -Identity $cfg.Domain.Name `
        -ComplexityEnabled $pp.ComplexityEnabled `
        -MinPasswordLength $pp.MinLength `
        -MaxPasswordAge (New-TimeSpan -Days $pp.MaxPasswordAgeDays) `
        -MinPasswordAge (New-TimeSpan -Days $pp.MinPasswordAgeDays) `
        -PasswordHistoryCount $pp.HistoryCount `
        -LockoutDuration (New-TimeSpan -Minutes $pp.LockoutDurationMin) `
        -LockoutObservationWindow (New-TimeSpan -Minutes $pp.LockoutWindowMin) `
        -LockoutThreshold $pp.LockoutThreshold
    Write-Ok "Politica aplicada (MinLen=$($pp.MinLength), MaxAge=$($pp.MaxPasswordAgeDays)d, Lockout=$($pp.LockoutThreshold))"

    # ---- GPO de Screensaver --------------------------------------------
    Write-Step 'A configurar GPO de screensaver'
    $ssg = $cfg.ActiveDirectory.ScreensaverGPO
    $gpo = Get-GPO -Name $ssg.Name -ErrorAction SilentlyContinue
    if (-not $gpo) { $gpo = New-GPO -Name $ssg.Name; Write-Ok "GPO criada: $($ssg.Name)" }

    $keyDesktop = 'HKCU\Software\Policies\Microsoft\Windows\Control Panel\Desktop'
    Set-GPRegistryValue -Name $ssg.Name -Key $keyDesktop -ValueName 'ScreenSaveActive'   -Type String -Value '1'
    Set-GPRegistryValue -Name $ssg.Name -Key $keyDesktop -ValueName 'ScreenSaveTimeOut'  -Type String -Value "$($ssg.TimeoutSecs)"
    Set-GPRegistryValue -Name $ssg.Name -Key $keyDesktop -ValueName 'ScreenSaverIsSecure' -Type String -Value ($(if ($ssg.Secure) {'1'} else {'0'}))

    $domainDn = (Get-ADDomain).DistinguishedName
    $links = (Get-GPInheritance -Target $domainDn).GpoLinks
    if (-not ($links | Where-Object DisplayName -eq $ssg.Name)) {
        New-GPLink -Name $ssg.Name -Target $domainDn | Out-Null
        Write-Ok "GPO linkada ao dominio: $($ssg.Name)"
    }

    # ---- DNS: registos A na zona principal -----------------------------
    Write-Step "A criar registos DNS na zona $($cfg.DNS.ZoneName)"
    if (-not (Get-DnsServerZone -Name $cfg.DNS.ZoneName -ErrorAction SilentlyContinue)) {
        Add-DnsServerPrimaryZone -Name $cfg.DNS.ZoneName -ReplicationScope Domain | Out-Null
        Write-Ok "Zona primaria criada: $($cfg.DNS.ZoneName)"
    }
    foreach ($rec in $cfg.DNS.ARecords) {
        $existing = Get-DnsServerResourceRecord -ZoneName $cfg.DNS.ZoneName -Name $rec.Name `
                    -RRType A -ErrorAction SilentlyContinue
        if (-not $existing) {
            Add-DnsServerResourceRecordA -ZoneName $cfg.DNS.ZoneName `
                -Name $rec.Name -IPv4Address $rec.Address | Out-Null
            Write-Ok "A record: $($rec.Name).$($cfg.DNS.ZoneName) -> $($rec.Address)"
        }
    }

    # ---- DNS: zonas filho (intranet.nabos.local) -----------------------
    foreach ($child in $cfg.DNS.ChildZones) {
        if (-not (Get-DnsServerZone -Name $child.Name -ErrorAction SilentlyContinue)) {
            Add-DnsServerPrimaryZone -Name $child.Name -ReplicationScope Domain | Out-Null
            Write-Ok "Zona filho criada: $($child.Name)"
        }
        foreach ($rec in $child.ARecords) {
            $existing = Get-DnsServerResourceRecord -ZoneName $child.Name -Name $rec.Name `
                        -RRType A -ErrorAction SilentlyContinue
            if (-not $existing) {
                Add-DnsServerResourceRecordA -ZoneName $child.Name `
                    -Name $rec.Name -IPv4Address $rec.Address | Out-Null
                Write-Ok "A record na zona filho: $($rec.Name).$($child.Name) -> $($rec.Address)"
            }
        }
    }

    Write-Host ''
    Write-Host 'Post-promotion concluido.' -ForegroundColor Green
    Write-Host 'Seguinte: em Sessao 5 corre o NAT ->  .\02-Configure-DC01.ps1 -EnableNat' -ForegroundColor Yellow
    return
}

# =============================================================================
# FASE 1 - PRE-PROMOTION: hostname, rede, features, promotion
# =============================================================================
Write-Step 'Fase 1 - configurar baseline + promover DC01 a Forest Root'

Ensure-TimeZone -TimeZoneId $cfg.Domain.TimeZoneId
Ensure-Hostname -ComputerName 'DC01'    # se renomear -> exige reboot antes de promover

# IP estatico na NIC interna (172.16.0.10/24).
# O gateway ainda nao existe (o NAT so e criado depois); usamos DNS no proprio DC.
Set-IPv4Static -IPAddress $dc.PrimaryIP `
               -PrefixLength $dc.PrefixLength `
               -DnsServers @($dc.DNS)

Ensure-WindowsFeature -Name @('AD-Domain-Services','DNS','RSAT-AD-Tools','RSAT-DNS-Server','GPMC') `
                      -IncludeManagementTools

# Se ja e DC, nao repromover
$currentDomain = (Get-CimInstance Win32_ComputerSystem).Domain
if ($currentDomain -ieq $cfg.Domain.Name) {
    Write-Ok "O servidor ja pertence ao dominio $($cfg.Domain.Name). Correr com -PostPromotion para continuar."
    return
}

if (-not $DSRMPassword) {
    $DSRMPassword = Read-Host 'Password DSRM para criacao da floresta' -AsSecureString
}

Write-Step "A promover DC01 como Forest Root de $($cfg.Domain.Name) (SYSVOL em E:)"
Install-ADDSForest `
    -DomainName                 $cfg.Domain.Name `
    -DomainNetbiosName          $cfg.Domain.NetBIOS `
    -SafeModeAdministratorPassword $DSRMPassword `
    -InstallDns:$true `
    -CreateDnsDelegation:$false `
    -DatabasePath               $cfg.Domain.DatabasePath `
    -LogPath                    $cfg.Domain.LogPath `
    -SysvolPath                 $cfg.Domain.SysvolPath `
    -NoRebootOnCompletion:$false `
    -Force:$true

# Install-ADDSForest reinicia sozinho. Apos reboot, correr novamente com -PostPromotion.

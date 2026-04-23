#
# Deploy-All.ps1
# Projeto Final 0636/0638 - nabos.local
#
# Nao executa nada - imprime o runbook ordenado para execucao manual.
# A razao: varios scripts requerem reboots, instaladores GUI e passos cross-VM.
# Executar este ficheiro de cada vez que precisares de lembrar a ordem.
#

[CmdletBinding()]
param([string]$ConfigPath)

if ([string]::IsNullOrWhiteSpace($ConfigPath)) {
    $ConfigPath = Join-Path $PSScriptRoot '..\Configs\LabConfig.psd1'
}
. (Join-Path $PSScriptRoot 'Common.ps1')
$cfg = Import-LabConfig -ConfigPath $ConfigPath

$lines = @"

PROJETO FINAL 0636 / 0638 - nabos.local
=======================================
Dominio:     $($cfg.Domain.Name)    NetBIOS: $($cfg.Domain.NetBIOS)
Sub-rede:    $($cfg.Network.Subnet) (GW=$($cfg.Network.Gateway), DNS=$($cfg.Network.PrimaryDNS))
Nos:         $($cfg.Nodes.Name -join ', ')

-----------------------------------------------------------------------------
HOST HYPER-V
-----------------------------------------------------------------------------
  01. .\01-Prepare-HyperVHost.ps1 -PhysicalNicName '<NIC_fisica>' -CreateCheckpoints
      -> cria vSwitch-Internal + vSwitch-External + 5 VMs
  INSTALAR OS em cada VM (WS2025 para 4 Windows; Ubuntu 22.04 para ZBX01)

-----------------------------------------------------------------------------
DC01  (172.16.0.10)
-----------------------------------------------------------------------------
  02a. .\02-Configure-DC01.ps1                # baseline + promotion (reinicia)
  02b. .\02-Configure-DC01.ps1 -PostPromotion # DNS, OUs, Grupos, Conta SVC-DPM, GPOs
  02c. .\02-Configure-DC01.ps1 -EnableNat     # LabNAT + IPEnableRouter

-----------------------------------------------------------------------------
DHCP01  (172.16.0.20)
-----------------------------------------------------------------------------
  03a. .\03-Configure-DHCP01.ps1 -JoinDomain  # baseline + join (reinicia)
  03b. .\03-Configure-DHCP01.ps1              # DHCP role + scope + opcoes

-----------------------------------------------------------------------------
WEB01  (172.16.0.30)
-----------------------------------------------------------------------------
  04a. .\04-Configure-WEB01.ps1 -JoinDomain
  04b. .\04-Configure-WEB01.ps1               # IIS + certs + sites + SNI
  04c. .\Deploy-Sites.ps1 -SourceRoot '<pasta_com_conteudos>'

-----------------------------------------------------------------------------
BKP01  (172.16.0.40) - FLUXO MAIS COMPRIDO
-----------------------------------------------------------------------------
  05a. .\05-Configure-BKP01.ps1 -JoinDomain
  05b. .\05-Configure-BKP01.ps1               # discos, .NET 3.5, features
  --- INSTALAR SQL Server 2022 Developer ---
       GUI ou unattended:  setup.exe /ConfigurationFile=.\Installers\SqlConfig.ini /SAPWD=Formacao2026
  05c. .\05-Configure-BKP01.ps1 -AfterSqlInstall
  --- INSTALAR System Center DPM 2022 (GUI) ---
  --- INSTALAR agentes DPM nos protegidos:  installagent.exe BKP01.nabos.local $($cfg.Domain.NetBIOS) ---
  05d. .\05-Configure-BKP01.ps1 -AfterDpmInstall   # cria Protection Group SERVERS
  05e. .\05-Configure-BKP01.ps1 -FileServer        # SMB + NTFS + FSRM + auditoria

-----------------------------------------------------------------------------
ZBX01  (172.16.0.50 - Ubuntu 22.04)
-----------------------------------------------------------------------------
  06. sudo bash 06-Deploy-ZBX01.sh              # Netplan + Docker + Zabbix 7.0

-----------------------------------------------------------------------------
AGENTES ZABBIX  (em DC01, DHCP01, WEB01, BKP01)
-----------------------------------------------------------------------------
  07. .\07-Install-ZabbixAgents.ps1            # localmente em cada VM
      Ou remoto:
      Invoke-Command -ComputerName DC01,DHCP01,WEB01,BKP01 -FilePath .\07-Install-ZabbixAgents.ps1

-----------------------------------------------------------------------------
SEGURANCA  (correr no DC01)
-----------------------------------------------------------------------------
  08. .\08-Configure-Security.ps1              # GPO_Seguranca_Base + DPM_Ports

-----------------------------------------------------------------------------
WAC  (no BKP01)
-----------------------------------------------------------------------------
  09. .\09-Configure-WAC.ps1 -MsiPath 'C:\Installers\WAC.msi'

-----------------------------------------------------------------------------
VALIDACAO FINAL  (no DC01)
-----------------------------------------------------------------------------
  10. .\10-Validate-Lab.ps1                    # gera Docs\ValidationReport.md

"@

Write-Host $lines -ForegroundColor Cyan

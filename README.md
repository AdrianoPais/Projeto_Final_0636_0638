# Projeto Final 0636 / 0638 - nabos.local

Conjunto de scripts PowerShell e Bash que automatizam a (re)construcao do laboratorio documentado no relatorio tecnico de 23 de abril de 2026.

**Nao e uma ferramenta "1-click install":** varios passos exigem reboots, installers GUI (SQL, DPM, WAC) e execucao em VMs diferentes. Estes scripts automatizam o que `e` automatizavel e indicam pontos de paragem claros onde e preciso intervencao manual.

## Estrutura

```
ProjetoFinal/
├── CHANGELOG.md                      # v1.0 (plano) -> v2.0 (realidade)
├── README.md                         # este ficheiro
├── Configs/
│   └── LabConfig.psd1                # config central - ponto unico de verdade
├── Scripts/
│   ├── Common.ps1                    # funcoes partilhadas
│   ├── 01-Prepare-HyperVHost.ps1     # vSwitches + 5 VMs
│   ├── 02-Configure-DC01.ps1         # baseline + promotion + DNS + AD + NAT
│   ├── 03-Configure-DHCP01.ps1       # DHCP role + scope 172.16.0.0/24
│   ├── 04-Configure-WEB01.ps1        # IIS + 2 sites + HTTPS + SNI
│   ├── 05-Configure-BKP01.ps1        # DPM 2022 + SQL + File Server + FSRM
│   ├── 06-Deploy-ZBX01.sh            # Ubuntu + Docker + Zabbix 7.0
│   ├── 07-Install-ZabbixAgents.ps1   # agente em VMs Windows
│   ├── 08-Configure-Security.ps1     # GPO_Seguranca_Base + DPM_Ports
│   ├── 09-Configure-WAC.ps1          # Windows Admin Center na porta 6516
│   ├── 10-Validate-Lab.ps1           # validacao final + relatorio
│   ├── Deploy-All.ps1                # runbook (imprime a ordem)
│   ├── Deploy-Sites.ps1              # copia conteudos para C:\Sites
│   ├── Detect-SuspiciousLogins.ps1   # scheduled task - bloqueio automatico
│   ├── Invoke-LabHealthCheck.ps1     # health check local (complemento Zabbix)
│   └── Installers/
│       └── SqlConfig.ini             # template unattended SQL Server 2022
└── DEPRECATED/
    ├── README.md                     # porque foram removidos
    ├── 02-Configure-RTR01.ps1.bak
    ├── Run-FullBackup.ps1.bak
    ├── Run-IncrementalBackup.ps1.bak
    └── 08-Integrate-Monitoring.ps1.bak
```

## Infraestrutura alvo

| VM     | OS                   | IP           | Funcao principal                                    |
|--------|----------------------|--------------|----------------------------------------------------|
| DC01   | Windows Server 2025  | 172.16.0.10  | AD DS + DNS + NAT Gateway (dual NIC)               |
| DHCP01 | Windows Server 2025  | 172.16.0.20  | DHCP Server                                         |
| WEB01  | Windows Server 2025  | 172.16.0.30  | IIS + HTTPS + SNI (www + intranet)                 |
| BKP01  | Windows Server 2025  | 172.16.0.40  | DPM 2022 + SQL 2022 Dev + File Server + FSRM + WAC |
| ZBX01  | Ubuntu 22.04 LTS     | 172.16.0.50  | Zabbix 7.0 via Docker                              |

Dominio: **nabos.local** (NetBIOS: NABOS). Sub-rede interna unica 172.16.0.0/24, NAT via DC01 para a rede externa.

## Como usar

Uma vez no host:
```powershell
.\Scripts\Deploy-All.ps1
```
Isto **imprime** o runbook ordenado. Seguir os passos, correndo cada script na VM correta. Todos os scripts sao idempotentes - correr duas vezes e seguro.

## Premissas

- O `LabConfig.psd1` e a fonte unica de verdade. Alterar aqui (IPs, passwords, nomes) antes de executar qualquer script.
- Passwords em claro no config sao **apropriadas para lab** apenas. Em producao usa-se `SecretStore` ou Key Vault.
- Instaladores GUI esperados pelos scripts de backup: ISO do SQL Server 2022 Developer, installer do DPM 2022, MSI do WAC.
- .NET 3.5 (pre-req do DPM) requer a ISO do Windows Server 2025 montada para aceder a `D:\sources\sxs`.

## Licenca / credito

Scripts adaptados a partir do plano inicial do grupo (v1.0, 13 abril 2026) para refletir a arquitetura entregue no relatorio tecnico (v2.0, 23 abril 2026). Grupo 1 - UC 0636/0638.

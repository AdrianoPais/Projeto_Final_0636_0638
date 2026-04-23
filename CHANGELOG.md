# CHANGELOG - Projeto Final 0636/0638

Historia das alteracoes ao conjunto de scripts, desde o plano inicial ate a arquitetura real documentada no relatorio de apresentacao (23 de abril de 2026).

## 2026-04-22 - Refactoring completo (v2.0)

Adaptacao dos scripts a realidade do lab nabos.local entregue na apresentacao.

### Adicionado

- `Configs/LabConfig.psd1` - config central unica; todos os scripts leem daqui
- `Scripts/06-Deploy-ZBX01.sh` - stack Zabbix 7.0 em Docker sobre Ubuntu 22.04 (ZBX01)
- `Scripts/07-Install-ZabbixAgents.ps1` - instalacao do Zabbix Agent 2 em VMs Windows
- `Scripts/Installers/SqlConfig.ini` - template unattended do SQL Server 2022 Developer
- Suporte no `01-Prepare-HyperVHost.ps1` para NICs multiplas (DC01 dual-homed) e discos extra (BKP01 com DPM/SQLData/SQLLog)
- Fase `-EnableNat` em `02-Configure-DC01.ps1` (NAT gateway via `New-NetNat`)
- Fase `-FileServer` em `05-Configure-BKP01.ps1` (SMB + NTFS + FSRM + auditoria)
- `10-Validate-Lab.ps1` cobre DNS, HTTPS, DHCP, AD, servicos por host, WinRM, Zabbix, DPM e partilhas

### Alterado

- Dominio: `empresa.local` -> `nabos.local` (NetBIOS `NABOS`)
- Sub-rede: plano original com 2 VLANs -> unica sub-rede `172.16.0.0/24`
- Grupos AD: 6 grupos (RH/IT/PUBLIC x RO/RW) -> 2 grupos (`Grupo_RW`, `Grupo_RO`)
- SYSVOL/NTDS: localizacao default -> `E:\WINDOWS\SYSVOL` e `E:\WINDOWS\NTDS` (requisito do professor)
- IIS em WEB01: 2 sites HTTP -> 2 sites HTTPS com SNI, certs self-signed, `C:\Sites\{www,intranet}`
- Intranet: `intranet.empresa.local` (auth AD) -> `www.intranet.nabos.local` em zona DNS filho
- WAC: porta 443 -> porta 6516 (443 ja e usada pelos sites IIS em WEB01)
- Politica de passwords: MaxAge 60d -> 90d (alinhado com o relatorio)

### Removido

Movido para `./DEPRECATED/`:

- `02-Configure-RTR01.ps1` - RTR01 nao existe no projeto real
- `Run-FullBackup.ps1` e `Run-IncrementalBackup.ps1` - `wbadmin` agendado substituido pelo Protection Group do DPM 2022
- `08-Integrate-Monitoring.ps1` - scripts PS legacy substituidos pela stack Zabbix em Docker

---

## 2026-04-13 - Plano inicial (v1.0)

Conjunto de scripts original, desenhado para:

- Hyper-V com 2 VLANs (servidores + clientes)
- 6 VMs: host, RTR01, DC01, DHCP01, WEB01, BKP01
- Backup via `wbadmin` (Windows Server Backup) com tarefas agendadas
- Monitorizacao com scripts PowerShell legacy + dashboard HTML
- Dominio `empresa.local` / 2 sites IIS (`www` + `intranet` com auth AD)

Manteve-se intocado em `./DEPRECATED/` para historico.

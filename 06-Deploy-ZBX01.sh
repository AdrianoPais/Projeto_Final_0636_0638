#!/usr/bin/env bash
# =============================================================================
# 06-Deploy-ZBX01.sh
# Projeto Final 0636/0638 - nabos.local
#
# Executar no ZBX01 (Ubuntu 22.04 LTS) com sudo.
#
# Passos:
#   1) Configura rede estatica via Netplan (172.16.0.50/24, gw 172.16.0.10)
#   2) Instala Docker + docker-compose-plugin
#   3) Deploya a stack Zabbix 7.0 (mysql + zabbix-server + zabbix-web)
#   4) Aguarda e valida que os containers estao saudaveis
#
# Variaveis configuraveis no topo do ficheiro (tem de bater com o LabConfig.psd1).
# =============================================================================

set -euo pipefail

# ---- Config (tem de bater com LabConfig.psd1 -> Monitoring/Network) --------
STATIC_IP="172.16.0.50/24"
GATEWAY="172.16.0.10"
DNS_SERVER="172.16.0.10"

ZBX_DIR="/home/${SUDO_USER:-$USER}/zabbix"
DB_NAME="zabbix"
DB_USER="zabbix"
DB_PASSWORD="Formacao2026"
DB_ROOT_PASSWORD="Formacao2026root"
PHP_TZ="Europe/Lisbon"

# Cores
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; CYAN='\033[0;36m'; NC='\033[0m'
say()  { echo -e "${CYAN}[STEP]${NC} $*"; }
ok()   { echo -e "${GREEN}[OK]${NC} $*"; }
warn() { echo -e "${YELLOW}[WARN]${NC} $*"; }
die()  { echo -e "${RED}[ERR]${NC} $*"; exit 1; }

[[ $EUID -eq 0 ]] || die "Correr como root (sudo)."

# -----------------------------------------------------------------------------
# 1) Netplan - IP estatico
# -----------------------------------------------------------------------------
say "Configurar Netplan ($STATIC_IP, gw $GATEWAY, dns $DNS_SERVER)"

IFACE=$(ip -o link show | awk -F': ' '/state UP/ {print $2; exit}')
[[ -z "$IFACE" ]] && IFACE=$(ip -o link show | awk -F': ' 'NR==2{print $2; exit}')
ok "Interface detectada: $IFACE"

NETPLAN_FILE="/etc/netplan/99-lab-nabos.yaml"
cat > "$NETPLAN_FILE" <<EOF
# Gerado por 06-Deploy-ZBX01.sh - Projeto Final 0636
network:
  version: 2
  ethernets:
    ${IFACE}:
      dhcp4: false
      addresses:
        - ${STATIC_IP}
      routes:
        - to: default
          via: ${GATEWAY}
      nameservers:
        addresses: [${DNS_SERVER}]
EOF
chmod 600 "$NETPLAN_FILE"

netplan apply
ok "Netplan aplicado."

# Smoke test - pode falhar antes do NAT do DC01 estar ligado; nao abortar por isso
ping -c 2 -W 2 "$GATEWAY" && ok "Gateway $GATEWAY responde." || warn "Sem resposta do gateway (ainda)."
ping -c 2 -W 2 8.8.8.8     && ok "Internet OK."                || warn "Sem Internet (verificar NAT no DC01)."

# -----------------------------------------------------------------------------
# 2) Docker + docker-compose plugin
# -----------------------------------------------------------------------------
say "Instalar Docker"

export DEBIAN_FRONTEND=noninteractive
apt-get update -y
apt-get upgrade -y

if ! command -v docker >/dev/null 2>&1; then
    curl -fsSL https://get.docker.com | sh
    ok "Docker instalado."
else
    ok "Docker ja instalado: $(docker --version)"
fi

apt-get install -y docker-compose-plugin
ok "docker-compose-plugin: $(docker compose version)"

# Adicionar utilizador real ao grupo docker
REAL_USER="${SUDO_USER:-$USER}"
if id "$REAL_USER" >/dev/null 2>&1; then
    usermod -aG docker "$REAL_USER"
    ok "Utilizador $REAL_USER adicionado ao grupo docker (re-login para aplicar)."
fi

systemctl enable --now docker

# -----------------------------------------------------------------------------
# 3) Stack Zabbix via docker compose
# -----------------------------------------------------------------------------
say "Criar stack Zabbix em $ZBX_DIR"

mkdir -p "$ZBX_DIR"
chown -R "$REAL_USER:$REAL_USER" "$ZBX_DIR" 2>/dev/null || true

cat > "$ZBX_DIR/compose.yml" <<EOF
# Gerado por 06-Deploy-ZBX01.sh
# Stack Zabbix 7.0 (ubuntu images) - MySQL 8.0 + server + web
#
# Sem 'version:' - recente docker compose ja nao o exige.

networks:
  zabbix-net:
    driver: bridge

volumes:
  mysql-data:
  zabbix-server-data:

services:

  mysql:
    image: mysql:8.0
    container_name: zabbix-mysql
    restart: unless-stopped
    environment:
      MYSQL_DATABASE: ${DB_NAME}
      MYSQL_USER: ${DB_USER}
      MYSQL_PASSWORD: ${DB_PASSWORD}
      MYSQL_ROOT_PASSWORD: ${DB_ROOT_PASSWORD}
    volumes:
      - mysql-data:/var/lib/mysql
    networks:
      - zabbix-net
    # healthcheck vital - sem isto o zabbix-server entra em crashloop com "unknown database"
    healthcheck:
      test: ["CMD", "mysqladmin", "ping", "-h", "localhost", "-uroot", "-p${DB_ROOT_PASSWORD}"]
      interval: 10s
      timeout: 5s
      retries: 10
      start_period: 30s

  zabbix-server:
    image: zabbix/zabbix-server-mysql:ubuntu-7.0-latest
    container_name: zabbix-server
    restart: unless-stopped
    ports:
      - '10051:10051'
    environment:
      DB_SERVER_HOST: mysql
      MYSQL_DATABASE: ${DB_NAME}
      MYSQL_USER: ${DB_USER}
      MYSQL_PASSWORD: ${DB_PASSWORD}
    volumes:
      - zabbix-server-data:/var/lib/zabbix
    depends_on:
      mysql:
        condition: service_healthy
    networks:
      - zabbix-net

  zabbix-web:
    image: zabbix/zabbix-web-apache-mysql:ubuntu-7.0-latest
    container_name: zabbix-web
    restart: unless-stopped
    ports:
      - '8080:8080'
    environment:
      ZBX_SERVER_HOST: zabbix-server
      DB_SERVER_HOST: mysql
      MYSQL_DATABASE: ${DB_NAME}
      MYSQL_USER: ${DB_USER}
      MYSQL_PASSWORD: ${DB_PASSWORD}
      PHP_TZ: ${PHP_TZ}
    depends_on:
      mysql:
        condition: service_healthy
    networks:
      - zabbix-net
EOF

ok "compose.yml escrito."

# -----------------------------------------------------------------------------
# 4) Pull + up
# -----------------------------------------------------------------------------
say "Pull das imagens"
(cd "$ZBX_DIR" && docker compose pull)

say "Arrancar a stack"
(cd "$ZBX_DIR" && docker compose up -d)

say "Aguardar 30s para MySQL inicializar..."
sleep 30

say "Estado dos containers"
docker ps --format "table {{.Names}}\t{{.Status}}\t{{.Ports}}"

# -----------------------------------------------------------------------------
# 5) Firewall (ufw) - opcional
# -----------------------------------------------------------------------------
if command -v ufw >/dev/null 2>&1 && ufw status | grep -q "Status: active"; then
    say "Abrir portas no ufw"
    ufw allow 8080/tcp    || true
    ufw allow 10051/tcp   || true
    ok "Portas 8080 e 10051 abertas no ufw."
fi

cat <<EOF

${GREEN}Zabbix stack deployada.${NC}

Frontend:  http://172.16.0.50:8080
User:      Admin
Password:  zabbix   (${YELLOW}MUDAR IMEDIATAMENTE${NC} no primeiro login)

Proximo passo:  correr 07-Install-ZabbixAgents.ps1 em cada VM Windows
EOF

#!/bin/bash

# Script de Instalação de Observabilidade para DietPi (Baremetal)
# Serviços: Loki, Promtail, Redis Exporter (Valkey), Pi-hole Exporter, Unbound Exporter

set -e

# Cores para output
GREEN='\033[0;32m'
BLUE='\033[0;34m'
NC='\033[0m'

echo -e "${BLUE}=== Iniciando Instalação de Observabilidade no DietPi ===${NC}"

# 1. Detectar Arquitetura
ARCH=$(uname -m)
case $ARCH in
    x86_64)  ARCH_LOKI="amd64"; ARCH_REDIS="amd64"; ARCH_PIHOLE="amd64"; ARCH_UNBOUND="amd64" ;;
    aarch64) ARCH_LOKI="arm64"; ARCH_REDIS="arm64"; ARCH_PIHOLE="arm64"; ARCH_UNBOUND="arm64" ;;
    armv7l)  ARCH_LOKI="arm";   ARCH_REDIS="armv7"; ARCH_PIHOLE="armv7"; ARCH_UNBOUND="armv7" ;;
    *) echo "Arquitetura não suportada: $ARCH"; exit 1 ;;
esac

# Versões
LOKI_VER="3.0.0"
REDIS_EXP_VER="1.61.0"
PIHOLE_EXP_VER="1.2.0"
UNBOUND_EXP_VER="0.4.6"

# Diretórios
BIN_DIR="/usr/local/bin"
CONF_DIR="/etc/observability"
sudo mkdir -p $CONF_DIR

# Função para download inteligente
smart_download() {
    local name=$1
    local url=$2
    local target=$3
    
    if [ -f "$target" ]; then
        echo -e "${GREEN}[OK] ${name} já está instalado em ${target}. Pulando download.${NC}"
    else
        echo -e "${BLUE}[...] Baixando ${name}...${NC}"
        wget -q "$url" -O tmp_download
        if [[ "$url" == *.zip ]]; then
            unzip -o tmp_download
            # O nome do arquivo dentro do zip varia, então tentamos mover o esperado
            local binary_in_zip=$(basename "$url" .zip)
            if [ -f "$binary_in_zip" ]; then
                sudo mv "$binary_in_zip" "$target"
            else
                # Fallback: se for loki ou promtail, o binário tem o nome do zip
                sudo mv "${binary_in_zip}" "$target" 2>/dev/null || echo "Aviso: Verifique o binário de $name"
            fi
        elif [[ "$url" == *.tar.gz ]]; then
            tar -xzf tmp_download
            local dir_name=$(basename "$url" .tar.gz)
            sudo mv "${dir_name}/redis_exporter" "$target" 2>/dev/null || sudo mv "redis_exporter" "$target"
            rm -rf "$dir_name"
        else
            sudo mv tmp_download "$target"
            sudo chmod +x "$target"
        fi
        rm -f tmp_download
    fi
}

echo -e "${GREEN}--- Verificando Loki e Promtail ---${NC}"
smart_download "Loki" "https://github.com/grafana/loki/releases/download/v${LOKI_VER}/loki-linux-${ARCH_LOKI}.zip" "$BIN_DIR/loki"
smart_download "Promtail" "https://github.com/grafana/loki/releases/download/v${LOKI_VER}/promtail-linux-${ARCH_LOKI}.zip" "$BIN_DIR/promtail"

echo -e "${GREEN}--- Verificando Exporters ---${NC}"
# Redis Exporter
smart_download "Redis Exporter" "https://github.com/oliver006/redis_exporter/releases/download/v${REDIS_EXP_VER}/redis_exporter-v${REDIS_EXP_VER}.linux-${ARCH_REDIS}.tar.gz" "$BIN_DIR/redis_exporter"

# Pi-hole Exporter
PIHOLE_BIN="pihole_exporter-linux-${ARCH_PIHOLE}"
if [ "$ARCH_PIHOLE" == "armv7" ]; then PIHOLE_BIN="pihole_exporter-linux-arm"; fi
if [ "$ARCH_PIHOLE" == "arm64" ]; then PIHOLE_BIN="pihole_exporter-linux-arm64"; fi
smart_download "Pi-hole Exporter" "https://github.com/eko/pihole-exporter/releases/download/v${PIHOLE_EXP_VER}/${PIHOLE_BIN}" "$BIN_DIR/pihole-exporter"

# Unbound Exporter
smart_download "Unbound Exporter" "https://github.com/letsencrypt/unbound_exporter/releases/download/v${UNBOUND_EXP_VER}/unbound_exporter" "$BIN_DIR/unbound_exporter"

echo -e "${GREEN}--- Criando/Atualizando Configurações ---${NC}"

# Config Loki
if [ ! -f "$CONF_DIR/loki-config.yaml" ]; then
sudo cat <<EOF > $CONF_DIR/loki-config.yaml
auth_enabled: false
server:
  http_listen_port: 3100
common:
  path_prefix: /tmp/loki
  storage:
    filesystem:
      chunks_directory: /tmp/loki/chunks
      rules_directory: /tmp/loki/rules
  replication_factor: 1
  ring:
    instance_addr: 127.0.0.1
    kvstore:
      store: inmemory
schema_config:
  configs:
    - from: 2020-10-24
      store: tsdb
      object_store: filesystem
      schema: v13
      index:
        prefix: index_
        period: 24h
EOF
fi

# Config Promtail
if [ ! -f "$CONF_DIR/promtail-config.yaml" ]; then
sudo cat <<EOF > $CONF_DIR/promtail-config.yaml
server:
  http_listen_port: 9080
clients:
  - url: http://localhost:3100/loki/api/v1/push
scrape_configs:
- job_name: system
  static_configs:
  - targets: [localhost]
    labels:
      job: varlogs
      __path__: /var/log/*log
- job_name: pihole
  static_configs:
  - targets: [localhost]
    labels:
      job: pihole
      __path__: /var/log/pihole/pihole.log
EOF
fi

echo -e "${GREEN}--- Configurando Serviços Systemd ---${NC}"

create_service() {
    local name=$1
    local exec=$2
    if [ ! -f "/etc/systemd/system/${name}.service" ]; then
        sudo cat <<EOF > /etc/systemd/system/${name}.service
[Unit]
Description=${name} Service
After=network.target

[Service]
Type=simple
ExecStart=${exec}
Restart=always

[Install]
WantedBy=multi-user.target
EOF
        sudo systemctl enable --now ${name}
    else
        echo -e "${GREEN}[OK] Serviço ${name} já existe.${NC}"
        sudo systemctl start ${name}
    fi
}

create_service "loki" "$BIN_DIR/loki -config.file=$CONF_DIR/loki-config.yaml"
create_service "promtail" "$BIN_DIR/promtail -config.file=$CONF_DIR/promtail-config.yaml"
create_service "redis_exporter" "$BIN_DIR/redis_exporter -redis.addr localhost:6379"
create_service "pihole_exporter" "$BIN_DIR/pihole-exporter -pihole_url http://localhost:8489"
create_service "unbound_exporter" "$BIN_DIR/unbound_exporter"

sudo systemctl daemon-reload

echo -e "${BLUE}=== Processo Concluído! ===${NC}"
echo -e "Verifique o status com: sudo systemctl status loki promtail redis_exporter pihole_exporter unbound_exporter"

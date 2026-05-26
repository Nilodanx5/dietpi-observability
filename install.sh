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

# Versões (ajustadas para as mais estáveis/recentes)
LOKI_VER="3.0.0"
REDIS_EXP_VER="1.61.0"
PIHOLE_EXP_VER="1.2.0"
UNBOUND_EXP_VER="0.4.6"

# Diretórios
BIN_DIR="/usr/local/bin"
CONF_DIR="/etc/observability"
sudo mkdir -p $CONF_DIR

echo -e "${GREEN}--- Instalando Loki e Promtail ---${NC}"
# Download Loki
wget -q "https://github.com/grafana/loki/releases/download/v${LOKI_VER}/loki-linux-${ARCH_LOKI}.zip"
unzip -o "loki-linux-${ARCH_LOKI}.zip" && sudo mv "loki-linux-${ARCH_LOKI}" $BIN_DIR/loki
rm "loki-linux-${ARCH_LOKI}.zip"

# Download Promtail
wget -q "https://github.com/grafana/loki/releases/download/v${LOKI_VER}/promtail-linux-${ARCH_LOKI}.zip"
unzip -o "promtail-linux-${ARCH_LOKI}.zip" && sudo mv "promtail-linux-${ARCH_LOKI}" $BIN_DIR/promtail
rm "promtail-linux-${ARCH_LOKI}.zip"

echo -e "${GREEN}--- Instalando Exporters ---${NC}"
# Redis Exporter (para Valkey)
wget -q "https://github.com/oliver006/redis_exporter/releases/download/v${REDIS_EXP_VER}/redis_exporter-v${REDIS_EXP_VER}.linux-${ARCH_REDIS}.tar.gz"
tar -xzf "redis_exporter-v${REDIS_EXP_VER}.linux-${ARCH_REDIS}.tar.gz"
sudo mv "redis_exporter-v${REDIS_EXP_VER}.linux-${ARCH_REDIS}/redis_exporter" $BIN_DIR/
rm -rf "redis_exporter-v${REDIS_EXP_VER}.linux-${ARCH_REDIS}"*

# Pi-hole Exporter (Nomes corrigidos: pihole_exporter-linux-arm ou pihole_exporter-linux-amd64)
PIHOLE_BIN="pihole_exporter-linux-${ARCH_PIHOLE}"
# Ajuste para arquitetura ARM no Pi-hole Exporter
if [ "$ARCH_PIHOLE" == "armv7" ]; then PIHOLE_BIN="pihole_exporter-linux-arm"; fi
if [ "$ARCH_PIHOLE" == "arm64" ]; then PIHOLE_BIN="pihole_exporter-linux-arm64"; fi

wget -q "https://github.com/eko/pihole-exporter/releases/download/v${PIHOLE_EXP_VER}/${PIHOLE_BIN}" -O pihole-exporter
chmod +x pihole-exporter && sudo mv pihole-exporter $BIN_DIR/pihole-exporter

# Unbound Exporter (O Unbound Exporter geralmente requer compilação ou binário específico, vamos tentar o binário padrão)
wget -q "https://github.com/letsencrypt/unbound_exporter/releases/download/v${UNBOUND_EXP_VER}/unbound_exporter" -O unbound_exporter || echo "Falha ao baixar Unbound Exporter binário"
if [ -f unbound_exporter ]; then
    chmod +x unbound_exporter && sudo mv unbound_exporter $BIN_DIR/unbound_exporter
fi

echo -e "${GREEN}--- Criando Configurações ---${NC}"

# Config Loki
cat <<EOF > $CONF_DIR/loki-config.yaml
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

# Config Promtail
cat <<EOF > $CONF_DIR/promtail-config.yaml
server:
  http_listen_port: 9080
  grpc_listen_port: 0
positions:
  filename: /tmp/positions.yaml
clients:
  - url: http://localhost:3100/loki/api/v1/push
scrape_configs:
- job_name: system
  static_configs:
  - targets:
      - localhost
    labels:
      job: varlogs
      __path__: /var/log/*log
- job_name: pihole
  static_configs:
  - targets:
      - localhost
    labels:
      job: pihole
      __path__: /var/log/pihole/pihole.log
EOF

echo -e "${GREEN}--- Criando Serviços Systemd ---${NC}"

# Função para criar service
create_service() {
    local name=$1
    local exec=$2
    cat <<EOF > /etc/systemd/system/${name}.service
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
}

create_service "loki" "$BIN_DIR/loki -config.file=$CONF_DIR/loki-config.yaml"
create_service "promtail" "$BIN_DIR/promtail -config.file=$CONF_DIR/promtail-config.yaml"
create_service "redis_exporter" "$BIN_DIR/redis_exporter -redis.addr localhost:6379"
create_service "pihole_exporter" "$BIN_DIR/pihole-exporter -pihole_url http://localhost:8489"
create_service "unbound_exporter" "$BIN_DIR/unbound_exporter"

# Recarregar systemd
systemctl daemon-reload

echo -e "${BLUE}=== Instalação Concluída! ===${NC}"
echo -e "Para iniciar os serviços, rode:"
echo -e "sudo systemctl enable --now loki promtail redis_exporter pihole_exporter unbound_exporter"
echo -e "\nNão esqueça de adicionar os targets no seu prometheus.yml!"

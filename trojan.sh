#!/bin/bash

# 定义颜色
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# 工作目录
WORK_DIR="/opt/trojan-custom"
CONFIG_FILE="$WORK_DIR/config/config.json"
COMPOSE_FILE="$WORK_DIR/docker-compose.yml"

# 检查是否为 Root
if [ "$(id -u)" != "0" ]; then
   echo -e "${RED}错误: 必须使用 root 用户运行此脚本${NC}"
   exit 1
fi

echo -e "${BLUE}================================================${NC}"
echo -e "${BLUE}    Trojan-Go Docker 安装脚本 (自定义数据库版)    ${NC}"
echo -e "${BLUE}================================================${NC}"

# 1. 环境检查与 Docker 安装
install_docker() {
    if ! command -v docker &> /dev/null; then
        echo -e "${YELLOW}正在安装 Docker...${NC}"
        curl -fsSL https://get.docker.com | bash
        systemctl enable docker
        systemctl start docker
    fi

    if ! command -v docker-compose &> /dev/null; then
        echo -e "${YELLOW}正在安装 Docker Compose...${NC}"
        curl -L "https://github.com/docker/compose/releases/latest/download/docker-compose-$(uname -s)-$(uname -m)" -o /usr/local/bin/docker-compose
        chmod +x /usr/local/bin/docker-compose
    fi
}

# 2. 获取域名
get_domain_info() {
    read -p "请输入你的域名 (例如: example.com): " DOMAIN
    if [ -z "$DOMAIN" ]; then
        echo -e "${RED}域名不能为空${NC}"
        exit 1
    fi
}

# 3. 选择证书模式
get_cert_info() {
    echo -e "\n${GREEN}请选择证书来源:${NC}"
    echo "1. 自动申请证书 (使用 acme.sh，需保证 80 端口开放)"
    echo "2. 使用已有证书路径"
    read -p "请输入选择 (默认1): " CERT_CHOICE
    CERT_CHOICE=${CERT_CHOICE:-1}

    if [ "$CERT_CHOICE" == "1" ]; then
        CERT_MODE="auto"
        CERT_PATH="/ssl/$DOMAIN.crt"
        KEY_PATH="/ssl/$DOMAIN.key"
    else
        CERT_MODE="manual"
        read -p "请输入 CRT 证书绝对路径: " LOCAL_CRT_PATH
        read -p "请输入 KEY 密钥绝对路径: " LOCAL_KEY_PATH
        CERT_PATH="/ssl/fullchain.crt"
        KEY_PATH="/ssl/private.key"
    fi
}

# 4. 选择数据库模式 (核心逻辑)
get_db_info() {
    echo -e "\n${GREEN}请选择数据库连接方式:${NC}"
    echo "1. 自动安装 Docker版 MySQL (默认)"
    echo "2. 连接外部/现有数据库"
    read -p "请输入选择 (默认1): " DB_CHOICE
    DB_CHOICE=${DB_CHOICE:-1}

    if [ "$DB_CHOICE" == "1" ]; then
        # 内部数据库配置
        DB_HOST="mysql_db" # docker service name
        DB_PORT=3306
        DB_USER="trojan"
        DB_PASS="trojan_pass_$(date +%s)" # 随机密码
        DB_NAME="trojan"
        USE_INTERNAL_DB=true
        echo -e "${YELLOW}已选择内置 MySQL，密码将自动生成${NC}"
    else
        # 外部数据库配置
        USE_INTERNAL_DB=false
        read -p "请输入数据库 Host (IP): " DB_HOST
        read -p "请输入数据库 Port (默认3306): " DB_PORT
        DB_PORT=${DB_PORT:-3306}
        read -p "请输入数据库用户名: " DB_USER
        read -p "请输入数据库密码: " DB_PASS
        read -p "请输入数据库库名 (DB Name): " DB_NAME
    fi
}

# 5. 生成 Trojan 配置文件 config.json
generate_trojan_config() {
    mkdir -p "$WORK_DIR/config"
    mkdir -p "$WORK_DIR/ssl"

    cat > "$CONFIG_FILE" <<EOF
{
    "run_type": "server",
    "local_addr": "0.0.0.0",
    "local_port": 443,
    "remote_addr": "127.0.0.1",
    "remote_port": 80,
    "password": [
        "your_fallback_password"
    ],
    "ssl": {
        "cert": "$CERT_PATH",
        "key": "$KEY_PATH",
        "fallback_port": 1234
    },
    "mysql": {
        "enabled": true,
        "server_addr": "$DB_HOST",
        "server_port": $DB_PORT,
        "database": "$DB_NAME",
        "username": "$DB_USER",
        "password": "$DB_PASS",
        "check_rate": 60
    }
}
EOF
}

# 6. 生成 docker-compose.yml
generate_docker_compose() {
    cat > "$COMPOSE_FILE" <<EOF
version: '3'
services:
  trojan-go:
    image: p4gefau1t/trojan-go
    container_name: trojan-go
    restart: always
    network_mode: "host"
    volumes:
      - ./config:/etc/trojan-go
      - ./ssl:/ssl
EOF

    # 如果选择自动证书，添加 acme.sh 服务
    if [ "$CERT_MODE" == "auto" ]; then
        # 这里仅为示例逻辑，实际生产中通常用 Nginx 配合 Certbot
        # 为简化脚本，这里假设你使用 standalone 模式申请
        echo "    command: /usr/bin/trojan-go -config /etc/trojan-go/config.json" >> "$COMPOSE_FILE"
    fi

    # 如果选择内置数据库，添加 MySQL 服务
    if [ "$USE_INTERNAL_DB" = true ]; then
        # 修改 trojan-go 网络模式以连接数据库容器
        # 注意：如果 trojan 用 host 模式，连接 docker 容器需要用 127.0.0.1 映射端口
        # 为了简单，我们让 mysql 也暴露端口或使用 bridge 网络

        # 重新重写 compose 头部以支持 bridge 网络 (推荐)
        cat > "$COMPOSE_FILE" <<EOF
version: '3'
services:
  trojan-go:
    image: p4gefau1t/trojan-go
    container_name: trojan-go
    restart: always
    ports:
      - "443:443"
      - "80:80"
    volumes:
      - ./config:/etc/trojan-go
      - ./ssl:/ssl
    depends_on:
      - mysql_db
    links:
      - mysql_db

  mysql_db:
    image: mariadb:10.5
    container_name: trojan_sql
    restart: always
    environment:
      MYSQL_ROOT_PASSWORD: root_${DB_PASS}
      MYSQL_DATABASE: ${DB_NAME}
      MYSQL_USER: ${DB_USER}
      MYSQL_PASSWORD: ${DB_PASS}
    volumes:
      - ./db_data:/var/lib/mysql
EOF
    else
        # 外部数据库，只需 Trojan 服务
        cat > "$COMPOSE_FILE" <<EOF
version: '3'
services:
  trojan-go:
    image: p4gefau1t/trojan-go
    container_name: trojan-go
    restart: always
    ports:
      - "443:443"
      - "80:80"
    volumes:
      - ./config:/etc/trojan-go
      - ./ssl:/ssl
EOF
    fi
}

# 7. 处理证书逻辑
handle_certificates() {
    if [ "$CERT_MODE" == "manual" ]; then
        cp "$LOCAL_CRT_PATH" "$WORK_DIR/ssl/fullchain.crt"
        cp "$LOCAL_KEY_PATH" "$WORK_DIR/ssl/private.key"
    else
        echo -e "${YELLOW}正在使用 acme.sh 申请证书...${NC}"
        # 简单安装 acme.sh 并申请证书
        curl https://get.acme.sh | sh
        ~/.acme.sh/acme.sh --register-account -m "admin@$DOMAIN"
        # 停止可能占用 80 端口的服务
        systemctl stop nginx 2>/dev/null

        ~/.acme.sh/acme.sh --issue -d "$DOMAIN" --standalone

        # 安装证书到指定目录
        ~/.acme.sh/acme.sh --install-cert -d "$DOMAIN" \
            --key-file       "$WORK_DIR/ssl/$DOMAIN.key"  \
            --fullchain-file "$WORK_DIR/ssl/$DOMAIN.crt"

        echo -e "${GREEN}证书申请完成${NC}"
    fi
}

# 8. 启动服务
start_services() {
    echo -e "${YELLOW}正在启动 Docker 容器...${NC}"
    cd "$WORK_DIR"
    docker-compose down
    docker-compose up -d

    echo -e "\n${GREEN}安装完成!${NC}"
    echo -e "配置目录: $WORK_DIR"
    echo -e "数据库模式: $([ "$USE_INTERNAL_DB" = true ] && echo "Docker内置" || echo "外部连接")"
    if [ "$USE_INTERNAL_DB" = true ]; then
        echo -e "数据库用户: $DB_USER"
        echo -e "数据库密码: $DB_PASS"
    fi
}

# --- 主程序执行 ---
install_docker
get_domain_info
get_cert_info
get_db_info

# 清理旧目录
rm -rf "$WORK_DIR"
mkdir -p "$WORK_DIR"

handle_certificates
generate_trojan_config
generate_docker_compose
start_services
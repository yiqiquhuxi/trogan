#!/bin/bash

# ================= 配置区域 =================
# 脚本工作目录
WORK_DIR="/opt/trojan-go-docker"
CONFIG_FILE="$WORK_DIR/config/config.json"
COMPOSE_FILE="$WORK_DIR/docker-compose.yml"
INIT_SQL="$WORK_DIR/db_init/init.sql"

# 颜色定义
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
BLUE='\033[0;34m'
NC='\033[0m'

# ================= 0. 权限检查 =================
if [ "$(id -u)" != "0" ]; then
   echo -e "${RED}错误：必须使用 root 用户运行此脚本！${NC}"
   exit 1
fi

echo -e "${BLUE}====================================================${NC}"
echo -e "${BLUE}    Trojan-Go Docker 全自动安装脚本 (V5 终极版)   ${NC}"
echo -e "${BLUE}====================================================${NC}"

# ================= 1. 自动清理旧环境 (防止端口/名称冲突) =================
echo -e "\n${YELLOW}[1/6] 正在清理旧的容器环境...${NC}"
# 强制删除可能存在的同名容器
docker rm -f trojan-go trojan_web trojan_db 2>/dev/null
# 尝试卸载旧的 compose 项目
if [ -d "$WORK_DIR" ]; then
    cd "$WORK_DIR"
    # 尝试两种命令卸载，忽略错误
    docker-compose down 2>/dev/null
    docker compose down 2>/dev/null
fi
# 重建目录
rm -rf "$WORK_DIR"
mkdir -p "$WORK_DIR/config" "$WORK_DIR/ssl" "$WORK_DIR/db_init" "$WORK_DIR/html"
echo -e "${GREEN}清理完成。${NC}"

# ================= 2. 用户交互配置 =================

# 2.1 域名
read -p "请输入你的域名 (例如: www.example.com): " DOMAIN
if [ -z "$DOMAIN" ]; then echo -e "${RED}域名不能为空!${NC}"; exit 1; fi

# 2.2 密码
read -p "请设置连接密码 (留空则随机生成): " TROJAN_PASS
if [ -z "$TROJAN_PASS" ]; then TROJAN_PASS=$(openssl rand -base64 12 | tr -dc 'a-zA-Z0-9'); fi

# 2.3 证书选择
echo -e "\n${YELLOW}请选择 SSL 证书来源:${NC}"
echo "1. 自动申请 (推荐, 使用 acme.sh 申请免费证书)"
echo "2. 手动指定 (如果你已有 .crt 和 .key 文件)"
read -p "请输入选择 [1-2] (默认1): " CERT_CHOICE
CERT_CHOICE=${CERT_CHOICE:-1}

if [ "$CERT_CHOICE" == "2" ]; then
    read -p "请输入 CRT/PEM 文件绝对路径: " USER_CERT_PATH
    read -p "请输入 KEY 私钥文件绝对路径: " USER_KEY_PATH
    if [ ! -f "$USER_CERT_PATH" ] || [ ! -f "$USER_KEY_PATH" ]; then
        echo -e "${RED}错误：找不到证书文件！${NC}"; exit 1
    fi
fi

# 2.4 数据库模式
echo -e "\n${YELLOW}请选择数据库模式:${NC}"
echo "1. 自动安装 Docker版 MariaDB (推荐, 自动建表)"
echo "2. 连接外部数据库 (高级用户)"
read -p "请输入选择 [1-2] (默认1): " DB_MODE
DB_MODE=${DB_MODE:-1}

# 数据库变量初始化
if [ "$DB_MODE" == "2" ]; then
    read -p "数据库 Host (IP): " DB_HOST
    read -p "数据库 Port (默认3306): " DB_PORT
    DB_PORT=${DB_PORT:-3306}
    read -p "数据库用户名: " DB_USER
    read -p "数据库密码: " DB_PASS
    read -p "数据库名: " DB_NAME
else
    # 内部数据库预设值 (容器互联使用服务名作为Host)
    DB_HOST="mysql_host"
    DB_PORT=3306
    DB_USER="root"
    DB_PASS=$(openssl rand -base64 12 | tr -dc 'a-zA-Z0-9')
    DB_NAME="trojan"
fi

# ================= 3. 环境检测与修复 =================
echo -e "\n${YELLOW}[2/6] 检测与安装系统环境...${NC}"

# 3.1 Docker 安装
if ! command -v docker &> /dev/null; then
    echo "正在安装 Docker..."
    curl -fsSL https://get.docker.com | bash
    systemctl enable docker
    systemctl start docker
fi

# 3.2 Docker Compose 智能检测 (核心修复)
COMPOSE_CMD=""
if docker compose version &> /dev/null; then
    COMPOSE_CMD="docker compose"
    echo -e "${GREEN}检测到 Docker Compose V2 (插件模式)${NC}"
elif command -v docker-compose &> /dev/null; then
    COMPOSE_CMD="docker-compose"
    echo -e "${GREEN}检测到 Docker Compose V1 (独立模式)${NC}"
else
    echo -e "${YELLOW}未检测到 Compose，正在下载二进制文件...${NC}"
    curl -L "https://github.com/docker/compose/releases/latest/download/docker-compose-$(uname -s)-$(uname -m)" -o /usr/bin/docker-compose
    chmod +x /usr/bin/docker-compose
    COMPOSE_CMD="/usr/bin/docker-compose"
fi

# ================= 4. 生成配置文件 =================
echo -e "\n${YELLOW}[3/6] 生成配置文件...${NC}"

# 4.1 伪装页面
echo "<h1>403 Forbidden</h1><p>Access Denied.</p>" > "$WORK_DIR/html/index.html"

# 4.2 数据库初始化 SQL (自动建表 + 插入用户)
if [ "$DB_MODE" == "1" ]; then
cat > "$INIT_SQL" <<EOF
CREATE DATABASE IF NOT EXISTS \`${DB_NAME}\`;
USE \`${DB_NAME}\`;
CREATE TABLE IF NOT EXISTS \`users\` (
    \`id\` INT UNSIGNED NOT NULL AUTO_INCREMENT,
    \`password\` CHAR(64) NOT NULL,
    \`quota\` BIGINT DEFAULT 0,
    \`download\` BIGINT DEFAULT 0,
    \`upload\` BIGINT DEFAULT 0,
    \`created_at\` DATETIME DEFAULT CURRENT_TIMESTAMP,
    \`updated_at\` DATETIME DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
    PRIMARY KEY (\`id\`),
    KEY \`password\` (\`password\`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;
-- 插入密码
INSERT INTO \`users\` (\`password\`) VALUES ('${TROJAN_PASS}');
EOF
fi

# 4.3 证书处理
CERT_FILE="/ssl/server.crt"
KEY_FILE="/ssl/server.key"

if [ "$CERT_CHOICE" == "1" ]; then
    echo -e "正在处理 SSL 证书 (acme.sh)..."
    # 释放 80 端口
    if command -v nginx &> /dev/null; then systemctl stop nginx; fi
    docker rm -f trojan-go 2>/dev/null # 确保没有容器占端口

    # 安装 acme.sh
    if [ ! -f ~/.acme.sh/acme.sh ]; then curl https://get.acme.sh | sh; fi

    ~/.acme.sh/acme.sh --register-account -m "admin@${DOMAIN}"

    # 申请证书 (如果已存在则跳过申请，直接安装)
    if [ ! -f ~/.acme.sh/${DOMAIN}_ecc/${DOMAIN}.cer ]; then
        ~/.acme.sh/acme.sh --issue -d "${DOMAIN}" --standalone --force
    fi

    # 安装证书到脚本目录
    ~/.acme.sh/acme.sh --install-cert -d "${DOMAIN}" \
        --key-file       "$WORK_DIR/ssl/server.key"  \
        --fullchain-file "$WORK_DIR/ssl/server.crt"

    if [ ! -f "$WORK_DIR/ssl/server.key" ]; then
        echo -e "${RED}致命错误：证书申请失败！请检查域名解析或 80 端口开放情况。${NC}"; exit 1
    fi
elif [ "$CERT_CHOICE" == "2" ]; then
    cp "$USER_CERT_PATH" "$WORK_DIR/ssl/server.crt"
    cp "$USER_KEY_PATH" "$WORK_DIR/ssl/server.key"
fi

# 4.4 生成 Trojan Config (注意 remote_addr 指向 Nginx 容器名)
cat > "$CONFIG_FILE" <<EOF
{
    "run_type": "server",
    "local_addr": "0.0.0.0",
    "local_port": 443,
    "remote_addr": "trojan_web",
    "remote_port": 80,
    "password": [],
    "ssl": {
        "cert": "$CERT_FILE",
        "key": "$KEY_FILE",
        "sni": "$DOMAIN",
        "fallback_port": 80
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

# ================= 5. 生成 Docker Compose (网络修复版) =================
# 核心修复：不指定 network_mode，让它们都在 default 网络中，用服务名互连
echo -e "\n${YELLOW}[4/6] 生成 Docker Compose 文件...${NC}"

cat > "$COMPOSE_FILE" <<EOF
version: '3'
services:
  # 1. Trojan 主程序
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
      - trojan_web
EOF

# 如果选择内置数据库，加入数据库服务
if [ "$DB_MODE" == "1" ]; then
    # 添加 depends_on 依赖
    sed -i '/depends_on:/a\      - mysql_host' "$COMPOSE_FILE"

    cat >> "$COMPOSE_FILE" <<EOF

  # 2. 数据库服务
  mysql_host:
    image: mariadb:10.5
    container_name: trojan_db
    restart: always
    environment:
      MYSQL_ROOT_PASSWORD: ${DB_PASS}
      MYSQL_DATABASE: ${DB_NAME}
    volumes:
      - ./db_init:/docker-entrypoint-initdb.d
      - trojan_db_data:/var/lib/mysql
EOF
fi

# 加入 Nginx 服务
cat >> "$COMPOSE_FILE" <<EOF

  # 3. 伪装 Web 服务
  trojan_web:
    image: nginx:alpine
    container_name: trojan_web
    restart: always
    volumes:
      - ./html:/usr/share/nginx/html

volumes:
  trojan_db_data:
EOF

# ================= 6. 启动与验证 =================
echo -e "\n${YELLOW}[5/6] 正在启动服务...${NC}"
cd "$WORK_DIR"

# 使用动态获取的命令启动
$COMPOSE_CMD up -d

if [ $? -ne 0 ]; then
    echo -e "${RED}启动失败！请检查上方错误信息。${NC}"
    exit 1
fi

echo -e "${YELLOW}正在初始化数据库 (等待 10 秒)...${NC}"
sleep 10

# 验证
RUNNING=$(docker ps | grep trojan | wc -l)
if [ "$RUNNING" -lt 2 ]; then
    echo -e "${RED}错误：部分容器未启动。请运行 'docker ps -a' 查看。${NC}"
    $COMPOSE_CMD logs
    exit 1
fi

echo -e "\n${BLUE}====================================================${NC}"
echo -e "${GREEN}   安装成功！Enjoy it.   ${NC}"
echo -e "${BLUE}====================================================${NC}"
echo -e "1. 伪装验证: https://${DOMAIN}"
echo -e "   (应显示 403 Forbidden 或 Nginx 欢迎页)"
echo -e ""
echo -e "2. 分享链接 (直接复制):"
echo -e "   ${YELLOW}trojan://${TROJAN_PASS}@${DOMAIN}:443?security=tls&sni=${DOMAIN}&type=tcp&headerType=none#${DOMAIN}${NC}"
echo -e ""
echo -e "3. 常用命令:"
echo -e "   查看日志: cd $WORK_DIR && $COMPOSE_CMD logs -f"
echo -e "   重启服务: cd $WORK_DIR && $COMPOSE_CMD restart"
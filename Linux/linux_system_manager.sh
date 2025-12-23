#!/usr/bin/env bash
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

# ========== 颜色定义 ==========
RED='\033[1;31m'
GREEN='\033[1;32m'
YELLOW='\033[1;33m'
BLUE='\033[1;34m'
MAGENTA='\033[1;35m'
CYAN='\033[1;36m'
WHITE='\033[1;37m'
GRAY='\033[0;90m'
NC='\033[0m' # No Color
BOLD='\033[1m'

# ========== 日志函数 ==========
log() { echo -e "${GREEN}[✓]${NC} $*"; }
warn() { echo -e "${YELLOW}[⚠]${NC} $*"; }
error() { echo -e "${RED}[✗]${NC} $*"; }
info() { echo -e "${CYAN}[ℹ]${NC} $*"; }
section() { echo -e "\n${BOLD}${BLUE}▼ $*${NC}"; }

# ========== 菜单美化辅助 ==========
FRAME_WIDTH=72
INNER_WIDTH=$((FRAME_WIDTH - 2))

draw_horizontal_line() {
  local color="$1" left="$2" right="$3"
  echo -ne "${color}${left}"
  printf '─%.0s' $(seq 1 ${FRAME_WIDTH})
  echo -e "${right}${NC}"
}

print_frame_line() {
  local text="$1"
  local color="${2:-}"
  local padded
  printf -v padded "%-*s" "${INNER_WIDTH}" "${text}"
  if [ -n "$color" ]; then
    printf "%b\n" "${WHITE}│${NC} ${color}${padded}${NC} ${WHITE}│${NC}"
  else
    printf "%b\n" "${WHITE}│${NC} ${padded} ${WHITE}│${NC}"
  fi
}

print_menu_section() {
  local color="$1" title="$2"
  shift 2
  local lines=("$@")
  draw_horizontal_line "${color}" "┌" "┐"
  print_frame_line "${title}" "${color}${BOLD}"
  draw_horizontal_line "${color}" "├" "┤"
  for line in "${lines[@]}"; do
    print_frame_line "${line}" "${color}"
  done
  draw_horizontal_line "${color}" "└" "┘"
  echo ""
}

wait_for_enter() {
  echo ""
  read -p "按回车键继续..." _
}

# ========== Banner显示 ==========
show_banner() {
  clear
  echo -e "${CYAN}"
  cat << 'EOF'
╔═══════════════════════════════════════════════════════════════╗
║                                                               ║
║   ███████╗██╗   ██╗███████╗████████╗███████╗███╗   ███╗     ║
║   ██╔════╝╚██╗ ██╔╝██╔════╝╚══██╔══╝██╔════╝████╗ ████║     ║
║   ███████╗ ╚████╔╝ ███████╗   ██║   █████╗  ██╔████╔██║     ║
║   ╚════██║  ╚██╔╝  ╚════██║   ██║   ██╔══╝  ██║╚██╔╝██║     ║
║   ███████║   ██║   ███████║   ██║   ███████╗██║ ╚═╝ ██║     ║
║   ╚══════╝   ╚═╝   ╚══════╝   ╚═╝   ╚══════╝╚═╝     ╚═╝     ║
║                                                               ║
║            Linux 系统一键管理工具箱 v2.2                      ║
║                                                               ║
╚═══════════════════════════════════════════════════════════════╝
EOF
  echo -e "${NC}"
  echo -e "${GRAY}系统信息: $(uname -sr) | 主机: $(hostname)${NC}"
  echo -e "${GRAY}当前时间: $(date '+%Y-%m-%d %H:%M:%S')${NC}"
  echo ""
}

# ========== 权限检查 ==========
if [ "$EUID" -ne 0 ]; then
  error "请以 root 身份运行此脚本"
  echo -e "${YELLOW}使用方法: ${WHITE}sudo bash $0${NC}"
  exit 1
fi

# ========== 核心功能函数 ==========

enable_root_login() {
  section "配置 Root 登录"
  
  if [ -z "${ROOT_PW:-}" ]; then
    echo -e "${CYAN}请输入配置信息：${NC}"
    echo -n "Root 密码: "
    read -s ROOT_PW
    echo ""
    echo -n "SSH 公钥: "
    read PUBKEY
    echo ""
  fi

  log "设置 root 密码"
  echo "root:${ROOT_PW}" | chpasswd
  passwd -u root 2>/dev/null || true

  log "配置 SSH 允许 root 登录"
  SSHD_CONF=/etc/ssh/sshd_config
  cp -a $SSHD_CONF{,.bak.$(date +%s)}

  sed -ri 's/^#?\s*PermitRootLogin.*/PermitRootLogin yes/' "$SSHD_CONF" || echo "PermitRootLogin yes" >> "$SSHD_CONF"
  sed -ri 's/^#?\s*PasswordAuthentication.*/PasswordAuthentication yes/' "$SSHD_CONF" || echo "PasswordAuthentication yes" >> "$SSHD_CONF"
  sed -ri 's/^#?\s*ChallengeResponseAuthentication.*/ChallengeResponseAuthentication no/' "$SSHD_CONF" || echo "ChallengeResponseAuthentication no" >> "$SSHD_CONF"

  log "添加 root 公钥"
  mkdir -p /root/.ssh
  chmod 700 /root/.ssh
  touch /root/.ssh/authorized_keys
  chmod 600 /root/.ssh/authorized_keys
  if ! grep -Fxq "$PUBKEY" /root/.ssh/authorized_keys; then
    echo "$PUBKEY" >> /root/.ssh/authorized_keys
    log "已写入公钥"
  fi
  
  systemctl restart ssh || systemctl restart sshd
  log "SSH 服务已重启"
  wait_for_enter
}

fix_python_link() {
  section "修复 Python 链接"
  
  if command -v python >/dev/null; then
    log "Python 链接已存在: $(python --version)"
  else
    log "创建 python -> python3 符号链接"
    ln -sf /usr/bin/python3 /usr/bin/python
    log "链接创建成功: $(python --version)"
  fi
  wait_for_enter
}

install_fail2ban() {
  section "安装并配置 Fail2ban"

  local sshd_conf="/etc/ssh/sshd_config"
  local ssh_port=""

  log "检测当前 SSH 端口"
  if command -v sshd >/dev/null 2>&1; then
    ssh_port=$(sshd -T 2>/dev/null | awk '/^port / {print $2; exit}' || true)
  fi
  if [ -z "${ssh_port:-}" ] && [ -f "$sshd_conf" ]; then
    ssh_port=$(grep -Ei '^[[:space:]]*Port[[:space:]]+[0-9]+' "$sshd_conf" | tail -n1 | awk '{print $2}' || true)
  fi
  if [ -z "${ssh_port:-}" ]; then
    ssh_port=22
  fi
  log "SSH 端口为: ${ssh_port}"

  if ! command -v fail2ban-client >/dev/null 2>&1; then
    log "安装 Fail2ban"
    apt-get update -y || true
    apt-get install -y fail2ban
  else
    log "Fail2ban 已安装，执行重新配置"
  fi

  local jail_dir="/etc/fail2ban"
  local jail_local="${jail_dir}/jail.local"
  mkdir -p "$jail_dir"

  if [ -f "$jail_local" ]; then
    cp -a "$jail_local" "${jail_local}.bak.$(date +%s)"
    info "已备份原有 jail.local"
  fi

  cat > "$jail_local" <<EOF
[DEFAULT]
ignoreip = 127.0.0.1/8 ::1
bantime  = 3600
findtime = 600
maxretry = 5

[sshd]
enabled  = true
port     = ${ssh_port}
logpath  = /var/log/auth.log
backend  = systemd
EOF

  log "Fail2ban 配置已更新"
  systemctl enable fail2ban --now
  systemctl restart fail2ban

  if fail2ban-client status sshd >/dev/null 2>&1; then
    log "sshd 监控已启用"
    fail2ban-client status sshd | head -n 6 || true
  else
    warn "未能获取 sshd 监控状态，请手动检查 fail2ban 日志"
  fi
  wait_for_enter
}

install_docker() {
  section "安装 Docker 与 Docker Compose"
  
  if command -v docker >/dev/null 2>&1; then
    log "Docker 已安装: $(docker --version)"
    return
  fi
  
  log "更新软件源"
  apt-get update -y || true
  apt-get install -y ca-certificates curl gnupg lsb-release apt-transport-https
  
  log "添加 Docker GPG 密钥"
  mkdir -p /etc/apt/keyrings
  curl -fsSL https://download.docker.com/linux/ubuntu/gpg | gpg --dearmor -o /etc/apt/keyrings/docker.gpg

  OS=$(lsb_release -si)
  log "检测到操作系统: $OS"
  
  if [ "$OS" = "Debian" ]; then
    echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/debian $(lsb_release -cs) stable" | tee /etc/apt/sources.list.d/docker.list > /dev/null
  elif [ "$OS" = "Ubuntu" ]; then
    echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/ubuntu $(lsb_release -cs) stable" | tee /etc/apt/sources.list.d/docker.list > /dev/null
  else
    warn "不支持的操作系统，使用 Ubuntu 源"
    echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/ubuntu $(lsb_release -cs) stable" | tee /etc/apt/sources.list.d/docker.list > /dev/null
  fi

  log "安装 Docker 相关组件"
  apt-get update -y || true
  apt-get install -y docker-ce docker-ce-cli containerd.io docker-compose-plugin

  systemctl enable docker --now
  usermod -aG docker ubuntu 2>/dev/null || true
  
  log "Docker 安装完成"
  docker --version
  docker compose version || docker-compose version || true
  wait_for_enter
}

install_nodejs() {
  section "安装 Node.js 开发环境"
  
  if command -v node >/dev/null 2>&1 && command -v npm >/dev/null 2>&1 && command -v yarn >/dev/null 2>&1; then
    log "Node.js 已安装"
    log "Node: $(node -v) | npm: $(npm -v) | yarn: $(yarn -v)"
    
    if ! command -v pm2 >/dev/null 2>&1; then
       log "检测到缺少 PM2，正在安装..."
       npm install -g pm2
       log "PM2 安装完成: $(pm2 -v)"
    else
       log "PM2: $(pm2 -v)"
    fi
    return
  fi
  
  log "安装 NVM (Node Version Manager)"
  export NVM_DIR="$HOME/.nvm"
  if [ ! -d "$NVM_DIR" ]; then
    curl -o- https://raw.githubusercontent.com/nvm-sh/nvm/v0.40.3/install.sh | bash
    . "$NVM_DIR/nvm.sh"
  fi

  . "$NVM_DIR/nvm.sh"
  log "安装 Node.js v22"
  nvm install 22
  nvm use 22
  nvm alias default 22
  
  log "安装 Yarn 包管理器"
  npm install -g yarn

  log "安装 PM2 进程管理器"
  npm install -g pm2
  
  # 配置环境变量
  if ! grep -q 'NVM_DIR' ~/.bashrc; then
    echo 'export NVM_DIR="$HOME/.nvm"' >> ~/.bashrc
    echo '[ -s "$NVM_DIR/nvm.sh" ] && \. "$NVM_DIR/nvm.sh"' >> ~/.bashrc
    echo '[ -s "$NVM_DIR/bash_completion" ] && \. "$NVM_DIR/bash_completion"' >> ~/.bashrc
  fi

  export NVM_DIR="$HOME/.nvm"
  [ -s "$NVM_DIR/nvm.sh" ] && \. "$NVM_DIR/nvm.sh"
  nvm use 22

  log "安装完成"
  log "Node.js: $(node -v) | npm: $(npm -v) | yarn: $(yarn -v)"
  log "PM2: $(pm2 -v)"
  wait_for_enter
}

expand_disk() {
  section "扩展磁盘空间"
  
  log "检查磁盘当前状态"
  df -h / | tail -1
  
  if command -v cloud-init >/dev/null; then
    log "执行 cloud-init 自动扩容"
    cloud-init status --wait || true
    cloud-init clean || true
    cloud-init single --name growpart --frequency always || true
    cloud-init single --name resizefs --frequency always || true
  fi

  ROOT_DEV=$(df / | tail -1 | awk '{print $1}')
  log "根分区设备: $ROOT_DEV"
  
  if [[ "$ROOT_DEV" == /dev/mapper/* ]]; then
    log "检测到 LVM 配置，执行 LVM 扩容"
    LV_DEV="$ROOT_DEV"
    VG_NAME=$(lvs --noheadings -o vg_name "$LV_DEV" | xargs)
    PV_DEV=$(pvs --noheadings -o pv_name --select "vg_name=$VG_NAME" | xargs | head -n1)
    PART=$(lsblk -no pkname "$PV_DEV" | head -n1)
    PART_NUM=$(echo "$PV_DEV" | grep -o '[0-9]*$')

    if command -v growpart >/dev/null && [[ -n "$PART" && -n "$PART_NUM" ]]; then
      growpart "/dev/$PART" "$PART_NUM" || true
      pvresize "$PV_DEV" || true
      lvextend -l +100%FREE "$LV_DEV" || true
      resize2fs "$LV_DEV" || true
    fi
  elif [[ "$ROOT_DEV" == /dev/* ]]; then
    log "执行标准分区扩容"
    PART=$(lsblk -no pkname "$ROOT_DEV" | head -n1)
    if command -v growpart >/dev/null; then
      growpart "/dev/$PART" "${ROOT_DEV##*[a-z]}" || true
    fi
    resize2fs "$ROOT_DEV" || true
  fi

  log "扩容完成，当前磁盘使用情况："
  df -h /
  wait_for_enter
}

install_tools() {
  section "安装常用系统工具"
  
  TOOLS_TO_INSTALL=""
  declare -A TOOLS=(
    ["unzip"]="解压工具"
    ["netstat"]="net-tools"
    ["ip"]="iproute2"
    ["curl"]="curl"
    ["wget"]="wget"
    ["htop"]="htop"
    ["psmisc"]="psmisc"
    ["procps"]="procps"
  )

  for cmd in "${!TOOLS[@]}"; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
      TOOLS_TO_INSTALL="$TOOLS_TO_INSTALL ${TOOLS[$cmd]}"
    fi
  done

  if [ -n "$TOOLS_TO_INSTALL" ]; then
    log "安装工具:$TOOLS_TO_INSTALL"
    apt-get install -y $TOOLS_TO_INSTALL
    log "工具安装完成"
  else
    log "所有常用工具已安装"
  fi
  wait_for_enter
}

enable_bbr() {
  section "启用 BBR 网络加速"
  
  KERNEL_VERSION=$(uname -r | cut -d- -f1)
  log "当前内核版本: $KERNEL_VERSION"
  
  if ! awk -v ver="$KERNEL_VERSION" 'BEGIN { split(ver, a, "."); if (a[1] > 4 || (a[1] == 4 && a[2] >= 9)) exit 0; else exit 1 }'; then
    warn "内核版本过低 (需要 4.9+)，无法启用 BBR"
    return 1
  fi

  if sysctl net.ipv4.tcp_congestion_control | grep -q bbr; then
    log "BBR 已启用"
    return 0
  fi

  log "配置 BBR 参数"
  echo "net.core.default_qdisc=fq" >> /etc/sysctl.conf
  echo "net.ipv4.tcp_congestion_control=bbr" >> /etc/sysctl.conf
  sysctl -p

  log "BBR 启用成功"
  log "当前拥塞控制: $(sysctl net.ipv4.tcp_congestion_control | awk '{print $3}')"
  wait_for_enter
}

speed_test() {
  section "服务器网络测速"
  
  log "测试下载速度和延迟..."
  RESULT=$(curl -o /dev/null -s -w "时间:%{time_total}\n速度:%{speed_download}\n" --max-time 30 https://speed.cloudflare.com/__down?bytes=104857600 2>/dev/null)
  
  if [ -n "$RESULT" ]; then
    TIME_TOTAL=$(echo "$RESULT" | grep "时间:" | cut -d: -f2)
    SPEED_BYTES=$(echo "$RESULT" | grep "速度:" | cut -d: -f2)
    PING_MS=$(echo "scale=0; $TIME_TOTAL * 1000" | bc 2>/dev/null || echo "0")
    SPEED_MBPS=$(echo "scale=2; $SPEED_BYTES * 8 / 1000000" | bc 2>/dev/null || echo "0.00")
    
    echo -e "${GREEN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
    echo -e "${CYAN}下载速度:${NC} ${WHITE}${SPEED_MBPS} Mbps${NC}"
    echo -e "${CYAN}总时间:${NC}   ${WHITE}${PING_MS} ms${NC}"
    echo -e "${GREEN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
  else
    warn "测速失败"
  fi
  
  log "网络连通性测试"
  ping -c 3 -w 5 www.baidu.com 2>/dev/null | tail -1 | awk -F'/' '{print "  百度: " $5 "ms"}' || echo "  百度: 不可达"
  ping -c 3 -w 5 www.163.com 2>/dev/null | tail -1 | awk -F'/' '{print "  网易: " $5 "ms"}' || echo "  网易: 不可达"
  wait_for_enter
}

check_ai_sites() {
  section "AI网站可用性检测"
  
  declare -A AI_SITES=(
    ["ChatGPT"]="https://chat.openai.com/"
    ["OpenAI API"]="https://api.openai.com/v1/models"
    ["Claude"]="https://claude.ai/"
    ["Gemini"]="https://gemini.google.com/"
    ["Bing AI"]="https://www.bing.com/chat"
    ["Copilot"]="https://copilot.microsoft.com/"
  )

  echo -e "${GREEN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
  for site in "${!AI_SITES[@]}"; do
    url="${AI_SITES[$site]}"
    if curl -s --max-time 10 --head "$url" | head -n 1 | grep -qE "200|301|302|401"; then
      echo -e "${GREEN}✓${NC} ${CYAN}$site${NC}: 可用"
    else
      echo -e "${RED}✗${NC} ${CYAN}$site${NC}: 不可用"
    fi
  done
  echo -e "${GREEN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
  wait_for_enter
}

expand_swap() {
  section "扩展虚拟内存 (Swap)"
  
  CURRENT_SWAP=$(free -m | awk 'NR==3{print $2}')
  log "当前 Swap: ${CURRENT_SWAP}MB"
  
  if [ "$CURRENT_SWAP" -lt 1024 ]; then
    log "创建 2GB Swap 文件..."
    dd if=/dev/zero of=/swapfile bs=1M count=2048 status=progress
    chmod 600 /swapfile
    mkswap /swapfile
    swapon /swapfile
    
    if ! grep -q '/swapfile' /etc/fstab; then
      echo '/swapfile none swap sw 0 0' >> /etc/fstab
    fi
    
    log "Swap 扩展完成: $(free -h | awk 'NR==3{print $2}')"
  else
    log "Swap 空间充足，无需扩展"
  fi
  wait_for_enter
}

check_set_timezone() {
  section "设置系统时区"
  
  CURRENT_TZ=$(timedatectl show --property=Timezone --value)
  log "当前时区: $CURRENT_TZ"
  
  if [ "$CURRENT_TZ" != "Asia/Shanghai" ]; then
    timedatectl set-timezone Asia/Shanghai
    log "时区已设置为 Asia/Shanghai"
  else
    log "时区配置正确"
  fi
  echo ""
  read -p "按回车键继续..."
}

change_ssh_port() {
  section "修改 SSH 端口"
  
  local sshd_conf="/etc/ssh/sshd_config"
  
  # 检测当前 SSH 端口
  log "检测当前 SSH 端口"
  local current_port=""
  if command -v sshd > /dev/null 2>&1; then
    current_port=$(sshd -T 2>/dev/null | awk '/^port / {print $2; exit}' || true)
  fi
  if [ -z "${current_port:-}" ] && [ -f "$sshd_conf" ]; then
    current_port=$(grep -Ei '^[[:space:]]*Port[[:space:]]+[0-9]+' "$sshd_conf" | tail -n1 | awk '{print $2}' || true)
  fi
  if [ -z "${current_port:-}" ]; then
    current_port=22
  fi
  
  info "当前 SSH 端口: ${current_port}"
  echo ""
  
  # 生成随机5位数端口的函数
  generate_random_port() {
    # 生成 10000-65535 范围内的随机端口
    echo $((RANDOM % 55536 + 10000))
  }
  
  # 获取新端口号
  local new_port=""
  echo -e "${CYAN}请选择操作:${NC}"
  echo -e "  ${WHITE}1)${NC} 自动生成随机5位数端口 ${GREEN}[推荐]${NC}"
  echo -e "  ${WHITE}2)${NC} 手动输入端口号"
  echo -e "  ${WHITE}0)${NC} 取消操作"
  echo ""
  echo -ne "${CYAN}请选择 [0-2]: ${NC}"
  read port_choice
  
  case $port_choice in
    1)
      # 自动生成随机端口，确保不被占用
      while true; do
        new_port=$(generate_random_port)
        if command -v netstat > /dev/null 2>&1; then
          if ! netstat -tuln | grep -q ":${new_port} "; then
            break
          fi
        elif command -v ss > /dev/null 2>&1; then
          if ! ss -tuln | grep -q ":${new_port} "; then
            break
          fi
        else
          break
        fi
      done
      log "已生成随机端口: ${new_port}"
      ;;
    2)
      while true; do
        echo -ne "${CYAN}请输入新的 SSH 端口号 (10000-65535): ${NC}"
        read new_port
        
        if [ -z "$new_port" ]; then
          warn "端口号不能为空"
          continue
        fi
        
        if ! [[ "$new_port" =~ ^[0-9]+$ ]]; then
          error "端口号必须是数字"
          continue
        fi
        
        if [ "$new_port" -lt 10000 ] || [ "$new_port" -gt 65535 ]; then
          error "端口号必须在 10000-65535 之间（5位数）"
          continue
        fi
        
        break
      done
      ;;
    0|"")
      warn "操作已取消"
      wait_for_enter
      return 0
      ;;
    *)
      warn "无效选择，操作已取消"
      wait_for_enter
      return 0
      ;;
  esac
    
  # 验证端口是否与当前相同
  if [ "$new_port" -eq "$current_port" ]; then
    warn "新端口与当前端口相同,无需修改"
    wait_for_enter
    return 0
  fi
  
  # 检查端口是否被占用
  if command -v netstat > /dev/null 2>&1; then
    if netstat -tuln | grep -q ":${new_port} "; then
      error "端口 ${new_port} 已被占用"
      wait_for_enter
      return 1
    fi
  fi
  
  # 确认修改
  echo ""
  warn "即将修改 SSH 端口: ${current_port} -> ${new_port}"
  warn "请确保防火墙已开放新端口,否则可能无法连接!"
  echo -ne "${YELLOW}确认修改? 请输入 y 确认，其他任意键取消: ${NC}"
  read confirm
  
  if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
    warn "操作已取消"
    wait_for_enter
    return 0
  fi
  
  # 备份配置文件
  log "备份 SSH 配置文件"
  cp -a "$sshd_conf" "${sshd_conf}.bak.$(date +%s)"
  
  # 修改端口配置
  log "修改 SSH 端口配置"
  # 1. 尝试替换现有的 Port 或 #Port 配置
  # -i: 直接修改文件
  # s/.../.../g: 替换
  # ^[[:space:]]*: 开头可能有空格
  # #?: 可能有注释符号 #
  # Port[[:space:]]+: Port 关键字后跟空格
  # [0-9]+: 端口号
  # .*: 该行后续内容
  sed -i -E "s/^[[:space:]]*#?Port[[:space:]]+[0-9]+.*/Port ${new_port}/g" "$sshd_conf"
  
  # 2. 检查文件中是否已经包含新的端口配置
  if ! grep -qE "^[[:space:]]*Port[[:space:]]+${new_port}" "$sshd_conf"; then
    log "未找到现有配置项，添加新端口配置"
    echo "Port ${new_port}" >> "$sshd_conf"
  fi
  
  # 测试配置文件
  log "测试 SSH 配置文件"
  if ! sshd -t 2>/dev/null; then
    error "SSH 配置文件测试失败，正在恢复备份"
    cp -a "${sshd_conf}.bak.$(date +%s)" "$sshd_conf"
    wait_for_enter
    return 1
  fi
  
  # 配置防火墙规则
  log "配置防火墙规则"
  if command -v ufw > /dev/null 2>&1 && ufw status | grep -q "Status: active"; then
    ufw allow "${new_port}/tcp" comment 'SSH' > /dev/null 2>&1 || true
    log "UFW 防火墙规则已添加"
  fi
  
  if command -v firewall-cmd > /dev/null 2>&1 && systemctl is-active firewalld > /dev/null 2>&1; then
    firewall-cmd --permanent --add-port="${new_port}/tcp" > /dev/null 2>&1 || true
    firewall-cmd --reload > /dev/null 2>&1 || true
    log "Firewalld 防火墙规则已添加"
  fi
  
  # 重启 SSH 服务
  log "重启 SSH 服务"
  if systemctl restart ssh 2>/dev/null || systemctl restart sshd 2>/dev/null; then
    log "SSH 服务重启成功"
  else
    error "SSH 服务重启失败！"
    warn "可能是 SELinux 拦截或端口冲突。"
    warn "正在尝试恢复旧配置文件..."
    cp -a "${sshd_conf}.bak.$(date +%s)" "$sshd_conf"
    systemctl restart ssh 2>/dev/null || systemctl restart sshd 2>/dev/null
    wait_for_enter
    return 1
  fi
  
  # 验证新端口
  sleep 2
  local verify_port=""
  if command -v sshd > /dev/null 2>&1; then
    verify_port=$(sshd -T 2>/dev/null | awk '/^port / {print $2; exit}' || true)
  fi
  
  if [ "$verify_port" = "$new_port" ]; then
    log "SSH 端口修改成功!"
    echo ""
    echo -e "${GREEN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
    echo -e "${CYAN}新 SSH 端口:${NC} ${WHITE}${new_port}${NC}"
    echo -e "${YELLOW}重要提示:${NC}"
    echo -e "  1. 请立即使用新端口测试 SSH 连接"
    echo -e "  2. 确认可以连接后再关闭当前会话"
    echo -e "  3. 如果无法连接,请通过控制台恢复配置"
    echo -e "${GREEN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
    
    # 更新 Fail2ban 配置(如果已安装)
    if command -v fail2ban-client > /dev/null 2>&1; then
      local jail_local="/etc/fail2ban/jail.local"
      if [ -f "$jail_local" ]; then
        log "更新 Fail2ban 配置"
        sed -i "s/^port[[:space:]]*=.*/port     = ${new_port}/" "$jail_local"
        systemctl restart fail2ban 2>/dev/null || true
      fi
    fi
  else
    error "端口修改失败,请检查配置"
  fi
  
  wait_for_enter
}

install_1panel() {
  section "安装 1Panel 管理面板"
  
  # 检查是否已安装
  if command -v 1pctl > /dev/null 2>&1; then
    log "1Panel 已安装"
    info "版本信息:"
    1pctl version 2>/dev/null || true
    echo ""
    warn "如需重新安装,请先卸载现有版本"
    echo -ne "${YELLOW}是否查看当前面板信息? (y/N): ${NC}"
    read show_info
    if [[ "$show_info" =~ ^[Yy]$ ]]; then
      1pctl user-info 2>/dev/null || true
    fi
    wait_for_enter
    return 0
  fi
  
  # 选择版本
  echo ""
  echo -e "${BOLD}${CYAN}请选择要安装的版本:${NC}"
  echo -e "  ${WHITE}1)${NC} 国际版 (International Edition)"
  echo -e "     - 适合海外服务器"
  echo -e "     - 使用 resource.1panel.pro 源"
  echo ""
  echo -e "  ${WHITE}2)${NC} 中国版 (China Edition) ${GREEN}[推荐]${NC}"
  echo -e "     - 适合中国大陆服务器"
  echo -e "     - 应用数量更丰富"
  echo -e "     - 使用 resource.fit2cloud.com 源"
  echo ""
  echo -ne "${CYAN}请选择 [1-2]: ${NC}"
  read version_choice
  
  local install_cmd=""
  local version_name=""
  
  case $version_choice in
    1)
      version_name="国际版"
      install_cmd='curl -sSL https://resource.1panel.pro/quick_start.sh -o /tmp/1panel_quick_start.sh && bash /tmp/1panel_quick_start.sh'
      ;;
    2)
      version_name="中国版"
      install_cmd='bash -c "$(curl -sSL https://resource.fit2cloud.com/1panel/package/v2/quick_start.sh)"'
      ;;
    *)
      warn "无效选择,操作已取消"
      wait_for_enter
      return 0
      ;;
  esac
  
  # 确认安装
  echo ""
  info "即将安装 1Panel ${version_name}"
  echo -e "${YELLOW}安装说明:${NC}"
  echo -e "  1. 安装过程中需要选择安装目录和端口"
  echo -e "  2. 建议使用默认配置(直接回车)"
  echo -e "  3. 安装完成后会显示访问地址和安全入口"
  echo -e "  4. 请务必记录安全入口信息"
  echo ""
  echo -ne "${YELLOW}确认开始安装? 请输入 y 确认，其他任意键取消: ${NC}"
  read confirm
  
  if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
    warn "操作已取消"
    wait_for_enter
    return 0
  fi
  
  # 检查系统要求
  log "检查系统要求"
  
  # 检查内存
  local mem_available=$(free -m | awk 'NR==2{print $7}')
  if [ "$mem_available" -lt 1024 ]; then
    warn "可用内存不足 1GB (当前: ${mem_available}MB),可能影响安装"
    echo -ne "${YELLOW}是否继续? (y/N): ${NC}"
    read continue_install
    if [[ ! "$continue_install" =~ ^[Yy]$ ]]; then
      warn "操作已取消"
      wait_for_enter
      return 0
    fi
  fi
  
  # 开始安装
  log "开始安装 1Panel ${version_name}"
  echo ""
  echo -e "${GREEN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
  echo -e "${CYAN}安装过程中请按照提示操作${NC}"
  echo -e "${GREEN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
  echo ""
  
  # 执行安装
  eval "$install_cmd"
  
  # 检查安装结果
  echo ""
  if command -v 1pctl > /dev/null 2>&1; then
    log "1Panel 安装成功!"
    echo ""
    echo -e "${GREEN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
    echo -e "${CYAN}安装信息:${NC}"
    echo -e "${GREEN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
    
    # 显示用户信息
    1pctl user-info 2>/dev/null || true
    
    echo ""
    echo -e "${YELLOW}重要提示:${NC}"
    echo -e "  1. 请记录上方的安全入口(entrance)信息"
    echo -e "  2. 访问地址: http://服务器IP:端口/安全入口"
    echo -e "  3. 如使用云服务器,请在安全组开放对应端口"
    echo -e "  4. 使用命令 ${WHITE}1pctl user-info${NC} 可查看面板信息"
    echo -e "  5. 使用命令 ${WHITE}1pctl help${NC} 查看更多管理命令"
    echo -e "${GREEN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
  else
    error "1Panel 安装失败"
    warn "请检查网络连接或查看安装日志"
    echo ""
    echo -e "${YELLOW}常见问题:${NC}"
    echo -e "  1. Docker 安装失败: 可尝试手动安装 Docker"
    echo -e "  2. 网络问题: 检查服务器网络连接"
    echo -e "  3. 权限问题: 确保以 root 身份运行"
  fi
  
  wait_for_enter
}

install_go_env() {
  if command -v go >/dev/null 2>&1; then
    local go_version=$(go version | awk '{print $3}' | sed 's/go//')
    # 简单检查版本是否足够新 (这里假设需要 1.23+)
    # 实际比较版本号比较复杂，这里简化处理，如果已安装则假设可用，除非版本过低会导致编译失败
    log "Go 环境已安装: $go_version"
    return 0
  fi

  log "检测到未安装 Go 环境，开始安装..."
  
  # 下载 Go 1.23.4 (当前较新版本)
  local go_tar="go1.23.4.linux-amd64.tar.gz"
  local download_url="https://go.dev/dl/$go_tar"
  
  # 如果是国内环境，尝试使用镜像
  if curl -s --max-time 3 https://www.google.com >/dev/null; then
    log "使用官方源下载 Go..."
  else
    log "使用国内镜像下载 Go..."
    download_url="https://mirrors.aliyun.com/golang/$go_tar"
  fi
  
  wget -O "/tmp/$go_tar" "$download_url"
  
  log "解压安装..."
  rm -rf /usr/local/go && tar -C /usr/local -xzf "/tmp/$go_tar"
  
  # 配置环境变量
  if ! grep -q '/usr/local/go/bin' ~/.bashrc; then
    echo 'export PATH=$PATH:/usr/local/go/bin' >> ~/.bashrc
    echo 'export PATH=$PATH:$(go env GOPATH)/bin' >> ~/.bashrc
  fi
  
  export PATH=$PATH:/usr/local/go/bin
  
  if command -v go >/dev/null 2>&1; then
    log "Go 安装成功: $(go version)"
    rm -f "/tmp/$go_tar"
  else
    error "Go 安装失败"
    return 1
  fi
}

install_1panel_mcp() {
  section "安装 1Panel MCP 服务 (stdio 模式)"
  
  # 检查是否已安装
  if command -v mcp-1panel >/dev/null 2>&1; then
    warn "检测到 mcp-1panel 已安装"
    info "当前版本: $(mcp-1panel -h 2>&1 | head -1 || echo '未知')"
    echo ""
    echo -ne "${YELLOW}是否重新安装? 请输入 y 确认，其他任意键取消: ${NC}"
    read reinstall
    if [[ ! "$reinstall" =~ ^[Yy]$ ]]; then
      wait_for_enter
      return 0
    fi
  fi
  
  # 1. 检查/安装 Go 环境
  install_go_env || { error "Go 环境准备失败，无法继续"; wait_for_enter; return 1; }
  
  # 2. 检查 1Panel 是否已安装并获取信息
  local panel_url=""
  local panel_info=""
  
  if command -v 1pctl >/dev/null 2>&1; then
    log "检测到 1Panel 已安装"
    panel_info=$(1pctl user-info 2>/dev/null)
    
    if [ -n "$panel_info" ]; then
      info "1Panel 面板信息:"
      echo "$panel_info"
      echo ""
      
      # 提取端口
      local panel_port=$(echo "$panel_info" | grep -oE ':[0-9]+/' | grep -oE '[0-9]+' | head -1)
      if [ -n "$panel_port" ]; then
        panel_url="http://127.0.0.1:${panel_port}"
      fi
    fi
  else
    warn "未检测到 1Panel 安装"
    echo -ne "${YELLOW}是否先安装 1Panel? (y/N): ${NC}"
    read install_panel
    if [[ "$install_panel" =~ ^[Yy]$ ]]; then
      install_1panel
      # 重新检测
      if command -v 1pctl >/dev/null 2>&1; then
        panel_info=$(1pctl user-info 2>/dev/null)
        local panel_port=$(echo "$panel_info" | grep -oE ':[0-9]+/' | grep -oE '[0-9]+' | head -1)
        [ -n "$panel_port" ] && panel_url="http://127.0.0.1:${panel_port}"
      fi
    fi
  fi
  
  # 3. 获取配置信息
  echo ""
  echo -e "${CYAN}请配置 1Panel MCP 连接信息:${NC}"
  echo ""
  
  # 面板地址
  if [ -z "$panel_url" ]; then
    while [ -z "$panel_url" ]; do
      echo -ne "${WHITE}1Panel 访问地址 (例如 http://127.0.0.1:8080): ${NC}"
      read panel_url
    done
  else
    echo -e "${GREEN}✓ 已自动检测到面板地址: ${panel_url}${NC}"
    echo -ne "${WHITE}如需修改请输入新地址，直接回车使用检测到的地址: ${NC}"
    read input_url
    [ -n "$input_url" ] && panel_url="$input_url"
  fi
  
  # API Token
  echo ""
  echo -e "${GRAY}提示: 请在 1Panel 面板中获取 API Token${NC}"
  echo -e "${GRAY}路径: 面板设置 -> 安全 -> API 接口 -> 生成令牌${NC}"
  echo ""
  local panel_token=""
  while [ -z "$panel_token" ]; do
    echo -ne "${WHITE}1Panel API Token: ${NC}"
    read -s panel_token
    echo ""
  done
  
  # 4. 安装 MCP Server
  log "正在通过 go install 安装 mcp-1panel..."
  export PATH=$PATH:$(go env GOPATH)/bin
  
  if go install github.com/1Panel-dev/mcp-1panel@latest; then
    log "编译安装成功"
  else
    error "编译安装失败，请检查网络或 Go 环境"
    wait_for_enter
    return 1
  fi
  
  # 查找二进制文件位置
  local bin_path=$(go env GOPATH)/bin/mcp-1panel
  if [ ! -f "$bin_path" ]; then
    bin_path="$HOME/go/bin/mcp-1panel"
  fi
  
  if [ ! -f "$bin_path" ]; then
    error "未找到生成的二进制文件"
    wait_for_enter
    return 1
  fi
  
  # 移动到全局路径
  cp -f "$bin_path" /usr/local/bin/mcp-1panel
  chmod +x /usr/local/bin/mcp-1panel
  log "二进制文件已安装到: /usr/local/bin/mcp-1panel"
  
  # 5. 配置环境变量（可选，用于简化配置）
  local env_file="/etc/profile.d/1panel-mcp.sh"
  cat > "$env_file" <<EOF
# 1Panel MCP Server 环境变量
export PANEL_HOST="${panel_url}"
export PANEL_ACCESS_TOKEN="${panel_token}"
EOF
  chmod +x "$env_file"
  
  # 使环境变量立即生效
  source "$env_file"
  
  log "环境变量已配置到: $env_file"
  
  # 6. 显示配置信息
  echo ""
  log "1Panel MCP 服务安装成功!"
  echo ""
  echo -e "${GREEN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
  echo -e "${CYAN}安装模式:${NC} ${GREEN}stdio 模式${NC}"
  echo -e "${CYAN}二进制文件:${NC} /usr/local/bin/mcp-1panel"
  echo -e "${CYAN}面板地址:${NC} ${panel_url}"
  echo -e "${CYAN}环境变量:${NC} $env_file"
  echo ""
  echo -e "${YELLOW}Cursor 配置示例 (使用环境变量):${NC}"
  echo -e "${GRAY}  {${NC}"
  echo -e "${GRAY}    \"mcpServers\": {${NC}"
  echo -e "${GRAY}      \"mcp-1panel\": {${NC}"
  echo -e "${GRAY}        \"command\": \"mcp-1panel\",${NC}"
  echo -e "${GRAY}        \"env\": {${NC}"
  echo -e "${GRAY}          \"PANEL_HOST\": \"${panel_url}\",${NC}"
  echo -e "${GRAY}          \"PANEL_ACCESS_TOKEN\": \"你的Token\"${NC}"
  echo -e "${GRAY}        }${NC}"
  echo -e "${GRAY}      }${NC}"
  echo -e "${GRAY}    }${NC}"
  echo -e "${GRAY}  }${NC}"
  echo ""
  echo -e "${YELLOW}Windsurf 配置示例:${NC}"
  echo -e "${GRAY}  {${NC}"
  echo -e "${GRAY}    \"mcpServers\": {${NC}"
  echo -e "${GRAY}      \"mcp-1panel\": {${NC}"
  echo -e "${GRAY}        \"command\": \"mcp-1panel\"${NC}"
  echo -e "${GRAY}      }${NC}"
  echo -e "${GRAY}    }${NC}"
  echo -e "${GRAY}  }${NC}"
  echo -e "${GRAY}  ${NC}"
  echo -e "${GRAY}  注: Windsurf 会自动读取系统环境变量${NC}"
  echo ""
  echo -e "${YELLOW}测试命令:${NC}"
  echo -e "  ${WHITE}export PANEL_HOST=\"${panel_url}\"${NC}"
  echo -e "  ${WHITE}export PANEL_ACCESS_TOKEN=\"你的Token\"${NC}"
  echo -e "  ${WHITE}mcp-1panel${NC}"
  echo -e "${GREEN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
  
  wait_for_enter
}

# ========== 工具箱菜单 ==========

fscarmen_tools_menu() {
  while true; do
    show_banner
    echo -e "${BOLD}${MAGENTA}========================================================================${NC}"
    echo -e "${BOLD}${WHITE}                      第三方工具脚本集合                               ${NC}"
    echo -e "${BOLD}${MAGENTA}========================================================================${NC}"
    echo ""

    echo -e "${BOLD}${GREEN}[系统配置]${NC}"
    echo -e "  ${WHITE}1)${NC} root.sh - Root密码登录设置"
    echo -e "  ${WHITE}2)${NC} systemctl-py.sh - Python版systemctl"
    echo ""

    echo -e "${BOLD}${CYAN}[网络工具]${NC}"
    echo -e "  ${WHITE}3)${NC} return.sh - 测试回程路由"
    echo -e "  ${WHITE}4)${NC} check_port.sh - 端口封禁检测"
    echo -e "  ${WHITE}5)${NC} iptables - 端口转发工具"
    echo ""

    echo -e "${BOLD}${MAGENTA}[VPN代理工具]${NC}"
    echo -e "  ${WHITE}16)${NC} sba.sh - Sing-box 一键安装脚本"
    echo -e "  ${WHITE}17)${NC} argox.sh - ArgoX (Argo+Xray)"
    echo -e "  ${WHITE}18)${NC} warp.sh - Cloudflare WARP 免费VPN加速"
    echo ""

    echo -e "${BOLD}${BLUE}[Docker工具]${NC}"
    echo -e "  ${WHITE}6)${NC} docker.sh - Docker一键安装"
    echo -e "  ${WHITE}7)${NC} EU_docker_Up.sh - Docker状态恢复"
    echo -e "  ${WHITE}8)${NC} docker_port.sh - Docker端口更换"
    echo ""

    echo -e "${BOLD}${MAGENTA}[服务部署]${NC}"
    echo -e "  ${WHITE}9)${NC} caddy.sh - Caddy服务器"
    echo -e " ${WHITE}10)${NC} nezha.sh - 哪吒监控面板"
    echo -e " ${WHITE}11)${NC} 1panel.sh - 1Panel管理面板"
    echo ""

    echo -e "${BOLD}${YELLOW}[其他工具]${NC}"
    echo -e " ${WHITE}12)${NC} dd_alpine.sh - OpenVZ dd为Alpine"
    echo -e " ${WHITE}13)${NC} decode_shell.sh - Shell脚本解密"
    echo -e " ${WHITE}14)${NC} ecs.sh - 融合怪测评脚本"
    echo -e " ${WHITE}15)${NC} idx相关工具 (SSH/Docker/保活)"
    echo ""

    echo -e "${BOLD}${MAGENTA}========================================================================${NC}"
    echo -e "  ${RED}${BOLD}0)${NC} 返回主菜单"
    echo ""
    echo -ne "${CYAN}请选择 [0-18]: ${NC}"
    read choice
    
    case $choice in
      1) bash <(curl -sSL https://raw.githubusercontent.com/fscarmen/tools/main/root.sh) ;;
      2) bash <(wget -qO- https://raw.githubusercontent.com/fscarmen/tools/main/systemctl-py.sh) ;;
      3) bash <(curl -sSL https://raw.githubusercontent.com/fscarmen/tools/main/return.sh) ;;
      4) bash <(curl -sSL https://raw.githubusercontent.com/fscarmen/tools/main/check_port.sh) ;;
      5) bash <(curl -sSL http://www.arloor.com/sh/iptablesUtils/natcfg.sh) ;;
      6) bash <(wget -qO- get.docker.com) ;;
      7) bash <(curl -sSL https://raw.githubusercontent.com/fscarmen/tools/main/EU_docker_Up.sh) ;;
      8) bash <(curl -sSL https://raw.githubusercontent.com/fscarmen/tools/main/docker_port.sh) ;;
      9) bash <(wget -qO- https://raw.githubusercontent.com/fscarmen/tools/main/caddy.sh) ;;
      10) bash <(curl -fsSL https://raw.githubusercontent.com/naiba/nezha/master/script/install.sh) ;;
      11) bash -c "$(curl -sSL https://resource.fit2cloud.com/1panel/package/v2/quick_start.sh)" ;;
      12) bash <(curl -sSL https://raw.githubusercontent.com/fscarmen/tools/main/dd_alpine.sh) ;;
      13) bash <(curl -sSL https://raw.githubusercontent.com/fscarmen/tools/main/decode_shell.sh) ;;
      14) bash <(wget -qO- https://github.com/spiritLHLS/ecs/raw/main/ecs.sh) ;;
      15) idx_tools_submenu ;;
      16) bash <(wget -qO- https://raw.githubusercontent.com/fscarmen/sba/main/sba.sh) ;;
      17) bash <(wget -qO- https://raw.githubusercontent.com/fscarmen/argox/main/argox.sh) ;;
      18) bash <(wget -qO- https://gitlab.com/fscarmen/warp/-/raw/main/menu.sh) ;;
      0) return 0 ;;
      *) warn "无效选项，请重新选择"; sleep 2 ;;
    esac
  done
}

idx_tools_submenu() {
  while true; do
    show_banner
    echo -e "${BOLD}${CYAN}========================================================================${NC}"
    echo -e "${BOLD}${WHITE}                       IDX.Google 工具集                               ${NC}"
    echo -e "${BOLD}${CYAN}========================================================================${NC}"
    echo ""

    echo -e "${BOLD}${GREEN}[IDX 工具]${NC}"
    echo -e "  ${WHITE}1)${NC} idx_ssh.sh - 开启SSH"
    echo -e "  ${WHITE}2)${NC} idx_docker.sh - 安装Docker"
    echo -e "  ${WHITE}3)${NC} idx_alive.sh - 保活脚本"
    echo ""

    echo -e "${BOLD}${CYAN}========================================================================${NC}"
    echo -e "  ${RED}${BOLD}0)${NC} 返回上级菜单"
    echo ""
    echo -ne "${CYAN}请选择 [0-3]: ${NC}"
    read choice
    
    case $choice in
      1) bash <(wget -qO- https://raw.githubusercontent.com/fscarmen/tools/main/idx_ssh.sh) ;;
      2) bash <(wget -qO- https://raw.githubusercontent.com/fscarmen/tools/main/idx_docker.sh) ;;
      3) bash <(wget -qO- https://raw.githubusercontent.com/fscarmen/tools/main/idx_alive.sh) ;;
      0) return 0 ;;
      *) warn "无效选项"; sleep 2 ;;
    esac
  done
}

ai_tools_menu() {
  while true; do
    show_banner
    echo -e "${BOLD}${MAGENTA}========================================================================${NC}"
    echo -e "${BOLD}${WHITE}                       AI开发工具安装                                  ${NC}"
    echo -e "${BOLD}${MAGENTA}========================================================================${NC}"
    echo ""

    echo -e "${BOLD}${CYAN}[AI CLI 工具]${NC}"
    echo -e "  ${WHITE}1)${NC} OpenAI Codex CLI工具"
    echo -e "  ${WHITE}2)${NC} Claude Code CLI工具"
    echo ""

    echo -e "${BOLD}${YELLOW}[AI 编辑器工具]${NC}"
    echo -e "  ${WHITE}3)${NC} Cursor Free VIP - Cursor清理工具"
    echo -e "  ${WHITE}4)${NC} AugmentCode VIP - Augment清理工具"
    echo -e "  ${WHITE}5)${NC} Augment Token Manager - Augment令牌管理"
    echo ""
    
    echo -e "${BOLD}${CYAN}[MCP 服务]${NC}"
    echo -e "  ${WHITE}6)${NC} 1Panel MCP Server - 1Panel管理服务"
    echo ""

    echo -e "${BOLD}${MAGENTA}========================================================================${NC}"
    echo -e "  ${RED}${BOLD}0)${NC} 返回主菜单"
    echo ""
    echo -ne "${CYAN}请选择 [0-6]: ${NC}"
    read choice
    
    case $choice in
      1) log "安装 OpenAI Codex..."; npm i -g @openai/codex; log "安装完成"; wait_for_enter ;;
      2) log "安装 Claude Code..."; curl -fsSL https://claude.ai/install.sh | bash; log "安装完成"; wait_for_enter ;;
      3) log "安装 Cursor清理工具..."; curl -fsSL https://raw.githubusercontent.com/yeongpin/cursor-free-vip/main/scripts/install.sh -o install.sh && chmod +x install.sh && ./install.sh; wait_for_enter ;;
      4) log "安装 AugmentCode清理工具..."; curl -fsSL https://raw.githubusercontent.com/azrilaiman2003/augment-vip/python/install.sh -o install.sh && chmod +x install.sh && ./install.sh --all; wait_for_enter ;;
      5) 
        log "安装 Augment Token Manager..."
        info "正在下载最新版本..."
        # 尝试下载Linux AppImage
        LATEST_URL=$(curl -s https://api.github.com/repos/zhaochengcube/augment-token-mng/releases/latest | grep -o 'https://.*linux.*\.AppImage\|https://.*Linux.*\.AppImage' | head -1)
        if [ -n "$LATEST_URL" ]; then
          log "下载 AppImage 文件..."
          wget -O augment-token-manager.AppImage "$LATEST_URL"
          chmod +x augment-token-manager.AppImage
          log "下载完成！运行: ./augment-token-manager.AppImage"
        else
          warn "未找到 AppImage 文件，尝试从源码构建..."
          if command -v cargo >/dev/null 2>&1; then
            git clone https://github.com/zhaochengcube/augment-token-mng.git
            cd augment-token-mng
            npm install
            npm run tauri build -- --target x86_64-unknown-linux-gnu
            log "构建完成！可执行文件在: src-tauri/target/release/"
          else
            warn "未找到 Rust/Cargo，请先安装 Rust: curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh"
            info "或者手动下载预构建版本: https://github.com/zhaochengcube/augment-token-mng/releases"
          fi
        fi
        wait_for_enter
        ;;
      6) install_1panel_mcp ;;
      0) return 0 ;;
      *) warn "无效选项"; sleep 2 ;;
    esac
  done
}

# ========== 主菜单 ==========

render_main_menu() {
  show_banner

  echo -e "${BOLD}${BLUE}========================================================================${NC}"
  echo -e "${BOLD}${WHITE}                     Linux 系统管理工具箱                              ${NC}"
  echo -e "${BOLD}${BLUE}========================================================================${NC}"
  echo ""

  echo -e "${BOLD}${GREEN}[系统配置]${NC}"
  echo -e "  ${WHITE}1)${NC} 启用 Root 登录              ${WHITE}2)${NC} 修复 Python 链接"
  echo -e "  ${WHITE}3)${NC} 设置系统时区                ${WHITE}4)${NC} 自动扩大虚拟内存"
  echo ""

  echo -e "${BOLD}${CYAN}[软件安装]${NC}"
  echo -e "  ${WHITE}5)${NC} 安装 Docker & Compose       ${WHITE}6)${NC} 安装 Node.js 开发环境"
  echo -e "  ${WHITE}7)${NC} 安装常用系统工具            ${WHITE}8)${NC} 启用 BBR 网络加速"
  echo -e "  ${WHITE}9)${NC} 安装并配置 Fail2ban         ${WHITE}10)${NC} 安装 1Panel 管理面板"
  echo ""

  echo -e "${BOLD}${MAGENTA}[磁盘与网络]${NC}"
  echo -e " ${WHITE}11)${NC} 修改 SSH 端口              ${WHITE}12)${NC} 扩展磁盘空间"
  echo -e " ${WHITE}13)${NC} 服务器网络测速            ${WHITE}14)${NC} AI网站可用性检测"
  echo ""

  echo -e "${BOLD}${YELLOW}[工具箱]${NC}"
  echo -e " ${WHITE}15)${NC} fscarmen 工具脚本         ${WHITE}16)${NC} AI开发工具安装"
  echo ""

  echo -e "${BOLD}${BLUE}========================================================================${NC}"
  echo -e "  ${RED}${BOLD}0)${NC} 退出脚本"
  echo ""
}

main_menu() {
  while true; do
    render_main_menu
    echo -ne "${CYAN}请选择 [0-16]: ${NC}"
    read choice

    case $choice in
      1) enable_root_login ;;
      2) fix_python_link ;;
      3) check_set_timezone ;;
      4) expand_swap ;;
      5) install_docker ;;
      6) install_nodejs ;;
      7) install_tools ;;
      8) enable_bbr ;;
      9) install_fail2ban ;;
      10) install_1panel ;;
      11) change_ssh_port ;;
      12) expand_disk ;;
      13) speed_test ;;
      14) check_ai_sites ;;
      15) fscarmen_tools_menu ;;
      16) ai_tools_menu ;;
      0)
        echo -e "\n${GREEN}感谢使用 Linux 系统管理工具箱！${NC}"
        exit 0
        ;;
      "" )
        warn "请输入选项编号"
        sleep 1
        ;;
      *)
        warn "无效选项,请输入 0-16 的数字"
        sleep 1
        ;;
    esac
  done
}

# ========== 脚本入口 ==========

main_menu
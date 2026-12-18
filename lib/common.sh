#!/usr/bin/env bash
# StealthVM — 공통 유틸리티
set -euo pipefail

# ── 색상 / 로깅 ────────────────────────────────────────────
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
BLUE='\033[0;34m'; CYAN='\033[0;36m'; BOLD='\033[1m'; NC='\033[0m'

log_info()  { echo -e "${BLUE}[INFO]${NC}  $*"; }
log_ok()    { echo -e "${GREEN}[OK]${NC}    $*"; }
log_warn()  { echo -e "${YELLOW}[WARN]${NC}  $*"; }
log_err()   { echo -e "${RED}[ERROR]${NC} $*"; }
log_step()  { echo -e "\n${BOLD}${CYAN}▶ $*${NC}"; }

die() { log_err "$@"; exit 1; }

# ── 권한 확인 ───────────────────────────────────────────────
require_root() {
    [[ $EUID -eq 0 ]] || die "root 권한 필요: sudo $0"
}

require_not_root() {
    [[ $EUID -ne 0 ]] || die "일반 사용자로 실행하세요 (sudo 사용 금지)"
}

# ── 배포판 감지 ─────────────────────────────────────────────
detect_distro() {
    if [[ -f /etc/os-release ]]; then
        . /etc/os-release
        case "${ID:-}" in
            arch|manjaro|endeavouros|garuda|artix)
                DISTRO="arch"
                PKG_INSTALL="sudo pacman -S --noconfirm --needed"
                PKG_QUERY="pacman -Q"
                ;;
            debian|ubuntu|linuxmint|pop|kali)
                DISTRO="debian"
                PKG_INSTALL="sudo apt-get install -y"
                PKG_QUERY="dpkg -l"
                ;;
            fedora|rhel|centos|rocky|alma)
                DISTRO="fedora"
                PKG_INSTALL="sudo dnf install -y"
                PKG_QUERY="rpm -q"
                ;;
            opensuse*|sles)
                DISTRO="suse"
                PKG_INSTALL="sudo zypper install -y"
                PKG_QUERY="rpm -q"
                ;;
            *)
                die "지원하지 않는 배포판: ${ID:-unknown}"
                ;;
        esac
        log_ok "배포판 감지: ${PRETTY_NAME:-$ID}"
    else
        die "/etc/os-release 없음 — 배포판 감지 실패"
    fi
}

# ── CPU 벤더 감지 ───────────────────────────────────────────
detect_cpu() {
    CPU_VENDOR=$(grep -m1 'vendor_id' /proc/cpuinfo | awk '{print $3}')
    case "$CPU_VENDOR" in
        GenuineIntel) CPU_TYPE="intel"; IOMMU_TYPE="intel_iommu" ;;
        AuthenticAMD) CPU_TYPE="amd";   IOMMU_TYPE="amd_iommu"  ;;
        *) die "지원하지 않는 CPU: $CPU_VENDOR" ;;
    esac
    CPU_MODEL=$(grep -m1 'model name' /proc/cpuinfo | sed 's/.*: //')
    log_ok "CPU: $CPU_MODEL ($CPU_TYPE)"
}

# ── IOMMU 그룹 열거 ────────────────────────────────────────
list_iommu_groups() {
    local group_dir="/sys/kernel/iommu_groups"
    [[ -d "$group_dir" ]] || die "IOMMU 비활성 — BIOS 에서 VT-d/AMD-Vi 활성화 필요"

    local count=0
    for g in "$group_dir"/*/; do
        local gnum=$(basename "$g")
        for d in "$g"devices/*/; do
            [[ -e "$d" ]] || continue
            local pci_addr=$(basename "$d")
            local desc=$(lspci -nns "$pci_addr" 2>/dev/null || echo "unknown")
            echo "IOMMU Group $gnum: $pci_addr — $desc"
            ((count++))
        done
    done
    log_ok "IOMMU 그룹 총 디바이스: $count"
}

# ── PCI 디바이스 BDF → vfio-pci 바인딩 ─────────────────────
bind_vfio() {
    local pci_addr="$1"
    local vendor_device

    vendor_device=$(cat "/sys/bus/pci/devices/$pci_addr/vendor" 2>/dev/null | sed 's/0x//')
    vendor_device+=" $(cat "/sys/bus/pci/devices/$pci_addr/device" 2>/dev/null | sed 's/0x//')"

    if [[ -e "/sys/bus/pci/devices/$pci_addr/driver" ]]; then
        echo "$pci_addr" | sudo tee "/sys/bus/pci/devices/$pci_addr/driver/unbind" >/dev/null 2>&1 || true
    fi
    echo "$vendor_device" | sudo tee /sys/bus/pci/drivers/vfio-pci/new_id >/dev/null 2>&1 || true
    log_ok "vfio-pci 바인딩: $pci_addr ($vendor_device)"
}

# ── 설정 파일 로드 ──────────────────────────────────────────
load_config() {
    local conf="${1:-stealthvm.conf}"
    [[ -f "$conf" ]] || die "설정 파일 없음: $conf — stealthvm.conf.example 참조"
    # shellcheck source=/dev/null
    source "$conf"
    log_ok "설정 로드: $conf"
}

# ── 의존성 확인 ─────────────────────────────────────────────
check_command() {
    command -v "$1" &>/dev/null || die "'$1' 미설치 — 먼저 base-setup 모듈 실행"
}

# ── GRUB cmdline 에 파라미터 추가 ───────────────────────────
add_grub_param() {
    local param="$1"
    local grub_file="/etc/default/grub"

    if grep -q "$param" "$grub_file" 2>/dev/null; then
        log_info "GRUB: '$param' 이미 존재"
        return 0
    fi

    sudo sed -i "s/\(GRUB_CMDLINE_LINUX=\"[^\"]*\)/\1 $param/" "$grub_file"
    log_ok "GRUB 파라미터 추가: $param"
    GRUB_UPDATED=1
}

update_grub() {
    if [[ "${GRUB_UPDATED:-0}" -eq 1 ]]; then
        case "$DISTRO" in
            arch)   sudo grub-mkconfig -o /boot/grub/grub.cfg ;;
            debian) sudo update-grub ;;
            fedora) sudo grub2-mkconfig -o /boot/grub2/grub.cfg ;;
            suse)   sudo grub2-mkconfig -o /boot/grub2/grub.cfg ;;
        esac
        log_ok "GRUB 설정 갱신 완료"
    fi
}

# ── UUID 생성 ───────────────────────────────────────────────
gen_uuid() { cat /proc/sys/kernel/random/uuid; }

gen_serial() {
    head -c 8 /dev/urandom | xxd -p | tr '[:lower:]' '[:upper:]'
}

gen_mac() {
    # 실제 하드웨어 OUI 사용 (Intel: 00:1B:21, Realtek: 00:E0:4C 등)
    local oui="${1:-00:1B:21}"
    printf '%s:%02X:%02X:%02X\n' "$oui" $((RANDOM%256)) $((RANDOM%256)) $((RANDOM%256))
}

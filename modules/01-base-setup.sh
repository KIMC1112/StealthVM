#!/usr/bin/env bash
# ═══════════════════════════════════════════════════════════════
#  모듈 01: 기본 패키지 설치 (KVM/QEMU/libvirt)
# ═══════════════════════════════════════════════════════════════
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$SCRIPT_DIR/lib/common.sh"

main() {
    log_step "기본 가상화 패키지 설치"
    detect_distro
    detect_cpu

    case "$DISTRO" in
        arch)
            $PKG_INSTALL \
                qemu-full libvirt virt-manager \
                dnsmasq edk2-ovmf swtpm \
                bridge-utils openbsd-netcat \
                iptables-nft dmidecode \
                python python-pip \
                base-devel git wget curl \
                nasm iasl
            ;;
        debian)
            sudo apt-get update
            $PKG_INSTALL \
                qemu-system-x86 qemu-utils \
                libvirt-daemon-system libvirt-clients \
                virt-manager ovmf swtpm swtpm-tools \
                bridge-utils dmidecode \
                python3 python3-pip \
                build-essential git wget curl \
                nasm iasl uuid-dev \
                libtpms-dev
            ;;
        fedora)
            $PKG_INSTALL \
                qemu-kvm libvirt virt-manager \
                edk2-ovmf swtpm swtpm-tools \
                bridge-utils dmidecode \
                python3 python3-pip \
                @development-tools git wget curl \
                nasm iasl uuid-devel \
                libtpms-devel
            ;;
        suse)
            $PKG_INSTALL \
                qemu-kvm libvirt virt-manager \
                qemu-ovmf-x86_64 swtpm \
                bridge-utils dmidecode \
                python3 python3-pip \
                -t devel_basis git wget curl \
                nasm iasl
            ;;
    esac
    log_ok "패키지 설치 완료"

    log_step "libvirt 서비스 활성화"
    sudo systemctl enable --now libvirtd
    sudo systemctl enable --now virtlogd

    # 현재 사용자를 libvirt/kvm 그룹에 추가
    local user="${SUDO_USER:-$USER}"
    sudo usermod -aG libvirt "$user" 2>/dev/null || true
    sudo usermod -aG kvm "$user" 2>/dev/null || true
    log_ok "사용자 '$user' → libvirt, kvm 그룹 추가"

    # KVM 모듈 로드 확인
    if lsmod | grep -q "kvm_${CPU_TYPE}"; then
        log_ok "kvm_${CPU_TYPE} 모듈 로드됨"
    else
        log_warn "kvm_${CPU_TYPE} 모듈 미로드 — 재부팅 필요할 수 있음"
        sudo modprobe "kvm_${CPU_TYPE}" 2>/dev/null || true
    fi

    # KVM 모듈 옵션: ignore_msrs
    log_step "KVM 모듈 옵션 설정"
    cat <<'MODCONF' | sudo tee /etc/modprobe.d/kvm-stealthvm.conf >/dev/null
# StealthVM — KVM 안티디텍트 옵션
# 알 수 없는 MSR 접근 시 #GP 대신 0 반환
options kvm ignore_msrs=1
options kvm report_ignored_msrs=0

# 중첩 가상화 비활성 (불필요한 탐지 벡터 제거)
options kvm_intel nested=0
options kvm_amd nested=0
MODCONF
    log_ok "KVM 모듈 옵션 설정 완료"

    log_step "완료"
    log_info "재부팅 후 'groups' 명령으로 libvirt/kvm 그룹 확인"
    log_info "다음 단계: 02-iommu-vfio.sh"
}

main "$@"

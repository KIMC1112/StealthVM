#!/usr/bin/env bash
# ═══════════════════════════════════════════════════════════════
#  모듈 07: VM 배포 (디스크 생성 + 정의 + 시작)
# ═══════════════════════════════════════════════════════════════
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$SCRIPT_DIR/lib/common.sh"
load_config "$SCRIPT_DIR/stealthvm.conf"

DOMAIN_XML="/opt/stealthvm/${VM_NAME}.xml"

create_disk() {
    if [[ -n "${NVME_PCI:-}" ]]; then
        log_info "NVMe passthrough 사용 — 가상 디스크 생성 불필요"
        return 0
    fi

    local disk_path="/var/lib/libvirt/images/${VM_NAME}.qcow2"
    local disk_size="${1:-128G}"

    if [[ -f "$disk_path" ]]; then
        log_info "디스크 이미 존재: $disk_path"
        return 0
    fi

    log_step "가상 디스크 생성: $disk_path ($disk_size)"
    sudo qemu-img create -f qcow2 -o preallocation=metadata "$disk_path" "$disk_size"
    sudo chown libvirt-qemu:kvm "$disk_path" 2>/dev/null || true
    log_ok "디스크 생성 완료"
}

start_tpm() {
    if [[ "${TPM_TYPE:-swtpm}" != "swtpm" ]]; then
        return 0
    fi

    log_step "swtpm 시작"
    local tpm_script="/opt/stealthvm/start-swtpm.sh"
    if [[ -x "$tpm_script" ]]; then
        sudo bash "$tpm_script"
        log_ok "swtpm 시작 완료"
    else
        log_warn "swtpm 런처 없음 — 04-tpm-setup.sh 먼저 실행"
    fi
}

define_vm() {
    log_step "VM 도메인 정의"

    if [[ ! -f "$DOMAIN_XML" ]]; then
        die "도메인 XML 없음: $DOMAIN_XML — 06-xml-generate.sh 먼저 실행"
    fi

    # 기존 정의 제거 (있으면)
    if sudo virsh dominfo "$VM_NAME" &>/dev/null; then
        log_info "기존 VM 정의 갱신"
        sudo virsh destroy "$VM_NAME" 2>/dev/null || true
        sudo virsh undefine "$VM_NAME" --nvram 2>/dev/null || true
    fi

    sudo virsh define "$DOMAIN_XML"
    log_ok "VM 정의 완료: $VM_NAME"
}

setup_hook() {
    log_step "libvirt QEMU 훅 설정"

    local hook_dir="/etc/libvirt/hooks"
    sudo mkdir -p "$hook_dir"

    cat <<'HOOKSCRIPT' | sudo tee "$hook_dir/qemu" >/dev/null
#!/usr/bin/env bash
# StealthVM libvirt QEMU 훅
# VM 시작/종료 시 CPU 격리, hugepages, swtpm 관리

GUEST_NAME="$1"
ACTION="$2"

# 설정 로드 (존재하면)
CONF="/opt/stealthvm/stealthvm.conf"
[[ -f "$CONF" ]] && source "$CONF"

case "$ACTION" in
    prepare)
        # VM 시작 전: swtpm 시작
        [[ -x /opt/stealthvm/start-swtpm.sh ]] && /opt/stealthvm/start-swtpm.sh
        ;;
    started)
        # VM 시작 후: CPU 거버너 performance
        if command -v cpupower &>/dev/null; then
            cpupower frequency-set -g performance 2>/dev/null || true
        fi
        ;;
    stopped)
        # VM 종료 후: swtpm 정리
        pkill -f "swtpm.*${GUEST_NAME}" 2>/dev/null || true
        ;;
esac

exit 0
HOOKSCRIPT

    sudo chmod +x "$hook_dir/qemu"
    sudo systemctl restart libvirtd
    log_ok "QEMU 훅 설치 완료"
}

attach_windows_iso() {
    local iso_path="${1:-}"
    if [[ -z "$iso_path" ]]; then
        log_info "Windows ISO 연결: sudo virsh attach-disk $VM_NAME /path/to/win11.iso sdb --type cdrom --mode readonly"
        return 0
    fi

    if [[ -f "$iso_path" ]]; then
        log_step "Windows ISO 연결: $iso_path"
        sudo virsh attach-disk "$VM_NAME" "$iso_path" sdb \
            --type cdrom --mode readonly --config
        log_ok "ISO 연결 완료"
    else
        log_warn "ISO 파일 없음: $iso_path"
    fi
}

start_vm() {
    log_step "VM 시작: $VM_NAME"
    sudo virsh start "$VM_NAME"

    if sudo virsh dominfo "$VM_NAME" 2>/dev/null | grep -q "running"; then
        log_ok "VM 실행 중!"
        echo ""
        log_info "virt-manager 로 콘솔 연결: virt-manager"
        log_info "Looking Glass 사용 시: looking-glass-client"
    else
        log_err "VM 시작 실패 — 로그 확인: sudo virsh domblkerror $VM_NAME"
    fi
}

main() {
    local action="${1:-all}"
    local iso="${2:-}"

    case "$action" in
        all)
            create_disk
            start_tpm
            define_vm
            setup_hook
            [[ -n "$iso" ]] && attach_windows_iso "$iso"
            start_vm
            ;;
        disk)    create_disk ;;
        define)  define_vm ;;
        hook)    setup_hook ;;
        start)   start_tpm; start_vm ;;
        iso)     attach_windows_iso "$iso" ;;
        *)
            echo "사용법: $0 [all|disk|define|hook|start|iso] [iso_path]"
            ;;
    esac
}

main "$@"

#!/usr/bin/env bash
# ═══════════════════════════════════════════════════════════════
#  모듈 02: IOMMU + VFIO 설정
# ═══════════════════════════════════════════════════════════════
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$SCRIPT_DIR/lib/common.sh"
load_config "$SCRIPT_DIR/stealthvm.conf"

main() {
    require_root
    detect_distro
    detect_cpu

    # ── IOMMU 커널 파라미터 ──────────────────────────────────
    log_step "IOMMU 커널 파라미터 설정"

    if [[ "$CPU_TYPE" == "amd" ]]; then
        add_grub_param "amd_iommu=on"
        add_grub_param "iommu=pt"
    else
        add_grub_param "intel_iommu=on"
        add_grub_param "iommu=pt"
    fi

    # GPU isolation (부팅 시 호스트 드라이버가 잡지 않도록)
    if [[ -n "${GPU_PCI:-}" ]]; then
        local gpu_ids="${GPU_VENDOR_ID}:${GPU_DEVICE_ID}"
        [[ -n "${GPU_AUDIO_DEVICE_ID:-}" ]] && gpu_ids+=",${GPU_VENDOR_ID}:${GPU_AUDIO_DEVICE_ID}"
        add_grub_param "vfio-pci.ids=${gpu_ids}"
    fi

    # CPU 격리 (선택)
    if [[ "${ISOLATE_CPUS:-false}" == "true" && -n "${GUEST_CPUS:-}" ]]; then
        add_grub_param "isolcpus=${GUEST_CPUS}"
        add_grub_param "nohz_full=${GUEST_CPUS}"
        add_grub_param "rcu_nocbs=${GUEST_CPUS}"
        log_ok "CPU 격리: cores ${GUEST_CPUS}"
    fi

    # hugepages (커널 부팅 시 사전 할당)
    if [[ "${HUGEPAGE_SIZE:-}" == "1G" ]]; then
        add_grub_param "hugepagesz=1G"
        add_grub_param "hugepages=${HUGEPAGE_COUNT:-16}"
        add_grub_param "default_hugepagesz=1G"
    fi

    update_grub

    # ── VFIO 모듈 설정 ──────────────────────────────────────
    log_step "VFIO 모듈 로드 설정"

    cat <<'VFIO_CONF' | sudo tee /etc/modprobe.d/vfio-stealthvm.conf >/dev/null
# StealthVM — VFIO 모듈 (GPU 등을 호스트보다 먼저 잡기)
softdep nouveau pre: vfio-pci
softdep nvidia pre: vfio-pci
softdep nvidia_drm pre: vfio-pci
softdep nvidia_modeset pre: vfio-pci
softdep amdgpu pre: vfio-pci
softdep radeon pre: vfio-pci
softdep i915 pre: vfio-pci
VFIO_CONF

    # initramfs 에 vfio 모듈 추가
    case "$DISTRO" in
        arch)
            # mkinitcpio.conf MODULES 에 추가
            if ! grep -q "vfio_pci" /etc/mkinitcpio.conf; then
                sudo sed -i 's/^MODULES=(\(.*\))/MODULES=(\1 vfio_pci vfio vfio_iommu_type1)/' /etc/mkinitcpio.conf
                sudo mkinitcpio -P
                log_ok "initramfs 갱신 (mkinitcpio)"
            fi
            ;;
        debian)
            echo -e "vfio\nvfio_iommu_type1\nvfio_pci" | sudo tee /etc/modules-load.d/vfio.conf >/dev/null
            sudo update-initramfs -u
            log_ok "initramfs 갱신 (update-initramfs)"
            ;;
        fedora)
            echo -e "vfio\nvfio_iommu_type1\nvfio_pci" | sudo tee /etc/modules-load.d/vfio.conf >/dev/null
            sudo dracut -f
            log_ok "initramfs 갱신 (dracut)"
            ;;
    esac

    # ── IOMMU 그룹 확인 ─────────────────────────────────────
    log_step "IOMMU 그룹 확인"
    if [[ -d /sys/kernel/iommu_groups/0 ]]; then
        list_iommu_groups
    else
        log_warn "IOMMU 그룹 미감지 — 재부팅 후 다시 확인 필요"
    fi

    log_step "완료"
    log_warn "⚠ 재부팅 필요 (GRUB + initramfs 변경됨)"
    log_info "재부팅 후 'dmesg | grep -i iommu' 로 IOMMU 활성 확인"
    log_info "다음 단계: 03-ovmf-build.sh"
}

main "$@"

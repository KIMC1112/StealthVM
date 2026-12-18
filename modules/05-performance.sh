#!/usr/bin/env bash
# ═══════════════════════════════════════════════════════════════
#  모듈 05: 성능 최적화 (CPU 핀닝, hugepages, 타이밍 안정화)
# ═══════════════════════════════════════════════════════════════
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$SCRIPT_DIR/lib/common.sh"
load_config "$SCRIPT_DIR/stealthvm.conf"

setup_hugepages() {
    log_step "Hugepages 설정"

    local size="${HUGEPAGE_SIZE:-1G}"
    local count="${HUGEPAGE_COUNT:-16}"

    if [[ "$size" == "1G" ]]; then
        # 1G hugepages 는 커널 부팅 파라미터로만 할당 (02-iommu-vfio.sh 에서 처리)
        local available
        available=$(grep -c 'pdpe1gb' /proc/cpuinfo 2>/dev/null || echo 0)
        if [[ "$available" -eq 0 ]]; then
            log_warn "CPU 가 1G hugepages 미지원 — 2M 으로 전환"
            size="2M"
        else
            local allocated
            allocated=$(cat /sys/kernel/mm/hugepages/hugepages-1048576kB/nr_hugepages 2>/dev/null || echo 0)
            log_info "1G Hugepages 할당: ${allocated}/${count}"
            if [[ "$allocated" -lt "$count" ]]; then
                log_warn "1G hugepages 부족 — 재부팅 후 GRUB 파라미터 적용 필요"
            fi
        fi
    fi

    if [[ "$size" == "2M" ]]; then
        local needed=$((${VM_RAM:-16} * 512))  # 16GiB / 2MiB = 8192
        log_info "2M hugepages ${needed}개 할당 시도"
        echo "$needed" | sudo tee /sys/kernel/mm/hugepages/hugepages-2048kB/nr_hugepages >/dev/null
        log_ok "2M Hugepages 할당: $(cat /sys/kernel/mm/hugepages/hugepages-2048kB/nr_hugepages)"
    fi

    # hugepages 마운트
    if ! mountpoint -q /dev/hugepages 2>/dev/null; then
        sudo mkdir -p /dev/hugepages
        sudo mount -t hugetlbfs hugetlbfs /dev/hugepages
    fi

    # libvirt 가 hugepages 사용하도록 qemu.conf 설정
    if [[ -f /etc/libvirt/qemu.conf ]]; then
        if ! grep -q '^hugetlbfs_mount' /etc/libvirt/qemu.conf; then
            echo 'hugetlbfs_mount = "/dev/hugepages"' | sudo tee -a /etc/libvirt/qemu.conf >/dev/null
            sudo systemctl restart libvirtd
            log_ok "libvirt hugetlbfs 설정 완료"
        fi
    fi
}

setup_cpu_governor() {
    log_step "CPU 거버너 → performance"

    if command -v cpupower &>/dev/null; then
        sudo cpupower frequency-set -g performance 2>/dev/null || true
        log_ok "cpupower: performance 거버너 설정"
    else
        for cpu_dir in /sys/devices/system/cpu/cpu*/cpufreq/; do
            [[ -d "$cpu_dir" ]] || continue
            echo "performance" | sudo tee "${cpu_dir}/scaling_governor" >/dev/null 2>&1 || true
        done
        log_ok "sysfs: performance 거버너 설정"
    fi
}

show_cpu_topology() {
    log_step "CPU 토폴로지 (핀닝 참고용)"
    echo ""
    echo "  Core   Thread  Online  NUMA"
    echo "  ────   ──────  ──────  ────"
    lscpu -e=CPU,CORE,ONLINE,NODE 2>/dev/null || lscpu -p 2>/dev/null
    echo ""
    log_info "설정 파일의 GUEST_CPUS / HOST_CPUS 를 위 토폴로지에 맞게 조정"
    log_info "현재: GUEST_CPUS=${GUEST_CPUS:-미설정}, HOST_CPUS=${HOST_CPUS:-미설정}"
}

setup_irq_affinity() {
    log_step "IRQ 어피니티 최적화"

    local host_mask
    if [[ -n "${HOST_CPUS:-}" ]]; then
        # HOST_CPUS 범위를 비트마스크로 변환
        local start end
        start="${HOST_CPUS%%-*}"
        end="${HOST_CPUS##*-}"
        host_mask=0
        for ((i=start; i<=end; i++)); do
            host_mask=$((host_mask | (1 << i)))
        done
        host_mask=$(printf '%x' "$host_mask")

        # 모든 IRQ 를 호스트 코어로 이동
        for irq_dir in /proc/irq/*/; do
            [[ -f "${irq_dir}smp_affinity" ]] || continue
            echo "$host_mask" | sudo tee "${irq_dir}smp_affinity" >/dev/null 2>&1 || true
        done
        log_ok "IRQ 어피니티 → 호스트 코어 (mask: 0x${host_mask})"
    else
        log_warn "HOST_CPUS 미설정 — IRQ 어피니티 조정 건너뜀"
    fi
}

create_cgroup_slice() {
    log_step "systemd cgroup 슬라이스 (VM 프로세스 격리)"

    cat <<SLICE | sudo tee /etc/systemd/system/stealthvm.slice >/dev/null
[Unit]
Description=StealthVM CPU Isolation Slice
Before=slices.target

[Slice]
AllowedCPUs=${GUEST_CPUS:-4-11}
AllowedMemoryNodes=0
SLICE

    sudo systemctl daemon-reload
    log_ok "cgroup 슬라이스 생성: stealthvm.slice"
    log_info "VM 프로세스를 이 슬라이스에 배치하면 CPU 격리 강화"
}

main() {
    show_cpu_topology
    setup_hugepages
    setup_cpu_governor
    setup_irq_affinity
    create_cgroup_slice

    log_step "완료"
    log_info "다음 단계: 06-xml-generate.sh"
}

main "$@"

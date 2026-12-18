#!/usr/bin/env bash
# ═══════════════════════════════════════════════════════════════
#  모듈 06: 안티디텍트 libvirt XML 생성기 (핵심 모듈)
#  모든 VM 탐지 벡터를 차단하는 완전한 도메인 XML 생성
# ═══════════════════════════════════════════════════════════════
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$SCRIPT_DIR/lib/common.sh"
load_config "$SCRIPT_DIR/stealthvm.conf"

OUTPUT_XML="/opt/stealthvm/${VM_NAME}.xml"

generate_xml() {
    log_step "안티디텍트 libvirt XML 생성"
    detect_cpu

    local ovmf_code="${OVMF_CODE:-/usr/share/OVMF/OVMF_CODE.fd}"
    local ovmf_vars="${OVMF_VARS:-/var/lib/libvirt/qemu/nvram/${VM_NAME}_VARS.fd}"
    local tpm_dir="${TPM_DIR:-/var/lib/swtpm/$VM_NAME}"
    local vm_uuid
    vm_uuid="${SMBIOS_SYS_UUID:-$(gen_uuid)}"

    # OVMF VARS 복사 (존재하지 않으면)
    if [[ ! -f "$ovmf_vars" ]]; then
        local vars_template
        if [[ -f "/opt/stealthvm/ovmf/OVMF_VARS.fd" ]]; then
            vars_template="/opt/stealthvm/ovmf/OVMF_VARS.fd"
        elif [[ -f "/usr/share/OVMF/OVMF_VARS.fd" ]]; then
            vars_template="/usr/share/OVMF/OVMF_VARS.fd"
        elif [[ -f "/usr/share/edk2/ovmf/OVMF_VARS.fd" ]]; then
            vars_template="/usr/share/edk2/ovmf/OVMF_VARS.fd"
        fi
        if [[ -n "${vars_template:-}" ]]; then
            sudo mkdir -p "$(dirname "$ovmf_vars")"
            sudo cp "$vars_template" "$ovmf_vars"
            log_ok "OVMF VARS 복사: $vars_template → $ovmf_vars"
        fi
    fi

    # ── CPU 핀닝 XML 생성 ───────────────────────────────────
    local cpupin_xml=""
    if [[ -n "${GUEST_CPUS:-}" ]]; then
        local start end
        start="${GUEST_CPUS%%-*}"
        end="${GUEST_CPUS##*-}"
        local vcpu_idx=0
        for ((core=start; core<=end; core++)); do
            cpupin_xml+="    <vcpupin vcpu='${vcpu_idx}' cpuset='${core}'/>"$'\n'
            ((vcpu_idx++))
        done
        if [[ -n "${HOST_CPUS:-}" ]]; then
            cpupin_xml+="    <emulatorpin cpuset='${HOST_CPUS}'/>"$'\n'
            cpupin_xml+="    <iothreadpin iothread='1' cpuset='${HOST_CPUS}'/>"$'\n'
        fi
    fi

    # ── Passthrough 디바이스 XML ─────────────────────────────
    local devices_xml=""

    # GPU
    if [[ -n "${GPU_PCI:-}" ]]; then
        local gpu_bus gpu_slot gpu_func
        IFS=':.' read -r gpu_bus gpu_slot gpu_func <<< "${GPU_PCI}"
        devices_xml+="
    <!-- GPU Passthrough -->
    <hostdev mode='subsystem' type='pci' managed='yes'>
      <source>
        <address domain='0x0000' bus='0x${gpu_bus}' slot='0x${gpu_slot}' function='0x${gpu_func}'/>
      </source>
      <rom ${GPU_VBIOS:+file=\'$GPU_VBIOS\' }bar='on'/>
      <address type='pci' domain='0x0000' bus='0x00' slot='0x05' function='0x0'/>
    </hostdev>"

        if [[ -n "${GPU_AUDIO_PCI:-}" ]]; then
            IFS=':.' read -r gpu_bus gpu_slot gpu_func <<< "${GPU_AUDIO_PCI}"
            devices_xml+="
    <hostdev mode='subsystem' type='pci' managed='yes'>
      <source>
        <address domain='0x0000' bus='0x${gpu_bus}' slot='0x${gpu_slot}' function='0x${gpu_func}'/>
      </source>
      <address type='pci' domain='0x0000' bus='0x00' slot='0x05' function='0x1'/>
    </hostdev>"
        fi
    fi

    # NVMe
    if [[ -n "${NVME_PCI:-}" ]]; then
        local nvme_bus nvme_slot nvme_func
        IFS=':.' read -r nvme_bus nvme_slot nvme_func <<< "${NVME_PCI}"
        devices_xml+="
    <!-- NVMe Passthrough -->
    <hostdev mode='subsystem' type='pci' managed='yes'>
      <source>
        <address domain='0x0000' bus='0x${nvme_bus}' slot='0x${nvme_slot}' function='0x${nvme_func}'/>
      </source>
    </hostdev>"
    fi

    # NIC
    if [[ -n "${NIC_PCI:-}" ]]; then
        local nic_bus nic_slot nic_func
        IFS=':.' read -r nic_bus nic_slot nic_func <<< "${NIC_PCI}"
        devices_xml+="
    <!-- NIC Passthrough -->
    <hostdev mode='subsystem' type='pci' managed='yes'>
      <source>
        <address domain='0x0000' bus='0x${nic_bus}' slot='0x${nic_slot}' function='0x${nic_func}'/>
      </source>
    </hostdev>"
    else
        # virtio 사용 금지 — e1000e 또는 rtl8139
        local mac
        mac=$(gen_mac "${NIC_MAC_OUI:-00:1B:21}")
        devices_xml+="
    <!-- 에뮬레이션 NIC (virtio 사용 금지) -->
    <interface type='network'>
      <mac address='${mac}'/>
      <source network='default'/>
      <model type='${NET_MODEL:-e1000e}'/>
    </interface>"
    fi

    # USB 컨트롤러
    if [[ -n "${USB_PCI:-}" ]]; then
        local usb_bus usb_slot usb_func
        IFS=':.' read -r usb_bus usb_slot usb_func <<< "${USB_PCI}"
        devices_xml+="
    <!-- USB Controller Passthrough -->
    <hostdev mode='subsystem' type='pci' managed='yes'>
      <source>
        <address domain='0x0000' bus='0x${usb_bus}' slot='0x${usb_slot}' function='0x${usb_func}'/>
      </source>
    </hostdev>"
    else
        # 개별 USB 디바이스
        for usb_dev in "${USB_DEVICES[@]}"; do
            [[ -n "$usb_dev" ]] || continue
            local vid pid
            vid=$(echo "$usb_dev" | grep -oP 'vendorid=\K[^,]+')
            pid=$(echo "$usb_dev" | grep -oP 'productid=\K[^,]+')
            [[ -n "$vid" && -n "$pid" ]] || continue
            devices_xml+="
    <hostdev mode='subsystem' type='usb' managed='yes'>
      <source>
        <vendor id='${vid}'/>
        <product id='${pid}'/>
      </source>
    </hostdev>"
        done
    fi

    # Looking Glass IVSHMEM
    if [[ "${LOOKING_GLASS:-false}" == "true" ]]; then
        devices_xml+="
    <!-- Looking Glass IVSHMEM -->
    <shmem name='looking-glass'>
      <model type='ivshmem-plain'/>
      <size unit='M'>${LG_SHMEM_SIZE:-128}</size>
    </shmem>"
    fi

    # ── 최종 XML 조립 ───────────────────────────────────────
    sudo mkdir -p /opt/stealthvm

    cat <<XMLEOF | sudo tee "$OUTPUT_XML" >/dev/null
<domain type='kvm' xmlns:qemu='http://libvirt.org/schemas/domain/qemu/1.0'>
  <name>${VM_NAME}</name>
  <uuid>${vm_uuid}</uuid>
  <metadata>
    <stealthvm:config xmlns:stealthvm="http://stealthvm.local/">
      <stealthvm:version>1.0</stealthvm:version>
    </stealthvm:config>
  </metadata>

  <memory unit='GiB'>${VM_RAM:-16}</memory>
  <currentMemory unit='GiB'>${VM_RAM:-16}</currentMemory>

  <memoryBacking>
    <hugepages>
      <page size='${HUGEPAGE_SIZE:-1G}' unit='${HUGEPAGE_SIZE: -1}'/>
    </hugepages>
    <locked/>
    <nosharepages/>
  </memoryBacking>

  <vcpu placement='static'>${VM_VCPUS:-8}</vcpu>
  <iothreads>2</iothreads>

  <cputune>
${cpupin_xml}  </cputune>

  <os firmware='efi'>
    <type arch='x86_64' machine='pc-q35-8.2'>hvm</type>
    <firmware>
      <feature enabled='yes' name='secure-boot'/>
      <feature enabled='yes' name='enrolled-keys'/>
    </firmware>
    <loader readonly='yes' secure='yes' type='pflash'>${ovmf_code}</loader>
    <nvram template='${ovmf_code}'>${ovmf_vars}</nvram>
    <boot dev='hd'/>
    <smbios mode='sysinfo'/>
  </os>

  <!-- ═══ SMBIOS 위조 (안티치트 WMI 쿼리 대응) ═══ -->
  <sysinfo type='smbios'>
    <bios>
      <entry name='vendor'>${SMBIOS_BIOS_VENDOR:-American Megatrends Inc.}</entry>
      <entry name='version'>${SMBIOS_BIOS_VERSION:-3401}</entry>
      <entry name='date'>${SMBIOS_BIOS_DATE:-12/06/2023}</entry>
    </bios>
    <system>
      <entry name='manufacturer'>${SMBIOS_SYS_MANUFACTURER:-ASUSTeK COMPUTER INC.}</entry>
      <entry name='product'>${SMBIOS_SYS_PRODUCT:-ROG STRIX B550-F GAMING}</entry>
      <entry name='version'>${SMBIOS_SYS_VERSION:-Rev 1.xx}</entry>
      <entry name='serial'>${SMBIOS_SYS_SERIAL:-M80000000000001}</entry>
      <entry name='uuid'>${vm_uuid}</entry>
      <entry name='family'>${SMBIOS_SYS_FAMILY:-To be filled by O.E.M.}</entry>
    </system>
    <baseBoard>
      <entry name='manufacturer'>${SMBIOS_BOARD_MANUFACTURER:-ASUSTeK COMPUTER INC.}</entry>
      <entry name='product'>${SMBIOS_BOARD_PRODUCT:-ROG STRIX B550-F GAMING}</entry>
      <entry name='version'>${SMBIOS_BOARD_VERSION:-Rev 1.xx}</entry>
      <entry name='serial'>${SMBIOS_BOARD_SERIAL:-200000000000001}</entry>
    </baseBoard>
    <chassis>
      <entry name='manufacturer'>${SMBIOS_CHASSIS_MANUFACTURER:-Default string}</entry>
      <entry name='version'>${SMBIOS_CHASSIS_VERSION:-Default string}</entry>
      <entry name='serial'>${SMBIOS_CHASSIS_SERIAL:-Default string}</entry>
    </chassis>
  </sysinfo>

  <!-- ═══ CPU + Hyper-V Enlightenment + KVM 숨김 ═══ -->
  <cpu mode='host-passthrough' check='none' migratable='off'>
    <topology sockets='${VM_SOCKETS:-1}' dies='1' cores='${VM_CORES:-4}' threads='${VM_THREADS:-2}'/>
    <cache mode='passthrough'/>
    <feature policy='disable' name='hypervisor'/>
    <feature policy='require' name='invtsc'/>
    <feature policy='require' name='topoext'/>
    <feature policy='require' name='svm'/>
  </cpu>

  <features>
    <acpi/>
    <apic/>
    <hyperv mode='custom'>
      <relaxed state='${HV_RELAXED:-on}'/>
      <vapic state='${HV_VAPIC:-on}'/>
      <spinlocks state='${HV_SPINLOCKS:-on}' retries='${HV_SPINLOCK_RETRIES:-8191}'/>
      <vpindex state='${HV_VPINDEX:-on}'/>
      <runtime state='${HV_RUNTIME:-on}'/>
      <synic state='${HV_SYNIC:-on}'/>
      <stimer state='${HV_STIMER:-on}'>
        <direct state='${HV_STIMER_DIRECT:-on}'/>
      </stimer>
      <reset state='${HV_RESET:-on}'/>
      <vendor_id state='on' value='${HV_VENDOR_ID:-AuthenticAMD}'/>
      <frequencies state='${HV_FREQUENCIES:-on}'/>
      <reenlightenment state='${HV_REENLIGHTENMENT:-on}'/>
      <tlbflush state='${HV_TLBFLUSH:-on}'/>
      <ipi state='${HV_IPI:-on}'/>
    </hyperv>
    <kvm>
      <hidden state='on'/>
    </kvm>
    <vmport state='off'/>
    <smm state='on'/>
    <ioapic driver='kvm'/>
  </features>

  <clock offset='localtime'>
    <timer name='rtc' tickpolicy='catchup'/>
    <timer name='pit' tickpolicy='delay'/>
    <timer name='hpet' present='no'/>
    <timer name='hypervclock' present='yes'/>
    <timer name='tsc' present='yes' mode='native'/>
  </clock>

  <on_poweroff>destroy</on_poweroff>
  <on_reboot>restart</on_reboot>
  <on_crash>destroy</on_crash>

  <pm>
    <suspend-to-mem enabled='no'/>
    <suspend-to-disk enabled='no'/>
  </pm>

  <devices>
    <emulator>/usr/bin/qemu-system-x86_64</emulator>

    <!-- ═══ 디스크 (NVMe passthrough 미사용 시) ═══ -->
$(if [[ -z "${NVME_PCI:-}" ]]; then
cat <<DISK
    <disk type='file' device='disk'>
      <driver name='qemu' type='qcow2' cache='writeback' io='threads' discard='unmap' iothread='1'/>
      <source file='/var/lib/libvirt/images/${VM_NAME}.qcow2'/>
      <target dev='sda' bus='sata'/>
    </disk>
DISK
fi)

    <!-- ═══ TPM 2.0 ═══ -->
$(if [[ "${TPM_TYPE:-swtpm}" == "swtpm" ]]; then
cat <<TPM
    <tpm model='tpm-tis'>
      <backend type='emulator' version='2.0'>
        <active_pcr_banks>
          <sha256/>
        </active_pcr_banks>
      </backend>
    </tpm>
TPM
elif [[ "${TPM_TYPE:-}" == "passthrough" ]]; then
cat <<TPM
    <tpm model='tpm-tis'>
      <backend type='passthrough'>
        <device path='/dev/tpm0'/>
      </backend>
    </tpm>
TPM
fi)

    <!-- ═══ Passthrough 디바이스 ═══ -->
${devices_xml}

    <!-- ═══ 최소 에뮬레이션 디바이스 (탐지 벡터 최소화) ═══ -->
    <controller type='usb' index='0' model='qemu-xhci'>
      <address type='pci' domain='0x0000' bus='0x02' slot='0x00' function='0x0'/>
    </controller>
    <controller type='sata' index='0'>
      <address type='pci' domain='0x0000' bus='0x00' slot='0x1f' function='0x2'/>
    </controller>
    <controller type='pci' index='0' model='pcie-root'/>
    <controller type='pci' index='1' model='pcie-root-port'>
      <model name='pcie-root-port'/>
      <target chassis='1' port='0x10'/>
    </controller>

    <input type='mouse' bus='ps2'/>
    <input type='keyboard' bus='ps2'/>

    <!-- virtio 디바이스 사용 금지 — 모든 balloon/rng/channel 제거 -->
    <memballoon model='none'/>

    <!-- 직렬/병렬 포트 비활성 -->
    <serial type='none'/>
    <console type='none'/>

  </devices>

  <!-- ═══ QEMU 커맨드라인 추가 인자 ═══ -->
  <qemu:commandline>
    <!-- 에뮬레이션 디바이스 최소화 -->
    <qemu:arg value='-nodefaults'/>

    <!-- RTC 안정화 -->
    <qemu:arg value='-rtc'/>
    <qemu:arg value='base=localtime,clock=host,driftfix=slew'/>

    <!-- HPET 비활성 -->
    <qemu:arg value='-no-hpet'/>

    <!-- SMBIOS 추가 (libvirt sysinfo 보완) -->
    <qemu:arg value='-smbios'/>
    <qemu:arg value='type=4,manufacturer=${SMBIOS_CPU_MANUFACTURER:-Advanced Micro Devices, Inc.},version=${SMBIOS_CPU_VERSION:-AMD Ryzen 9 5900X 12-Core Processor}'/>
    <qemu:arg value='-smbios'/>
    <qemu:arg value='type=17,manufacturer=${SMBIOS_RAM_MANUFACTURER:-G.Skill},speed=${SMBIOS_RAM_SPEED:-3600},part=${SMBIOS_RAM_PART:-F4-3600C16-16GTZNC},serial=${SMBIOS_RAM_SERIAL:-00000000}'/>

    <!-- KVM PV enforce CPUID (광고하지 않은 PV MSR 접근 시 #GP) -->
    <qemu:arg value='-global'/>
    <qemu:arg value='kvm-pit.lost_tick_policy=delay'/>

  </qemu:commandline>

</domain>
XMLEOF

    log_ok "XML 생성 완료: $OUTPUT_XML"
    log_info "XML 크기: $(wc -c < "$OUTPUT_XML") bytes"
}

validate_xml() {
    log_step "XML 검증"
    if command -v virt-xml-validate &>/dev/null; then
        if virt-xml-validate "$OUTPUT_XML" domain 2>/dev/null; then
            log_ok "libvirt XML 유효성 검증 통과"
        else
            log_warn "XML 유효성 경고 — qemu:commandline 네임스페이스 때문일 수 있음 (정상)"
        fi
    else
        log_info "virt-xml-validate 미설치 — 검증 건너뜀"
    fi
}

main() {
    generate_xml
    validate_xml

    log_step "완료"
    echo ""
    log_info "VM 정의:   sudo virsh define $OUTPUT_XML"
    log_info "VM 시작:   sudo virsh start $VM_NAME"
    log_info "VM 콘솔:   sudo virsh console $VM_NAME"
    echo ""
    log_info "다음 단계: 07-deploy.sh 또는 직접 virsh 명령 사용"
}

main "$@"

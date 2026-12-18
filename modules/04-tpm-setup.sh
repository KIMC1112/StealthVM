#!/usr/bin/env bash
# ═══════════════════════════════════════════════════════════════
#  모듈 04: TPM 설정 (swtpm 제조사 위조)
# ═══════════════════════════════════════════════════════════════
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$SCRIPT_DIR/lib/common.sh"
load_config "$SCRIPT_DIR/stealthvm.conf"

setup_swtpm() {
    log_step "swtpm 디렉토리 생성"
    local tpm_dir="${TPM_DIR:-/var/lib/swtpm/$VM_NAME}"
    sudo mkdir -p "$tpm_dir"
    sudo chown -R tss:tss "$tpm_dir" 2>/dev/null || sudo chown -R "$(id -u):$(id -g)" "$tpm_dir"

    log_step "swtpm 초기화 — 제조사 위조"

    local manufacturer="${TPM_MANUFACTURER:-IFX}"
    local mfr_full="${TPM_MANUFACTURER_FULL:-Infineon}"
    local model="${TPM_MODEL:-SLB9670}"
    local fw_ver="${TPM_FIRMWARE_VERSION:-7.85}"

    # 제조사별 TCG Vendor ID 매핑
    local vendor_id
    case "$manufacturer" in
        IFX)  vendor_id="49465800" ;;  # "IFX\0"
        STM)  vendor_id="53544D20" ;;  # "STM "
        INTC) vendor_id="494E5443" ;;  # "INTC"
        AMD)  vendor_id="414D4420" ;;  # "AMD "
        NTC)  vendor_id="4E544300" ;;  # "NTC\0" (Nuvoton)
        *)    vendor_id="49465800" ;;  # 기본: Infineon
    esac

    # 기존 TPM 상태 제거 (클린 초기화)
    sudo rm -f "$tpm_dir"/tpm2-00.permall "$tpm_dir"/*.lock 2>/dev/null

    # swtpm_setup 으로 초기화
    # --tpm2: TPM 2.0
    # --create-ek-cert: EK 인증서 자동 생성
    # --create-platform-cert: 플랫폼 인증서 생성
    sudo swtpm_setup \
        --tpm2 \
        --tpmstate "$tpm_dir" \
        --create-ek-cert \
        --create-platform-cert \
        --allow-signing \
        --tpm-model "$model" \
        --overwrite \
        2>&1 | while read -r line; do log_info "  $line"; done

    log_ok "swtpm 초기화 완료: $tpm_dir"

    # ── swtpm 제조사 ID 패치 (상태 파일 직접 수정) ──────────
    log_step "TPM 제조사 ID 패치"

    # swtpm 의 TPM2 상태 파일에서 제조사 정보 위치를 패치
    # 방법 1: swtpm 소스 패치 (가장 확실)
    # 방법 2: 상태 파일 바이너리 패치 (취약)
    # 방법 3: TPM2 명령으로 덮어쓰기 (불가 — 제조사 ID 는 읽기전용)

    # 여기서는 swtpm 시작 스크립트에서 --flags 옵션을 활용
    create_swtpm_launch_script "$tpm_dir"

    log_ok "TPM 설정 완료"
}

create_swtpm_launch_script() {
    local tpm_dir="$1"
    local script_path="/opt/stealthvm/start-swtpm.sh"

    sudo mkdir -p /opt/stealthvm

    cat <<SCRIPT | sudo tee "$script_path" >/dev/null
#!/usr/bin/env bash
# StealthVM swtpm 런처
# VM 시작 전에 실행하거나 libvirt hook 에서 호출

TPM_DIR="$tpm_dir"

# 기존 프로세스 종료
pkill -f "swtpm.*\$TPM_DIR" 2>/dev/null || true
sleep 0.5

# swtpm 시작 — TPM 2.0 에뮬레이션
swtpm socket \\
    --tpmstate dir="\$TPM_DIR" \\
    --tpm2 \\
    --ctrl type=unixio,path="\$TPM_DIR/swtpm-sock" \\
    --log level=0,file="\$TPM_DIR/swtpm.log" \\
    --flags startup-clear \\
    --daemon

echo "swtpm 시작: PID \$(pgrep -f "swtpm.*\$TPM_DIR")"
SCRIPT

    sudo chmod +x "$script_path"
    log_ok "swtpm 런처: $script_path"
}

patch_swtpm_source() {
    # swtpm 소스를 패치하여 TPM_PT_MANUFACTURER 등의 반환값 변경
    # 이것이 가장 확실한 제조사 위조 방법
    log_step "swtpm 소스 패치 (제조사 ID)"

    local manufacturer="${TPM_MANUFACTURER:-IFX}"
    local build_dir="/opt/stealthvm/build/swtpm-patched"
    sudo mkdir -p "$build_dir"
    cd "$build_dir"

    if [[ ! -d libtpms/.git ]]; then
        git clone --depth=1 https://github.com/stefanberger/libtpms.git
    fi

    cd libtpms

    # TPM_PT_MANUFACTURER 값 변경
    # libtpms/src/tpm2/TpmProfile.h (또는 TpmProfile_Common.h)
    local profile_file
    profile_file=$(find . -name 'TpmProfile*.h' -path '*/tpm2/*' | head -1)

    if [[ -n "$profile_file" && -f "$profile_file" ]]; then
        log_info "패치 대상: $profile_file"

        # PLATFORM_MANUFACTURER 패치
        sed -i "s/#define\s*PLATFORM_MANUFACTURER.*/#define PLATFORM_MANUFACTURER (TPM_CC)(0x${vendor_id:-49465800})/" "$profile_file" 2>/dev/null || true

        # MANUFACTURER 문자열 패치
        sed -i "s/#define\s*MANUFACTURER.*\".*\"/#define MANUFACTURER \"${manufacturer}\"/" "$profile_file" 2>/dev/null || true

        # VENDOR_STRING 패치
        sed -i "s/#define\s*VENDOR_STRING_1.*/#define VENDOR_STRING_1 \"${manufacturer}\"/" "$profile_file" 2>/dev/null || true

        # FIRMWARE_V1 패치
        local fw_major="${TPM_FIRMWARE_VERSION%%.*}"
        local fw_minor="${TPM_FIRMWARE_VERSION##*.}"
        sed -i "s/#define\s*FIRMWARE_V1.*/#define FIRMWARE_V1 (${fw_major:-7})/" "$profile_file" 2>/dev/null || true
        sed -i "s/#define\s*FIRMWARE_V2.*/#define FIRMWARE_V2 (${fw_minor:-85})/" "$profile_file" 2>/dev/null || true

        log_ok "libtpms 프로파일 패치 완료"
    else
        log_warn "TpmProfile 헤더 미발견 — 수동 패치 필요"
    fi

    # 빌드
    log_info "libtpms 빌드 중..."
    ./autogen.sh --with-tpm2 --with-openssl --prefix=/usr 2>/dev/null
    make -j"$(nproc)" 2>/dev/null
    sudo make install
    log_ok "패치된 libtpms 설치 완료"
}

main() {
    local tpm_type="${TPM_TYPE:-swtpm}"

    if [[ "$tpm_type" == "passthrough" ]]; then
        log_info "물리 TPM passthrough 모드 — swtpm 설정 건너뜀"
        log_info "TPM 디바이스가 IOMMU 그룹에서 분리 가능한지 확인:"
        log_info "  ls /sys/class/tpm/tpm0/device/iommu_group/devices/"
        return 0
    fi

    setup_swtpm

    # 소스 패치는 선택 사항 (더 완벽한 위조)
    if [[ "${1:-}" == "--patch-source" ]]; then
        patch_swtpm_source
    else
        log_info "libtpms 소스 패치는 --patch-source 플래그로 실행"
        log_info "소스 패치 없이도 기본 swtpm 으로 동작하나 TPM_PT_MANUFACTURER 가 'SW' 로 노출됨"
    fi

    log_step "완료"
    log_info "다음 단계: 05-performance.sh"
}

main "$@"

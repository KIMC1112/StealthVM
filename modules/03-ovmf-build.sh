#!/usr/bin/env bash
# ═══════════════════════════════════════════════════════════════
#  모듈 03: 커스텀 OVMF 빌드 (ACPI OEM ID 패치)
#  BOCHS/BXPC 시그니처를 실제 OEM 값으로 교체
# ═══════════════════════════════════════════════════════════════
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$SCRIPT_DIR/lib/common.sh"
load_config "$SCRIPT_DIR/stealthvm.conf"

BUILD_DIR="/opt/stealthvm/build"
EDK2_DIR="$BUILD_DIR/edk2"
OUTPUT_DIR="/opt/stealthvm/ovmf"

install_build_deps() {
    detect_distro
    log_step "OVMF 빌드 의존성 설치"

    case "$DISTRO" in
        arch)
            $PKG_INSTALL nasm iasl python git base-devel
            ;;
        debian)
            $PKG_INSTALL nasm iasl python3 python3-distutils \
                         git build-essential uuid-dev
            ;;
        fedora)
            $PKG_INSTALL nasm iasl python3 git gcc gcc-c++ make \
                         libuuid-devel
            ;;
    esac
}

clone_edk2() {
    log_step "edk2 소스 클론"
    sudo mkdir -p "$BUILD_DIR"
    sudo chown "$(id -u):$(id -g)" "$BUILD_DIR"

    if [[ -d "$EDK2_DIR/.git" ]]; then
        log_info "기존 edk2 소스 갱신"
        cd "$EDK2_DIR"
        git pull --ff-only 2>/dev/null || true
        git submodule update --init --recursive
    else
        git clone --depth=1 https://github.com/tianocore/edk2.git "$EDK2_DIR"
        cd "$EDK2_DIR"
        git submodule update --init --recursive
    fi
    log_ok "edk2 소스 준비 완료"
}

patch_acpi_oem() {
    log_step "ACPI OEM ID 패치 — BOCHS/BXPC → ${ACPI_OEM_ID}/${ACPI_OEM_TABLE_ID}"
    cd "$EDK2_DIR"

    local oem_id="${ACPI_OEM_ID:-ALASKA}"
    local oem_table="${ACPI_OEM_TABLE_ID:-A M I }"
    local creator="${ACPI_CREATOR_ID:-AMI }"

    # OEM ID 는 정확히 6바이트, OEM Table ID 는 8바이트, Creator ID 는 4바이트
    # 패딩 추가
    oem_id=$(printf '%-6s' "$oem_id")
    oem_table=$(printf '%-8s' "$oem_table")
    creator=$(printf '%-4s' "$creator")

    # ── OvmfPkg 내 ACPI 테이블 소스 패치 ───────────────────
    log_info "DSDT/SSDT/FADT 패치 중..."

    # ASL 파일에서 OEM ID 교체 (BOCHS → 타겟)
    find OvmfPkg/ -name '*.asl' -o -name '*.aslc' -o -name '*.c' -o -name '*.h' | \
    while read -r f; do
        if grep -qE '(BOCHS|BXPC|BXDSDT|BXSSDTSU|BXSSDT|BXFADT)' "$f" 2>/dev/null; then
            sed -i \
                -e "s/\"BOCHS \"/\"${oem_id}\"/g" \
                -e "s/\"BOCHS\"/\"${oem_id}\"/g" \
                -e "s/\"BXPC    \"/\"${oem_table}\"/g" \
                -e "s/\"BXPC\"/\"${creator}\"/g" \
                -e "s/\"BXDSDT  \"/\"${oem_table}\"/g" \
                -e "s/\"BXSSDTSU\"/\"${oem_table}\"/g" \
                -e "s/\"BXSSDT  \"/\"${oem_table}\"/g" \
                -e "s/\"BXFADT  \"/\"${oem_table}\"/g" \
                "$f"
            log_info "  패치됨: $f"
        fi
    done

    # QEMU 하드웨어 모델 문자열 교체
    find OvmfPkg/ MdePkg/ -name '*.c' -o -name '*.h' | \
    while read -r f; do
        if grep -qE '(QEMU|Standard PC|BOCHS)' "$f" 2>/dev/null; then
            sed -i \
                -e 's/QEMU Standard PC/ASUS System Product/g' \
                -e 's/QEMU/ASUS/g' \
                "$f" 2>/dev/null || true
        fi
    done

    log_ok "ACPI OEM ID 패치 완료"
}

patch_smbios_defaults() {
    log_step "OVMF 기본 SMBIOS 문자열 패치"
    cd "$EDK2_DIR"

    # OVMF 가 EFI 에 노출하는 기본 SMBIOS 값 교체
    # (QEMU -smbios 옵션이 우선하지만 fallback 값도 클린하게)
    find OvmfPkg/ -name '*.c' -o -name '*.h' | \
    while read -r f; do
        sed -i \
            -e 's/"EFI Development Kit II \/ OVMF"/"American Megatrends Inc."/g' \
            -e 's/"EDK II"/"AMI"/g' \
            -e 's/"OVMF"/"UEFI"/g' \
            "$f" 2>/dev/null || true
    done

    log_ok "SMBIOS 기본값 패치 완료"
}

build_ovmf() {
    log_step "OVMF 빌드 시작"
    cd "$EDK2_DIR"

    # 빌드 환경 초기화
    source edksetup.sh

    # BaseTools 빌드
    make -C BaseTools -j"$(nproc)"

    # OVMF 빌드 — Secure Boot + TPM + SMM
    build \
        -a X64 \
        -t GCC5 \
        -p OvmfPkg/OvmfPkgX64.dsc \
        -b RELEASE \
        -D TPM2_ENABLE \
        -D SECURE_BOOT_ENABLE \
        -D SMM_REQUIRE \
        -D NETWORK_IP6_ENABLE \
        -D FD_SIZE_4MB \
        -j "$BUILD_DIR/build.log" \
        -n "$(nproc)"

    # 결과물 복사
    sudo mkdir -p "$OUTPUT_DIR"
    local fw_dir="$EDK2_DIR/Build/OvmfX64/RELEASE_GCC5/FV"
    sudo cp "$fw_dir/OVMF_CODE.fd" "$OUTPUT_DIR/OVMF_CODE.fd"
    sudo cp "$fw_dir/OVMF_VARS.fd" "$OUTPUT_DIR/OVMF_VARS.fd"

    log_ok "OVMF 빌드 완료:"
    log_ok "  CODE: $OUTPUT_DIR/OVMF_CODE.fd"
    log_ok "  VARS: $OUTPUT_DIR/OVMF_VARS.fd"
}

enroll_secureboot_keys() {
    log_step "Secure Boot 키 등록 (MS 키)"

    local vars_template="$OUTPUT_DIR/OVMF_VARS.fd"
    local keys_dir="$BUILD_DIR/secureboot-keys"
    mkdir -p "$keys_dir"
    cd "$keys_dir"

    # Microsoft Secure Boot 키 다운로드
    local ms_base="https://raw.githubusercontent.com/microsoft/secureboot_objects/main"
    wget -q "$ms_base/MicCorUEFCA2011_2011-06-27.crt" -O MsUefiCa.crt 2>/dev/null || true
    wget -q "$ms_base/MicWinProPCA2011_2011-10-19.crt" -O MsWinPca.crt 2>/dev/null || true
    wget -q "$ms_base/MicCorKEKCA2011_2011-06-24.crt" -O MsKek.crt 2>/dev/null || true

    log_info "Secure Boot 키 등록은 VM 첫 부팅 시 OVMF Setup 에서 수행"
    log_info "또는 virt-fw-vars 도구로 VARS 에 직접 주입 가능"
    log_ok "Secure Boot 키 준비 완료"
}

main() {
    if [[ "${OVMF_BUILD_CUSTOM:-false}" != "true" ]]; then
        log_info "OVMF 커스텀 빌드 비활성 (stealthvm.conf: OVMF_BUILD_CUSTOM=true 로 변경)"
        log_info "시스템 OVMF 사용: /usr/share/OVMF/ 또는 /usr/share/edk2/ovmf/"
        return 0
    fi

    install_build_deps
    clone_edk2
    patch_acpi_oem
    patch_smbios_defaults
    build_ovmf
    enroll_secureboot_keys

    log_step "완료"
    log_info "다음 단계: 04-tpm-setup.sh"
}

main "$@"

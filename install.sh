#!/usr/bin/env bash
# ═══════════════════════════════════════════════════════════════
#  StealthVM — 안티디텍트 VM 자동 구축 도구
#  Anti-cheat(VGK/EAC) 비탐지 KVM/QEMU VM 환경 구축
# ═══════════════════════════════════════════════════════════════
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"

VERSION="1.0.0"

show_banner() {
    echo -e "${CYAN}"
    cat <<'BANNER'
  ____  _             _ _   _  __     ____  __
 / ___|| |_ ___  __ _| | |_| |_\ \   / /  \/  |
 \___ \| __/ _ \/ _` | | __| '_ \ \ / /| |\/| |
  ___) | ||  __/ (_| | | |_| | | \ V / | |  | |
 |____/ \__\___|\__,_|_|\__|_| |_|\_/  |_|  |_|
BANNER
    echo -e "${NC}"
    echo -e "  ${BOLD}Anti-Detect VM Builder v${VERSION}${NC}"
    echo -e "  VGK/EAC bypass KVM/QEMU 환경 자동 구축"
    echo ""
}

show_menu() {
    echo -e "  ${BOLD}═══ 메인 메뉴 ═══${NC}"
    echo ""
    echo -e "  ${GREEN}1)${NC}  전체 자동 설치 (1~7 순차 실행)"
    echo -e "  ${GREEN}2)${NC}  기본 패키지 설치"
    echo -e "  ${GREEN}3)${NC}  IOMMU / VFIO 설정"
    echo -e "  ${GREEN}4)${NC}  커스텀 OVMF 빌드 (ACPI 패치)"
    echo -e "  ${GREEN}5)${NC}  TPM 설정"
    echo -e "  ${GREEN}6)${NC}  성능 최적화 (CPU 핀닝/hugepages)"
    echo -e "  ${GREEN}7)${NC}  안티디텍트 XML 생성"
    echo -e "  ${GREEN}8)${NC}  VM 배포 (디스크 생성 + 시작)"
    echo -e "  ${GREEN}9)${NC}  KVM 소스 패치 (고급)"
    echo ""
    echo -e "  ${YELLOW}t)${NC}  IOMMU 그룹 확인"
    echo -e "  ${YELLOW}c)${NC}  CPU 토폴로지 확인"
    echo -e "  ${YELLOW}d)${NC}  현재 SMBIOS/DMI 덤프 (물리 머신 값 확인용)"
    echo ""
    echo -e "  ${RED}q)${NC}  종료"
    echo ""
}

check_config() {
    if [[ ! -f "$SCRIPT_DIR/stealthvm.conf" ]]; then
        log_warn "설정 파일 없음"
        log_info "stealthvm.conf.example → stealthvm.conf 복사 후 편집 필요"
        echo ""
        read -rp "  기본 설정으로 복사할까요? [Y/n] " yn
        case "${yn:-Y}" in
            [Yy]*)
                cp "$SCRIPT_DIR/stealthvm.conf.example" "$SCRIPT_DIR/stealthvm.conf"
                log_ok "stealthvm.conf 생성됨 — 환경에 맞게 편집하세요"
                log_info "편집: nano $SCRIPT_DIR/stealthvm.conf"
                ;;
            *)
                die "설정 파일 없이 계속할 수 없습니다"
                ;;
        esac
    fi
}

run_module() {
    local module="$1"
    local script="$SCRIPT_DIR/modules/${module}"
    shift

    if [[ -f "$script" ]]; then
        log_step "모듈 실행: $module"
        bash "$script" "$@"
    else
        log_err "모듈 없음: $script"
    fi
}

full_install() {
    log_step "전체 자동 설치 시작"
    echo ""
    echo -e "  ${YELLOW}실행 순서:${NC}"
    echo "  1. 기본 패키지 설치"
    echo "  2. IOMMU / VFIO 설정"
    echo "  3. 커스텀 OVMF 빌드"
    echo "  4. TPM 설정"
    echo "  5. 성능 최적화"
    echo "  6. 안티디텍트 XML 생성"
    echo "  7. VM 배포"
    echo ""
    read -rp "  계속? [Y/n] " yn
    case "${yn:-Y}" in
        [Yy]*)
            run_module "01-base-setup.sh"
            echo ""; echo "═══════════════════════════════════════════════"
            echo "⚠  IOMMU/VFIO 설정 후 재부팅이 필요합니다."
            echo "  재부팅 후 install.sh 를 다시 실행하여 나머지 단계를 진행하세요."
            echo "═══════════════════════════════════════════════"
            read -rp "  IOMMU 설정을 지금 진행할까요? [Y/n] " yn2
            case "${yn2:-Y}" in
                [Yy]*)
                    run_module "02-iommu-vfio.sh"
                    echo ""
                    log_warn "재부팅 후 다시 install.sh 실행 → 메뉴 4번부터 진행"
                    ;;
            esac
            ;;
    esac
}

dump_smbios() {
    log_step "현재 시스템 SMBIOS/DMI 정보"
    echo ""

    if command -v dmidecode &>/dev/null; then
        echo "─── Type 0 (BIOS) ───"
        sudo dmidecode -t 0 2>/dev/null | grep -E '^\s+(Vendor|Version|Release Date|BIOS Revision)'
        echo ""
        echo "─── Type 1 (System) ───"
        sudo dmidecode -t 1 2>/dev/null | grep -E '^\s+(Manufacturer|Product Name|Version|Serial Number|UUID|Family)'
        echo ""
        echo "─── Type 2 (Baseboard) ───"
        sudo dmidecode -t 2 2>/dev/null | grep -E '^\s+(Manufacturer|Product Name|Version|Serial Number)'
        echo ""
        echo "─── Type 3 (Chassis) ───"
        sudo dmidecode -t 3 2>/dev/null | grep -E '^\s+(Manufacturer|Type|Version|Serial Number)'
        echo ""
        echo "─── Type 17 (Memory) ───"
        sudo dmidecode -t 17 2>/dev/null | grep -E '^\s+(Manufacturer|Part Number|Serial Number|Speed|Size)' | head -8
        echo ""
        log_info "위 값을 stealthvm.conf 의 SMBIOS_* 항목에 복사하세요"
    else
        log_warn "dmidecode 미설치 — sudo apt install dmidecode"
    fi
}

main() {
    show_banner

    # root 확인 (일부 모듈만 root 필요)
    if [[ $EUID -eq 0 ]]; then
        log_warn "일부 모듈은 root 없이도 실행 가능 — 필요시 sudo 를 자동 사용합니다"
    fi

    check_config

    while true; do
        show_menu
        read -rp "  선택 [1-9/t/c/d/q]: " choice
        echo ""

        case "$choice" in
            1) full_install ;;
            2) run_module "01-base-setup.sh" ;;
            3) run_module "02-iommu-vfio.sh" ;;
            4) run_module "03-ovmf-build.sh" ;;
            5) run_module "04-tpm-setup.sh" ;;
            6) run_module "05-performance.sh" ;;
            7) run_module "06-xml-generate.sh" ;;
            8) run_module "07-deploy.sh" ;;
            9) run_module "08-kvm-patch.sh" ;;
            t) detect_cpu; list_iommu_groups ;;
            c) lscpu -e 2>/dev/null || lscpu ;;
            d) dump_smbios ;;
            q) echo "  종료"; exit 0 ;;
            *) log_warn "잘못된 선택: $choice" ;;
        esac

        echo ""
        read -rp "  계속하려면 Enter..." _
        echo ""
    done
}

# 직접 실행 모드 (인자가 있으면 메뉴 없이 실행)
if [[ $# -gt 0 ]]; then
    case "$1" in
        --full)     check_config; full_install ;;
        --module)   check_config; run_module "${2:?모듈 이름 필요}" "${@:3}" ;;
        --dump)     dump_smbios ;;
        --version)  echo "StealthVM v${VERSION}" ;;
        --help|-h)
            echo "사용법: $0 [옵션]"
            echo "  (인자 없음)   대화형 메뉴"
            echo "  --full        전체 자동 설치"
            echo "  --module NAME 개별 모듈 실행"
            echo "  --dump        SMBIOS 정보 덤프"
            echo "  --version     버전 표시"
            ;;
        *) log_err "알 수 없는 옵션: $1"; exit 1 ;;
    esac
else
    main
fi

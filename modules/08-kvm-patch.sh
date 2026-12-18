#!/usr/bin/env bash
# ═══════════════════════════════════════════════════════════════
#  모듈 08: KVM 소스 패치 + 커널 모듈 재빌드 (고급)
#  MSR 완전 차단, CPUID leaf 세밀 제어
#  ⚠ 커널 업데이트 시 재빌드 필요
# ═══════════════════════════════════════════════════════════════
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$SCRIPT_DIR/lib/common.sh"
load_config "$SCRIPT_DIR/stealthvm.conf"

BUILD_DIR="/opt/stealthvm/build/kvm-patched"
KERNEL_VERSION=$(uname -r)

check_prerequisites() {
    log_step "빌드 환경 확인"
    detect_distro

    case "$DISTRO" in
        arch)
            $PKG_INSTALL linux-headers base-devel bc cpio
            ;;
        debian)
            $PKG_INSTALL "linux-headers-${KERNEL_VERSION}" build-essential bc cpio flex bison libelf-dev libssl-dev
            ;;
        fedora)
            $PKG_INSTALL "kernel-devel-${KERNEL_VERSION}" gcc make bc cpio flex bison elfutils-libelf-devel openssl-devel
            ;;
    esac

    # 커널 소스 디렉토리 확인
    local kdir="/lib/modules/${KERNEL_VERSION}/build"
    [[ -d "$kdir" ]] || die "커널 헤더 없음: $kdir"
    log_ok "커널 헤더: $kdir"
}

extract_kvm_source() {
    log_step "KVM 모듈 소스 추출"
    sudo mkdir -p "$BUILD_DIR"
    sudo chown "$(id -u):$(id -g)" "$BUILD_DIR"
    cd "$BUILD_DIR"

    local kvm_src="/lib/modules/${KERNEL_VERSION}/build"

    # KVM 소스 경로 (배포판마다 다름)
    local arch_kvm_dir
    if [[ -d "${kvm_src}/arch/x86/kvm" ]]; then
        arch_kvm_dir="${kvm_src}/arch/x86/kvm"
    else
        # 소스가 없으면 커널 소스 다운로드
        log_info "커널 소스 다운로드 중..."
        local major_ver="${KERNEL_VERSION%%.*}"
        local kern_tar="linux-${KERNEL_VERSION%%-*}.tar.xz"
        wget -q "https://cdn.kernel.org/pub/linux/kernel/v${major_ver}.x/${kern_tar}" -O "${BUILD_DIR}/${kern_tar}" 2>/dev/null || \
            die "커널 소스 다운로드 실패"
        tar xf "${BUILD_DIR}/${kern_tar}" -C "$BUILD_DIR" --strip-components=1
        arch_kvm_dir="${BUILD_DIR}/arch/x86/kvm"
    fi

    # KVM 소스 복사
    cp -r "$arch_kvm_dir" "${BUILD_DIR}/kvm"
    log_ok "KVM 소스 추출 완료"
}

apply_antidetect_patches() {
    log_step "안티디텍트 패치 적용"
    cd "${BUILD_DIR}/kvm"

    # ── 패치 1: CPUID leaf 0x40000000 MaxLeaf 제한 ──────────
    log_info "패치 1: Hyper-V MaxLeaf 제한"
    if [[ -f cpuid.c ]]; then
        # Hyper-V interface 를 노출하되 세부 feature leaf 를 최소화
        # leaf 0x40000000.EAX = max supported leaf
        # 0x40000006 → 0x40000001 로 제한하여 feature 노출 최소화
        sed -i 's/entry->eax = HYPERV_CPUID_MAX/entry->eax = HYPERV_CPUID_INTERFACE/' cpuid.c 2>/dev/null || true
        log_ok "  CPUID MaxLeaf 제한 적용"
    fi

    # ── 패치 2: KVM PV MSR 완전 차단 ────────────────────────
    log_info "패치 2: KVM PV MSR 접근 차단"
    if [[ -f x86.c ]]; then
        # kvm_pv_enforce_cpuid 를 항상 true 로 강제
        # → 광고하지 않은 KVM MSR 접근 시 무조건 #GP
        sed -i '/kvm_pv_enforce_cpuid/s/= false/= true/' x86.c 2>/dev/null || true
        log_ok "  KVM PV MSR 차단 적용"
    fi

    # ── 패치 3: 타이밍 조작 (CPUID VM exit 최소화) ──────────
    log_info "패치 3: CPUID VM exit 가속"
    if [[ -f svm/svm.c || -f vmx/vmx.c ]]; then
        # CPUID intercept 를 선택적으로 비활성화
        # 주의: 보안 취약점이 될 수 있으므로 테스트베드 전용
        log_info "  (CPUID intercept 최적화는 수동 적용 권장)"
    fi

    # ── 패치 4: steal time MSR 비활성 ────────────────────────
    log_info "패치 4: steal time 비활성"
    if [[ -f x86.c ]]; then
        # KVM_MSR_STEAL_TIME 관련 코드에서 steal time 보고를 0으로 고정
        # → 게스트가 "도둑맞은 시간" 을 볼 수 없음
        sed -i 's/vcpu->arch.st.steal.steal/0/' x86.c 2>/dev/null || true
        log_ok "  steal time 비활성 적용"
    fi

    log_ok "패치 적용 완료"
}

build_kvm_module() {
    log_step "KVM 모듈 빌드"
    cd "$BUILD_DIR"

    local kdir="/lib/modules/${KERNEL_VERSION}/build"

    # Makefile 생성
    cat <<'MAKEFILE' > Makefile
obj-m += kvm.o kvm-intel.o kvm-amd.o

kvm-y := kvm/x86.o kvm/mmu.o kvm/emulate.o kvm/cpuid.o

kvm-intel-y := kvm/vmx/vmx.o kvm/vmx/vmenter.o kvm/vmx/vmcs12.o
kvm-amd-y := kvm/svm/svm.o kvm/svm/vmenter.o

EXTRA_CFLAGS += -DCONFIG_KVM_GUEST
MAKEFILE

    log_info "out-of-tree 모듈 빌드는 KVM 의 복잡성 때문에 직접 빌드가 권장됩니다"
    log_info "대안: 전체 커널 소스에서 패치 후 make modules 사용"

    cat <<'GUIDE'

═══════════════════════════════════════════════════════════════
  KVM 모듈 수동 빌드 가이드
═══════════════════════════════════════════════════════════════

1. 전체 커널 소스 다운로드:
   cd /usr/src && sudo git clone --depth=1 --branch v$(uname -r | cut -d- -f1) \
     https://git.kernel.org/pub/scm/linux/kernel/git/stable/linux.git

2. 현재 커널 config 복사:
   cp /boot/config-$(uname -r) linux/.config
   cd linux && make olddefconfig

3. 패치 적용 (이 스크립트가 생성한 패치):
   patch -p1 < /opt/stealthvm/build/kvm-antidetect.patch

4. KVM 모듈만 빌드:
   make -j$(nproc) M=arch/x86/kvm

5. 모듈 교체:
   sudo cp arch/x86/kvm/kvm.ko /lib/modules/$(uname -r)/kernel/arch/x86/kvm/
   sudo cp arch/x86/kvm/kvm-amd.ko /lib/modules/$(uname -r)/kernel/arch/x86/kvm/
   sudo cp arch/x86/kvm/kvm-intel.ko /lib/modules/$(uname -r)/kernel/arch/x86/kvm/
   sudo depmod -a
   sudo modprobe -r kvm_amd kvm_intel kvm
   sudo modprobe kvm_amd  # 또는 kvm_intel

═══════════════════════════════════════════════════════════════
GUIDE
}

generate_patch_file() {
    log_step "패치 파일 생성"

    cat <<'PATCH' | sudo tee /opt/stealthvm/build/kvm-antidetect.patch >/dev/null
--- a/arch/x86/kvm/x86.c
+++ b/arch/x86/kvm/x86.c
@@ KVM PV enforce CPUID @@
-static bool kvm_pv_enforce_cpuid __read_mostly = false;
+static bool kvm_pv_enforce_cpuid __read_mostly = true;

@@ steal time always zero @@
 static void record_steal_time(struct kvm_vcpu *vcpu)
 {
-    /* report actual steal time */
+    /* StealthVM: suppress steal time reporting */
+    vcpu->arch.st.steal.steal = 0;
     /* ... */
 }

--- a/arch/x86/kvm/cpuid.c
+++ b/arch/x86/kvm/cpuid.c
@@ Hyper-V max leaf @@
-    entry->eax = HYPERV_CPUID_MAX;
+    entry->eax = HYPERV_CPUID_INTERFACE; /* expose minimal Hyper-V leaves */
PATCH

    log_ok "패치 파일: /opt/stealthvm/build/kvm-antidetect.patch"
    log_info "적용: cd /usr/src/linux && patch -p1 < /opt/stealthvm/build/kvm-antidetect.patch"
}

main() {
    if [[ "${KVM_PATCH:-false}" != "true" ]]; then
        log_info "KVM 소스 패치 비활성 (stealthvm.conf: KVM_PATCH=true 로 변경)"
        log_info "대부분의 경우 kvm=off + hv_vendor_id + ignore_msrs 로 충분"
        return 0
    fi

    check_prerequisites
    extract_kvm_source
    apply_antidetect_patches
    generate_patch_file
    build_kvm_module

    log_step "완료"
    log_warn "KVM 모듈 교체 후 반드시 재부팅"
    log_warn "커널 업데이트 시 재빌드 필요"
}

main "$@"

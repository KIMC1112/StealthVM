[한국어](README.md) | [简体中文](README.zh-CN.md)

# StealthVM

**Anti-Detect VM Builder** — 안티치트(VGK/EAC) 비탐지 KVM/QEMU 가상 머신 자동 구축 도구

> 커널 보안 연구·안티치트 견고성 분석을 위한 테스트베드 환경 구축 자동화

## Overview

기존 도구(AutoVirt 등)가 커버하지 못하는 **8대 VM 탐지 축**을 모두 대응합니다:

| 탐지 축 | 대응 | 모듈 |
|---------|------|------|
| CPUID (hypervisor bit, vendor) | KVM 숨김 + Hyper-V enlightenment | XML Generator |
| MSR (KVM 전용 레지스터) | ignore_msrs + PV enforce | Base Setup |
| 타이밍 (RDTSC VM exit) | CPU 핀닝 + hugepages + TSC passthrough | Performance |
| 하드웨어 (PCI/USB) | GPU/NVMe/NIC/USB 풀 passthrough | XML Generator |
| 펌웨어 (SMBIOS/ACPI/DMI) | SMBIOS 위조 + OVMF ACPI OEM 패치 | OVMF Build + XML |
| 레지스트리/WMI | 게스트 클린업 스크립트 | Guest Scripts |
| TPM/측정부팅 | swtpm 제조사 위조 + 물리 TPM passthrough | TPM Setup |
| 메모리/하이퍼바이저 | Hyper-V 행세 + KVM 소스 패치 | KVM Patch |

## Quick Start

```bash
# 1. 클론
git clone https://github.com/Ranile053/StealthVM.git
cd StealthVM

# 2. 설정 파일 생성 및 편집
cp stealthvm.conf.example stealthvm.conf
nano stealthvm.conf    # 하드웨어에 맞게 수정

# 3. 실행 (대화형 메뉴)
chmod +x install.sh
./install.sh

# 또는 전체 자동 설치
sudo ./install.sh --full
```

## Requirements

### 하드웨어
- **CPU**: AMD-V (SVM) 또는 Intel VT-x + VT-d (IOMMU) 지원
- **GPU**: 패스스루용 별도 dGPU (NVIDIA/AMD) + 호스트용 iGPU 또는 2nd GPU
- **RAM**: 32GB+ 권장 (게스트 16GB + 호스트 + hugepages)
- **저장장치**: NVMe SSD ×2 권장 (각각 호스트/게스트 전용)

### 소프트웨어
- **OS**: Arch Linux (기본), Debian/Ubuntu, Fedora, openSUSE
- **커널**: Linux 5.15+ (VFIO, hugepages 지원)

## Project Structure

```
StealthVM/
├── install.sh                 # 메인 런처 (대화형 메뉴)
├── stealthvm.conf.example     # 설정 파일 템플릿
├── lib/
│   └── common.sh              # 공통 유틸리티
├── modules/
│   ├── 01-base-setup.sh       # KVM/QEMU/libvirt 패키지 설치
│   ├── 02-iommu-vfio.sh       # IOMMU + VFIO 설정 + initramfs
│   ├── 03-ovmf-build.sh       # 커스텀 OVMF 빌드 (ACPI OEM 패치)
│   ├── 04-tpm-setup.sh        # swtpm 설정 + 제조사 위조
│   ├── 05-performance.sh      # CPU 핀닝, hugepages, 거버너
│   ├── 06-xml-generate.sh     # 안티디텍트 libvirt XML 생성기
│   ├── 07-deploy.sh           # VM 디스크 생성 + 정의 + 시작
│   └── 08-kvm-patch.sh        # KVM 소스 패치 (고급)
├── templates/
│   └── hooks/
│       └── qemu               # libvirt QEMU 훅 스크립트
├── guest/
│   ├── verify.ps1             # 게스트 내 탐지 벡터 검증
│   └── cleanup.ps1            # 게스트 VM 아티팩트 제거
└── docs/
    └── DETECTION-VECTORS.md   # 탐지 벡터 상세 문서
```

## Modules

### 01 — Base Setup
KVM, QEMU, libvirt, swtpm 등 기본 패키지를 설치하고 KVM 모듈 옵션(`ignore_msrs`, `report_ignored_msrs`)을 설정합니다.

### 02 — IOMMU / VFIO
IOMMU 커널 파라미터, VFIO 모듈 로딩, GPU vfio-pci 바인딩, initramfs 갱신을 자동화합니다. CPU 격리(`isolcpus`)와 hugepages 커널 파라미터도 여기서 설정합니다.

### 03 — Custom OVMF Build
edk2 소스에서 OVMF 를 직접 빌드합니다. **핵심**: ACPI 테이블의 OEM ID 를 `BOCHS`/`BXPC` 에서 실제 OEM 값(`ALASKA`/`AMI` 등)으로 패치합니다. Secure Boot + TPM 2.0 + SMM 활성화.

### 04 — TPM Setup
swtpm 초기화 및 제조사 ID 위조를 수행합니다. 옵션으로 libtpms 소스를 패치하여 `TPM_PT_MANUFACTURER` 반환값을 실제 TPM 칩 벤더(Infineon/STMicro/Intel/AMD)로 변경합니다.

### 05 — Performance
CPU 핀닝(vcpupin), hugepages 할당, IRQ 어피니티 조정, CPU 거버너 설정, cgroup 슬라이스 생성을 수행합니다. **타이밍 사이드채널 완화**의 핵심 모듈입니다.

### 06 — XML Generator (핵심)
모든 안티디텍트 설정이 반영된 완전한 libvirt 도메인 XML 을 생성합니다:
- SMBIOS 전체 위조 (Type 0/1/2/3/4/17)
- Hyper-V enlightenment 전체 활성화
- KVM hidden state
- CPU host-passthrough + invtsc
- GPU/NVMe/NIC/USB passthrough
- TPM 2.0 (swtpm 또는 passthrough)
- virtio 디바이스 완전 제거
- `nodefaults` + 최소 에뮬레이션

### 07 — Deploy
가상 디스크 생성, swtpm 시작, VM 도메인 정의, libvirt 훅 설치, Windows ISO 연결, VM 시작을 자동화합니다.

### 08 — KVM Patch (고급)
KVM 소스 패치 가이드를 제공합니다:
- CPUID Hyper-V MaxLeaf 제한
- KVM PV MSR 완전 차단 (enforce_cpuid = true)
- steal time 보고 비활성화

## Guest Scripts

Windows 게스트에서 실행하는 PowerShell 스크립트:

### verify.ps1
VM 탐지 벡터 10개 축을 자동 점검하고 통과율을 표시합니다:
- SMBIOS/WMI, ACPI 테이블, PCI 디바이스, 디스크/네트워크
- 레지스트리, 드라이버, TPM, Secure Boot, 타이밍

### cleanup.ps1
VM 아티팩트를 자동 제거합니다:
- VirtIO/QEMU 드라이버 잔여물
- 레지스트리 VM 흔적
- Guest Agent 서비스
- 유령 디바이스/드라이버 패키지

## Configuration

`stealthvm.conf.example` 을 복사하여 편집합니다. 주요 설정:

```bash
# 물리 머신의 dmidecode 출력으로 채울 것
SMBIOS_SYS_MANUFACTURER="ASUSTeK COMPUTER INC."
SMBIOS_SYS_PRODUCT="ROG STRIX B550-F GAMING"

# GPU passthrough BDF (lspci -nn | grep VGA)
GPU_PCI="01:00.0"

# NVMe passthrough (lspci -nn | grep NVMe)
NVME_PCI="03:00.0"

# CPU 핀닝 (lscpu -e 로 토폴로지 확인)
GUEST_CPUS="4-11"
HOST_CPUS="0-3"
```

## vs AutoVirt

| 기능 | AutoVirt | StealthVM |
|------|:--------:|:---------:|
| 패키지 설치 | ✅ | ✅ |
| GPU passthrough | ✅ | ✅ |
| CPUID 숨김 | ✅ | ✅ |
| **SMBIOS 위조** | ❌ | ✅ |
| **ACPI OEM 패치** | ❌ | ✅ |
| **Hyper-V enlightenment** | ❌ | ✅ |
| **NVMe/NIC/USB passthrough** | ❌ | ✅ |
| **CPU 핀닝/hugepages** | ❌ | ✅ |
| **TPM 제조사 위조** | ⚠️ 기초 | ✅ |
| **KVM 소스 패치** | ❌ | ✅ |
| **게스트 검증/클린업** | ❌ | ✅ |
| **libvirt 훅** | ❌ | ✅ |

## Disclaimer

이 도구는 **커널 보안 연구, 안티치트 견고성 분석, 가상화 보안 연구** 목적으로 제작되었습니다. 연구자가 완전히 통제하는 격리 테스트베드 환경에서의 사용을 전제합니다.

## License

GPL-3.0

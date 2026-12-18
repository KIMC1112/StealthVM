# VM Detection Vectors — 안티치트 탐지 벡터 상세

## 탐지 축 × 안티치트 매트릭스

| 탐지 벡터 | Vanguard (vgk.sys) | EAC (EasyAntiCheat_EOS.sys) | StealthVM 대응 |
|-----------|:------------------:|:---------------------------:|:--------------:|
| CPUID leaf 0x1 ECX[31] | ✅ 검사 | ✅ 검사 | `kvm=off` + Hyper-V |
| CPUID leaf 0x40000000 | ✅ 벤더 확인 | ✅ 벤더 확인 | `hv_vendor_id` |
| KVM MSR (0x4B564D00) | ✅ 직접 읽기 | ⚠️ 간접 | `ignore_msrs` + `kvm=off` |
| RDTSC 타이밍 | ✅ 통계 분석 | ⚠️ 기본 | CPU 핀닝 + hugepages |
| SMBIOS Model/Mfr | ✅ WMI 쿼리 | ✅ WMI 쿼리 | 전체 SMBIOS 위조 |
| ACPI OEM ID | ✅ 레지스트리 | ✅ 레지스트리 | OVMF 소스 패치 |
| PCI VirtIO (1AF4) | ✅ 디바이스 열거 | ✅ 디바이스 열거 | 풀 passthrough |
| 디스크 모델 | ✅ WMI | ✅ WMI | NVMe passthrough |
| MAC 프리픽스 (52:54:00) | ✅ | ✅ | NIC passthrough / 실제 OUI |
| TPM 제조사 | ⚠️ | ✅ 심층 | swtpm 패치 / 물리 TPM |
| TPM EK 인증서 | ⚠️ | ✅ 가능 | 물리 TPM passthrough |
| 측정부팅 로그 | ⚠️ SecureBoot 필수 | ✅ TCG 로그 파싱 | 물리 TPM |
| 드라이버 열거 | ✅ vioscsi 등 | ✅ | virtio 드라이버 제거 |
| 레지스트리 아티팩트 | ✅ | ✅ | cleanup.ps1 |

## CPUID 탐지 상세

```
Leaf 0x00000001.ECX[31] — Hypervisor Present Bit
├─ 0 = bare metal (또는 숨김)
└─ 1 = hypervisor 존재
    └─ Leaf 0x40000000 에서 벤더 확인
        ├─ "KVMKVMKVM\0\0\0" = KVM
        ├─ "Microsoft Hv" = Hyper-V (허용됨)
        ├─ "VMwareVMware" = VMware
        └─ "XenVMMXenVMM" = Xen

StealthVM 전략:
  kvm=off → KVM 시그니처 완전 제거
  + hv_vendor_id=AuthenticAMD → Hyper-V 벤더 위장
  + hv_* enlightenment → Windows 가 Hyper-V 로 인식
  → Vanguard/EAC 는 Hyper-V 를 허용 (Windows VBS 때문)
```

## 타이밍 채널

```
물리 머신:
  CPUID 실행 시간: ~100-250 사이클
  MSR 읽기: ~20-50 사이클
  Port I/O: ~1000-3000 사이클

KVM VM (기본):
  CPUID: ~800-3000 사이클 (VM exit/entry)
  MSR: ~500-2000 사이클
  Port I/O: ~2000-8000 사이클

KVM VM (최적화 후):
  CPUID: ~400-1000 사이클 (CPU 핀닝 + hugepages)
  → 여전히 차이 존재하나 단일 측정으로는 판별 어려움
  → 통계적 분석(N>10000)에서는 탐지 가능
```

## TPM 탐지 체인

```
TPM2_GetCapability(TPM_PT_MANUFACTURER)
├─ 물리 TPM: "IFX " (Infineon), "STM " (STMicro), "INTC" (Intel)
├─ swtpm 기본: "SW  " (즉시 탐지)
├─ swtpm 패치: "IFX " (통과)
└─ AutoVirt: "IBM " (탐지됨)

TPM EK Certificate Chain
├─ 물리 TPM: 제조사 CA 서명 (Infineon OPTIGA Root CA 등)
├─ swtpm: 자체 서명 (swtpm-localca)
└─ 위조 불가: 제조사 개인키 없음

TPM2_Quote (Remote Attestation)
├─ 서버 nonce + AK 서명 → 서버 검증
├─ AK 는 EK 에 연결 → EK cert 필요
└─ swtpm AK 서명은 유효하나 EK cert 체인에서 실패
```

## 추천 하드웨어 조합

### Tier S (최고 은닉성)
- CPU: AMD Ryzen 7/9 (Zen 3+) — IOMMU 그룹 분리 우수
- MB: ASUS/MSI X570/B550
- GPU: NVIDIA RTX 30xx/40xx (전용 2nd GPU)
- Storage: NVMe SSD ×2 (컨트롤러 passthrough)
- NIC: Intel I225-V (PCIe passthrough)
- USB: PCIe USB3 카드 (컨트롤러 passthrough)
- TPM: Infineon SLB9670 dTPM 2.0
- RAM: 32GB+ DDR4

### Tier A (현실적 타협)
- GPU: 단일 GPU + Looking Glass
- Storage: SATA SSD (sata bus로 연결)
- NIC: e1000e 에뮬레이션 + MAC 위조
- TPM: swtpm (소스 패치)

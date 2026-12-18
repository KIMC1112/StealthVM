[한국어](README.md) | [简体中文](README.zh-CN.md)

# StealthVM

**反检测虚拟机构建器** — 用于构建可规避反作弊（VGK/EAC）检测的 KVM/QEMU 虚拟机自动化工具

> 面向内核安全研究与反作弊健壮性分析的测试床环境自动化搭建

## 概述

全面应对现有工具（如 AutoVirt 等）未能覆盖的 **8 大虚拟机检测维度**：

| 检测维度 | 应对方式 | 模块 |
|---------|------|------|
| CPUID（hypervisor 位、厂商） | 隐藏 KVM + Hyper-V enlightenments | XML 生成器 |
| MSR（KVM 专用寄存器） | ignore_msrs + PV enforce | 基础环境配置 |
| 时序（RDTSC VM exit） | CPU 绑核 + hugepages + TSC passthrough | 性能优化 |
| 硬件（PCI/USB） | GPU/NVMe/NIC/USB 全量直通 | XML 生成器 |
| 固件（SMBIOS/ACPI/DMI） | 伪造 SMBIOS + 修补 OVMF ACPI OEM | 构建 OVMF + XML |
| 注册表/WMI | 客户机清理脚本 | 客户机脚本 |
| TPM/度量启动 | 伪造 swtpm 厂商信息 + 物理 TPM 直通 | TPM 配置 |
| 内存/虚拟机监控器 | 伪装为 Hyper-V + 修补 KVM 源码 | KVM 补丁 |

## 快速开始

```bash
# 1. 克隆仓库
git clone https://github.com/Ranile053/StealthVM.git
cd StealthVM

# 2. 创建并编辑配置文件
cp stealthvm.conf.example stealthvm.conf
nano stealthvm.conf    # 根据你的硬件进行修改

# 3. 运行（交互式菜单）
chmod +x install.sh
./install.sh

# 或执行全自动安装
sudo ./install.sh --full
```

## 环境要求

### 硬件
- **CPU**：支持 AMD-V（SVM）或 Intel VT-x + VT-d（IOMMU）
- **GPU**：用于直通的独立 dGPU（NVIDIA/AMD）+ 供宿主机使用的 iGPU 或第二块 GPU
- **内存**：建议 32GB 以上（客户机 16GB + 宿主机 + hugepages）
- **存储**：建议使用 2 块 NVMe SSD（分别专用于宿主机和客户机）

### 软件
- **操作系统**：Arch Linux（默认）、Debian/Ubuntu、Fedora、openSUSE
- **内核**：Linux 5.15+（支持 VFIO、hugepages）

## 项目结构

```
StealthVM/
├── install.sh                 # 主启动器（交互式菜单）
├── stealthvm.conf.example     # 配置文件模板
├── lib/
│   └── common.sh              # 通用工具函数
├── modules/
│   ├── 01-base-setup.sh       # 安装 KVM/QEMU/libvirt 软件包
│   ├── 02-iommu-vfio.sh       # 配置 IOMMU + VFIO + initramfs
│   ├── 03-ovmf-build.sh       # 构建自定义 OVMF（修补 ACPI OEM）
│   ├── 04-tpm-setup.sh        # 配置 swtpm + 伪造厂商信息
│   ├── 05-performance.sh      # CPU 绑核、hugepages、调频策略
│   ├── 06-xml-generate.sh     # 反检测 libvirt XML 生成器
│   ├── 07-deploy.sh           # 创建虚拟机磁盘 + 定义域 + 启动
│   └── 08-kvm-patch.sh        # KVM 源码补丁（高级）
├── templates/
│   └── hooks/
│       └── qemu               # libvirt QEMU 钩子脚本
├── guest/
│   ├── verify.ps1             # 在客户机内验证检测维度
│   └── cleanup.ps1            # 清理客户机 VM 痕迹
└── docs/
    └── DETECTION-VECTORS.md   # 检测维度详解文档
```

## 模块说明

### 01 — 基础环境配置
安装 KVM、QEMU、libvirt、swtpm 等基础软件包，并配置 KVM 模块选项（`ignore_msrs`、`report_ignored_msrs`）。

### 02 — IOMMU / VFIO
自动配置 IOMMU 内核参数、加载 VFIO 模块、将 GPU 绑定到 vfio-pci，并更新 initramfs。CPU 隔离（`isolcpus`）和 hugepages 内核参数也在这里设置。

### 03 — 自定义 OVMF 构建
直接从 edk2 源码构建 OVMF。**关键点**：将 ACPI 表中的 OEM ID 从 `BOCHS`/`BXPC` 修补为真实 OEM 值（如 `ALASKA`/`AMI`）。启用 Secure Boot、TPM 2.0 和 SMM。

### 04 — TPM 配置
初始化 swtpm 并伪造厂商 ID。可选地修补 libtpms 源码，将 `TPM_PT_MANUFACTURER` 的返回值改为真实 TPM 芯片厂商（Infineon/STMicro/Intel/AMD）。

### 05 — 性能优化
进行 CPU 绑核（vcpupin）、分配 hugepages、调整 IRQ 亲和性、设置 CPU 调频策略（governor）、创建 cgroup 切片。这是**缓解时序侧信道**的核心模块。

### 06 — XML 生成器（核心）
生成已应用全部反检测配置的完整 libvirt 域 XML：
- 完整伪造 SMBIOS（Type 0/1/2/3/4/17）
- 全面启用 Hyper-V enlightenments
- 启用 KVM 隐藏状态（hidden state）
- CPU 主机直通（host-passthrough）+ invtsc
- GPU/NVMe/NIC/USB 直通
- TPM 2.0（swtpm 或 passthrough）
- 完全移除 virtio 设备
- `nodefaults` + 仅保留最低限度的模拟设备

### 07 — 部署
自动创建虚拟磁盘、启动 swtpm、定义虚拟机域、安装 libvirt 钩子、连接 Windows ISO，并启动虚拟机。

### 08 — KVM 补丁（高级）
提供 KVM 源码补丁指南：
- 限制 CPUID Hyper-V MaxLeaf
- 完全屏蔽 KVM PV MSR（enforce_cpuid = true）
- 禁用 steal time 报告

## 客户机脚本

在 Windows 客户机中运行的 PowerShell 脚本：

### verify.ps1
自动检查 10 个虚拟机检测维度并显示通过率：
- SMBIOS/WMI、ACPI 表、PCI 设备、磁盘/网络
- 注册表、驱动、TPM、Secure Boot、时序

### cleanup.ps1
自动清除虚拟机残留痕迹：
- VirtIO/QEMU 驱动残留
- 注册表中的虚拟机痕迹
- Guest Agent 服务
- 幽灵设备/驱动程序包

## 配置

复制并编辑 `stealthvm.conf.example`。主要设置：

```bash
# 根据物理机的 dmidecode 输出填写
SMBIOS_SYS_MANUFACTURER="ASUSTeK COMPUTER INC."
SMBIOS_SYS_PRODUCT="ROG STRIX B550-F GAMING"

# GPU 直通 BDF（lspci -nn | grep VGA）
GPU_PCI="01:00.0"

# NVMe 直通（lspci -nn | grep NVMe）
NVME_PCI="03:00.0"

# CPU 绑核（用 lscpu -e 查看拓扑）
GUEST_CPUS="4-11"
HOST_CPUS="0-3"
```

## 与 AutoVirt 对比

| 功能 | AutoVirt | StealthVM |
|------|:--------:|:---------:|
| 软件包安装 | ✅ | ✅ |
| GPU 直通 | ✅ | ✅ |
| 隐藏 CPUID | ✅ | ✅ |
| **伪造 SMBIOS** | ❌ | ✅ |
| **修补 ACPI OEM** | ❌ | ✅ |
| **Hyper-V enlightenments** | ❌ | ✅ |
| **NVMe/NIC/USB 直通** | ❌ | ✅ |
| **CPU 绑核/hugepages** | ❌ | ✅ |
| **伪造 TPM 厂商信息** | ⚠️ 基础 | ✅ |
| **KVM 源码补丁** | ❌ | ✅ |
| **客户机验证/清理** | ❌ | ✅ |
| **libvirt 钩子** | ❌ | ✅ |

## 免责声明

本工具面向 **内核安全研究、反作弊健壮性分析与虚拟化安全研究**。其使用前提是在研究人员完全掌控的隔离测试床环境中运行。

## 许可证

GPL-3.0

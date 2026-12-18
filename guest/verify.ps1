# ═══════════════════════════════════════════════════════════════
#  StealthVM 게스트 검증 스크립트
#  Windows 게스트 내에서 실행 — VM 탐지 벡터 점검
#  관리자 권한으로 실행: powershell -ExecutionPolicy Bypass -File verify.ps1
# ═══════════════════════════════════════════════════════════════

$ErrorActionPreference = "SilentlyContinue"

function Write-Check {
    param([string]$Name, [string]$Value, [bool]$IsClean)
    $status = if ($IsClean) { "[OK]  " } else { "[FAIL]" }
    $color = if ($IsClean) { "Green" } else { "Red" }
    Write-Host "$status " -ForegroundColor $color -NoNewline
    Write-Host "$Name = " -NoNewline
    Write-Host "$Value" -ForegroundColor Yellow
}

Write-Host ""
Write-Host "════════════════════════════════════════════════" -ForegroundColor Cyan
Write-Host "  StealthVM Anti-Detection Verification" -ForegroundColor Cyan
Write-Host "════════════════════════════════════════════════" -ForegroundColor Cyan
Write-Host ""

$totalChecks = 0
$passedChecks = 0

# ── 1. SMBIOS / WMI ────────────────────────────────────────
Write-Host "[ SMBIOS / WMI ]" -ForegroundColor Cyan

$cs = Get-WmiObject Win32_ComputerSystem
$bios = Get-WmiObject Win32_BIOS
$board = Get-WmiObject Win32_BaseBoard
$chassis = Get-WmiObject Win32_SystemEnclosure

# 모델/제조사에 VM 관련 문자열이 없어야 함
$vmStrings = @("QEMU", "Virtual", "VMware", "VirtualBox", "Bochs", "Hyper-V",
               "KVM", "Xen", "Parallels", "VBOX", "innotek", "Standard PC")

$smbiosClean = $true
foreach ($s in $vmStrings) {
    if ($cs.Model -match $s -or $cs.Manufacturer -match $s -or
        $bios.Manufacturer -match $s -or $bios.SMBIOSBIOSVersion -match $s -or
        $board.Product -match $s -or $board.Manufacturer -match $s) {
        $smbiosClean = $false
        break
    }
}

$totalChecks++; if ($smbiosClean) { $passedChecks++ }
Write-Check "System Model" $cs.Model $smbiosClean
Write-Check "System Manufacturer" $cs.Manufacturer $smbiosClean
Write-Check "BIOS Vendor" $bios.Manufacturer ($bios.Manufacturer -notmatch "EFI Development|OVMF|SeaBIOS|BOCHS|QEMU")
$totalChecks++; if ($bios.Manufacturer -notmatch "EFI Development|OVMF|SeaBIOS|BOCHS|QEMU") { $passedChecks++ }
Write-Check "BIOS Version" $bios.SMBIOSBIOSVersion $true
Write-Check "Board Product" $board.Product ($board.Product -ne "" -and $board.Product -ne $null)
Write-Check "Board Manufacturer" $board.Manufacturer ($board.Manufacturer -ne "" -and $board.Manufacturer -ne $null)
$totalChecks += 2
if ($board.Product -ne "" -and $board.Product -ne $null) { $passedChecks++ }
if ($board.Manufacturer -ne "" -and $board.Manufacturer -ne $null) { $passedChecks++ }

# ── 2. ACPI 테이블 ─────────────────────────────────────────
Write-Host ""
Write-Host "[ ACPI Tables ]" -ForegroundColor Cyan

$acpiKeys = @(
    "HKLM:\HARDWARE\ACPI\DSDT",
    "HKLM:\HARDWARE\ACPI\FADT",
    "HKLM:\HARDWARE\ACPI\RSDT"
)

foreach ($key in $acpiKeys) {
    $subkeys = Get-ChildItem $key -ErrorAction SilentlyContinue | Select-Object -ExpandProperty PSChildName
    foreach ($sub in $subkeys) {
        $isClean = ($sub -notmatch "BOCHS|BXPC|QEMU|VBOX|VRTUAL")
        $totalChecks++; if ($isClean) { $passedChecks++ }
        Write-Check "$(Split-Path $key -Leaf)/$sub" $sub $isClean
    }
}

# ── 3. PCI 디바이스 ────────────────────────────────────────
Write-Host ""
Write-Host "[ PCI Devices ]" -ForegroundColor Cyan

$pciDevices = Get-WmiObject Win32_PnPEntity | Where-Object {
    $_.DeviceID -match "PCI\\VEN_"
}

$vmVendors = @("VEN_1AF4", "VEN_1B36", "VEN_80EE", "VEN_15AD")  # VirtIO, QEMU, VBox, VMware
$vmPciFound = @()

foreach ($dev in $pciDevices) {
    foreach ($v in $vmVendors) {
        if ($dev.DeviceID -match $v) {
            $vmPciFound += "$($dev.Name) [$($dev.DeviceID)]"
        }
    }
}

$pciClean = ($vmPciFound.Count -eq 0)
$totalChecks++; if ($pciClean) { $passedChecks++ }
if ($pciClean) {
    Write-Check "VM PCI Devices" "None found" $true
} else {
    foreach ($d in $vmPciFound) {
        Write-Check "VM PCI Device" $d $false
    }
}

# ── 4. 디스크 ──────────────────────────────────────────────
Write-Host ""
Write-Host "[ Storage ]" -ForegroundColor Cyan

$disks = Get-WmiObject Win32_DiskDrive
foreach ($disk in $disks) {
    $diskClean = ($disk.Model -notmatch "QEMU|VBOX|Virtual|VMware|VirtIO")
    $totalChecks++; if ($diskClean) { $passedChecks++ }
    Write-Check "Disk Model" $disk.Model $diskClean
    Write-Check "Disk Serial" $disk.SerialNumber $true
}

# ── 5. 네트워크 ────────────────────────────────────────────
Write-Host ""
Write-Host "[ Network ]" -ForegroundColor Cyan

$nics = Get-WmiObject Win32_NetworkAdapter | Where-Object { $_.MACAddress -ne $null -and $_.PhysicalAdapter -eq $true }
$vmMacPrefixes = @("52:54:00", "00:16:3E", "08:00:27", "00:0C:29", "00:50:56", "00:1C:14")

foreach ($nic in $nics) {
    $mac = $nic.MACAddress
    $nicClean = $true
    foreach ($prefix in $vmMacPrefixes) {
        if ($mac -like "$prefix*") { $nicClean = $false; break }
    }
    $nameClean = ($nic.Name -notmatch "VirtIO|VMware|VirtualBox|Hyper-V|Virtual")
    $totalChecks += 2
    if ($nicClean) { $passedChecks++ }
    if ($nameClean) { $passedChecks++ }
    Write-Check "NIC Name" $nic.Name $nameClean
    Write-Check "MAC Address" $mac $nicClean
}

# ── 6. 레지스트리 아티팩트 ─────────────────────────────────
Write-Host ""
Write-Host "[ Registry Artifacts ]" -ForegroundColor Cyan

$regChecks = @(
    @("HKLM:\SOFTWARE\Oracle\VirtualBox Guest Additions", "VBox GA"),
    @("HKLM:\SOFTWARE\VMware, Inc.\VMware Tools", "VMware Tools"),
    @("HKLM:\SYSTEM\CurrentControlSet\Services\VBoxGuest", "VBox Guest Service"),
    @("HKLM:\SYSTEM\CurrentControlSet\Services\VBoxMouse", "VBox Mouse"),
    @("HKLM:\SYSTEM\CurrentControlSet\Services\VBoxSF", "VBox Shared Folders"),
    @("HKLM:\SYSTEM\CurrentControlSet\Services\VBoxVideo", "VBox Video"),
    @("HKLM:\SYSTEM\CurrentControlSet\Services\vmci", "VMware VMCI"),
    @("HKLM:\SYSTEM\CurrentControlSet\Services\vmhgfs", "VMware HGFS"),
    @("HKLM:\SYSTEM\CurrentControlSet\Enum\PCI\VEN_1AF4*", "VirtIO PCI"),
    @("HKLM:\SYSTEM\CurrentControlSet\Enum\ACPI\QEMU*", "QEMU ACPI")
)

foreach ($check in $regChecks) {
    $exists = Test-Path $check[0]
    $isClean = -not $exists
    $totalChecks++; if ($isClean) { $passedChecks++ }
    Write-Check $check[1] $(if ($exists) { "FOUND" } else { "Clean" }) $isClean
}

# ── 7. 드라이버 ────────────────────────────────────────────
Write-Host ""
Write-Host "[ Drivers ]" -ForegroundColor Cyan

$vmDrivers = @("viostor", "vioscsi", "vioser", "balloon", "netkvm", "pvpanic",
               "VBoxGuest", "VBoxMouse", "VBoxSF", "vmci", "vmhgfs", "vm3dmp")

foreach ($drv in $vmDrivers) {
    $loaded = Get-Service $drv -ErrorAction SilentlyContinue
    $isClean = ($loaded -eq $null -or $loaded.Status -ne "Running")
    $totalChecks++; if ($isClean) { $passedChecks++ }
    Write-Check "Driver: $drv" $(if ($loaded) { $loaded.Status } else { "Not loaded" }) $isClean
}

# ── 8. TPM ─────────────────────────────────────────────────
Write-Host ""
Write-Host "[ TPM ]" -ForegroundColor Cyan

try {
    $tpm = Get-Tpm
    $tpmPresent = $tpm.TpmPresent
    $tpmReady = $tpm.TpmReady
    Write-Check "TPM Present" $tpmPresent $tpmPresent
    Write-Check "TPM Ready" $tpmReady $tpmReady
    $totalChecks += 2
    if ($tpmPresent) { $passedChecks++ }
    if ($tpmReady) { $passedChecks++ }

    # TPM 제조사 확인 (PowerShell 에서 직접 확인)
    $tpmWmi = Get-WmiObject -Namespace "root\cimv2\Security\MicrosoftTpm" -Class Win32_Tpm
    if ($tpmWmi) {
        $mfrId = $tpmWmi.ManufacturerIdTxt
        $mfrClean = ($mfrId -ne "SW  " -and $mfrId -ne "IBM " -and $mfrId -ne $null)
        $totalChecks++; if ($mfrClean) { $passedChecks++ }
        Write-Check "TPM Manufacturer" $mfrId $mfrClean
        Write-Check "TPM Version" $tpmWmi.SpecVersion $true
    }
} catch {
    Write-Check "TPM" "Not accessible" $false
    $totalChecks++
}

# ── 9. Secure Boot ─────────────────────────────────────────
Write-Host ""
Write-Host "[ Secure Boot ]" -ForegroundColor Cyan

try {
    $sb = Confirm-SecureBootUEFI
    $totalChecks++; if ($sb) { $passedChecks++ }
    Write-Check "Secure Boot" $(if ($sb) { "Enabled" } else { "Disabled" }) $sb
} catch {
    Write-Check "Secure Boot" "Cannot determine" $false
    $totalChecks++
}

# ── 10. 타이밍 테스트 (기초) ───────────────────────────────
Write-Host ""
Write-Host "[ Timing ]" -ForegroundColor Cyan
Write-Host "  (RDTSC 기반 정밀 타이밍은 C/ASM 필요 — 여기서는 기초 측정만)" -ForegroundColor DarkGray

$sw = [System.Diagnostics.Stopwatch]::new()
$samples = @()
for ($i = 0; $i -lt 100; $i++) {
    $sw.Restart()
    [System.Threading.Thread]::Sleep(0)
    $sw.Stop()
    $samples += $sw.Elapsed.TotalMicroseconds
}
$avgUs = ($samples | Measure-Object -Average).Average
$stdUs = [Math]::Sqrt(($samples | ForEach-Object { ($_ - $avgUs) * ($_ - $avgUs) } | Measure-Object -Average).Average)
Write-Check "Sleep(0) avg" ("{0:F1} us (std: {1:F1})" -f $avgUs, $stdUs) ($avgUs -lt 500)
$totalChecks++; if ($avgUs -lt 500) { $passedChecks++ }

# ── 결과 요약 ──────────────────────────────────────────────
Write-Host ""
Write-Host "════════════════════════════════════════════════" -ForegroundColor Cyan
$pct = [Math]::Round(($passedChecks / $totalChecks) * 100)
$color = if ($pct -ge 90) { "Green" } elseif ($pct -ge 70) { "Yellow" } else { "Red" }
Write-Host "  Result: $passedChecks / $totalChecks checks passed ($pct%)" -ForegroundColor $color
Write-Host "════════════════════════════════════════════════" -ForegroundColor Cyan
Write-Host ""

if ($pct -lt 70) {
    Write-Host "  ⚠ 다수의 VM 아티팩트가 발견됨 — cleanup.ps1 실행 및 설정 재검토 필요" -ForegroundColor Red
} elseif ($pct -lt 90) {
    Write-Host "  ⚠ 일부 VM 아티팩트 존재 — FAIL 항목 확인 후 대응" -ForegroundColor Yellow
} else {
    Write-Host "  VM 탐지 벡터 대부분 차단됨" -ForegroundColor Green
}

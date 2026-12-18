# ═══════════════════════════════════════════════════════════════
#  StealthVM 게스트 클린업 스크립트
#  Windows 게스트 내에서 실행 — VM 아티팩트 제거
#  관리자 권한 필수: powershell -ExecutionPolicy Bypass -File cleanup.ps1
# ═══════════════════════════════════════════════════════════════

#Requires -RunAsAdministrator
$ErrorActionPreference = "SilentlyContinue"

Write-Host ""
Write-Host "════════════════════════════════════════════════" -ForegroundColor Cyan
Write-Host "  StealthVM Guest Cleanup" -ForegroundColor Cyan
Write-Host "════════════════════════════════════════════════" -ForegroundColor Cyan
Write-Host ""

function Remove-IfExists {
    param([string]$Path, [string]$Description)
    if (Test-Path $Path) {
        Remove-Item -Path $Path -Recurse -Force -ErrorAction SilentlyContinue
        Write-Host "[REMOVED] $Description" -ForegroundColor Yellow
    }
}

# ── 1. VirtIO 드라이버 잔여물 ──────────────────────────────
Write-Host "[ VirtIO / QEMU Artifacts ]" -ForegroundColor Cyan

$virtioServices = @("viostor", "vioscsi", "vioser", "BalloonService", "netkvm", "pvpanic-pci")
foreach ($svc in $virtioServices) {
    $service = Get-Service $svc -ErrorAction SilentlyContinue
    if ($service) {
        Stop-Service $svc -Force -ErrorAction SilentlyContinue
        sc.exe delete $svc 2>$null
        Write-Host "[REMOVED] Service: $svc" -ForegroundColor Yellow
    }
}

# VirtIO 드라이버 파일
$virtioDriverPaths = @(
    "$env:SystemRoot\System32\drivers\viostor.sys",
    "$env:SystemRoot\System32\drivers\vioscsi.sys",
    "$env:SystemRoot\System32\drivers\netkvm.sys",
    "$env:SystemRoot\System32\drivers\balloon.sys",
    "$env:SystemRoot\System32\drivers\pvpanic.sys",
    "$env:SystemRoot\System32\drivers\vioinput.sys",
    "$env:SystemRoot\System32\drivers\viorng.sys"
)
foreach ($path in $virtioDriverPaths) {
    Remove-IfExists $path "VirtIO driver: $(Split-Path $path -Leaf)"
}

# ── 2. 레지스트리 클린업 ───────────────────────────────────
Write-Host ""
Write-Host "[ Registry Cleanup ]" -ForegroundColor Cyan

$regPaths = @(
    # VirtIO PCI 디바이스 열거
    "HKLM:\SYSTEM\CurrentControlSet\Enum\PCI\VEN_1AF4*",
    # QEMU PCI 디바이스
    "HKLM:\SYSTEM\CurrentControlSet\Enum\PCI\VEN_1B36*",
    # QEMU ACPI
    "HKLM:\SYSTEM\CurrentControlSet\Enum\ACPI\QEMU*",
    # VirtualBox
    "HKLM:\SOFTWARE\Oracle\VirtualBox*",
    "HKLM:\SYSTEM\CurrentControlSet\Services\VBox*",
    # VMware
    "HKLM:\SOFTWARE\VMware, Inc.\VMware Tools",
    "HKLM:\SYSTEM\CurrentControlSet\Services\vmci",
    "HKLM:\SYSTEM\CurrentControlSet\Services\vmhgfs",
    "HKLM:\SYSTEM\CurrentControlSet\Services\VMTools",
    # SPICE
    "HKLM:\SYSTEM\CurrentControlSet\Services\spice-agent",
    "HKLM:\SYSTEM\CurrentControlSet\Enum\PCI\VEN_1B36&DEV_0100*"
)

foreach ($path in $regPaths) {
    $items = Get-Item $path -ErrorAction SilentlyContinue
    if ($items) {
        foreach ($item in $items) {
            Remove-Item -Path $item.PSPath -Recurse -Force -ErrorAction SilentlyContinue
            Write-Host "[REMOVED] Registry: $($item.PSPath)" -ForegroundColor Yellow
        }
    }
}

# ── 3. QEMU Guest Agent 제거 ──────────────────────────────
Write-Host ""
Write-Host "[ Guest Agents ]" -ForegroundColor Cyan

$agents = @("QEMU Guest Agent", "QEMU-GA", "Spice Agent", "spice-webdavd")
foreach ($agent in $agents) {
    $app = Get-WmiObject Win32_Product | Where-Object { $_.Name -match $agent }
    if ($app) {
        $app.Uninstall()
        Write-Host "[REMOVED] $agent" -ForegroundColor Yellow
    }
}

$agentServices = @("QEMU-GA", "qemu-ga", "spice-agent", "spice-webdavd")
foreach ($svc in $agentServices) {
    $service = Get-Service $svc -ErrorAction SilentlyContinue
    if ($service) {
        Stop-Service $svc -Force -ErrorAction SilentlyContinue
        sc.exe delete $svc 2>$null
        Write-Host "[REMOVED] Agent service: $svc" -ForegroundColor Yellow
    }
}

# ── 4. 디바이스 관리자 유령 디바이스 제거 ──────────────────
Write-Host ""
Write-Host "[ Ghost Devices ]" -ForegroundColor Cyan

# 환경변수 설정으로 유령 디바이스 표시
$env:DEVMGR_SHOW_NONPRESENT_DEVICES = 1

# pnputil 로 VirtIO/QEMU 드라이버 패키지 제거
$driverPackages = pnputil /enum-drivers 2>$null | Select-String -Pattern "VirtIO|Red Hat|QEMU|qemu" -Context 0,5
if ($driverPackages) {
    foreach ($match in $driverPackages) {
        $oemInf = ($match.Context.PostContext | Select-String "oem\d+\.inf").Matches.Value
        if ($oemInf) {
            pnputil /delete-driver $oemInf /force 2>$null
            Write-Host "[REMOVED] Driver package: $oemInf" -ForegroundColor Yellow
        }
    }
}

# ── 5. 이벤트 로그 클린업 ─────────────────────────────────
Write-Host ""
Write-Host "[ Event Log Cleanup ]" -ForegroundColor Cyan

# VM 관련 이벤트가 기록된 로그 정리 (선택적)
$logsToClean = @(
    "Microsoft-Windows-Hyper-V-VmSwitch-Operational",
    "Microsoft-Windows-Kernel-PnP/Configuration"
)

foreach ($logName in $logsToClean) {
    try {
        [System.Diagnostics.Eventing.Reader.EventLogSession]::GlobalSession.ClearLog($logName)
        Write-Host "[CLEANED] Event log: $logName" -ForegroundColor Yellow
    } catch {}
}

# ── 6. WMI 캐시 갱신 ──────────────────────────────────────
Write-Host ""
Write-Host "[ WMI Rebuild ]" -ForegroundColor Cyan

# WMI 리포지토리 재컴파일 (캐시된 VM 정보 제거)
Write-Host "  WMI MOF 재컴파일 중..." -ForegroundColor DarkGray
Get-ChildItem "$env:SystemRoot\System32\wbem\*.mof" | ForEach-Object {
    mofcomp.exe $_.FullName 2>$null | Out-Null
}
Write-Host "[OK] WMI 재컴파일 완료" -ForegroundColor Green

# ── 완료 ───────────────────────────────────────────────────
Write-Host ""
Write-Host "════════════════════════════════════════════════" -ForegroundColor Cyan
Write-Host "  Cleanup complete. Reboot recommended." -ForegroundColor Green
Write-Host "  재부팅 후 verify.ps1 로 결과 확인" -ForegroundColor Green
Write-Host "════════════════════════════════════════════════" -ForegroundColor Cyan

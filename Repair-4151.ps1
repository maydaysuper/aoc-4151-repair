# 奥创修复中心 4151 第2版
# 卸掉装坏的 VGA 组件。不卸载 Armoury Crate 主程序。
#Requires -Version 5.1
$ErrorActionPreference = "Continue"

$logPath = Join-Path $env:USERPROFILE "Desktop\奥创4151修复日志.txt"
$notePath = Join-Path $env:USERPROFILE "Desktop\奥创4151_请先重启.txt"
$removed = 0
$needReboot = $false

function Write-Log([string]$Message) {
  $line = "{0}  {1}" -f (Get-Date -Format "yyyy-MM-dd HH:mm:ss"), $Message
  Add-Content -LiteralPath $logPath -Value $line -Encoding UTF8
  Write-Host $line
}

function Test-Admin {
  $id = [Security.Principal.WindowsIdentity]::GetCurrent()
  $p = New-Object Security.Principal.WindowsPrincipal($id)
  return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

if (-not (Test-Admin)) {
  Write-Host "需要管理员。请双击 Repair-4151.cmd。"
  exit 1
}

Set-Content -LiteralPath $logPath -Value "奥创修复中心 4151 第2版" -Encoding UTF8
Write-Log "上一版只删了文件名里带 VGA 的缓存，装坏的组件还在。这一版卸掉 AacVGA。"

function Add-PendingDelete([string]$Path) {
  if (-not (Test-Path -LiteralPath $Path)) { return }
  $key = "HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager"
  $name = "PendingFileRenameOperations"
  $cur = @()
  $prop = Get-ItemProperty -Path $key -Name $name -ErrorAction SilentlyContinue
  if ($prop -and $prop.$name) { $cur = @($prop.$name) }
  $full = [System.IO.Path]::GetFullPath($Path)
  $cur += ("\??\" + $full)
  $cur += ""
  New-ItemProperty -Path $key -Name $name -PropertyType MultiString -Value $cur -Force | Out-Null
  $script:needReboot = $true
  Write-Log ("已登记重启后删除 " + $full)
}

function Remove-Tree([string]$Path) {
  if (-not (Test-Path -LiteralPath $Path)) { return }
  Write-Log ("删除 " + $Path)
  try {
    Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction Stop
    $script:removed += 1
    return
  } catch {
    Write-Log ("第一次删除失败: " + $_.Exception.Message)
  }
  & takeown.exe /F $Path /A /R /D Y | Out-Null
  & icacls.exe $Path /grant "*S-1-5-32-544:F" /T /C /Q | Out-Null
  try {
    Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction Stop
    $script:removed += 1
    return
  } catch {
    Write-Log ("仍被占用，留到重启后删除: " + $_.Exception.Message)
    Add-PendingDelete $Path
  }
}

function Stop-MatchingService {
  $list = Get-CimInstance Win32_Service -ErrorAction SilentlyContinue | Where-Object {
    $_.PathName -and $_.PathName -notmatch "(?i)\.sys" -and (
      $_.Name -match "^(LightingService|ArmouryCrate.*|ROGLiveService|AuraService)$" -or
      $_.PathName -match "(?i)AacVGA|LightingService\.exe"
    )
  }
  foreach ($svc in $list) {
    if ($svc.State -eq "Running") {
      Write-Log ("停止服务 " + $svc.Name)
      Stop-Service -Name $svc.Name -Force -ErrorAction Continue
    } else {
      Write-Log ("服务未在运行 " + $svc.Name)
    }
  }
}

Stop-MatchingService

$procNames = @(
  "LightingService",
  "AacVga_UserApp",
  "ArmouryCrate",
  "ArmouryCrate.UserSessionHelper",
  "ArmouryCrate.Service",
  "ArmouryCrateService"
)
Get-Process -Name $procNames -ErrorAction SilentlyContinue | ForEach-Object {
  Write-Log ("结束进程 " + $_.ProcessName + " pid " + $_.Id)
  Stop-Process -Id $_.Id -Force -ErrorAction Continue
}
Start-Sleep -Seconds 2

$vgaName = "(?i)aac\s*vga|aura\s*vga|vga\s*hal|aacvgahal"
$banName = "(?i)armoury crate|aura creator|lighting service|motherboard|dram|keyboard|mouse"

$uninstallRoots = @(
  "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall",
  "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall"
)
foreach ($root in $uninstallRoots) {
  if (-not (Test-Path -LiteralPath $root)) { continue }
  Get-ChildItem -LiteralPath $root -ErrorAction SilentlyContinue | ForEach-Object {
    $display = (Get-ItemProperty -LiteralPath $_.PSPath -ErrorAction SilentlyContinue).DisplayName
    if (-not $display) { return }
    if ($display -notmatch $vgaName) { return }
    if ($display -match $banName) {
      Write-Log ("跳过，不是 VGA 组件: " + $display)
      return
    }
    $prop = Get-ItemProperty -LiteralPath $_.PSPath
    $raw = [string]$prop.UninstallString
    Write-Log ("发现组件 " + $display)
    if ($raw -match '(?i)"?([A-Z]:\\[^"]*?unins\d+\.exe)"?') {
      $exe = $Matches[1]
      if ($exe -match "(?i)\\ASUS\\" -and (Test-Path -LiteralPath $exe)) {
        Write-Log ("运行卸载器 " + $exe)
        $p = Start-Process -FilePath $exe -ArgumentList "/VERYSILENT","/SUPPRESSMSGBOXES","/NORESTART" -Wait -PassThru
        Write-Log ("卸载器退出码 " + $p.ExitCode)
      }
    }
    if ($prop.InstallLocation -and ($prop.InstallLocation -match "(?i)AacVGA")) {
      Remove-Tree $prop.InstallLocation.TrimEnd("\")
    }
  }
}

$bases = @($env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:ProgramData)
foreach ($base in $bases) {
  if (-not $base) { continue }
  $asus = Join-Path $base "ASUS"
  if (-not (Test-Path -LiteralPath $asus)) { continue }
  Get-ChildItem -LiteralPath $asus -Recurse -Depth 3 -Filter "unins*.exe" -ErrorAction SilentlyContinue |
    Where-Object { $_.FullName -match "(?i)\\AacVGA" } |
    ForEach-Object {
      Write-Log ("运行卸载器 " + $_.FullName)
      $p = Start-Process -FilePath $_.FullName -ArgumentList "/VERYSILENT","/SUPPRESSMSGBOXES","/NORESTART" -Wait -PassThru
      Write-Log ("卸载器退出码 " + $p.ExitCode)
    }
  Get-ChildItem -LiteralPath $asus -Recurse -Depth 3 -Directory -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -match "(?i)^AacVGA" } |
    ForEach-Object { Remove-Tree $_.FullName }
}

$caches = @(
  (Join-Path $env:ProgramData "ASUS\ArmouryCrate\Cache"),
  (Join-Path $env:ProgramData "ASUS\Armoury Crate Service\Download"),
  (Join-Path $env:ProgramData "ASUS\Armoury Crate Service\Temp"),
  (Join-Path $env:ProgramData "ASUS\ARMOURY CRATE Service\Download"),
  (Join-Path $env:ProgramData "ASUS\ARMOURY CRATE Service\Temp"),
  (Join-Path ${env:ProgramFiles} "ASUS\ARMOURY CRATE Service\Download"),
  (Join-Path ${env:ProgramFiles} "ASUS\ARMOURY CRATE Service\Temp"),
  (Join-Path ${env:ProgramFiles(x86)} "ASUS\ARMOURY CRATE Service\Download"),
  (Join-Path ${env:ProgramFiles(x86)} "ASUS\ARMOURY CRATE Service\Temp"),
  (Join-Path $env:LOCALAPPDATA "ASUS\ArmouryCrate\Cache"),
  (Join-Path $env:LOCALAPPDATA "ASUS\ArmouryCrate\Temp")
)
foreach ($dir in $caches) { Remove-Tree $dir }

$regKeys = @(
  "HKLM:\SOFTWARE\ASUS\AacVGA",
  "HKLM:\SOFTWARE\ASUS\AacVGAHal",
  "HKLM:\SOFTWARE\WOW6432Node\ASUS\AacVGA",
  "HKLM:\SOFTWARE\WOW6432Node\ASUS\AacVGAHal"
)
foreach ($key in $regKeys) {
  if (Test-Path -LiteralPath $key) {
    Write-Log ("删除注册表 " + $key)
    Remove-Item -LiteralPath $key -Recurse -Force -ErrorAction Continue
  }
}

$shown = 0
foreach ($root in @((Join-Path $env:ProgramData "ASUS"), (Join-Path $env:LOCALAPPDATA "ASUS"))) {
  if (-not (Test-Path -LiteralPath $root)) { continue }
  Get-ChildItem -LiteralPath $root -Recurse -File -ErrorAction SilentlyContinue |
    Where-Object {
      $_.Length -lt 5MB -and $_.Extension -match "(?i)^\.(log|txt|loge)$" -and $_.LastWriteTime -gt (Get-Date).AddDays(-14)
    } |
    Select-Object -First 200 |
    ForEach-Object {
      $hits = Select-String -LiteralPath $_.FullName -Pattern "4151" -SimpleMatch -ErrorAction SilentlyContinue | Select-Object -First 3
      foreach ($hit in $hits) {
        if ($shown -ge 12) { return }
        Write-Log ("日志 " + $hit.Path + " :" + $hit.LineNumber + " " + $hit.Line.Trim())
        $shown += 1
      }
    }
}
if ($shown -eq 0) { Write-Log "近 14 天的 ASUS 日志里没有 4151 这几个字。弹窗不一定会落盘。" }

Write-Log ("删除项数 " + $removed)
Write-Log "没有把服务重新拉起。先重启，再打开奥创。"
Write-Log "重启后：设置 → 更新中心 → 只点 TUF-RTX5080 的更新。不要点全部更新。"
if ($needReboot) { Write-Log "有文件被占用，必须重启才会删掉。" }

$note = @"
奥创修复中心 4151 第2版已经跑完。

请现在重启电脑。
重启后打开奥创 → 设置 → 更新中心。
只点 TUF-RTX5080 那一行的更新。
不要点「全部更新」，不要重装奥创主程序。

如果重启后还是 4151，把桌面上的「奥创4151修复日志.txt」发回来。
"@
Set-Content -LiteralPath $notePath -Value $note -Encoding UTF8
Write-Log ("说明已写到 " + $notePath)
exit 0

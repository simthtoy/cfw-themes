<#
.SYNOPSIS
  Clash for Windows 一键还原官方原版 app.asar（SHA-256 校验）
#>
[CmdletBinding()]
param(
  [string]$CfwDir = "",
  [switch]$RemoveThemes,
  [switch]$NoLaunch,
  [switch]$SkipProcessStop
)

$ErrorActionPreference = "Stop"

function Write-Info([string]$Msg) { Write-Host "[INFO] $Msg" -ForegroundColor Cyan }
function Write-Ok([string]$Msg)   { Write-Host "[ OK ] $Msg" -ForegroundColor Green }
function Write-Warn([string]$Msg) { Write-Host "[WARN] $Msg" -ForegroundColor Yellow }

function Get-FileSha256([string]$Path) {
  return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Normalize-DirInput([string]$Raw) {
  if ([string]::IsNullOrWhiteSpace($Raw)) { return "" }
  $p = $Raw.Trim().Trim('"').Trim("'")
  if ((Test-Path -LiteralPath $p -PathType Leaf) -and ($p.EndsWith(".exe", [StringComparison]::OrdinalIgnoreCase))) {
    $p = Split-Path -Parent $p
  }
  return $p
}

function Test-ValidCfwDir([string]$Dir) {
  if ([string]::IsNullOrWhiteSpace($Dir)) { return $false }
  return (Test-Path -LiteralPath (Join-Path $Dir "resources\app.asar.orig") -PathType Leaf)
}

function Find-CfwDirectory {
  try {
    $procs = Get-Process -Name "Clash for Windows" -ErrorAction SilentlyContinue
    foreach ($pr in $procs) {
      if ($pr.Path) {
        $d = Split-Path -Parent $pr.Path
        if (Test-ValidCfwDir $d) { return $d }
      }
    }
  } catch {}

  $candidates = @(
    (Join-Path $env:LOCALAPPDATA "Programs\Clash for Windows"),
    (Join-Path $env:ProgramFiles "Clash for Windows"),
    (Join-Path ${env:ProgramFiles(x86)} "Clash for Windows")
  )
  foreach ($c in $candidates) {
    if ($c -and (Test-ValidCfwDir $c)) { return $c }
  }

  try {
    $shell = New-Object -ComObject WScript.Shell
    $lnkRoots = @(
      [Environment]::GetFolderPath("Desktop"),
      [Environment]::GetFolderPath("CommonDesktopDirectory"),
      [Environment]::GetFolderPath("StartMenu"),
      [Environment]::GetFolderPath("CommonStartMenu")
    )
    foreach ($root in $lnkRoots) {
      if (-not $root -or -not (Test-Path -LiteralPath $root)) { continue }
      $lnks = Get-ChildItem -LiteralPath $root -Filter "*.lnk" -Recurse -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -like "*Clash*" }
      foreach ($lnk in $lnks) {
        try {
          $sc = $shell.CreateShortcut($lnk.FullName)
          if ($sc.TargetPath -and ($sc.TargetPath -like "*Clash for Windows.exe")) {
            $d = Split-Path -Parent $sc.TargetPath
            if (Test-ValidCfwDir $d) { return $d }
          }
        } catch {}
      }
    }
  } catch {}

  return ""
}

function Stop-CfwProcesses {
  $names = @("Clash for Windows", "clash-win64")
  foreach ($n in $names) {
    $ps = Get-Process -Name $n -ErrorAction SilentlyContinue
    if ($ps) {
      Write-Info "正在关闭 $n ..."
      $ps | Stop-Process -Force -ErrorAction SilentlyContinue
    }
  }
  for ($i = 0; $i -lt 10; $i++) {
    $alive = Get-Process -Name $names -ErrorAction SilentlyContinue
    if (-not $alive) { break }
    Start-Sleep -Milliseconds 500
  }
  Start-Sleep -Milliseconds 300
}

Write-Host ""
Write-Host "=====================================================" -ForegroundColor Cyan
Write-Host "  Clash for Windows 一键还原原版" -ForegroundColor Cyan
Write-Host "=====================================================" -ForegroundColor Cyan
Write-Host ""

$CfwDir = Normalize-DirInput $CfwDir
if (-not (Test-ValidCfwDir $CfwDir)) {
  $CfwDir = Find-CfwDirectory
}
if (-not (Test-ValidCfwDir $CfwDir)) {
  Write-Warn "未能自动找到含 app.asar.orig 备份的 CFW 目录。"
  $inputPath = Read-Host "请拖入 Clash for Windows.exe 或粘贴其所在文件夹路径后回车"
  $CfwDir = Normalize-DirInput $inputPath
}
if (-not (Test-ValidCfwDir $CfwDir)) {
  throw "未找到 resources\app.asar.orig 备份文件，无法还原。"
}

$ResourcesDir = Join-Path $CfwDir "resources"
$AsarPath     = Join-Path $ResourcesDir "app.asar"
$OrigPath     = Join-Path $ResourcesDir "app.asar.orig"
$OrigShaFile  = Join-Path $ResourcesDir "app.asar.orig.sha256"
$ExePath      = Join-Path $CfwDir "Clash for Windows.exe"

if (-not $SkipProcessStop) {
  Stop-CfwProcesses
}

$origSha = Get-FileSha256 $OrigPath
if (Test-Path -LiteralPath $OrigShaFile -PathType Leaf) {
  $recordedSha = (Get-Content -LiteralPath $OrigShaFile -Raw).Trim().ToLowerInvariant()
  if ($recordedSha -and ($origSha -ne $recordedSha)) {
    throw "原版备份 app.asar.orig 的 SHA-256 与记录不符（期望 $recordedSha，实际 $origSha），已中止。"
  }
}

Copy-Item -LiteralPath $OrigPath -Destination $AsarPath -Force
$restoredSha = Get-FileSha256 $AsarPath
if ($restoredSha -ne $origSha) {
  throw "还原校验失败：app.asar 与 app.asar.orig 哈希不一致。"
}
Write-Ok "已按字节还原官方原版 app.asar (sha256=$($restoredSha.Substring(0,12))...)"

if ($RemoveThemes) {
  $portableThemes = Join-Path $CfwDir "themes"
  $stdThemes = Join-Path $env:USERPROFILE ".config\clash\themes"
  foreach ($td in @($portableThemes, $stdThemes)) {
    if (Test-Path -LiteralPath $td -PathType Container) {
      # Only remove if it belongs to this theme pack
      if (Test-Path -LiteralPath (Join-Path $td "cfw-theme-loader.js") -PathType Leaf) {
        if ($td -eq $portableThemes -or -not (Test-Path -LiteralPath (Join-Path $CfwDir "data") -PathType Container)) {
          Remove-Item -LiteralPath $td -Recurse -Force
          Write-Ok "已清理主题目录: $td"
        }
      }
    }
  }
} else {
  Write-Info "主题文件已保留（如需一并删除，可在命令行附加 -RemoveThemes）。"
}

Write-Host ""
Write-Host "还原完成！" -ForegroundColor Green
Write-Host ""

if (-not $NoLaunch -and (Test-Path -LiteralPath $ExePath -PathType Leaf)) {
  Start-Process -FilePath $ExePath -WorkingDirectory $CfwDir
  Write-Ok "已重新启动 Clash for Windows。"
}

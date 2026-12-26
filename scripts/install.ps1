<#
.SYNOPSIS
  Clash for Windows (v0.20.39) 轻量双主题一键安装脚本（零外部依赖，纯 PowerShell 5.1）
.DESCRIPTION
  - 自动定位 CFW 安装目录（支持安装版与便携版）
  - 首次安装自动备份 resources\app.asar -> app.asar.orig 并记录 SHA-256（绝不覆盖已有原版备份）
  - 仅以追加方式向 dist/electron/index.html 注入 1 行双路径主题加载器，并重新计算 ASAR Pickle 头与 SHA-256 校验块
  - 安装后自动回读校验 index.html / renderer.js / main.js 的 SHA-256
#>
[CmdletBinding()]
param(
  [string]$CfwDir = "",
  [switch]$NoLaunch,
  [switch]$SkipProcessStop
)

$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.Web.Extensions

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$ReleaseRoot = Split-Path -Parent $ScriptDir
$ThemeSrcDir = Join-Path $ReleaseRoot "themes"

$LoaderSnippet = '<script>try{const _p=require(''path''),_fs=require(''fs''),_os=require(''os''),_c=[_p.join(_p.dirname(process.execPath),''themes'',''cfw-theme-loader.js''),_p.join(_os.homedir(),''.config'',''clash'',''themes'',''cfw-theme-loader.js'')];for(const _f of _c){if(_fs.existsSync(_f)){require(_f);break;}}}catch(e){}</script>'

function Write-Info([string]$Msg) { Write-Host "[INFO] $Msg" -ForegroundColor Cyan }
function Write-Ok([string]$Msg)   { Write-Host "[ OK ] $Msg" -ForegroundColor Green }
function Write-Warn([string]$Msg) { Write-Host "[WARN] $Msg" -ForegroundColor Yellow }
function Write-Err([string]$Msg)  { Write-Host "[FAIL] $Msg" -ForegroundColor Red }

function Get-Sha256Hex([byte[]]$Data) {
  $sha = [System.Security.Cryptography.SHA256]::Create()
  try {
    $hash = $sha.ComputeHash($Data)
    return ([BitConverter]::ToString($hash) -replace '-', '').ToLowerInvariant()
  } finally {
    $sha.Dispose()
  }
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
  $asar = Join-Path $Dir "resources\app.asar"
  return (Test-Path -LiteralPath $asar -PathType Leaf)
}

function Find-CfwDirectory {
  # 1. Running process
  try {
    $procs = Get-Process -Name "Clash for Windows" -ErrorAction SilentlyContinue
    foreach ($pr in $procs) {
      if ($pr.Path) {
        $d = Split-Path -Parent $pr.Path
        if (Test-ValidCfwDir $d) { return $d }
      }
    }
  } catch {}

  # 2. Common install paths
  $candidates = @(
    (Join-Path $env:LOCALAPPDATA "Programs\Clash for Windows"),
    (Join-Path $env:ProgramFiles "Clash for Windows"),
    (Join-Path ${env:ProgramFiles(x86)} "Clash for Windows")
  )
  foreach ($c in $candidates) {
    if ($c -and (Test-ValidCfwDir $c)) { return $c }
  }

  # 3. Desktop & Start Menu shortcuts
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

function Read-AsarHeader([byte[]]$Bytes) {
  if ($Bytes.Length -lt 16) { throw "ASAR 文件过小或已损坏。" }
  $hdrOuter = [BitConverter]::ToUInt32($Bytes, 4)
  $jsonLen  = [BitConverter]::ToUInt32($Bytes, 12)
  $payloadStart = 8 + [int64]$hdrOuter
  if ($payloadStart -gt $Bytes.Length -or (16 + [int64]$jsonLen) -gt $Bytes.Length) {
    throw "ASAR Pickle 头部边界异常。"
  }
  $jsonStr = [System.Text.Encoding]::UTF8.GetString($Bytes, 16, [int]$jsonLen)
  $ser = New-Object System.Web.Script.Serialization.JavaScriptSerializer
  $ser.MaxJsonLength = [int]::MaxValue
  $root = $ser.DeserializeObject($jsonStr)
  return [pscustomobject]@{
    HeaderOuter  = $hdrOuter
    JsonLen      = $jsonLen
    PayloadStart = $payloadStart
    JsonStr      = $jsonStr
    Root         = $root
  }
}

function Get-ElectronEntry($Root, [string]$Name) {
  try {
    return $Root["files"]["dist"]["files"]["electron"]["files"][$Name]
  } catch {
    return $null
  }
}

function Test-AsarEntryHash([byte[]]$Bytes, [int64]$PayloadStart, [string]$Label, $Entry) {
  if ($null -eq $Entry) {
    Write-Warn "未找到条目 $Label，跳过校验。"
    return $null
  }
  $off = [int64]$Entry["offset"]
  $sz  = [int]$Entry["size"]
  if (($PayloadStart + $off + $sz) -gt $Bytes.Length) {
    throw "条目 $Label 越界（offset=$off size=$sz fileLen=$($Bytes.Length)）。"
  }
  $slice = New-Object byte[] $sz
  [Buffer]::BlockCopy($Bytes, [int]($PayloadStart + $off), $slice, 0, $sz)
  $actual = Get-Sha256Hex $slice
  if ($Entry.ContainsKey("integrity") -and $Entry["integrity"] -and $Entry["integrity"].ContainsKey("hash")) {
    $expected = ([string]$Entry["integrity"]["hash"]).ToLowerInvariant()
    if ($actual -ne $expected) {
      throw "SHA-256 校验失败: $Label 期望 $expected 实际 $actual"
    }
    Write-Ok "校验通过 $Label (size=$sz, sha256=$($actual.Substring(0,12))...)"
  } else {
    Write-Ok "读取通过 $Label (size=$sz, 无 integrity 字段)"
  }
  return $slice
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
Write-Host "  Clash for Windows 轻量双主题安装器 (图谱 / 水墨)" -ForegroundColor Cyan
Write-Host "=====================================================" -ForegroundColor Cyan
Write-Host ""

# Validate source theme files
foreach ($reqFile in @("blueprint-dark.css", "washi-ink.css", "cfw-theme-loader.js")) {
  $fp = Join-Path $ThemeSrcDir $reqFile
  if (-not (Test-Path -LiteralPath $fp -PathType Leaf)) {
    throw "缺少主题源文件: $fp"
  }
}

# Locate CFW directory
$CfwDir = Normalize-DirInput $CfwDir
if (-not (Test-ValidCfwDir $CfwDir)) {
  if (-not [string]::IsNullOrWhiteSpace($CfwDir)) {
    Write-Warn "指定目录未找到 resources\app.asar: $CfwDir"
  }
  $CfwDir = Find-CfwDirectory
}
if (-not (Test-ValidCfwDir $CfwDir)) {
  Write-Warn "未能自动定位 Clash for Windows 目录。"
  $inputPath = Read-Host "请拖入 Clash for Windows.exe 或粘贴其所在文件夹路径后回车"
  $CfwDir = Normalize-DirInput $inputPath
}
if (-not (Test-ValidCfwDir $CfwDir)) {
  throw "未找到有效的 resources\app.asar，已取消安装。"
}

$ResourcesDir = Join-Path $CfwDir "resources"
$AsarPath     = Join-Path $ResourcesDir "app.asar"
$OrigPath     = Join-Path $ResourcesDir "app.asar.orig"
$OrigShaFile  = Join-Path $ResourcesDir "app.asar.orig.sha256"
$ExePath      = Join-Path $CfwDir "Clash for Windows.exe"

Write-Info "目标目录: $CfwDir"

if (-not $SkipProcessStop) {
  Stop-CfwProcesses
}

# Backup original app.asar (never overwrite existing clean backup)
if (-not (Test-Path -LiteralPath $OrigPath -PathType Leaf)) {
  $curBytes = [System.IO.File]::ReadAllBytes($AsarPath)
  $curHdr = Read-AsarHeader $curBytes
  $curIdx = Get-ElectronEntry $curHdr.Root "index.html"
  if ($null -eq $curIdx) { throw "在 app.asar 中未找到 dist/electron/index.html。" }
  $curSlice = Test-AsarEntryHash $curBytes $curHdr.PayloadStart "dist/electron/index.html (原版检查)" $curIdx
  $curHtml = [System.Text.Encoding]::UTF8.GetString($curSlice)
  if ($curHtml -like "*cfw-theme-loader.js*") {
    throw "当前 app.asar 已注入过加载器，且不存在 app.asar.orig 备份。请先还原官方原版 app.asar。"
  }
  Copy-Item -LiteralPath $AsarPath -Destination $OrigPath -Force
  $origSha = Get-Sha256Hex $curBytes
  [System.IO.File]::WriteAllText($OrigShaFile, $origSha + "`r`n", [System.Text.Encoding]::ASCII)
  Write-Ok "已创建原版备份: app.asar.orig (sha256=$($origSha.Substring(0,12))...)"
} else {
  Write-Info "检测到已有原版备份 app.asar.orig，基于原版重新生成补丁（幂等安装）。"
}

# Always patch from clean app.asar.orig
$origBytes = [System.IO.File]::ReadAllBytes($OrigPath)
$hdr = Read-AsarHeader $origBytes
$idxEntry = Get-ElectronEntry $hdr.Root "index.html"
if ($null -eq $idxEntry) { throw "在 app.asar.orig 中未找到 dist/electron/index.html。" }

$oldOff = [int64]$idxEntry["offset"]
$oldSize = [int]$idxEntry["size"]
$origPayloadStart = [int]$hdr.PayloadStart
$origPayloadLen = $origBytes.Length - $origPayloadStart

$oldHtmlBytes = New-Object byte[] $oldSize
[Buffer]::BlockCopy($origBytes, $origPayloadStart + [int]$oldOff, $oldHtmlBytes, 0, $oldSize)
$oldHtml = [System.Text.Encoding]::UTF8.GetString($oldHtmlBytes)

if ($oldHtml -notmatch "</body>") {
  throw "dist/electron/index.html 中未找到 </body> 标签，无法安全注入。"
}
$newHtml = $oldHtml.Replace("</body>", $LoaderSnippet + "</body>")
$newHtmlBytes = [System.Text.Encoding]::UTF8.GetBytes($newHtml)
$newSize = $newHtmlBytes.Length
$newHash = Get-Sha256Hex $newHtmlBytes
$newOff = [int64]$origPayloadLen

# Surgical replacement ONLY on dist/electron/index.html inside the ASAR JSON header
$hasIntegrity = ($idxEntry.ContainsKey("integrity") -and $idxEntry["integrity"] -and $idxEntry["integrity"].ContainsKey("hash"))
if ($hasIntegrity) {
  $oldHash = [string]$idxEntry["integrity"]["hash"]
  $blockSize = 4194304
  if ($idxEntry["integrity"].ContainsKey("blockSize")) {
    $blockSize = [int]$idxEntry["integrity"]["blockSize"]
  }
  $pattern = '"index\.html":\{"size":' + $oldSize + ',"integrity":\{[^{}]*"hash":"' + [regex]::Escape($oldHash) + '"[^{}]*\},"offset":"' + [regex]::Escape([string]$oldOff) + '"\}'
  $replacement = '"index.html":{"size":' + $newSize + ',"integrity":{"algorithm":"SHA256","hash":"' + $newHash + '","blockSize":' + $blockSize + ',"blocks":["' + $newHash + '"]},"offset":"' + $newOff + '"}'
} else {
  $pattern = '"index\.html":\{"size":' + $oldSize + ',"offset":"' + [regex]::Escape([string]$oldOff) + '"\}'
  $replacement = '"index.html":{"size":' + $newSize + ',"offset":"' + $newOff + '"}'
}

$matches = [regex]::Matches($hdr.JsonStr, $pattern)
if ($matches.Count -ne 1) {
  throw "在 ASAR 头中匹配 dist/electron/index.html 失败（匹配数=$($matches.Count)），已中止且未改动原文件。"
}

$newJsonStr = $hdr.JsonStr.Substring(0, $matches[0].Index) + $replacement + $hdr.JsonStr.Substring($matches[0].Index + $matches[0].Length)
$newJsonBytes = [System.Text.Encoding]::UTF8.GetBytes($newJsonStr)
$newJsonLen = $newJsonBytes.Length
$paddedLen = ($newJsonLen + 3) -band (-bnot 3)
$padCount = $paddedLen - $newJsonLen
$newInner = [uint32](4 + $paddedLen)
$newOuter = [uint32](4 + $newInner)

# Write patched ASAR atomically via temp file
$tmpPath = Join-Path $ResourcesDir "app.asar.patching"
$fs = New-Object System.IO.FileStream($tmpPath, [System.IO.FileMode]::Create, [System.IO.FileAccess]::Write)
$bw = New-Object System.IO.BinaryWriter($fs)
try {
  $bw.Write([uint32]4)
  $bw.Write($newOuter)
  $bw.Write($newInner)
  $bw.Write([uint32]$newJsonLen)
  $bw.Write($newJsonBytes)
  if ($padCount -gt 0) {
    $bw.Write((New-Object byte[] $padCount))
  }
  $bw.Write($origBytes, $origPayloadStart, $origPayloadLen)
  $bw.Write($newHtmlBytes)
} finally {
  $bw.Dispose()
  $fs.Dispose()
}

# Verify patched temp ASAR BEFORE replacing app.asar
$checkBytes = [System.IO.File]::ReadAllBytes($tmpPath)
$checkHdr = Read-AsarHeader $checkBytes
$vIdxBytes = Test-AsarEntryHash $checkBytes $checkHdr.PayloadStart "dist/electron/index.html" (Get-ElectronEntry $checkHdr.Root "index.html")
$vIdxHtml = [System.Text.Encoding]::UTF8.GetString($vIdxBytes)
if ($vIdxHtml -notlike "*cfw-theme-loader.js*") {
  Remove-Item -LiteralPath $tmpPath -Force -ErrorAction SilentlyContinue
  throw "回读校验失败：index.html 中未检测到主题加载器。"
}
$null = Test-AsarEntryHash $checkBytes $checkHdr.PayloadStart "dist/electron/renderer.js" (Get-ElectronEntry $checkHdr.Root "renderer.js")
$null = Test-AsarEntryHash $checkBytes $checkHdr.PayloadStart "dist/electron/main.js" (Get-ElectronEntry $checkHdr.Root "main.js")

Move-Item -LiteralPath $tmpPath -Destination $AsarPath -Force
Write-Ok "app.asar 补丁写入并校验成功 (size=$($checkBytes.Length) bytes)"

# Install theme files (portable mode -> <CfwDir>\themes ; standard -> %USERPROFILE%\.config\clash\themes)
$isPortable = Test-Path -LiteralPath (Join-Path $CfwDir "data") -PathType Container
$ThemeDstDir = if ($isPortable) {
  Join-Path $CfwDir "themes"
} else {
  Join-Path $env:USERPROFILE ".config\clash\themes"
}
New-Item -ItemType Directory -Force -Path $ThemeDstDir | Out-Null

foreach ($f in @("blueprint-dark.css", "washi-ink.css", "cfw-theme-loader.js")) {
  Copy-Item -LiteralPath (Join-Path $ThemeSrcDir $f) -Destination (Join-Path $ThemeDstDir $f) -Force
}
$activeFile = Join-Path $ThemeDstDir "active.txt"
if (-not (Test-Path -LiteralPath $activeFile -PathType Leaf)) {
  [System.IO.File]::WriteAllText($activeFile, "blueprint`n", [System.Text.Encoding]::ASCII)
}
Write-Ok "主题文件已部署到: $ThemeDstDir"
Write-Host ""
Write-Host "安装完成！启动 CFW 后，在左下角即可一键切换「图谱 / 水墨 / 原版」。" -ForegroundColor Green
Write-Host "如需彻底还原官方原版，请双击运行「还原原版.bat」。" -ForegroundColor Gray
Write-Host ""

if (-not $NoLaunch -and (Test-Path -LiteralPath $ExePath -PathType Leaf)) {
  Start-Process -FilePath $ExePath -WorkingDirectory $CfwDir
  Write-Ok "已重新启动 Clash for Windows。"
}

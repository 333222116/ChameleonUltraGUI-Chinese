# =============================================================================
#  变色龙手机版 · 一键升级脚本  (update.ps1)
#  版本 2.0.0  ·  Windows 10/11  ·  PowerShell 5.1 / 7.x
#
#  用途：下载上游最新源码 → 按序打 12 个补丁 → 回归测试 → 编译 APK → 归档
#
#  用法：
#    双击 一键升级.bat
#    或 powershell -NoProfile -ExecutionPolicy Bypass -File D:\cu-maint\update.ps1
#
#  参数：
#    -Ref <分支/标签>    默认 main（如 -Ref 1.4）
#    -SkipTests          跳过回归测试
#    -SkipBuild          只下载 + 打补丁 + 设版本号，不编译
#    -Rollback           回滚到上一次成功构建的源码
#    -Doctor             环境/网络/补丁/状态体检，不做任何修改
#    -Source auto|files|zip|cache
#                        auto=本地缓存优先，缺失走 CDN，最后整包兜底
#                        files=只用逐文件 CDN   zip=只用整包
#                        cache=只用本地缓存（离线）
#    -Jobs <1-32>        并发下载数（默认 16）
#
#  退出码：0 成功 / 2 补丁冲突 / 3 测试失败 / 4 构建或环境错误 / 5 下载或状态错误
# =============================================================================
[CmdletBinding()]
param(
  [string]$Ref,
  [switch]$SkipTests,
  [switch]$SkipBuild,
  [switch]$Rollback,
  [switch]$Doctor,
  [ValidateSet('auto', 'files', 'zip', 'cache')]
  [string]$Source = 'auto',
  [int]$Jobs = 0
)

$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false) } catch { }
try { $OutputEncoding = New-Object System.Text.UTF8Encoding($false) } catch { }

# ------------------------------------------------------------------ 基础路径
$script:Root = $PSScriptRoot
if ([string]::IsNullOrWhiteSpace($script:Root)) {
  $script:Root = Split-Path -Parent $MyInvocation.MyCommand.Definition
}
$script:Root = [IO.Path]::GetFullPath($script:Root).TrimEnd('\')

$script:Work = Join-Path $script:Root 'work\src'
$script:SnapRoot = Join-Path $script:Root 'work\snapshots'
$script:Tmp = Join-Path $script:Root 'work\_tmp'
$script:CacheDir = Join-Path $script:Root 'cache'
$script:ObjectDir = Join-Path $script:CacheDir 'objects'
$script:ZipCache = Join-Path $script:CacheDir 'zip'
$script:OutDir = Join-Path $script:Root 'out'
$script:StateDir = Join-Path $script:Root 'state'
$script:PatchDir = Join-Path $script:Root 'patches'
$script:LogDir = Join-Path $script:Root 'logs'

foreach ($d in @($script:OutDir, $script:StateDir, $script:LogDir, $script:SnapRoot, $script:Tmp, $script:ObjectDir, $script:ZipCache)) {
  if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Force -Path $d | Out-Null }
}

$script:Stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$script:LogFile = Join-Path $script:LogDir ('update-' + $script:Stamp + '.log')
$script:StartedAt = Get-Date
$script:Lock = $null
$script:LogWriter = $null

# ------------------------------------------------------------------ 配置读取
$script:Cfg = @{}
$cfgFile = Join-Path $script:Root 'config.json'
if (Test-Path -LiteralPath $cfgFile) {
  try {
    $cfgText = [IO.File]::ReadAllText($cfgFile)
    if (-not [string]::IsNullOrWhiteSpace($cfgText)) {
      $cfgObj = $cfgText | ConvertFrom-Json
      foreach ($p in $cfgObj.PSObject.Properties) { $script:Cfg[$p.Name] = $p.Value }
    }
  } catch {
    Write-Warning ('config.json 解析失败，已忽略：' + $_.Exception.Message)
  }
}

function Get-Cfg {
  param([string]$Name, $Default = $null)
  if ($script:Cfg.ContainsKey($Name)) {
    $v = $script:Cfg[$Name]
    if ($null -ne $v -and -not [string]::IsNullOrWhiteSpace([string]$v)) { return $v }
  }
  return $Default
}

$script:Repo = [string](Get-Cfg 'upstreamRepo' 'GameTec-live/ChameleonUltraGUI')
if (-not $Ref) { $Ref = [string](Get-Cfg 'defaultRef' 'main') }
$script:Ref = $Ref
$script:GitHubToken = [string](Get-Cfg 'githubToken' '')
if (-not $script:GitHubToken) {
  if ($env:GITHUB_TOKEN) { $script:GitHubToken = $env:GITHUB_TOKEN }
  elseif ($env:GH_TOKEN) { $script:GitHubToken = $env:GH_TOKEN }
}
if ($Jobs -le 0) { $Jobs = [int](Get-Cfg 'jobs' 16) }
$script:Jobs = [Math]::Min(32, [Math]::Max(2, $Jobs))
$script:KeepSnapshots = [Math]::Max(2, [int](Get-Cfg 'keepSnapshots' 3))
$script:KeepApks = [Math]::Max(2, [int](Get-Cfg 'keepApks' 5))
$script:KeepLogDays = [Math]::Max(7, [int](Get-Cfg 'keepLogDays' 30))

# dev 根目录：配置 > 与脚本同盘的 dev > 现有 D:\dev
$script:DevRoot = [string](Get-Cfg 'devRoot' '')
if (-not $script:DevRoot) {
  $driveRoot = [IO.Path]::GetPathRoot($script:Root)
  $guess = Join-Path $driveRoot 'dev'
  if (Test-Path -LiteralPath $guess) { $script:DevRoot = $guess }
  elseif (Test-Path -LiteralPath 'D:\dev') { $script:DevRoot = 'D:\dev' }
  else { $script:DevRoot = $guess }
}

# ------------------------------------------------------------------ 日志
try {
  $script:LogWriter = New-Object System.IO.StreamWriter($script:LogFile, $true, (New-Object System.Text.UTF8Encoding($true)))
  $script:LogWriter.AutoFlush = $true
} catch { }

function Say {
  param([string]$Message = '', [string]$Color = 'Gray')
  $line = '[' + (Get-Date -Format 'HH:mm:ss') + '] ' + $Message
  Write-Host $line -ForegroundColor $Color
  if ($script:LogWriter) { try { $script:LogWriter.WriteLine($line) } catch { } }
}

function Fail {
  param([string]$Message, [int]$Code = 4)
  Say $Message 'Red'
  exit $Code
}

function Step {
  param([int]$Number, [string]$Title)
  Say ''
  Say ('{0}/8 {1} ...' -f $Number, $Title) 'Cyan'
}

# ------------------------------------------------------------------ 通用工具
function Invoke-Curl {
  param([string[]]$Arguments)
  if (-not $script:CurlExe) { throw 'curl 不可用' }
  $prevEap = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  try {
    $out = & $script:CurlExe @Arguments 2>&1
    return [pscustomobject]@{ Code = $LASTEXITCODE; Output = (@($out) -join "`n") }
  } finally { $ErrorActionPreference = $prevEap }
}

function Invoke-Git {
  param([string[]]$Arguments, [string]$WorkingDirectory)
  $prevEap = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  Push-Location -LiteralPath $WorkingDirectory
  try {
    $out = & git @Arguments 2>&1
    return [pscustomobject]@{ Code = $LASTEXITCODE; Output = (@($out) -join "`n") }
  } finally { Pop-Location; $ErrorActionPreference = $prevEap }
}

function Get-GitBlobSha1 {
  param([string]$Path)
  $bytes = [IO.File]::ReadAllBytes($Path)
  $header = [Text.Encoding]::ASCII.GetBytes('blob ' + $bytes.Length + "`0")
  $buffer = New-Object byte[] ($header.Length + $bytes.Length)
  [Array]::Copy($header, 0, $buffer, 0, $header.Length)
  [Array]::Copy($bytes, 0, $buffer, $header.Length, $bytes.Length)
  $sha1 = [Security.Cryptography.SHA1]::Create()
  try { $hash = $sha1.ComputeHash($buffer) } finally { $sha1.Dispose() }
  return (($hash | ForEach-Object { $_.ToString('x2') }) -join '')
}

function Remove-Tree {
  param([string]$Path)
  $ErrorActionPreference = 'Continue'
  if (-not (Test-Path -LiteralPath $Path)) { return }
  for ($i = 0; $i -lt 3; $i++) {
    try {
      Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction Stop
      return
    } catch {
      try {
        Get-ChildItem -LiteralPath $Path -Recurse -Force -ErrorAction SilentlyContinue |
          ForEach-Object { try { $_.Attributes = [IO.FileAttributes]::Normal } catch { } }
      } catch { }
      Start-Sleep -Seconds (1 + $i)
    }
  }
  if (Test-Path -LiteralPath $Path) {
    & cmd.exe /c ('rmdir /s /q "' + $Path + '"') 2>&1 | Out-Null
  }
  if (Test-Path -LiteralPath $Path) { throw ('无法删除目录（可能被占用）：' + $Path) }
}

function Copy-Tree {
  param(
    [string]$Source,
    [string]$Destination,
    [switch]$Mirror,
    [string[]]$Exclude = @()
  )
  $ErrorActionPreference = 'Continue'
  if (-not (Test-Path -LiteralPath $Destination)) { New-Item -ItemType Directory -Force -Path $Destination | Out-Null }
  $robocopy = Get-Command 'robocopy.exe' -ErrorAction SilentlyContinue
  if (-not $robocopy) {
    # 没有 robocopy 时退回 Copy-Item
    if ($Mirror) { Get-ChildItem -LiteralPath $Destination -Force | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue }
    Copy-Item -Path (Join-Path $Source '*') -Destination $Destination -Recurse -Force
    return
  }
  $args = @($Source, $Destination)
  if ($Mirror) { $args += '/MIR' } else { $args += '/E' }
  $args += @('/NFL', '/NDL', '/NJH', '/NJS', '/NP', '/R:2', '/W:2', '/XJ')
  if ($Exclude.Count -gt 0) { $args += '/XD'; $args += $Exclude }
  & $robocopy.Source @args 2>&1 | Out-Null
  $code = $LASTEXITCODE
  if ($code -ge 8) { throw ('目录复制失败（robocopy ' + $code + '）：' + $Source + ' -> ' + $Destination) }
}

function Copy-FileRetry {
  param([string]$Source, [string]$Destination, [int]$Attempts = 3)
  for ($i = 1; $i -le $Attempts; $i++) {
    try {
      $parent = Split-Path -Parent $Destination
      if ($parent -and -not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }
      Copy-Item -LiteralPath $Source -Destination $Destination -Force -ErrorAction Stop
      return $true
    } catch {
      if ($i -ge $Attempts) { return $false }
      Start-Sleep -Seconds (1 + $i)
    }
  }
  return $false
}

function Format-Bytes {
  param([double]$Bytes)
  if ($Bytes -ge 1GB) { return ('{0:N1} GB' -f ($Bytes / 1GB)) }
  if ($Bytes -ge 1MB) { return ('{0:N1} MB' -f ($Bytes / 1MB)) }
  if ($Bytes -ge 1KB) { return ('{0:N0} KB' -f ($Bytes / 1KB)) }
  return ('{0:N0} B' -f $Bytes)
}

# ------------------------------------------------------------------ 环境定位
function Find-FlutterHome {
  $cands = New-Object System.Collections.Generic.List[string]
  $c = Get-Cfg 'flutterHome' ''
  if ($c) { $cands.Add([string]$c) }
  if ($env:FLUTTER_HOME) { $cands.Add($env:FLUTTER_HOME) }
  if ($script:DevRoot) { $cands.Add((Join-Path $script:DevRoot 'flutter')) }
  $cands.Add('C:\flutter')
  $cands.Add('D:\flutter')
  $cmd = Get-Command 'flutter.bat' -ErrorAction SilentlyContinue
  if ($cmd -and $cmd.Source -like '*\Windows\System32\*') { $cmd = $null }
  if ($cmd) { $cands.Add((Split-Path -Parent (Split-Path -Parent $cmd.Source))) }
  foreach ($p in $cands) {
    if (-not $p) { continue }
    if (Test-Path -LiteralPath (Join-Path $p 'bin\flutter.bat')) { return [IO.Path]::GetFullPath($p).TrimEnd('\') }
  }
  return $null
}

function Find-JavaHome {
  $cands = New-Object System.Collections.Generic.List[string]
  $c = Get-Cfg 'javaHome' ''
  if ($c) { $cands.Add([string]$c) }
  if ($env:JAVA_HOME) { $cands.Add($env:JAVA_HOME) }
  foreach ($p in $cands) {
    if ($p -and (Test-Path -LiteralPath (Join-Path $p 'bin\java.exe'))) { return [IO.Path]::GetFullPath($p).TrimEnd('\') }
  }
  $jdkRoot = Join-Path $script:DevRoot 'jdk'
  if (Test-Path -LiteralPath $jdkRoot) {
    $dirs = @(Get-ChildItem -LiteralPath $jdkRoot -Directory -ErrorAction SilentlyContinue |
      Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'bin\java.exe') })
    $pick = @($dirs | Where-Object { $_.Name -match '17' } | Sort-Object Name -Descending)
    if ($pick.Count -eq 0) { $pick = @($dirs | Sort-Object Name -Descending) }
    if ($pick.Count -gt 0) { return $pick[0].FullName.TrimEnd('\') }
  }
  $cmd = Get-Command 'java.exe' -ErrorAction SilentlyContinue
  if ($cmd -and $cmd.Source -notlike '*\Windows\System32\*') {
    return (Split-Path -Parent (Split-Path -Parent $cmd.Source))
  }
  return $null
}

function Find-AndroidHome {
  $cands = New-Object System.Collections.Generic.List[string]
  $c = Get-Cfg 'androidHome' ''
  if ($c) { $cands.Add([string]$c) }
  if ($env:ANDROID_HOME) { $cands.Add($env:ANDROID_HOME) }
  if ($env:ANDROID_SDK_ROOT) { $cands.Add($env:ANDROID_SDK_ROOT) }
  if ($script:DevRoot) { $cands.Add((Join-Path $script:DevRoot 'android-sdk')) }
  if ($env:LOCALAPPDATA) { $cands.Add((Join-Path $env:LOCALAPPDATA 'Android\Sdk')) }
  $cands.Add('C:\Android\Sdk')
  foreach ($p in $cands) {
    if (-not $p) { continue }
    if ((Test-Path -LiteralPath (Join-Path $p 'platforms')) -or (Test-Path -LiteralPath (Join-Path $p 'platform-tools'))) {
      return [IO.Path]::GetFullPath($p).TrimEnd('\')
    }
  }
  return $null
}

function Resolve-BuildDir {
  param([string]$CfgName, [string]$Sub)
  $v = Get-Cfg $CfgName ''
  if ($v) { return [string]$v }
  if ($script:DevRoot -and (Test-Path -LiteralPath $script:DevRoot)) { return (Join-Path $script:DevRoot $Sub) }
  return (Join-Path $script:Root ('.build\' + $Sub))
}

# ------------------------------------------------------------------ 状态文件
function Read-State {
  $final = Join-Path $script:StateDir 'last_build.json'
  foreach ($cand in @($final, ($final + '.bak'))) {
    if (-not (Test-Path -LiteralPath $cand)) { continue }
    try {
      $raw = [IO.File]::ReadAllText($cand)
      if ([string]::IsNullOrWhiteSpace($raw)) { continue }
      return ($raw | ConvertFrom-Json)
    } catch { }
  }
  return $null
}

function Write-State {
  param($StateObject)
  $final = Join-Path $script:StateDir 'last_build.json'
  $tmp = Join-Path $script:StateDir ('last_build.' + $PID + '.tmp')
  $json = $StateObject | ConvertTo-Json -Depth 8
  [IO.File]::WriteAllText($tmp, $json, (New-Object System.Text.UTF8Encoding($true)))
  if (Test-Path -LiteralPath $final) {
    try { Copy-Item -LiteralPath $final -Destination ($final + '.bak') -Force -ErrorAction SilentlyContinue } catch { }
  }
  Move-Item -LiteralPath $tmp -Destination $final -Force
}

# ------------------------------------------------------------------ 体检模式
function Invoke-Doctor {
  Say '==============================================================' 'Cyan'
  Say ' 环境体检（不修改任何文件）' 'Cyan'
  Say '==============================================================' 'Cyan'
  $bad = 0

  Say ('PowerShell : ' + $PSVersionTable.PSVersion.ToString())
  Say ('脚本目录   : ' + $script:Root)
  Say ('临时文件   : ' + $script:Tmp)
  Say ('上游仓库   : ' + $script:Repo + ' @ ' + $script:Ref)
  Say ''

  $flutterHome = Find-FlutterHome
  if ($flutterHome) {
    Say ('[OK] Flutter    : ' + $flutterHome)
    $dart = Join-Path $flutterHome 'bin\cache\dart-sdk\bin\dart.exe'
    if (Test-Path -LiteralPath $dart) { Say '[OK] Dart SDK   : 已就绪' }
    else { Say '[!!] Dart SDK   : 缺失。先运行一次 flutter --version 完成初始化' 'Red'; $bad++ }
  } else { Say '[!!] Flutter    : 未找到（可写 config.json 的 flutterHome）' 'Red'; $bad++ }

  $javaHome = Find-JavaHome
  if ($javaHome) { Say ('[OK] JDK        : ' + $javaHome) } else { Say '[!!] JDK        : 未找到' 'Red'; $bad++ }

  $androidHome = Find-AndroidHome
  if ($androidHome) {
    Say ('[OK] Android SDK: ' + $androidHome)
    if (Test-Path -LiteralPath (Join-Path $androidHome 'platforms\android-36')) { Say '[OK] Platform 36: 存在' }
    else { Say '[!!] Platform 36: 未找到，compileSdk 36 会失败' 'Yellow' }
  } else { Say '[!!] Android SDK: 未找到' 'Red'; $bad++ }

  foreach ($tool in @('git', 'curl')) {
    $t = Get-Command ($tool + '.exe') -ErrorAction SilentlyContinue
    if ($t) { Say ('[OK] ' + $tool.PadRight(11) + ': ' + $t.Source) }
    else { Say ('[!!] ' + $tool.PadRight(11) + ': 未找到') 'Red'; $bad++ }
  }

  $patches = @(Get-ChildItem -Path (Join-Path $script:PatchDir '*.patch') -ErrorAction SilentlyContinue | Sort-Object Name)
  if ($patches.Count -eq 0) { Say '[!!] 补丁       : patches 目录为空' 'Red'; $bad++ }
  else { Say ('[OK] 补丁       : ' + $patches.Count + ' 个，合计 ' + (Format-Bytes (($patches | Measure-Object Length -Sum).Sum))) }

  $state = Read-State
  if ($state -and $state.versionCode) {
    Say ('[OK] 上次构建   : ' + $state.versionName + ' (cu.' + $state.versionCode + ')  ' + $state.apk)
    if ($state.previous -and $state.previous.stamp) { Say ('     上一版     : ' + $state.previous.stamp + '  ' + $state.previous.apk) }
  } else { Say '[!!] 构建记录   : state\last_build.json 不存在或损坏（版本号会重新起算）' 'Yellow' }

  $objects = @(Get-ChildItem -LiteralPath $script:ObjectDir -Recurse -File -ErrorAction SilentlyContinue)
  if ($objects.Count -gt 0) {
    Say ('[OK] 源码缓存   : ' + $objects.Count + ' 个对象，' + (Format-Bytes (($objects | Measure-Object Length -Sum).Sum)))
  } else { Say '[--] 源码缓存   : 空（首次运行会全量下载）' 'DarkGray' }

  $snaps = @(Get-ChildItem -LiteralPath $script:SnapRoot -Directory -ErrorAction SilentlyContinue)
  Say ('     快照       : ' + $snaps.Count + ' 份')

  $apks = @(Get-ChildItem -Path (Join-Path $script:OutDir '*.apk') -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending)
  if ($apks.Count -gt 0) { Say ('[OK] 产物       : ' + $apks.Count + ' 个 APK，最新 ' + $apks[0].Name) }

  try {
    $drive = (Get-PSDrive -Name ([IO.Path]::GetPathRoot($script:Root).Substring(0, 1)) -ErrorAction Stop)
    $freeGB = [math]::Round($drive.Free / 1GB, 1)
    $color = 'Green'; if ($freeGB -lt 5) { $color = 'Yellow' }; if ($freeGB -lt 2) { $color = 'Red'; $bad++ }
    Say ('[' + $(if ($freeGB -ge 2) { 'OK' } else { '!!' }) + '] 可用空间   : ' + $freeGB + ' GB') $color
  } catch { }

  if ($script:CurlExe) {
    Say ''
    Say '网络探测：'
    $probe = @(
      @{ Name = 'GitHub API'; Url = ('https://api.github.com/repos/' + $script:Repo) },
      @{ Name = 'jsDelivr  '; Url = ('https://cdn.jsdelivr.net/gh/' + $script:Repo + '@' + $script:Ref + '/chameleonultragui/pubspec.yaml') }
    )
    foreach ($p in $probe) {
      $sw = [Diagnostics.Stopwatch]::StartNew()
      $r = Invoke-Curl -Arguments @('-sS', '-o', 'NUL', '-w', '%{http_code}', '--connect-timeout', '10', '--max-time', '20', '--ssl-no-revoke', $p.Url)
      $sw.Stop()
      $code = ($r.Output -split "`n")[-1].Trim()
      if ($code -eq '200') { Say ('  [OK] ' + $p.Name + ' 200  ' + [math]::Round($sw.Elapsed.TotalSeconds, 1) + 's') 'Green' }
      else { Say ('  [!!] ' + $p.Name + ' ' + $code + '  ' + [math]::Round($sw.Elapsed.TotalSeconds, 1) + 's（下载可能失败）') 'Yellow' }
    }
  }

  Say ''
  if ($bad -gt 0) { Say ('体检完成：' + $bad + ' 项需要处理') 'Yellow'; return 4 }
  Say '体检完成：全部正常' 'Green'
  return 0
}

# ------------------------------------------------------------------ 回滚
function Invoke-Rollback {
  $state = Read-State
  if (-not $state -or -not $state.stamp) { Fail '没有历史构建记录（state\last_build.json），无法回滚' 5 }
  $prev = $state.previous
  if (-not $prev -or -not $prev.stamp) { Fail '没有上一版记录可回滚（可能只构建过一次）' 5 }

  $snap = Join-Path $script:SnapRoot $prev.stamp
  if (-not (Test-Path -LiteralPath $snap)) { $snap = Join-Path $script:Root ('work\src-' + $prev.stamp) }
  if (-not (Test-Path -LiteralPath $snap)) {
    $avail = @(Get-ChildItem -LiteralPath $script:SnapRoot -Directory -ErrorAction SilentlyContinue | Sort-Object Name -Descending)
    $names = ($avail | ForEach-Object { $_.Name }) -join ', '
    if (-not $names) { $names = '（无）' }
    Fail ('找不到上一版源码快照：' + $prev.stamp + "`n可用快照：" + $names + "`n说明：旧版本可能已按保留策略清理，只能重新下载 " + $script:Ref + ' 重新构建。') 5
  }

  Say ('回滚到 ' + $prev.stamp + '（cu.' + $prev.versionCode + '）...') 'Yellow'
  if (Test-Path -LiteralPath $script:Work) {
    $backup = Join-Path $script:Root ('work\pre-rollback-' + $script:Stamp)
    try { Copy-Tree -Source $script:Work -Destination $backup -Exclude @('build', '.dart_tool', '.gradle') }
    catch { Say ('  当前源码备份失败（继续回滚）：' + $_.Exception.Message) 'Yellow' }
    # 回滚备份只保留最近一份
    $oldBackups = @(Get-ChildItem -Path (Join-Path $script:Root 'work\pre-rollback-*') -Directory -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending)
    if ($oldBackups.Count -gt 1) {
      $oldBackups | Select-Object -Skip 1 | ForEach-Object { try { Remove-Tree $_.FullName } catch { } }
    }
  }
  Copy-Tree -Source $snap -Destination $script:Work -Mirror

  $apk = $null
  if ($prev.apk) { $apk = Join-Path $script:OutDir ([string]$prev.apk) }
  if ($apk -and (Test-Path -LiteralPath $apk -PathType Leaf)) {
    $okHash = $true
    if ($prev.sha256) {
      $hash = (Get-FileHash -LiteralPath $apk -Algorithm SHA256).Hash
      if ($hash -ne [string]$prev.sha256) { $okHash = $false }
    }
    if ($okHash) { Say ('可用 APK：' + $apk + '（' + (Format-Bytes (Get-Item -LiteralPath $apk).Length) + '）') 'Green' }
    else { Say ('上一版 APK 校验值不符，建议重新构建：' + $apk) 'Yellow' }
  } else {
    Say '上一版 APK 已被清理，源码已回滚，重新运行一次即可编译出对应版本' 'Yellow'
  }
  Say ('源码已回滚：' + $script:Work) 'Green'
  Say '注意：构建记录未改动，下次升级会生成更高的 versionCode（可正常覆盖安装）。' 'Gray'
}

# ------------------------------------------------------------------ 上游清单
function Get-UpstreamTree {
  if ($script:Repo -notmatch '^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$') { Fail ('上游仓库名不合法：' + $script:Repo) 5 }
  if ($script:Ref -notmatch '^[A-Za-z0-9._/-]+$') { Fail ('分支/标签名不合法（只允许字母数字和 . _ / -）：' + $script:Ref) 5 }
  $api = 'https://api.github.com/repos/' + $script:Repo + '/git/trees/' + $script:Ref + '?recursive=1'
  $jsonPath = Join-Path $script:Tmp 'tree.json'
  $headers = @('-H', 'Accept: application/vnd.github+json', '-H', 'User-Agent: cu-maint/2.0')
  if ($script:GitHubToken) { $headers += @('-H', ('Authorization: Bearer ' + $script:GitHubToken)) }

  $lastError = ''
  for ($attempt = 1; $attempt -le 3; $attempt++) {
    if (Test-Path -LiteralPath $jsonPath) { Remove-Item -LiteralPath $jsonPath -Force -ErrorAction SilentlyContinue }
    $r = Invoke-Curl -Arguments (@('-sS', '-L', '--connect-timeout', '15', '--max-time', '90', '--ssl-no-revoke', '-o', $jsonPath) + $headers + @($api))
    if ($r.Code -eq 0 -and (Test-Path -LiteralPath $jsonPath) -and (Get-Item -LiteralPath $jsonPath).Length -gt 0) {
      $raw = [IO.File]::ReadAllText($jsonPath)
      try {
        $tree = $raw | ConvertFrom-Json
      } catch {
        $lastError = '返回内容不是 JSON：' + $raw.Substring(0, [Math]::Min(200, $raw.Length))
        Start-Sleep -Seconds (2 * $attempt); continue
      }
      if ($tree.tree) {
        if ($tree.truncated) { Say '  警告：上游文件清单被截断（仓库过大），可能有文件遗漏' 'Yellow' }
        return [pscustomobject]@{ Sha = [string]$tree.sha; Files = @($tree.tree | Where-Object { $_.type -eq 'blob' }) }
      }
      $lastError = '清单为空，引用 "' + $script:Ref + '" 可能不存在'
      if ($tree.message) { $lastError = [string]$tree.message }
    } else {
      $lastError = 'curl 退出码 ' + $r.Code
      if (Test-Path -LiteralPath $jsonPath) {
        try {
          $body = [IO.File]::ReadAllText($jsonPath)
          if ($body) { $lastError = $body.Substring(0, [Math]::Min(300, $body.Length)) }
        } catch { }
      }
    }
    Start-Sleep -Seconds (2 * $attempt)
  }
  Fail ('无法获取上游文件清单（' + $script:Ref + '）：' + $lastError + "`n如果是 GitHub API 限流，可在 config.json 填 githubToken 或设置 GITHUB_TOKEN。") 5
}

function Select-UpstreamFiles {
  param($TreeFiles)
  $keepAssets = @(
    'chameleonultragui/assets/black-ultra-standing-front.webp',
    'chameleonultragui/assets/black-lite-standing-front.webp',
    'chameleonultragui/assets/black-ultra-standing-front-flashing.webp',
    'chameleonultragui/assets/black-lite-standing-front-flashing.webp',
    'chameleonultragui/assets/logo.png',
    'chameleonultragui/assets/foreground-color.png',
    'chameleonultragui/assets/background-color.png',
    'chameleonultragui/assets/foreground-bw.png',
    'chameleonultragui/assets/logo-color-desktop.png',
    'chameleonultragui/assets/fonts/RobotoMono-Regular.ttf',
    'chameleonultragui/assets/licenses/BSD-3-Clause.md',
    'chameleonultragui/assets/licenses/GPL3.md',
    'chameleonultragui/assets/licenses/LGPL3.md',
    'chameleonultragui/assets/licenses/MIT.md'
  )
  $skipPrefix = @(
    'chameleonultragui/ios/', 'chameleonultragui/macos/', 'chameleonultragui/windows/',
    'chameleonultragui/linux/', 'chameleonultragui/debian/', 'chameleonultragui/flatpak/',
    'chameleonultragui/fastlane/', 'chameleonultragui/web/',
    '.github/', '.vscode/'
  )
  $result = New-Object System.Collections.Generic.List[object]
  foreach ($b in $TreeFiles) {
    $p = [string]$b.path
    if (-not $p.StartsWith('chameleonultragui/')) { continue }
    $skip = $false
    foreach ($prefix in $skipPrefix) { if ($p.StartsWith($prefix)) { $skip = $true; break } }
    if ($skip) { continue }
    if ($p.StartsWith('chameleonultragui/assets/')) {
      if ($keepAssets -notcontains $p) { continue }
    }
    $result.Add([pscustomobject]@{
      FullPath = $p
      Rel      = $p.Substring('chameleonultragui/'.Length)
      Size     = [long]$b.size
      Sha      = [string]$b.sha
    })
  }
  return @($result | Sort-Object Rel)
}

# ------------------------------------------------------------------ 下载缓存
function Get-ObjectPath {
  param([string]$Sha)
  return (Join-Path $script:ObjectDir ($Sha.Substring(0, 2) + '\' + $Sha))
}

function Test-CachedObject {
  param([string]$Sha, [long]$Size)
  $p = Get-ObjectPath $Sha
  if (-not (Test-Path -LiteralPath $p)) { return $false }
  $item = Get-Item -LiteralPath $p
  if ($item.Length -ne $Size) {
    Remove-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue
    return $false
  }
  if ((Get-GitBlobSha1 -Path $p) -ne $Sha) {
    Remove-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue
    return $false
  }
  return $true
}

function Save-ObjectFromFile {
  param([string]$Path, [string]$Sha, [long]$Size)
  if (-not (Test-Path -LiteralPath $Path)) { return $false }
  if ((Get-Item -LiteralPath $Path).Length -ne $Size) { return $false }
  if ((Get-GitBlobSha1 -Path $Path) -ne $Sha) { return $false }
  $dst = Get-ObjectPath $Sha
  $parent = Split-Path -Parent $dst
  if (-not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }
  Move-Item -LiteralPath $Path -Destination $dst -Force
  return $true
}

function Copy-ObjectToWork {
  param($File)
  $src = Get-ObjectPath $File.Sha
  if (-not (Test-Path -LiteralPath $src)) { throw ('缓存对象缺失：' + $File.Sha) }
  $dst = Join-Path $script:Work ($File.Rel -replace '/', '\')
  $parent = Split-Path -Parent $dst
  if (-not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }
  [IO.File]::Copy($src, $dst, $true)
}

function Invoke-DownloadPhase {
  param(
    [object[]]$Items,
    [string]$UrlTemplate,
    [string]$Label
  )
  if ($Items.Count -eq 0) { return @() }
  $dlDir = Join-Path $script:Tmp 'dl'
  if (-not (Test-Path -LiteralPath $dlDir)) { New-Item -ItemType Directory -Force -Path $dlDir | Out-Null }
  Get-ChildItem -Path (Join-Path $dlDir '*.part') -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue

  $cfgPath = Join-Path $script:Tmp ('curl-' + $Label + '.cfg')
  $lines = New-Object System.Collections.Generic.List[string]
  foreach ($opt in @('location', 'fail', 'silent', 'show-error', 'compressed', 'ssl-no-revoke', 'create-dirs', 'connect-timeout = 20', 'max-time = 300', 'retry = 2', 'retry-delay = 2', 'keepalive-time = 90')) {
    $lines.Add($opt)
  }
  if ($Items.Count -gt 1) {
    $lines.Add('parallel')
    $lines.Add('parallel-max = ' + $script:Jobs)
  }
  foreach ($it in $Items) {
    $url = $UrlTemplate.Replace('{repo}', $script:Repo).Replace('{ref}', $script:Ref).Replace('{path}', $it.FullPath).Replace('{sha}', $it.Sha)
    $lines.Add('url = "' + $url + '"')
    $lines.Add('output = "' + $it.Sha + '.part"')
  }
  [IO.File]::WriteAllLines($cfgPath, $lines, (New-Object System.Text.UTF8Encoding($false)))

  Say ('  从 ' + $Label + ' 下载 ' + $Items.Count + ' 个文件 ...')
  $sw = [Diagnostics.Stopwatch]::StartNew()
  Push-Location -LiteralPath $dlDir
  try { $r = Invoke-Curl -Arguments @('-K', $cfgPath) } finally { Pop-Location }

  $ok = 0; $remain = New-Object System.Collections.Generic.List[object]
  foreach ($it in $Items) {
    $part = Join-Path $dlDir ($it.Sha + '.part')
    if (Save-ObjectFromFile -Path $part -Sha $it.Sha -Size $it.Size) { $ok++ }
    else {
      if (Test-Path -LiteralPath $part) { Remove-Item -LiteralPath $part -Force -ErrorAction SilentlyContinue }
      $remain.Add($it)
    }
  }

  # --parallel 不受支持或整批失败时，退回逐个下载
  if ($ok -eq 0 -and $Items.Count -gt 1) {
    Say ('  ' + $Label + ' 批量下载失败（curl ' + $r.Code + '），改为逐个重试') 'Yellow'
    Push-Location -LiteralPath $dlDir
    try {
      foreach ($it in $remain.ToArray()) {
        $url = $UrlTemplate.Replace('{repo}', $script:Repo).Replace('{ref}', $script:Ref).Replace('{path}', $it.FullPath).Replace('{sha}', $it.Sha)
        $part = Join-Path $dlDir ($it.Sha + '.part')
        $one = Invoke-Curl -Arguments @('-sS', '-L', '--fail', '--compressed', '--ssl-no-revoke', '--connect-timeout', '20', '--max-time', '300', '-o', $part, $url)
        if ($one.Code -eq 0 -and (Save-ObjectFromFile -Path $part -Sha $it.Sha -Size $it.Size)) {
          $ok++
          [void]$remain.Remove($it)
        } elseif (Test-Path -LiteralPath $part) { Remove-Item -LiteralPath $part -Force -ErrorAction SilentlyContinue }
      }
    } finally { Pop-Location }
  }

  $sw.Stop()
  Say ('    ' + $Label + '：成功 ' + $ok + '，失败 ' + $remain.Count + '，用时 ' + [math]::Round($sw.Elapsed.TotalSeconds, 1) + 's') $(if ($remain.Count -eq 0) { 'Green' } else { 'Yellow' })
  return $remain.ToArray()
}

function Get-MissingFromApi {
  param([object[]]$Items)
  if ($Items.Count -eq 0) { return @() }
  Say ('  用 GitHub Blobs API 补 ' + $Items.Count + ' 个文件 ...')
  $remain = New-Object System.Collections.Generic.List[object]
  $headers = @('-H', 'Accept: application/vnd.github+json', '-H', 'User-Agent: cu-maint/2.0')
  if ($script:GitHubToken) { $headers += @('-H', ('Authorization: Bearer ' + $script:GitHubToken)) }
  foreach ($it in $Items) {
    $jsonPath = Join-Path $script:Tmp ('blob-' + $it.Sha + '.json')
    $url = 'https://api.github.com/repos/' + $script:Repo + '/git/blobs/' + $it.Sha
    $r = Invoke-Curl -Arguments (@('-sS', '-L', '--connect-timeout', '15', '--max-time', '180', '--ssl-no-revoke', '-o', $jsonPath) + $headers + @($url))
    $okFlag = $false
    if ($r.Code -eq 0 -and (Test-Path -LiteralPath $jsonPath)) {
      try {
        $o = [IO.File]::ReadAllText($jsonPath) | ConvertFrom-Json
        if ($o.content) {
          $tmpFile = Join-Path $script:Tmp ('blob-' + $it.Sha + '.bin')
          [IO.File]::WriteAllBytes($tmpFile, [Convert]::FromBase64String($o.content))
          $okFlag = Save-ObjectFromFile -Path $tmpFile -Sha $it.Sha -Size $it.Size
        }
      } catch { }
    }
    if (-not $okFlag) { $remain.Add($it) }
    if (Test-Path -LiteralPath $jsonPath) { Remove-Item -LiteralPath $jsonPath -Force -ErrorAction SilentlyContinue }
  }
  return $remain.ToArray()
}

function Test-ZipHeader {
  param([string]$Path)
  try {
    $fs = [IO.File]::OpenRead($Path)
    try {
      $buf = New-Object byte[] 2
      $n = $fs.Read($buf, 0, 2)
      return ($n -eq 2 -and $buf[0] -eq 0x50 -and $buf[1] -eq 0x4B)
    } finally { $fs.Dispose() }
  } catch { return $false }
}

function Get-SourceZip {
  $safeRef = ($script:Ref -replace '[^A-Za-z0-9._-]', '_')
  $safeRepo = ($script:Repo -replace '[/\\]', '_')
  $zipPath = Join-Path $script:ZipCache ($safeRepo + '@' + $safeRef + '.zip')
  if (Test-Path -LiteralPath $zipPath) {
    if ((Get-Item -LiteralPath $zipPath).Length -gt 1000000 -and (Test-ZipHeader -Path $zipPath)) { return $zipPath }
    Remove-Item -LiteralPath $zipPath -Force -ErrorAction SilentlyContinue
  }
  $urls = @(
    ('https://codeload.github.com/' + $script:Repo + '/zip/' + $script:Ref),
    ('https://gh-proxy.com/https://codeload.github.com/' + $script:Repo + '/zip/' + $script:Ref),
    ('https://ghfast.top/https://codeload.github.com/' + $script:Repo + '/zip/' + $script:Ref)
  )
  foreach ($u in $urls) {
    Say ('  尝试整包下载：' + ($u -replace '^https://', ''))
    $r = Invoke-Curl -Arguments @('-sS', '-L', '--fail', '--compressed', '--ssl-no-revoke', '--connect-timeout', '20', '--max-time', '900', '-o', $zipPath, $u)
    if ($r.Code -eq 0 -and (Test-Path -LiteralPath $zipPath)) {
      if ((Get-Item -LiteralPath $zipPath).Length -gt 1000000 -and (Test-ZipHeader -Path $zipPath)) { return $zipPath }
    }
    if (Test-Path -LiteralPath $zipPath) { Remove-Item -LiteralPath $zipPath -Force -ErrorAction SilentlyContinue }
  }
  return $null
}

function Get-MissingFromZip {
  param([object[]]$Items)
  if ($Items.Count -eq 0) { return @() }
  $zipPath = Get-SourceZip
  if (-not $zipPath) { return @($Items) }
  Say ('  从整包解出 ' + $Items.Count + ' 个文件 ...')

  Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction Stop
  $map = @{}
  foreach ($it in $Items) { $map[$it.FullPath] = $it }
  $archive = [IO.Compression.ZipFile]::OpenRead($zipPath)
  try {
    if ($archive.Entries.Count -eq 0) { return @($Items) }
    $prefix = $archive.Entries[0].FullName.Split('/')[0] + '/'
    foreach ($entry in $archive.Entries) {
      if ([string]::IsNullOrEmpty($entry.Name)) { continue }
      if (-not $entry.FullName.StartsWith($prefix)) { continue }
      $rel = $entry.FullName.Substring($prefix.Length)
      if (-not $map.ContainsKey($rel)) { continue }
      $it = $map[$rel]
      $tmpFile = Join-Path $script:Tmp ('zip-' + $it.Sha + '.bin')
      [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $tmpFile, $true)
      if (-not (Save-ObjectFromFile -Path $tmpFile -Sha $it.Sha -Size $it.Size)) {
        if (Test-Path -LiteralPath $tmpFile) { Remove-Item -LiteralPath $tmpFile -Force -ErrorAction SilentlyContinue }
      }
    }
  } finally { $archive.Dispose() }

  $remain = New-Object System.Collections.Generic.List[object]
  foreach ($it in $Items) { if (-not (Test-Path -LiteralPath (Get-ObjectPath $it.Sha))) { $remain.Add($it) } }
  return $remain.ToArray()
}

function Get-MirrorScore {
  param([string]$Template)
  $url = $Template.Replace('{repo}', $script:Repo).Replace('{ref}', $script:Ref).Replace('{path}', 'chameleonultragui/pubspec.yaml')
  $sw = [Diagnostics.Stopwatch]::StartNew()
  $r = Invoke-Curl -Arguments @('-sS', '-o', 'NUL', '-w', '%{http_code}', '--connect-timeout', '5', '--max-time', '6', '--ssl-no-revoke', $url)
  $sw.Stop()
  $code = ''
  if ($r.Output) { $code = ($r.Output -split "`n")[-1].Trim() }
  if ($code -eq '200') { return [math]::Round($sw.Elapsed.TotalSeconds, 2) }
  return 999
}

function Get-SourceFiles {
  param([object[]]$Files)
  $stats = [pscustomobject]@{ CacheHits = 0; Downloaded = 0; Seconds = 0; Bytes = [long]0 }
  $sw = [Diagnostics.Stopwatch]::StartNew()

  $unique = @{}
  foreach ($f in $Files) { if (-not $unique.ContainsKey($f.Sha)) { $unique[$f.Sha] = $f } }

  $missing = New-Object System.Collections.Generic.List[object]
  foreach ($sha in $unique.Keys) {
    $f = $unique[$sha]
    if (Test-CachedObject -Sha $sha -Size $f.Size) { $stats.CacheHits++ }
    else { $missing.Add($f) }
  }
  Say ('  文件 ' + $Files.Count + ' 个（去重 ' + $unique.Count + '），缓存命中 ' + $stats.CacheHits + '，待下载 ' + $missing.Count)

  $remain = $missing.ToArray()
  if ($remain.Count -gt 0) {
    if ($Source -eq 'cache') { Fail ('本地缓存缺少 ' + $remain.Count + ' 个文件，且指定了 -Source cache') 5 }

    if ($Source -eq 'auto' -or $Source -eq 'files') {
      $mirrors = @(
        [pscustomobject]@{ Name = 'ghfast';    Template = 'https://ghfast.top/https://raw.githubusercontent.com/{repo}/{ref}/{path}' },
        [pscustomobject]@{ Name = 'jsDelivr';  Template = 'https://cdn.jsdelivr.net/gh/{repo}@{ref}/{path}' },
        [pscustomobject]@{ Name = 'gh-proxy';  Template = 'https://gh-proxy.com/https://raw.githubusercontent.com/{repo}/{ref}/{path}' },
        [pscustomobject]@{ Name = 'raw.github'; Template = 'https://raw.githubusercontent.com/{repo}/{ref}/{path}' }
      )
      Say '  测速选择下载源 ...'
      foreach ($m in $mirrors) {
        if ($m.Name -eq 'raw.github') { $m | Add-Member -NotePropertyName Score -NotePropertyValue 999 -Force; continue }
        $score = Get-MirrorScore -Template $m.Template
        $m | Add-Member -NotePropertyName Score -NotePropertyValue $score -Force
      }
      $order = @($mirrors | Sort-Object Score)
      Say ('  源顺序：' + (($order | ForEach-Object { $_.Name + '=' + $_.Score + 's' }) -join ' > '))
      foreach ($m in $order) {
        if ($remain.Count -eq 0) { break }
        $remain = @(Invoke-DownloadPhase -Items $remain -UrlTemplate $m.Template -Label $m.Name)
      }
    }

    if ($remain.Count -gt 0 -and ($Source -eq 'auto' -or $Source -eq 'zip')) {
      $remain = @(Get-MissingFromZip -Items $remain)
    }
    if ($remain.Count -gt 0) { $remain = @(Get-MissingFromApi -Items $remain) }
    if ($remain.Count -gt 0) {
      $names = (@($remain | Select-Object -First 8 | ForEach-Object { $_.Rel }) -join "`n  ")
      Fail ('仍有 ' + $remain.Count + ' 个文件下载失败（GitHub/CDN 限流或网络问题）：' + "`n  " + $names + "`n稍后重试，或检查网络/代理。") 5
    }
    $stats.Downloaded = $missing.Count
    foreach ($f in $missing) { $stats.Bytes += $f.Size }
  }

  foreach ($f in $Files) { Copy-ObjectToWork $f }
  $sw.Stop()
  $stats.Seconds = [math]::Round($sw.Elapsed.TotalSeconds, 1)
  return $stats
}

# ------------------------------------------------------------------ 打补丁
function Sync-DeclaredAssets {
  # 上游可能在 pubspec 里新增资源；白名单没覆盖到时在这里补齐，避免构建报 missing asset
  $pubspec = Join-Path $script:Work 'pubspec.yaml'
  if (-not (Test-Path -LiteralPath $pubspec)) { return }
  $text = [IO.File]::ReadAllText($pubspec)
  $found = [regex]::Matches($text, 'assets/[A-Za-z0-9_\-./]+\.(?:png|jpg|jpeg|webp|svg|ttf|otf|json|md)')
  $needed = @($found | ForEach-Object { $_.Value } | Sort-Object -Unique)
  $missing = @()
  foreach ($rel in $needed) {
    if (-not (Test-Path -LiteralPath (Join-Path $script:Work ($rel -replace '/', '\')))) { $missing += $rel }
  }
  if ($missing.Count -eq 0) { return }

  Say ('  pubspec 声明了 ' + $missing.Count + ' 个未下载的资源，正在补齐 ...') 'Yellow'
  $items = @()
  foreach ($rel in $missing) {
    $full = 'chameleonultragui/' + $rel
    $blob = @($script:TreeFiles | Where-Object { $_.path -eq $full }) | Select-Object -First 1
    if ($blob) {
      $items += [pscustomobject]@{ FullPath = $full; Rel = $rel; Size = [long]$blob.size; Sha = [string]$blob.sha }
    } else {
      Say ('  警告：上游清单里也没有 ' + $rel + '，构建可能失败') 'Yellow'
    }
  }
  if ($items.Count -gt 0) {
    $null = Get-SourceFiles -Files $items
    Say ('  资源补齐完成（' + $items.Count + ' 个）') 'Green'
  }
}

function Initialize-GitBaseline {
  $prevEap = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  Push-Location -LiteralPath $script:Work
  try {
    & git init -q 2>&1 | Out-Null
    & git config core.autocrlf false 2>&1 | Out-Null
    & git config core.longpaths true 2>&1 | Out-Null
    & git config core.safecrlf false 2>&1 | Out-Null
    & git config user.email 'maint@local' 2>&1 | Out-Null
    & git config user.name 'cu-maint' 2>&1 | Out-Null
    & git add -A 2>&1 | Out-Null
    & git commit -q -m ('upstream ' + $script:Ref) 2>&1 | Out-Null
  } finally { Pop-Location; $ErrorActionPreference = $prevEap }
}

function Get-PatchSetHash {
  $patches = @(Get-ChildItem -Path (Join-Path $script:PatchDir '*.patch') -ErrorAction SilentlyContinue | Sort-Object Name)
  $sb = New-Object System.Text.StringBuilder
  foreach ($p in $patches) {
    [void]$sb.AppendLine($p.Name + '|' + $p.Length + '|' + (Get-FileHash -LiteralPath $p.FullName -Algorithm SHA256).Hash)
  }
  $bytes = [Text.Encoding]::UTF8.GetBytes($sb.ToString())
  $sha = [Security.Cryptography.SHA256]::Create()
  try { $hash = $sha.ComputeHash($bytes) } finally { $sha.Dispose() }
  return (($hash | ForEach-Object { $_.ToString('x2') }) -join '')
}

function Invoke-PatchSet {
  # 原生命令写 stderr 时，PS 5.1 在 Stop 模式下会抛 NativeCommandError
  $ErrorActionPreference = 'Continue'
  $patches = @(Get-ChildItem -Path (Join-Path $script:PatchDir '*.patch') -ErrorAction SilentlyContinue | Sort-Object Name)
  if ($patches.Count -eq 0) { Fail ('patches 目录里没有 .patch 文件：' + $script:PatchDir) 4 }
  $skipped = @(Get-ChildItem -Path (Join-Path $script:PatchDir '*.patch.skip') -ErrorAction SilentlyContinue | Sort-Object Name)
  foreach ($s in $skipped) { Say ('  [SKIP] ' + $s.Name + '（已手动禁用）') 'Yellow' }

  $applied = New-Object System.Collections.Generic.List[string]
  $already = New-Object System.Collections.Generic.List[string]
  $conflicts = New-Object System.Collections.Generic.List[object]

  foreach ($p in $patches) {
    Push-Location -LiteralPath $script:Work
    try {
      # 上游已自行修复 / 补丁已存在：反向能打上就跳过
      & git apply --reverse --check --whitespace=nowarn $p.FullName 2>&1 | Out-Null
      if ($LASTEXITCODE -eq 0) {
        $already.Add($p.Name)
        Say ('  [已存在] ' + $p.Name) 'DarkGray'
        continue
      }

      & git apply --check --whitespace=nowarn $p.FullName 2>&1 | Out-Null
      $ok = ($LASTEXITCODE -eq 0)
      $loose = $false
      if (-not $ok) {
        & git apply --check --ignore-whitespace --whitespace=nowarn $p.FullName 2>&1 | Out-Null
        if ($LASTEXITCODE -eq 0) { $ok = $true; $loose = $true }
      }
      if ($ok) {
        if ($loose) {
          & git apply --ignore-whitespace --whitespace=nowarn $p.FullName 2>&1 | Out-Null
        } else {
          & git apply --whitespace=nowarn $p.FullName 2>&1 | Out-Null
        }
        if ($LASTEXITCODE -ne 0) { $ok = $false }
      }

      if ($ok) {
        $applied.Add($p.Name)
        if ($loose) { Say ('  [OK]   ' + $p.Name + '（忽略空白差异）') 'Green' }
        else { Say ('  [OK]   ' + $p.Name) 'Green' }
      } else {
        $detail = @(& git apply --check --verbose --whitespace=nowarn $p.FullName 2>&1) -join "`n"
        $conflicts.Add([pscustomobject]@{ Patch = $p.Name; Detail = $detail })
        Say ('  [冲突] ' + $p.Name) 'Red'
      }
    } finally { Pop-Location }
  }

  if ($conflicts.Count -gt 0) {
    $report = Join-Path $script:Root ('conflict-' + $script:Stamp + '.txt')
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine('变色龙手机版 升级冲突报告')
    [void]$sb.AppendLine('时间: ' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
    [void]$sb.AppendLine('上游: ' + $script:Repo + ' @ ' + $script:Ref + ' (' + $script:UpstreamSha + ')')
    [void]$sb.AppendLine('工作目录: ' + $script:Work)
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('以下补丁无法自动应用，需要人工/AI 处理：')
    [void]$sb.AppendLine('（把这份文件连同《项目交接文档》发给 AI 即可）')
    [void]$sb.AppendLine('')
    foreach ($c in $conflicts) {
      [void]$sb.AppendLine(('=' * 70))
      [void]$sb.AppendLine('[冲突] ' + $c.Patch)
      [void]$sb.AppendLine($c.Detail)
      [void]$sb.AppendLine('')
    }
    [void]$sb.AppendLine('处理建议：')
    [void]$sb.AppendLine('1. 先看上游是不是已经自己修了这个 bug（对比补丁里的改动点）')
    [void]$sb.AppendLine('2. 若已修复，把该 .patch 改名为 .patch.skip 再跑')
    [void]$sb.AppendLine('3. 若未修复，按上游新代码手工改一遍，然后重新生成本地补丁')
    [IO.File]::WriteAllText($report, $sb.ToString(), (New-Object System.Text.UTF8Encoding($true)))
    Say ''
    Say ('有 ' + $conflicts.Count + ' 个补丁冲突，未生成 APK。') 'Red'
    Say ('冲突报告：' + $report) 'Yellow'
    exit 2
  }

  Say ('  补丁完成：新应用 ' + $applied.Count + '，已存在 ' + $already.Count + '，跳过 ' + $skipped.Count) 'Green'
  if (-not $SkipTests) {
    $rejects = @(Get-ChildItem -LiteralPath $script:Work -Recurse -Filter '*.rej' -ErrorAction SilentlyContinue)
    if ($rejects.Count -gt 0) { Say ('  警告：工作目录残留 ' + $rejects.Count + ' 个 .rej 文件') 'Yellow' }
  }
}

function Sync-ThirdParty {
  $src = [string](Get-Cfg 'thirdPartySource' (Join-Path $script:DevRoot 'build\third_party'))
  $dst = Join-Path (Split-Path -Parent $script:Work) 'third_party'
  if (-not (Test-Path -LiteralPath $src)) {
    if (Test-Path -LiteralPath (Join-Path $dst 'flutter_libserialport')) {
      Say ('  警告：未找到 third_party 源，沿用现有副本：' + $dst) 'Yellow'
      return
    }
    Fail ('缺少 third_party 依赖源：' + $src + "`n（pubspec_overrides.yaml 依赖它，需先准备好 flutter_libserialport / usbserial）") 4
  }
  Copy-Tree -Source $src -Destination $dst -Mirror -Exclude @('.git', 'build', '.dart_tool', '.gradle')
  Say '  已同步 third_party 依赖' 'Green'
}

# ------------------------------------------------------------------ 版本号
function Set-ProjectVersion {
  $pubspec = Join-Path $script:Work 'pubspec.yaml'
  if (-not (Test-Path -LiteralPath $pubspec)) { Fail ('工作目录缺少 pubspec.yaml：' + $pubspec) 4 }
  $text = [IO.File]::ReadAllText($pubspec)
  $m = [regex]::Match($text, '(?m)^version[ \t]*:[ \t]*["'']?([^\s"''#]+)["'']?[ \t]*(?:#.*)?$')
  if (-not $m.Success) { Fail '无法解析 pubspec.yaml 的 version 行' 4 }

  $spec = $m.Groups[1].Value
  $base = $spec
  $upstreamCode = 0
  if ($spec -match '^(.+?)\+(\d+)$') {
    $base = $Matches[1]
    $upstreamCode = [int]$Matches[2]
  }
  $base = [regex]::Replace($base, '-cu\.\d+$', '')

  $lastCode = 0
  if ($script:OldState -and $script:OldState.versionCode) {
    try { $lastCode = [int]$script:OldState.versionCode } catch { $lastCode = 0 }
  }
  $newCode = [Math]::Max($lastCode, $upstreamCode) + 1
  if ($newCode -gt 2100000000) { Fail ('versionCode 超出 Android 上限：' + $newCode) 4 }

  $newLine = 'version: ' + $base + '-cu.' + $newCode + '+' + $newCode
  $newText = $text.Substring(0, $m.Index) + $newLine + $text.Substring($m.Index + $m.Length)
  [IO.File]::WriteAllText($pubspec, $newText, (New-Object System.Text.UTF8Encoding($false)))

  Say ('  上游版本 ' + $base + '（上游 build ' + $upstreamCode + '，上次 ' + $lastCode + '）')
  Say ('  versionName=' + $base + '-cu.' + $newCode + '  versionCode=' + $newCode) 'Green'
  return [pscustomobject]@{ VersionName = $base; VersionCode = $newCode }
}

# ------------------------------------------------------------------ 构建流程
function Initialize-PubDependencies {
  $ErrorActionPreference = 'Continue'
  Say '  解析 Dart 依赖（flutter pub get）...'
  $log = Join-Path $script:LogDir ('pub-get-' + $script:Stamp + '.log')
  Push-Location -LiteralPath $script:Work
  try {
    $out = @(& $script:FlutterBat @('pub', 'get') 2>&1)
    $code = $LASTEXITCODE
  } finally { Pop-Location }
  $out | Out-File -LiteralPath $log -Encoding utf8
  if ($code -ne 0) {
    Say '  flutter pub get 失败，最后 12 行：' 'Red'
    $out | Select-Object -Last 12 | ForEach-Object { Say ('    ' + [string]$_) 'Red' }
    Say ('  完整日志：' + $log) 'Yellow'
    Fail '依赖解析失败（可能是网络/pub 镜像问题）' 4
  }
  Say '  依赖就绪' 'Green'
}

function Invoke-RegressionTests {
  $ErrorActionPreference = 'Continue'
  $tests = @(
    'test\key_panel_layout_test.dart',
    'test\key_panel_golden_test.dart',
    'test\quick_recovery_test.dart',
    'test\write_flow_timeout_test.dart',
    'test\card_scan_test.dart',
    'test\transport_resilience_test.dart',
    'test\hardnested_cache_test.dart'
  )
  $existing = @($tests | Where-Object { Test-Path -LiteralPath (Join-Path $script:Work $_) })
  if ($existing.Count -eq 0) {
    Fail '补丁中的回归测试文件一个都不存在（11-tests.patch 可能未应用），拒绝在无测试的情况下继续' 3
  }

  $failed = New-Object System.Collections.Generic.List[string]
  foreach ($t in $existing) {
    $name = Split-Path -Leaf $t
    Say ('  运行 ' + $name + ' ...')
    $log = Join-Path $script:LogDir ('test-' + $name + '.log')
    Push-Location -LiteralPath $script:Work
    try {
      $out = @(& $script:FlutterBat @('test', $t, '--no-pub') 2>&1)
      $code = $LASTEXITCODE
    } finally { Pop-Location }
    $out | Out-File -LiteralPath $log -Encoding utf8
    $text = $out -join "`n"
    if ($code -ne 0) {
      $failed.Add($name)
      Say ('    [失败] ' + $name) 'Red'
      $out | Select-Object -Last 6 | ForEach-Object { Say ('      ' + [string]$_) 'Red' }
    } elseif ($text -match 'No tests ran') {
      $failed.Add($name)
      Say ('    [失败] ' + $name + '（文件里没有可执行的测试）') 'Red'
    } else {
      Say ('    [通过] ' + $name) 'Green'
    }
  }

  if ($failed.Count -gt 0) {
    Say ('  测试失败：' + ($failed -join ', ')) 'Red'
    Say ('  详情见 ' + $script:LogDir + ' 下的 test-*.log') 'Yellow'
    exit 3
  }
  Say ('  回归测试全部通过（' + $existing.Count + ' 个文件）') 'Green'
}

function Invoke-Build {
  $ErrorActionPreference = 'Continue'
  Say '  编译 release APK（android-arm64）...'
  $log = Join-Path $script:LogDir ('build-' + $script:Stamp + '.log')
  $sw = [Diagnostics.Stopwatch]::StartNew()
  $out = New-Object System.Collections.Generic.List[string]
  Push-Location -LiteralPath $script:Work
  try {
    & $script:FlutterBat @('build', 'apk', '--release', '--target-platform', 'android-arm64', '--no-pub') 2>&1 |
      ForEach-Object {
        $line = [string]$_
        if ($line -eq 'System.Management.Automation.RemoteException') { return }
        $out.Add($line)
        Write-Host ('    ' + $line) -ForegroundColor DarkGray
        if ($script:LogWriter) { try { $script:LogWriter.WriteLine('    ' + $line) } catch { } }
      }
    $code = $LASTEXITCODE
  } finally { Pop-Location }
  $sw.Stop()
  $out | Out-File -LiteralPath $log -Encoding utf8
  if ($code -ne 0) {
    Say '  编译失败，最后 20 行：' 'Red'
    $out | Select-Object -Last 20 | ForEach-Object { Say ('    ' + [string]$_) 'Red' }
    Say ('  完整日志：' + $log) 'Yellow'
    exit 4
  }
  $apk = Join-Path $script:Work 'build\app\outputs\flutter-apk\app-release.apk'
  if (-not (Test-Path -LiteralPath $apk)) {
    $alt = @(Get-ChildItem -LiteralPath (Join-Path $script:Work 'build\app\outputs') -Recurse -Filter '*.apk' -ErrorAction SilentlyContinue)
    if ($alt.Count -gt 0) { $apk = $alt[0].FullName }
  }
  if (-not (Test-Path -LiteralPath $apk)) { Say ('  未找到 APK，日志：' + $log) 'Red'; exit 4 }
  $size = (Get-Item -LiteralPath $apk).Length
  if ($size -lt 5MB) { Say ('  APK 体积异常（' + (Format-Bytes $size) + '），视为构建失败') 'Red'; exit 4 }
  Say ('  编译完成：' + (Format-Bytes $size) + '，用时 ' + [math]::Round($sw.Elapsed.TotalSeconds) + 's') 'Green'
  return $apk
}

function Test-ApkBadging {
  param([string]$Apk, [string]$ExpectedName, [int]$ExpectedCode)
  $ErrorActionPreference = 'Continue'
  $aapt = $null
  $btRoot = Join-Path $script:AndroidHome 'build-tools'
  if (Test-Path -LiteralPath $btRoot) {
    foreach ($dir in @(Get-ChildItem -LiteralPath $btRoot -Directory -ErrorAction SilentlyContinue | Sort-Object Name -Descending)) {
      $cand = Join-Path $dir.FullName 'aapt2.exe'
      if (Test-Path -LiteralPath $cand) { $aapt = $cand; break }
    }
  }
  if (-not $aapt) { Say '  未找到 aapt2，跳过 APK 元数据校验' 'Yellow'; return }
  $out = @(& $aapt 'dump' 'badging' $Apk 2>&1)
  $line = @($out | Where-Object { $_ -match '^package:' })
  if ($line.Count -eq 0) { Say '  无法读取 APK 元数据（跳过校验）' 'Yellow'; return }
  $text = [string]$line[0]
  $vc = $null; $vn = $null
  if ($text -match "versionCode='(\d+)'") { $vc = [int]$Matches[1] }
  if ($text -match "versionName='([^']+)'") { $vn = [string]$Matches[1] }
  if ($vc -ne $ExpectedCode) { Fail ('APK versionCode=' + $vc + '，与预期 ' + $ExpectedCode + ' 不符') 4 }
  if ($vn -and $vn -ne $ExpectedName) { Say ('  警告：APK versionName=' + $vn + '，预期 ' + $ExpectedName) 'Yellow' }
  else { Say ('  APK 校验通过：versionName=' + $vn + '，versionCode=' + $vc) 'Green' }
}

function Save-Artifacts {
  param([string]$Apk, [string]$VersionName, [int]$VersionCode)
  $apkName = '变色龙-' + $VersionName + '-cu.' + $VersionCode + '.apk'
  $apkOut = Join-Path $script:OutDir $apkName
  if (-not (Copy-FileRetry -Source $Apk -Destination $apkOut)) { Fail ('复制 APK 失败：' + $apkOut) 4 }
  $sha = (Get-FileHash -LiteralPath $apkOut -Algorithm SHA256).Hash
  $sizeMB = [math]::Round((Get-Item -LiteralPath $apkOut).Length / 1MB, 1)

  $snapshot = Join-Path $script:SnapRoot $script:Stamp
  Copy-Tree -Source $script:Work -Destination $snapshot -Exclude @('build', '.dart_tool', '.gradle')
  Say ('  源码快照：' + $snapshot) 'DarkGray'

  $previous = $null
  $history = @()
  if ($script:OldState -and $script:OldState.stamp) {
    $previous = [pscustomobject]@{
      stamp       = [string]$script:OldState.stamp
      apk         = [string]$script:OldState.apk
      versionName = [string]$script:OldState.versionName
      versionCode = $script:OldState.versionCode
      sha256      = [string]$script:OldState.sha256
    }
    if ($script:OldState.history) { $history = @($script:OldState.history) }
    $history = @($history + [pscustomobject]@{
      stamp       = [string]$script:OldState.stamp
      apk         = [string]$script:OldState.apk
      versionName = [string]$script:OldState.versionName
      versionCode = $script:OldState.versionCode
      sha256      = [string]$script:OldState.sha256
      builtAt     = [string]$script:OldState.builtAt
    })
  }
  if ($history.Count -gt 10) { $history = @($history | Select-Object -Last 10) }

  $stateObj = [pscustomobject]@{
    schema       = 2
    stamp        = $script:Stamp
    ref          = $script:Ref
    upstreamSha  = $script:UpstreamSha
    versionName  = $VersionName
    versionCode  = $VersionCode
    apk          = $apkName
    sha256       = $sha
    sizeMB       = $sizeMB
    builtAt      = (Get-Date -Format 's')
    patchSetHash = $script:PatchSetHash
    previous     = $previous
    history      = $history
  }
  Write-State $stateObj
  Say ('  已写入构建记录（versionCode ' + $VersionCode + '）') 'Green'

  # 清理旧快照（保留最近 N 份）
  $snaps = @(Get-ChildItem -LiteralPath $script:SnapRoot -Directory -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending)
  if ($snaps.Count -gt $script:KeepSnapshots) {
    $snaps | Select-Object -Skip $script:KeepSnapshots | ForEach-Object {
      try { Remove-Tree $_.FullName } catch { Say ('  删除旧快照失败：' + $_.Exception.Message) 'Yellow' }
    }
  }

  # 清理旧 APK（保留最近 N 个 + 记录中引用的）
  $keepNames = @($apkName)
  if ($previous -and $previous.apk) { $keepNames += [string]$previous.apk }
  $apks = @(Get-ChildItem -Path (Join-Path $script:OutDir '变色龙-*.apk') -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending)
  $kept = 0
  foreach ($a in $apks) {
    if ($keepNames -contains $a.Name) { continue }
    $kept++
    if ($kept -gt $script:KeepApks) { try { Remove-Item -LiteralPath $a.FullName -Force -ErrorAction Stop } catch { } }
  }

  # 清理过期日志
  $expire = (Get-Date).AddDays(-$script:KeepLogDays)
  Get-ChildItem -Path (Join-Path $script:LogDir '*.log') -ErrorAction SilentlyContinue |
    Where-Object { $_.LastWriteTime -lt $expire } |
    Remove-Item -Force -ErrorAction SilentlyContinue

  return [pscustomobject]@{ ApkPath = $apkOut; Sha256 = $sha; SizeMB = $sizeMB }
}

# ------------------------------------------------------------------ 环境检查
function Assert-Environment {
  if (-not $script:FlutterHome) { Fail '找不到 Flutter SDK（可在 config.json 设置 flutterHome）' 4 }
  $script:FlutterBat = Join-Path $script:FlutterHome 'bin\flutter.bat'
  if (-not (Test-Path -LiteralPath $script:FlutterBat)) { Fail ('Flutter 路径无效：' + $script:FlutterBat) 4 }

  $dart = Join-Path $script:FlutterHome 'bin\cache\dart-sdk\bin\dart.exe'
  if (-not (Test-Path -LiteralPath $dart)) {
    Fail ('Flutter 缓存不完整：缺少 Dart SDK' + "`n请先运行一次：" + $script:FlutterBat + ' --version' + "`n（首次会下载约 230MB，完成后本脚本即可正常使用）") 4
  }

  if (-not $script:JavaHome) { Fail '找不到 JDK 17（可在 config.json 设置 javaHome）' 4 }
  $java = Join-Path $script:JavaHome 'bin\java.exe'
  if (-not (Test-Path -LiteralPath $java)) { Fail ('JAVA_HOME 无效：' + $script:JavaHome) 4 }
  $prevEap = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  try {
    $jv = @(& $java '-version' 2>&1)
  } finally { $ErrorActionPreference = $prevEap }
  if ($jv.Count -gt 0) {
    $line = [string]$jv[0]
    if ($line -match 'version "(\d+)') {
      $major = [int]$Matches[1]
      if ($major -lt 17) { Fail ('JDK 版本过低（' + $major + '），需要 17 或更高') 4 }
      Say ('  JDK：' + $major + '（' + $script:JavaHome + '）')
    }
  }

  if (-not $script:AndroidHome) { Fail '找不到 Android SDK（可在 config.json 设置 androidHome）' 4 }
  if (-not (Test-Path -LiteralPath (Join-Path $script:AndroidHome 'platforms\android-36'))) {
    Say '  警告：未发现 platforms\android-36，compileSdk 36 可能失败' 'Yellow'
  }
  Say ('  Android SDK：' + $script:AndroidHome)

  if (-not $script:GitExe) { Fail '找不到 git，请先安装 Git for Windows' 4 }
  if (-not $script:CurlExe) { Fail '找不到 curl（Windows 10 1803+ 自带），无法下载源码' 5 }

  $patches = @(Get-ChildItem -Path (Join-Path $script:PatchDir '*.patch') -ErrorAction SilentlyContinue)
  if ($patches.Count -eq 0) { Fail ('补丁目录为空：' + $script:PatchDir) 4 }
  Say ('  补丁：' + $patches.Count + ' 个')

  $driveLetter = [IO.Path]::GetPathRoot($script:Root).Substring(0, 1)
  try {
    $drive = Get-PSDrive -Name $driveLetter -ErrorAction Stop
    $freeGB = [math]::Round($drive.Free / 1GB, 1)
    if ($freeGB -lt 2) { Fail ('磁盘空间不足：' + $driveLetter + ': 仅剩 ' + $freeGB + ' GB，至少需要 2 GB') 4 }
    Say ('  可用空间：' + $freeGB + ' GB')
  } catch { }

  $probe = Join-Path $script:StateDir ('.write-probe-' + $PID)
  try {
    [IO.File]::WriteAllText($probe, 'ok')
    Remove-Item -LiteralPath $probe -Force
  } catch { Fail ('目录不可写：' + $script:StateDir) 4 }

  $env:JAVA_HOME = $script:JavaHome
  $env:ANDROID_HOME = $script:AndroidHome
  $env:ANDROID_SDK_ROOT = $script:AndroidHome
  $env:GRADLE_USER_HOME = $script:GradleHome
  $env:PUB_CACHE = $script:PubCache
  if (-not $env:PUB_HOSTED_URL) { $env:PUB_HOSTED_URL = [string](Get-Cfg 'pubHostedUrl' 'https://pub.flutter-io.cn') }
  if (-not $env:FLUTTER_STORAGE_BASE_URL) { $env:FLUTTER_STORAGE_BASE_URL = [string](Get-Cfg 'flutterStorageUrl' 'https://storage.flutter-io.cn') }
  $env:FLUTTER_SUPPRESS_ANALYTICS = 'true'
  $env:CI = 'true'
  $env:Path = (Join-Path $script:FlutterHome 'bin') + ';' + (Join-Path $script:JavaHome 'bin') + ';' + (Join-Path $script:AndroidHome 'platform-tools') + ';' + $env:Path

  Say '  环境检查通过' 'Green'
}

# ------------------------------------------------------------------ 主流程
function Invoke-Upgrade {
  Step 1 '环境检查'
  Assert-Environment

  Step 2 ('获取上游源码（' + $script:Ref + '）')
  $script:OldState = Read-State
  $treeInfo = Get-UpstreamTree
  $script:UpstreamSha = $treeInfo.Sha
  $script:TreeFiles = $treeInfo.Files
  $files = @(Select-UpstreamFiles -TreeFiles $treeInfo.Files)
  if ($files.Count -eq 0) { Fail '筛选后没有需要下载的文件，上游结构可能已变化' 5 }
  $totalMB = [math]::Round((($files | Measure-Object Size -Sum).Sum / 1MB), 1)
  Say ('  需要 ' + $files.Count + ' 个文件，共 ' + $totalMB + ' MB')
  if (Test-Path -LiteralPath $script:Work) { Remove-Tree $script:Work }
  New-Item -ItemType Directory -Force -Path $script:Work | Out-Null
  $stats = Get-SourceFiles -Files $files
  Say ('  源码就绪：缓存命中 ' + $stats.CacheHits + '，下载 ' + $stats.Downloaded + '（' + (Format-Bytes $stats.Bytes) + '），用时 ' + $stats.Seconds + 's') 'Green'
  Sync-DeclaredAssets

  Step 3 '建立基线并应用补丁'
  Initialize-GitBaseline
  $script:PatchSetHash = Get-PatchSetHash
  Invoke-PatchSet
  Sync-ThirdParty

  Step 4 '设置版本号'
  $version = Set-ProjectVersion

  Step 5 '回归测试'
  if (-not ($SkipTests -and $SkipBuild)) { Initialize-PubDependencies }
  if ($SkipTests) { Say '  已跳过测试（-SkipTests）' 'Yellow' }
  else { Invoke-RegressionTests }

  if ($SkipBuild) {
    Say ''
    Say ('已跳过编译（-SkipBuild）。源码位于：' + $script:Work) 'Yellow'
    exit 0
  }

  Step 6 '编译 APK'
  $apk = Invoke-Build
  Test-ApkBadging -Apk $apk -ExpectedName ($version.VersionName + '-cu.' + $version.VersionCode) -ExpectedCode $version.VersionCode

  Step 7 '归档产物'
  $saved = Save-Artifacts -Apk $apk -VersionName $version.VersionName -VersionCode $version.VersionCode

  Step 8 '完成'
  $elapsed = [math]::Round(((Get-Date) - $script:StartedAt).TotalMinutes, 1)
  Say '--------------------------------------------------------------'
  Say ('  APK   : ' + $saved.ApkPath) 'Green'
  Say ('  版本  : ' + $version.VersionName + ' (versionCode ' + $version.VersionCode + ')') 'Green'
  Say ('  大小  : ' + $saved.SizeMB + ' MB') 'Green'
  Say ('  SHA256: ' + $saved.Sha256) 'Green'
  Say ('  用时  : ' + $elapsed + ' 分钟') 'Green'
  Say '--------------------------------------------------------------'
  Say ' 传到手机直接覆盖安装即可（签名一致，数据不丢）。'
  Say (' 回滚：powershell -ExecutionPolicy Bypass -File "' + $PSCommandPath + '" -Rollback')
}

# ------------------------------------------------------------------ 入口
$script:CurlExe = $null
$curlCmd = Get-Command 'curl.exe' -ErrorAction SilentlyContinue
if ($curlCmd) { $script:CurlExe = $curlCmd.Source }
elseif (Test-Path -LiteralPath (Join-Path $env:SystemRoot 'System32\curl.exe')) { $script:CurlExe = (Join-Path $env:SystemRoot 'System32\curl.exe') }

$gitCmd = Get-Command 'git.exe' -ErrorAction SilentlyContinue
$script:GitExe = $null
if ($gitCmd) { $script:GitExe = $gitCmd.Source }

$script:FlutterHome = Find-FlutterHome
$script:JavaHome = Find-JavaHome
$script:AndroidHome = Find-AndroidHome
$script:GradleHome = Resolve-BuildDir 'gradleHome' 'gradle-home'
$script:PubCache = Resolve-BuildDir 'pubCache' 'pub-cache'
$script:FlutterBat = $null
if ($script:FlutterHome) { $script:FlutterBat = Join-Path $script:FlutterHome 'bin\flutter.bat' }

if ($Doctor) {
  $code = Invoke-Doctor
  if ($script:LogWriter) { $script:LogWriter.Dispose() }
  exit $code
}

Say '=============================================================='
Say (' 变色龙手机版 一键升级    ref=' + $script:Ref + '  source=' + $Source)
Say (' 工具目录：' + $script:Root)
Say '=============================================================='

try {
  # 单实例锁：防止两次升级同时操作 work 目录
  $lockPath = Join-Path $script:StateDir 'update.lock'
  try {
    $script:Lock = [IO.File]::Open($lockPath, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
    $script:Lock.SetLength(0)
    $writer = New-Object IO.StreamWriter($script:Lock)
    $writer.Write('pid=' + $PID + ' at=' + (Get-Date -Format 's'))
    $writer.Flush()
  } catch {
    Fail '另一个升级进程正在运行（state\update.lock 被占用）。等它结束后再试。' 5
  }

  if ($Rollback) { Invoke-Rollback; exit 0 }

  Invoke-Upgrade
} catch {
  Say ''
  Say ('执行失败：' + $_.Exception.Message) 'Red'
  if ($_.ScriptStackTrace) { Say ('位置：' + $_.ScriptStackTrace) 'DarkGray' }
  exit 4
} finally {
  if ($script:Lock) { try { $script:Lock.Dispose() } catch { } }
  if ($script:LogWriter) { try { $script:LogWriter.Flush(); $script:LogWriter.Dispose() } catch { } }
}

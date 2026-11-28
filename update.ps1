# =============================================================================
#  变色龙手机版 一键升级脚本  (update.ps1)
#  用法:
#    双击本文件，或在 PowerShell 里运行:
#       powershell -NoProfile -ExecutionPolicy Bypass -File D:\cu-maint\update.ps1
#  可选参数:
#      -Ref main            指定上游分支/标签（默认 main，例如 -Ref 1.4）
#      -SkipTests           跳过回归测试（不建议）
#      -SkipBuild           只下载+打补丁，不编译
#      -Rollback            回滚到上一次成功构建的源码与 APK
#  退出码: 0=成功  2=补丁冲突  3=测试失败  4=构建失败  5=下载失败
# =============================================================================
param(
  [string]$Ref = 'main',
  [switch]$SkipTests,
  [switch]$SkipBuild,
  [switch]$Rollback
)

$ErrorActionPreference = 'Continue'
$Root       = 'D:\cu-maint'
$Work       = Join-Path $Root 'work\src'
$OutDir     = Join-Path $Root 'out'
$StateDir   = Join-Path $Root 'state'
$PatchDir   = Join-Path $Root 'patches'
$LogDir     = Join-Path $Root 'logs'
foreach ($d in @($OutDir,$StateDir,$LogDir)) { New-Item -ItemType Directory -Force $d | Out-Null }

$StateFile  = Join-Path $StateDir 'last_build.json'
$Stamp       = Get-Date -Format 'yyyyMMdd-HHmmss'
$LogFile     = Join-Path $LogDir ("update-$Stamp.log")

function Say([string]$msg, [string]$color = 'Gray') {
  $line = "[{0}] {1}" -f (Get-Date -Format 'HH:mm:ss'), $msg
  Write-Host $line -ForegroundColor $color
  Add-Content -Path $LogFile -Value $line -Encoding UTF8
}
function Die([string]$msg, [int]$code) { Say $msg 'Red'; exit $code }

Say "=============================================================="
Say " 变色龙手机版 一键升级    ref=$Ref"
Say "=============================================================="

# ---------------------------------------------------------------- 0. 回滚
if ($Rollback) {
  if (-not (Test-Path $StateFile)) { Die "没有历史构建记录，无法回滚" 5 }
  $state = Get-Content $StateFile -Raw | ConvertFrom-Json
  $backupSrc = Join-Path $Root ('work\src-' + $state.previousStamp)
  $backupApk = Join-Path $OutDir $state.previousApk
  if (-not (Test-Path $backupSrc)) { Die "找不到上一版源码快照: $backupSrc" 5 }
  Say "回滚到 $($state.previousStamp) ..." 'Yellow'
  if (Test-Path $Work) { Remove-Item -Recurse -Force $Work }
  Copy-Item $backupSrc $Work -Recurse -Force
  if (Test-Path $backupApk) { Say ("回滚可用 APK: " + $backupApk) 'Green' }
  else { Say "上一版 APK 已被清理，请重新运行一次构建" 'Yellow' }
  exit 0
}

# ---------------------------------------------------------------- 1. 环境检查
Say "1/8 环境检查 ..."
$env:PUB_HOSTED_URL = 'https://pub.flutter-io.cn'
$env:FLUTTER_STORAGE_BASE_URL = 'https://storage.flutter-io.cn'
$env:PUB_CACHE = 'D:\dev\pub-cache'
$env:JAVA_HOME = 'D:\dev\jdk\jdk-17.0.21.1+2'
$env:ANDROID_HOME = 'D:\dev\android-sdk'
$env:ANDROID_SDK_ROOT = 'D:\dev\android-sdk'
$env:GRADLE_USER_HOME = 'D:\dev\gradle-home'
$env:Path = "D:\dev\flutter\bin;$env:JAVA_HOME\bin;$env:ANDROID_HOME\platform-tools;" + $env:Path
foreach ($need in @('D:\dev\flutter\bin\flutter.bat', $env:JAVA_HOME, $env:ANDROID_HOME)) {
  if (-not (Test-Path $need)) { Die "缺少构建环境: $need" 4 }
}
Say "  环境 OK (Flutter/JDK/SDK 就位)" 'Green'

# ---------------------------------------------------------------- 2. 下载上游源码
Say "2/8 获取上游源码 ($Ref) ..."
$repoSlug = 'GameTec-live/ChameleonUltraGUI'
$tmp = Join-Path $Root 'work\_tmp'
if (Test-Path $tmp) { Remove-Item -Recurse -Force $tmp }
New-Item -ItemType Directory -Force $tmp | Out-Null

$treeJson = Join-Path $tmp 'tree.json'
& curl.exe -s --max-time 90 --ssl-no-revoke -o $treeJson ("https://api.github.com/repos/$repoSlug/git/trees/$Ref" + '?recursive=1') 2>$null
if (-not (Test-Path $treeJson)) { Die "无法获取文件清单（网络问题）" 5 }
$tree = Get-Content $treeJson -Raw | ConvertFrom-Json
if ($tree.tree -eq $null) { Die "文件清单为空，上游引用 '$Ref' 是否存在？" 5 }
$blobs = @($tree.tree | Where-Object { $_.type -eq 'blob' })
Say ("  上游文件数: " + $blobs.Count)

$keepAssets = @(
  'chameleonultragui/assets/black-ultra-standing-front.webp','chameleonultragui/assets/black-lite-standing-front.webp',
  'chameleonultragui/assets/black-ultra-standing-front-flashing.webp','chameleonultragui/assets/black-lite-standing-front-flashing.webp',
  'chameleonultragui/assets/logo.png','chameleonultragui/assets/foreground-color.png','chameleonultragui/assets/background-color.png',
  'chameleonultragui/assets/foreground-bw.png','chameleonultragui/assets/logo-color-desktop.png',
  'chameleonultragui/assets/fonts/RobotoMono-Regular.ttf',
  'chameleonultragui/assets/licenses/BSD-3-Clause.md','chameleonultragui/assets/licenses/GPL3.md',
  'chameleonultragui/assets/licenses/LGPL3.md','chameleonultragui/assets/licenses/MIT.md')
$skipDirs = @('chameleonultragui/ios/','chameleonultragui/macos/','chameleonultragui/windows/',
              'chameleonultragui/linux/','chameleonultragui/debian/','chameleonultragui/flatpak/',
              'chameleonultragui/fastlane/','chameleonultragui/web/','.github/','.vscode/')
$sel = @($blobs | Where-Object {
  $p = $_.path
  $keep = $p -like 'chameleonultragui/*'
  if ($p -like 'chameleonultragui/assets/*') { $keep = $keepAssets -contains $p }
  foreach ($d in $skipDirs) { if ($p.StartsWith($d)) { $keep = $false } }
  $keep
})
Say ("  需要下载: " + $sel.Count + " 个文件")

if (Test-Path $Work) { Remove-Item -Recurse -Force $Work }
New-Item -ItemType Directory -Force $Work | Out-Null
$cfg = New-Object System.Collections.Generic.List[string]
foreach ($b in $sel) {
  $rel = $b.path.Substring('chameleonultragui/'.Length)
  $cfg.Add('location'); $cfg.Add('ssl-no-revoke')
  $cfg.Add('url = "https://cdn.jsdelivr.net/gh/' + $repoSlug + '@' + $Ref + '/' + $b.path + '"')
  $cfg.Add('output = "' + ($Work -replace '\\','/') + '/' + $rel + '"')
  $cfg.Add('create-dirs')
}
$cfgPath = Join-Path $tmp 'curl.cfg'
Set-Content -Path $cfgPath -Value $cfg -Encoding ASCII
& curl.exe -K $cfgPath --parallel --parallel-max 12 --retry 3 --max-time 900 -s -S --ssl-no-revoke 2>$null

# 校验 + 兜底（blobs API）
$bad = New-Object System.Collections.ArrayList
foreach ($b in $sel) {
  $rel = $b.path.Substring('chameleonultragui/'.Length)
  $local = Join-Path $Work ($rel -replace '/','\')
  if (-not (Test-Path $local)) { [void]$bad.Add($b); continue }
  if ((Get-Item $local).Length -ne $b.size) { [void]$bad.Add($b) }
}
if ($bad.Count -gt 0) {
  Say ("  " + $bad.Count + " 个文件需重试（通常是大图片），用 GitHub API 补 ...") 'Yellow'
  foreach ($b in $bad) {
    $rel = $b.path.Substring('chameleonultragui/'.Length)
    $local = Join-Path $Work ($rel -replace '/','\')
    New-Item -ItemType Directory -Force (Split-Path $local -Parent) | Out-Null
    $bj = Join-Path $tmp 'blob.json'
    & curl.exe -s --max-time 90 --ssl-no-revoke -o $bj ("https://api.github.com/repos/$repoSlug/git/blobs/" + $b.sha) 2>$null
    try {
      $o = Get-Content $bj -Raw | ConvertFrom-Json
      [IO.File]::WriteAllBytes($local, [Convert]::FromBase64String($o.content))
    } catch { }
  }
}
$stillBad = @()
foreach ($b in $sel) {
  $rel = $b.path.Substring('chameleonultragui/'.Length)
  $local = Join-Path $Work ($rel -replace '/','\')
  if (-not (Test-Path $local) -or ((Get-Item $local).Length -ne $b.size)) { $stillBad += $rel }
}
if ($stillBad.Count -gt 0) {
  Say ("  仍有 " + $stillBad.Count + " 个文件下载失败，最常见原因是 GitHub/jsDelivr 限流，请稍后重试") 'Red'
  $stillBad | Select-Object -First 10 | ForEach-Object { Say ("    " + $_) 'Red' }
  exit 5
}
Say "  源码下载完成并通过大小校验" 'Green'

# ---------------------------------------------------------------- 3. 建立 git 基线
Say "3/8 建立基线并应用补丁 ..."
Push-Location $Work
& git init -q 2>$null
& git config core.autocrlf false
& git config user.email 'maint@local'
& git config user.name 'cu-maint'
& git add -A 2>$null
& git commit -q -m "upstream $Ref" 2>$null
Pop-Location

# ---------------------------------------------------------------- 4. 打补丁
$applied = @(); $conflicts = @()
$patches = Get-ChildItem $PatchDir -Filter '*.patch' | Sort-Object Name
foreach ($p in $patches) {
  Push-Location $Work
  & git apply --check $p.FullName 2>$null
  $ok = ($LASTEXITCODE -eq 0)
  if ($ok) {
    & git apply $p.FullName 2>$null
    if ($LASTEXITCODE -ne 0) { $ok = $false }
  }
  Pop-Location
  if ($ok) { $applied += $p.Name; Say ("  [OK]   " + $p.Name) 'Green' }
  else {
    $detail = ''
    $detailFile = Join-Path $tmp ('apply-' + $p.BaseName + '.txt')
    Push-Location $Work
    & cmd.exe /c ('git apply --check --verbose "' + $p.FullName + '" > "' + $detailFile + '" 2>&1') | Out-Null
    Pop-Location
    if (Test-Path $detailFile) { $detail = [IO.File]::ReadAllText($detailFile, [Text.Encoding]::UTF8) }
    $conflicts += [pscustomobject]@{ Patch = $p.Name; Detail = $detail }
    Say ("  [冲突] " + $p.Name) 'Red'
  }
}

if ($conflicts.Count -gt 0) {
  $report = Join-Path $Root ("conflict-$Stamp.txt")
  $sb = New-Object System.Text.StringBuilder
  [void]$sb.AppendLine("变色龙手机版 升级冲突报告")
  [void]$sb.AppendLine("时间: " + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
  [void]$sb.AppendLine("上游: $repoSlug @ $Ref")
  [void]$sb.AppendLine("工作目录: $Work")
  [void]$sb.AppendLine("")
  [void]$sb.AppendLine("以下补丁无法自动应用，需要人工/AI 处理：")
  [void]$sb.AppendLine("（把这份文件连同《项目交接文档.txt》发给 AI 即可）")
  [void]$sb.AppendLine("")
  foreach ($c in $conflicts) {
    [void]$sb.AppendLine("=" * 70)
    [void]$sb.AppendLine("[冲突] " + $c.Patch)
    [void]$sb.AppendLine($c.Detail)
    [void]$sb.AppendLine("")
  }
  [void]$sb.AppendLine("处理建议：")
  [void]$sb.AppendLine("1. 先看上游是不是已经自己修了这个 bug（对比补丁里的改动点）")
  [void]$sb.AppendLine("2. 若已修复，直接把该 .patch 文件改名成 .patch.skip 即可跳过")
  [void]$sb.AppendLine("3. 若未修复，按上游新代码手工改一遍，然后重新生成本地补丁")
  [IO.File]::WriteAllText($report, $sb.ToString(), (New-Object System.Text.UTF8Encoding($true)))
  Say ""
  Say "有 $($conflicts.Count) 个补丁冲突，未生成 APK。" 'Red'
  Say "冲突报告: $report" 'Yellow'
  Say "把这份报告发给 AI，几分钟就能处理。" 'Yellow'
  exit 2
}
Say ("  全部 " + $applied.Count + " 个补丁应用成功") 'Green'

# 依赖的两个 fork 包（pubspec_overrides.yaml 指向 ../third_party）
$tpSrc = 'D:\dev\build\third_party'
$tpDst = Join-Path (Split-Path $Work -Parent) 'third_party'
if (Test-Path $tpSrc) {
  if (Test-Path $tpDst) { Remove-Item -Recurse -Force $tpDst }
  Copy-Item $tpSrc $tpDst -Recurse -Force
  Say "  已同步 third_party 依赖" 'Green'
}

# ---------------------------------------------------------------- 5. 版本号
Say "4/8 设置版本号 ..."
$pubspec = Join-Path $Work 'pubspec.yaml'
$txt = [IO.File]::ReadAllText($pubspec, [Text.Encoding]::UTF8)
$m = [regex]::Match($txt, '(?m)^version:\s*([0-9.]+)\+(\d+)\s*$')
if (-not $m.Success) { Die "无法解析 pubspec.yaml 的 version 行" 4 }
$upVersion = $m.Groups[1].Value
$lastCode = 0
if (Test-Path $StateFile) {
  try { $lastCode = (Get-Content $StateFile -Raw | ConvertFrom-Json).versionCode } catch { $lastCode = 0 }
}
$newCode = [int]$lastCode + 1
$txt = [regex]::Replace($txt, '(?m)^version:.*$', "version: $upVersion-cu.$newCode+$newCode")
[IO.File]::WriteAllText($pubspec, $txt, (New-Object System.Text.UTF8Encoding($false)))
Say ("  versionName=$upVersion  versionCode=$newCode") 'Green'

# ---------------------------------------------------------------- 6. 回归测试
if (-not $SkipTests) {
  Say "5/8 运行回归测试 ..."
  $testFiles = @(
    'test\key_panel_layout_test.dart','test\key_panel_golden_test.dart','test\quick_recovery_test.dart',
    'test\write_flow_timeout_test.dart','test\card_scan_test.dart','test\transport_resilience_test.dart',
    'test\hardnested_cache_test.dart')
  Push-Location $Work
  & flutter pub get 2>&1 | Out-Null
  $failed = @()
  foreach ($t in $testFiles) {
    if (-not (Test-Path (Join-Path $Work $t))) { continue }
    & flutter test $t 2>&1 | Out-File -FilePath (Join-Path $LogDir ("test-" + (Split-Path $t -Leaf) + ".log")) -Encoding UTF8
    if ($LASTEXITCODE -ne 0) { $failed += $t }
  }
  Pop-Location
  if ($failed.Count -gt 0) {
    Say ("  测试失败: " + ($failed -join ', ')) 'Red'
    Say "  详情见 $LogDir 下 test-*.log" 'Yellow'
    Say "  这通常说明上游改动影响了我们的修复，请把日志发给 AI。" 'Yellow'
    exit 3
  }
  Say "  回归测试全部通过" 'Green'
} else {
  Say "5/8 已跳过测试（-SkipTests）" 'Yellow'
}

# ---------------------------------------------------------------- 7. 构建
if ($SkipBuild) { Say "6/8 已跳过构建（-SkipBuild），源码在 $Work" 'Yellow'; exit 0 }

Say "6/8 编译 APK（约 1 分钟）..."
Push-Location $Work
& flutter pub get 2>&1 | Out-Null
& flutter build apk --release --target-platform android-arm64 2>&1 | Tee-Object -FilePath (Join-Path $LogDir "build-$Stamp.log") | Out-Null
$buildExit = $LASTEXITCODE
Pop-Location
$apk = Join-Path $Work 'build\app\outputs\flutter-apk\app-release.apk'
if ($buildExit -ne 0 -or -not (Test-Path $apk)) {
  Say "  构建失败，日志: " + (Join-Path $LogDir "build-$Stamp.log") 'Red'
  exit 4
}

# ---------------------------------------------------------------- 8. 交付
Say "7/8 归档产物 ..."
$apkName = "变色龙-$upVersion-cu.$newCode.apk"
$apkOut = Join-Path $OutDir $apkName
Copy-Item $apk $apkOut -Force
$sha = (Get-FileHash $apkOut -Algorithm SHA256).Hash
$size = [math]::Round((Get-Item $apkOut).Length / 1MB, 1)

# 保留上一版源码快照（用于回滚）
$prevStamp = ''
if (Test-Path $StateFile) { try { $prevStamp = (Get-Content $StateFile -Raw | ConvertFrom-Json).stamp } catch { } }
if ($prevStamp -ne '' -and (Test-Path (Join-Path $Root ('work\src-' + $prevStamp)))) {
  Remove-Item -Recurse -Force (Join-Path $Root ('work\src-' + $prevStamp)) -ErrorAction SilentlyContinue
}
$snapshot = Join-Path $Root ('work\src-' + $Stamp)
Copy-Item $Work $snapshot -Recurse -Force

$stateObj = [pscustomobject]@{
  stamp = $Stamp; ref = $Ref; versionName = $upVersion; versionCode = $newCode
  apk = $apkName; sha256 = $sha; builtAt = (Get-Date -Format 's')
  previousStamp = $prevStamp; previousApk = $(if (Test-Path $StateFile) { (Get-Content $StateFile -Raw | ConvertFrom-Json).apk } else { '' })
}
$stateObj | ConvertTo-Json | Set-Content -Path $StateFile -Encoding UTF8

Say "8/8 完成" 'Green'
Say "--------------------------------------------------------------"
Say ("  APK   : " + $apkOut) 'Green'
Say ("  版本  : $upVersion (versionCode $newCode)") 'Green'
Say ("  大小  : $size MB") 'Green'
Say ("  SHA256: $sha") 'Green'
Say "--------------------------------------------------------------"
Say " 传到手机直接覆盖安装即可（签名一致，数据不丢）。"
Say (" 回滚: powershell -ExecutionPolicy Bypass -File " + $PSCommandPath + " -Rollback")
exit 0

<div align="center">

# ChameleonUltraGUI-Chinese

**Chameleon Ultra / Lite 变色龙手机端中文增强版**

一键解卡 · 中文渲染修复 · 完整简中重译 · Windows 一键构建

![Platform](https://img.shields.io/badge/platform-Android-3DDC84?logo=android&logoColor=white)
![Flutter](https://img.shields.io/badge/Flutter-3.47%2B-02569B?logo=flutter&logoColor=white)
![PowerShell](https://img.shields.io/badge/PowerShell-5.1%20%7C%207-5391FE?logo=powershell&logoColor=white)
![License](https://img.shields.io/badge/license-GPL--3.0-blue)
![Based on](https://img.shields.io/badge/based%20on-ChameleonUltraGUI-181717?logo=github&logoColor=white)

[下载 APK](https://github.com/333222116/ChameleonUltraGUI-Chinese/releases) · [快速开始](#快速开始) · [核心功能](#核心功能) · [常见问题](#常见问题) · [参与贡献](#参与贡献)

</div>

> 基于开源项目 [GameTec-live/ChameleonUltraGUI](https://github.com/GameTec-live/ChameleonUltraGUI) 二次开发，遵循 **GPL-3.0** 许可证。本仓库不保存上游完整源码，只保存补丁、构建脚本和发布产物；一键升级时会自动下载上游源码并应用补丁。

如果你有一台 **Chameleon Ultra / Chameleon Lite（变色龙）**，又不想在手机上逐个试攻击方式、看英文或机翻界面，这个版本把常用的 **MIFARE Classic 解卡流程**收进一个入口，并把中文界面重新做了一遍。

---

## 为什么用这个版本

- **一键解卡，不用记攻击顺序**：扫描、字典校验、Nested / Darkside / StaticNested / Hardnested / MFKEY32、读卡，自动按可用策略推进。
- **中文真的能看**：修复原版在简体中文下的字体异常、字符残缺和布局错位，并对界面文本做完整重译，不是只换几个菜单名。
- **过程看得见**：解卡页有总进度条、当前阶段、正在执行的动作、Hardnested 采集进度、已用时和密钥计数。
- **构建可复现**：13 个补丁 + 7 个回归测试 + 一条 `一键升级.bat`，从上游源码直接产出可安装 APK。
- **补丁全公开**：没有藏二进制，改了什么都在 `patches\` 里，能审、能改、能回滚。

---

## 核心功能

### 一键解卡

原版 GUI 需要手动选择攻击方式、逐步执行，操作链路较长。本版本把变色龙支持的主要 MIFARE Classic 攻击手段整合为统一的“一键解卡”入口：

| 能力 | 说明 |
| --- | --- |
| 自动策略 | 先扫描卡片，再按可用性选择 Nested / StaticNested / Darkside / Hardnested |
| 字典校验 | 内置常用密钥字典，先快速筛掉弱卡 |
| 后门检测 | 优先尝试已知后门密钥，能秒开就不进入长耗时攻击 |
| Hardnested | 支持 nonce 采集、缓存命中、断点复用和进度显示 |
| MFKEY32 | 整合上游 MFKEY32 相关计算能力 |
| 读卡导出 | 解出密钥后按扇区读取，支持保存 dump |

**“跳过字典，直接攻击”**：给已经知道是弱卡、或字典里没有但后门/PRNG 有问题的卡片用。勾选后会完全跳过字典校验和“深度破解”确认框，直接进入攻击。安全卡（无后门、非弱 PRNG、darkside 不可用）可能拿不到密钥，失败时请取消勾选，先跑一遍字典。

**实时进度**：顶部显示“第 x/4 步 · 阶段名”和百分比，中间是进度条与当前动作，底部是细粒度详情、已用时和密钥计数。Hardnested 采集时会显示 `nonces 128/256`，不会只卡在一个“请稍候”。

### 中文渲染修复

原版在简体中文环境下存在字体渲染异常：部分汉字显示为异常字形，个别页面出现布局错位。本版本针对中文渲染路径做了修正，确保界面文本正常显示，不再出现字符残缺或错位。

### 简体中文界面完整重译

对原版界面文本逐项梳理、重新翻译，替换掉生硬或语义偏移的机翻表达，统一“扇区 / 密钥 / 嵌套 / 后门 / 硬嵌套”等术语，让菜单和提示更接近中文用户的理解习惯。

### Windows 一键升级

`一键升级.bat` 调用 `update.ps1`，一条命令完成：

1. 检测 Flutter / JDK / Android SDK / Gradle / Pub Cache
2. 下载上游源码（多源测速 + 内容寻址缓存 + 断点复用）
3. 按顺序应用 13 个补丁（已应用会自动跳过，冲突会生成报告）
4. 运行 7 个回归测试
5. 编译 release APK
6. 用 aapt2 回读校验版本号
7. 归档产物、写入构建状态
8. 保留快照，支持 `-Rollback`

产物在 `out\变色龙-1.4.0-cu.N.apk`，版本号每次构建自动递增，签名不变，可直接覆盖安装。

---

## 支持设备与连接方式

| 设备 | 连接方式 | 说明 |
| --- | --- | --- |
| Chameleon Ultra | Android 蓝牙 / OTG | 主要测试目标 |
| Chameleon Lite | Android 蓝牙 / OTG | 可使用，攻击能力取决于固件与卡片 |
| iOS / PC / macOS | 上游版本 | 本仓库主要发布 Android APK，不提供 iOS/PC 安装包 |

> 上游本身支持 Android、iOS 和 PC/Mac 多端；本仓库是面向 Android 的中文增强构建。

---

## 快速开始

### 方式 A：直接安装 APK（推荐）

到 [Releases](https://github.com/333222116/ChameleonUltraGUI-Chinese/releases) 下载最新 APK，安装后打开蓝牙或插入 OTG 即可。

> 如果 Releases 暂时为空，说明还没有上传构建产物；可以先用方式 B 本地构建，或提 Issue 催更。

### 方式 B：本地一键构建

**环境要求（实测）**

| 组件 | 版本 |
| --- | --- |
| Windows | Windows 10 / 11 |
| PowerShell | 5.1 或 7.x |
| Flutter | 3.47+（实测 3.50.1） |
| JDK | 17 |
| Android SDK | platform 36、build-tools 36.0.0 |
| 磁盘 | 建议预留 5 GB 以上 |

**步骤**

1. 把仓库放到一个短路径下，例如 `D:\cu-maint`，避免 OneDrive 同步目录和过深的中文路径。
2. 确认仓库根目录有 `一键升级.bat`、`update.ps1` 和 `patches\`（13 个 `.patch` 文件）。
3. 双击 `一键升级.bat`。
4. 首次运行会下载约 323 个上游文件；之后命中缓存，通常几秒完成下载。
5. 构建完成后到 `out\` 取 APK。

**常用参数**

```powershell
# 环境自检，不构建
.\update.ps1 -Doctor

# 回滚到上一个可用版本
.\update.ps1 -Rollback

# 强制从指定来源取源码
.\update.ps1 -Source files   # files | zip | cache | auto

# 并行下载/构建任务数
.\update.ps1 -Jobs 8
```

首次构建时间取决于网络和机器；缓存就绪后，实测整条流水线约 2 分钟。

---

## 仓库结构

```text
ChameleonUltraGUI-Chinese/
├─ README.md
├─ 一键升级.bat              # 双击入口
├─ update.ps1                # v2.0.0 主脚本
├─ 使用说明.txt              # 详细使用说明
├─ config.sample.json        # 可选配置模板
├─ patches/
│  ├─ 01-transport.patch
│  ├─ 02-ble-speed.patch
│  ├─ ...
│  └─ 13-quick-recovery-progress.patch
└─ publish/                  # 发布副本（可选）
```

> 只上传 `update.ps1` 和 `一键升级.bat` 是不够的，`patches\` 必须一起上传，否则脚本会提示“补丁目录为空”。

---

<details>
<summary><b>13 个补丁都改了什么（点击展开）</b></summary>

| # | 补丁 | 作用 |
| --- | --- | --- |
| 01 | `01-transport.patch` | 传输层重连、超时与错误处理 |
| 02 | `02-ble-speed.patch` | BLE 分包与传输速率优化 |
| 03 | `03-scan-robust.patch` | 扫描容错、去重与异常恢复 |
| 04 | `04-hardnested-cache.patch` | Hardnested 中间结果缓存与复用 |
| 05 | `05-write-timeout.patch` | 写卡超时与失败恢复 |
| 06 | `06-quick-recovery.patch` | 一键解卡入口与自动策略 |
| 07 | `07-key-panel.patch` | 密钥选择面板与交互修正 |
| 08 | `08-prefs-cache.patch` | 偏好设置缓存 |
| 09 | `09-zh-l10n.patch` | 简体中文本地化与术语统一 |
| 10 | `10-build-config.patch` | Android 构建配置修正 |
| 11 | `11-tests.patch` | 回归测试 |
| 12 | `12-goldens.patch` | Golden 基准图 |
| 13 | `13-quick-recovery-progress.patch` | 跳过字典直接攻击 + 进度条 + 实时动作 |

</details>

---

## 常见问题

**Q：双击 `一键升级.bat` 提示“补丁目录为空”或直接闪退？**

确认 `patches\` 和 `一键升级.bat` 在同一级目录，里面有 13 个 `.patch` 文件。不要只上传脚本、漏掉补丁目录。闪退可以在 cmd 里运行 `一键升级.bat` 看完整报错。

**Q：首次构建卡在下载，很久不动？**

首次要拉 300 多个上游文件，网络差时正常。脚本会自动测速并切换源；中断后重跑会复用已下载的缓存。也可以试 `.\update.ps1 -Source zip` 走整包兜底。

**Q：构建提示找不到 Flutter / JDK / Android SDK？**

先运行 `.\update.ps1 -Doctor`，它会列出探测结果和缺失项。也可以复制 `config.sample.json` 为 `config.json`，手动填写路径。

**Q：写卡时“选择密钥解锁”的窗口是空白，写卡直接失败？**

在卓易通、模拟器等环境里关闭软件渲染后，密钥选择窗口可能不渲染，导致无法选密钥。保持软件渲染，或换真机测试。这个问题不是写卡协议本身的 bug。

**Q：一键解卡失败，提示拿不到密钥？**

先取消“跳过字典，直接攻击”，让字典和后门检测跑一遍；安全卡可能没有后门、也不是弱 PRNG，Hardnested 也需要足够的 nonce。确认固件版本和卡片类型后再试。

**Q：版本号为什么是 `1.4.0-cu.16` 这种形式？**

`cu.N` 是本仓库的构建序号，每次构建自动递增，避免覆盖安装时版本号相同。APK 签名不变，可以直接覆盖旧版。

**Q：会不会影响原版 ChameleonUltraGUI？**

不会。补丁只作用于本次下载到 `work\src` 的上游源码；原版仓库和你的其他项目不受影响。需要回滚时执行 `.\update.ps1 -Rollback`。

**Q：支持 Chameleon Lite 吗？**

支持连接和基础操作，但具体攻击能力取决于 Lite 的固件和卡片条件，不保证所有卡片都能解。

**Q：有 iOS / PC 版吗？**

本仓库主要发布 Android APK。iOS 和 PC/Mac 请使用上游 [ChameleonUltraGUI](https://github.com/GameTec-live/ChameleonUltraGUI)。

**Q：杀毒软件报毒 / 拦截 PowerShell？**

脚本会下载源码、调用 Gradle 和 adb，行为容易被启发式拦截。可以先看 `update.ps1` 源码，再把仓库目录加入信任；不要从第三方转存的压缩包运行。

---

## 安全与合规

本项目仅用于 **安全研究、教学，以及你本人拥有或已获得明确授权的卡片和设备**。

禁止用于破解他人门禁卡、支付卡、交通卡、会员卡等未授权场景。开发者不对任何滥用行为负责。使用前请确认当地法律法规和设备使用条款。

---

## 参与贡献

- 提 Issue 时请附：手机型号、Android 版本、Chameleon 型号与固件版本、复现步骤、`logs\update-*.log`（如有）。
- 提交 PR 请一个功能一个 PR，说明改动目的和测试方式；涉及 UI 的请附截图。
- 不接收针对未授权卡片/设备的攻击教程或定制需求。

如果这个项目帮你少折腾了几个晚上，点一个 **Star** 是对持续维护最大的支持。

---

## 更新日志

### 2026-12 · `1.4.0-cu.16`

- 一键解卡新增“跳过字典，直接攻击”勾选项
- 新增总进度条、阶段标题、当前动作、Hardnested nonce 进度、已用时与密钥计数
- 修复中文渲染异常，完整重译简体中文界面
- `update.ps1` 升级到 v2.0.0：多源下载、内容寻址缓存、`-Doctor`、`-Rollback`、单实例锁
- 13 个补丁全部应用，7 个回归测试通过

---

## 致谢

- [GameTec-live/ChameleonUltraGUI](https://github.com/GameTec-live/ChameleonUltraGUI)：上游项目与协议实现
- Chameleon Ultra / Lite 固件与社区贡献者
- Flutter、Android SDK、Gradle 等开源工具链
- 所有提交 Issue、帮忙测试设备和卡片的用户

---

## License

本项目遵循 **GPL-3.0**，与上游保持一致。二次分发或修改后分发时，必须保留版权声明、注明修改，并继续使用 GPL-3.0。

---

<details>
<summary>English overview</summary>

**ChameleonUltraGUI-Chinese** is a community Chinese-enhanced Android build of [ChameleonUltraGUI](https://github.com/GameTec-live/ChameleonUltraGUI) for Chameleon Ultra / Lite.

Features: one-click MIFARE Classic recovery (Nested / Darkside / StaticNested / Hardnested / MFKEY32), skip-dictionary direct attack, live progress with current action and nonce count, Chinese font-rendering fixes, full Simplified Chinese localization, and a Windows one-click build pipeline with 13 patches and 7 regression tests.

Download the APK from Releases, or run `一键升级.bat` on Windows to build from upstream source. Licensed under GPL-3.0. Use only on cards and devices you own or are authorized to test.

</details>

---

`Chameleon Ultra` · `Chameleon Lite` · `变色龙` · `MIFARE Classic` · `Hardnested` · `Darkside` · `StaticNested` · `MFKEY32` · `NFC` · `RFID` · `Android` · `APK` · `中文汉化` · `一键解卡` · `一键升级`

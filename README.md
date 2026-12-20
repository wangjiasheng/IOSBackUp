# PhonoSync（iOS 相册双向同步）

iOS 原生 App（SwiftUI，iOS 16+，仅 iPhone，竖屏），只做一件事：**让本机相册和服务器上的照片保持一致**。
服务端不需要任何改动，只调用现有 `photobackup` 接口（`/photobackup/api/*`）。

## 同步规则

| 情况 | 动作 |
|---|---|
| 本机有、映射表没有、云端也没有 | 上传（先报「文件名 + 大小」让服务端判重，命中就省掉整文件传输；大文件走分片断点续传） |
| 云端有、映射表没有、本机也没有 | 下载原图/视频并写入相册 |
| 两端都有、映射表缺失（重装 App 后） | 按「文件名 + 大小」认领，只补映射 |
| 本机有、云端已被删除 | 删除本机照片，并调 `purge-deleted` 清掉云端墓碑 |
| 本机已删除、云端还在 | 删除云端（同一内容还有别的本机副本时不动云端） |

- 身份：`X-User-Name` 请求头（中文名，服务端按名字的 MD5 隔离照片）。
- 映射表：`Application Support/PhonoSync/sync-journal-v1.json`，记录本机 `localIdentifier ↔ 云端照片 id`，双向删除全靠它。
- 触发：打开 App 自动开始（可关）+ 首页「开始同步」按钮；切后台会暂停，下次继续。
- 设置项：下载云端新照片、云端删除时删本机、本机删除时删云端、分片大小。

## 目录结构

```
ClientIOS/
├── PhonoSync.xcodeproj/            Xcode 工程（手写，可直接打开）
├── PhonoSync/                      App 代码（SwiftUI + PhotoKit + URLSession + BSD socket）
│   ├── App/                        PhonoSyncApp / RootView / AppState
│   ├── Models/AppSettings.swift    设置（UserDefaults）
│   ├── Net/                        ApiClient / BackupApi / Hashing(CryptoKit)
│   ├── Discovery/DiscoveryClient   UDP 8098 广播发现 + HTTP 探测
│   ├── Photos/PhotoLibraryService  PhotoKit：扫描、导出原图、写入相册、删除
│   ├── Sync/                       SyncEngine（同步执行器）、JournalStore（映射表落盘）
│   └── Views/                      首页、设置页
├── Packages/PhonoSyncCore/         纯 Foundation 同步核心（SPM 包，可单测）
│   ├── Sources/PhonoSyncCore/      模型、接口字段、SyncPlanner、ChunkPlanner、SyncJournal
│   └── Tests/PhonoSyncCoreTests/   11+ 个单测用例
└── .github/workflows/ios.yml       云端构建未签名 IPA + 跑核心单测
```

## 1. 本机验证同步核心（Windows）

需要 Swift 工具链 + Visual Studio Build Tools（C++ 工作负载，本机装到 `D:\DEVTOOLS\VisualStudio\BuildTools`）。

直接跑 `swift test` 会踩两个 Windows 坑，本仓库的 `scripts\swift-test.cmd` 已经处理好：

```powershell
.\scripts\swift-test.cmd        # 相当于：VsDevCmd 环境 + ASCII TEMP + --build-system native + swift test
```

1. **`TEMP` 指向含中文的用户名目录**（`C:\Users\王家胜\...\Temp`）会让 `swiftc` 驱动在 `TSCBasic.dll` 触发 `0xc000001d` 崩溃；脚本把 `TEMP/TMP` 指到 `D:\swift-tmp`。
2. Swift 6.4 默认的 SwiftBuild 后端在 Windows 上没把 MSVC/UCRT 的 include 传给 clang importer（报 `stdlib.h not found`），脚本改用 `--build-system native` 并先 `call VsDevCmd.bat` 带出 `INCLUDE/LIB/PATH`。

当前结果：**31 个测试全部通过**（ApiDecoding 9 / ChunkPlanner 7 / SyncJournal 5 / SyncPlanner 10）。

核心覆盖：首次上传、已同步跳过、本机删除→云端删除、云端删除→本机删除+清墓碑、重装认领、云端独有下载、同内容多副本、分片续传区间计算、接口 JSON 解码、映射表读写。

## 2. 打包 iOS（不用买 Mac）

把 `ClientIOS/` 推到一个 **GitHub 公开仓库**（公开仓库的 macOS runner 免费不限量），push 后 Actions 自动：

1. `swift test`（核心单测）
2. `xcodebuild` 无签名编译
3. 上传产物 `PhonoSync-unsigned-ipa`

在 Actions 运行页下载 `PhonoSync-unsigned-ipa` 里的 `PhonoSync-unsigned.ipa`。

> 首次推送 Actions 会报「workflow 未授权」时，到仓库 Actions 页点一次 Enable workflow。

## 3. 装到 iPhone SE2（不花钱）

未签名 IPA 不能直接装，需要签名。免费方案：

1. 在 Windows 上装 **Sideloadly**（或 AltServer），iPhone 用数据线连电脑，信任此电脑。
2. 把 `PhonoSync-unsigned.ipa` 拖进 Sideloadly，填**免费 Apple ID**，开始签名安装。
3. 手机上 设置 → 通用 → VPN与设备管理 → 信任你的 Apple ID 证书。
4. 首次打开按提示允许：**相册完全访问**、**本地网络**。

限制（免费 Apple ID 的固有限制）：**7 天过期**，到期重新用 Sideloadly 签一次（或改用 SideStore 在手机端自动续签）；同一 Apple ID 最多 3 个自签 App。
iOS 26.1 上 TrollStore 永久签名不可用（仅支持到 iOS 17.0），Dopamine 越狱也只支持到 26.0.1，所以免费只能走 7 天续签这条路。

## 4. 使用

设置页填「中文名」（必须和在服务端用的名字一致）→ 填服务器地址（`192.168.0.116:8080`）或点「局域网发现服务器」→ 完成。
首页「开始同步」即可。

## 已知限制

- 只在 App 前台同步（iOS 不允许第三方 App 长期后台读相册上传），切后台会停，回来继续。
- 系统「优化存储」把照片放在 iCloud 时，导出原图需要联网下载，首次同步会慢。
- 首次授权若选了「选中的照片」，首页会提示去系统设置改成「完全访问」。

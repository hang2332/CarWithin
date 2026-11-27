# 本机 CarPlay iOS 16.5.1 诊断

基线为 CarWithin `v1.0.5`（构建 17，`dfe7cb8e705c05da6ab02e217e57bdd662a7cddb`）。待验证设备为 iPhone 14 Pro、iOS 16.5.1、TrollStore。

## 源码分析

| 源码 | 对当前故障的意义 |
| --- | --- |
| `SameDeviceProbe.swift` | 收到 `0xAA05` 和 `0x1D02` 后处理 `0x4300`，立即发送 `0x4301`，并在首次请求后 3、6、9 秒重试。45 秒从启动 iAP2 开始计时。已有日志无法区分发送调用返回、链路 ACK、系统拨号与 RTSP。 |
| `AccessoryMessages.swift` | `0x4301` 使用嵌套 IPv4 字符串、Wi-Fi 参数组、4 字节大端端口、配件 ID、空字符串和版本 `509.11`。代码已有省略 Wi-Fi 参数组的编码能力，同机入口始终传入该组。源码注释和既有测试支持保留 32 位端口。 |
| `DirectAccessoryTransport.m` | 运行时加载 `CoreAccessories` 中的 `ACCTransportClient`，按参数个数检查 selector，使用 transport 2、protocol 4，优先 connection type 2，空结果时回退到 1。当前故障表明这些调用至少已走通到识别完成；写入函数返回 `void`，无法证明系统消费了 `0x4301` 或同意拨号。 |
| `NativeReceiver.swift` | 监听 TCP 7000，端口冲突时另选端口并把实际值传给同机入口。`NWListener.ready` 后可启动 iAP2，而 `_airplay._tcp` 异步注册，`_tds-carkit._tcp` 在主队列发起注册。`_carplay-ctrl._tcp` 只浏览。外部 PowerShell 探测证明外部主机的 TCP 路径可达。任意 TCP 客户端都可能触发现有的 `didConnectControl()`；必须查来源并确认首条 RTSP。 |
| `ReceiverConfiguration.swift`、`Info.plist` 与 entitlements | 基线广告地址是本机选中的 Wi-Fi IPv4，且监听器用默认 TCP 参数。项目已声明本地网络说明和三个 Bonjour 类型。`com.apple.developer.networking.wifi-info` 用于现有 Wi-Fi 名称读取路径，Bonjour 权限另由系统控制。源码部署目标为 iOS 16.0。 |

浏览器的“等待关键帧”发生在下游。当前应先区分系统未尝试 TCP、连接被拦截、TCP 已到达但未发送 RTSP，再分析后续鉴权、`SETUP` 和媒体。Apple 公开资料介绍物理无线车机建立会话的流程，iOS 16.5.1 发布说明没有给出同机虚拟配件的私有 ABI 或 `0x4301` 处理差异。对比新系统时，应先用同一诊断构建比较 selector 类型编码、Bonjour 事件、`0x4300` 结构、链路 ACK 与 RTSP 到达顺序。即使 ABI 一致，系统服务内部策略也可能不同。 [Apple 无线 CarPlay 会话](https://developer.apple.com/videos/play/wwdc2017/717/) · [iOS 16 更新说明](https://support.apple.com/en-la/101566) · [Apple 本地网络隐私](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy)

## 真机测试顺序

1. 在「诊断与实验」复制每轮日志。首次先用全关对照，确认选中「本机 CarPlay」，输出选「浏览器」，沿用同一个网络和会话设置。已经运行的正式版要先停止。进行 CarPlay 测试时不要同时从电脑探测 7000，以免改变原实现的重试判断。
2. 对照复现后逐项开启下表中的一个开关。每轮停止上次会话并等待本轮到达首条 RTSP 或超时。关闭该开关再进行下一轮。出现差异时用「全关 → 单项开启 → 全关」复测。
3. 新系统上用同构建、全关闭的设置收集对照。收到 TCP 时要核对本地和对端地址，随后确认首条 RTSP、会话 `SETUP` 和浏览器首帧。记录设备、iOS 构建、TrollStore 版本及每轮 `[CP …]` 标记。

| 实验 | 唯一变化 | 观察点 |
| --- | --- | --- |
| 省略 Wi-Fi 参数组 | `0x4301` 不携带参数组 1，保留其他字段及实际端口。 | 设备已在该网络时，系统是否开始 TCP 或发送 RTSP。 |
| 使用 `127.0.0.1` | `0x4301` 中主地址和仍存在的 Wi-Fi 组内地址改为环回。监听及浏览器 URL 使用原配置。 | 若出现来自环回的连接，说明系统在该条件下使用了本机路由。 |
| 等待 AirPlay Bonjour 注册 | TCP 已就绪后，等待 `_airplay._tcp` 的 `add` 回调再启动 iAP2，最长等 5 秒；超时按原路径启动并记日志。 | 比较 `airplay added` 与 iAP2 启动顺序。发生回退的轮次无法验证“注册先完成”的假设。 |

三个开关分别保存且默认关闭，仅用于 iOS 16 上的本机模式和浏览器输出选择。它们在下次启动时读取。日志中的 `write=returned` 表示私有调用返回，`link ACK` 只表示链路层 ACK。`tcp incoming`、`tcp ready` 和 `first RTSP` 是不同事件。`dns … -65570` 是 Bonjour 被系统本地网络策略拒绝的线索。日志可包含本地 IP、接口名及 Bonjour 端点。Wi-Fi 密码、iAP2 原始帧、身份私钥和认证挑战不进入新增诊断日志。

## 构建与安装

工作流使用 GitHub Actions `macos-15`、Xcode 16.4、Python 3 和 Homebrew 的 `ldid`。编译依赖 Apple SDK 的框架（包括 Security、CryptoKit、Network、UIKit 及媒体框架）、仓库自带 C/Objective-C、BigInt 与应用资源；Swift Package 没有外部包。CI 重新生成工程，运行 Swift 核心测试，构建 iPhoneOS arm64 Release 并检查 IPA、权限、最低系统和 SHA-256。也可在配置好 Xcode 和 ldid 的 Mac 上运行 `bash Tools/build_ios16_diagnostics.sh`。 [GitHub macOS runner](https://github.com/actions/runner-images/blob/main/images/macos/macos-15-arm64-Readme.md) · [TrollStore 预签名说明](https://github.com/opa334/TrollStore#features)

在 TrollStore 中安装工作流产物 `CarWithin-1.0.5-ios16-diagnostics-TrollStore.ipa`。诊断版主屏名称为 CarWithin Diag，Bundle ID 为 `local.tds.carkit.ios16diagnostics`，版本为 1.0.5（18），可与正式版并存。首次使用应在前台允许本地网络访问。公开源码和诊断 IPA 均没有认证私钥或配件身份。若诊断页显示 MFi 身份「未载入」，在「临时载入本机测试身份」中选择自己有权使用的本机目录，目录包含 `certificate.p7b`、`leaf.cer` 和 `private.x963`。临时身份只在当前进程使用，App 完全退出后需重新载入。不要将这些文件提交至仓库或传到 CI。 [上游源码构建说明](https://github.com/xmz28/CarWithin/blob/v1.0.5/SOURCE-BUILD.md)

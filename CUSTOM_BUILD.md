# v2rayNG 自定义构建说明

## 范围与基线

本项目基于 v2rayNG 上游提交 `83abd61a7ba51f52c0f6dc734c76e9d89db3e8cd`（标签 `2.3.1`）构建。Xray 核心固定为提交 `5ca6f4b7d4dc20a881d4330e498892697627ec0c`（Xray 26.7.28），AndroidLibXrayLite 固定为提交 `b21389865ed69ba01e81c1521965c27832a33cf9`。

自定义产物是 `playstoreRelease` 通用 APK，版本名为 `2.3.1-custom.1`。Gradle 的基准 `versionCode` 为 `742`；项目现有 ABI 版本码规则使通用 APK 清单中的实际版本码为 `4000742`。

## 与官方版本的差异

| 范围 | 官方行为 | 本次修改 |
| --- | --- | --- |
| Xray TLS 配置 | `allowInsecure` 已被移除，配置该字段会报“已移除功能”错误 | 恢复内部 protobuf 字段 `allow_insecure = 1`，并允许 JSON 配置传入核心 |
| TLS 握手 | 默认执行系统证书链与主机名校验 | 仅当 `allowInsecure=true` 且没有 pin、也没有 `verifyPeerCertByName` 时跳过普通证书链校验 |
| 节点映射 | 应用已有 `insecure` 节点字段 | 保持现有映射：只有显式 `insecure=1` 且未填 pin 的节点才写入 `allowInsecure=true`；其他节点默认不受影响 |
| 应用更新 | 可通过 GitHub Release API 检查官方更新 | 移除侧栏“检查更新”入口和主界面路由；更新检查器固定返回“无更新”，不发出网络请求 |
| 版本与签名 | 上游 `2.3.1`、官方签名 | 改为 `2.3.1-custom.1`，使用本机私有 JKS 签名 |

## TLS 修改的实现方式

补丁文件为 [patches/xray-core-allow-insecure.patch](patches/xray-core-allow-insecure.patch)，构建脚本为 [scripts/build-xray-aar.ps1](scripts/build-xray-aar.ps1)。

1. 在 Xray 的 TLS protobuf 模型中恢复 `allow_insecure` 字段，并重新生成 Go protobuf 绑定。
2. 在 Xray JSON 配置解析中，将 `tlsSettings.allowInsecure` 写入 TLS 配置对象，不再抛出“已移除功能”错误。
3. TLS 初始化时，仅在下列条件同时成立时把 `InsecureSkipVerify` 设为 `true`：
   - `allowInsecure=true`；
   - `pinnedPeerCertSha256` 为空；
   - `verifyPeerCertByName` 为空。
4. 如果配置了证书 pin 或按名称验证，Xray 会继续使用其自定义证书验证回调。此时内部可能为了让自定义回调接管验证而使用 `InsecureSkipVerify`，但 pin/名称验证并没有被绕过。
5. v2rayNG 的 `CoreOutboundBuilder` 已有防护逻辑：只有 `profileItem.insecure == true` 且未设置 `pinnedCA256` 时才产生 `allowInsecure=true`。本次没有把该开关改为全局默认值。

该补丁的回归测试覆盖了默认严格校验、显式允许不安全校验、配置 pin、以及按名称验证的场景。

## 构建组成

构建脚本会在被 Git 忽略的 `.build/` 目录中固定源码版本、应用补丁、下载 geodata、运行 Xray 测试，并生成 `V2rayNG/app/libs/libv2ray.aar`。随后使用 NDK 构建四种 ABI 的 `hev-socks5-tunnel` 原生库，再由 Gradle 打包进 APK。

私有 JKS 和经当前 Windows 用户加密的本地口令文件保存在仓库外；仓库、补丁、构建脚本、APK 和日志中均不包含签名口令、私钥或节点信息。`dist/` 仅包含最终 APK 和其 SHA-256 校验文件。

## 已完成的验证

- Xray TLS 与配置解析 Go 测试通过。
- 含 `allowInsecure=true` 的 Trojan 与 Hysteria2 最小配置均可由 Xray 成功加载；验证过程不发起网络连接。
- `assemblePlaystoreRelease` 构建成功。
- `apksigner verify --verbose --print-certs` 验签通过，APK 使用 v2 签名方案和 4096 位 RSA 自定义证书。
- 通用 APK 包含 `arm64-v8a`、`armeabi-v7a`、`x86`、`x86_64` 的 Xray 与 hev 原生库。

执行 `gradlew test` 时，项目中未修改的 `UtilsTest` 有两个失败：一个 IP 地址断言失败，另一个 CIDR 异常路径会访问未初始化的 MMKV。它们不涉及 TLS 补丁、更新检查或 APK 签名；release APK 的编译、打包和验签均已成功。

## 安全影响与使用建议

### 显式 `insecure=1` 的风险

这是本次修改最重要的安全影响。对启用该选项的节点，攻击者若能拦截连接，可伪造服务端证书并实施中间人攻击，进而观察或篡改传输内容。仅应在你确认服务端身份、网络环境和风险后，为确有需要的节点单独启用；不要将其设为默认值，也不要用于不可信节点。

### 关闭官方更新的风险

应用不再提示上游安全修复、兼容性修复或新版本。需要自行关注上游发布、审查变更、更新固定提交和 Xray 依赖，然后重新构建、提高版本码并签名发布。

### 自定义签名的影响

自定义 APK 不能覆盖官方签名 APK，首次安装前必须卸载官方版本。以后只有使用同一私有 JKS 且更高版本码的自定义 APK 才能直接覆盖升级。应妥善备份 JKS 及其本地加密口令；丢失密钥将无法为已安装的自定义版本提供原地升级。

### 构建供应链风险

构建会从上游 geodata 发布地址下载规则数据。规则数据不是节点凭据，但其下载版本会随上游发布变化；如需完全可复现的离线构建，应额外固定 geodata 文件的版本和 SHA-256，并从已校验的本地缓存使用它们。

## 后续发布

后续自定义版本应保持相同的应用 ID 和 JKS，增加 `versionCode`，重新执行核心构建和 `assemblePlaystoreRelease`，并再次运行 `apksigner` 与 SHA-256 校验。不要将 JKS、口令文件、节点订阅或应用历史数据加入 Git。

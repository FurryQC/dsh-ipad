# 重签 DSH iPad：屏幕识别必须保留的 entitlements

DSH 的屏幕识别由两个进程配合完成：

- 主 App（`com.dsh.qc`）：保存配置、轮询共享帧、调模型、把结果写回会话；
- 广播扩展（`com.dsh.qc.broadcast`）：从 ReplayKit 截帧、写共享帧、自己识别并发通知。

两个进程不在同一个容器里，配置、帧、识别结果和诊断都靠 **App Group** 传递；API key 和配置还有一条 **钥匙串** 通道。重签（尤其是用全能签这类工具）时如果只保留了主 App 的权限，或者两个 target 的 group 不一致，App 看起来能启动，但屏幕识别会读不到配置、扩展写了帧主 App 也取不到。

## 两份 entitlements 都必须同时包含这两项

| 文件 | target | 必须包含 |
| --- | --- | --- |
| `App/DSH.entitlements` | 主 App | App Group + keychain-access-group |
| `BroadcastExtension/Broadcast.entitlements` | 广播扩展 | App Group + keychain-access-group |

值必须完全一致：

```xml
<key>com.apple.security.application-groups</key>
<array>
    <string>group.com.dsh.qc</string>
</array>
<key>keychain-access-groups</key>
<array>
    <string>$(AppIdentifierPrefix)com.dsh.qc</string>
</array>
```

说明：

- `group.com.dsh.qc` 是代码里写死的 `WatchShared.suiteName`，不要改名，也不要只给其中一个 target。
- `$(AppIdentifierPrefix)` 由签名过程展开成 `TEAMID.`。如果重签工具不认这个变量，就直接填 `你的TeamID.com.dsh.qc`（例如 `ABCDE12345.com.dsh.qc`），**不要**填成 `group.com.dsh.qc`。
- 扩展和主 App 的 bundle id 保持 `com.dsh.qc.broadcast` / `com.dsh.qc`；改了 bundle id 后钥匙串默认组和 App Group 都可能对不上。

## 全能签操作提示

1. 先用 XcodeGen 生成工程并打出未签名 IPA（工程里 `CODE_SIGNING_ALLOWED: "NO"`，不要为出包临时改成自动签名）。
2. 把 IPA 导入全能签，选好证书和描述文件；主 App 与 `.appex` 要分别匹配各自的 bundle id 和描述文件。
3. 打开「自定义 entitlements / 权限注入」，**两个 target 都**加上上面的两项：
   - App Groups：填 `group.com.dsh.qc`；
   - Keychain Groups：填 `TEAMID.com.dsh.qc`（或保留 `$(AppIdentifierPrefix)com.dsh.qc` 让工具展开）。
4. 确认使用的描述文件本身带 App Groups 能力。描述文件里没有这个 group 时，签名可能成功，但 `FileManager.containerURL(forSecurityApplicationGroupIdentifier:)` 仍然返回 nil。
5. 不要动扩展的 `NSExtension` 配置，也不要只重签主 App —— 扩展是独立 target，必须单独注入权限。
6. 安装后按下一节验证，不要只看「能启动」。

## 装完怎么验证

1. 打开 App → 设置 → 屏幕识别，看诊断卡：
   - `App Group 自检=ok`，容器路径不是 `nil`；
   - 帧目录显示 `App Group …`，不是 `本进程 Documents …`。
2. 填 API key，点「保存设置」。保存成功即开始 App 侧轮询。
3. 从控制中心启动 DSH 广播：
   - 扩展通知里「配置来源」应为 `App Group` 或 `钥匙串`，不应是「内置默认」；
   - 回到 App，帧数开始增长，识别结果出现在「屏幕识别信息」分组里。
4. 停止：App 里点「停止识别」只停轮询和 loopback 服务；扩展还在广播时，仍要从控制中心红条停掉。

## 常见现象对照

| 现象 | 多半是 |
| --- | --- |
| 自检 `no-suite`、路径 `nil` | 当前 target 没有 App Group 权限 |
| 自检 `mismatch` | App Group 只给了一个 target，或两边的 group 名不一致 |
| 帧目录显示「本进程 Documents」 | App Group 不可用，扩展退回了自己的容器，主 App 读不到帧 |
| 配置来源「内置默认」且没有 key | 钥匙串组和 App Group 都没读到 |
| 扩展启动后立刻弹「没有 API key」并结束（错误码 401） | 配置里确实没有 key：回 App 保存一次再启动 |

最后一条是预期行为：现在缺 key 会明确报错并结束广播，不再让红条空跑。

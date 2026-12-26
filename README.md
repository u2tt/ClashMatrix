# ClashMatrix

**节点 × 网站 二维延迟矩阵测试工具**（macOS 14+，SwiftUI）

自动识别本机 Clash Verge Rev 的订阅与节点，对每个节点的每个目标网站逐一测延迟，用热力图矩阵展示结果。

![截图](docs/screenshot.png)

## 功能

- **自动识别订阅**：读取 Clash Verge Rev 的 `profiles.yaml` 与 `profiles/*.yaml`，列出全部 remote / local 订阅及其节点；也支持粘贴订阅链接拉取、选择本地 YAML 文件导入。
- **连接 mihomo 控制器**（自动尝试）：
  - Unix Socket：Clash Verge Rev 服务模式（`/var/run/clash-verge-service/users/<uid>/verge-mihomo.sock`）
  - TCP：`127.0.0.1:9097`（在 Verge 设置里开启 External Controller 时）
  - 选择的订阅不是 Verge 当前配置时，点「开始测试」会自动使用内置核心；也可手动点「启动内置核心测试」。内置核心使用 Clash Verge 自带的 `verge-mihomo` 与所选订阅临时启动（空闲端口、仅监听 `127.0.0.1`，不接管系统代理、不写回 Verge 配置，停止或退出应用时自动清理临时目录）。
- **二维延迟矩阵**：行 = 节点，列 = 目标网站；逐格调用 mihomo `GET /proxies/{节点名}/delay` 测延迟。
- **站点预设**（参考 [ipure.dev/link](https://ipure.dev/link)）：默认精选 / 按国家（中国、日本、美国、全球）/ 全部 36 站；可用「+ 网站」添加自定义网站，右键列头删除。
- **热力图着色**：绿 <100 ms、黄 <250 ms、橙 <500 ms、红更高、失败浅红；行尾显示平均延迟。
- **排序与筛选**：点击任意列头（含「平均」）按该列延迟升序 / 降序 / 取消排序；顶部开关按平均延迟排序；搜索框筛选节点。
- **列宽可拖动**：像文件管理器一样拖动节点列右侧分隔条调整列宽，双击恢复默认。
- **设置**：并发 4 / 8 / 10 / 16 / 32 / 64、单次超时 3 / 5 / 8 秒、外观（日 / 夜 / 跟随系统）、控制器地址与 Secret。
- **导出 CSV**，快捷键 `⌘R` 开始测试、`⌘.` 停止测试。
- **界面不卡顿**：结果按格粒度刷新（每格独立订阅状态），测试中滚动、拖动列宽依然流畅。
- **隐私**：订阅链接由本机拉取；测速请求由本机 mihomo 发往目标网站；订阅与节点数据不会上传到 ClashMatrix 服务（应用无服务端、无遥测）；订阅链接不写入日志，控制器 Secret 只从本机 Verge 配置读取，不落盘。

## 安装

从 [Releases](../../releases/latest) 下载 `ClashMatrix-1.0.1.dmg`，打开后把 `ClashMatrix.app` 拖进「应用程序」。

> 应用使用临时签名（ad-hoc），未经 Apple 公证。首次打开若提示「无法验证开发者」：
> 右键点击应用 → 打开；或在终端执行：
>
> ```bash
> xattr -dr com.apple.quarantine /Applications/ClashMatrix.app
> ```

系统要求：macOS 14 Sonoma 或更新；通用二进制（Apple Silicon / Intel）。

## 使用

1. 启动后左栏自动列出 Clash Verge Rev 中的订阅，默认选中 Verge 当前启用的配置。
2. 左下角状态灯变绿表示已连上 mihomo 控制器（Unix Socket / TCP）；连不上就点「启动内置核心测试」。
3. 用工具栏「站点预设」选择测试列，或「+ 网站」添加自定义网站。
4. 点「开始测试」（`⌘R`），结果随完成逐格回填；测试中可随时停止（`⌘.`）。
5. 点击列头排序、拖动列边界调整节点列宽、搜索框筛选节点、「导出 CSV」导出当前矩阵结果。

## 从源码构建

需要 macOS 14+、Xcode 15+ 与 [XcodeGen](https://github.com/yonaskolb/XcodeGen)：

```bash
xcodegen generate
xcodebuild -project ClashMatrix.xcodeproj -scheme ClashMatrix \
  -configuration Release -derivedDataPath ./.build build
open ./.build/Build/Products/Release/ClashMatrix.app
```

打包 DMG 与 zip（产物在 `dist/`）：

```bash
./scripts/package.sh
```

## 工作原理

- 延迟测试直接调用 mihomo 控制接口
  `GET /proxies/{节点名}/delay?url={目标}&timeout={毫秒}`；每个站点测试其 `/favicon.ico` 等轻量资源，避免整页下载。
- 应用按设定并发（默认 8）同时发起请求，每格完成即刷新对应单元格。
- 节点列表自动过滤策略组（Selector / URLTest 等）、`DIRECT` / `REJECT` 等内置项，以及「剩余流量」「套餐到期」这类信息节点。

## 已知限制

- 结果是「经该节点向目标发一次 HTTP 请求」的往返延迟（mihomo delay 接口返回值），不是下载速度或带宽；不同目标命中的边缘节点不同，结果适合横向比较。
- 每节点每站各发一次独立请求，比浏览器直连测速慢属于预期。
- 实时连接的 Verge 核心只加载当前启用配置的节点：选择其它订阅并开始测试时，应用会自动改用内置核心；切回 Verge 当前订阅后会重新连接 Verge 核心。
- 类似 ipure 的逐节点 IP 纯净度评分（解锁 / 风控 / 原生 IP 等）尚未实现。
- 订阅文件解析是针对 Clash YAML 子集的轻量实现（`proxies` / `proxy-groups` 段），不是完整 YAML 引擎；`proxy-providers` 类远程节点集需要核心在线时同步，离线导入的文件取不到其中节点。
- 测试会在短时间内向目标网站发出较多请求，请合理设置并发与超时。

## 致谢

- 站点列表与思路参考 [ipure.dev/link](https://ipure.dev/link)
- 延迟测试依赖 [mihomo (Clash Meta)](https://github.com/MetaCubeX/mihomo) 的 controller API
- 订阅来源为 [Clash Verge Rev](https://github.com/clash-verge-rev/clash-verge-rev)

## License

[MIT](LICENSE)

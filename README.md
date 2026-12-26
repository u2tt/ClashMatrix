<p align="center">
  <a href="https://github.com/u2tt/ClashMatrix/releases/latest">
    <img width="128" alt="ClashMatrix 应用图标" src="Resources/AppIcon.svg" />
  </a>
</p>

<h1 align="center">ClashMatrix</h1>

<p align="center"><strong>把代理节点和目标网站放进一张延迟热力图，快速比较哪条线路更合适。</strong></p>

<p align="center">
  <a href="https://github.com/u2tt/ClashMatrix/releases/latest">
    <img alt="下载最新版本" src="https://img.shields.io/badge/%E4%B8%8B%E8%BD%BD-%E6%9C%80%E6%96%B0%E7%89%88%E6%9C%AC-2ea44f?style=for-the-badge&logo=apple&logoColor=white" />
  </a>
</p>

<p align="center">
  <a href="https://github.com/u2tt/ClashMatrix/actions/workflows/release.yml"><img alt="GitHub Actions 云端发布已启用" src="https://img.shields.io/badge/%E4%BA%91%E7%AB%AF%E5%8F%91%E5%B8%83-%E5%B7%B2%E5%90%AF%E7%94%A8-2ea44f?logo=githubactions&logoColor=white" /></a>
  <a href="LICENSE"><img alt="MIT License" src="https://img.shields.io/github/license/u2tt/ClashMatrix" /></a>
  <a href="https://github.com/u2tt/ClashMatrix/releases/latest"><img alt="最新版本" src="https://img.shields.io/github/v/release/u2tt/ClashMatrix" /></a>
  <a href="https://github.com/u2tt/ClashMatrix/releases"><img alt="累计下载量" src="https://img.shields.io/github/downloads/u2tt/ClashMatrix/total" /></a>
  <a href="https://github.com/u2tt/ClashMatrix/stargazers"><img alt="GitHub Stars" src="https://img.shields.io/github/stars/u2tt/ClashMatrix?style=flat" /></a>
  <img alt="Swift 5" src="https://img.shields.io/badge/Swift-5.0-F05138?logo=swift&logoColor=white" />
  <img alt="macOS 14 或更新版本" src="https://img.shields.io/badge/macOS-14%2B-6e7681?logo=apple&logoColor=white" />
</p>

<p align="center"><sub>徽章依次显示云端发布已启用、许可证、最新版本、下载量、Stars、Swift 版本与最低 macOS 版本。</sub></p>

---

## 界面预览

<p align="center">
  <img src="docs/screenshot.png" alt="ClashMatrix 节点与网站延迟矩阵界面" width="100%" />
</p>

<p align="center"><sub>每行是一个代理节点，每列是一个目标网站；单元格颜色表示延迟区间，浅红色表示测试失败。</sub></p>

## ClashMatrix 是什么

ClashMatrix 是一款适用于 macOS 的代理线路延迟对比工具。它读取 Clash Verge Rev 的订阅与节点，逐一测试节点到目标网站的响应延迟，并把结果汇总成二维矩阵。

无需逐个切换节点，也不用打开浏览器挨个测速；同一组网站上的线路表现可以并排查看、排序和导出。

## 功能

- **节点 × 网站矩阵** — 每个单元格显示对应节点访问目标网站的延迟或失败状态。
- **自动发现订阅** — 读取 Clash Verge Rev 的配置，也可粘贴订阅链接或导入本地 YAML 文件。
- **内置核心测试** — 测试非当前订阅时自动使用 Clash Verge Rev 自带的 `verge-mihomo`；也可手动启动。
- **站点预设与自定义** — 按默认精选、中国、日本、美国、全球或全部站点测试，也能添加自定义网站。
- **排序和筛选** — 按任意网站或平均延迟排序，并搜索节点名称。
- **可调测试参数** — 并发数 4 / 8 / 10 / 16 / 32 / 64、单次超时 3 / 5 / 8 秒，以及主题和控制器地址。
- **导出结果** — 将当前矩阵导出为 CSV。
- **键盘操作** — `⌘R` 开始测试，`⌘.` 停止测试，`⌘,` 打开设置。

## 隐私

测速在你的 Mac 上发起，ClashMatrix 没有自己的服务端，也不包含遥测：

- 订阅链接由本机直接拉取；测速请求由本机 mihomo 经所选节点发往目标网站。
- 订阅和节点数据不会上传到 ClashMatrix 服务。
- 订阅链接不会写入日志。
- Clash Verge Rev 控制器的 Secret 默认从本机配置读取，也可在设置中手动修改；应用不会将其持久保存。
- 内置核心使用独立的本地 Secret，写入临时配置；停止核心或退出应用时会清理临时目录。
- 内置核心使用空闲端口，只监听 `127.0.0.1`，不接管系统代理或写回 Clash Verge Rev 配置。

## 安装

**系统要求：macOS 14 Sonoma 或更新版本。** 下载包为 Universal，可运行于 Apple Silicon 和 Intel Mac。

<p align="center">
  <a href="https://github.com/u2tt/ClashMatrix/releases/latest">
    <img alt="前往 GitHub Releases 下载 ClashMatrix" src="https://img.shields.io/badge/GitHub-Releases-181717?style=for-the-badge&logo=github&logoColor=white" />
  </a>
</p>

下载 DMG 后打开，将 `ClashMatrix.app` 拖到「应用程序」。也可在 [Releases](https://github.com/u2tt/ClashMatrix/releases) 下载 Universal ZIP 和 SHA-256 校验文件。

> 目前的应用包使用 ad-hoc 临时签名，未经 Apple 公证。首次打开若提示无法验证开发者，可在 Finder 中右键应用并选择「打开」。
>
> 云端发布只会处理与应用版本号一致、且指向 `main` 历史中提交的 `v*` 标签。v1.0.1 是启用该 workflow 前的本地构建；后续符合条件的版本将由 GitHub Actions 构建并发布 DMG、Universal ZIP 和 SHA-256 校验文件。

## 使用

1. 启动应用，左栏会列出 Clash Verge Rev 中的订阅，并默认选中当前启用的配置。
2. 左下角状态灯变绿表示已连接 mihomo 控制器；若所选订阅不是当前配置，开始测试时会自动切换到内置核心。
3. 选择站点预设，或点「+ 网站」添加目标。
4. 点「开始测试」（`⌘R`）；结果会逐格回填。测试中可随时停止（`⌘.`）。
5. 点击列头排序、搜索节点、拖动列边界调整列宽，或导出当前结果为 CSV。

## 测试原理与限制

- 每个节点、每个站点各发起一次独立测试，调用 mihomo 控制接口 `GET /proxies/{节点名}/delay?url={目标}&timeout={毫秒}`，通常测试轻量资源而非整页。
- 显示的是经该节点访问目标资源的往返延迟，不是下载速度或带宽。不同站点可能命中不同边缘节点，适合在同一轮测试中横向比较。
- 节点数和站点数越多，请求总量越大；测试期间会在短时间内向目标网站发出较多请求，可降低并发或增加超时。
- 当前核心只加载所选订阅中的节点；测试其它订阅会使用内置核心，切回当前订阅后会重新连接 Verge 核心。
- 离线 YAML 解析只覆盖 Clash 配置中的 `proxies` 和 `proxy-groups` 子集，不是完整 YAML 引擎；`proxy-providers` 等远程节点集需要核心在线同步。
- 逐节点 IP 纯净度、解锁或风控评分不在当前功能范围内。

## 从源码构建

需要 macOS 14+ 和 Xcode 15+。项目文件已包含在仓库中；需要从 `project.yml` 重新生成时，再安装 [XcodeGen](https://github.com/yonaskolb/XcodeGen)。

```bash
# 可选：重新生成 Xcode 项目
xcodegen generate

# 构建并打开 Release 产品
xcodebuild -project ClashMatrix.xcodeproj -scheme ClashMatrix \
  -configuration Release -derivedDataPath ./.build build
open ./.build/Build/Products/Release/ClashMatrix.app
```

生成 Universal DMG、ZIP 和 SHA-256 校验文件：

```bash
./scripts/package.sh
```

## 致谢

- 延迟测试使用 [mihomo (Clash Meta)](https://github.com/MetaCubeX/mihomo) 的 controller API。
- 订阅和核心来源于 [Clash Verge Rev](https://github.com/clash-verge-rev/clash-verge-rev)。
- 站点列表与测试思路参考 [ipure.dev/link](https://ipure.dev/link)。

## 许可证

ClashMatrix 使用 [MIT License](LICENSE)。

<p align="center">
  <img src="packages/openremote_ui/assets/brand/mark.png" width="88" alt="OpenRemote 图标">
</p>

<h1 align="center">开源远控 · OpenRemote</h1>

<p align="center">
  随时随地控制你的电脑。局域网内直接配对，跨网络可以自建服务器。
</p>

<p align="center">
  <a href="https://github.com/pepedd864/open-remote-releases/releases/latest"><img src="https://img.shields.io/github/v/release/pepedd864/open-remote-releases?label=release" alt="最新版本"></a>
  <a href="https://github.com/pepedd864/open-remote/actions/workflows/ci.yml"><img src="https://github.com/pepedd864/open-remote/actions/workflows/ci.yml/badge.svg" alt="CI 状态"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0--only-blue" alt="许可证：GPL-3.0-only"></a>
</p>

<p align="center">
  <a href="README.md">English</a> · <strong>简体中文</strong>
</p>

<p align="center">
  <a href="https://github.com/pepedd864/open-remote-releases/releases/latest">下载</a> ·
  <a href="#快速开始">快速开始</a> ·
  <a href="#自建服务器">自建服务器</a> ·
  <a href="#从源码构建">从源码构建</a> ·
  <a href="#参与贡献">参与贡献</a>
</p>

<p align="center">QQ 交流群：<strong>1097100424</strong></p>

![电脑上的设备页，手机上显示同一批设备](assets/screenshots/zh/hero.webp)

OpenRemote 是一款开源远程桌面软件，支持 macOS、Windows、Linux、Android、iOS 和网页。同一网络内的两台设备可以直接配对连接，不需要账号，也不需要服务器。要在外面访问家里或公司的电脑，可以自己部署服务器。

> [!NOTE]
> OpenRemote 仍在积极开发，尚未发布 1.0。更新时请尽量让两端保持同一版本。界面支持中文和英文。

> [!WARNING]
> **安全提示：远程控制权限等于把电脑交给对方，请先读完再使用。**
>
> - **只从官方渠道下载。** 安装包只在 [open-remote-releases](https://github.com/pepedd864/open-remote-releases/releases/latest) 和官方国内镜像 [CNB](https://cnb.cool/openremote-app/open-remote-release/-/releases) 发布。不要安装群文件、网盘或他人转发的安装包，它们可能被植入后门。
> - **自建服务必须使用 HTTPS。** HTTP 会明文传输密码和登录凭证，同一网络里的人可能截获并控制你的设备。HTTP 只用于本机调试，不要为了省事改掉客户端的限制。
> - **不要使用陌生人提供的服务器。** 服务器管理员能看到账号、设备和连接记录，恶意服务器还可能冒充你的设备。
> - **不要让陌生人远程控制。** 自称客服、警察或银行人员，要求你安装软件、提供验证码或确认配对的，都可能是诈骗。
> - **只配对自己信任的设备。** 配对后对方可以直接控制桌面、读写文件和使用终端。设备丢失或转让后，请立即取消配对并移出账号。
> - **保管好服务器。** 使用强密码并开启两步验证，不要公开 `.env` 和密钥，及时更新服务端和客户端。
> - **只控制你有权使用的设备。** 未经同意控制或监视他人设备可能违法。

> [!WARNING]
> **Security notice: remote access gives the other side control of your computer. Read this before you start.**
>
> - **Download only from the official source.** Installers are published only at [open-remote-releases](https://github.com/pepedd864/open-remote-releases/releases/latest) and on our official [CNB mirror](https://cnb.cool/openremote-app/open-remote-release/-/releases). Do not install copies from chat groups, file-sharing sites or other people. They may contain a backdoor.
> - **Always use HTTPS when self-hosting.** HTTP sends passwords and sign-in tokens in plain text. Anyone on the same network may capture them and take over your devices. Use HTTP only for local testing, and do not patch out the client's restriction.
> - **Do not use a stranger's server.** Its administrator can see your account, devices and connection records. A malicious server may also impersonate your devices.
> - **Never let a stranger control your device.** Anyone claiming to be support, the police or your bank who asks you to install software, share a code or approve a pairing may be a scammer.
> - **Pair only with devices you trust.** A paired device can control the desktop, read and write files, and use the terminal. If a device is lost or given away, unpair it and remove it from your account immediately.
> - **Protect your server.** Use strong passwords and two-factor authentication, keep `.env` and secrets private, and keep the server and clients up to date.
> - **Control only devices you are authorized to use.** Accessing or monitoring someone else's device without consent may be illegal.

## 功能

**远程桌面**

- 原生屏幕采集和硬件编解码，按两端的支持情况协商使用 H.264、H.265 或 AV1，也可以自己选择编码和解码方式。
- 画面可以适应窗口，也可以按原始大小显示。手动选择分辨率后，网络变慢时不会自动降低分辨率。
- 连接中断时保留最后的画面，恢复后继续。
- 网络允许时优先直连，无法直连时自动改走你的中继服务器。连接失败时会说明原因。
- 支持多显示器，可以把单个远程应用放进独立窗口，还能为没接显示器的电脑创建虚拟屏。
- 支持系统声音、剪贴板同步和远程麦克风。

**不只是远程桌面**

- 在设备之间传输文件。
- 远程终端，断开后会话继续运行。
- 端口映射，访问远程电脑上的服务。
- 远程协助，凭设备 ID 和验证码连接。
- 把另一台设备用作无线副屏。

**适合手机和平板**

- 可选屏幕触控或鼠标指针，带虚拟鼠标和键盘。
- 自定义键位布局，内置 WASD 游戏方案。
- 手机连接手柄后可以控制 Windows 电脑，测试页会显示每个按键和摇杆的状态。
- 支持外接键盘和鼠标。

**由你掌控**

- 局域网已配对设备和同账号已验证的绑定设备可免确认连接。远程协助仍需本机确认。
- 远控时隐藏被控端画面，结束后自动锁屏。
- Windows 安装系统助手后，可以远程操作锁屏、登录界面和管理员权限弹窗。
- 账号、信令和中继都可以自建，并提供网页管理后台。

实际可用的功能取决于两端的平台，见[平台支持](#平台支持)。

## 界面截图

<table>
  <tr>
    <td width="50%"><img src="assets/screenshots/zh/desktop-session.webp" alt="macOS 上的远控会话，控制中心已打开"></td>
    <td width="50%"><img src="assets/screenshots/zh/desktop-files.webp" alt="在两台电脑之间传输文件"></td>
  </tr>
  <tr>
    <td align="center">远控会话</td>
    <td align="center">文件传输</td>
  </tr>
  <tr>
    <td width="50%"><img src="assets/screenshots/zh/desktop-lan-pairing.webp" alt="与局域网内的附近设备配对"></td>
    <td width="50%"><img src="assets/screenshots/zh/desktop-assistance.webp" alt="使用设备 ID 和验证码进行远程协助"></td>
  </tr>
  <tr>
    <td align="center">局域网配对</td>
    <td align="center">远程协助</td>
  </tr>
</table>

<table>
  <tr>
    <td width="25%"><img src="assets/screenshots/zh/phone-devices.webp" alt="手机上的设备列表"></td>
    <td width="25%"><img src="assets/screenshots/zh/phone-session-menu.webp" alt="手机上的会话操作面板"></td>
    <td width="25%"><img src="assets/screenshots/zh/phone-key-editor.webp" alt="手机上的键位编辑器"></td>
    <td width="25%"><img src="assets/screenshots/zh/phone-gamepad.webp" alt="手机上的手柄测试页"></td>
  </tr>
  <tr>
    <td align="center">设备列表</td>
    <td align="center">会话操作</td>
    <td align="center">键位编辑</td>
    <td align="center">手柄测试</td>
  </tr>
</table>

![手机横屏远控中的 WASD 游戏键位](assets/screenshots/zh/phone-game-keys.webp)

<sub>桌面截图来自 macOS 应用，手机截图来自 iOS 模拟器中运行的完整应用。设备名、验证码和文件均为示例，远控画面来自应用内置的离线演示。</sub>

## 平台支持

| 平台 | 控制其他设备 | 被控 | 安装包 |
| --- | :---: | :---: | --- |
| macOS 12 或以上 | ✅ | ✅ | Apple 芯片 `.dmg` 或 `.zip` |
| Windows | ✅ | ✅ | x64 安装程序或免安装 `.zip` |
| Linux | ✅ | ✅ 仅 X11 | x64 `.deb` |
| Android 7.0 或以上 | ✅ | — | APK |
| iOS / iPadOS 15 或以上 | ✅ | — | 未签名 IPA，需自行签名 |
| 网页 | ✅ | — | 由自建服务器提供 |

手柄功能支持从 Android、iPhone 和 iPad 控制 Windows。电脑需要手柄驱动，应用会提示安装。

Linux 是最新加入的桌面平台，测试少于 macOS 和 Windows。

## 快速开始

### 安装

从 [Releases](https://github.com/pepedd864/open-remote-releases/releases/latest) 下载对应平台的安装包。应用内更新会自动选择可用的下载源。

国内访问 GitHub 较慢时，可以从官方 [CNB 镜像](https://cnb.cool/openremote-app/open-remote-release/-/releases) 直接下载最新版：[Windows 安装程序](https://cnb.cool/openremote-app/open-remote-release/-/releases/latest/download/open-remote-windows-x64-setup.exe) · [macOS DMG](https://cnb.cool/openremote-app/open-remote-release/-/releases/latest/download/open-remote-macos-arm64.dmg) · [Linux deb](https://cnb.cool/openremote-app/open-remote-release/-/releases/latest/download/open-remote-linux-x64.deb) · [Android APK](https://cnb.cool/openremote-app/open-remote-release/-/releases/latest/download/open-remote-android.apk)

macOS 也可以用 Homebrew 安装：

```sh
brew tap pepedd864/open-remote https://github.com/pepedd864/open-remote-releases.git
brew install --cask open-remote
```

Windows 安装程序需要管理员确认，默认安装系统助手，不需要时可以取消勾选。

### 在局域网内连接

不需要账号或服务器。

1. 在两台设备上打开 OpenRemote，允许访问本地网络。
2. 选择**局域网配对**，再选中要控制的电脑。Linux 端或列表里没有这台电脑时，请手动输入它的地址。
3. 核对两端显示的六位数字，一致后分别确认。
4. 在被控电脑上，按系统提示授予屏幕录制和输入权限。

配对即授权。已配对设备无需再次确认即可访问桌面、文件和终端，退出账号后仍有效。请只与信任的设备配对。要撤销授权，请在设备信息底部取消局域网配对。关闭发现不会撤销已有授权。

### 通过组网连接

两台设备加入同一个组网后，可以直接配对，不需要 OpenRemote 账号或服务器。

1. 在被控电脑上打开**局域网配对 → 本机配对码与地址**，切换到组网地址。
2. 在另一台设备上选择**输入被控端地址**，填写该地址和端口，或用手机扫码。
3. 核对六位数字，在两端分别确认。

组网不转发设备发现，所以电脑不会出现在附近的设备里。配对后它会留在设备列表中，应用会自动选择可用的地址。

公网地址配对默认关闭，开关在被控电脑的**设置 → 安全**中。开启后，互联网上的设备可能访问到配对端口，请只在需要时开启。

### 跨网络连接

先[部署服务器](#自建服务器)，然后在每台设备的 OpenRemote 里填写服务器地址，登录同一个账号。你的电脑会出现在设备列表中。

发布的安装包已预填一个服务器地址。该服务器只提供登录和信令，不提供中继，两台设备能够直连时才能使用。需要中继或希望自己掌握数据时，请自建服务器。

## 自建服务器

服务器负责账号、设备列表和信令。TURN 中继单独运行，只在无法直连时转发流量。

只允许直连时，在 `.env` 设置 `DISABLE_RELAY=true` 或使用 `-disable-relay`。这是启动级硬开关：服务器不再签发 TURN 凭证，STUN 照常使用，无法直连时客户端会提示服务器没有开启中转；此选项不能和 `-relay-only` 同时使用。

已配置 TURN 且未开启 `-disable-relay` 时，管理员可在 `/admin` →「配置」→「中继策略」在线切换范围（保存在 `relay-policy.json`，重启保留并写入审计日志）：**全员可用**（默认，优先直连、打不通走中继）、**仅白名单可用**（仅名单内账号可走中继，其余账号和无账号连接只走直连）、**除黑名单外可用**（名单内账号禁中继，远程协助任一方命中即禁用）、**全员禁用**（不重启即可临时关闭中继）。删除账号时自动移出名单。

你需要一台装有 Docker 的 Linux 主机、一个公网 IPv4 地址，以及两个指向该地址的域名，分别用于服务器和中继。

```sh
git clone https://github.com/pepedd864/open-remote.git
cd open-remote/deploy
cp .env.example .env

docker build -t open-remote ..
# 将下一条命令运行两次，为两个密钥分别生成不同的值
docker run --rm open-remote generate-secret
```

编辑 `.env`，填写域名、公网 IP、两个密钥，以及用来发送账号验证邮件的 SMTP 配置。然后启动服务：

```sh
docker compose up -d --build
```

在防火墙中放行以下端口：

| 端口 | 协议 | 用途 |
| --- | --- | --- |
| 80、443 | TCP | HTTPS 和证书 |
| 3478 | TCP 和 UDP | STUN / TURN |
| 49160–49259 | UDP | 中继流量 |

管理后台地址为 `https://<你的域名>/admin`。请在 `OPENREMOTE_ADMIN_EMAILS` 中填写管理员邮箱。管理员需要先在应用里开启两步验证。

从旧版服务器升级时请注意：配置项现在统一使用 `OPENREMOTE_` 前缀，旧名称不再生效。请对照 [`.env.example`](deploy/.env.example) 改名，保留原值。

服务器默认最多注册 1024 个账号，同时保持 1024 条长连接，可在 `.env` 中用 `MAX_ACCOUNTS` 和 `MAX_CONNECTIONS` 调整。单个账号或单个公网 IP 最多占用连接总数的四分之一。

服务器会记录登录和连接的来源 IP，审计记录默认保留 90 天。如果你为其他人提供服务，请事先告知。

账号设备的壁纸缩略图上传默认关闭。管理员在告知用户并取得授权后，可在 `/admin` →「配置」中开启。关闭后，服务器忽略新上传，已有缩略图仍可读取或删除。客户端只有在服务器明确允许时才会为账号上传读取壁纸。局域网配对设备之间的缩略图共享独立于此设置。

### 可选的网页客户端

默认部署后，网站首页显示服务状态，`/admin` 管理后台可独立使用。要让用户在浏览器中远控，先在已安装 Flutter 的机器上，从仓库根目录构建网页客户端。

```sh
(cd apps/openremote && flutter pub get --enforce-lockfile)
./scripts/build-web.sh
test -s .build/web/index.html
```

如果在其他机器上构建，请把 `.build/web/` 的内容复制到 Docker 主机上仓库的同一目录。在 [deploy/compose.yaml](deploy/compose.yaml) 中，分别向 `signal` 的 `command` 和 `volumes` 添加标有 `+` 的两行。保留原有参数和账号数据卷，勿复制差异标记。

```diff
       - -account-dir=/var/lib/open-remote/accounts
+      - -flutter-web-dir=/srv/openremote/web
       - -relay-video-kbps=${RELAY_VIDEO_KBPS:-0}
@@
     volumes:
       - account_data:/var/lib/open-remote
+      - ../.build/web:/srv/openremote/web:ro
     restart: unless-stopped
```

```sh
cd deploy
docker compose config --quiet
docker compose up -d --build
```

打开 `https://<你的域名>/`，确认出现客户端界面。网页端会自动使用当前服务器。若服务启动失败，请检查宿主机的 `.build/web/index.html` 是否已挂载到容器内的 `/srv/openremote/web/index.html` 并可读取。

## 安全

- 画面和数据通过 WebRTC 传输，两台设备之间使用 DTLS 和 SRTP 加密。中继只转发加密后的数据包。
- 使用账号连接时，两台设备通过信令服务器建立信任。请只使用你信任的人运行的服务器。
- 升级后保留已有配对和账号绑定，原逐次确认开关不再生效。请检查两份列表，分别撤销不再信任的设备。账号免确认需要同时升级服务端和被控端。

如果怀疑存在安全漏洞，请按 [SECURITY.md](SECURITY.md) 的说明私下报告。

## 命令行

桌面应用自带 `open-remote` 命令。macOS 和 Windows 请先在「设置 → 通用 → 命令行工具」中启用，再打开新终端。安装 Linux 桌面包后可直接使用 `/opt/openremote/open-remote`。

```sh
open-remote ctl devices
open-remote ctl connect "Mac mini"
open-remote ctl screenshot -o screen.png
open-remote ctl disconnect
```

运行 `open-remote ctl -h` 查看全部命令。使用时应用需要处于运行状态。

## 工作原理

```mermaid
flowchart LR
  V[主控设备] <-->|信令| S[你的服务器]
  S <-->|信令| H[被控电脑]
  V <==>|WebRTC 直连| H
  V <-.->|无法直连时| R[TURN 中继]
  R <-.-> H
```

在局域网内，已配对的设备直接交换信令，不经过服务器和中继。

客户端使用 Flutter 编写，屏幕采集、编码、渲染和输入由 Swift、C++ 和 Kotlin 原生代码实现。传输层和服务端使用 Go，基于 [Pion WebRTC](https://github.com/pion/webrtc)。

| 路径 | 内容 |
| --- | --- |
| [`apps/openremote`](apps/openremote) | 各平台客户端 |
| [`packages/openremote_native`](packages/openremote_native) | 原生采集、编解码、渲染和输入 |
| [`packages/openremote_ui`](packages/openremote_ui) | 设计系统和共用组件 |
| [`packages/openremote_client`](packages/openremote_client) | 服务端 API 的 Dart 客户端 |
| [`cmd`](cmd)、[`internal`](internal) | Go 服务端、中继、传输和命令行 |
| [`deploy`](deploy) | Docker Compose 和 Linux 服务示例 |

## 从源码构建

请先安装 [Go](https://go.dev/dl/)（版本见 [`go.mod`](go.mod)）、[Flutter](https://docs.flutter.dev/get-started/install)（Dart 版本见 [`pubspec.yaml`](apps/openremote/pubspec.yaml)）和对应平台的原生工具链。

启动本地服务器，地址为 `http://127.0.0.1:8080`：

```sh
go run ./cmd/open-remote signal -account-dir .build/accounts
```

以 macOS 为例，在另一个终端中从仓库根目录运行客户端。

```sh
cd apps/openremote
flutter pub get --enforce-lockfile
flutter run -d macos
```

**Windows x64** 的远控会话依赖独立的 Go 传输程序。在 Windows 上先从仓库根目录运行 `go build -o .build/open-remote-windows.exe ./cmd/open-remote`，再进入 `apps/openremote` 运行 `flutter run -d windows`。

Windows 和 Linux 的 FFmpeg SDK、移动端核心库、网页构建和测试环境详见[分平台构建指南](docs/BUILD.zh-CN.md)。准备好依赖后，在仓库根目录运行 `go test ./...` 和 `./scripts/test-packages.sh`，再到 `apps/openremote` 运行 `flutter test --no-pub`。

## 参与贡献

欢迎报告问题、提出建议和提交 PR。开始前请阅读 [CONTRIBUTING.md](CONTRIBUTING.md)。改动较大时，请先开 Issue 讨论方案。

可以从应用菜单或手机「我的」页的「帮助与反馈」提交 Issue。报告问题时，请写明两端的应用版本和操作系统，并去掉截图和日志里的设备 ID、验证码和私人内容。

## 许可证

OpenRemote 的原创部分采用 [GNU 通用公共许可证第 3 版](LICENSE)（GPL-3.0-only），允许个人和商业使用、修改及分发。此前按其他许可取得的版本仍适用当时的条款。

分发时请保留版权和 [NOTICE](NOTICE) 中的作者署名。分发修改版时，请标明修改及日期，并按 GPLv3 许可整个受覆盖作品。分发二进制文件时，须按第 6 条提供与实际构建匹配的完整对应源码。仅通过网络与用户交互、未向用户传送程序副本时，不会仅因此触发源码提供义务。向浏览器发送的客户端代码需单独判断。详见[再分发检查清单](docs/open-source-release.md)。

应用使用系统字体。网页端包含精简后的 Noto Sans SC，终端包含 JetBrains Mono，均采用 OFL-1.1 许可。第三方组件沿用各自的许可证，见 [THIRD_PARTY.md](THIRD_PARTY.md)。

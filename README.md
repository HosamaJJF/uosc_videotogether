# uosc_videotogether

[![Release](https://img.shields.io/github/v/release/HosamaJJF/uosc_videotogether)](https://github.com/HosamaJJF/uosc_videotogether/releases/latest)
[![CI](https://github.com/HosamaJJF/uosc_videotogether/actions/workflows/ci.yml/badge.svg)](https://github.com/HosamaJJF/uosc_videotogether/actions/workflows/ci.yml)
[![License](https://img.shields.io/github/license/HosamaJJF/uosc_videotogether)](LICENSE)

这是 [VideoTogether/VideoTogether](https://github.com/VideoTogether/VideoTogether) 的
**mpv 移植版**，为搭配 [tomasklaen/uosc](https://github.com/tomasklaen/uosc) 的
mpv 播放器提供创建房间、加入房间和多人播放进度同步功能。

项目由两部分组成：

- `scripts/uosc_videotogether/main.lua`：负责 mpv 播放状态、同步策略、uosc 菜单和 HUD；
- `uosc-videotogether-agent`：负责 WSS/TLS、VideoTogether 协议、心跳和断线重连。

项目不修改或 fork uosc。agent 只监听随机的 `127.0.0.1` 端口，并使用随机 Bearer
token 保护本地接口。

## 功能

- 创建并主持带密码或无密码房间；
- 加入 VideoTogether 房间；
- 同步播放、暂停、进度和播放速度；
- 上报成员媒体标识和缓冲状态；
- 服务端时间偏移计算及自动断线重连；
- 房间文字消息；
- uosc 原生风格菜单、控制栏按钮和成员数角标；
- HUD 显示连接阶段、成功结果和网络/服务端/协议错误；
- 支持 Windows x64、macOS Apple Silicon/Intel 和 Linux x64。

当前版本不会把本地媒体文件传给其他成员，也不会自动加载远端媒体。所有成员需要各自
准备可播放的媒体内容。URL/m3u8 交换、语音消息和完整的成员缓冲等待策略尚未实现。

## 前置要求

1. 安装 [mpv](https://mpv.io/)；
2. 安装 [uosc](https://github.com/tomasklaen/uosc#install)；
3. 下载与操作系统及 CPU 架构对应的
   [uosc_videotogether Release](https://github.com/HosamaJJF/uosc_videotogether/releases/latest)。

uosc 当前要求 mpv 0.33 或更高版本。uosc 可以使用其官方安装脚本安装，也可以手动将
`uosc.zip` 解压到 mpv 配置目录。

### 安装 uosc

Windows PowerShell：

```powershell
Set-ExecutionPolicy RemoteSigned -Scope CurrentUser
irm https://raw.githubusercontent.com/tomasklaen/uosc/HEAD/installers/windows.ps1 | iex
```

macOS / Linux：

```sh
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/tomasklaen/uosc/HEAD/installers/unix.sh)"
```

也可以按照 [uosc 官方手动安装说明](https://github.com/tomasklaen/uosc#manual)，将其
Release 中的 `uosc.zip` 解压到 mpv 配置目录，并把 `uosc.conf` 放入 `script-opts`。

## mpv 配置目录

安装包中的 `scripts` 和 `script-opts` 目录需要解压到 mpv 的**配置目录**，不是媒体目录。

| 平台 | 默认配置目录 |
| --- | --- |
| Windows | `%APPDATA%\mpv` |
| Windows 便携版 | `mpv.exe` 旁边的 `portable_config` |
| macOS | `~/.config/mpv` |
| Linux / BSD | `~/.config/mpv` |

如果播放器使用了 `MPV_HOME`、`--config-dir` 或第三方整合包自定义目录，请以该播放器实际
使用的配置目录为准。

安装完成后的关键目录结构如下：

```text
mpv-config/
├── scripts/
│   └── uosc_videotogether/
│       ├── main.lua
│       └── bin/
│           └── uosc-videotogether-agent-<platform>
└── script-opts/
    ├── uosc.conf
    └── uosc_videotogether.conf
```

## Windows 安装

支持 Windows x64。

1. 从 Release 下载 `uosc_videotogether-v1.0.1-windows-x64.zip`；
2. 将压缩包直接解压到 `%APPDATA%\mpv`；
3. 如果使用便携版 mpv，则改为解压到 `mpv.exe` 旁边的 `portable_config`；
4. 按下文说明把 `button:videotogether` 加入 uosc 控制栏；
5. 完全退出并重新启动 mpv。

Windows agent 当前未进行代码签名，SmartScreen 可能显示警告。请只使用本仓库 Release
提供的文件，并先对照 Release 中的 `SHA256SUMS` 校验文件。

## macOS 安装

根据 Mac 的处理器选择：

- Apple Silicon（M1/M2/M3/M4 等）：`uosc_videotogether-v1.0.1-macos-arm64.zip`
- Intel Mac：`uosc_videotogether-v1.0.1-macos-x64.zip`

下载后执行：

```sh
mkdir -p ~/.config/mpv
unzip uosc_videotogether-v1.0.1-macos-arm64.zip -d ~/.config/mpv
chmod +x ~/.config/mpv/scripts/uosc_videotogether/bin/uosc-videotogether-agent-darwin
```

Intel Mac 请把文件名中的 `macos-arm64` 换成 `macos-x64`。如果 macOS 阻止运行未签名
agent，请先核对 `SHA256SUMS`，然后仅对该文件移除下载隔离标记：

```sh
xattr -d com.apple.quarantine ~/.config/mpv/scripts/uosc_videotogether/bin/uosc-videotogether-agent-darwin
```

## Linux 安装

支持 Linux x64。下载 `uosc_videotogether-v1.0.1-linux-x64.tar.gz` 后执行：

```sh
mkdir -p ~/.config/mpv
tar -xzf uosc_videotogether-v1.0.1-linux-x64.tar.gz -C ~/.config/mpv
chmod +x ~/.config/mpv/scripts/uosc_videotogether/bin/uosc-videotogether-agent-linux
```

Flatpak、Snap 等沙箱版本的 mpv 可能使用不同配置目录，并可能限制外部 agent 进程启动；
请参考相应发行方式的 mpv 配置目录和沙箱权限说明。

## 将按钮加入 uosc

打开 `script-opts/uosc.conf`，找到 `controls=`，在希望出现的位置加入：

```text
button:videotogether
```

例如：

```ini
controls=menu,button:videotogether,gap,subtitles,audio,space,prev,items,next,fullscreen
```

请保留自己原有的其他控制项，只插入 `button:videotogether`。即使不添加按钮，也可以使用
默认快捷键 `Ctrl+Shift+v` 打开菜单。

## 使用方法

1. 所有参与者在各自的 mpv 中加载对应媒体；
2. 主持人点击 VideoTogether 按钮，选择“创建并主持房间”；
3. 其他成员选择“加入房间”，在同一菜单中依次输入相同房间名和密码；无密码房间在密码
   输入处留空并直接按 Enter；
4. HUD 显示“房间创建成功”或“加入房间成功”后开始同步。

本地媒体默认使用 `uosc-videotogether://<媒体标题>` 作为标识。为了避免两端文件名或
媒体标题不同，可以在双方的 `script-opts/uosc_videotogether.conf` 中设置相同的：

```ini
media_id=my-video-001
```

也可以在 mpv 控制台或 `input.conf` 中调用：

```text
script-message-to uosc_videotogether host 房间名 密码
script-message-to uosc_videotogether join 房间名 密码
script-message-to uosc_videotogether status
script-message-to uosc_videotogether chat 消息内容
script-message-to uosc_videotogether leave
```

## 配置

配置文件为 `script-opts/uosc_videotogether.conf`。

| 选项 | 默认值 | 说明 |
| --- | --- | --- |
| `server` | `https://vt.panghair.com:5000` | VideoTogether 同步服务器 |
| `language` | `zh-cn` | 协议语言 |
| `agent_path` | 空 | 自定义 agent 路径；空表示使用随插件附带的版本 |
| `media_id` | 空 | 固定媒体标识；空表示根据 URL 或媒体标题生成 |
| `menu_key` | `Ctrl+Shift+v` | 打开菜单快捷键；留空禁用 |
| `sync_interval` | `2` | 主持端状态上报间隔，单位为秒 |
| `seek_threshold` | `1` | 播放时触发进度纠正的秒数阈值 |
| `paused_seek_threshold` | `0.1` | 暂停时触发进度纠正的秒数阈值 |
| `show_chat` | `yes` | 是否在 HUD 显示房间消息 |
| `debug` | `no` | 是否输出调试日志 |

默认公共服务器属于第三方服务，可能变更或不可用。可以通过 `server` 指向兼容的自建
VideoTogether 服务。

## 从源码构建

需要 Go 1.23 或更高版本：

```sh
go test ./...
go build ./cmd/uosc-videotogether-agent
```

构建所有受支持平台并生成 Release 安装包：

```sh
./tools/build-all.sh
./tools/package-release.sh 1.0.1
```

开发安装脚本必须显式指定 mpv 配置目录：

```sh
./tools/install-dev.sh --config-dir /absolute/path/to/mpv-config
```

## 协议与许可证

协议字段参考 VideoTogether 仓库提交
[`3c61f12`](https://github.com/VideoTogether/VideoTogether/tree/3c61f12b84523abed497f690754487b5c21ec6d3)。

本项目使用 [MIT License](LICENSE)。WebSocket 客户端使用
[`gorilla/websocket`](https://github.com/gorilla/websocket)，其 BSD 2-Clause
许可证见 [`LICENSES/gorilla-websocket-BSD-2-Clause.txt`](LICENSES/gorilla-websocket-BSD-2-Clause.txt)。

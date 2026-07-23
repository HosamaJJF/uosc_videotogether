# Architecture

```text
uosc button + native uosc menus
mp.input fallback when uosc is unavailable
          |
          v
scripts/uosc_videotogether/main.lua
          |
          | short-lived `command` requests
          | one outstanding `events` long poll
          v
uosc-videotogether-agent serve (127.0.0.1 + bearer token)
          |
          | persistent WSS
          v
VideoTogether /ws
```

mpv 的 `subprocess` 命令只会在子进程退出后交付捕获的 stdout，也不能在进程运行期间继续
写入 stdin。因此 Lua 不直接持有 agent 的标准输入输出：

1. `serve` 保持 WebSocket 和本地事件队列；
2. `command` 向 `serve` 发送一次 JSON 命令后退出；
3. `events` 对本地 API 做一次最长 25 秒的长轮询，拿到事件后退出；
4. Lua 处理事件后立即启动下一次 `events`。

本地 runtime descriptor 包含 loopback 地址、进程 ID 和随机 token。它只用于当前 mpv
实例，mpv 退出时 Lua 调用 `shutdown`，agent 随后删除 descriptor。

## VideoTogether application messages

当前实现的消息：

| Method | Direction | Purpose |
| --- | --- | --- |
| `/room/update` | host → server | 创建房间并更新播放状态 |
| `/room/join` | member → server | 加入已有房间 |
| `/room/update_member` | member → server | 上报媒体标识和 loading 状态 |
| `replay_timestamp` | server → client | 估算服务端时钟偏移 |
| `send_txtmsg` | both | 房间文字消息 |

agent 保留最近一次 host update 或 member join 作为 reconnect bootstrap。网络中断后采用
1–30 秒指数退避，重新连接成功后自动恢复房间会话。

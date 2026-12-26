---
name: airremote
description: 打开 Codex Air Remote 设备面板，管理 ESP32-C6 开发板的蓝牙桥接、校时、备份和烧录。
---

在本地对话中使用 airremote 工具直接操作开发板。按用户要求选择以下工具。

- 查看连接和虚拟麦克风状态用 device_status，启动或停止桥接、打开蓝牙设置用 bridge_control。
- 同步时间和时区用 sync_clock，备份并校验 NVS 用 backup_nvs。
- 配置开发板 Wi-Fi 用 configure_wifi，仅传可选的 SSID。请用户在本机窗口输入密码，不要在对话中索取密码。保存配置不代表已连接 Wi-Fi。
- 用户明确要求烧录时调用 flash_firmware，并告知用户在本机确认。确认框取消、超时或校验失败时停止操作，不自动重试。
- 用户要求查看交互面板时调用 open_panel。不要用 device_action 代替上述工具。

不要另行启动命令行、改动电脑网络或读取备份中的凭据。

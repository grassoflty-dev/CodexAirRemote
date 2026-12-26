# Codex Air Remote 设备面板

适用于 Windows x64、已登录的 Codex 桌面版和 ESP32-C6-Touch-AMOLED-2.16。从 Windows 通知区域打开设备面板。语音通过 Codex 实时会话发送。当前 Windows 桌面端的实时语音接口需要 OpenAI API 密钥授权。仅登录 ChatGPT 时，可能无法启动该接口。发生此错误后，托盘面板和“检查 Air Remote 连接状态”会显示具体原因。

## 使用

1. 在 Codex 桌面版“插件”中添加 Git 插件源 `https://github.com/grassoflty-dev/CodexAirRemote.git`。选中 Air Remote，安装 Codex Air Remote。已打开本仓库时可直接使用项目插件源。
2. Codex 加载插件服务后，单击 Windows 通知区域的绿色 Air Remote 图标。若未看到图标，请展开隐藏图标。首次安装后仍未出现时，重新启动 Codex 桌面版。
3. 托盘自动启动桥接，关闭窗口会收起面板。通过面板可以启停桥接，右键托盘图标选择“退出 Air Remote”可关闭托盘和桥接。退出桌面版时托盘也会结束。
4. 使用蓝牙设置完成首次配对。连接 USB 后可扫描设备、校时和备份。固件更新需要再次确认，目标限于兼容布局的 C6 设备。
5. NVS 备份保存在本机 `%LOCALAPPDATA%\CodexAirRemote`，其中含设备配置及凭据。

## 在对话中操作

在启用插件的本地 Codex 对话中直接说出操作，或使用 Windows 托盘。对话和面板共享 USB 互斥锁，以及烧录的设备身份、备份和校验逻辑。

| 说法 | 工具 | 操作 |
| --- | --- | --- |
| 检查 Air Remote 的连接状态 | `device_status` | 查询 USB 端口、蓝牙桥接、内置固件和电脑时区 |
| 启动蓝牙桥接 | `bridge_control` | 启停桥接或打开 Windows 蓝牙设置 |
| 把开发板时间同步到北京时间 | `sync_clock` | 同步 UTC 时间及显示时区，UTC+8 对应 480 分钟 |
| 备份开发板 NVS | `backup_nvs` | 备份到本机并校验 |
| 给开发板配置 Wi-Fi | `configure_wifi` | 在本机窗口填写名称和密码，经 USB 保存 |
| 烧录内置固件 | `flash_firmware` | 确认设备后备份 NVS、检查分区表、更新应用并校验 |

Wi-Fi 密码只在本机窗口填写。开发板保存配网信息后，当前 Codex 固件仍通过蓝牙传输会话和录音。烧录时请在本机确认。用户取消或校验失败时停止操作。

## 维护者打包

在仓库根目录使用 ESP-IDF 5.5.5 构建，并运行以下命令。发布时保留完整插件目录及 `host/runtime`，并附上仓库的 `.agents/plugins/marketplace.json`。运行时目录由打包脚本生成并随 Git 仓库分发。安装时无需执行构建或打包脚本。

```powershell
idf.py -C firmware -DPROJECT_VER=1.3.0 build
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\plugins\codex-airremote\pack.ps1
```

打包脚本校验 [esptool 5.4.0 Windows x64](https://github.com/espressif/esptool/releases/tag/v5.4.0) 压缩包 SHA-256，复制固件、分区表和 `windows/host` 下的桥接与解码器。更新插件后请重新安装以刷新 Codex 的插件缓存。

## 内置文件

- 固件版本为 `1.3.0`，应用镜像写入 `0x200000`。分区表仅用于检查兼容性。
- `host/runtime/manifest.json` 记录每个运行文件的 SHA-256。Git 保留原始字节，确保跨电脑校验一致。
- 烧录工具采用乐鑫发布的 [Windows x64 esptool 5.4.0](https://github.com/espressif/esptool/releases/tag/v5.4.0)，[源码](https://github.com/espressif/esptool/tree/v5.4.0)和[许可证](host/runtime/LICENSE)可查阅。

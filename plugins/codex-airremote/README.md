# Codex Air Remote 设备面板

适用于 Windows x64、已登录的 Codex 桌面版和 ESP32-C6-Touch-AMOLED-2.16。从 Windows 通知区域打开设备面板。插件 1.5.13 使用桌面听写，无需 API 密钥。开发板使用固件 1.4.7 时可通过 ↑ ↓ 按钮滚动桌面会话正文。

## 使用

固件 1.4.7 和插件 1.5.13 支持会话列表分片压缩。仅当压缩能减少分片数时才使用。旧固件仍按原格式收取数据。

固件 1.4.7 和插件 1.5.13 配合使用。录音边采集边通过蓝牙传输，板上使用 16 帧 RAM 队列缓冲短时拥塞。会话列表单行变化时只回传该行，切页时停止旧请求。发送时显示上传录音、桌面语音输入和正在确认发送。若提示请查看电脑确认，先核对目标会话。

蓝牙桥接自动重连。辅助程序将最近 64 条连接与语音操作记录（时间、阶段、耗时和错误码）写入 `%LOCALAPPDATA%\CodexAirRemote\bridge-status.txt`。录音中断后请重新录音。固件 1.4.7 的录音诊断通过 BLE 发送，拔掉 USB 后仍可观察供电、系统和电池电压、信号强度、连接间隔、队列深度和重试次数。阶段 4 为开始，5 为发送，6 为取消。电压为采样值，0 表示无有效读数。错误位 1 表示拥塞，2 表示发送失败，4 表示内存不足。发送时如果结束帧仍在传输，桥接最多等待 1.5 秒，校验完整后才提交听写。

1. 在 Codex 桌面版“插件”中添加 Git 插件源 `https://github.com/grassoflty-dev/CodexAirRemote.git`。选中 Air Remote，安装 Codex Air Remote。已打开本仓库时可直接使用项目插件源。
2. Codex 加载插件服务后，单击 Windows 通知区域的绿色 Air Remote 图标。若未看到图标，请展开隐藏图标。首次安装后仍未出现时，重新启动 Codex 桌面版。
3. 托盘自动启动桥接，关闭窗口会收起面板。通过面板可以启停桥接，右键托盘图标选择“退出 Air Remote”可关闭托盘和桥接。退出桌面版时托盘也会结束。
4. 首次连接时打开电脑蓝牙，用 USB 数据线连接开发板，点击“连接开发板”。插件核对板端地址后发起配对，按 Windows 提示确认。已配对的开发板可直接点击重连，无需 USB。若另一台电脑仍占用连接，请先让开发板离开它的蓝牙范围。连接 USB 后可扫描设备、校时和备份。固件更新需要再次确认，目标限于兼容布局的 C6 设备。
5. NVS 备份保存在本机 `%LOCALAPPDATA%\CodexAirRemote`，其中含设备配置及凭据。

## 会话阅读

进入列表或点击右上角刷新时，按最后一条正式回答的完成时间倒序排列。尚无回答的会话排在末尾。浏览期间固定列表顺序，每 5 秒更新可见会话状态。按住中间标题至少 350 毫秒后松手，桌面端打开对应会话并定位到最新回答开头。详情页的 ↑ ↓ 可浏览历史消息，滚动幅度取决于 Windows 滚轮设置和正文布局。录音时隐藏按钮。若切换了桌面会话，请在板上重新打开目标会话。

## 开发板麦克风

1. 在托盘面板点击“配置语音”。若已检测到 VB-CABLE，直接进行下一步。否则确认下载，插件会从 [VB-Audio 官网](https://vb-audio.com/Cable/) 下载 Pack46，校验 SHA-256 和安装程序签名，再请求管理员授权。点击安装窗口中的 **Install Driver**，安装完成后重启电脑，打开面板检查驱动状态。仅语音功能需要此驱动。
2. 在 Codex 桌面端设置中，将“麦克风”从“系统默认”改成 **CABLE Output (VB-Audio Virtual Cable)**。这个选项同时用于桌面听写和语音聊天。Windows 默认录音、默认播放和其他应用的设备选择保留原设置。
3. 在开发板上选中会话，保持对应桌面会话在前台。确认会话标题唯一、输入框无草稿，点击“语音输入”录音，再点“发送”。插件检测到桌面端正在从 CABLE Output 录音后，才向 CABLE Input 播放本次录音并触发“转录并发送”。
4. 托盘中的“已检测到”表示 Windows 已识别虚拟声卡。若发送失败，请检查桌面端麦克风权限、输入设备、当前会话和听写按钮。未收到发送确认时，先检查会话再重试。

## 在对话中操作

在启用插件的本地 Codex 对话中直接说出操作，或使用 Windows 托盘。对话和面板共享 USB 互斥锁，以及烧录的设备身份、备份和校验逻辑。

| 说法 | 工具 | 操作 |
| --- | --- | --- |
| 检查 Air Remote 的连接状态 | `device_status` | 查询 USB 端口、蓝牙桥接、内置固件和电脑时区 |
| 连接开发板 | `bridge_control` | `connect` 配对或重连，`start` 和 `stop` 启停桥接，`pair` 打开 Windows 蓝牙设置 |
| 把开发板时间同步到北京时间 | `sync_clock` | 同步 UTC 时间及显示时区，UTC+8 对应 480 分钟 |
| 备份开发板 NVS | `backup_nvs` | 备份到本机并校验 |
| 烧录内置固件 | `flash_firmware` | 确认设备后备份 NVS、检查分区表、更新应用并校验 |

开发板通过蓝牙传输会话和录音，USB 用于校时、备份和烧录。语音转写需要电脑联网。开发板无需配网，升级固件时保留已有的 NVS 数据。烧录时请在本机确认。用户取消或校验失败时停止操作。

## 维护者打包

在仓库根目录使用 ESP-IDF 5.5.5 构建，并运行以下命令。发布时保留完整插件目录及 `host/runtime`，并附上仓库的 `.agents/plugins/marketplace.json`。运行时目录由打包脚本生成并随 Git 仓库分发。安装时无需执行构建或打包脚本。

```powershell
idf.py -C firmware "-DPROJECT_VER=1.4.7" build
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\plugins\codex-airremote\pack.ps1
```

打包脚本校验 [esptool 5.4.0 Windows x64](https://github.com/espressif/esptool/releases/tag/v5.4.0) 压缩包 SHA-256，复制固件、分区表和 `windows/host` 下的桥接与解码器。更新插件后请重新安装以刷新 Codex 的插件缓存。

## 内置文件

- 固件版本为 `1.4.7`，应用镜像写入 `0x200000`。分区表仅用于检查兼容性。
- `host/runtime/manifest.json` 记录每个运行文件的 SHA-256。Git 保留原始字节，确保跨电脑校验一致。
- 烧录工具采用乐鑫发布的 [Windows x64 esptool 5.4.0](https://github.com/espressif/esptool/releases/tag/v5.4.0)，[源码](https://github.com/espressif/esptool/tree/v5.4.0)和[许可证](host/runtime/LICENSE)可查阅。

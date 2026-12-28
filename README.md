# Codex Air Remote

## Codex 开发版

主页提供 Codex 和无线鼠标两个独立入口。开发板通过加密蓝牙将 ES7210 麦克风的录音送到 Windows。插件 1.5.17 使用 VB-CABLE 虚拟麦克风和 Codex 桌面听写，沿用现有 ChatGPT 登录，无需 API 密钥、本地语音模型或 Python。下方 DSH 安装说明仅适用于此前发布的插件和配套固件。

### 桌面插件

在 Windows x64 的 Codex 桌面版中，打开 **插件 → 添加插件源**，粘贴 Git 仓库地址。

```text
https://github.com/grassoflty-dev/CodexAirRemote.git
```

在 **Air Remote** 插件源中安装 **Codex Air Remote**。已打开本仓库时可直接选择项目插件源。Codex 加载插件服务时，Windows 通知区域会出现绿色的 Air Remote 图标。单击图标即可进入配置面板，找不到时请展开任务栏的隐藏图标。若刚安装后尚未出现图标，请重新启动 Codex 桌面版。

面板自动启动蓝牙桥接，显示连接状态和 USB 端口。首次配对时用 USB 连接开发板，点击“连接开发板”并按 Windows 提示确认。已配对时直接点击即可重连，右键托盘图标可打开 Windows 蓝牙设置。关闭面板会收起窗口，右键托盘图标选择“退出 Air Remote”会停止桥接并退出。

也可以直接在本地 Codex 对话中要求检查设备、启停蓝牙桥接、校时、备份或烧录。开发板通过蓝牙连接电脑，语音转写需要电脑联网。烧录须在本机确认。[对话工具和使用示例](plugins/codex-airremote/README.md#在对话中操作)

使用面板的“同步时间”写入当前 UTC 时间和所选显示时区。已安装相同分区表的 C6 开发板可通过“烧录固件”更新。确认后，插件会先备份 NVS 并校验分区表，只写应用分区，最后校验固件、NVS 和启动状态。备份留在本机的 `%LOCALAPPDATA%\CodexAirRemote`。首次安装或布局不同请参照[固件指南](firmware/README.md#烧录)。

安装包内含桥接程序、解码器、esptool 和固件，使用时无需单独启动命令行。源码构建与打包见[插件开发说明](plugins/codex-airremote/README.md)。

- 点击“无线鼠标”进入鼠标页。“开启陀螺仪”和“关闭陀螺仪”控制光标移动，A/B 分别为左键和右键，陀螺仪关闭时也能点击。点击左上角、从左边缘右滑或底部上滑返回首页，同时停止陀螺仪并释放按键。
- 点击主页 Codex 进入列表，仅显示最近 7 天内更新的主会话，按最后更新时间倒序排列。上下滑动或点击相邻标题移动选中项。按住中间标题至少 350 毫秒后松手，打开桌面会话并定位到最新回答的开头。详情页的 ↑ ↓ 按钮可滚动桌面正文，浏览历史消息。
- 右滑或点击左上角返回上一级。录音时返回先撤销本次听写。列表右上角刷新会话顺序，当前三条状态约每 15 秒更新。
- 首次使用语音时，点击托盘面板的“配置语音”，确认安装 VB-CABLE 并重启电脑。只在 Codex 设置的“麦克风”中选择 **CABLE Output**。[详细配置](plugins/codex-airremote/README.md#开发板麦克风)
- 点击“语音输入”开始录音，最长 60 秒。计时器显示时长，音量条随麦克风输入变化。录音期间插件同步启动桌面听写并播放音频。“取消”撤销听写，“发送”在确认音频完整并播放完尾音后触发“转录并发送”。保持目标会话在前台，输入框为空。若显示“请查看电脑确认”，请先确认消息是否已送达。
- 音频使用 16 kHz IMA ADPCM，蓝牙连接需协商至少 171 字节的 ATT MTU。Windows 端将其转换成 24 kHz 单声道 PCM16，定向送入 CABLE Input。
- 脚本附加 `-Check` 可只读检查本地会话、标题渲染和 VB-CABLE 设备，附加 `-Probe` 可单独检查固件蓝牙服务。

## 旧版 DSH 插件

把微雪 **ESP32-C6-Touch-AMOLED-2.16** 变成 DeepSeek Harness（DSH）的无线语音输入设备和蓝牙空中鼠标。开发板经局域网 TLS/WSS 把麦克风音频送到 DSH；插件将音频交给 DSH 官方语音输入，转写结果进入会话草稿。USB 用于烧录和校时，不需要 VB-CABLE 或旧 Windows 辅助程序。

## 安装和烧录

1. 在 DSH **Plugins → Discover → Add index source** 添加以下地址，再搜索 `dsh-airremote` 安装。没有 Discover 时可用 **Plugins → Add plugin** 安装本地 `.tgz`。
   ```text
   https://raw.githubusercontent.com/grassoflty-dev/CodexAirRemote/main/plugin-index.json
   ```
2. 在 **Plugins → Installed** 确认插件启用。用数据线连接板子，打开 **设置 → Air remote**，点击**扫描设备**。确认目标板与内置固件版本后再烧录。
3. 在同一页可设置开发板时间与时区。固件分四段写入，保留 NVS 中的蓝牙配对、Wi-Fi 配网和时区。不要将合并镜像从 `0x0` 整片写入。

**Discover：插件 `0.5.11` / 固件 `0.7.6`。** 旧版内嵌语音凭据已作废：请更新开发板固件，然后在 **设置 → Air remote → 语音设备配对** 执行 **USB 配对**。新版在板上生成独立凭据，不要回刷历史安装包。详见[安装与发布指南](docs/plugin-install-and-publish.md)。

## 仓库结构

| 目录 | 内容 |
| --- | --- |
| [DSH 插件](plugins/dsh-airremote/README.md) | USB 烧录及校时、板端语音直连、虚拟麦克风；分发包内含预构建插件代码与固件镜像 |
| [ESP32-C6 固件](firmware/README.md) | 板级驱动、480×480 触屏 UI、待机时钟、BLE HID 鼠标、语音通道；使用 ESP-IDF 5.5.5 |
| [开发进度](docs/开发进度.md) | 当前状态、真机验证和历史故障记录 |
| [Codex 插件](plugins/codex-airremote/README.md) | Windows 设备面板、桥接、校时和烧录 |
| [Windows 桥接工具](windows/host/thread_bridge.ps1) | Codex 会话、蓝牙和云端语音，配套解码器为 `AirRemoteAudio.cs` |
| [旧 Windows 辅助程序](windows/README.md) | 历史代码 |

`firmware/` 是唯一活动固件，面向 **ESP32-C6、16 MB Flash、SH8601 480×480 AMOLED、CST9217 触摸**。引脚和迁移记录见 [C6 迁移说明](docs/firmware-c6-migration.md)。S3 工程不随仓库分发。

## 开发与发布

两台电脑通过 GitHub 同步。开工先按[仓库约定](AGENTS.md)同步 `origin/main`，再构建；不要把本机诊断构建作为发布镜像。

```powershell
# 已配置本机 ESP-IDF 5.5.5；在仓库根目录运行
. .\env\activate.ps1
idf -C firmware build

# 校验仓库当前内置镜像，无需烧录
npm --prefix plugins/dsh-airremote run check:firmware
```

旧版 DSH 插件发布流程见[维护者指南](docs/plugin-install-and-publish.md#维护者从源码构建与打包)。[开发环境说明](docs/development-environment.md)记录了 ESP-IDF 及工具来源。构建缓存、串口日志、凭据和板上数据备份不随包分发。

## 许可证

仓库与固件采用 [Apache-2.0](LICENSE)，插件采用 [MIT](plugins/dsh-airremote/LICENSE)。第三方组件按其原许可证分发，见[第三方声明](THIRD_PARTY_NOTICES.md)。本项目与 OpenAI、乐鑫、微雪或 DeepSeek 无隶属关系。

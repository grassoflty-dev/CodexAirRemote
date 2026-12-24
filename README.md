# Codex Air Remote

## Codex 开发版

当前源码将主页的 Voice 改为 Codex 会话列表。Windows 桌面端负责听写和转录，使用电脑选定的麦克风。板端经加密蓝牙传送操作请求和标题、状态图像。下方 DSH 安装说明仅适用于此前发布的插件和配套固件。

使用本仓库构建的 C6 固件，配对 Codex Air Remote，打开已登录的 Codex 桌面版。在仓库根目录运行以下命令，保持桥接窗口打开。

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\windows\host\thread_bridge.ps1
```

- 点击主页 Codex 进入列表。上下滑动或点击相邻标题移动选中项。点击中间标题请求桌面打开该会话并进入操作页。
- 右滑或点击左上角返回上一级。录音时返回先撤销本次听写。列表右上角刷新会话顺序，当前三条状态约每 5 秒更新。
- Dictate 开始听写，Send 请求转录并发送，Cancel 撤销当前录音。发送要求前台窗口、唯一标题和原录音控件都能核对。Check Codex 表示桌面操作失败或目标无法确认。
- 脚本附加 `-Check` 可只读检查本地会话及标题渲染，附加 `-Probe` 可单独检查固件蓝牙服务。旧版固件没有该服务。

把微雪 **ESP32-C6-Touch-AMOLED-2.16** 变成 DeepSeek Harness（DSH）的无线语音输入设备和蓝牙空中鼠标。开发板经局域网 TLS/WSS 把麦克风音频送到 DSH；插件将音频交给 DSH 官方语音输入，转写结果进入会话草稿。USB 用于烧录和校时，不需要 VB-CABLE 或旧 Windows 辅助程序。

## 安装和烧录

1. 在 DSH **Plugins → Discover → Add index source** 添加以下地址，再搜索 `dsh-airremote` 安装。没有 Discover 时可用 **Plugins → Add plugin** 安装本地 `.tgz`。
   ```text
   https://raw.githubusercontent.com/grassoflty-dev/CodexAirRemote/main/plugin-index.json
   ```
2. 在 **Plugins → Installed** 确认插件启用。用数据线连接板子，打开 **设置 → Air remote**，点击**扫描设备**。确认目标板与内置固件版本后再烧录。
3. 在同一页可设置开发板时间与时区。固件分四段写入，保留 NVS 中的蓝牙配对、Wi-Fi 配网和时区。不要将合并镜像从 `0x0` 整片写入。

**Discover：插件 `0.5.10` / 固件 `0.7.6`。** 旧版内嵌语音凭据已作废：请更新开发板固件，然后在 **设置 → Air remote → 语音设备配对** 执行 **USB 配对**。新版在板上生成独立凭据，不要回刷历史安装包。详见[安装与发布指南](docs/plugin-install-and-publish.md)。

## 仓库结构

| 目录 | 内容 |
| --- | --- |
| [DSH 插件](plugins/dsh-airremote/README.md) | USB 烧录及校时、板端语音直连、虚拟麦克风；分发包内含预构建插件代码与固件镜像 |
| [ESP32-C6 固件](firmware/README.md) | 板级驱动、480×480 触屏 UI、待机时钟、BLE HID 鼠标、语音通道；使用 ESP-IDF 5.5.5 |
| [开发进度](docs/开发进度.md) | 当前状态、真机验证和历史故障记录 |
| [旧 Windows 辅助程序](windows/README.md) | **已退役**，保留历史源代码，不参与当前构建、安装或配网流程 |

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

完整流程（构建、打包、真机验收和更新索引）见[维护者指南](docs/plugin-install-and-publish.md#维护者从源码构建与打包)。[开发环境说明](docs/development-environment.md)记录了 ESP-IDF 及工具来源。构建缓存、串口日志、凭据和板上数据备份不随包分发。

## 许可证

仓库与固件采用 [Apache-2.0](LICENSE)，插件采用 [MIT](plugins/dsh-airremote/LICENSE)。第三方组件按其原许可证分发，见[第三方声明](THIRD_PARTY_NOTICES.md)。本项目与 OpenAI、乐鑫、微雪或 DeepSeek 无隶属关系。

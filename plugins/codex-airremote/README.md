# Codex Air Remote 设备面板

适用于 Windows x64、已登录的 Codex 桌面版和 ESP32-C6-Touch-AMOLED-2.16。使用本地 Codex 对话打开设备面板。语音通过已登录的 Codex 实时会话发送。

## 使用

1. 安装完整插件包，或在已完成打包的项目中打开“插件 → Air Remote → Codex Air Remote”安装。
2. 新建本地对话，输入“打开 Air Remote 设备面板”。面板会启动桥接，退出桌面版时桥接也会结束。可以在面板中手动停止或重新启动。
3. 使用蓝牙设置完成首次配对。连接 USB 后可扫描设备、校时和备份。固件更新需要再次确认，目标限于兼容布局的 C6 设备。
4. NVS 备份保存在本机 `%LOCALAPPDATA%\CodexAirRemote`，其中含设备配置及凭据。

## 维护者打包

在仓库根目录使用 ESP-IDF 5.5.5 构建，并运行以下命令。发布时保留完整插件目录及 `host/runtime`，并附上仓库的 `.agents/plugins/marketplace.json`。运行时目录由打包脚本生成，源代码仓库忽略这些文件。

```powershell
idf.py -C firmware build
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\plugins\codex-airremote\pack.ps1
```

打包脚本校验 [esptool 5.4.0 Windows x64](https://github.com/espressif/esptool/releases/tag/v5.4.0) 压缩包 SHA-256，复制固件、分区表和 `windows/host` 下的桥接与解码器。更新插件后请重新安装以刷新 Codex 的插件缓存。

在另一台 Windows 电脑上使用时，解压完整安装包，在 Codex 中打开解压后的根目录并从项目插件源安装。源码目录中的运行文件由打包生成。

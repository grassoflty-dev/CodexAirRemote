# Codex Air Remote 设备面板

适用于 Windows x64、已登录的 Codex 桌面版和 ESP32-C6-Touch-AMOLED-2.16。从 Windows 通知区域打开设备面板。语音通过已登录的 Codex 实时会话发送。

## 使用

1. 在 Codex 桌面版“插件”中添加 Git 插件源 `https://github.com/grassoflty-dev/CodexAirRemote.git`。选中 Air Remote，安装 Codex Air Remote。已打开本仓库时可直接使用项目插件源。
2. Codex 加载插件服务后，单击 Windows 通知区域的绿色 Air Remote 图标。若未看到图标，请展开隐藏图标。首次安装后仍未出现时，重新启动 Codex 桌面版。
3. 托盘自动启动桥接，关闭窗口会收起面板。通过面板可以启停桥接，右键托盘图标选择“退出 Air Remote”可关闭托盘和桥接。退出桌面版时托盘也会结束。
4. 使用蓝牙设置完成首次配对。连接 USB 后可扫描设备、校时和备份。固件更新需要再次确认，目标限于兼容布局的 C6 设备。
5. NVS 备份保存在本机 `%LOCALAPPDATA%\CodexAirRemote`，其中含设备配置及凭据。

## 维护者打包

在仓库根目录使用 ESP-IDF 5.5.5 构建，并运行以下命令。发布时保留完整插件目录及 `host/runtime`，并附上仓库的 `.agents/plugins/marketplace.json`。运行时目录由打包脚本生成并随 Git 仓库分发。安装时无需执行构建或打包脚本。

```powershell
idf.py -C firmware build
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\plugins\codex-airremote\pack.ps1
```

打包脚本校验 [esptool 5.4.0 Windows x64](https://github.com/espressif/esptool/releases/tag/v5.4.0) 压缩包 SHA-256，复制固件、分区表和 `windows/host` 下的桥接与解码器。更新插件后请重新安装以刷新 Codex 的插件缓存。

## 内置文件

- 固件源版本为 `168fd22`，应用镜像写入 `0x200000`。分区表仅用于检查兼容性。
- `host/runtime/manifest.json` 记录每个运行文件的 SHA-256。Git 保留原始字节，确保跨电脑校验一致。
- 烧录工具采用乐鑫发布的 [Windows x64 esptool 5.4.0](https://github.com/espressif/esptool/releases/tag/v5.4.0)，[源码](https://github.com/espressif/esptool/tree/v5.4.0)和[许可证](host/runtime/LICENSE)可查阅。

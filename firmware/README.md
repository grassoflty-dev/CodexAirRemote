# ESP32-C6 固件

目标板为微雪 **ESP32-C6-Touch-AMOLED-2.16**，使用 ESP-IDF 5.5.5。当前源码提供 Codex 会话列表、板载麦克风、无线鼠标、时钟和屏幕设置。Windows 端使用 [Codex 桥接脚本](../windows/host/thread_bridge.ps1)，操作见[仓库首页](../README.md#codex-开发版)。本页保留旧版 DSH 和 Wi-Fi 语音的历史记录。

## 目标板

| 项目 | 规格 |
| --- | --- |
| MCU | ESP32-C6，单核 RISC-V，160 MHz，512 KB SRAM，**无 PSRAM** |
| Flash | 16 MB，自定义分区表 |
| 显示 | 480×480 AMOLED，SH8601，QSPI；无独立复位脚，靠 AXP2101 ALDO3 断电复位 |
| 触摸 | CST9217，I2C 地址 `0x5A`，`swap_xy=1`、`mirror_y=1` |
| 电源 | AXP2101（`0x34`），支持电池检测、充电配置和 ALDO3 面板电源 |
| 音频 | ES8311 扬声器 + ES7210 麦克风，I2S TDM，16 kHz 立体声 |
| 传感器 | QMI8658 六轴 IMU（加速度计 + 陀螺仪） |
| USB | 原生 USB-Serial/JTAG，VID:PID `303A:1001`，用于日志、设备识别、校时及烧录 |
| 按键 | 无硬件复位键 |

## 目录

| 路径 | 内容 |
| --- | --- |
| `main/app_main.c` | 初始化总线、RTC、IMU、音频、显示、BLE 和 UI，报告就绪状态 |
| `components/app_ui/` | 主页、无线鼠标页、会话列表、操作页、设置和待机时钟 |
| `components/app_mouse/` | 陀螺仪、BLE HID、会话 GATT 和板载录音 |
| `components/app_provision/` | USB Serial/JTAG 校时、时区和就绪查询 |
| `components/bsp_board/` | I2C、SH8601、CST9217、AXP2101 和 ES7210 |
| `main/idf_component.yml` | 托管组件清单 |
| `components/codec_board/` | 来自 Espressif 的 ES8311/ES7210 初始化组件（Vendor 化） |
| `docs/reference/esp_hid_device_example/` | ESP-IDF BLE HID 设备示例，仅作接口参考 |
| `Build.ps1` | 激活 ESP-IDF → 准备配对材料 → `idf.py build` → 生成发布清单 |
| `Idf.ps1` | 复用激活逻辑的 `idf.py` 包装，供 menuconfig/monitor/fullclean 使用 |
| `partitions.csv` | 16 MB Flash 分区表 |
| `sdkconfig.defaults` | 目标、Flash、控制台、蓝牙、LVGL 默认配置 |
| `CMakeLists.txt` | `set(IDF_TARGET "esp32c6")` |
| `build/` | 构建产物（忽略，不提交） |
| `managed_components/` | 托管组件缓存（忽略，不提交） |

## 组件

| 组件 | 版本 | 作用 |
| --- | --- | --- |
| `lvgl/lvgl` | `^9.5`，实解析 9.6.0~1 | 图形界面 |
| `espressif/esp_lcd_sh8601` | 1.0.0 | AMOLED 面板驱动 |
| `waveshare/esp_lcd_touch_cst9217` | 1.0.4 | 触摸驱动 |
| `espressif/esp_lvgl_adapter` | 0.3.2 | LVGL 显示/触摸适配与任务 |
| `waveshare/qmi8658` | 2.0.2 | IMU 驱动 |
| `espressif/esp_codec_dev` | 1.4.0 | ES8311/ES7210 统一音频接口 |

托管组件由组件管理器在首次构建时下载；实际版本锁定在 `dependencies.lock`。内置组件（`bsp_board`、`codec_board`）随仓库提供，不依赖网络。

## 构建

先按仓库约定同步 `origin/main`，然后激活 ESP-IDF **5.5.5**。固件不读取或编入旧 Windows 辅助程序的凭据。设备首次启动生成独立的 ECDSA P-256 私钥、证书与配对令牌；私钥保存在设备 NVS，只通过物理 USB 向本机插件交付证书和令牌。不要把 NVS 或 Flash 读回文件作为发布产物。

```powershell
# 仓库根目录
. .\env\activate.ps1
idf -C firmware build
```

`Build.ps1` 仍包含退役 Windows 辅助程序的配对与清单流程，不是 DSH 发布构建入口。将固件放进 DSH 插件包时，使用[维护者指南](../docs/plugin-install-and-publish.md#维护者从源码构建与打包)的独立打包与校验步骤。

VS Code 中打开 `firmware` 根后可用任务：

| 任务 | 作用 |
| --- | --- |
| 固件：编译 | 默认构建任务，等价于 `Build.ps1` |
| 固件：menuconfig | `Idf.ps1 menuconfig` |
| 固件：串口监视 | `Idf.ps1 monitor` |
| 固件：全量清理 | `Idf.ps1 fullclean` |

### 构建产物

| 文件 | 烧录地址 |
| --- | --- |
| `build/bootloader/bootloader.bin` | `0x0` |
| `build/partition_table/partition-table.bin` | `0x8000` |
| `build/ota_data_initial.bin` | `0x10d000` |
| `build/codex_air_remote.bin` | `0x200000` |
| `build/flasher_args.json` | ESP-IDF 生成的分段布局，供插件打包工具校验 |

`build/` 是本机构建缓存，不作为发布包。Codex 插件的固件位于[插件运行目录](../plugins/codex-airremote/host/runtime/)，旧版 DSH 镜像保存在[历史发布目录](../plugins/dsh-airremote/firmware/)。

## 烧录

在 ESP-IDF 5.5.5 PowerShell 中运行以下命令。串口号每次连接可能改变，按 USB VID/PID 识别。已装相同分区表的 C6 板只需更新 App，先备份两个 NVS 分区。

```powershell
$ports = @(Get-CimInstance Win32_SerialPort | Where-Object PNPDeviceID -Match 'VID_303A&PID_1001')
if ($ports.Count -ne 1) { throw '请只连接一块目标开发板' }
$port = $ports[0].DeviceID
$backup = Join-Path $env:LOCALAPPDATA ("CodexAirRemote-nvs-" + (Get-Date -Format yyyyMMdd-HHmmss) + ".bin")
python -m esptool --chip esp32c6 -p $port read_flash 0x9000 0x104000 $backup
if ($LASTEXITCODE -ne 0 -or (Get-Item $backup).Length -ne 0x104000) { throw 'NVS 备份失败' }
idf.py -C firmware -p $port app-flash
```

首次安装或确认需要更新分区布局时，使用 `idf.py -C firmware -p $port flash`。烧录后检查串口 `AR1?` 返回的标志位，另用 Windows 桥接脚本的 `-Probe` 检查 GATT 服务。NVS 备份含设备凭据，只留在本机。

板端没有硬件复位键。无法进入下载模式时，按住 BOOT 后重新上电，再松开 BOOT。

## 分区与镜像

`partitions.csv`（16 MB）：

| 名称 | 类型 | 偏移 | 大小 | 用途 |
| --- | --- | --- | --- | --- |
| `nvsfactory` | data/nvs | `0x9000` | 200 KB | 原厂 NVS 数据区 |
| `nvs` | data/nvs | `0x3B000` | 840 KB | 应用 NVS（蓝牙配对、时区等） |
| `otadata` | data/ota | `0x10D000` | 8 KB | OTA 选择数据 |
| `phy_init` | data/phy | `0x10F000` | 4 KB | RF 校准数据 |
| `model` | data/spiffs | `0x110000` | 960 KB | 模型/资源预留 |
| `factory` | app/factory | `0x200000` | 8 MB | 应用镜像 |
| `storage` | data/spiffs | `0xA00000` | 6 MB | 预留存储 |

应用只使用 `factory` 分区，当前没有启用 OTA 升级；`otadata` 仍按固定地址写入初始数据，以匹配 Windows 烧录脚本的布局检查。

## USB 控制台与校时

板端把原生 USB-Serial/JTAG 用于日志输出和设备控制（`CONFIG_ESP_CONSOLE_USB_SERIAL_JTAG=y`），默认 115200 波特率、8N1。

### 命令

| 命令 | 响应 | 说明 |
| --- | --- | --- |
| `AR1?` | `AR1 READY <flags> <12 位 hex MAC>` | 查询就绪状态与蓝牙 MAC；板级初始化完成后才响应 |
| `AR1T <unix 秒>` | `AR1T OK <unix>` / `AR1T ERR` | 设置板端时间：把 **UTC** 写入 PCF85063A（掉电保持）并同步系统时钟；屏幕立即刷新 |
| `AR1Z <分钟>` | `AR1Z OK <分钟>` / `AR1Z ERR` | 设置**显示时区**（东为正，-720…+840，如 `480`=UTC+8、`540`=UTC+9、`0`=UTC），写入 NVS 持久化 |

上表列出 Codex 插件使用的三个串口命令。下面三条调试命令已从发布镜像移除，
响应说明仅作历史保留，烧进板子的镜像对它们不作任何回应：

| 已移除的命令 | 原响应 | 原用途 |
| --- | --- | --- |
| `AR1V` | `AR1 VOICE STARTED` / `AR1 VOICE BUSY` | **已从发布镜像移除**：经 USB 启动一次语音会话，供无头实测使用；当前版本在 Codex 会话页点击“语音输入” |
| `AR1S` / `AR1S TAP` | `AR1 STANDBY <0\|1>` / `AR1 STANDBY TAP` | **已从发布镜像移除**：查询是否停在待机页 / 播放一次「输入设备按下」，验证待机唤醒用 |
| `AR1B GYRO` / `AR1B VOICE` | `AR1 BUTTON GYRO` / `AR1 BUTTON VOICE` | **已从发布镜像移除**：播放一次对应按钮的点击，用于无手操作时触发陀螺仪（含校准弹窗）或语音会话 |

后三条源码仍在（`AR1S`/`AR1S TAP`/`AR1B` 由 `APP_UI_STANDBY_TEST_HOOK` 控制，发布版固定为 `0`；
`AR1V` 的处理分支已从 `provision.c` 删除），需要时改宏重编即可恢复其中前三条。

- `<flags>` 是位掩码：bit0 = IMU 就绪，bit1 = BLE 就绪，bit2 = 板载麦克风就绪；`7` 表示全部就绪，`0` 表示板级初始化失败。
- **RTC 存的是 UTC**：`AR1T` 写入什么就是什么，不做任何时区换算。屏幕显示 = RTC 里的 UTC + `AR1Z` 偏移（默认 `480` = UTC+8，存于 NVS namespace `airremote_time`、key `tz_min`）。**换时区只需重发 `AR1Z`，不用重发时间**；反过来说，改时区偏移不会改变已经写进 RTC 的绝对时间。
- `AR1T` 参数是无符号十进制、范围 2024–2099（之外回 `AR1T ERR`）；`AR1Z` 是全范围 -720…+840 的有符号十进制（越界回 `AR1Z ERR`）。
- 时区换算只在 `components/rtc_board/rtc_board.c` 一处（默认值 `RTC_TZ_DEFAULT_MIN`，读回偏移 `s_tz_minutes`）；系统时钟 `time()` 始终是 UTC。
- 命令以 `\n` 结尾，`\r` 会被忽略；单行上限 219 字节。
- Codex 插件通过 `AR1?` 检查启动状态。烧录后应收到 `AR1 READY 7 ...`，表示 IMU、BLE 和麦克风均已就绪。

固件 1.4.2 移除了 USB 配网命令。开发板通过 BLE 传输音频和会话信息，电脑联网完成语音转写。

## Codex 开发版运行时

设备启动后初始化 NVS、USB、I2C、RTC、IMU、音频、显示和 BLE，再创建界面。主页有 Codex 和无线鼠标两个入口。Codex 页通过 `thread_link.c` 交换会话请求及标题图像，`thread_mic.c` 采集 ES7210 录音。鼠标页由 `air_mouse.c` 和 `ble_mouse.c` 处理移动与点击。设置和待机由 `app_ui` 管理。

## 旧版固件运行记录

以下历史记录适用于旧版 DSH 固件。当前 Codex 工程已移除旧版 Wi-Fi 语音模块。

`app_main` 的初始化顺序（受 512 KB 无 PSRAM 约束，顺序不能随意调整）：

1. 读取并打印 Flash 大小与内部空闲堆。
2. `nvs_flash_init`，随后启动 USB 配网任务。
3. `voice_init`：在堆还完整时分配 16 KB 语音 PCM 环形缓冲。
4. `board_bus_init`：I2C → AXP2101（面板 ALDO3 供电）。
5. `rtc_board_init`：PCF85063A 实时时钟（同一 I2C0 总线，0x51），起振并把 RTC 时间读出来给左上角时钟。
6. `mouse_init`：QMI8658（IMU）。
7. `board_audio_init`：ES8311/ES7210 与 I2S DMA。
8. `board_display_start`：SH8601 AMOLED + CST9217 触摸 + LVGL 适配器（绘制缓冲与 LVGL 堆在此占用内部 RAM）。
9. `ble_mouse_init`：Bluedroid + HID，最后才构建 UI，并通过 `provision_report_board` 上报就绪位。
   语音会话开始时释放 BLE 换 Wi-Fi/TLS 内存，结束后恢复。

界面布局（480×480）：

| 元素 | 位置/尺寸 |
| --- | --- |
| 日期 `YYYY/MM/DD` | 左上 `(24, 16)`，Montserrat 28，灰蓝 `0x98AABD` |
| 时间 `HH:MM` | 左上 `(24, 50)`，Montserrat 48，浅灰白 |
| 蓝牙图标 + 电量 | 右上 `y=22`；`LV_SYMBOL_BLUETOOTH` 在电量左侧，已连接青绿色、未连接灰蓝色 |
| Codex 按钮 | `(24, 168)`，150×112，靛紫色 |
| 无线鼠标按钮 | `(266, 168)`，150×112，深青色 |
| A 按钮 | `(42, 300)`，150×112 |
| B 按钮 | `(288, 300)`，150×112 |
| 状态文字 | 居中，`y=416`，宽 420，自动换行；空闲时不显示 |
| Gyro 校准弹窗 | 居中 300×120，圆角 18，深色半透明，不可点击（触摸穿透到按钮） |
| 待机页 | 全屏纯黑叠层（最后创建、最上层、可点击），居中 `HH:MM`：自定义 Montserrat 160 px 子集（只含 `0123456789:`），5 个固定格 4×100+50=450 px，浅蓝灰色，下方显示秒数 |

- 固件 1.4.10 支持回滑复用上一行标题和录音连续确认。按内部堆余量选择 64 帧或 32 帧缓存，默认每帧 20 毫秒。电源诊断在低优先级任务中采集。待机时请求 60–100 毫秒连接间隔，唤醒时恢复 15–20 毫秒，实际间隔由主机协商。通过 `idf.py menuconfig` 的 Codex Air Remote 菜单可单独测试 25 毫秒帧，需配合插件 1.5.16 和至少 211 字节的 ATT MTU。
- 固件 1.4.9 在录音开始时按需请求 251 字节的 BLE 链路层数据长度，结果取决于双方协商。音频队列为 32 帧，约 640 毫秒。当前录音取消时若诊断发送失败，下次录音开始时尝试补报，重启后清空。
- 固件 1.4.8 将音频队列扩展到 24 帧，约 480 毫秒。录音前读取实际蓝牙连接参数，在间隔超过 20 毫秒或存在从机延迟时请求 15 到 20 毫秒、零从机延迟。每 100 帧记录一次诊断数据。
- 固件 1.4.7 支持列表位图的无损压缩。连续 12 秒没有新分片或总用时超过 45 秒时停止等待。语音发送继续使用 90 秒上限。
- 固件 1.4.6 支持会话状态单行更新和语音发送进度。使用 16 帧 RAM 队列边录边传，录音不写入 Flash。持续拥塞超出缓冲时中止本次录音。
- 固件 1.4.5 分开采集和发送音频，队列可容纳 16 帧（约 320 毫秒）。录音开始和结束时用独立 BLE 通知发送诊断信息。列表每 15 秒检查会话状态，详情页停止后台刷新。
- 固件 1.4.4 在蓝牙发送队列短时拥塞时重试同一音频帧，最长 60 毫秒。自动取消时报告麦克风错误、蓝牙发送失败或录音超时。
- 固件 1.4.3 统一主页、会话、设置和待机的配色。会话列表突出当前项，语音输入和取消按钮分别用青绿色和珊瑚红。
- 亮度默认 60%，设置页可在 5% 到 100% 之间调整。主页和待机共用当前亮度，重启恢复默认值。
- AXP2101 电量在主页每 10 秒、待机每 30 秒读取一次。进入或退出待机时立即读取，数值不变时跳过重绘。
- 陀螺仪关闭时，鼠标任务等待按键或模式切换通知，每 250 毫秒检查一次连接。启用后按 4 毫秒周期采样。旋转定时器仅在处理旋转请求期间运行。
- 左上角日期 + 时钟 = 时间源（`time()`，`AR1T` 之后可用；否则每约 1 秒读一次 PCF85063A）+ `AR1Z` 偏移；两者都没有可用时间时显示 `----/--/--` 与 `--:--`。`render()` 里 1 秒采样一次，且只在文本真正变化时才 `lv_label_set_text`。
- **待机页**：连续 60 秒没有任何「功能占用」也没有交互（`UI_STANDBY_IDLE_MS`）后自动盖上一层黑底 + 居中大时间，秒数每秒刷新，待机期间 BLE 连接、HID 服务、RTC、电源键长按关机都不动。
  - 交互重置点：触摸（输入设备回调，任何位置/任何控件）、Codex、无线鼠标和 A/B 按钮、USB 控制台的 `AR1T`/`AR1Z`。
  - **功能占用（`app_busy`）**：语音整个会话（`APP_BUSY_VOICE`）、陀螺仪整个运行期（`APP_BUSY_GYRO`，含校准）、串口校时等阻塞命令（`APP_BUSY_CONSOLE`）。只要有任一占用，60 秒计时器就不走（每次 tick 归零）；占用释放后从 0 重新计时。新增长驻功能只需在 `app_busy` 里 acquire/release，不用改待机逻辑。
  - 占用用的是位掩码，acquire/release 对同一持有者幂等；漏 release 会让位mask 卡住（日志可见），重复 release 只打一条警告、不会误放别人的占用。
  - 唤醒：触摸任意位置。待机页是最后一层可点击的全屏对象，这一下点击被它吃掉，不会穿透到 A/B、Codex 或无线鼠标；亮度沿用滑条的值，布局原样恢复。
  - 唤醒后再静置 60 秒会再次进入待机（可重复）；期间不重建 UI、不申请内存（页面开机时创建一次，只切换可见性）。
  - 大时钟字体是离线生成的子集（`npx lv_font_conv --font Montserrat_400Regular.ttf --symbols "0123456789:" --size 160 --bpp 4 --format lvgl --lv-font-name ui_font_standby_160 --no-compress`），TTF 从 npm 的 `@expo-google-fonts/montserrat` 取；生成物是 `components/app_ui/fonts/ui_font_standby_160.c`，位图在 rodata（flash），不占 LVGL 堆，只增加约 48 KB app 体积。
- 状态文字是事件而不是常驻提示：`Mouse stopped`、`PC voice unavailable` 等 3 秒后自动消失，因此空闲屏幕上只有日期、时间与右上角图标。
- Gyro 校准进度与失败结果走屏幕中央的小弹窗（`Hold the board still...` / `Calibration failed, try again`，失败信息 1.5 秒后自动关闭）；弹窗不用 `lv_msgbox`，避免它自己的事件循环挡住 A/B 的触摸。
- UI 刷新定时器 125 ms，渲染时同步 A/B 按钮的可用状态和提示文字。

## 蓝牙 HID 鼠标

- 设备名 `Codex Air Remote`，厂商 `Air Remote`，VID/PID `0x02E5/0xA180`，HID 鼠标报告 4 字节（按键、X、Y、滚轮）。
- Bluedroid + BLE 4.2 特性集（legacy advertising），BLE 5.0 关闭；使用 HID 服务 UUID `0x1812` 广播，扫描响应包含设备名。
- 配对使用 LE Secure Connections + bonding，IO capability 为 `NoInputNoOutput`；断开后自动重新广播。
- **关键点：`ble_mouse.c` 必须显式调用 `esp_ble_gatts_register_callback(esp_hidd_gatts_event_handler)`。**
  ESP-IDF 5.5 的 `esp_hid` BLE 传输层不会自行注册该回调（官方 `esp_hid_device` 示例也是在应用层注册）；
  缺少这一步时 GATTS 建表事件全部丢失，`ESP_HIDD_START_EVENT` 永不触发，板子**永远不会开始广播**，
  Windows 也就永远搜不到设备。2026-11-09 之前的所有 C6 构建都存在这个问题。
- 正常启动日志应出现 `ble_mouse: BLE HID started` 与 `ble_mouse: BLE advertising started`；
  连接/配对/断开分别打印 `BLE host connected`、`BLE pairing complete`、`BLE host disconnected`。
  若 1 s 内没等到 START 事件，兜底定时器会打印 `HID start event missing, not advertising`：**不会**伪造
  HID 服务强行广播（否则 Windows 会配到一个没有 HID 服务的设备），只作为诊断提示。
- **报告与释放的并发安全**：`esp_ble_hidd_dev_input_set()` 内部用无超时信号量等待 ATT confirm（`WAIT_CB`），
  链路半死时会永久阻塞。`ble_mouse_report()` 用互斥量 + 短超时串行化，`ble_mouse_release()` 先置
  `linked=false`/`releasing` 再最多等 250 ms；若报告仍卡在协议栈里，释放会失败（日志
  `HID report still in flight, keeping the BT stack up`）并让本次语音会话以 `NETWORK_ERROR` 中止，
  避免 `esp_hidd_dev_deinit()` 删除被阻塞的信号量/释放设备造成 use-after-free。该极端情况需要重启板子恢复。
- `ble_mouse_init()` 按阶段记录 controller/host 初始化状态，任一步失败都会回滚；`release()` 可在任意
  初始化阶段后安全调用，重复调用无副作用。
- QMI8658 以 250 Hz 输出加速度和角速度，采样任务 4 ms 一次；进入 Gyro 后先做约 0.8 秒静止校准，校准失败或 15 秒内未完成会提示重试。
- 按键语义：鼠标模式下 A/B 对应左/右键的按下与释放（LVGL `press_lock` 保证按下后不会误切到别处，抬手必定收到
  `RELEASED` 或 `PRESS_LOST`）；`air_mouse.c` 每约 2 s 对账一次按键状态，防止事件丢失造成卡键。
- 灵敏度、死区、X/Y 方向集中在 `main/air_mouse.c` 顶部常量；修改后需重新编译固件。

## 旧版 Wi-Fi 语音链路

1. 点 Voice 后 `voice_task` 读取 NVS 中的 Wi-Fi 配置，`esp_wifi_start` 后最多重连 2 次、每次等待 25 秒获取 IP。
2. 启动 WSS 服务（端口 47683，证书和私钥来自固件内嵌；**只启用 TLS 1.2**，PC 端必须同样锁定 TLS 1.2）并打开 UDP 47682 发现套接字。
3. Windows 移动热点**不转发主机的广播**，因此发现改为双向：PC 侧绑定 `0.0.0.0:47682` 并广播 `AR1?`+16 字节随机数；
   板端在等待客户端期间每约 500 ms 向网关（热点主机，如 `192.168.137.1`）**单播** `AR1A`+6 字节 STA MAC，同时保留广播应答
   `AR1!`+同一随机数作为普通 AP 环境的后备。PC 收到任一即可连接 `wss://<板端 IP>:47683/voice`。
4. Windows 首帧发送 `AUTH <64 位 hex 令牌>`，板端比较后回 `READY2`；Windows 再发 `CAPTURE`，板端回 `GO`。
5. `capture_task` 从 ES7210 读取 **16 kHz 立体声** 1280 字节，按左右声道求平均下混成 640 字节单声道，写入 16 KB 环形缓冲；录音上限 60 秒。
6. Windows 反复发 `PULL`；板端每次最多回 2 帧（4 字节大端序号 + 640 字节 PCM），暂无数据回 `WAIT`。
7. 用户点 A/B 后，板端在 `PULL` 响应中发送 `SEND` 或 `CANCEL`；Windows 完成 Codex 听写操作后回 `SUBMITTED`、`DRAFTED`、`CANCELLED`、`SAVED`、`EMPTY`、`FAILED` 或 `ABORT`，板端回 `ACK` 并显示结果。
8. 会话期间调用 `esp_wifi_set_ps(WIFI_PS_NONE)`：协议是严格一问一答（PULL → 帧），modem sleep 的 DTIM 唤醒会让
   每次往返多等 100–300 ms，把可用拉取速率压到低于麦克风 32 KB/s 的产出速率，进而冲爆 16 KB 缓冲；会话很短，保持射频唤醒的功耗代价可以接受。
9. 为降低 USB-Serial/JTAG 控制台（256 B TX 缓冲）对 HTTP 服务的反压，音频帧日志降为「每秒 1 行 + 失败必打」，
   `PULL` 逐帧日志降为 DEBUG（`CONFIG_LOG_MAXIMUM_LEVEL=INFO` 时零开销）。

超时：发现/建立连接 20 秒，等待 `CAPTURE` 20 秒，结束后识别阶段 110 秒；连接中断、PC 服务未运行、Wi-Fi 不可用、麦克风错误都会映射到屏幕状态文字。语音会话期间会释放 Bluedroid（约 +52 KB 内部堆），结束后关闭 Wi-Fi/HTTPS 并恢复 BLE，下次点 Voice 重新开始。

## 旧版内存约束

C6 没有 PSRAM，所有缓冲都在 512 KB 内部 SRAM 中，是整个移植最紧的资源：

| 用途 | 大小 |
| --- | --- |
| 语音 PCM 环形缓冲 | 16 KB（`voice.c` 中 `BUFFER_BYTES`，约 0.5 秒单声道；启动时分配） |
| LVGL 绘制缓冲 | 480 × 8 × 2 = 7.5 KB，单缓冲 |
| LVGL 堆 | 25 KB（`CONFIG_LV_MEM_SIZE=25600`） |
| LVGL 任务栈 | 8 KB（优先级 8） |
| `main` / `mic_capture` 任务栈 | 8 KB / 8 KB |
| `voice` / `air_mouse` / `usb_config` 任务栈 | 6 KB / 4 KB / 4 KB |
| HTTPS 服务栈 | 10 KB（`httpd.stack_size = 10240`） |
| Bluedroid 常驻堆 | 约 52 KB；语音会话期间 `ble_mouse_release()` 释放，结束后恢复 |

启动空闲时内部堆约 **23–27 KB**（修复 BLE 根因后 GATTS 属性表会真实建表，比旧日志少几 KB）；语音会话释放 BLE 后约 **79 KB**，Wi-Fi + TLS 起来后约 **36 KB**。
启动日志会打印 `heap after <阶段> free=... min=...`；出现内存不足时优先降低语音缓冲、LVGL 缓冲高度或字体数量，而不是增大栈。
Wi-Fi 与 BLE 交替使用是本项目在 512 KB 无 PSRAM 下的核心约束：鼠标模式只开 BLE，语音模式释放 BLE 换 Wi-Fi/TLS，两者不要同时常驻。

## 旧版语音问题记录

### 语音会话起不来（尚未修复）

**现象**：点 Voice（无头实测曾用 USB 命令 `AR1V`，该命令已从发布镜像移除）后语音会话建立不起来，串口日志停在
`PCM buffer allocation failed`，不会进入 `AUTH`/`READY2`。

**根因**：`voice_task` 里顺序是「先 `audio_open()` 申请 16 KB 连续块，再 `ble_mouse_release()`」。
BLE 起来后内部堆碎片化，16 KB 连续块拿不到，`audio_open()` 直接失败；要等 BLE 释放出的那约
52 KB 才够用，但释放排在申请之后，形成死结。

**已验证与待机页改动无关**：把待机页相关改动 `git stash` 掉、烧 HEAD 基线固件复测，同样失败。
所以待机页不需要为此回退。

**待修方案（未实施）**：把 `ble_mouse_release()` 挪到 `audio_open()` 之前——先释放 BLE 腾出连续堆，
再申请 PCM 缓冲。**用户已决定暂不修**，本轮不动 `voice.c`，只记录结论。

**影响**：待机页的「语音占用」（`APP_BUSY_VOICE`）目前只有 `app_busy` 占用模型的日志验证
（进入语音时 busy 位置起、60 秒待机计时停走），**没有跑通一次真实语音会话**；待修好后再补端到端实测。

### 发布镜像的调试钩子状态

`components/app_ui/app_ui.h` 的 `APP_UI_STANDBY_TEST_HOOK` 已固定为 **0**，发布镜像不含
`AR1S` / `AR1S TAP` / `AR1B GYRO|VOICE` 这三个临时调试命令；`AR1V` 的串口触发分支也已从
`components/app_provision/provision.c` 删除。当前的串口命令见「USB 控制台与校时」。

## 常见问题

| 现象 | 处理 |
| --- | --- |
| CMake 报 `Missing .../windows/.local/server.crt` | 先运行 `windows\Setup-Dev.ps1`，或直接跑 `firmware\Build.ps1`（它会准备材料） |
| CMake 报某个组件 include 目录不存在 | 停掉并发的构建，删除 `firmware/build` 与 `firmware/managed_components` 后重新构建（二者都是生成目录） |
| 首次构建卡在下载组件 | 组件管理器需要联网；失败后重试即可，已下载部分会复用 |
| `idf.py build` 失败 | 查看 `firmware/build/build.log` 或 VS Code 任务输出中的首个 `error:` |
| 烧录时报不是 16 MB Flash | 确认板子型号是 ESP32-C6-Touch-AMOLED-2.16；不是同款不要写入 |
| 烧录后黑屏 | 查看串口日志是否有 `BSP could not start the panel and touch`；检查 AXP2101 与 ALDO3 供电，必要时重新上电 |
| 触摸方向或位置不对 | 调整 `components/bsp_port/display_bsp.cpp` 中 `swap_xy`、`mirror_x`、`mirror_y`（当前为 `1/0/1`），重新编译 |
| 录音无声或只有单声道 | ES7210 的 TDM 通道顺序可能与下混假设不同，检查 `thread_mic.c` 的左右声道选择与增益 |
| 亮度调节无效果 | SH8601 使用 `0x51` 命令写亮度；若面板不响应，可改用初始化命令中的亮度寄存器或固定值 |
| Windows 提示 `AR1 READY 0` 或硬件初始化错误 | BSP、IMU、BLE 或语音至少一路初始化失败；看串口日志中的 `AIRREMOTE UI READY; IMU=? BLE=? MIC=? PMIC=?` |
| 蓝牙搜不到或配对失败 | 先看串口是否有 `BLE HID started` + `BLE advertising started`：缺前者说明 GATTS 回调未注册（见上文「蓝牙 HID 鼠标」），缺后者看 `Advertise: ...` 错误；出现 `HID start event missing, advertising anyway` 说明走了兜底。当前固件录音期间保持 BLE 连接 |
| 光标能连上但不移动 | 看屏幕是否显示“鼠标已开启”（校准完成）、板端是否 `BLE host connected`；用 `firmware/build/mouse_probe.py` 观察 Windows 侧光标与按键 |
| A/B 卡键 | 板端 `air_mouse.c` 每约 2 s 对账按键状态；若仍卡住，检查 BLE 是否断开（断开会复位按键并重发释放报告） |
| 听写失败 | 检查蓝牙桥接、VB-CABLE 和 Codex 麦克风设置，查看托盘面板的错误提示 |

## 安全

- 设备身份保存在 NVS，禁止上传 NVS 和整片 Flash 备份。
- `firmware/build/`、`firmware/managed_components/`、`firmware/sdkconfig` 都是生成内容，已在 `.gitignore` 中。
- 板端通过蓝牙传送录音，由 Windows 的 Codex 桥接脚本提交到选定会话。

## 工程结构（官方布局 + env 分离）

```
firmware/
├─ CMakeLists.txt / partitions.csv / sdkconfig.defaults
├─ main/                 # 仅入口编排（app_main.c）与依赖清单（idf_component.yml）
└─ components/
   ├─ bsp_board/         # 板级：显示/触摸/PMU/IMU/音频编解码适配（含 board_pins.h）
   ├─ app_mouse/         # QMI8658 陀螺仪 + BLE HID 鼠标
   ├─ app_ui/            # 主页、会话、鼠标、设置、待机
   ├─ app_voice/         # 旧版 TLS/WSS 语音代码
   ├─ app_provision/     # USB Serial/JTAG 配网与串口命令
   ├─ app_busy/          # 「板子正被某功能占用」的位掩码（待机计时只在这里放行）
   ├─ rtc_board/         # PCF85063A 实时时钟（I2C 0x51）与本地时间格式化
   └─ codec_board/       # 编解码板级配置（board_cfg.txt）
env/                     # 环境配置（gitignore）：ESP-IDF 5.5.5 + 工具链，见 env/README.md
```

## 功能 → 组件 → 文件对照

| 功能 | 组件 | 关键文件 |
| --- | --- | --- |
| 显示（SH8601 QSPI）/ 面板复位（ALDO3） | `bsp_board` | `display_bsp.cpp`、`board.cpp`、`include/board_pins.h` |
| 触摸（CST9217 I2C + INT/RST） | `bsp_board` | `display_bsp.cpp` |
| PMU/电池（AXP2101） | `bsp_board` | `power_bsp.cpp`（只动 ALDO3 面板复位轨） |
| IMU（QMI8658） | `bsp_board`/`app_mouse` | `board.cpp`（总线）、`app_mouse/air_mouse.c` |
| 实时时钟（PCF85063A、RTC 存 UTC、显示时区 `AR1Z`、掉电保持待实测） | `rtc_board` | `components/rtc_board/rtc_board.c`、`include/rtc_board.h` |
| 陀螺仪空中鼠标 / A-B 按键 | `app_mouse` | `air_mouse.c`、`air_mouse.h` |
| BLE HID（GATTS 回调、CCC 就绪、按键对账、release/resume） | `app_mouse` | `ble_mouse.c`、`ble_mouse.h` |
| LVGL UI（状态/Gyro/Voice/A/B、亮度息屏、左上角时钟、待机页） | `app_ui` | `components/app_ui/app_ui.c`、`components/app_ui/fonts/ui_font_standby_160.c` |
| 功能占用（语音/陀螺仪/串口命令，待机计时的唯一开关） | `app_busy` | `components/app_busy/app_busy.c`、`include/app_busy.h` |
| 会话和录音 | `app_mouse` / `app_ui` | `thread_link.c`、`thread_mic.c`、`thread_panel.c` |
| 配网 / 串口命令（`AR1?` / `AR1W` / `AR1T` / `AR1Z`） | `app_provision` | `provision.c`、`provision.h` |
| 音频编解码（ES8311/ES7210、I2S TDM） | `bsp_board`/`codec_board` | `codec_bsp.cpp`、`codec_board/` |

## 环境与构建

- **环境（env/，不进 git）**：ESP-IDF 5.5.5 + Espressif 工具链，说明见 [`../env/README.md`](../env/README.md)。
- 命令行：

```powershell
. .\env\activate.ps1
idf.py -C firmware build
idf.py -C firmware -p $port monitor
```

- VS Code：用 ESP-IDF 扩展打开 `firmware/` 作为工程，`idf.eimIdfJsonPath` 指向 `env/eim_idf.json`，`idf.currentSetup` 选择 env 的 setup。

## 显示引脚 A/B 变体（待实测确认）

`components/bsp_board/include/board_pins.h` 集中定义引脚。默认 **变体 A：LCD CS=GPIO15 / 触摸 INT=GPIO5**（社区同板实现与 09 示例默认值一致）。若实测黑屏，改 `sdkconfig.defaults`：

```
CONFIG_BOARD_LCD_PINS_VARIANT_B=y
```

即切到 **变体 B：CS=GPIO5 / INT=GPIO15**（官方 C6 2.06 BSP 用法），重新编译烧录即可，无需改其它代码。

## 审计

对照官方与社区同板实现的逐项审计、问题清单与 Go/No-Go 结论见
[`../docs/firmware-audit.md`](../docs/firmware-audit.md)。

## 开发环境与官方来源

IDF / 驱动组件的版本与官方下载链接（含 `env/` 准备步骤、`idf_component.yml` 实际解析版本）见
[`../docs/development-environment.md`](../docs/development-environment.md)。

$runtime = Join-Path $PSScriptRoot 'runtime'
$bridge = Join-Path $runtime 'thread_bridge.ps1'
$flashTool = Join-Path $runtime 'esptool.exe'
$image = Join-Path $runtime 'codex_air_remote.bin'
$partitions = Join-Path $runtime 'partition-table.bin'
$storage = Join-Path $env:LOCALAPPDATA 'CodexAirRemote'
$manifest = Get-Content (Join-Path $runtime 'manifest.json') -Raw | ConvertFrom-Json

function Get-BridgeState
{
    try
    {
        $event = [Threading.EventWaitHandle]::OpenExisting('Local\AirRemoteConnected')
        try
        {
            if ($event.WaitOne(0))
            {
                return 'connected'
            }
            return 'waiting'
        }
        finally
        {
            $event.Dispose()
        }
    }
    catch [Threading.WaitHandleCannotBeOpenedException]
    {
        return 'stopped'
    }
}

function Test-VoiceReady
{
    if (!('CablePlayback' -as [type]))
    {
        Add-Type -Path (Join-Path $runtime 'CablePlayback.cs')
    }

    return [CablePlayback]::Available()
}

function Get-VoiceStatus([bool] $ready = (Test-VoiceReady))
{
    $errorPath = Join-Path $storage 'voice-error.txt'

    if (!$ready)
    {
        return '未检测到 VB-CABLE。请在托盘面板点击“配置语音”，安装后重启电脑。'
    }
    if ([IO.File]::Exists($errorPath))
    {
        try
        {
            return '上次语音操作。' + [IO.File]::ReadAllText($errorPath)
        }
        catch [IO.IOException]
        {
            # 重新录音时，桥接可能刚清除上次的错误。
        }
    }

    return 'VB-CABLE 已检测到。请在 Codex 麦克风设置中选择 CABLE Output。'
}

function Start-Bridge
{
    if ((Get-BridgeState) -eq 'stopped')
    {
        $arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "{0}" -PanelService' -f $bridge
        $process = Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -ArgumentList $arguments -WindowStyle Hidden -PassThru
        try
        {
            if ($process.WaitForExit(700) -and $process.ExitCode -ne 0)
            {
                throw '蓝牙桥接启动失败。'
            }
        }
        finally
        {
            $process.Dispose()
        }
    }
}

function Stop-Bridge
{
    try
    {
        $event = [Threading.EventWaitHandle]::OpenExisting('Local\AirRemoteStop')
        try
        {
            $null = $event.Set()
        }
        finally
        {
            $event.Dispose()
        }
    }
    catch [Threading.WaitHandleCannotBeOpenedException]
    {
        return
    }
}

function Get-UsbPort
{
    $ports = @(Get-CimInstance Win32_SerialPort | Where-Object PNPDeviceID -Match 'VID_303A&PID_1001')
    if ($ports.Count -gt 1)
    {
        throw '检测到多块开发板，请只保留一块 USB 设备。'
    }
    if ($ports.Count)
    {
        return $ports[0].DeviceID
    }
}

function Get-Status
{
    $ready = Test-VoiceReady

    return @{
        usb = Get-UsbPort
        bridge = Get-BridgeState
        voice = Get-VoiceStatus $ready
        voiceReady = $ready
        firmware = $manifest.firmware
        tz = [int][DateTimeOffset]::Now.Offset.TotalMinutes
    }
}

function Read-Reply($serial, [string] $request, [string] $expected)
{
    $serial.Write($request + "`n")
    $timer = [Diagnostics.Stopwatch]::StartNew()
    while ($timer.ElapsedMilliseconds -lt 3500)
    {
        try
        {
            $line = $serial.ReadLine().Trim()
            if ($line -match $expected)
            {
                return $line
            }
            if ($line -eq 'AR1 WIFI INVALID')
            {
                throw '开发板拒绝了 Wi-Fi 参数，请检查网络名称和密码的字节长度。'
            }
            if ($line -eq 'AR1 WIFI STORE FAILED')
            {
                throw '开发板未能将 Wi-Fi 配置写入 NVS。'
            }
            if ($line -match '^AR1[ZT] ERR')
            {
                throw '开发板拒绝校时请求。'
            }
        }
        catch [TimeoutException]
        {
            if ($request -eq 'AR1?')
            {
                $serial.Write("AR1?`n")
            }
        }
    }
    throw '开发板未响应，请检查 USB 数据线和固件。'
}

function Invoke-Board([string] $port, [int] $zone, [bool] $sync, [string] $wifi, [string] $expected)
{
    $serial = [IO.Ports.SerialPort]::new($port, 115200)
    try
    {
        $serial.ReadTimeout = 350
        $serial.WriteTimeout = 1000
        $serial.Open()
        $ready = Read-Reply $serial 'AR1?' '^AR1 READY [0-7] [0-9a-fA-F]{12}$'
        if ($expected -and $ready -ne $expected)
        {
            throw '开发板身份已变化，请重新扫描。'
        }
        if ($wifi)
        {
            $null = Read-Reply $serial $wifi '^AR1 WIFI OK$'
        }
        if ($sync)
        {
            $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
            $null = Read-Reply $serial "AR1T $now" "^AR1T OK $now$"
            $null = Read-Reply $serial "AR1Z $zone" "^AR1Z OK $zone$"
        }

        return $ready
    }
    finally
    {
        $serial.Dispose()
    }
}

function Invoke-Esp([string] $port, [string[]] $arguments)
{
    $info = [Diagnostics.ProcessStartInfo]::new()
    $info.FileName = $flashTool
    $info.Arguments = "--chip esp32c6 --port $port --baud 460800 " + ($arguments -join ' ')
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $process = [Diagnostics.Process]::Start($info)
    try
    {
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        if (!$process.WaitForExit(55000))
        {
            $process.Kill()
            $process.WaitForExit()
            throw '串口操作超时，请重新连接开发板。'
        }
        if ($process.ExitCode -ne 0)
        {
            throw "烧录工具执行失败（$($arguments[0])），请检查 USB 连接。"
        }
        $null = $stdout.Result
        $null = $stderr.Result
    }
    finally
    {
        $process.Dispose()
    }
}

function Get-Digest([string] $path)
{
    $hash = [Security.Cryptography.SHA256]::Create()
    $stream = $null
    try
    {
        $stream = [IO.File]::OpenRead($path)
        return [BitConverter]::ToString($hash.ComputeHash($stream)).Replace('-', '')
    }
    finally
    {
        if ($stream)
        {
            $stream.Dispose()
        }
        $hash.Dispose()
    }
}

function Test-Bundle
{
    foreach ($name in 'esptool.exe', 'partition-table.bin', 'codex_air_remote.bin', 'thread_bridge.ps1', 'AirRemoteAudio.cs', 'CablePlayback.cs', 'desktop_dictation.ps1')
    {
        if (!$manifest.files.PSObject.Properties[$name])
        {
            throw '插件缺少运行组件，请重新安装完整安装包。'
        }
    }
    foreach ($file in $manifest.files.PSObject.Properties)
    {
        $path = Join-Path $runtime $file.Name
        if ((Get-Digest $path) -ne $file.Value)
        {
            throw '插件内置文件校验失败，请重新安装。'
        }
    }
}

function Update-Board([string] $port, [bool] $write)
{
    Test-Bundle
    $folder = Join-Path $storage ('backup-' + (Get-Date -Format 'yyyyMMdd-HHmmss-fff'))
    $null = New-Item -ItemType Directory -Path $folder -Force
    $backup = Join-Path $folder 'nvs.bin'
    $table = Join-Path $folder 'layout.bin'
    Invoke-Esp $port @('read-flash', '0x9000', '0x104000', ('"' + $backup + '"'))
    if ((Get-Item -LiteralPath $backup).Length -ne 0x104000)
    {
        throw 'NVS 备份长度异常。'
    }
    Invoke-Esp $port @('verify-flash', '0x9000', ('"' + $backup + '"'))
    if (!$write)
    {
        return "备份已验证并保存至 $folder"
    }
    Invoke-Esp $port @('read-flash', '0x8000', '0xc00', ('"' + $table + '"'))
    if ((Get-Digest $table) -ne (Get-Digest $partitions))
    {
        throw '分区表与内置固件不匹配，已停止更新。'
    }
    if ((Get-UsbPort) -ne $port)
    {
        throw 'USB 设备已变化，请重新扫描。'
    }
    try
    {
        Invoke-Esp $port @('write-flash', '--flash-mode', 'dio', '--flash-freq', '80m',
            '--flash-size', '16MB', '0x200000', ('"' + $image + '"'))
    }
    finally
    {
        Invoke-Esp $port @('verify-flash', '0x9000', ('"' + $backup + '"'))
    }
    Invoke-Esp $port @('verify-flash', '0x200000', ('"' + $image + '"'))
    Start-Sleep -Seconds 3
    if ((Invoke-Board $port 0 $false) -notmatch '^AR1 READY 7 ')
    {
        throw '固件已写入，部分硬件尚未就绪。'
    }
    return '固件和 NVS 校验通过，开发板已启动。'
}

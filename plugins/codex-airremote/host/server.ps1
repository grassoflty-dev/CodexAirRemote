$ErrorActionPreference = 'Stop'
$encoding = [Text.UTF8Encoding]::new($false)
[Console]::InputEncoding = $encoding
[Console]::OutputEncoding = $encoding
. (Join-Path $PSScriptRoot 'device.ps1')
. (Join-Path $PSScriptRoot 'actions.ps1')

$uri = 'ui://airremote/device.html'
$mime = 'text/html;profile=mcp-app'
$resource = @{uri = $uri; name = 'Codex Air Remote'; mimeType = $mime}
$panelTool = @{
    name = 'open_panel'
    description = '打开 Codex Air Remote 设备面板，自动启动蓝牙桥接。'
    inputSchema = @{type = 'object'; properties = @{}}
    _meta = @{ui = @{resourceUri = $uri}; 'openai/outputTemplate' = $uri}
}
$actionTool = @{
    name = 'device_action'
    description = '由面板上的按钮操作开发板。'
    inputSchema = @{
        type = 'object'
        properties = @{
            action = @{type = 'string'; enum = @('scan', 'start', 'stop', 'pair', 'sync', 'backup', 'prepare', 'flash', 'wifi')}
            port = @{type = 'string'; pattern = '^COM[0-9]+$'}
            zone = @{type = 'integer'; minimum = -720; maximum = 840}
            token = @{type = 'string'}
        }
        required = @('action')
        additionalProperties = $false
    }
    _meta = @{ui = @{visibility = @('app')}}
}

$usbPortSchema = @{type = 'string'; pattern = '^COM[0-9]+$'; description = '可选目标串口，默认使用唯一检测到的板卡。'}
$deviceTools = @(
    @{
        name = 'device_status'; description = '扫描 Air Remote，查询 USB 端口、蓝牙桥接、虚拟麦克风、内置固件和本机时区。'
        inputSchema = @{type = 'object'; properties = @{}; additionalProperties = $false}
        annotations = @{readOnlyHint = $true; destructiveHint = $false; openWorldHint = $false}
    }
    @{
        name = 'bridge_control'; description = '按用户要求启动或停止 Air Remote 蓝牙桥接，或打开 Windows 蓝牙配对设置。'
        inputSchema = @{
            type = 'object'; additionalProperties = $false; required = @('action')
            properties = @{action = @{type = 'string'; enum = @('start', 'stop', 'pair')}}
        }
        annotations = @{readOnlyHint = $false; destructiveHint = $false; openWorldHint = $false}
    }
    @{
        name = 'sync_clock'; description = '通过 USB 将电脑当前时间和指定时区写入开发板。未指定时区时使用电脑当前时区。'
        inputSchema = @{
            type = 'object'; additionalProperties = $false
            properties = @{
                port = $usbPortSchema
                zone = @{type = 'integer'; minimum = -720; maximum = 840; description = 'UTC 偏移分钟数，例如 UTC+8 为 480。'}
            }
        }
        annotations = @{readOnlyHint = $false; destructiveHint = $false; openWorldHint = $false}
    }
    @{
        name = 'backup_nvs'; description = '备份开发板 NVS 到本机并校验，返回保存位置。备份可能包含凭据，禁止读取或上传其内容。'
        inputSchema = @{type = 'object'; properties = @{port = $usbPortSchema}; additionalProperties = $false}
        annotations = @{readOnlyHint = $false; destructiveHint = $false; openWorldHint = $false}
    }
    @{
        name = 'configure_wifi'; description = '通过 USB 保存开发板 Wi-Fi 配置。仅在本机窗口输入密码，禁止在对话或工具参数中提供密码。不会改变电脑网络。'
        inputSchema = @{
            type = 'object'; additionalProperties = $false
            properties = @{port = $usbPortSchema; ssid = @{type = 'string'; maxLength = 32; description = '可选 Wi-Fi 名称。'}}
        }
        annotations = @{readOnlyHint = $false; destructiveHint = $true; openWorldHint = $false}
    }
    @{
        name = 'flash_firmware'; description = '仅在用户明确要求烧录时使用。须在本机确认，先备份 NVS 并校验分区表，再烧录内置 C6 应用镜像并校验。'
        inputSchema = @{type = 'object'; properties = @{port = $usbPortSchema}; additionalProperties = $false}
        annotations = @{readOnlyHint = $false; destructiveHint = $true; openWorldHint = $false}
    }
)

function Start-Tray
{
    if (!(Get-Process -Name ChatGPT -ErrorAction SilentlyContinue))
    {
        return
    }
    $trayFile = Join-Path $PSScriptRoot 'tray.ps1'
    $arguments = '-NoProfile -NonInteractive -STA -ExecutionPolicy Bypass -File "{0}"' -f $trayFile

    try
    {
        $mutex = [Threading.Mutex]::OpenExisting('Local\AirRemoteTray')
        $mutex.Dispose()
    }
    catch [Threading.WaitHandleCannotBeOpenedException]
    {
        $shell = New-Object -ComObject Shell.Application

        try
        {
            $shell.ShellExecute((Join-Path $PSHOME 'powershell.exe'), $arguments, $PSScriptRoot, 'open', 0)
        }
        finally
        {
            $null = [Runtime.InteropServices.Marshal]::ReleaseComObject($shell)
        }
    }
}

function Invoke-ConversationTool($params)
{
    $tool = $deviceTools | Where-Object name -eq $params.name
    $inputArgs = $params.arguments
    $request = @{port = $inputArgs.port}
    $status = $null

    if (!$tool)
    {
        throw '未知工具。'
    }
    foreach ($property in $inputArgs.PSObject.Properties.Name)
    {
        if (!$tool.inputSchema.properties.ContainsKey($property))
        {
            throw '该工具不接受此参数。'
        }
    }
    if ($params.name -eq 'device_status')
    {
        return Invoke-Action @{action = 'scan'}
    }
    if ($params.name -eq 'bridge_control')
    {
        if ($inputArgs.action -notin 'start', 'stop', 'pair')
        {
            throw '请选择启动、停止或打开蓝牙设置。'
        }

        return Invoke-Action @{action = $inputArgs.action}
    }
    if (!$request.port)
    {
        $request.port = Get-UsbPort
    }
    if (!$request.port)
    {
        throw '请先使用 USB 数据线连接开发板。'
    }
    switch ($params.name)
    {
        'sync_clock'
        {
            $request.action = 'sync'
            $request.zone = [int][DateTimeOffset]::Now.Offset.TotalMinutes
            if ($null -ne $inputArgs.zone)
            {
                if ($inputArgs.zone -isnot [int] -and $inputArgs.zone -isnot [long])
                {
                    throw 'UTC 偏移须为整数分钟。'
                }
                $request.zone = $inputArgs.zone
            }
        }
        'backup_nvs'
        {
            $request.action = 'backup'
        }
        'configure_wifi'
        {
            $request.action = 'wifi'
            $request.ssid = $inputArgs.ssid
        }
        'flash_firmware'
        {
            $request.action = 'prepare'
            $status = Invoke-Action $request
            Add-Type -AssemblyName System.Windows.Forms
            $answer = [Windows.Forms.MessageBox]::Show(
                "Codex 请求将 $($request.port) 的应用固件更新至 $($status.firmware)。将先备份 NVS 并核对分区表。是否继续？",
                'Air Remote · 确认烧录', 'YesNo', 'Warning', 'Button2', 'DefaultDesktopOnly')
            if ($answer -ne 'Yes')
            {
                $script:ticket = $null
                $status.Remove('token')
                $status.message = '已取消烧录。'

                return $status
            }
            $request.action = 'flash'
            $request.token = $status.token
        }
    }

    return Invoke-Action $request
}

function Invoke-Tool($params)
{
    if ($params.name -eq 'open_panel')
    {
        Test-Bundle
        Start-Bridge
        $status = Get-Status
    }
    elseif ($params.name -eq 'device_action')
    {
        $status = Invoke-Action $params.arguments
    }
    else
    {
        $status = Invoke-ConversationTool $params
    }
    $summary = 'Codex Air Remote'
    if ($status.message)
    {
        $summary = $status.message
    }
    elseif ($params.name -ne 'open_panel')
    {
        $summary = "USB $($status.usb) · 蓝牙桥接 $($status.bridge) · 内置固件 $($status.firmware)"
        if ($status.voice)
        {
            $summary += " · $($status.voice)"
        }
    }

    return @{
        content = @(@{type = 'text'; text = $summary})
        structuredContent = $status
    }
}

function Invoke-Request($request)
{
    switch ($request.method)
    {
        'initialize'
        {
            Start-Tray

            return @{
                protocolVersion = $request.params.protocolVersion
                capabilities = @{tools = @{}; resources = @{}}
                serverInfo = @{name = 'codex-airremote'; version = '1.4.2'}
            }
        }
        'ping' { return @{} }
        'tools/list' { return @{tools = @($panelTool, $actionTool) + $deviceTools} }
        'resources/list' { return @{resources = @($resource)} }
        'resources/templates/list' { return @{resourceTemplates = @()} }
        'resources/read'
        {
            if ($request.params.uri -ne $uri)
            {
                throw '未知资源。'
            }
            $html = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'panel.html'))
            return @{contents = @(@{uri = $uri; mimeType = $mime; text = $html})}
        }
        'tools/call' { return Invoke-Tool $request.params }
        default { throw '不支持的请求。' }
    }
}

while ($null -ne ($line = [Console]::ReadLine()))
{
    $reply = @{jsonrpc = '2.0'; id = $null}
    try
    {
        $request = ConvertFrom-Json -InputObject $line
        if (!$request.PSObject.Properties['id'])
        {
            continue
        }
        $reply.id = $request.id
        $reply.result = Invoke-Request $request
    }
    catch
    {
        if ($request.method -eq 'tools/call')
        {
            $reply.result = @{isError = $true; content = @(@{type = 'text'; text = $_.Exception.Message})}
        }
        else
        {
            $reply.error = @{code = -32601; message = $_.Exception.Message}
        }
    }
    [Console]::WriteLine((ConvertTo-Json -InputObject $reply -Depth 14 -Compress))
}

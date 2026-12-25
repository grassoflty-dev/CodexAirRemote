$ErrorActionPreference = 'Stop'
$encoding = [Text.UTF8Encoding]::new($false)
[Console]::InputEncoding = $encoding
[Console]::OutputEncoding = $encoding
. (Join-Path $PSScriptRoot 'device.ps1')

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
            action = @{type = 'string'; enum = @('scan', 'start', 'stop', 'pair', 'sync', 'backup', 'prepare', 'flash')}
            port = @{type = 'string'; pattern = '^COM[0-9]+$'}
            zone = @{type = 'integer'; minimum = -720; maximum = 840}
            token = @{type = 'string'}
        }
        required = @('action')
        additionalProperties = $false
    }
    _meta = @{ui = @{visibility = @('app')}}
}
$ticket = $null

function Invoke-Action($argsIn)
{
    $action = $argsIn.action
    $port = $argsIn.port
    $message = ''
    if ($action -notin 'flash', 'scan')
    {
        $script:ticket = $null
    }
    if ($action -in 'sync', 'backup', 'prepare', 'flash')
    {
        if ($port -notmatch '^COM[0-9]+$' -or (Get-UsbPort) -ne $port)
        {
            throw '请重新扫描 USB 设备。'
        }
    }
    switch ($action)
    {
        'scan' {}
        'start' { Start-Bridge }
        'stop' { Stop-Bridge }
        'pair' { Start-Process 'ms-settings:bluetooth' }
        'sync'
        {
            $zone = [int]$argsIn.zone
            if ($null -eq $argsIn.zone -or $zone -lt -720 -or $zone -gt 840)
            {
                throw '时区偏移范围为 -720 至 840 分钟。'
            }
            $null = Invoke-Board $port $zone $true
            $message = '开发板时间和时区已更新。'
        }
        'prepare'
        {
            Test-Bundle
            $ready = Invoke-Board $port 0 $false
            $script:ticket = @{
                port = $port; device = $ready; key = [guid]::NewGuid().ToString()
                expires = [DateTime]::UtcNow.AddMinutes(2)
            }
        }
        'backup' { $message = Update-Board $port $false }
        'flash'
        {
            $previous = $script:ticket
            $script:ticket = $null
            if (!$previous -or $previous.key -ne $argsIn.token -or $previous.port -ne $port -or
                $previous.expires -lt [DateTime]::UtcNow -or $previous.device -ne (Invoke-Board $port 0 $false))
            {
                throw '设备或确认状态已变化，请重新确认。'
            }
            $message = Update-Board $port $true
        }
        default { throw '未知操作。' }
    }
    $status = Get-Status
    $status.message = $message
    if ($action -eq 'prepare')
    {
        $status.token = $script:ticket.key
    }
    return $status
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
        throw '未知工具。'
    }
    return @{
        content = @(@{type = 'text'; text = 'Codex Air Remote'})
        structuredContent = $status
    }
}

function Invoke-Request($request)
{
    switch ($request.method)
    {
        'initialize'
        {
            return @{
                protocolVersion = $request.params.protocolVersion
                capabilities = @{tools = @{}; resources = @{}}
                serverInfo = @{name = 'codex-airremote'; version = '1.0.0'}
            }
        }
        'ping' { return @{} }
        'tools/list' { return @{tools = @($panelTool, $actionTool)} }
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

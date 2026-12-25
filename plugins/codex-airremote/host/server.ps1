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
            Start-Tray

            return @{
                protocolVersion = $request.params.protocolVersion
                capabilities = @{tools = @{}; resources = @{}}
                serverInfo = @{name = 'codex-airremote'; version = '1.1.1'}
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

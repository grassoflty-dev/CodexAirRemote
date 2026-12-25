. (Join-Path $PSScriptRoot 'wifi.ps1')
$ticket = $null

function Invoke-DeviceAction($argsIn)
{
    $action = $argsIn.action
    $port = $argsIn.port
    $message = ''
    if ($action -notin 'flash', 'scan')
    {
        $script:ticket = $null
    }
    if ($action -in 'sync', 'backup', 'prepare', 'flash', 'wifi')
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
        'wifi'
        {
            $message = Set-BoardWifi $port $argsIn.ssid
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
    if ($action -eq 'sync')
    {
        $status.tz = $zone
    }
    if ($action -eq 'prepare')
    {
        $status.token = $script:ticket.key
    }

    return $status
}

function Invoke-Action($argsIn)
{
    if ($argsIn.action -notin 'sync', 'prepare', 'backup', 'flash', 'wifi')
    {
        return Invoke-DeviceAction $argsIn
    }
    $mutex = [Threading.Mutex]::new($false, 'Local\AirRemoteUsb')
    $owned = $false

    try
    {
        try
        {
            $owned = $mutex.WaitOne(0)
        }
        catch [Threading.AbandonedMutexException]
        {
            $owned = $true
        }
        if (!$owned)
        {
            throw 'USB 正在使用，请等待当前操作完成。'
        }

        return Invoke-DeviceAction $argsIn
    }
    finally
    {
        if ($owned)
        {
            $mutex.ReleaseMutex()
        }
        $mutex.Dispose()
    }
}

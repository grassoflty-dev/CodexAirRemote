# Windows PowerShell 5.1 通过 WinRT 枚举已配对设备，并按 USB 返回的地址查找首次配对目标。
Add-Type -AssemblyName System.Runtime.WindowsRuntime

function Wait-Result($operation, [type] $type, [int] $timeout = 10000, $device = $null)
{
    $method = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
        $_.Name -eq 'AsTask' -and $_.IsGenericMethod -and $_.GetParameters().Count -eq 2 -and
        $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' -and
        $_.GetParameters()[1].ParameterType -eq [Threading.CancellationToken]
    } | Select-Object -First 1
    $cancel = [Threading.CancellationTokenSource]::new()

    try
    {
        $task = $method.MakeGenericMethod($type).Invoke($null, @($operation, $cancel.Token))
        $timer = [Diagnostics.Stopwatch]::StartNew()
        $wait = if ($device) { 250 } else { $timeout }

        while (!$task.Wait($wait))
        {
            if ($device -and $device.ConnectionStatus -ne 'Connected')
            {
                $cancel.Cancel()
                throw '蓝牙链路已断开。'
            }
            if ($timer.ElapsedMilliseconds -ge $timeout)
            {
                $cancel.Cancel()
                throw '蓝牙操作超时，请确认开发板已开机并在附近。'
            }
        }

        return $task.Result
    }
    finally
    {
        $cancel.Dispose()
    }
}

function Get-PairedBoards
{
    $selector = [Windows.Devices.Bluetooth.BluetoothLEDevice,Windows.Devices.Bluetooth,ContentType=WindowsRuntime]::GetDeviceSelectorFromPairingState($true)
    $found = [Windows.Devices.Enumeration.DeviceInformation,Windows.Devices.Enumeration,ContentType=WindowsRuntime]::FindAllAsync($selector)
    $devices = Wait-Result $found ([Windows.Devices.Enumeration.DeviceInformationCollection,Windows.Devices.Enumeration,ContentType=WindowsRuntime])

    return $devices | Where-Object Name -eq 'Codex Air Remote'
}

function Get-Board
{
    $boards = @(Get-PairedBoards)

    if ($boards.Count -ne 1)
    {
        throw "需要唯一的已配对 Codex Air Remote，当前有 $($boards.Count) 台。"
    }

    return $boards[0]
}

function Find-BoardByAddress([string] $address)
{
    $number = [Convert]::ToUInt64($address, 16)
    $type = [Windows.Devices.Bluetooth.BluetoothLEDevice,Windows.Devices.Bluetooth,ContentType=WindowsRuntime]
    $device = Wait-Result ($type::FromBluetoothAddressAsync($number)) $type
    $selector = $null
    $found = $null
    $devices = $null
    $matches = $null

    if ($device)
    {
        try
        {
            if ($device.Name -eq 'Codex Air Remote')
            {
                return $device.DeviceInformation
            }
        }
        finally
        {
            ([IDisposable]$device).Dispose()
        }
    }
    $selector = $type::GetDeviceSelectorFromBluetoothAddress($number)
    $found = [Windows.Devices.Enumeration.DeviceInformation,Windows.Devices.Enumeration,ContentType=WindowsRuntime]::FindAllAsync($selector)
    $devices = Wait-Result $found ([Windows.Devices.Enumeration.DeviceInformationCollection,Windows.Devices.Enumeration,ContentType=WindowsRuntime]) 20000
    $matches = @($devices | Where-Object Name -eq 'Codex Air Remote')
    if ($matches.Count -ne 1)
    {
        throw '找不到与 USB 地址匹配的开发板，请检查蓝牙并确认开发板已离开另一台电脑的连接范围。'
    }

    return $matches[0]
}

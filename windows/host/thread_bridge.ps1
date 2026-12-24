param([switch] $Check, [switch] $ListDevices, [switch] $Probe)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Runtime.WindowsRuntime, System.Drawing
$utf8 = [Text.UTF8Encoding]::new($false)
$serviceId = [guid]'868c9bf4-4833-41b8-9624-7cd000000002'
$valueId = [guid]'868c9bf5-4833-41b8-9624-7cd000000002'
$root = Join-Path (Get-AppxPackage OpenAI.Codex).InstallLocation 'app'
$server = $null
$sequence = 0
$threads = @()
$target = $null
$recording = $null
$lastRequest = $null
$lastPage = $null

function Wait-Result($operation, [type] $type)
{
    $method = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
        $_.Name -eq 'AsTask' -and $_.IsGenericMethod -and $_.GetParameters().Count -eq 1 -and
        $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
    } | Select-Object -First 1
    $task = $method.MakeGenericMethod($type).Invoke($null, @($operation))
    if (!$task.Wait(10000))
    {
        $operation.Cancel()
        throw 'Bluetooth operation timed out'
    }
    return $task.Result
}

function Get-Board
{
    $selector = [Windows.Devices.Bluetooth.BluetoothLEDevice,Windows.Devices.Bluetooth,ContentType=WindowsRuntime]::GetDeviceSelectorFromPairingState($true)
    $found = [Windows.Devices.Enumeration.DeviceInformation,Windows.Devices.Enumeration,ContentType=WindowsRuntime]::FindAllAsync($selector)
    $devices = Wait-Result $found ([Windows.Devices.Enumeration.DeviceInformationCollection,Windows.Devices.Enumeration,ContentType=WindowsRuntime])
    $boards = @($devices | Where-Object Name -eq 'Codex Air Remote')
    if ($boards.Count -ne 1)
    {
        throw "Expected one paired Codex Air Remote, found $($boards.Count)"
    }
    return $boards[0]
}

function Invoke-Rpc([string] $method, $params)
{
    $script:sequence++
    $message = @{id = $sequence; method = $method; params = $params} | ConvertTo-Json -Compress -Depth 6
    $server.StandardInput.WriteLine($message)
    do
    {
        $line = $server.StandardOutput.ReadLineAsync()
        if (!$line.Wait(5000) -or !$line.Result)
        {
            throw 'Codex server unavailable'
        }
        $response = $line.Result | ConvertFrom-Json
    } while ($response.id -ne $sequence)
    if ($response.error)
    {
        throw "Codex request failed: $method"
    }
    return $response.result
}

function Start-Server
{
    $settings = [Diagnostics.ProcessStartInfo]::new((Join-Path $root 'resources\codex.exe'), 'app-server --listen stdio://')
    $settings.UseShellExecute = $false
    $settings.CreateNoWindow = $true
    $settings.RedirectStandardInput = $true
    $settings.RedirectStandardOutput = $true
    $settings.StandardOutputEncoding = $utf8
    $script:server = [Diagnostics.Process]::Start($settings)
    $null = Invoke-Rpc 'initialize' @{clientInfo = @{name = 'airremote'; version = '1.0'}}
    $server.StandardInput.WriteLine('{"method":"initialized","params":{}}')
}

function Get-Threads
{
    $cursor = $null
    do
    {
        $params = @{limit = 100; archived = $false}
        if ($cursor)
        {
            $params.cursor = $cursor
        }
        $result = Invoke-Rpc 'thread/list' $params
        foreach ($item in $result.data)
        {
            if (!$item.ephemeral -and !$item.parentThreadId -and !$item.agentRole)
            {
                $item
            }
        }
        $cursor = $result.nextCursor
    } while ($cursor)
}

function Get-State($item)
{
    if ($item.status.activeFlags -contains 'waitingOnApproval' -or $item.status.activeFlags -contains 'waitingOnUserInput')
    {
        return '等待确认'
    }
    $turns = Invoke-Rpc 'thread/turns/list' @{
        threadId = $item.id; limit = 1; sortDirection = 'desc'; itemsView = 'notLoaded'
    }
    if (!$turns.data.Count)
    {
        return '待提问'
    }
    switch ($turns.data[0].status)
    {
        'inProgress' { return '回答中' }
        'completed' { return '回答完成' }
        'interrupted' { return '已中断' }
        'failed' { return '回答失败' }
        default { return '状态未知' }
    }
}

function Get-TitleImage($item, [bool] $center)
{
    $bitmap = [Drawing.Bitmap]::new(400, 48)
    $graphics = [Drawing.Graphics]::FromImage($bitmap)
    $format = [Drawing.StringFormat]::new()
    $size = 18
    if ($center)
    {
        $size = 24
    }
    $font = [Drawing.Font]::new('Microsoft YaHei UI', $size, [Drawing.FontStyle]::Regular, [Drawing.GraphicsUnit]::Pixel)
    $small = [Drawing.Font]::new('Microsoft YaHei UI', 15, [Drawing.FontStyle]::Regular, [Drawing.GraphicsUnit]::Pixel)
    try
    {
        $format.Alignment = 'Center'
        $format.Trimming = 'EllipsisCharacter'
        $format.FormatFlags = 'NoWrap'
        $graphics.Clear([Drawing.Color]::Black)
        $graphics.TextRenderingHint = 'SingleBitPerPixelGridFit'
        $title = $item.name
        if (!$title)
        {
            $title = '未命名会话'
        }
        $graphics.DrawString($title, $font, [Drawing.Brushes]::White, [Drawing.RectangleF]::new(0, 0, 400, 30), $format)
        $graphics.DrawString((Get-State $item), $small, [Drawing.Brushes]::White, [Drawing.RectangleF]::new(0, 29, 400, 19), $format)
        $packed = $bitmap.Clone([Drawing.Rectangle]::new(0, 0, 400, 48), [Drawing.Imaging.PixelFormat]::Format1bppIndexed)
        try
        {
            $data = $packed.LockBits([Drawing.Rectangle]::new(0, 0, 400, 48), 'ReadOnly', 'Format1bppIndexed')
            try
            {
                $bytes = [byte[]]::new(2400)
                for ($y = 0; $y -lt 48; $y++)
                {
                    $line = [IntPtr]::Add($data.Scan0, $y * $data.Stride)
                    [Runtime.InteropServices.Marshal]::Copy($line, $bytes, $y * 25, 25)
                    [Runtime.InteropServices.Marshal]::Copy([IntPtr]::Add($line, 25), $bytes, 1200 + $y * 25, 25)
                }
                return ,$bytes
            }
            finally
            {
                $packed.UnlockBits($data)
            }
        }
        finally
        {
            $packed.Dispose()
        }
    }
    finally
    {
        $small.Dispose()
        $font.Dispose()
        $format.Dispose()
        $graphics.Dispose()
        $bitmap.Dispose()
    }
}

function Get-Page([int] $index)
{
    if (!$threads.Count)
    {
        return @{flags = 0; data = [byte[]]::new(0)}
    }
    if ($index -ge $threads.Count)
    {
        return @{flags = 8; data = [byte[]]::new(0)}
    }
    $flags = 0
    $bytes = [byte[]]::new(7200)
    for ($row = 0; $row -lt 3; $row++)
    {
        $position = $index + $row - 1
        if ($position -ge 0 -and $position -lt $threads.Count)
        {
            $image = Get-TitleImage $threads[$position] ($row -eq 1)
            [Array]::Copy($image, 0, $bytes, $row * 2400, 2400)
            if ($row -eq 0)
            {
                $flags += 1
            }
            if ($row -eq 2)
            {
                $flags += 2
            }
        }
    }
    return @{flags = $flags; data = $bytes}
}

function Invoke-Control([int] $command, [int] $index)
{
    if ($recording -and $command -in 1, 2, 3)
    {
        throw 'Cancel the active recording first'
    }
    if ($command -eq 1)
    {
        $script:threads = @(Get-Threads)
        $script:target = $null
    }
    if ($command -in 1, 2, 7)
    {
        if ($command -ne 1 -and !$threads.Count)
        {
            return @{flags = 8; data = [byte[]]::new(0)}
        }
        $page = Get-Page $index
        if ($command -eq 7 -and $lastPage -and $page.data.Length -and
            [System.Collections.StructuralComparisons]::StructuralEqualityComparer.Equals($page.data, $lastPage.data))
        {
            return @{flags = 32; data = [byte[]]::new(0)}
        }
        $script:lastPage = $page
        return $page
    }
    $reply = @{flags = 0; data = [byte[]]::new(0)}
    if ($index -ge $threads.Count)
    {
        $reply.flags = 8
        return $reply
    }
    $item = $threads[$index]
    if (!$item -or ($command -ne 3 -and $target -ne $item.id))
    {
        $reply.flags = 8
        return $reply
    }
    if ($command -eq 3)
    {
        $script:target = $null
        $id = [guid]::Parse($item.id)
        Start-Process -FilePath (Join-Path $root 'Codex.exe') -ArgumentList "codex://threads/$id"
        $script:target = $item.id
        return $reply
    }
    $operation = @{4 = 'Start'; 5 = 'Send'; 6 = 'Cancel'}[$command]
    if (!$operation -or ($command -eq 4) -eq [bool]$recording)
    {
        throw 'Invalid dictation state'
    }
    $options = @{Operation = $operation}
    if ($recording)
    {
        $options.Window = $recording.window
        $options.Recording = $recording.recording
    }
    if ($command -ne 6)
    {
        $current = @(Get-Threads | Where-Object name -eq $item.name)
        if ($current.Count -ne 1 -or $current[0].id -ne $item.id)
        {
            throw 'Thread changed or title is ambiguous'
        }
        if (!$item.name)
        {
            throw 'Thread title is ambiguous'
        }
        $options.ExpectedTitle = $item.name
    }
    $result = & (Join-Path $PSScriptRoot 'dictation.ps1') @options | ConvertFrom-Json
    if ($command -eq 4)
    {
        $script:recording = $result
        $reply.flags = 16
    }
    else
    {
        $script:recording = $null
    }
    return $reply
}

function Write-Reply($characteristic, [uint32] $id, $reply)
{
    $length = $reply.data.Length
    $capacity = [Math]::Min(500, [int]$characteristic.Service.Session.MaxPduSize - 11)
    if ($capacity -le 0)
    {
        throw 'Invalid BLE MTU'
    }
    $offset = 0
    do
    {
        $size = [Math]::Min($capacity, $length - $offset)
        $writer = [Windows.Storage.Streams.DataWriter,Windows.Storage.Streams,ContentType=WindowsRuntime]::new()
        try
        {
            $writer.WriteUInt32($id)
            $writer.WriteUInt16($offset)
            $count = 0
            if ($length)
            {
                $count = 3
            }
            $writer.WriteByte($count)
            $writer.WriteByte($reply.flags)
            if ($size)
            {
                $writer.WriteBytes($reply.data[$offset..($offset + $size - 1)])
            }
            $result = Wait-Result ($characteristic.WriteValueAsync($writer.DetachBuffer(), 'WriteWithResponse')) ([Windows.Devices.Bluetooth.GenericAttributeProfile.GattCommunicationStatus,Windows.Devices.Bluetooth,ContentType=WindowsRuntime])
            if ($result -ne 'Success')
            {
                throw 'BLE write failed'
            }
        }
        finally
        {
            $writer.Dispose()
        }
        $offset += $size
    } while ($offset -lt $length)
}

function Connect-Board
{
    $board = Get-Board
    $device = Wait-Result ([Windows.Devices.Bluetooth.BluetoothLEDevice]::FromIdAsync($board.Id)) ([Windows.Devices.Bluetooth.BluetoothLEDevice])
    $service = $null
    $subscription = $null
    try
    {
        $result = Wait-Result ($device.GetGattServicesForUuidAsync($serviceId, 'Uncached')) ([Windows.Devices.Bluetooth.GenericAttributeProfile.GattDeviceServicesResult,Windows.Devices.Bluetooth,ContentType=WindowsRuntime])
        if ($result.Status -ne 'Success' -or !$result.Services.Count)
        {
            throw 'Codex BLE service unavailable'
        }
        $service = $result.Services[0]
        $result = Wait-Result ($service.GetCharacteristicsForUuidAsync($valueId, 'Uncached')) ([Windows.Devices.Bluetooth.GenericAttributeProfile.GattCharacteristicsResult,Windows.Devices.Bluetooth,ContentType=WindowsRuntime])
        $characteristic = $result.Characteristics[0]
        if (!$characteristic)
        {
            throw 'Codex characteristic unavailable'
        }
        if (!$Probe)
        {
            $subscription = Register-ObjectEvent -InputObject $characteristic -EventName ValueChanged -SourceIdentifier CodexRequest
            $result = Wait-Result ($characteristic.WriteClientCharacteristicConfigurationDescriptorAsync('Notify')) ([Windows.Devices.Bluetooth.GenericAttributeProfile.GattCommunicationStatus,Windows.Devices.Bluetooth,ContentType=WindowsRuntime])
            if ($result -ne 'Success')
            {
                throw 'BLE subscription failed'
            }
        }
        Write-Host 'Codex Air Remote connected'
        while ($true)
        {
            $result = Wait-Result ($characteristic.ReadValueAsync('Uncached')) ([Windows.Devices.Bluetooth.GenericAttributeProfile.GattReadResult,Windows.Devices.Bluetooth,ContentType=WindowsRuntime])
            if ($result.Status -ne 'Success' -or $result.Value.Length -ne 8)
            {
                throw 'BLE read failed'
            }
            $reader = [Windows.Storage.Streams.DataReader,Windows.Storage.Streams,ContentType=WindowsRuntime]::FromBuffer($result.Value)
            try
            {
                $id = $reader.ReadUInt32()
                $index = $reader.ReadUInt16()
                $command = $reader.ReadByte()
            }
            finally
            {
                $reader.Dispose()
            }
            if ($Probe)
            {
                Write-Host 'Encrypted characteristic readable'
                return
            }
            if ($command -and $id -ne $lastRequest)
            {
                $script:lastRequest = $id
                try
                {
                    $reply = Invoke-Control $command $index
                }
                catch
                {
                    Write-Warning $_.Exception.Message
                    $reply = @{flags = 4; data = [byte[]]::new(0)}
                }
                Write-Reply $characteristic $id $reply
            }
            $event = Wait-Event -SourceIdentifier CodexRequest -Timeout 5
            if ($event)
            {
                Remove-Event -EventIdentifier $event.EventIdentifier
            }
        }
    }
    finally
    {
        if ($subscription)
        {
            Unregister-Event -SourceIdentifier CodexRequest
            Get-Event -SourceIdentifier CodexRequest -ErrorAction SilentlyContinue | Remove-Event
        }
        if ($service)
        {
            $service.Dispose()
        }
        if ($device)
        {
            $device.Dispose()
        }
    }
}

try
{
    if ($ListDevices)
    {
        (Get-Board).Name
        return
    }
    if ($Probe)
    {
        Connect-Board
        return
    }
    Start-Server
    if ($Check)
    {
        $script:threads = @(Get-Threads)
        $page = Get-Page 0
        if ($threads.Count -gt 1)
        {
            $last = Get-Page ($threads.Count - 1)
            if ($page.flags -ne 2 -or $last.flags -ne 1)
            {
                throw 'Invalid list boundaries'
            }
        }
        if ($threads.Count -and (!$page.data.Length -or !$page.data[2400..4799].Where({$_ -ne 0}, 'First').Count))
        {
            throw 'Empty title bitmap'
        }
        Write-Host "Codex threads: $($threads.Count), bitmap: $($page.data.Length) bytes"
        return
    }
    while ($true)
    {
        try
        {
            Connect-Board
        }
        catch
        {
            Write-Warning $_.Exception.Message
            Start-Sleep -Seconds 4
        }
    }
}
finally
{
    if ($server)
    {
        if (!$server.HasExited)
        {
            $server.Kill()
        }
        $server.Dispose()
    }
}

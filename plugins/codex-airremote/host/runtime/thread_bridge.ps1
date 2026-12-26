param(
    [switch] $Check,
    [switch] $ListDevices,
    [switch] $Probe,
    [switch] $PanelService
)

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
$titleImages = @{}
$pendingRead = $null
$stopSignal = $null
$connected = $null
$owner = $null
$ownsBridge = $false
$voiceErrorPath = Join-Path $env:LOCALAPPDATA 'CodexAirRemote\voice-error.txt'

function Set-VoiceError([string] $message)
{
    if (!$PanelService)
    {
        return
    }
    try
    {
        if (!$message)
        {
            [IO.File]::Delete($voiceErrorPath)

            return
        }
        $null = [IO.Directory]::CreateDirectory((Split-Path $voiceErrorPath))
        [IO.File]::WriteAllText($voiceErrorPath, $message, $utf8)
    }
    catch
    {
        Write-Warning '无法保存语音状态。'
    }
}

function Test-Stop
{
    return $PanelService -and ($stopSignal.WaitOne(0) -or !(Get-Process -Name ChatGPT -ErrorAction SilentlyContinue))
}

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

function Read-CodexMessage([int] $timeout)
{
    if (!$pendingRead)
    {
        $script:pendingRead = $server.StandardOutput.ReadLineAsync()
    }
    if (!$pendingRead.Wait($timeout))
    {
        return
    }
    $message = $pendingRead.Result
    $script:pendingRead = $null
    if (!$message)
    {
        throw 'Codex server unavailable'
    }
    $response = $message | ConvertFrom-Json
    return $response
}

function Invoke-Rpc([string] $method, $params)
{
    $script:sequence++
    $message = @{id = $sequence; method = $method; params = $params} | ConvertTo-Json -Compress -Depth 6
    $bytes = $utf8.GetBytes($message + [Environment]::NewLine)
    $server.StandardInput.BaseStream.Write($bytes, 0, $bytes.Length)
    $server.StandardInput.BaseStream.Flush()
    do
    {
        $response = Read-CodexMessage 10000
        if (!$response)
        {
            throw 'Codex server timed out'
        }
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
    $null = Invoke-Rpc 'initialize' @{
        clientInfo = @{name = 'airremote'; version = '1.0'}
        capabilities = @{experimentalApi = $true}
    }
    $bytes = $utf8.GetBytes('{"method":"initialized","params":{}}' + [Environment]::NewLine)
    $server.StandardInput.BaseStream.Write($bytes, 0, $bytes.Length)
    $server.StandardInput.BaseStream.Flush()
}

function Get-LastAnswerTime([string] $threadId)
{
    $params = @{threadId = $threadId; limit = 1; sortDirection = 'desc'; itemsView = 'summary'}
    $page = $null
    $answer = $null

    do
    {
        $page = Invoke-Rpc 'thread/turns/list' $params
        foreach ($turn in $page.data)
        {
            # 进行中的提问和进度消息不能替代上一条正式回答。
            $answer = $turn.items | Where-Object {
                $_.type -eq 'agentMessage' -and
                ($_.phase -eq 'final_answer' -or (!$_.phase -and $turn.status -eq 'completed'))
            } | Select-Object -Last 1
            if ($answer.completedAtMs)
            {
                return [long]$answer.completedAtMs
            }
            if ($answer -and $turn.completedAt)
            {
                return [long]$turn.completedAt * 1000
            }
        }
        $params.cursor = $page.nextCursor
        $params.limit = 10
    } while ($page.nextCursor)

    return 0L
}

function Get-Threads
{
    $cursor = $null
    $items = [Collections.Generic.List[object]]::new()
    $order = @(
        @{Expression = 'answerTime'; Descending = $true}
        @{Expression = 'createdAt'; Descending = $true}
        @{Expression = 'id'; Descending = $false}
    )

    do
    {
        $params = @{limit = 100; archived = $false; sortKey = 'created_at'; sortDirection = 'desc'}
        if ($cursor)
        {
            $params.cursor = $cursor
        }
        $result = Invoke-Rpc 'thread/list' $params
        foreach ($item in $result.data)
        {
            if (!$item.ephemeral -and !$item.parentThreadId -and !$item.agentRole)
            {
                $item | Add-Member -NotePropertyName answerTime -NotePropertyValue (Get-LastAnswerTime $item.id)
                $items.Add($item)
            }
        }
        $cursor = $result.nextCursor
    } while ($cursor)

    return $items | Sort-Object -Property $order
}

function Get-LatestTurn([string] $threadId)
{
    $turns = Invoke-Rpc 'thread/turns/list' @{
        threadId = $threadId; limit = 1; sortDirection = 'desc'; itemsView = 'notLoaded'
    }

    return $turns.data[0]
}

function Get-State($item)
{
    if ($item.status.activeFlags -contains 'waitingOnApproval' -or $item.status.activeFlags -contains 'waitingOnUserInput')
    {
        return '等待确认'
    }
    $turn = Get-LatestTurn $item.id
    if (!$turn)
    {
        return '待提问'
    }
    switch ($turn.status)
    {
        'inProgress' { return '回答中' }
        'completed' { return '回答完成' }
        'interrupted' { return '已中断' }
        'failed' { return '回答失败' }
        default { return '状态未知' }
    }
}

function Get-TitleImage($item)
{
    $bitmap = [Drawing.Bitmap]::new(400, 48)
    $graphics = [Drawing.Graphics]::FromImage($bitmap)
    $format = [Drawing.StringFormat]::new()
    $font = [Drawing.Font]::new('Microsoft YaHei UI', 21, [Drawing.FontStyle]::Regular, [Drawing.GraphicsUnit]::Pixel)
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
            if (!$titleImages.ContainsKey($position))
            {
                $titleImages[$position] = Get-TitleImage $threads[$position]
            }
            [Array]::Copy($titleImages[$position], 0, $bytes, $row * 2400, 2400)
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

function Clear-Recording
{
    if ($recording)
    {
        $recording.data.Dispose()
        $script:recording = $null
    }
}

function Receive-Audio($buffer)
{
    $reader = [Windows.Storage.Streams.DataReader,Windows.Storage.Streams,ContentType=WindowsRuntime].GetMethod("FromBuffer").Invoke($null, @($buffer))
    try
    {
        $reader.ByteOrder = 'LittleEndian'
        if ($reader.UnconsumedBufferLength -ne 168)
        {
            return $false
        }
        $id = $reader.ReadUInt32()
        $number = $reader.ReadUInt16()
        $samples = $reader.ReadUInt16()
        if (!$recording -or $id -ne $recording.id)
        {
            return $true
        }
        if ($recording.ended -or $number -ne $recording.next -or $number -gt 3000 -or $samples -notin 0, 320)
        {
            $recording.invalid = $true
            return $true
        }
        if (!$samples)
        {
            $recording.ended = $true
            return $true
        }
        $bytes = [byte[]]::new(160)
        $reader.ReadBytes($bytes)
        $recording.data.Write($bytes, 0, $bytes.Length)
        $recording.next++
        return $true
    }
    finally
    {
        ([System.IDisposable]$reader).Dispose()
    }
}

function Send-Question($item)
{
    if (!$recording.ended -or $recording.invalid -or $recording.next -lt 5)
    {
        throw '录音不完整，请靠近电脑，重新录制至少一秒。'
    }
    try
    {
        $pcm = [AirRemoteAudio]::Decode($recording.data.ToArray())
    }
    catch
    {
        throw '录音太轻或数据无效，请靠近开发板麦克风重新录制。'
    }
    $current = (Invoke-Rpc 'thread/read' @{threadId = $item.id; includeTurns = $false}).thread
    if ($current.id -ne $item.id -or $current.status.type -eq 'active' -or (Get-State $current) -in '回答中', '等待确认')
    {
        throw '会话正在回答或等待确认，请等会话空闲后再发送。'
    }
    if (!$current.name -or @($threads | Where-Object { $_.name -eq $current.name }).Count -ne 1)
    {
        throw '会话标题为空或重复，无法确认目标。'
    }
    $previous = Get-LatestTurn $item.id
    Invoke-DesktopDictation $current.name $pcm
    $deadline = [Diagnostics.Stopwatch]::StartNew()
    do
    {
        Start-Sleep -Milliseconds 350
        $newTurn = Get-LatestTurn $item.id
        if ($newTurn.id -and $newTurn.id -ne $previous.id)
        {
            return $true
        }
    } while ($deadline.ElapsedMilliseconds -lt 12000)

    Set-VoiceError '未确认消息是否发送成功。请先检查桌面会话，避免重复发送。'

    return $false
}

function Invoke-Control([int] $command, [int] $index, [uint32] $id, [int] $direction)
{
    if ($command -in 1, 6)
    {
        Clear-Recording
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
        if ($command -ne 2)
        {
            $titleImages.Clear()
        }
        $page = Get-Page $index
        if ($command -eq 7 -and $lastPage -and $page.data.Length -and
            [System.Collections.StructuralComparisons]::StructuralEqualityComparer.Equals($page.data, $lastPage.data))
        {
            return @{flags = 32; data = [byte[]]::new(0)}
        }
        $script:lastPage = $page
        if ($command -eq 2 -and $direction -in 1, 2 -and $page.data.Length)
        {
            $offset = if ($direction -eq 1) { 0 } else { 4800 }
            $row = [byte[]]::new(2400)

            [Array]::Copy($page.data, $offset, $row, 0, $row.Length)
            return @{flags = $page.flags; data = $row}
        }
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
        $threadId = [guid]::Parse($item.id)
        Start-Process -FilePath "codex://threads/$threadId"
        $script:target = $item.id
        if ($item.name -and @($threads | Where-Object name -eq $item.name).Count -eq 1)
        {
            Show-LatestAnswer $item.name
        }

        return $reply
    }
    if ($command -in 8, 9)
    {
        if ($recording -or !$item.name -or @($threads | Where-Object name -eq $item.name).Count -ne 1)
        {
            throw '无法确认当前会话，请重新打开。'
        }
        $step = if ($command -eq 8) { -1 } else { 1 }
        Move-Conversation $item.name $step

        return $reply
    }
    if ($command -eq 4)
    {
        Set-VoiceError ''
        if (![CablePlayback]::Available())
        {
            throw '请先安装 VB-CABLE 并在 Codex 中选用 CABLE Output。'
        }
        Clear-Recording
        $script:recording = @{
            id = $id; threadId = $item.id; data = [IO.MemoryStream]::new()
            next = 0; invalid = $false; ended = $false
        }
        $reply.flags = 16
    }
    elseif ($command -eq 5)
    {
        try
        {
            if (!$recording -or $recording.threadId -ne $item.id)
            {
                throw '录音与目标会话不匹配，请重新选择会话并录音。'
            }
            if (!(Send-Question $item))
            {
                $reply.flags = 64
            }
        }
        finally
        {
            Clear-Recording
        }
    }
    elseif ($command -ne 6)
    {
        throw 'Unsupported command'
    }
    return $reply
}

function Write-Reply($characteristic, [uint32] $id, $reply)
{
    $length = $reply.data.Length
    if ($length -notin 0, 2400, 7200)
    {
        throw 'Invalid BLE title payload length'
    }
    $option = [Windows.Devices.Bluetooth.GenericAttributeProfile.GattWriteOption,Windows.Devices.Bluetooth,ContentType=WindowsRuntime]::WriteWithResponse
    $bufferType = [Windows.Storage.Streams.IBuffer,Windows.Storage.Streams,ContentType=WindowsRuntime]
    $method = [Windows.Devices.Bluetooth.GenericAttributeProfile.GattCharacteristic].GetMethod('WriteValueAsync', [type[]]@($bufferType, $option.GetType()))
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
            $writer.ByteOrder = 'LittleEndian'
            $writer.WriteUInt32($id)
            $writer.WriteUInt16($offset)
            $writer.WriteByte([byte]($length / 2400))
            $writer.WriteByte($reply.flags)
            if ($size)
            {
                $writer.WriteBytes($reply.data[$offset..($offset + $size - 1)])
            }
            $operation = $method.Invoke($characteristic, @($writer.DetachBuffer(), $option))
            $result = Wait-Result $operation ([Windows.Devices.Bluetooth.GenericAttributeProfile.GattCommunicationStatus,Windows.Devices.Bluetooth,ContentType=WindowsRuntime])
            if ($result -ne 'Success')
            {
                throw 'BLE write failed'
            }
        }
        finally
        {
            ([System.IDisposable]$writer).Dispose()
        }
        $offset += $size
    } while ($offset -lt $length)
}

# Windows PowerShell 5.1 通过 WinRT 的事件令牌订阅通知，回调线程只负责入队。
function Register-Notifications($characteristic)
{
    $type = [Windows.Devices.Bluetooth.GenericAttributeProfile.GattCharacteristic,Windows.Devices.Bluetooth,ContentType=WindowsRuntime]
    $handlerType = $type.GetEvent('ValueChanged').EventHandlerType
    $types = $handlerType.GetGenericArguments()
    $sender = [Linq.Expressions.Expression]::Parameter($types[0], 'sender')
    $event = [Linq.Expressions.Expression]::Parameter($types[1], 'event')
    $queue = [Collections.Concurrent.BlockingCollection[object]]::new()
    $enqueue = [Linq.Expressions.Expression]::Call(
        [Linq.Expressions.Expression]::Constant($queue), $queue.GetType().GetMethod('Add', [type[]]@([object])),
        [Linq.Expressions.Expression]::Convert($event, [object]))
    $handler = [Linq.Expressions.Expression]::Lambda($handlerType, $enqueue, [Linq.Expressions.ParameterExpression[]]@($sender, $event)).Compile()
    $token = $type.GetMethod('add_ValueChanged').Invoke($characteristic, @($handler))
    return @{type = $type; token = $token; queue = $queue; handler = $handler}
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
            throw "Codex BLE service unavailable ($($result.Status))"
        }
        $service = ($result.Services | Select-Object -First 1)
        $result = Wait-Result ($service.GetCharacteristicsForUuidAsync($valueId, 'Uncached')) ([Windows.Devices.Bluetooth.GenericAttributeProfile.GattCharacteristicsResult,Windows.Devices.Bluetooth,ContentType=WindowsRuntime])
        $characteristic = ($result.Characteristics | Select-Object -First 1)
        if (!$characteristic)
        {
            throw 'Codex characteristic unavailable'
        }
        $subscription = Register-Notifications $characteristic
        $result = Wait-Result ($characteristic.WriteClientCharacteristicConfigurationDescriptorAsync('Notify')) ([Windows.Devices.Bluetooth.GenericAttributeProfile.GattCommunicationStatus,Windows.Devices.Bluetooth,ContentType=WindowsRuntime])
        if ($result -ne 'Success')
        {
            throw 'BLE subscription failed'
        }
        if ($connected)
        {
            $null = $connected.Set()
        }
        Write-Host 'Codex Air Remote connected'
        while ($true)
        {
            if (Test-Stop)
            {
                return
            }
            $result = Wait-Result ($characteristic.ReadValueAsync('Uncached')) ([Windows.Devices.Bluetooth.GenericAttributeProfile.GattReadResult,Windows.Devices.Bluetooth,ContentType=WindowsRuntime])
            if ($result.Status -ne 'Success')
            {
                throw 'BLE read failed'
            }
            $reader = [Windows.Storage.Streams.DataReader,Windows.Storage.Streams,ContentType=WindowsRuntime].GetMethod("FromBuffer").Invoke($null, @($result.Value))
            try
            {
                $reader.ByteOrder = 'LittleEndian'
                if ($reader.UnconsumedBufferLength -ne 8)
                {
                    throw 'Invalid BLE request length'
                }
                $id = $reader.ReadUInt32()
                $index = $reader.ReadUInt16()
                $command = $reader.ReadByte()
                $direction = $reader.ReadByte()
            }
            finally
            {
                ([System.IDisposable]$reader).Dispose()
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
                    $reply = Invoke-Control $command $index $id $direction
                }
                catch
                {
                    Write-Warning $_.Exception.Message
                    if ($command -in 4, 5)
                    {
                        Set-VoiceError ($_.Exception.GetBaseException().Message)
                    }
                    $reply = @{flags = 4; data = [byte[]]::new(0)}
                }
                Write-Reply $characteristic $id $reply
            }
            do
            {
                $event = $null
                $audio = $false
                $wait = if ($recording) { 5000 } else { 1000 }
                if ($subscription.queue.TryTake([ref]$event, $wait))
                {
                    $buffer = [Windows.Devices.Bluetooth.GenericAttributeProfile.GattValueChangedEventArgs].GetProperty('CharacteristicValue').GetValue($event)
                    $audio = Receive-Audio $buffer
                }
                elseif ($recording -and !$recording.ended)
                {
                    Clear-Recording
                }
            } while ($audio)
        }
    }
    finally
    {
        if ($connected)
        {
            $null = $connected.Reset()
        }
        Clear-Recording
        if ($subscription)
        {
            $null = $subscription.type.GetMethod('remove_ValueChanged').Invoke($characteristic, @($subscription.token))
            $subscription.queue.Dispose()
        }
        if ($service)
        {
            ([System.IDisposable]$service).Dispose()
        }
        if ($device)
        {
            ([System.IDisposable]$device).Dispose()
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
    if ($PanelService)
    {
        $owner = [Threading.Mutex]::new($false, 'Local\AirRemoteBridge')
        try
        {
            $ownsBridge = $owner.WaitOne(0)
        }
        catch [Threading.AbandonedMutexException]
        {
            $ownsBridge = $true
        }
        if (!$ownsBridge)
        {
            return
        }
        $stopSignal = [Threading.EventWaitHandle]::new($false, 'ManualReset', 'Local\AirRemoteStop')
        $connected = [Threading.EventWaitHandle]::new($false, 'ManualReset', 'Local\AirRemoteConnected')
        Set-VoiceError ''
    }
    Add-Type -Path (Join-Path $PSScriptRoot "AirRemoteAudio.cs")
    Add-Type -Path (Join-Path $PSScriptRoot "CablePlayback.cs")
    . (Join-Path $PSScriptRoot 'desktop_dictation.ps1')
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
        Write-Host "VB-CABLE ready: $([CablePlayback]::Available())"
        Write-Host "Codex threads: $($threads.Count), bitmap: $($page.data.Length) bytes"
        return
    }
    while (!(Test-Stop))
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
    if ($connected)
    {
        $connected.Dispose()
    }
    if ($stopSignal)
    {
        $stopSignal.Dispose()
    }
    if ($owner)
    {
        if ($ownsBridge)
        {
            $owner.ReleaseMutex()
        }
        $owner.Dispose()
    }
}

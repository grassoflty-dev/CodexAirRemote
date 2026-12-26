Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class AirRemoteWindow
{
    [DllImport("user32.dll")]
    public static extern IntPtr GetForegroundWindow();

    [DllImport("user32.dll")]
    public static extern IntPtr GetAncestor(IntPtr window, uint flags);

    [StructLayout(LayoutKind.Sequential)]
    private struct Point
    {
        public int X;
        public int Y;
    }

    [DllImport("user32.dll")]
    private static extern IntPtr WindowFromPoint(Point point);

    [DllImport("user32.dll")]
    private static extern IntPtr SendMessageTimeout(IntPtr window, uint message, IntPtr wParam,
                                                    IntPtr lParam, uint flags, uint timeout, out IntPtr result);

    public static bool ScrollWheel(IntPtr owner, int x, int y, int delta)
    {
        const uint WM_MOUSEWHEEL = 0x020a;
        const uint SMTO_ABORTIFHUNG = 2;
        Point point = new Point { X = x, Y = y };
        IntPtr window = WindowFromPoint(point);
        IntPtr result;
        int position = (y << 16) | (x & 0xffff);

        if (window == IntPtr.Zero || GetAncestor(window, 2) != owner ||
            GetAncestor(GetForegroundWindow(), 2) != owner)
        {
            return false;
        }

        return SendMessageTimeout(window, WM_MOUSEWHEEL, new IntPtr(delta << 16),
                                  new IntPtr(position), SMTO_ABORTIFHUNG, 250, out result) != IntPtr.Zero;
    }
}
"@

$dictationLabels = @{
    Start = @('听写', '聽寫', 'Dictate')
    Send = @('转录并发送', '轉錄並傳送', '轉錄並發送', 'Transcribe and send')
    Cancel = @('取消听写', '取消聽寫', 'Cancel dictation')
}

function Find-DictationButton($window, [string] $operation)
{
    $names = foreach ($name in $dictationLabels[$operation])
    {
        [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty, $name)
    }
    $byName = [Windows.Automation.OrCondition]::new([Windows.Automation.Condition[]]$names)
    $button = [Windows.Automation.PropertyCondition]::new(
        [Windows.Automation.AutomationElement]::ControlTypeProperty, [Windows.Automation.ControlType]::Button)
    $filter = [Windows.Automation.AndCondition]::new($byName, $button)
    $matches = @($window.FindAll([Windows.Automation.TreeScope]::Descendants, $filter) |
        Where-Object { $_.Current.IsEnabled -and !$_.Current.IsOffscreen })

    if ($matches.Count -eq 1)
    {
        return $matches[0]
    }
}

# 只检查听写按钮所在的输入区。编辑器获得焦点时会附加 ProseMirror-focused 类名。
function Find-DictationEditor($button)
{
    $walker = [Windows.Automation.TreeWalker]::ControlViewWalker
    $composer = $walker.GetParent($button)
    $filter = [Windows.Automation.PropertyCondition]::new(
        [Windows.Automation.AutomationElement]::ControlTypeProperty, [Windows.Automation.ControlType]::Edit)
    $editors = @()

    if (!$composer)
    {
        return
    }
    $editors = @($composer.FindAll([Windows.Automation.TreeScope]::Descendants, $filter) |
        Where-Object {
            $_.Current.IsEnabled -and !$_.Current.IsOffscreen -and
            ($_.Current.ClassName -split '\s+') -contains 'ProseMirror'
        })
    if ($editors.Count -eq 1)
    {
        return $editors[0]
    }
}

# 阅读时允许定位到后台的 Codex 主窗口，听写仍要求会话在前台。
function Get-ConversationDocument([string] $title, [switch] $Navigation)
{
    $foreground = [AirRemoteWindow]::GetForegroundWindow()
    $handle = [AirRemoteWindow]::GetAncestor($foreground, 2)
    $window = $null
    $desktop = $null
    $windows = @()
    $filter = [Windows.Automation.PropertyCondition]::new(
        [Windows.Automation.AutomationElement]::AutomationIdProperty, 'RootWebArea')
    $documents = @()

    if ($Navigation)
    {
        $windows = @(Get-Process -Name ChatGPT | Where-Object {
            $_.MainWindowHandle -ne [IntPtr]::Zero -and $_.Path -eq (Join-Path $root 'ChatGPT.exe')
        })
        if ($windows.Count -eq 1)
        {
            $handle = $windows[0].MainWindowHandle
        }
    }
    if ($handle -eq [IntPtr]::Zero)
    {
        throw '未找到前台窗口，请打开目标 Codex 会话。'
    }
    # Electron 的渲染子窗口也可能获得焦点，按 GA_ROOT 找到所属的桌面窗口。
    $window = [Windows.Automation.AutomationElement]::FromHandle($handle)
    $desktop = Get-Process -Id $window.Current.ProcessId
    if ($desktop.Path -ne (Join-Path $root 'ChatGPT.exe'))
    {
        throw '请将 Codex 桌面窗口置于前台，再发送录音。'
    }
    $documents = @($window.FindAll([Windows.Automation.TreeScope]::Descendants, $filter) |
        Where-Object { !$_.Current.IsOffscreen })
    if (!$title -or $documents.Count -ne 1 -or $documents[0].Current.Name -cne $title)
    {
        throw '请在桌面端打开与开发板相同的会话，等输入框加载完成后再发送。'
    }

    return $documents[0]
}

function Get-ConversationView([string] $title)
{
    $document = Get-ConversationDocument $title -Navigation
    $group = [Windows.Automation.PropertyCondition]::new(
        [Windows.Automation.AutomationElement]::ControlTypeProperty, [Windows.Automation.ControlType]::Group)
    $views = @($document.FindAll([Windows.Automation.TreeScope]::Descendants, $group) |
        Where-Object {
            !$_.Current.IsOffscreen -and ($_.Current.ClassName -split '\s+') -contains 'thread-scroll-container'
        })

    if ($views.Count -eq 1)
    {
        return $views[0]
    }
}

function Move-Conversation([string] $title, [int] $direction)
{
    $view = Get-ConversationView $title
    $scroll = $null
    $state = $null
    $position = 0
    $bounds = $null
    $owner = $null
    $x = 0
    $y = 0
    $after = $null

    if (!$view)
    {
        throw '当前会话没有可用的正文区域。'
    }
    if (!$view.TryGetCurrentPattern([Windows.Automation.ScrollPattern]::Pattern, [ref]$scroll))
    {
        return
    }
    $state = $scroll.Current
    if (!$state.VerticallyScrollable -or $state.VerticalViewSize -ge 100)
    {
        return
    }
    if (($direction -lt 0 -and $state.VerticalScrollPercent -le 0) -or
        ($direction -gt 0 -and $state.VerticalScrollPercent -ge 100))
    {
        return
    }
    $bounds = $view.Current.BoundingRectangle
    $owner = (Get-Process -Id $view.Current.ProcessId).MainWindowHandle
    $x = [int]($bounds.Left + $bounds.Width * 0.5)
    $y = [int]($bounds.Top + $bounds.Height * 0.4)
    if ([AirRemoteWindow]::ScrollWheel($owner, $x, $y, -$direction * 600))
    {
        # 等待桌面滚轮动画结束，防止正文重排时退回原来的位置。
        Start-Sleep -Milliseconds 550
        $after = $scroll.Current
        if (($after.VerticalScrollPercent - $state.VerticalScrollPercent) * $direction -gt 0)
        {
            return
        }
        $view = Get-ConversationView $title
        if (!$view -or !$view.TryGetCurrentPattern([Windows.Automation.ScrollPattern]::Pattern, [ref]$scroll))
        {
            return
        }
        $state = $scroll.Current
        if (!$state.VerticallyScrollable -or $state.VerticalViewSize -ge 100)
        {
            return
        }
        $bounds = $view.Current.BoundingRectangle
        $x = [int]($bounds.Left + $bounds.Width * 0.5)
        $y = [int]($bounds.Top + $bounds.Height * 0.4)
        if ([AirRemoteWindow]::ScrollWheel($owner, $x, $y, -$direction * 600))
        {
            return
        }
    }
    $position = $state.VerticalScrollPercent +
        $direction * 75 * $state.VerticalViewSize / (100 - $state.VerticalViewSize)
    $scroll.SetScrollPercent(-1, [Math]::Max(0.0, [Math]::Min(100.0, $position)))
}

function Show-LatestAnswer([string] $title)
{
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $labels = @('ChatGPT 说：', 'ChatGPT 說：', 'ChatGPT said:')
    $names = foreach ($label in $labels)
    {
        [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty, $label)
    }
    $filter = [Windows.Automation.OrCondition]::new([Windows.Automation.Condition[]]$names)
    $view = $null
    $scroll = $null
    $state = $null
    $markers = @()
    $bounds = $null
    $offset = 0
    $position = 0

    # 深链打开后，桌面会异步加载消息并自动滚到底部。
    do
    {
        Start-Sleep -Milliseconds 180
        try
        {
            $view = Get-ConversationView $title
            if (!$view -or !$view.TryGetCurrentPattern([Windows.Automation.ScrollPattern]::Pattern, [ref]$scroll))
            {
                continue
            }
            $markers = @($view.FindAll([Windows.Automation.TreeScope]::Descendants, $filter) |
                Where-Object { $_.Current.ClassName -match '^sr-only\b' })
            if (!$markers.Count)
            {
                continue
            }
            $state = $scroll.Current
            $bounds = $view.Current.BoundingRectangle
            if (!$state.VerticallyScrollable -or $state.VerticalViewSize -ge 100 -or $bounds.Height -le 0)
            {
                return
            }
            $offset = $markers[-1].Current.BoundingRectangle.Top - $bounds.Top - 24
            $position = $state.VerticalScrollPercent + $offset / $bounds.Height * 100 * $state.VerticalViewSize /
                (100 - $state.VerticalViewSize)
            $scroll.SetScrollPercent(-1, [Math]::Max(0.0, [Math]::Min(100.0, $position)))

            return
        }
        catch
        {
            # 页面仍在切换时，旧的 UI Automation 节点可能已经失效。
            $view = $null
        }
    } while ($clock.ElapsedMilliseconds -lt 3500)
}

function Invoke-DesktopDictation([string] $title, [byte[]] $pcm)
{
    $window = $null
    $windowId = $null
    $desktopExe = Join-Path $root 'ChatGPT.exe'
    $editor = $null
    $start = $null
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $cancel = $null
    $recordingId = $null
    $sent = $false

    if (![CablePlayback]::Available())
    {
        throw '请先安装 VB-CABLE 并在 Codex 中选用 CABLE Output。'
    }
    do
    {
        $window = Get-ConversationDocument $title
        $start = Find-DictationButton $window 'Start'
        if (Find-DictationButton $window 'Cancel')
        {
            throw '桌面正在听写。请先结束当前听写，再从开发板发送。'
        }
        if ($start)
        {
            $editor = Find-DictationEditor $start
            if ($editor)
            {
                break
            }
        }
        Start-Sleep -Milliseconds 150
    } while ($clock.ElapsedMilliseconds -lt 2500)
    if (!$start)
    {
        throw '未找到可用的“听写”按钮。请清空输入框，等待回答结束后再发送。'
    }
    if (!$editor)
    {
        throw '无法识别听写按钮旁的输入框。请重新打开目标会话。'
    }
    $windowId = $window.GetRuntimeId() -join '.'
    $draft = $editor.GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern).Current.Value
    if (![string]::IsNullOrWhiteSpace($draft))
    {
        throw '请先处理输入框中的草稿。'
    }
    try
    {
        $start.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
        $clock.Restart()
        do
        {
            Start-Sleep -Milliseconds 100
            $cancel = Find-DictationButton $window 'Cancel'
        } while (!$cancel -and $clock.ElapsedMilliseconds -lt 3000)
        if (!$cancel)
        {
            throw '桌面听写未启动，请检查麦克风权限。'
        }
        $recordingId = $cancel.GetRuntimeId() -join '.'
        $clock.Restart()
        while (![CablePlayback]::IsCapturing($desktopExe) -and $clock.ElapsedMilliseconds -lt 3000)
        {
            Start-Sleep -Milliseconds 100
        }
        if (![CablePlayback]::IsCapturing($desktopExe))
        {
            throw '请在 Codex 麦克风设置中选择 CABLE Output。'
        }
        [CablePlayback]::Play($pcm)
        Start-Sleep -Milliseconds 300
        $active = Get-ConversationDocument $title
        $cancel = Find-DictationButton $active 'Cancel'
        $send = Find-DictationButton $active 'Send'
        if (![CablePlayback]::IsCapturing($desktopExe) -or !$send -or !$cancel -or !$recordingId -or
            ($cancel.GetRuntimeId() -join '.') -ne $recordingId -or
            ($active.GetRuntimeId() -join '.') -ne $windowId)
        {
            throw '听写会话已变化，已停止发送。'
        }
        $send.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
        $sent = $true
    }
    finally
    {
        if (!$sent -and $recordingId)
        {
            try
            {
                $cancel = Find-DictationButton $window 'Cancel'
                if ($cancel -and ($cancel.GetRuntimeId() -join '.') -eq $recordingId)
                {
                    $cancel.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
                }
            }
            catch
            {
                Write-Warning '桌面听写已结束或无法取消。'
            }
        }
    }
}

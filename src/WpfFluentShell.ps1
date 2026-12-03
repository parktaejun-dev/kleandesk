# =====================================================================
# v2.5 Windows 11 WPF Fluent Design UI + 4종 알파 투명 캐릭터 위젯
# (Windows 10/11 기본 내장 .NET Framework 4.8 WPF 사용, 외부 의존성 0%)
# =====================================================================
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms, System.Drawing
try {
    if (-not ('WpfDwmNative' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class WpfDwmNative {
    [DllImport("dwmapi.dll")]
    public static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int attrValue, int attrSize);
}
'@
    }
} catch {}

$script:CharacterMap = [ordered]@{
    folder  = [ordered]@{ Name='폴디';   Trait='걷는 노란 폴더';     Greet='바탕화면 순찰 시작합니다. 어지럽히면 바로 걸려요.'; NewFile="'{0}' 또 바탕화면에 던져두셨네요.`n지금 총 {1}개. 저한테 맡겨요."; VerWarn="'{0}' 비슷한 버전이 {1}개나 있어요.`n최종본 빼고 싹 치웁시다."; B64='__FOLDER_B64__' }
    crt     = [ordered]@{ Name='도트봇'; Trait='레트로 청소로봇';    Greet='삐빅- 바탕화면 스캔 가동. 정리 준비 완료.'; NewFile="신규 파일 '{0}' 감지.`n바탕화면 현재 {1}개. 정리 권장."; VerWarn="버전 중복 {1}건 감지 ('{0}').`n클릭 시 즉시 청소합니다."; B64='__CRT_B64__' }
    slime   = [ordered]@{ Name='바이트'; Trait='픽셀 슬라임';        Greet='말랑~ 안 쓰는 파일은 제가 먹어치울게요!'; NewFile="오! '{0}' 새로 왔네요.`n지금 {1}개 쌓였어요. 같이 치울까요?"; VerWarn="'{0}' 비슷한 파일이 {1}개예요!`n구버전은 제가 처리할게요!"; B64='__SLIME_B64__' }
    coffee  = [ordered]@{ Name='카페인'; Trait='지친 직장인 커피';   Greet='하아... 오늘도 바탕화면이 야근 중이네요.'; NewFile="또 '{0}' 저장하셨네...`n벌써 {1}개째. 퇴근 전에 치웁시다."; VerWarn="'{0}' 최종·수정본만 {1}개...`n그냥 지금 정리하고 칼퇴하죠."; B64='__COFFEE_B64__' }
    bin     = [ordered]@{ Name='빈군';   Trait='삐딱한 휴지통';      Greet='버릴 거 많죠? 나한테 다 넘겨요.'; NewFile="'{0}' 이거 3일 뒤엔 안 볼 거잖아.`n지금 총 {1}개. 나한테 던져요."; VerWarn="'{0}' 구버전 {1}개 발견!`n안전 격리 폴더로 보낼까요?"; B64='__BIN_B64__' }
    potato  = [ordered]@{ Name='감자';   Trait='영혼 나간 감자';     Greet='멍... 바탕화면 좀 치워야 하는데...'; NewFile="'{0}' 생겼네...`n총 {1}개... 클릭하면 대신 치워줌..."; VerWarn="'{0}' 버전이 {1}개나...`n머리 아프니까 한 번에 정리하죠..."; B64='__POTATO_B64__' }
    crow    = [ordered]@{ Name='까마귀'; Trait='잔소리 과장님';      Greet='바탕화면은 창고가 아닙니다. 지켜보고 있습니다.'; NewFile="또 '{0}' 여기다 두셨네요.`n벌써 {1}개입니다. 오늘 안에 치우세요."; VerWarn="'{0}'... 최종·진짜최종이 {1}개네요.`n클릭해서 구버전 즉시 정리하세요."; B64='__CROW_B64__' }
    tofu    = [ordered]@{ Name='두부';   Trait='멍때리는 대파 두부'; Greet='...안녕하세요. 정리는 천천히 해도 돼요.'; NewFile="'{0}' 왔어요. 지금 {1}개.`n부담 없이 클릭해서 정리해요."; VerWarn="'{0}' 비슷한 게 {1}개 있어요.`n남김 빼고 조용히 치울까요?"; B64='__TOFU_B64__' }
    dust    = [ordered]@{ Name='먼지';   Trait='빗자루 먼지 요괴';   Greet='쓱싹쓱싹! 바탕화면 먼지 털러 왔어요.'; NewFile="'{0}' 발견! 지금 {1}개예요.`n빗자루로 싹 쓸어드릴까요?"; VerWarn="'{0}' 구버전 먼지가 {1}개 쌓였어요!`n클릭하면 바로 쓸어드릴게요!"; B64='__DUST_B64__' }
    munch   = [ordered]@{ Name='냠냠';   Trait='파일 먹는 괴물';     Greet='크앙! 중복 파일 맛있겠다! 클릭해 주세요!'; NewFile="'{0}' 새로 나왔네?`n지금 {1}개! 안 쓰는 건 나 줘요!"; VerWarn="'{0}' 중복 버전 {1}개 포착!`n오래된 건 내가 먹어치울게!"; B64='__MUNCH_B64__' }
}
$script:CurrentCharId = 'folder'
$script:WidgetRoam = $true
$script:WpfWindow = $null
$script:WpfWidget = $null
$script:WpfFilterText = ''

function Get-DesktopRoastMessage {
    $desk = [Environment]::GetFolderPath('DesktopDirectory')
    if (-not $desk -or -not [IO.Directory]::Exists($desk)) { return '' }
    $files = @([IO.DirectoryInfo]::new($desk).GetFiles() | Where-Object {
        $ext = $_.Extension.ToLowerInvariant()
        ($ext -notin @('.lnk','.url','.ini','.tmp')) -and (-not $_.Name.StartsWith('.')) -and (-not $_.Name.StartsWith('~$'))
    })
    if ($files.Count -eq 0) { return '바탕화면이 아주 깨끗하네요! 이 상태 유지합시다.' }
    $now = Get-Date
    $oldest = $files | Sort-Object LastWriteTime | Select-Object -First 1
    $largest = $files | Sort-Object Length -Descending | Select-Object -First 1
    $verFile = $files | Where-Object { $_.Name -match '(최종|수정|사본|복사본|초안|v\d|\(\d\))' } | Select-Object -First 1
    $oldDays = [int][math]::Floor(($now - $oldest.LastWriteTime).TotalDays)
    $bigMB = [math]::Round($largest.Length / 1MB, 1)
    $pool = [Collections.Generic.List[string]]::new()
    if ($oldDays -ge 14) { $pool.Add("저기 '$($oldest.Name)'... ${oldDays}일째 방치 중이에요. 이제 정리할까요?") }
    if ($bigMB -ge 10)   { $pool.Add("'$($largest.Name)' 파일이 ${bigMB}MB나 차지하고 있어요! 클릭해서 확인해요.") }
    if ($verFile)        { $pool.Add("'$($verFile.Name)'... 이거 진짜 최종본 맞아요? 버전 정리 한 번 돌리죠!") }
    $pool.Add("바탕화면에 파일이 총 $($files.Count)개 쌓여 있어요. 클릭하면 바로 정리해 드려요!")
    return $pool[(Get-Random -Minimum 0 -Maximum $pool.Count)]
}

function Convert-Base64ToBitmapImage([string]$b64) {
    $bytes = [Convert]::FromBase64String($b64)
    $ms = [IO.MemoryStream]::new($bytes)
    $bi = [Windows.Media.Imaging.BitmapImage]::new()
    $bi.BeginInit()
    $bi.CacheOption = [Windows.Media.Imaging.BitmapCacheOption]::OnLoad
    $bi.StreamSource = $ms
    $bi.EndInit()
    $bi.Freeze()
    $ms.Dispose()
    return $bi
}

function Invoke-WpfDoEvents {
    try {
        $frame = [Windows.Threading.DispatcherFrame]::new()
        [void][Windows.Threading.Dispatcher]::CurrentDispatcher.BeginInvoke(
            [Windows.Threading.DispatcherPriority]::Background,
            [Windows.Threading.DispatcherOperationCallback]{ param($f) $f.Continue = $false; return $null },
            $frame
        )
        [Windows.Threading.Dispatcher]::PushFrame($frame)
    } catch {
        [System.Windows.Forms.Application]::DoEvents()
    }
}

# WPF 알파 투명 4종 캐릭터 위젯 (기존 WinForms Magenta 투명키 대체)
function Stop-DesktopWidget {
    if ($script:DesktopWatcher) {
        try { $script:DesktopWatcher.EnableRaisingEvents = $false; $script:DesktopWatcher.Dispose() } catch {}
        $script:DesktopWatcher = $null
    }
    if ($script:WidgetTrayIcon) {
        try {
            $script:WidgetTrayIcon.Visible = $false
            $script:WidgetTrayIcon.Dispose()
        } catch {}
        $script:WidgetTrayIcon = $null
    }
    if ($script:WpfCharPicker) {
        try {
            $p = $script:WpfCharPicker
            $script:WpfCharPicker = $null
            $p.Close()
        } catch {}
    }
    if ($script:WpfWidget) {
        try {
            $w = $script:WpfWidget
            $script:WpfWidget = $null
            if ($w.Tag -and $w.Tag.Timer) { $w.Tag.Timer.Stop() }
            $w.Close()
        } catch {}
    }
    if ($WidgetOnly) {
        try { [Windows.Threading.Dispatcher]::CurrentDispatcher.InvokeShutdown() } catch {}
    }
    if ($script:WpfWindow) {
        try {
            $btn = $script:WpfWindow.FindName('BtnWidgetToggle')
            if ($btn) { $btn.Content = '위젯 켜기' }
        } catch {}
    }
}

function Get-WidgetPrefsPath {
    $dir = Join-Path $env:LOCALAPPDATA 'OfflineFileCleaner'
    if (-not [IO.Directory]::Exists($dir)) { try { [void][IO.Directory]::CreateDirectory($dir) } catch {} }
    return (Join-Path $dir 'widget_prefs.json')
}

function Load-WidgetPrefs {
    try {
        $p = Get-WidgetPrefsPath
        if ([IO.File]::Exists($p)) {
            $obj = ([IO.File]::ReadAllText($p, [Text.Encoding]::UTF8) | ConvertFrom-Json)
            if ($obj.charId -and $script:CharacterMap.Contains([string]$obj.charId)) {
                $script:CurrentCharId = [string]$obj.charId
            }
            if ($null -ne $obj.roam) { $script:WidgetRoam = [bool]$obj.roam }
        }
    } catch {}
}

function Save-WidgetPrefs {
    try {
        $p = Get-WidgetPrefsPath
        $json = (@{ charId = $script:CurrentCharId; roam = [bool]$script:WidgetRoam } | ConvertTo-Json -Compress)
        [IO.File]::WriteAllText($p, $json, [Text.UTF8Encoding]::new($false))
    } catch {}
}

function Show-WidgetBubble([string]$Message, [bool]$Hop = $true) {
    $w = $script:WpfWidget
    if (-not $w) { return }
    $script:LastBubbleMsg = $Message
    $script:LastBubbleHop = $Hop
    $act = [Action]{
        if (-not $script:WpfWidget) { return }
        $tg = $script:WpfWidget.Tag
        $tg.BubbleText.Text = [string]$script:LastBubbleMsg
        $tg.BubbleBorder.Visibility = 'Visible'
        $tg.HideAt = (Get-Date).AddSeconds(9)
        if ($script:LastBubbleHop) { $tg.HopStep = 6 }
    }
    if (-not $w.Dispatcher.CheckAccess()) { [void]$w.Dispatcher.BeginInvoke($act) } else { $act.Invoke() }
}

function Set-ActiveCharacter([string]$CharId) {
    if (-not $script:CharacterMap.Contains($CharId)) { return }
    $script:CurrentCharId = $CharId
    Save-WidgetPrefs
    $info = $script:CharacterMap[$CharId]
    $bi = Convert-Base64ToBitmapImage $info.B64
    if ($script:WpfWindow) {
        $mini = $script:WpfWindow.FindName('SidebarCharImg')
        $lbl  = $script:WpfWindow.FindName('SidebarCharName')
        if ($mini) { $mini.Source = $bi }
        if ($lbl)  { $lbl.Text = "$($info.Name) - $($info.Trait)" }
    }
    if ($script:WpfWidget) {
        $tg = $script:WpfWidget.Tag
        $tg.CharImg.Source = $bi
        Show-WidgetBubble $info.Greet $true
    }
}

function Show-WidgetCharacterPicker {
    if ($script:WpfCharPicker) {
        try { $script:WpfCharPicker.Close() } catch {}
        $script:WpfCharPicker = $null
        return
    }
    [xml]$pxaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="캐릭터 선택" Width="340" SizeToContent="Height"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        Topmost="True" ShowInTaskbar="False" ResizeMode="NoResize" WindowStartupLocation="Manual">
  <Border Background="#FFFFFF" BorderBrush="#CBD5E1" BorderThickness="1.2" CornerRadius="14" Padding="12" Margin="8">
    <Border.Effect>
      <DropShadowEffect Color="#0F172A" BlurRadius="18" ShadowDepth="4" Opacity="0.22"/>
    </Border.Effect>
    <StackPanel>
      <DockPanel Margin="0,0,0,8">
        <Button x:Name="BtnClosePicker" DockPanel.Dock="Right" Content="✕" Width="24" Height="24"
                Background="Transparent" BorderThickness="0" Foreground="#64748B" FontSize="12" Cursor="Hand"/>
        <TextBlock Text="캐릭터 디자인 선택 (10종)" FontFamily="Malgun Gothic" FontSize="12.5" FontWeight="Bold" Foreground="#0F172A" VerticalAlignment="Center"/>
      </DockPanel>
      <UniformGrid x:Name="CharGrid" Columns="5" Rows="2"/>
    </StackPanel>
  </Border>
</Window>
'@
    $reader = [Xml.XmlNodeReader]::new($pxaml)
    $pw = [Windows.Markup.XamlReader]::Load($reader)
    $grid = $pw.FindName('CharGrid')
    $btnClose = $pw.FindName('BtnClosePicker')
    $btnClose.Add_Click({
        if ($script:WpfCharPicker) { $p = $script:WpfCharPicker; $script:WpfCharPicker = $null; try { $p.Close() } catch {} }
    })

    $bc = [Windows.Media.BrushConverter]::new()
    foreach ($cid in $script:CharacterMap.Keys) {
        $cObj = $script:CharacterMap[$cid]
        $isAct = ($cid -eq $script:CurrentCharId)
        $card = [Windows.Controls.Border]::new()
        $card.Margin = [Windows.Thickness]::new(3)
        $card.Padding = [Windows.Thickness]::new(4,6,4,5)
        $card.CornerRadius = [Windows.CornerRadius]::new(9)
        $card.BorderThickness = [Windows.Thickness]::new(1.5)
        $card.Background = if ($isAct) { $bc.ConvertFromString('#EFF6FF') } else { $bc.ConvertFromString('#F8FAFC') }
        $card.BorderBrush = if ($isAct) { $bc.ConvertFromString('#2563EB') } else { $bc.ConvertFromString('#E2E8F0') }
        $card.Cursor = [Windows.Input.Cursors]::Hand
        $card.Tag = $cid
        $card.ToolTip = "$($cObj.Name) - $($cObj.Trait)"

        $sp = [Windows.Controls.StackPanel]::new()
        $img = [Windows.Controls.Image]::new()
        $img.Width = 38; $img.Height = 38
        $img.Stretch = 'Uniform'
        [Windows.Media.RenderOptions]::SetBitmapScalingMode($img, 'HighQuality')
        $img.Source = Convert-Base64ToBitmapImage $cObj.B64
        $tb = [Windows.Controls.TextBlock]::new()
        $tb.Text = $cObj.Name
        $tb.FontFamily = [Windows.Media.FontFamily]::new('Malgun Gothic')
        $tb.FontSize = 10.5
        $tb.FontWeight = if ($isAct) { 'Bold' } else { 'Normal' }
        $tb.Foreground = if ($isAct) { $bc.ConvertFromString('#1D4ED8') } else { $bc.ConvertFromString('#334155') }
        $tb.HorizontalAlignment = 'Center'
        $tb.Margin = [Windows.Thickness]::new(0,3,0,0)
        [void]$sp.Children.Add($img)
        [void]$sp.Children.Add($tb)
        $card.Child = $sp

        $card.Add_MouseLeftButtonUp({
            param($s,$e)
            $selId = [string]$s.Tag
            Set-ActiveCharacter $selId
            if ($script:WpfCharPicker) { $p = $script:WpfCharPicker; $script:WpfCharPicker = $null; try { $p.Close() } catch {} }
        })
        [void]$grid.Children.Add($card)
    }

    $area = [Windows.SystemParameters]::WorkArea
    $leftPos = $area.Right - 356
    $topPos  = $area.Bottom - 260
    if ($script:WpfWidget) {
        $leftPos = [math]::Max($area.Left + 8, [math]::Min($area.Right - 348, $script:WpfWidget.Left + $script:WpfWidget.Width - 340))
        $topPos  = [math]::Max($area.Top + 8, $script:WpfWidget.Top - 190)
    }
    $pw.Left = $leftPos
    $pw.Top  = $topPos
    $pw.Add_Deactivated({
        if ($script:WpfCharPicker) { $p = $script:WpfCharPicker; $script:WpfCharPicker = $null; try { $p.Close() } catch {} }
    })
    $script:WpfCharPicker = $pw
    $pw.Show()
    [void]$pw.Activate()
}

function Show-DesktopWidget {
    Load-WidgetPrefs
    $info = $script:CharacterMap[$script:CurrentCharId]
    if ($script:WpfWidget) {
        $script:WpfWidget.Activate()
        $sum = Get-DesktopCleanSummary
        Show-WidgetBubble ("바탕화면에 파일 $($sum.FileCount)개 (버전 후보 $($sum.ExtraVersions)개)`n클릭하면 바로 정리해 드려요!") $true
        return
    }
    $desk = [Environment]::GetFolderPath('DesktopDirectory')
    if (-not $desk -or -not [IO.Directory]::Exists($desk)) { Show-Msg '바탕화면 폴더를 찾을 수 없습니다.'; return }

    [xml]$wxaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="캐릭터 바탕화면 도우미" Width="244" Height="180"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        Topmost="True" ShowInTaskbar="False" ResizeMode="NoResize" WindowStartupLocation="Manual">
  <StackPanel VerticalAlignment="Bottom">
    <StackPanel x:Name="BubbleBorder" Margin="6,0,6,2" Cursor="Hand">
      <Border Background="#FFFFFF" BorderBrush="#DBEAFE" BorderThickness="1.2" CornerRadius="11" Padding="10,7">
        <Border.Effect>
          <DropShadowEffect Color="#1E293B" BlurRadius="12" ShadowDepth="2" Opacity="0.16"/>
        </Border.Effect>
        <TextBlock x:Name="BubbleText" TextWrapping="Wrap" FontFamily="Malgun Gothic" FontSize="11.5" Foreground="#1E293B" LineHeight="16"/>
      </Border>
      <Polygon Points="0,0 10,0 5,6" Fill="#FFFFFF" Stroke="#DBEAFE" StrokeThickness="1" HorizontalAlignment="Right" Margin="0,-1,38,0"/>
    </StackPanel>
    <Grid HorizontalAlignment="Right" Margin="0,0,10,4">
      <StackPanel Orientation="Horizontal" VerticalAlignment="Bottom">
        <StackPanel x:Name="HoverTools" Orientation="Horizontal" Visibility="Collapsed" VerticalAlignment="Bottom" Margin="0,0,6,8">
          <Border x:Name="BtnPickChar" Margin="0,0,4,0"
                  Background="#FFFFFF" BorderBrush="#CBD5E1" BorderThickness="1" CornerRadius="10" Padding="7,3" Cursor="Hand"
                  ToolTip="캐릭터 디자인 바꾸기 (10종)">
            <Border.Effect>
              <DropShadowEffect Color="#0F172A" BlurRadius="6" ShadowDepth="1" Opacity="0.14"/>
            </Border.Effect>
            <TextBlock Text="캐릭터" FontFamily="Malgun Gothic" FontSize="10.5" FontWeight="SemiBold" Foreground="#334155"/>
          </Border>
          <Border x:Name="BtnCloseWidget"
                  Background="#FFFFFF" BorderBrush="#FECACA" BorderThickness="1" CornerRadius="10" Padding="6,3" Cursor="Hand"
                  ToolTip="위젯 끄기">
            <Border.Effect>
              <DropShadowEffect Color="#0F172A" BlurRadius="6" ShadowDepth="1" Opacity="0.14"/>
            </Border.Effect>
            <TextBlock Text="✕" FontFamily="Malgun Gothic" FontSize="10.5" FontWeight="Bold" Foreground="#DC2626"/>
          </Border>
        </StackPanel>
        <Border x:Name="CharHitBox" Background="#01000000" Width="76" Height="76" Cursor="Hand" Margin="0,0,2,2">
          <Image x:Name="CharImg" Width="72" Height="72"
                 Stretch="Uniform" IsHitTestVisible="False" RenderOptions.BitmapScalingMode="HighQuality">
            <Image.Effect>
              <DropShadowEffect Color="#0F172A" BlurRadius="8" ShadowDepth="2" Opacity="0.20"/>
            </Image.Effect>
            <Image.RenderTransformOrigin>0.5,0.85</Image.RenderTransformOrigin>
            <Image.RenderTransform>
              <TransformGroup>
                <ScaleTransform x:Name="CharFlip" ScaleX="1" ScaleY="1"/>
                <RotateTransform x:Name="CharTilt" Angle="0"/>
                <TranslateTransform x:Name="CharHop" Y="0"/>
              </TransformGroup>
            </Image.RenderTransform>
          </Image>
        </Border>
      </StackPanel>
    </Grid>
  </StackPanel>
</Window>
'@
    $reader = [Xml.XmlNodeReader]::new($wxaml)
    $w = [Windows.Markup.XamlReader]::Load($reader)
    $area = [Windows.SystemParameters]::WorkArea
    $w.Left = $area.Right - $w.Width - 16
    $w.Top  = $area.Bottom - $w.Height - 6

    $bubbleBorder   = $w.FindName('BubbleBorder')
    $bubbleText     = $w.FindName('BubbleText')
    $hoverTools     = $w.FindName('HoverTools')
    $btnPickChar    = $w.FindName('BtnPickChar')
    $btnCloseWidget = $w.FindName('BtnCloseWidget')
    $charHitBox     = $w.FindName('CharHitBox')
    $charImg      = $w.FindName('CharImg')
    $charHop      = $w.FindName('CharHop')
    $charFlip     = $w.FindName('CharFlip')
    $charTilt     = $w.FindName('CharTilt')
    $charImg.Source = Convert-Base64ToBitmapImage $info.B64

    # 우클릭 컨텍스트 메뉴 (정리 프로그램 열기 + 10종 디자인 선택 팝업 + 산책 토글 + 잔소리)
    $cm = [Windows.Controls.ContextMenu]::new()
    $miScan = [Windows.Controls.MenuItem]::new(); $miScan.Header = '파일정리 도우미 열기'
    $miScan.Add_Click({ Start-DesktopQuickScan })
    [void]$cm.Items.Add($miScan)

    $miPicker = [Windows.Controls.MenuItem]::new(); $miPicker.Header = '캐릭터 디자인 바꾸기 (10종)...'
    $miPicker.Add_Click({ Show-WidgetCharacterPicker })
    [void]$cm.Items.Add($miPicker)

    $miCheck = [Windows.Controls.MenuItem]::new(); $miCheck.Header = '바탕화면 잔소리 한마디'
    $miCheck.Add_Click({
        $msg = Get-DesktopRoastMessage
        if ($msg) { Show-WidgetBubble $msg $true }
    })
    [void]$cm.Items.Add($miCheck)

    $miRoam = [Windows.Controls.MenuItem]::new()
    $miRoam.Header = if ($script:WidgetRoam) { '돌아다니기 끄기 (제자리 고정)' } else { '바탕화면 돌아다니기 켜기' }
    $miRoam.Add_Click({
        param($s,$e)
        $script:WidgetRoam = -not $script:WidgetRoam
        Save-WidgetPrefs
        $s.Header = if ($script:WidgetRoam) { '돌아다니기 끄기 (제자리 고정)' } else { '바탕화면 돌아다니기 켜기' }
        Show-WidgetBubble $(if ($script:WidgetRoam) { '다시 바탕화면 순찰을 시작할게요!' } else { '여기에 조용히 자리 잡을게요.' }) $true
    })
    [void]$cm.Items.Add($miRoam)
    [void]$cm.Items.Add([Windows.Controls.Separator]::new())

    $miChars = [Windows.Controls.MenuItem]::new(); $miChars.Header = '캐릭터 빠르게 고르기'
    foreach ($cid in $script:CharacterMap.Keys) {
        $cObj = $script:CharacterMap[$cid]
        $sub = [Windows.Controls.MenuItem]::new()
        $sub.Header = "$($cObj.Name) - $($cObj.Trait)"
        $sub.Tag = $cid
        $sub.Add_Click({ param($s,$e) Set-ActiveCharacter ([string]$s.Tag) })
        [void]$miChars.Items.Add($sub)
    }
    [void]$cm.Items.Add($miChars)

    $miFreq = [Windows.Controls.MenuItem]::new(); $miFreq.Header = '잔소리 빈도'
    foreach ($pair in @(@('조용히 (하루 1회)',1), @('보통 (하루 3회)',3), @('적극적 (하루 6회)',6))) {
        $fmi = [Windows.Controls.MenuItem]::new(); $fmi.Header = $pair[0]; $fmi.Tag = $pair[1]
        $fmi.Add_Click({ param($s,$e) $script:DesktopNagBudget = [int]$s.Tag; Show-WidgetBubble ("잔소리 빈도를 하루 $($s.Tag)회로 바꿨어요.") $false })
        [void]$miFreq.Items.Add($fmi)
    }
    [void]$cm.Items.Add($miFreq)
    [void]$cm.Items.Add([Windows.Controls.Separator]::new())

    $miHide = [Windows.Controls.MenuItem]::new(); $miHide.Header = '위젯 닫기'
    $miHide.Add_Click({ Stop-DesktopWidget })
    [void]$cm.Items.Add($miHide)

    $charHitBox.ContextMenu = $cm
    $bubbleBorder.ContextMenu = $cm

    # 호버 시 캐릭터 변경 + 위젯 끄기(✕) 미니 버튼 표시
    $w.Add_MouseEnter({
        if ($script:WpfWidget -and $script:WpfWidget.Tag -and $script:WpfWidget.Tag.HoverTools) {
            $script:WpfWidget.Tag.HoverTools.Visibility = 'Visible'
        }
    })
    $w.Add_MouseLeave({
        if ($script:WpfWidget -and $script:WpfWidget.Tag -and $script:WpfWidget.Tag.HoverTools) {
            if (-not $script:WpfWidget.Tag.IsDragging) {
                $script:WpfWidget.Tag.HoverTools.Visibility = 'Collapsed'
            }
        }
    })
    $btnPickChar.Add_MouseLeftButtonUp({
        param($s,$e)
        $e.Handled = $true
        Show-WidgetCharacterPicker
    })
    $btnCloseWidget.Add_MouseLeftButtonUp({
        param($s,$e)
        $e.Handled = $true
        Stop-DesktopWidget
    })

    # DPI 대응 수동 드래그 이동 + 클릭 구분 (투명 영역 포함 100% 부드러운 드래그)
    $onDragDown = {
        param($s,$e)
        $wRef = $script:WpfWidget
        if (-not $wRef -or -not $wRef.Tag) { return }
        $tg = $wRef.Tag
        $cp = [System.Windows.Forms.Cursor]::Position
        $scaleX = 1.0; $scaleY = 1.0
        try {
            $psrc = [Windows.PresentationSource]::FromVisual($wRef)
            if ($psrc -and $psrc.CompositionTarget) {
                $m = $psrc.CompositionTarget.TransformFromDevice
                $scaleX = $m.M11; $scaleY = $m.M22
            }
        } catch {}
        $tg.IsDragging = $true
        $tg.DraggedMoved = $false
        $tg.DragStartCurX = $cp.X; $tg.DragStartCurY = $cp.Y
        $tg.DragStartWinL = $wRef.Left; $tg.DragStartWinT = $wRef.Top
        $tg.DragScaleX = $scaleX; $tg.DragScaleY = $scaleY
        [void]$s.CaptureMouse()
        $e.Handled = $true
    }
    $onDragMove = {
        param($s,$e)
        $wRef = $script:WpfWidget
        if (-not $wRef -or -not $wRef.Tag -or -not $wRef.Tag.IsDragging) { return }
        $tg = $wRef.Tag
        $cp = [System.Windows.Forms.Cursor]::Position
        $dxPx = $cp.X - $tg.DragStartCurX
        $dyPx = $cp.Y - $tg.DragStartCurY
        if ([math]::Abs($dxPx) -ge 5 -or [math]::Abs($dyPx) -ge 5) {
            $tg.DraggedMoved = $true
            $wRef.Left = $tg.DragStartWinL + ($dxPx * $tg.DragScaleX)
            $wRef.Top  = $tg.DragStartWinT + ($dyPx * $tg.DragScaleY)
        }
    }
    $onDragUp = {
        param($s,$e)
        $wRef = $script:WpfWidget
        if (-not $wRef -or -not $wRef.Tag -or -not $wRef.Tag.IsDragging) { return }
        $tg = $wRef.Tag
        $moved = [bool]$tg.DraggedMoved
        $tg.IsDragging = $false
        try { $s.ReleaseMouseCapture() } catch {}
        $e.Handled = $true
        if ($moved) {
            # 드래그로 옮긴 자리에 잠시 머무르도록 15초간 산책 일시 정지
            $tg.PauseUntil = (Get-Date).AddSeconds(15)
        } else {
            Start-DesktopQuickScan
        }
    }
    $charHitBox.Add_MouseLeftButtonDown($onDragDown)
    $charHitBox.Add_MouseMove($onDragMove)
    $charHitBox.Add_MouseLeftButtonUp($onDragUp)
    $bubbleBorder.Add_MouseLeftButtonDown($onDragDown)
    $bubbleBorder.Add_MouseMove($onDragMove)
    $bubbleBorder.Add_MouseLeftButtonUp($onDragUp)

    # 깡총 애니메이션 + 생동감 호흡/뒤뚱거림/마우스 시선 + 바탕화면 자유 산책 + 실제 파일명 저격 잔소리 타이머
    $timer = [Windows.Threading.DispatcherTimer]::new()
    $timer.Interval = [TimeSpan]::FromMilliseconds(85)
    $w.Tag = @{
        BubbleBorder=$bubbleBorder; BubbleText=$bubbleText; HoverTools=$hoverTools; BtnPickChar=$btnPickChar;
        CharImg=$charImg; CharHop=$charHop; CharFlip=$charFlip; CharTilt=$charTilt;
        Timer=$timer; HopStep=0; HideAt=(Get-Date).AddSeconds(9);
        IsDragging=$false; DraggedMoved=$false;
        Dir=-1; WalkTick=0; IdleTick=0; PauseUntil=(Get-Date).AddSeconds(4); NextRoast=(Get-Date).AddSeconds(30)
    }
    $charHitBox.Add_MouseEnter({
        if ($script:WpfWidget -and $script:WpfWidget.Tag -and -not $script:WpfWidget.Tag.IsDragging) { $script:WpfWidget.Tag.HopStep = 4 }
    })
    $timer.Add_Tick({
        if (-not $script:WpfWidget) { return }
        $wRef = $script:WpfWidget
        $tg = $wRef.Tag
        if ($tg.IsDragging) { return }
        $now = Get-Date
        $tg.IdleTick++
        # 미세한 호흡 스쿼시/스트레치
        if ($tg.CharFlip) {
            $breath = 1.0 + (0.025 * [math]::Sin($tg.IdleTick * 0.25))
            $tg.CharFlip.ScaleY = $breath
        }
        if ($tg.HopStep -gt 0) {
            $offs = @(0, -8, -13, -7, -10, -3, 0)
            $tg.CharHop.Y = $offs[$tg.HopStep]
            if ($tg.CharTilt) { $tg.CharTilt.Angle = if (($tg.HopStep % 2) -eq 0) { 4 } else { -4 } }
            $tg.HopStep--
        } elseif ($script:WidgetRoam -and $now -ge $tg.PauseUntil) {
            # 바탕화면 하단을 따라 좌우로 뒤뚱뒤뚱 산책
            $wa = [Windows.SystemParameters]::WorkArea
            $step = 2.8
            $nextLeft = $wRef.Left + ($tg.Dir * $step)
            if ($nextLeft -lt ($wa.Left + 16)) {
                $tg.Dir = 1
                $tg.PauseUntil = $now.AddSeconds(5)
                if ($tg.CharTilt) { $tg.CharTilt.Angle = 0 }
                if ($now -ge $tg.NextRoast) {
                    $rm = Get-DesktopRoastMessage
                    if ($rm) { Show-WidgetBubble $rm $true }
                    $tg.NextRoast = $now.AddSeconds(85)
                }
            } elseif ($nextLeft -gt ($wa.Right - $wRef.Width - 16)) {
                $tg.Dir = -1
                $tg.PauseUntil = $now.AddSeconds(6)
                if ($tg.CharTilt) { $tg.CharTilt.Angle = 0 }
            } else {
                $wRef.Left = $nextLeft
                $tg.WalkTick++
                $tg.CharHop.Y = if (($tg.WalkTick % 4) -lt 2) { -4 } else { 0 }
                if ($tg.CharTilt) { $tg.CharTilt.Angle = if (($tg.WalkTick % 6) -lt 3) { -4.5 } else { 4.5 } }
                if ($tg.CharFlip) { $tg.CharFlip.ScaleX = if ($tg.Dir -lt 0) { 1 } else { -1 } }
                if (($tg.WalkTick % 65) -eq 0) {
                    $tg.PauseUntil = $now.AddSeconds(4)
                    if ($tg.CharTilt) { $tg.CharTilt.Angle = 0 }
                    if ($now -ge $tg.NextRoast) {
                        $rm = Get-DesktopRoastMessage
                        if ($rm) { Show-WidgetBubble $rm $true }
                        $tg.NextRoast = $now.AddSeconds(100)
                    }
                }
            }
        } else {
            $tg.CharHop.Y = 0
            if ($tg.CharTilt) { $tg.CharTilt.Angle = 0 }
            # 멈춰 있을 때 마우스 커서 쪽을 쳐다봄
            try {
                $cp = [System.Windows.Forms.Cursor]::Position
                $cx = $wRef.Left + $wRef.Width - 48
                if ($tg.CharFlip) { $tg.CharFlip.ScaleX = if ($cp.X -lt $cx) { 1 } else { -1 } }
            } catch {}
        }
        if ($tg.BubbleBorder.Visibility -eq 'Visible' -and $now -gt $tg.HideAt) {
            $tg.BubbleBorder.Visibility = 'Collapsed'
        }
        # 안전한 UI 스레드 바탕화면 새 파일 감지 (3초 주기 — ThreadPool FileSystemWatcher 크래시 원천 차단)
        if (($tg.IdleTick % 35) -eq 0 -and $tg.DeskPath -and $tg.KnownDeskFiles) {
            try {
                $curFiles = [IO.Directory]::GetFiles($tg.DeskPath)
                $newHit = $null
                foreach ($fp in $curFiles) {
                    $nm = [IO.Path]::GetFileName($fp)
                    if ($tg.KnownDeskFiles.Add($nm)) {
                        $ex = ([IO.Path]::GetExtension($nm)).ToLowerInvariant()
                        if ($ex -notin @('.lnk','.url','.ini','.tmp','.crdownload','.part') -and -not $nm.StartsWith('~$') -and -not $nm.StartsWith('.')) {
                            $newHit = $nm
                        }
                    }
                }
                if ($newHit) {
                    $today = Get-Date -Format 'yyyy-MM-dd'
                    if ($script:DesktopNagDate -ne $today) { $script:DesktopNagDate = $today; $script:DesktopNagCount = 0 }
                    if ($script:DesktopNagCount -lt $script:DesktopNagBudget) {
                        $script:DesktopNagCount++
                        $s = Get-DesktopCleanSummary
                        $cInfo = $script:CharacterMap[$script:CurrentCharId]
                        if ($s.ExtraVersions -gt 0) {
                            Show-WidgetBubble ($cInfo.VerWarn -f $newHit, $s.ExtraVersions) $true
                        } else {
                            Show-WidgetBubble ($cInfo.NewFile -f $newHit, $s.FileCount) $true
                        }
                    }
                }
            } catch {}
        }
    })
    $timer.Start()

    $w.Add_Closed({ Stop-DesktopWidget })
    $script:WpfWidget = $w
    $w.Show()

    # Windows 시스템 트레이 아이콘 등록 (우클릭으로 열기 / 캐릭터 변경 / 위젯 끄기)
    try {
        $ni = [System.Windows.Forms.NotifyIcon]::new()
        $ni.Text = '업무망 파일정리 도우미 위젯'
        try {
            $bytes = [Convert]::FromBase64String($info.B64)
            $ms = [IO.MemoryStream]::new($bytes)
            $bmp = [System.Drawing.Bitmap]::new($ms)
            $small = [System.Drawing.Bitmap]::new($bmp, 32, 32)
            $hIcon = $small.GetHicon()
            $ni.Icon = [System.Drawing.Icon]::FromHandle($hIcon)
            $bmp.Dispose(); $ms.Dispose()
        } catch {
            $ni.Icon = [System.Drawing.SystemIcons]::Application
        }
        $tMenu = [System.Windows.Forms.ContextMenuStrip]::new()
        $tiOpen = $tMenu.Items.Add('파일정리 도우미 열기')
        $tiOpen.Add_Click({ Start-DesktopQuickScan })
        $tiChar = $tMenu.Items.Add('캐릭터 디자인 바꾸기 (10종)...')
        $tiChar.Add_Click({ Show-WidgetCharacterPicker })
        $tiRoam = $tMenu.Items.Add('돌아다니기 켜기/끄기')
        $tiRoam.Add_Click({
            $script:WidgetRoam = -not $script:WidgetRoam
            Save-WidgetPrefs
            Show-WidgetBubble $(if ($script:WidgetRoam) { '다시 바탕화면 순찰을 시작할게요!' } else { '여기에 조용히 자리 잡을게요.' }) $true
        })
        [void]$tMenu.Items.Add([System.Windows.Forms.ToolStripSeparator]::new())
        $tiExit = $tMenu.Items.Add('위젯 끄기 (종료)')
        $tiExit.Add_Click({ Stop-DesktopWidget })
        $ni.ContextMenuStrip = $tMenu
        $ni.Add_DoubleClick({ Start-DesktopQuickScan })
        $ni.Visible = $true
        $script:WidgetTrayIcon = $ni
    } catch {}

    if ($script:WpfWindow) {
        $btn = $script:WpfWindow.FindName('BtnWidgetToggle')
        if ($btn) { $btn.Content = '위젯 끄기' }
    }

    # 초기 바탕화면 파일 스냅샷 저장 (UI 스레드 폴링용 — FileSystemWatcher ThreadPool 크래시 제거)
    $known = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    try {
        foreach ($fp in [IO.Directory]::GetFiles($desk)) { [void]$known.Add([IO.Path]::GetFileName($fp)) }
    } catch {}
    $w.Tag.DeskPath = $desk
    $w.Tag.KnownDeskFiles = $known
    $script:DesktopWatcher = $null

    $initSum = Get-DesktopCleanSummary
    Show-WidgetBubble ($info.Greet + "`n현재 파일 $($initSum.FileCount)개 (버전 후보 $($initSum.ExtraVersions)개)") $true
}

function Toggle-DesktopWidget {
    if ($script:WpfWidget) {
        Stop-DesktopWidget
        Set-Status '바탕화면 캐릭터 위젯을 숨겼습니다.'
    } else {
        Show-DesktopWidget
        Set-Status '바탕화면 캐릭터 위젯이 우측 하단에서 실행 중입니다. (우클릭으로 캐릭터 변경)'
    }
}

function Start-DesktopQuickScan {
    # 1) WebApp 모드 실행 중이면 Edge 앱 창을 다시 앞으로 띄움
    if ($script:WebAppUrl) {
        try {
            $exe = if (Get-Command Find-AppBrowserExe -ErrorAction SilentlyContinue) { Find-AppBrowserExe } else { $null }
            if ($exe) {
                $profDir = Join-Path $env:TEMP 'OfflineFileCleanerEdgeApp'
                Start-Process -FilePath $exe -ArgumentList "--app=$($script:WebAppUrl) --window-size=1380,860 --user-data-dir=`"$profDir`" --no-first-run"
            } else {
                Start-Process $script:WebAppUrl
            }
            return
        } catch {}
    }
    # 2) 단독 위젯(-WidgetOnly) 모드에서 클릭 시 전체 정리 프로그램 실행
    if ($WidgetOnly -and $script:EntryScript -and [IO.File]::Exists($script:EntryScript)) {
        try {
            Save-WidgetPrefs
            $psExe = Join-Path $PSHOME 'powershell.exe'
            Start-Process -FilePath $psExe -WindowStyle Hidden -ArgumentList "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -STA -File `"$($script:EntryScript)`""
            Show-WidgetBubble '파일정리 도우미를 여는 중입니다!' $true
            # 메인 앱이 자체 위젯을 띄우므로 잠시 후 단독 위젯 프로세스 종료 (중복 위젯 방지)
            $closeTimer = [Windows.Threading.DispatcherTimer]::new()
            $closeTimer.Interval = [TimeSpan]::FromMilliseconds(1400)
            $closeTimer.Add_Tick({
                param($s,$e)
                $s.Stop()
                Stop-DesktopWidget
            })
            $closeTimer.Start()
            return
        } catch {}
    }
    # 3) WPF 레거시 폴백
    $desk = [Environment]::GetFolderPath('DesktopDirectory')
    if (-not $desk -or -not [IO.Directory]::Exists($desk)) { Show-Msg '바탕화면 폴더를 찾을 수 없습니다.'; return }
    if ($script:WpfWindow) {
        if ($script:WpfWindow.WindowState -eq 'Minimized') { $script:WpfWindow.WindowState = 'Normal' }
        [void]$script:WpfWindow.Activate()
    }
    $txtRoot.Text = $desk
    $script:Cache = $null
    Run-Batch
}

# =====================================================================
# WPF Fluent 메인 창 실행기
# =====================================================================
function Start-WpfFluentApp {
    # 기존 엔진과 호환되는 DataTable 생성
    $script:table = New-Object System.Data.DataTable
    [void]$script:table.Columns.Add('선택', [bool])
    [void]$script:table.Columns.Add('그룹')
    [void]$script:table.Columns.Add('이름')
    [void]$script:table.Columns.Add('폴더')
    [void]$script:table.Columns.Add('크기(MB)', [double])
    [void]$script:table.Columns.Add('크기(바이트)', [long])
    [void]$script:table.Columns.Add('수정일', [datetime])
    [void]$script:table.Columns.Add('비고')
    [void]$script:table.Columns.Add('이동할 위치')
    [void]$script:table.Columns.Add('전체경로')

    # 엔진 호환 설정 객체
    $script:numLarge  = [pscustomobject]@{ Value = 100 }
    $script:numOld    = [pscustomobject]@{ Value = 3 }
    $script:numMinDup = [pscustomobject]@{ Value = 0 }
    $script:cmbKeep   = [pscustomobject]@{ SelectedIndex = 0 }
    $script:chkOpen   = [pscustomobject]@{ Checked = $false }
    $script:lblInfo   = [pscustomobject]@{ Text = '' }
    $script:form      = $null
    $script:grid      = [pscustomobject]@{ SelectedRows = @(); DataSource = $script:table }
    $script:grid | Add-Member -MemberType ScriptMethod -Name EndEdit -Value { return $true } -Force

    [xml]$mainXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="업무망 파일정리 도우미 2.5" Width="1380" Height="870" MinWidth="1120" MinHeight="720"
        WindowStartupLocation="CenterScreen" Background="#FFFFFF" FontFamily="Malgun Gothic"
        UseLayoutRounding="True" SnapsToDevicePixels="True" TextOptions.TextFormattingMode="Display">
  <Window.Resources>
    <!-- 1. 슬림 스크롤바 -->
    <Style TargetType="ScrollBar">
      <Setter Property="Width" Value="6"/>
      <Setter Property="MinWidth" Value="6"/>
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ScrollBar">
            <Grid Background="Transparent" Margin="1,2">
              <Track x:Name="PART_Track" IsDirectionReversed="True">
                <Track.Thumb>
                  <Thumb>
                    <Thumb.Template>
                      <ControlTemplate TargetType="Thumb">
                        <Border x:Name="thumbBd" Background="#D1D5DB" CornerRadius="3"/>
                        <ControlTemplate.Triggers>
                          <Trigger Property="IsMouseOver" Value="True">
                            <Setter TargetName="thumbBd" Property="Background" Value="#9CA3AF"/>
                          </Trigger>
                        </ControlTemplate.Triggers>
                      </ControlTemplate>
                    </Thumb.Template>
                  </Thumb>
                </Track.Thumb>
              </Track>
            </Grid>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <!-- 2. 절제된 입력창 (Placeholder 지원) -->
    <Style x:Key="ModernTextBox" TargetType="TextBox">
      <Setter Property="Height" Value="34"/>
      <Setter Property="Background" Value="#F7F8FA"/>
      <Setter Property="Foreground" Value="#111827"/>
      <Setter Property="BorderBrush" Value="#E5E7EB"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="Padding" Value="10,0"/>
      <Setter Property="FontSize" Value="12.5"/>
      <Setter Property="VerticalContentAlignment" Value="Center"/>
      <Setter Property="CaretBrush" Value="#1D4ED8"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="TextBox">
            <Border x:Name="bd" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}"
                    BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="6">
              <Grid>
                <ScrollViewer x:Name="PART_ContentHost" Margin="{TemplateBinding Padding}" VerticalAlignment="{TemplateBinding VerticalContentAlignment}"/>
                <TextBlock x:Name="ph" Text="{TemplateBinding Tag}" Margin="{TemplateBinding Padding}"
                           VerticalAlignment="{TemplateBinding VerticalContentAlignment}" Foreground="#9CA3AF"
                           FontSize="{TemplateBinding FontSize}" IsHitTestVisible="False" Visibility="Collapsed"/>
              </Grid>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="Text" Value="">
                <Setter TargetName="ph" Property="Visibility" Value="Visible"/>
              </Trigger>
              <Trigger Property="IsKeyboardFocused" Value="True">
                <Setter TargetName="bd" Property="Background" Value="#FFFFFF"/>
                <Setter TargetName="bd" Property="BorderBrush" Value="#1D4ED8"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <!-- 3. 깔끔한 체크박스 -->
    <Style x:Key="GridCheckStyle" TargetType="CheckBox">
      <Setter Property="HorizontalAlignment" Value="Center"/>
      <Setter Property="VerticalAlignment" Value="Center"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="CheckBox">
            <Border x:Name="box" Width="16" Height="16" CornerRadius="4" Background="#FFFFFF" BorderBrush="#D1D5DB" BorderThickness="1.2">
              <Path x:Name="chk" Data="M3.2,8 L6.4,11.2 L12.8,4.6" Stroke="#FFFFFF" StrokeThickness="1.9"
                    StrokeStartLineCap="Round" StrokeEndLineCap="Round" StrokeLineJoin="Round" Visibility="Collapsed"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsChecked" Value="True">
                <Setter TargetName="box" Property="Background" Value="#1D4ED8"/>
                <Setter TargetName="box" Property="BorderBrush" Value="#1D4ED8"/>
                <Setter TargetName="chk" Property="Visibility" Value="Visible"/>
              </Trigger>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="box" Property="BorderBrush" Value="#1D4ED8"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <!-- 4. 좌측 네비게이션 (좌측 2.5px 액티브 바, 과한 배경 없음) -->
    <Style x:Key="NavBtn" TargetType="Button">
      <Setter Property="Height" Value="36"/>
      <Setter Property="HorizontalContentAlignment" Value="Left"/>
      <Setter Property="Padding" Value="12,0,10,0"/>
      <Setter Property="Margin" Value="0,1"/>
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="Foreground" Value="#4B5563"/>
      <Setter Property="BorderBrush" Value="Transparent"/>
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="FontSize" Value="12.5"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="bd" Background="{TemplateBinding Background}" CornerRadius="6" Padding="{TemplateBinding Padding}">
              <Grid>
                <Border x:Name="accent" Width="2.5" Height="15" CornerRadius="1.5" HorizontalAlignment="Left" Margin="-8,0,0,0"
                        Background="{TemplateBinding BorderBrush}"/>
                <ContentPresenter VerticalAlignment="Center"/>
              </Grid>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="bd" Property="Background" Value="#ECEFF3"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <!-- 5. 서브 필터 탭 (알약 배지 금지 -> 깔끔한 언더라인/텍스트 탭) -->
    <Style x:Key="PillBtn" TargetType="Button">
      <Setter Property="Height" Value="30"/>
      <Setter Property="Padding" Value="10,0"/>
      <Setter Property="Margin" Value="0,0,4,0"/>
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="Foreground" Value="#4B5563"/>
      <Setter Property="BorderBrush" Value="Transparent"/>
      <Setter Property="BorderThickness" Value="0,0,0,2"/>
      <Setter Property="FontSize" Value="12.5"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="bd" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="{TemplateBinding BorderThickness}" Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter Property="Foreground" Value="#111827"/>
                <Setter TargetName="bd" Property="BorderBrush" Value="#93C5FD"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <!-- 6. 유일한 프라이머리 CTA 버튼 -->
    <Style x:Key="PrimaryBtn" TargetType="Button">
      <Setter Property="Height" Value="40"/>
      <Setter Property="Background" Value="#1D4ED8"/>
      <Setter Property="Foreground" Value="#FFFFFF"/>
      <Setter Property="FontWeight" Value="Bold"/>
      <Setter Property="FontSize" Value="12.5"/>
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="bd" Background="{TemplateBinding Background}" CornerRadius="7" Padding="14,0">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="bd" Property="Background" Value="#1E40AF"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter TargetName="bd" Property="Background" Value="#E5E7EB"/>
                <Setter Property="Foreground" Value="#9CA3AF"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <!-- 7. 고스트 보조 액션 버튼 (테두리 벽 제거) -->
    <Style x:Key="SoftBtn" TargetType="Button">
      <Setter Property="Height" Value="32"/>
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="Foreground" Value="#374151"/>
      <Setter Property="BorderBrush" Value="Transparent"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="FontSize" Value="12"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="bd" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="6" Padding="9,0">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="bd" Property="Background" Value="#F3F4F6"/>
                <Setter Property="Foreground" Value="#111827"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter Property="Opacity" Value="0.4"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <!-- 8. 세그먼트 캐릭터 선택 -->
    <Style x:Key="SegBtn" TargetType="Button">
      <Setter Property="Height" Value="25"/>
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="Foreground" Value="#6B7280"/>
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="FontSize" Value="11"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="bd" Background="{TemplateBinding Background}" CornerRadius="5">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter Property="Foreground" Value="#111827"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <!-- 9. DataGrid 모던 행/셀 스타일 -->
    <Style TargetType="DataGridRow">
      <Setter Property="Background" Value="#FFFFFF"/>
      <Setter Property="Foreground" Value="#111827"/>
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="SnapsToDevicePixels" Value="True"/>
      <Style.Triggers>
        <Trigger Property="IsMouseOver" Value="True">
          <Setter Property="Background" Value="#F9FAFB"/>
        </Trigger>
        <Trigger Property="IsSelected" Value="True">
          <Setter Property="Background" Value="#EFF6FF"/>
          <Setter Property="Foreground" Value="#1E3A8A"/>
        </Trigger>
      </Style.Triggers>
    </Style>
    <Style TargetType="DataGridCell">
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="Padding" Value="6,0"/>
      <Setter Property="VerticalAlignment" Value="Center"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="DataGridCell">
            <Border Background="Transparent" Padding="{TemplateBinding Padding}">
              <ContentPresenter VerticalAlignment="Center"/>
            </Border>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
  </Window.Resources>

  <Grid>
    <Grid.ColumnDefinitions>
      <ColumnDefinition Width="228"/>
      <ColumnDefinition Width="*"/>
      <ColumnDefinition Width="308"/>
    </Grid.ColumnDefinitions>

    <!-- 1열: 건축적 스톤 톤 좌측 사이드바 (카드 중첩 없이 깔끔한 구분선) -->
    <Border Grid.Column="0" Background="#F7F8FA" BorderBrush="#E5E7EB" BorderThickness="0,0,1,0" Padding="14,18,14,14">
      <DockPanel LastChildFill="True">
        <!-- 브랜드 워드마크 (장식 알약 배지 제거) -->
        <StackPanel DockPanel.Dock="Top" Margin="6,0,6,20">
          <StackPanel Orientation="Horizontal" VerticalAlignment="Bottom">
            <TextBlock Text="파일정리 도우미" FontSize="15.5" FontWeight="Bold" Foreground="#111827"/>
            <TextBlock Text=" 2.5" FontSize="12" Foreground="#6B7280" VerticalAlignment="Bottom" Margin="2,0,0,1"/>
          </StackPanel>
          <TextBlock Text="오프라인 로컬 정리 도구" FontSize="11" Foreground="#6B7280" Margin="0,3,0,0"/>
        </StackPanel>

        <!-- 하단 고정: 캐릭터 위젯 영역 + 라이선스 (중첩 카드 대신 hairline divider) -->
        <StackPanel DockPanel.Dock="Bottom" Margin="0,12,0,0">
          <Border Height="1" Background="#E5E7EB" Margin="2,0,2,12"/>
          <Grid Margin="4,0,4,0">
            <Grid.ColumnDefinitions>
              <ColumnDefinition Width="40"/>
              <ColumnDefinition Width="*"/>
            </Grid.ColumnDefinitions>
            <Image x:Name="SidebarCharImg" Width="36" Height="36" Stretch="Uniform" RenderOptions.BitmapScalingMode="HighQuality" HorizontalAlignment="Left"/>
            <StackPanel Grid.Column="1" Margin="8,0,0,0" VerticalAlignment="Center">
              <TextBlock Text="바탕화면 위젯" FontSize="11.5" FontWeight="SemiBold" Foreground="#111827"/>
              <TextBlock x:Name="SidebarCharName" Text="모찌 - 기본 도우미" FontSize="10.5" Foreground="#6B7280" TextTrimming="CharacterEllipsis" Margin="0,1,0,0"/>
            </StackPanel>
          </Grid>
          <Border Background="#ECEFF3" CornerRadius="6" Padding="2" Margin="2,8,2,6">
            <UniformGrid Columns="4">
              <Button x:Name="BtnCharMochi" Content="모찌" Style="{StaticResource SegBtn}"/>
              <Button x:Name="BtnCharButter" Content="버터" Style="{StaticResource SegBtn}"/>
              <Button x:Name="BtnCharKkamang" Content="까망" Style="{StaticResource SegBtn}"/>
              <Button x:Name="BtnCharPeng" Content="펭" Style="{StaticResource SegBtn}"/>
            </UniformGrid>
          </Border>
          <Button x:Name="BtnWidgetToggle" Content="위젯 켜기" Style="{StaticResource SoftBtn}" Height="28" FontSize="11.5" Background="#FFFFFF" BorderBrush="#E5E7EB" Margin="2,0,2,8"/>
          <Button x:Name="BtnLicense" Style="{StaticResource SoftBtn}" Height="30" HorizontalContentAlignment="Left" Padding="6,0" Foreground="#1D4ED8">
            <TextBlock x:Name="TxtLicenseBadge" Text="무료판 - 정식 등록(4,900원)" FontSize="11" FontWeight="SemiBold"/>
          </Button>
        </StackPanel>

        <!-- 네비게이션 메뉴 -->
        <ScrollViewer VerticalScrollBarVisibility="Auto">
          <StackPanel>
            <Button x:Name="NavHome" Style="{StaticResource NavBtn}">
              <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                <Path Data="M13,2 L4,14 L11,14 L10,22 L20,10 L13,10 Z" Stroke="{Binding Foreground, RelativeSource={RelativeSource AncestorType=Button}}" StrokeThickness="1.6" StrokeLineJoin="Round" Fill="Transparent" Width="14" Height="14" Stretch="Uniform" Margin="0,0,10,0"/>
                <TextBlock Text="빠른 정리" VerticalAlignment="Center"/>
              </StackPanel>
            </Button>
            <Button x:Name="NavDup" Style="{StaticResource NavBtn}">
              <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                <Path Data="M8,8 H19 V19 H8 Z M5,15 H4 V4 H15 V5" Stroke="{Binding Foreground, RelativeSource={RelativeSource AncestorType=Button}}" StrokeThickness="1.6" StrokeLineJoin="Round" Fill="Transparent" Width="14" Height="14" Stretch="Uniform" Margin="0,0,10,0"/>
                <TextBlock Text="중복 / 버전 정리" VerticalAlignment="Center"/>
              </StackPanel>
            </Button>
            <Button x:Name="NavAge" Style="{StaticResource NavBtn}">
              <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                <Path Data="M12,6 V12 L16,14 M21,12 A9,9 0 1 1 3,12 A9,9 0 1 1 21,12 Z" Stroke="{Binding Foreground, RelativeSource={RelativeSource AncestorType=Button}}" StrokeThickness="1.6" StrokeStartLineCap="Round" StrokeEndLineCap="Round" Fill="Transparent" Width="14" Height="14" Stretch="Uniform" Margin="0,0,10,0"/>
                <TextBlock Text="용량 / 오래된 파일" VerticalAlignment="Center"/>
              </StackPanel>
            </Button>

            <Border Height="1" Background="#E5E7EB" Margin="6,10"/>

            <Button x:Name="NavPii" Style="{StaticResource NavBtn}">
              <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                <Path Data="M12,3 L19,6 V12 C19,16.5 16,19.8 12,21 C8,19.8 5,16.5 5,12 V6 Z" Stroke="{Binding Foreground, RelativeSource={RelativeSource AncestorType=Button}}" StrokeThickness="1.6" StrokeLineJoin="Round" Fill="Transparent" Width="14" Height="14" Stretch="Uniform" Margin="0,0,10,0"/>
                <TextBlock Text="개인정보 점검" VerticalAlignment="Center"/>
              </StackPanel>
            </Button>
            <Button x:Name="NavDiff" Style="{StaticResource NavBtn}">
              <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                <Path Data="M4,5 H11 V19 H4 Z M13,5 H20 V19 H13 Z" Stroke="{Binding Foreground, RelativeSource={RelativeSource AncestorType=Button}}" StrokeThickness="1.6" StrokeLineJoin="Round" Fill="Transparent" Width="14" Height="14" Stretch="Uniform" Margin="0,0,10,0"/>
                <TextBlock Text="문서 변경점 비교" VerticalAlignment="Center"/>
              </StackPanel>
            </Button>
            <Button x:Name="NavHandover" Style="{StaticResource NavBtn}">
              <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                <Path Data="M3,7 L12,3 L21,7 L21,17 L12,21 L3,17 Z M3,7 L12,11 L21,7 M12,11 V21" Stroke="{Binding Foreground, RelativeSource={RelativeSource AncestorType=Button}}" StrokeThickness="1.5" StrokeLineJoin="Round" Fill="Transparent" Width="14" Height="14" Stretch="Uniform" Margin="0,0,10,0"/>
                <TextBlock Text="인수인계 패키지" VerticalAlignment="Center"/>
              </StackPanel>
            </Button>

            <Border Height="1" Background="#E5E7EB" Margin="6,10"/>

            <Button x:Name="NavBackup" Style="{StaticResource NavBtn}">
              <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                <Path Data="M4,15 V19 H20 V15 M12,4 V14 M8,10 L12,14 L16,10" Stroke="{Binding Foreground, RelativeSource={RelativeSource AncestorType=Button}}" StrokeThickness="1.6" StrokeStartLineCap="Round" StrokeEndLineCap="Round" StrokeLineJoin="Round" Fill="Transparent" Width="14" Height="14" Stretch="Uniform" Margin="0,0,10,0"/>
                <TextBlock Text="PC 백업 / 복원" VerticalAlignment="Center"/>
              </StackPanel>
            </Button>
            <Button x:Name="NavOrganize" Style="{StaticResource NavBtn}">
              <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                <Path Data="M3,6 H10 L12,8 H21 V18 H3 Z" Stroke="{Binding Foreground, RelativeSource={RelativeSource AncestorType=Button}}" StrokeThickness="1.6" StrokeLineJoin="Round" Fill="Transparent" Width="14" Height="14" Stretch="Uniform" Margin="0,0,10,0"/>
                <TextBlock Text="확장자 / 날짜별 정리" VerticalAlignment="Center"/>
              </StackPanel>
            </Button>
          </StackPanel>
        </ScrollViewer>
      </DockPanel>
    </Border>

    <!-- 2열: 중앙 메인 워크스페이스 (카드 테두리 없이 바로 작업 테이블 진입) -->
    <Grid Grid.Column="1" Background="#FFFFFF">
      <Grid.RowDefinitions>
        <RowDefinition Height="Auto"/>
        <RowDefinition Height="Auto"/>
        <RowDefinition Height="Auto"/>
        <RowDefinition Height="*"/>
        <RowDefinition Height="Auto"/>
      </Grid.RowDefinitions>

      <!-- 1행: 컴팩트 대상 폴더 바 -->
      <Border Grid.Row="0" BorderBrush="#E5E7EB" BorderThickness="0,0,0,1" Padding="20,12">
        <Grid>
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="*"/>
            <ColumnDefinition Width="Auto"/>
          </Grid.ColumnDefinitions>
          <TextBox x:Name="TxtRoot" Grid.Column="0" Style="{StaticResource ModernTextBox}" Tag="정리할 폴더 경로를 선택하거나 붙여넣으세요..."/>
          <StackPanel Grid.Column="1" Orientation="Horizontal" Margin="8,0,0,0">
            <Button x:Name="BtnBrowse" Content="폴더 선택" Style="{StaticResource SoftBtn}" Background="#F3F4F6"/>
            <Button x:Name="BtnDesktop" Content="바탕화면" Style="{StaticResource SoftBtn}" Margin="4,0,0,0"/>
            <Button x:Name="BtnOpenRoot" Content="열기" Style="{StaticResource SoftBtn}" Margin="2,0,0,0"/>
            <Button x:Name="BtnRescan" Content="새로고침" Style="{StaticResource SoftBtn}" Margin="2,0,0,0"/>
          </StackPanel>
        </Grid>
      </Border>

      <!-- 2행: 절제된 요약 지표 스트립 (3개 박스 대신 1줄 구분선 지표) -->
      <Border Grid.Row="1" BorderBrush="#F3F4F6" BorderThickness="0,0,0,1" Padding="20,12">
        <Grid>
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="Auto"/>
            <ColumnDefinition Width="Auto"/>
            <ColumnDefinition Width="Auto"/>
            <ColumnDefinition Width="Auto"/>
            <ColumnDefinition Width="*"/>
          </Grid.ColumnDefinitions>
          <StackPanel Grid.Column="0" Margin="0,0,22,0">
            <TextBlock Text="선택 용량" FontSize="11" Foreground="#6B7280"/>
            <TextBlock x:Name="KpiSize" Text="0.0 MB" FontSize="19" FontWeight="Bold" Foreground="#1D4ED8" Margin="0,1,0,0"/>
          </StackPanel>
          <Border Grid.Column="1" Width="1" Background="#E5E7EB" Margin="0,4,22,4"/>
          <StackPanel Grid.Column="2" Margin="0,0,22,0">
            <TextBlock Text="선택 / 전체" FontSize="11" Foreground="#6B7280"/>
            <TextBlock x:Name="KpiCount" Text="0개 / 0개" FontSize="19" FontWeight="Bold" Foreground="#111827" Margin="0,1,0,0"/>
          </StackPanel>
          <Border Grid.Column="3" Width="1" Background="#E5E7EB" Margin="0,4,22,4"/>
          <StackPanel Grid.Column="4" VerticalAlignment="Center">
            <TextBlock x:Name="KpiTitle" Text="현재 안내" FontSize="12" FontWeight="SemiBold" Foreground="#111827"/>
            <TextBlock x:Name="KpiDesc" Text="폴더를 선택하고 좌측 메뉴에서 검사를 시작하세요." FontSize="11.5" Foreground="#6B7280" TextTrimming="CharacterEllipsis" Margin="0,2,0,0"/>
          </StackPanel>
        </Grid>
      </Border>

      <!-- 3행: 서브 필터 탭 + 인라인 검색 (단일 행 깔끔한 정렬) -->
      <Border Grid.Row="2" BorderBrush="#E5E7EB" BorderThickness="0,0,0,1" Padding="18,6,20,0">
        <DockPanel LastChildFill="True">
          <TextBox x:Name="TxtFilter" DockPanel.Dock="Right" Width="180" Height="28" Margin="8,0,0,6" Style="{StaticResource ModernTextBox}"
                   Tag="결과 필터 검색..." ToolTip="파일명 또는 폴더명으로 결과 필터링"/>
          <ScrollViewer HorizontalScrollBarVisibility="Auto" VerticalScrollBarVisibility="Disabled">
            <StackPanel x:Name="SubActionBar" Orientation="Horizontal" VerticalAlignment="Bottom"/>
          </ScrollViewer>
        </DockPanel>
      </Border>

      <!-- 4행: 전체 폭 라이브 파일 DataGrid (테두리 상자 중첩 제거) -->
      <DataGrid x:Name="MainGrid" Grid.Row="3" AutoGenerateColumns="False" CanUserAddRows="False" CanUserDeleteRows="False"
                HeadersVisibility="Column" GridLinesVisibility="Horizontal" HorizontalGridLinesBrush="#F3F4F6"
                RowHeight="36" Background="#FFFFFF" BorderThickness="0" Padding="12,0"
                HorizontalScrollBarVisibility="Auto" SelectionMode="Extended" IsReadOnly="False">
        <DataGrid.ColumnHeaderStyle>
          <Style TargetType="DataGridColumnHeader">
            <Setter Property="Background" Value="#FFFFFF"/>
            <Setter Property="Foreground" Value="#6B7280"/>
            <Setter Property="FontWeight" Value="SemiBold"/>
            <Setter Property="FontSize" Value="11.5"/>
            <Setter Property="Padding" Value="6,10"/>
            <Setter Property="BorderBrush" Value="#E5E7EB"/>
            <Setter Property="BorderThickness" Value="0,0,0,1"/>
          </Style>
        </DataGrid.ColumnHeaderStyle>
        <DataGrid.Columns>
          <DataGridTemplateColumn Width="44">
            <DataGridTemplateColumn.Header>
              <CheckBox x:Name="ChkSelectAll" Style="{StaticResource GridCheckStyle}" ToolTip="전체 선택 / 해제 (남김 파일 제외)"/>
            </DataGridTemplateColumn.Header>
            <DataGridTemplateColumn.CellTemplate>
              <DataTemplate>
                <CheckBox IsChecked="{Binding 선택, Mode=TwoWay, UpdateSourceTrigger=PropertyChanged}" Style="{StaticResource GridCheckStyle}"/>
              </DataTemplate>
            </DataGridTemplateColumn.CellTemplate>
          </DataGridTemplateColumn>
          <DataGridTextColumn Header="그룹" Binding="{Binding 그룹}" Width="84" IsReadOnly="True"/>
          <DataGridTextColumn Header="파일명" Binding="{Binding 이름}" Width="1.5*" IsReadOnly="True">
            <DataGridTextColumn.ElementStyle>
              <Style TargetType="TextBlock">
                <Setter Property="TextTrimming" Value="CharacterEllipsis"/>
                <Setter Property="VerticalAlignment" Value="Center"/>
                <Setter Property="FontWeight" Value="Medium"/>
              </Style>
            </DataGridTextColumn.ElementStyle>
          </DataGridTextColumn>
          <DataGridTextColumn Header="크기(MB)" Binding="{Binding 크기(MB), StringFormat=N2}" Width="72" IsReadOnly="True">
            <DataGridTextColumn.ElementStyle>
              <Style TargetType="TextBlock">
                <Setter Property="TextAlignment" Value="Right"/>
                <Setter Property="VerticalAlignment" Value="Center"/>
                <Setter Property="Foreground" Value="#4B5563"/>
              </Style>
            </DataGridTextColumn.ElementStyle>
          </DataGridTextColumn>
          <DataGridTextColumn Header="수정일" Binding="{Binding 수정일, StringFormat=yyyy-MM-dd}" Width="88" IsReadOnly="True">
            <DataGridTextColumn.ElementStyle>
              <Style TargetType="TextBlock">
                <Setter Property="VerticalAlignment" Value="Center"/>
                <Setter Property="Foreground" Value="#6B7280"/>
              </Style>
            </DataGridTextColumn.ElementStyle>
          </DataGridTextColumn>
          <DataGridTextColumn Header="처리 안내" Binding="{Binding 비고}" Width="1.25*" IsReadOnly="True">
            <DataGridTextColumn.ElementStyle>
              <Style TargetType="TextBlock">
                <Setter Property="TextTrimming" Value="CharacterEllipsis"/>
                <Setter Property="VerticalAlignment" Value="Center"/>
                <Setter Property="Foreground" Value="#4B5563"/>
              </Style>
            </DataGridTextColumn.ElementStyle>
          </DataGridTextColumn>
        </DataGrid.Columns>
      </DataGrid>

      <!-- 5행: 슬림 상태 바 -->
      <Border Grid.Row="4" Background="#F9FAFB" BorderBrush="#E5E7EB" BorderThickness="0,1,0,0" Padding="18,6">
        <DockPanel>
          <Button x:Name="BtnStop" DockPanel.Dock="Right" Content="중지" Style="{StaticResource SoftBtn}" Height="24" Width="56" FontSize="11" IsEnabled="False"/>
          <TextBlock x:Name="StatusText" Text="준비됨 - 기본 파일 정리 무료 무제한" VerticalAlignment="Center" FontSize="11" Foreground="#6B7280"/>
        </DockPanel>
      </Border>
    </Grid>

    <!-- 3열: 우측 파일 인스펙터 & 실행 패널 (중첩 카드 없이 여백과 구분선만 사용) -->
    <Border Grid.Column="2" Background="#FAFAFB" BorderBrush="#E5E7EB" BorderThickness="1,0,0,0" Padding="18,16">
      <DockPanel LastChildFill="True">
        <!-- 하단 실행 영역 (단일 Primary CTA + 깔끔한 보조 링크) -->
        <StackPanel DockPanel.Dock="Bottom" Margin="0,14,0,0">
          <Button x:Name="BtnQuarantine" Content="안전 격리 폴더로 이동 (0)" Style="{StaticResource PrimaryBtn}" Margin="0,0,0,8"/>
          <UniformGrid Columns="2" Margin="0,0,0,10">
            <Button x:Name="BtnExKeep" Content="남김 외 모두 선택" Style="{StaticResource SoftBtn}" Height="30" Background="#FFFFFF" BorderBrush="#E5E7EB" Margin="0,0,4,0"/>
            <Button x:Name="BtnClearSel" Content="선택 해제" Style="{StaticResource SoftBtn}" Height="30" Background="#FFFFFF" BorderBrush="#E5E7EB" Margin="4,0,0,0"/>
          </UniformGrid>
          <Border Height="1" Background="#E5E7EB" Margin="0,0,0,8"/>
          <UniformGrid Columns="4">
            <Button x:Name="BtnUndo" Content="되돌리기" Style="{StaticResource SoftBtn}" Height="28" FontSize="11" Padding="2,0" ToolTip="마지막 이동 되돌리기"/>
            <Button x:Name="BtnManageQ" Content="삭제예정" Style="{StaticResource SoftBtn}" Height="28" FontSize="11" Padding="2,0" ToolTip="삭제예정 격리 폴더 관리"/>
            <Button x:Name="BtnOrgRun" Content="분류이동" Style="{StaticResource SoftBtn}" Height="28" FontSize="11" Padding="2,0" ToolTip="확장자/날짜별 분류 이동 실행"/>
            <Button x:Name="BtnExportCsv" Content="CSV" Style="{StaticResource SoftBtn}" Height="28" FontSize="11" Padding="2,0" ToolTip="결과 목록 CSV 저장 (Pro)"/>
          </UniformGrid>
        </StackPanel>

        <!-- 상단 선택 파일 정보 -->
        <StackPanel DockPanel.Dock="Top">
          <TextBlock x:Name="DetName" Text="항목을 선택하세요" FontSize="13.5" FontWeight="Bold" Foreground="#111827" TextWrapping="Wrap"/>
          <TextBlock x:Name="DetMeta" Text="목록에서 파일을 누르면 상세와 본문이 표시됩니다." FontSize="11.5" Foreground="#6B7280" Margin="0,5,0,0" TextWrapping="Wrap"/>
          <TextBlock x:Name="DetPath" Text="" FontSize="10.5" Foreground="#9CA3AF" Margin="0,4,0,0" TextWrapping="Wrap"/>
          <StackPanel Orientation="Horizontal" Margin="0,10,0,12">
            <Button x:Name="BtnOpenItem" Content="폴더 열기" Style="{StaticResource SoftBtn}" Height="28" FontSize="11.5" Background="#FFFFFF" BorderBrush="#E5E7EB" Margin="0,0,6,0"/>
            <Button x:Name="BtnQuickDiff" Content="문서 비교" Style="{StaticResource SoftBtn}" Height="28" FontSize="11.5" Background="#FFFFFF" BorderBrush="#E5E7EB"/>
          </StackPanel>
          <Border Height="1" Background="#E5E7EB" Margin="0,0,0,10"/>
          <TextBlock Text="오프라인 본문 미리보기" FontSize="11.5" FontWeight="SemiBold" Foreground="#4B5563" Margin="0,0,0,6"/>
        </StackPanel>

        <!-- 본문 미리보기 -->
        <TextBox x:Name="DetPreview" IsReadOnly="True" TextWrapping="Wrap" VerticalScrollBarVisibility="Auto"
                 Background="Transparent" BorderThickness="0" Padding="0,2" FontSize="12" Foreground="#374151"
                 Text="문서(HWP, HWPX, DOCX, XLSX, PPTX, PDF, TXT)를 선택하면 앞부분 내용을 오프라인으로 미리 보여줍니다."/>
      </DockPanel>
    </Border>
  </Grid>
</Window>
'@

    $reader = [Xml.XmlNodeReader]::new($mainXaml)
    $win = [Windows.Markup.XamlReader]::Load($reader)
    $script:WpfWindow = $win
    $win.Dispatcher.Add_UnhandledException({
        param($s, $e)
        $e.Handled = $true
        Write-ErrLog 'WPF UI 오류' $e.Exception.ToString()
        Show-Msg ("작업 중 오류가 발생했습니다. 프로그램은 계속 사용할 수 있습니다.`n`n" + $e.Exception.Message) 'Error'
    })

    # 컨트롤 참조 바인딩 (모든 script: 함수 및 이벤트 클로저에서 안전하게 접근하도록 $script:Wpf에 통합 보관)
    $script:txtRoot = $win.FindName('TxtRoot')
    $script:Wpf = @{
        Win           = $win
        Grid          = $win.FindName('MainGrid')
        KpiSize       = $win.FindName('KpiSize')
        KpiCount      = $win.FindName('KpiCount')
        KpiTitle      = $win.FindName('KpiTitle')
        KpiDesc       = $win.FindName('KpiDesc')
        SubBar        = $win.FindName('SubActionBar')
        TxtFilter     = $win.FindName('TxtFilter')
        BtnQuarantine = $win.FindName('BtnQuarantine')
        BtnExKeep     = $win.FindName('BtnExKeep')
        BtnStop       = $win.FindName('BtnStop')
        StatusText    = $win.FindName('StatusText')
        DetName       = $win.FindName('DetName')
        DetMeta       = $win.FindName('DetMeta')
        DetPath       = $win.FindName('DetPath')
        DetPreview    = $win.FindName('DetPreview')
        TxtLicBadge   = $win.FindName('TxtLicenseBadge')
        NavButtons    = @($win.FindName('NavHome'), $win.FindName('NavDup'), $win.FindName('NavAge'), $win.FindName('NavPii'), $win.FindName('NavDiff'), $win.FindName('NavHandover'), $win.FindName('NavBackup'), $win.FindName('NavOrganize'))
    }

    $script:Wpf.Grid.ItemsSource = $script:table.DefaultView
    $script:txtRoot.Text = [Environment]::GetFolderPath('DesktopDirectory')

    # 엔진 <-> WPF UI 브릿지 오버라이드
    function script:Set-Status([string]$text) {
        if ($script:Wpf -and $script:Wpf.StatusText) { $script:Wpf.StatusText.Text = $text }
        Invoke-WpfDoEvents
    }
    $script:WpfLastPulse = [datetime]::MinValue
    function script:Pulse([string]$message) {
        if ($script:Cancel) { throw [OperationCanceledException]::new() }
        if (((Get-Date) - $script:WpfLastPulse).TotalMilliseconds -ge 120) {
            $script:WpfLastPulse = Get-Date
            if ($script:Wpf -and $script:Wpf.StatusText) { $script:Wpf.StatusText.Text = $message }
            Invoke-WpfDoEvents
        }
    }
    function script:Update-LicenseTitle {
        if (-not $script:Wpf) { return }
        if ($script:LicenseState -and $script:LicenseState.Valid) {
            if ($script:Wpf.Win) { $script:Wpf.Win.Title = "업무망 파일정리 도우미 $script:AppVersion - 등록: $($script:LicenseState.Name) ($($script:LicenseState.Email))" }
            if ($script:Wpf.TxtLicBadge) { $script:Wpf.TxtLicBadge.Text = "정식 등록: $($script:LicenseState.Name)" }
        } else {
            if ($script:Wpf.Win) { $script:Wpf.Win.Title = "업무망 파일정리 도우미 $script:AppVersion [무료판 - 기본 정리 무제한]" }
            if ($script:Wpf.TxtLicBadge) { $script:Wpf.TxtLicBadge.Text = '무료판 · 정식 등록(4,900원)' }
        }
    }
    function script:Show-Count {
        if (-not $script:Wpf) { return }
        if ($script:Wpf.KpiSize) { $script:Wpf.KpiSize.Text = ('{0:N1} MB' -f $script:SelMB) }
        if ($script:Wpf.KpiCount) { $script:Wpf.KpiCount.Text = ('{0:N0}개 / {1:N0}개' -f $script:SelCount, $script:table.Rows.Count) }
        if ($script:Wpf.BtnQuarantine) {
            $script:Wpf.BtnQuarantine.Content = ('안전 격리 폴더로 이동 ({0:N0})' -f $script:SelCount)
            $script:Wpf.BtnQuarantine.IsEnabled = (-not $script:Busy -and $script:SelCount -gt 0)
        }
        if ($script:Wpf.BtnExKeep) { $script:Wpf.BtnExKeep.IsEnabled = (-not $script:Busy -and (Test-BulkSelectionSafe)) }
    }
    function script:Update-Count {
        $k = 0; $mb = 0.0
        $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($r in $script:table.Rows) {
            if ($r['선택'] -and $seen.Add([string]$r['전체경로'])) { $k++; $mb += [double]$r['크기(MB)'] }
        }
        $script:SelCount = $k; $script:SelMB = $mb
        Show-Count
    }
    function script:Set-Busy([bool]$b) {
        $script:Busy = $b; $script:Cancel = $false
        if ($script:Wpf) {
            if ($script:Wpf.BtnStop) { $script:Wpf.BtnStop.IsEnabled = $b }
            if ($script:Wpf.BtnQuarantine) { $script:Wpf.BtnQuarantine.IsEnabled = (-not $b -and $script:SelCount -gt 0) }
            if ($script:Wpf.Win) { $script:Wpf.Win.Cursor = if ($b) { [Windows.Input.Cursors]::Wait } else { $null } }
        }
        Invoke-WpfDoEvents
    }
    function script:Format-Grid { }
    function script:Format-UXGrid { }
    function script:Update-PathPreview { }
    function script:Update-QuarantineIndicator { }
    function script:Start-Template([string]$title, [string]$desc) {
        $root = Get-Root; if (-not $root) { return $null }
        Set-Busy $true
        if ($script:Wpf) {
            if ($script:Wpf.KpiTitle) { $script:Wpf.KpiTitle.Text = $title }
            if ($script:Wpf.KpiDesc)  { $script:Wpf.KpiDesc.Text = $desc }
            if ($script:Wpf.Grid)     { $script:Wpf.Grid.ItemsSource = $null }
        }
        $script:lblInfo.Text = $desc
        $script:Suspend = $true
        $script:table.BeginLoadData()
        $script:table.Rows.Clear()
        $script:LastTemplate = $title
        try {
            $scan = Get-Scan $root
            if ($script:Cancel) {
                $script:table.EndLoadData(); $script:Suspend = $false
                if ($script:Wpf -and $script:Wpf.Grid) { $script:Wpf.Grid.ItemsSource = $script:table.DefaultView }
                Set-Busy $false; Set-Status '검사를 중지했습니다.'; return $null
            }
            return @{ Root=$root; Scan=$scan }
        } catch [OperationCanceledException] {
            $script:table.EndLoadData(); $script:Suspend = $false
            if ($script:Wpf -and $script:Wpf.Grid) { $script:Wpf.Grid.ItemsSource = $script:table.DefaultView }
            Set-Busy $false; Set-Status '검사를 중지했습니다.'; return $null
        } catch {
            $script:table.EndLoadData(); $script:Suspend = $false
            if ($script:Wpf -and $script:Wpf.Grid) { $script:Wpf.Grid.ItemsSource = $script:table.DefaultView }
            Set-Busy $false; Show-Msg $_.Exception.Message 'Error'; return $null
        }
    }
    function script:End-Template([string]$msg) {
        try { $script:table.EndLoadData() } catch {}
        $script:Suspend = $false
        if ($script:Wpf -and $script:Wpf.Grid) { $script:Wpf.Grid.ItemsSource = $script:table.DefaultView }
        Update-Count
        Set-Busy $false
        Set-Status $msg
    }

    # 테이블 체크박스 변경 시 KPI 실시간 반영
    $script:table.Add_RowChanged({ if (-not $script:Suspend) { Update-Count } })

    # 행 선택 시 우측 상세 & 본문 미리보기 갱신
    $script:Wpf.Grid.Add_SelectionChanged({
        $item = $script:Wpf.Grid.SelectedItem
        if (-not $item) { return }
        $row = $item.Row
        $full = [string]$row['전체경로']
        $script:Wpf.DetName.Text = [string]$row['이름']
        $script:Wpf.DetMeta.Text = ("그룹: {0} | 크기: {1:N2} MB | {2}" -f $row['그룹'], $row['크기(MB)'], $row['비고'])
        $script:Wpf.DetPath.Text = $full
        $script:Wpf.DetPreview.Text = '미리보기 없음 (일반 파일 또는 폴더)'
        if ([IO.File]::Exists($full)) {
            $fi = [IO.FileInfo]::new($full)
            if ($script:SensitiveDocExts -contains $fi.Extension.ToLowerInvariant()) {
                try {
                    $txt = Read-DocumentText $fi
                    if ($txt) {
                        $script:Wpf.DetPreview.Text = if ($txt.Length -gt 1200) { $txt.Substring(0, 1200) + "`r`n..." } else { $txt }
                    } else { $script:Wpf.DetPreview.Text = '(추출된 텍스트 없음)' }
                } catch { $script:Wpf.DetPreview.Text = '본문 미리보기 불가: ' + $_.Exception.Message }
            }
        }
    })

    # 검색 필터
    $script:Wpf.TxtFilter.Add_TextChanged({
        $q = ($script:Wpf.TxtFilter.Text -replace "'", "''").Trim()
        if ($q) { $script:table.DefaultView.RowFilter = "이름 LIKE '*$q*' OR 폴더 LIKE '*$q*' OR 비고 LIKE '*$q*' OR 그룹 LIKE '*$q*'" }
        else { $script:table.DefaultView.RowFilter = '' }
    })

    # 서브 필터 탭 빌더 (활성 탭 하단 블루 언더라인)
    function script:Set-WpfSubPills($defs) {
        $script:Wpf.SubBar.Children.Clear()
        $bc = [Windows.Media.BrushConverter]::new()
        $idx = 0
        foreach ($d in $defs) {
            $b = [Windows.Controls.Button]::new()
            $b.Content = $d[0]
            $b.Style = $script:Wpf.Win.FindResource('PillBtn')
            $b.Tag = $d[1]
            if ($idx -eq 0) {
                $b.BorderBrush = $bc.ConvertFromString('#1D4ED8')
                $b.Foreground  = $bc.ConvertFromString('#1D4ED8')
                $b.FontWeight  = 'SemiBold'
            }
            $b.Add_Click({
                param($s,$e)
                $bc2 = [Windows.Media.BrushConverter]::new()
                foreach ($ch in $script:Wpf.SubBar.Children) {
                    if ($ch -is [Windows.Controls.Button]) {
                        $ch.BorderBrush = [Windows.Media.Brushes]::Transparent
                        $ch.Foreground  = $bc2.ConvertFromString('#4B5563')
                        $ch.FontWeight  = 'Normal'
                    }
                }
                $s.BorderBrush = $bc2.ConvertFromString('#1D4ED8')
                $s.Foreground  = $bc2.ConvertFromString('#1D4ED8')
                $s.FontWeight  = 'SemiBold'
                Invoke-Safe $s.Tag
            })
            [void]$script:Wpf.SubBar.Children.Add($b)
            $idx++
        }
    }

    # 네비게이션 스타일 하이라이트 헬퍼 (좌측 3.5px 블루 인디케이터 + 소프트 블루 배경)
    function script:Set-WpfActiveNav($activeBtn) {
        $bc = [Windows.Media.BrushConverter]::new()
        foreach ($nb in $script:Wpf.NavButtons) {
            if ($nb -eq $activeBtn) {
                $nb.Background = $bc.ConvertFromString('#E8F0FE')
                $nb.Foreground = $bc.ConvertFromString('#1D4ED8')
                $nb.BorderBrush = $bc.ConvertFromString('#2563EB')
                $nb.FontWeight = 'Bold'
            } else {
                $nb.Background = [Windows.Media.Brushes]::Transparent
                $nb.Foreground = $bc.ConvertFromString('#475569')
                $nb.BorderBrush = [Windows.Media.Brushes]::Transparent
                $nb.FontWeight = 'Normal'
            }
        }
    }

    # 좌측 8개 네비게이션 이벤트
    $win.FindName('NavHome').Add_Click({
        Set-WpfActiveNav ($script:Wpf.Win.FindName('NavHome'))
        Set-WpfSubPills @(
            @('추천 일괄 정리', { Run-Batch }),
            @('바탕화면 바로 정리', { Start-DesktopQuickScan }),
            @('정리 안내', { Show-DiskHelp })
        )
        Invoke-Safe { Run-Batch }
    })
    $win.FindName('NavDup').Add_Click({
        Set-WpfActiveNav ($script:Wpf.Win.FindName('NavDup'))
        Set-WpfSubPills @(
            @('중복 파일 (SHA-256)', { Find-Duplicates }),
            @('여러 버전 파일', { Find-Versions }),
            @('사본 이름 파일', { Find-CopyNames }),
            @('유사 이름', { Find-Similar }),
            @('유사 문서 내용', { Find-Similar $true }),
            @('유사 사진', { Find-SimilarImages })
        )
        Invoke-Safe { Find-Duplicates }
    })
    $win.FindName('NavAge').Add_Click({
        Set-WpfActiveNav ($script:Wpf.Win.FindName('NavAge'))
        Set-WpfSubPills @(
            @('오래된 파일 (30일+)', { Find-OldDays 30 }),
            @('오래된 파일 (3년+)', { Find-Old }),
            @('큰 파일 (100MB+)', { Find-Large }),
            @('임시·쓰레기 파일', { Find-Junk }),
            @('빈 폴더', { Find-EmptyDirs }),
            @('폴더별 용량', { Show-FolderUsage })
        )
        Invoke-Safe { Find-OldDays 30 }
    })
    $win.FindName('NavPii').Add_Click({
        Set-WpfActiveNav ($script:Wpf.Win.FindName('NavPii'))
        Set-WpfSubPills @(
            @('개인정보·민감정보 점검 시작', { Find-SensitiveInfo }),
            @('점검표 CSV 저장 (Pro)', { Action-Export })
        )
        Invoke-Safe { Find-SensitiveInfo }
    })
    $win.FindName('NavDiff').Add_Click({
        Set-WpfActiveNav ($script:Wpf.Win.FindName('NavDiff'))
        Set-WpfSubPills @(
            @('문서 변경점 비교 창 열기', { Show-DocumentDiffDialog }),
            @('여러 버전 파일 먼저 찾기', { Find-Versions })
        )
        Invoke-Safe { Show-DocumentDiffDialog }
    })
    $win.FindName('NavHandover').Add_Click({
        Set-WpfActiveNav ($script:Wpf.Win.FindName('NavHandover'))
        Set-WpfSubPills @(
            @('인수인계 패키지 생성 (Pro)', { Show-HandoverPackDialog })
        )
        Invoke-Safe { Show-HandoverPackDialog }
    })
    $win.FindName('NavBackup').Add_Click({
        Set-WpfActiveNav ($script:Wpf.Win.FindName('NavBackup'))
        Set-WpfSubPills @(
            @('PC 백업 (Pro)', { Show-UpgradeBackup }),
            @('PC 복원 (Pro)', { Show-PcRestore })
        )
        Invoke-Safe { Show-UpgradeBackup }
    })
    $win.FindName('NavOrganize').Add_Click({
        Set-WpfActiveNav ($script:Wpf.Win.FindName('NavOrganize'))
        Set-WpfSubPills @(
            @('문서 종류별 분류', { Plan-Docs }),
            @('사진 날짜별 분류', { Plan-Photos }),
            @('분류 이동 실행', { Action-Organize })
        )
        Invoke-Safe { Plan-Docs }
    })

    # 상단 경로 바 이벤트
    $win.FindName('BtnBrowse').Add_Click({
        $d = [Windows.Forms.FolderBrowserDialog]::new()
        if ($d.ShowDialog() -eq 'OK') { $script:txtRoot.Text = $d.SelectedPath; $script:Cache = $null }
        $d.Dispose()
    })
    $win.FindName('BtnDesktop').Add_Click({ Start-DesktopQuickScan })
    $win.FindName('BtnOpenRoot').Add_Click({ $r = Get-Root; if ($r) { Open-InExplorer $r } })
    $win.FindName('BtnRescan').Add_Click({ $script:Cache = $null; Set-Status '캐시를 비웠습니다. 원하는 검사를 다시 실행하세요.' })

    # 캐릭터 4종 & 위젯 & 라이선스 이벤트
    $win.FindName('BtnCharMochi').Add_Click({ Set-ActiveCharacter 'mochi' })
    $win.FindName('BtnCharButter').Add_Click({ Set-ActiveCharacter 'butter' })
    $win.FindName('BtnCharKkamang').Add_Click({ Set-ActiveCharacter 'kkamang' })
    $win.FindName('BtnCharPeng').Add_Click({ Set-ActiveCharacter 'peng' })
    $win.FindName('BtnWidgetToggle').Add_Click({ Toggle-DesktopWidget })
    $win.FindName('BtnLicense').Add_Click({ [void](Show-LicenseDialog) })

    # 우측 상세 & 액션 버튼 이벤트
    $win.FindName('BtnOpenItem').Add_Click({ if ($script:Wpf.DetPath.Text -and (Test-PathAny $script:Wpf.DetPath.Text)) { Open-InExplorer $script:Wpf.DetPath.Text } })
    $win.FindName('BtnQuickDiff').Add_Click({ Invoke-Safe { Show-DocumentDiffDialog } })
    $script:Wpf.BtnQuarantine.Add_Click({ Invoke-Safe { Action-ToTrashFolder } })
    $script:Wpf.BtnExKeep.Add_Click({ Set-ChecksExceptKeep })
    $win.FindName('BtnClearSel').Add_Click({
        Set-AllChecks $false
        $ca = $script:Wpf.Win.FindName('ChkSelectAll'); if ($ca) { $ca.IsChecked = $false }
    })
    $chkAll = $win.FindName('ChkSelectAll')
    if ($chkAll) {
        $chkAll.Add_Click({
            param($s, $e)
            $val = [bool]$s.IsChecked
            $script:Suspend = $true
            try {
                foreach ($drv in $script:table.DefaultView) {
                    $r = $drv.Row
                    $note = [string]$r['비고']
                    if ($val -and $note.StartsWith('남김')) { continue }
                    $r['선택'] = $val
                }
            } finally { $script:Suspend = $false }
            Update-Count
        })
    }
    $win.FindName('BtnUndo').Add_Click({ Invoke-Safe { Action-Undo } })
    $win.FindName('BtnManageQ').Add_Click({ Invoke-Safe { Show-QuarantineManager } })
    $win.FindName('BtnOrgRun').Add_Click({ Invoke-Safe { Action-Organize } })
    $win.FindName('BtnExportCsv').Add_Click({ Invoke-Safe { Action-Export } })
    $script:Wpf.BtnStop.Add_Click({ $script:Cancel = $true; Set-Status '중지하는 중...' })

    # 초기 상태 세팅
    Set-ActiveCharacter 'mochi'
    [void](Load-OfflineLicense)
    Set-WpfActiveNav ($win.FindName('NavHome'))
    Set-WpfSubPills @(
        @('추천 일괄 정리', { Run-Batch }),
        @('바탕화면 정리', { Start-DesktopQuickScan }),
        @('정리 안내', { Show-DiskHelp })
    )
    Show-Count

    $win.Add_SourceInitialized({
        if ($script:Wpf -and $script:Wpf.Win) {
            try {
                # Windows 11 DWM 타이틀바 색상을 깨끗한 화이트(#FFFFFF)에 맞춤
                $hwnd = ([Windows.Interop.WindowInteropHelper]::new($script:Wpf.Win)).Handle
                $colorRef = 0x00FFFFFF
                [void][WpfDwmNative]::DwmSetWindowAttribute($hwnd, 35, [ref]$colorRef, 4)
            } catch {}
            $script:Wpf.Win.WindowState = 'Normal'
            $script:Wpf.Win.Topmost = $true
            [void]$script:Wpf.Win.Activate()
            $script:Wpf.Win.Topmost = $false
        }
    })
    $win.Add_Closing({
        param($s, $e)
        if ($script:Busy) { $script:Cancel = $true; $e.Cancel = $true; Set-Status '작업을 멈추는 중입니다...' }
    })

    try {
        if ($BuildOnly) { return }
        [void]$win.ShowDialog()
    } finally {
        if (-not $BuildOnly) {
            Stop-DesktopWidget
            Reset-SimilaritySession
            Stop-PdfWorker
        }
    }
}

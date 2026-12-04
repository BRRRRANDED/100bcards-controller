param(
    [switch]$Verify,
    [string]$PreviewPath,
    [switch]$VerifyCompact,
    [switch]$VerifyTools,
    [switch]$CreateShortcut
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
if ($CreateShortcut) {
    $desktop = [Environment]::GetFolderPath('DesktopDirectory')
    if (!$desktop -or !(Test-Path -LiteralPath $desktop -PathType Container)) {
        throw '找不到 Windows 桌面目录。'
    }
    $linkPath = Join-Path $desktop '100BCards 抽卡控制台.lnk'
    if (Test-Path -LiteralPath $linkPath) {
        [void][Windows.MessageBox]::Show('桌面已有同名快捷方式。若程序位置已改变，请先移除旧快捷方式。','100BCards')
        return
    }
    $shell = New-Object -ComObject WScript.Shell
    $link = $shell.CreateShortcut($linkPath)
    $link.TargetPath = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $link.Arguments = '-NoLogo -NoProfile -STA -ExecutionPolicy RemoteSigned -WindowStyle Hidden -File "' + $PSCommandPath + '"'
    $link.WorkingDirectory = $PSScriptRoot
    $link.IconLocation = (Join-Path $PSScriptRoot '100BCards.ico') + ',0'
    $link.Description = '打开 100BCards 抽卡控制台'
    $link.Save()
    [void][Windows.MessageBox]::Show('桌面快捷方式已创建。','100BCards')
    return
}
$compileDir = Join-Path $PSScriptRoot 'data\temp'
[IO.Directory]::CreateDirectory($compileDir) | Out-Null
$oldTemp,$oldTmp = $env:TEMP,$env:TMP
try {
    $env:TEMP = $compileDir
    $env:TMP = $compileDir
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class GamePanelWindow
{
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr window);
    [DllImport("user32.dll")] public static extern bool ShowWindowAsync(IntPtr window, int mode);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr window);
}
'@
} finally {
    $env:TEMP = $oldTemp
    $env:TMP = $oldTmp
}

$script:root = $PSScriptRoot
. (Join-Path $script:root 'ControllerTools.ps1')
. (Join-Path $script:root 'SaveBackups.ps1')
. (Join-Path $script:root 'PanelTools.ps1')

function Set-PanelDataPath([string]$SaveSlot) {
    $script:saveSlot = $SaveSlot
    $script:data = Get-ControllerDataPath $script:root $SaveSlot
    $script:stateFile = Join-Path $script:data 'status.json'
    $script:logFile = Join-Path $script:data 'run.log'
    $script:pauseFile = Join-Path $script:data 'pause.request'
    $script:marketFile = Join-Path $script:data 'market.request'
    $script:galleryFile = Join-Path $script:data 'gallery.request'
    $script:settingsFile = Join-Path $script:data 'settings.json'
    $script:drawFile = Join-Path $script:data 'pulls-verified.jsonl'
}

$activeSlotFile = Join-Path $script:root 'data\active-slot.txt'
$startupNote = ''
try {
    $selectedSlot = if ([IO.File]::Exists($activeSlotFile)) { [IO.File]::ReadAllText($activeSlotFile).Trim() } else { '' }
    if (!(Test-Path -LiteralPath (Get-ControllerDataPath $script:root $selectedSlot) -PathType Container)) {
        $selectedSlot = ''
    }
    Set-PanelDataPath $selectedSlot
} catch {
    Set-PanelDataPath ''
    $startupNote = '无法读取上次选择，当前使用原存档。'
}

[xml]$layout = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="100BCards 抽卡控制台" Width="1040" Height="780" MinWidth="950" MinHeight="730"
        WindowStartupLocation="CenterScreen" Background="#101721"
        Foreground="#F0F4FA" FontFamily="Microsoft YaHei UI" TextOptions.TextFormattingMode="Display">
  <Window.Resources>
    <SolidColorBrush x:Key="Muted" Color="#AEBED0"/>
    <SolidColorBrush x:Key="Accent" Color="#70E0B7"/>
    <Style x:Key="Card" TargetType="Border">
      <Setter Property="Background" Value="#182332"/>
      <Setter Property="BorderBrush" Value="#2B3A4E"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="CornerRadius" Value="12"/>
      <Setter Property="Padding" Value="17"/>
    </Style>
    <Style x:Key="Label" TargetType="TextBlock">
      <Setter Property="Foreground" Value="{StaticResource Muted}"/>
      <Setter Property="FontSize" Value="13"/>
    </Style>
    <Style x:Key="Value" TargetType="TextBlock">
      <Setter Property="FontSize" Value="33"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Margin" Value="0,6,0,0"/>
    </Style>
    <Style TargetType="Button">
      <Setter Property="Foreground" Value="#E6EDF7"/>
      <Setter Property="Background" Value="#233247"/>
      <Setter Property="BorderBrush" Value="#354962"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="Padding" Value="13,8"/>
      <Setter Property="MinHeight" Value="39"/>
      <Setter Property="MinWidth" Value="88"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="FontSize" Value="13"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="Frame" CornerRadius="7" Background="{TemplateBinding Background}"
                    BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="{TemplateBinding BorderThickness}">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center" Margin="{TemplateBinding Padding}"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="Frame" Property="Opacity" Value="0.82"/>
              </Trigger>
              <Trigger Property="IsPressed" Value="True">
                <Setter TargetName="Frame" Property="Opacity" Value="0.65"/>
              </Trigger>
              <Trigger Property="IsKeyboardFocused" Value="True">
                <Setter TargetName="Frame" Property="BorderBrush" Value="#EDF8F6"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter TargetName="Frame" Property="Opacity" Value="0.38"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
  </Window.Resources>
  <Grid>
  <Grid x:Name="FullPanel" Margin="24,20,24,17">
    <Grid.RowDefinitions>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="*"/>
      <RowDefinition Height="Auto"/>
    </Grid.RowDefinitions>

    <Grid Grid.Row="0" Margin="0,0,0,17">
      <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
      <StackPanel>
        <TextBlock x:Name="CurrentSlotText" Style="{StaticResource Label}" Foreground="{StaticResource Accent}"/>
        <TextBlock Text="抽卡控制台" FontSize="29" FontWeight="SemiBold" Margin="0,2,0,0"/>
      </StackPanel>
      <Border Grid.Column="1" Background="#1B302F" CornerRadius="18" Padding="13,7" VerticalAlignment="Center">
        <StackPanel Orientation="Horizontal">
          <Ellipse x:Name="StateDot" Width="8" Height="8" Fill="{StaticResource Accent}" Margin="0,0,8,0"/>
          <TextBlock x:Name="StateText" Text="读取状态中" FontSize="13" Foreground="#D2F8EB" FontWeight="SemiBold"/>
        </StackPanel>
      </Border>
    </Grid>

    <Grid Grid.Row="1" Margin="0,0,0,13">
      <Grid.ColumnDefinitions>
        <ColumnDefinition Width="1*"/><ColumnDefinition Width="12"/><ColumnDefinition Width="0.9*"/>
        <ColumnDefinition Width="12"/><ColumnDefinition Width="1.25*"/>
      </Grid.ColumnDefinitions>
      <Border Style="{StaticResource Card}">
        <StackPanel>
          <TextBlock Text="累计开包" Style="{StaticResource Label}"/>
          <TextBlock x:Name="PacksText" Text="—" Style="{StaticResource Value}" Foreground="{StaticResource Accent}"/>
          <TextBlock x:Name="LevelText" Text="等级 —" Style="{StaticResource Label}" FontSize="13" FontWeight="SemiBold" Foreground="#D2E5E4" Margin="0,3,0,0"/>
        </StackPanel>
      </Border>
      <Border Grid.Column="2" Style="{StaticResource Card}">
        <StackPanel>
          <TextBlock Text="待开启卡包" Style="{StaticResource Label}"/>
          <TextBlock x:Name="StockText" Text="—" Style="{StaticResource Value}"/>
          <TextBlock x:Name="ChestsText" Text="升级宝箱 —" Style="{StaticResource Label}" FontSize="11" Margin="0,3,0,0"/>
        </StackPanel>
      </Border>
      <Border Grid.Column="4" Style="{StaticResource Card}">
        <StackPanel>
          <TextBlock Text="任务截止 · 北京时间" Style="{StaticResource Label}"/>
          <TextBlock x:Name="DeadlineText" Text="—" Style="{StaticResource Value}" FontSize="23" Margin="0,10,0,0"/>
        </StackPanel>
      </Border>
    </Grid>

    <DockPanel Grid.Row="2" Margin="0,0,0,15" LastChildFill="False">
      <Button x:Name="RunButton" Content="暂停抽卡" Width="110" Foreground="#102721" Background="#70E0B7" BorderBrush="#70E0B7" Margin="0,0,8,0"/>
      <Button x:Name="GalleryButton" Content="查看图鉴" Margin="0,0,8,0"/>
      <Button x:Name="MarketButton" Content="检查市场" Margin="0,0,8,0"/>
      <Button x:Name="GameButton" Content="显示游戏" Margin="0,0,8,0"/>
      <Button x:Name="MiniButton" Content="迷你窗口" Margin="0,0,8,0"/>
      <Button x:Name="TrayButton" Content="缩到托盘" Margin="0,0,8,0"/>
      <Button x:Name="ToolsButton" Content="存档与礼物" MinWidth="102" Margin="0,0,8,0"/>
      <Button x:Name="StopButton" DockPanel.Dock="Right" Content="结束本轮" Foreground="#FFC7BD" Background="#322832" BorderBrush="#593E49"/>
    </DockPanel>

    <Border Grid.Row="3" Style="{StaticResource Card}" Margin="0,0,0,13" Padding="12,9">
      <WrapPanel VerticalAlignment="Center">
        <TextBlock Text="开包速度" Style="{StaticResource Label}" VerticalAlignment="Center" Margin="0,0,6,0"/>
        <ComboBox x:Name="SpeedPicker" Height="28" Width="71" Margin="0,0,15,0" VerticalContentAlignment="Center">
          <ComboBoxItem Content="快速"/><ComboBoxItem Content="标准"/>
        </ComboBox>
        <TextBlock Text="前世姓名" Style="{StaticResource Label}" VerticalAlignment="Center" Margin="0,0,6,0"/>
        <ComboBox x:Name="NamePicker" Height="28" Width="91" Margin="0,0,6,0" VerticalContentAlignment="Center">
          <ComboBoxItem Content="虚构昵称"/><ComboBoxItem Content="固定姓名"/><ComboBoxItem Content="手动填写"/>
        </ComboBox>
        <TextBox x:Name="FixedName" Height="28" Width="80" MaxLength="20" ToolTip="仅用于游戏的前世回忆包和同名之缘包"
                 Margin="0,0,15,0" Padding="5,2" VerticalContentAlignment="Center"
                 Foreground="#F0F4FA" Background="#233247" BorderBrush="#39516B"/>
        <TextBlock Text="运行时长" Style="{StaticResource Label}" VerticalAlignment="Center" Margin="0,0,6,0"/>
        <TextBox x:Name="RunHours" Height="28" Width="36" MaxLength="3" TextAlignment="Center" VerticalContentAlignment="Center"
                 Foreground="#F0F4FA" Background="#233247" BorderBrush="#39516B"/>
        <TextBlock Text=" 小时 " Style="{StaticResource Label}" VerticalAlignment="Center"/>
        <TextBox x:Name="RunMinutes" Height="28" Width="30" MaxLength="2" TextAlignment="Center" VerticalContentAlignment="Center"
                 Foreground="#F0F4FA" Background="#233247" BorderBrush="#39516B"/>
        <TextBlock Text=" 分钟 " Style="{StaticResource Label}" VerticalAlignment="Center" Margin="0,0,10,0"/>
        <TextBlock Text="包数上限" Style="{StaticResource Label}" VerticalAlignment="Center" Margin="0,0,5,0"/>
        <TextBox x:Name="RunPackLimit" Height="28" Width="43" MaxLength="5" TextAlignment="Center" VerticalContentAlignment="Center"
                 Foreground="#F0F4FA" Background="#233247" BorderBrush="#39516B" Margin="0,0,10,0"
                 AutomationProperties.Name="下一轮包数上限" ToolTip="0 表示只按运行时间结束"/>
        <TextBlock Text="优先开包" Style="{StaticResource Label}" VerticalAlignment="Center" Margin="0,0,5,0"/>
        <ComboBox x:Name="PackPriority" Height="28" Width="106" Margin="0,0,10,0"
                  VerticalContentAlignment="Center" AutomationProperties.Name="优先开包">
          <ComboBoxItem Content="游戏当前包"/><ComboBoxItem Content="黄金名人包"/><ComboBoxItem Content="基础包"/>
        </ComboBox>
        <Button x:Name="SaveOptions" Content="保存设置" MinHeight="28" MinWidth="65" Padding="8,2"/>
      </WrapPanel>
    </Border>

    <Grid Grid.Row="4">
      <Grid.ColumnDefinitions><ColumnDefinition Width="1.75*"/><ColumnDefinition Width="12"/><ColumnDefinition Width="1*"/></Grid.ColumnDefinitions>
      <Border Style="{StaticResource Card}">
        <Grid>
          <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="93"/><RowDefinition Height="Auto"/><RowDefinition Height="*"/></Grid.RowDefinitions>
          <Grid>
            <TextBlock Text="开包进度" FontSize="16" FontWeight="SemiBold"/>
            <TextBlock x:Name="ChartSpan" Text="" Style="{StaticResource Label}" FontSize="12" HorizontalAlignment="Right"/>
          </Grid>
          <Grid Grid.Row="1" Margin="0,10,0,12">
            <Border BorderThickness="0,0,0,1" BorderBrush="#324359"/>
            <Border BorderThickness="0,1,0,0" BorderBrush="#27364A" VerticalAlignment="Center"/>
            <Canvas x:Name="ProgressChart" ClipToBounds="True"/>
          </Grid>
                    <Grid Grid.Row="2" Margin="0,0,0,7">
            <StackPanel Orientation="Horizontal">
              <Button x:Name="DrawTab" Content="出货记录" MinHeight="28" MinWidth="65" Padding="8,2" Background="#2A655A" Margin="0,0,5,0"/>
              <Button x:Name="ActivityTab" Content="运行记录" MinHeight="28" MinWidth="65" Padding="8,2" Margin="0,0,5,0"/>
            </StackPanel>
            <TextBlock x:Name="DrawCount" Text="" Style="{StaticResource Label}" FontSize="11" HorizontalAlignment="Right" VerticalAlignment="Center"/>
          </Grid>
          <ListBox x:Name="DrawList" Grid.Row="3" BorderThickness="0" Padding="0" Background="Transparent"
                   FontSize="13" ScrollViewer.HorizontalScrollBarVisibility="Disabled" ScrollViewer.VerticalScrollBarVisibility="Hidden">
            <ListBox.ItemContainerStyle>
              <Style TargetType="ListBoxItem">
                <Setter Property="HorizontalContentAlignment" Value="Stretch"/>
                <Setter Property="Padding" Value="0"/>
                <Setter Property="Focusable" Value="False"/>
              </Style>
            </ListBox.ItemContainerStyle>
            <ListBox.ItemTemplate>
              <DataTemplate>
                <Border BorderBrush="#26374D" BorderThickness="0,0,0,1" Padding="3,5">
                  <Grid>
                    <Grid.ColumnDefinitions><ColumnDefinition Width="44"/><ColumnDefinition Width="*"/><ColumnDefinition Width="72"/></Grid.ColumnDefinitions>
                    <TextBlock Text="{Binding Rarity}" Foreground="{Binding Brush}" FontWeight="SemiBold"/>
                    <TextBlock Grid.Column="1" Text="{Binding Name}" Foreground="{Binding Brush}" FontWeight="SemiBold" TextTrimming="CharacterEllipsis"/>
                    <TextBlock Grid.Column="2" Text="{Binding Time}" Foreground="#AEBED0" HorizontalAlignment="Right" FontSize="12"/>
                  </Grid>
                </Border>
              </DataTemplate>
            </ListBox.ItemTemplate>
          </ListBox>
          <ListBox x:Name="ActivityList" Grid.Row="3" Visibility="Collapsed" BorderThickness="0" Padding="0" Background="Transparent"
                   Foreground="#BCCBDB" FontSize="12" ScrollViewer.HorizontalScrollBarVisibility="Disabled"
                   ScrollViewer.VerticalScrollBarVisibility="Hidden" IsTabStop="False">
            <ListBox.ItemContainerStyle>
              <Style TargetType="ListBoxItem"><Setter Property="Padding" Value="0,3"/><Setter Property="Focusable" Value="False"/></Style>
            </ListBox.ItemContainerStyle>
          </ListBox>
        </Grid>
      </Border>

      <Border Grid.Column="2" Style="{StaticResource Card}">
        <Grid>
          <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="*"/><RowDefinition Height="*"/></Grid.RowDefinitions>
          <TextBlock Text="市场可领取时间" FontSize="16" FontWeight="SemiBold" Margin="0,0,0,8"/>
          <Grid Grid.Row="1">
            <TextBlock Text="基础包 ×5" Style="{StaticResource Label}" VerticalAlignment="Center"/>
            <TextBlock x:Name="BaseClock" Text="待检查" FontSize="18" FontWeight="SemiBold" HorizontalAlignment="Right" VerticalAlignment="Center"/>
            <Border BorderThickness="0,0,0,1" BorderBrush="#2B3A4E" VerticalAlignment="Bottom"/>
          </Grid>
          <Grid Grid.Row="2">
            <TextBlock Text="货架补货" Style="{StaticResource Label}" VerticalAlignment="Center"/>
            <TextBlock x:Name="ShelfClock" Text="待检查" FontSize="18" FontWeight="SemiBold" HorizontalAlignment="Right" VerticalAlignment="Center"/>
            <Border BorderThickness="0,0,0,1" BorderBrush="#2B3A4E" VerticalAlignment="Bottom"/>
          </Grid>
          <Grid Grid.Row="3">
            <TextBlock Text="黄金名人包" Style="{StaticResource Label}" VerticalAlignment="Center"/>
            <TextBlock x:Name="GoldClock" Text="待检查" FontSize="18" FontWeight="SemiBold" HorizontalAlignment="Right" VerticalAlignment="Center"/>
          </Grid>
        </Grid>
      </Border>
    </Grid>

    <Grid Grid.Row="5" Margin="0,12,0,0">
      <TextBlock x:Name="FooterText" Text="" Style="{StaticResource Label}" FontSize="12" TextTrimming="CharacterEllipsis" Margin="0,0,110,0"/>
      <TextBlock x:Name="UpdatedText" Text="等待数据" Style="{StaticResource Label}" FontSize="12" HorizontalAlignment="Right"/>
    </Grid>
  </Grid>
  <Border x:Name="MiniPanel" Style="{StaticResource Card}" Visibility="Collapsed" Margin="10" Padding="12">
    <Grid>
      <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
      <Grid Margin="0,0,0,10">
        <TextBlock x:Name="MiniState" FontSize="14" FontWeight="SemiBold" Text="抽卡状态"/>
        <CheckBox x:Name="PinMini" Content="置顶" HorizontalAlignment="Right" Foreground="{StaticResource Muted}" VerticalAlignment="Center"/>
      </Grid>
      <Grid Grid.Row="1" Margin="0,0,0,10">
        <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
        <StackPanel>
          <TextBlock Text="累计开包" Style="{StaticResource Label}" FontSize="11"/>
          <TextBlock x:Name="MiniPacks" Text="—" FontSize="25" FontWeight="SemiBold" Foreground="{StaticResource Accent}"/>
          <TextBlock x:Name="MiniStock" Text="库存 —" Style="{StaticResource Label}" FontSize="11"/>
        </StackPanel>
        <StackPanel Grid.Column="1" HorizontalAlignment="Right">
          <TextBlock Text="基础包重置" Style="{StaticResource Label}" FontSize="11" HorizontalAlignment="Right"/>
          <TextBlock x:Name="MiniClock" Text="待检查" FontSize="20" FontWeight="SemiBold" HorizontalAlignment="Right" Margin="0,4,0,0"/>
          <TextBlock x:Name="MiniLevel" Text="等级 —" Style="{StaticResource Label}" FontSize="11" HorizontalAlignment="Right"/>
        </StackPanel>
      </Grid>
      <StackPanel Grid.Row="2" Orientation="Horizontal">
        <Button x:Name="MiniRun" Content="暂停抽卡" MinWidth="82" MinHeight="32" Padding="9,4" Margin="0,0,6,0"/>
        <Button x:Name="MiniRestore" Content="完整面板" MinWidth="82" MinHeight="32" Padding="9,4" Margin="0,0,6,0"/>
        <Button x:Name="MiniTray" Content="托盘" MinWidth="49" MinHeight="32" Padding="8,4"/>
      </StackPanel>
    </Grid>
  </Border>
</Grid>
</Window>
'@
$reader = [Xml.XmlNodeReader]::new($layout)
$window = [Windows.Markup.XamlReader]::Load($reader)
$panelIcon = Join-Path $PSScriptRoot '100BCards.ico'
if (Test-Path -LiteralPath $panelIcon) {
    $window.Icon = [Windows.Media.Imaging.BitmapFrame]::Create([uri]$panelIcon)
}
$script:ui = @{}
foreach ($name in @(
    'StateDot','StateText','PacksText','StockText','DeadlineText','RunButton','GalleryButton',
    'MarketButton','GameButton','StopButton','ProgressChart','ChartSpan','ActivityList',
    'BaseClock','ShelfClock','GoldClock','FooterText','UpdatedText','ChestsText','DrawList','DrawTab','ActivityTab','DrawCount',
    'FullPanel','MiniPanel','MiniButton','TrayButton','MiniState','MiniPacks','MiniStock','MiniClock','MiniLevel',
    'MiniRun','MiniRestore','MiniTray','PinMini','SpeedPicker','NamePicker','FixedName','RunHours','RunMinutes','SaveOptions','LevelText','ToolsButton','CurrentSlotText','RunPackLimit','PackPriority'
)) {
    $script:ui[$name] = $window.FindName($name)
}
$script:lastLogWrite = [DateTime]::MinValue
$script:recentLines = @()
$script:lastActivity = ''
$script:model = $null
$script:compact = $false
$script:trayIcon = $null
$script:launchProcess = $null
$script:drawOffset = 0L
$script:drawRows = [Collections.Generic.List[object]]::new()

function Convert-PanelTime($Stamp) {
    $time = if ($Stamp -is [DateTimeOffset]) { $Stamp }
        elseif ($Stamp -is [DateTime]) { [DateTimeOffset]::new($Stamp) }
        else {
            [DateTimeOffset]::Parse([string]$Stamp,[Globalization.CultureInfo]::InvariantCulture,
                [Globalization.DateTimeStyles]::AssumeUniversal)
        }
    return $time.ToOffset([TimeSpan]::FromHours(8))
}

function Read-PanelJson([string]$Path) {
    if (![IO.File]::Exists($Path)) { return $null }
    $stream = [IO.File]::Open($Path,'Open','Read',([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
    try {
        $json = [IO.StreamReader]::new($stream,[Text.Encoding]::UTF8,$true,1024,$true)
        try { return ($json.ReadToEnd() | ConvertFrom-Json) } finally { $json.Dispose() }
    } finally { $stream.Dispose() }
}

function Get-OwnedProcess($State, [switch]$Browser) {
    $processId = if ($Browser) { $State.browserPid } else { $State.runnerPid }
    if (!$processId) { return $null }
    try {
        $process = [Diagnostics.Process]::GetProcessById([int]$processId)
        if ($Browser) {
            $started = [DateTimeOffset]::Parse($State.browserStartedUtc).UtcDateTime
            if ($process.ProcessName -ne 'chrome' -or
                [Math]::Abs(($process.StartTime.ToUniversalTime() - $started).TotalSeconds) -gt 1) { return $null }
        } elseif ($process.ProcessName -notin 'powershell','pwsh') { return $null }
        if (!$process.HasExited) { return $process }
    } catch { return $null }
}

function Set-Notice([string]$Message) {
    $script:ui.FooterText.Text = $Message
}

function Show-GameWindow {
    $browser = Get-OwnedProcess $script:model -Browser
    if (!$browser -or $browser.MainWindowHandle -eq [IntPtr]::Zero) {
        Set-Notice '游戏窗口正在启动或暂不可见。'
        return
    }
    $handle = $browser.MainWindowHandle
    if ([GamePanelWindow]::IsIconic($handle)) { [GamePanelWindow]::ShowWindowAsync($handle,9) | Out-Null }
    [GamePanelWindow]::SetForegroundWindow($handle) | Out-Null
}

function Write-PanelRequest([string]$File) {
    [IO.Directory]::CreateDirectory($script:data) | Out-Null
    [IO.File]::WriteAllText($File, [DateTime]::UtcNow.ToString('o'))
}

function Get-Clock($Seconds,$Observed,[string]$EmptyLabel) {
    if ($null -eq $Seconds -or !$Observed) { return $EmptyLabel }
    $observedTime = [DateTimeOffset]::Parse($Observed).UtcDateTime
    $elapsed = [Math]::Max(0,([DateTime]::UtcNow - $observedTime).TotalSeconds)
    $left = [Math]::Max(0,[Math]::Ceiling([double]$Seconds - $elapsed))
    if (!$left) { return '待检查' }
    $clock = [TimeSpan]::FromSeconds($left)
    if ($clock.TotalHours -ge 1) { return $clock.ToString('hh\:mm\:ss') }
    return $clock.ToString('mm\:ss')
}

function Update-Activity($State) {
    if ([IO.File]::Exists($script:logFile)) {
        $modified = [IO.File]::GetLastWriteTimeUtc($script:logFile)
        if ($modified -ne $script:lastLogWrite) {
            $script:recentLines = @(Get-Content -LiteralPath $script:logFile -Tail 240 -Encoding UTF8 -ErrorAction SilentlyContinue)
            $script:lastLogWrite = $modified
        }
    }
    $activity = @($script:recentLines | Select-Object -Last 10)
    [array]::Reverse($activity)
    $short = @($activity | ForEach-Object { $_ -replace '^\d{4}-\d\d-\d\d ', '' })
    $display = $short -join [Environment]::NewLine
    if ($display -ne $script:lastActivity) {
        $script:ui.ActivityList.ItemsSource = $short
        $script:lastActivity = $display
    }

    $packSamples = @($script:recentLines | ForEach-Object {
        if ($_ -match '累计开包 (\d+)') { [double]$Matches[1] }
    } | Select-Object -Last 19)
    if ($null -ne $State.packs -and (!$packSamples.Count -or $packSamples[-1] -ne $State.packs)) {
        $packSamples += [double]$State.packs
    }
    $canvas = $script:ui.ProgressChart
    if ($canvas.ActualWidth -lt 20 -or $canvas.ActualHeight -lt 16 -or !$packSamples.Count) { return }
    $scale = $packSamples | Measure-Object -Minimum -Maximum
    $min = [double]$scale.Minimum
    $max = [double]$scale.Maximum
    $span = [Math]::Max(1,$max - $min)
    $height = $canvas.ActualHeight - 12
    $width = $canvas.ActualWidth - 12
    $line = [Windows.Shapes.Polyline]::new()
    $line.Stroke = [Windows.Media.BrushConverter]::new().ConvertFromString('#70E0B7')
    $line.StrokeThickness = 2.4
    $line.StrokeLineJoin = 'Round'
    $line.StrokeEndLineCap = 'Round'
    for ($index = 0; $index -lt $packSamples.Count; $index++) {
        $x = 6 + $width * $index / [Math]::Max(1,$packSamples.Count - 1)
        $y = 6 + $height * (1 - ($packSamples[$index] - $min) / $span)
        $line.Points.Add([Windows.Point]::new($x,$y))
    }
    $end = $line.Points[$line.Points.Count - 1]
    $dot = [Windows.Shapes.Ellipse]::new()
    $dot.Width = 7
    $dot.Height = 7
    $dot.Fill = $line.Stroke
    [Windows.Controls.Canvas]::SetLeft($dot,$end.X - 3.5)
    [Windows.Controls.Canvas]::SetTop($dot,$end.Y - 3.5)
    $canvas.Children.Clear()
    $canvas.Children.Add($line) | Out-Null
    $canvas.Children.Add($dot) | Out-Null
    $script:ui.ChartSpan.Text = if ($max -gt $min) { "$([int]$min) 至 $([int]$max) 包" } else { "$([int]$max) 包" }
}

function New-DrawBrush($Draw) {
    $colors = [Collections.Generic.List[Windows.Media.Color]]::new()
    foreach ($raw in $Draw.colors) {
        try {
            $value = [string]$raw
            switch -Regex ($value) {
                '^#[a-f0-9]{3}$' {
                    $value = '#' + $value[1] + $value[1] + $value[2] + $value[2] + $value[3] + $value[3]
                    $colors.Add([Windows.Media.ColorConverter]::ConvertFromString($value))
                    break
                }
                '^#[a-f0-9]{8}$' {
                    $value = '#' + $value.Substring(7,2) + $value.Substring(1,6)
                    $color = [Windows.Media.ColorConverter]::ConvertFromString($value)
                    if ($color.A -ge 70) { $colors.Add($color) }
                    break
                }
                '^#[a-f0-9]{6}$' {
                    $colors.Add([Windows.Media.ColorConverter]::ConvertFromString($value))
                    break
                }
                '^rgba?\(\s*(\d+),\s*(\d+),\s*(\d+)(?:,\s*([\d.]+))?\s*\)$' {
                    $alpha = if ($Matches[4]) { [Math]::Round([double]$Matches[4] * 255) } else { 255 }
                    if ($alpha -ge 70) {
                        $colors.Add([Windows.Media.Color]::FromArgb([byte]$alpha,[byte]$Matches[1],[byte]$Matches[2],[byte]$Matches[3]))
                    }
                    break
                }
            }
        } catch { continue }
    }
    if (!$colors.Count) {
        $frame = @{N='#BFB6A3';R='#6F9BE0';SR='#8F68D6';SSR='#CF9224';UR='#B79BE8'}
        $colors.Add([Windows.Media.ColorConverter]::ConvertFromString($frame[$Draw.rarity]))
    }
    if ($colors.Count -eq 1) {
        $brush = [Windows.Media.SolidColorBrush]::new($colors[0])
    } else {
        $brush = [Windows.Media.LinearGradientBrush]::new()
        $brush.StartPoint = [Windows.Point]::new(0,0.5)
        $brush.EndPoint = [Windows.Point]::new(1,0.5)
        for ($i = 0; $i -lt $colors.Count; $i++) {
            $brush.GradientStops.Add([Windows.Media.GradientStop]::new($colors[$i],$i / ($colors.Count - 1)))
        }
    }
    $brush.Freeze()
    return $brush
}

function Read-NewDraws {
    if (![IO.File]::Exists($script:drawFile)) { return $false }
    $file = [IO.File]::Open($script:drawFile,'Open','Read',([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
    try {
        if ($file.Length -lt $script:drawOffset) {
            $script:drawOffset = 0
            $script:drawRows.Clear()
        }
        if ($file.Length -eq $script:drawOffset) { return $false }
        [void]$file.Seek($script:drawOffset,'Begin')
        $reader = [IO.StreamReader]::new($file,[Text.Encoding]::UTF8,$false,4096,$true)
        try { $chunk = $reader.ReadToEnd() } finally { $reader.Dispose() }
        $newline = $chunk.LastIndexOf([char]10)
        if ($newline -lt 0) { return $false }
        $complete = $chunk.Substring(0,$newline+1)
        $script:drawOffset += [Text.Encoding]::UTF8.GetByteCount($complete)
        foreach ($line in $complete.Split([char]10)) {
            if (!$line.Trim()) { continue }
            try {
                $record = $line | ConvertFrom-Json -ErrorAction Stop
                if ($record.source -ne 'draw' -or $record.rarity -notin 'SSR','UR' -or !$record.name) { continue }
                $script:drawRows.Add([pscustomobject]@{
                    Time = (Convert-PanelTime $record.utc).ToString('HH:mm:ss')
                    Rarity = $record.rarity
                    Name = $record.name
                    Brush = New-DrawBrush $record
                })
            } catch { continue }
        }
        return $true
    } finally { $file.Dispose() }
}

function Update-DrawPanel([switch]$Force) {
    if (!(Read-NewDraws) -and !$Force) { return }
    $rows = @($script:drawRows | Select-Object -Last 120)
    [array]::Reverse($rows)
    $script:ui.DrawList.ItemsSource = $rows
    if (!$script:model.collection) { $script:ui.DrawCount.Text = '图鉴持有 · 待核对' }
}

function Select-PanelTab([bool]$Draws) {
    $script:ui.DrawList.Visibility = if ($Draws) { 'Visible' } else { 'Collapsed' }
    $script:ui.ActivityList.Visibility = if ($Draws) { 'Collapsed' } else { 'Visible' }
    $script:ui.DrawCount.Visibility = if ($Draws) { 'Visible' } else { 'Hidden' }
    $converter = [Windows.Media.BrushConverter]::new()
    $script:ui.DrawTab.Background = $converter.ConvertFromString($(if ($Draws) {'#2A655A'} else {'#233247'}))
    $script:ui.ActivityTab.Background = $converter.ConvertFromString($(if ($Draws) {'#233247'} else {'#2A655A'}))
}

function Load-PanelOptions {
    $prefs = Read-PanelJson $script:settingsFile
    $script:ui.SpeedPicker.SelectedIndex = if ($prefs.speed -eq 'standard') { 1 } else { 0 }
    $script:ui.NamePicker.SelectedIndex = switch ($prefs.nameMode) {
        'fixed' { 1 }
        'off' { 2 }
        default { 0 }
    }
    $script:ui.FixedName.Text = [string]$prefs.fixedName
    $script:ui.FixedName.IsEnabled = $script:ui.NamePicker.SelectedIndex -eq 1
    $duration = if ($prefs.durationMinutes -ge 1 -and $prefs.durationMinutes -le 59999) {
        [int]$prefs.durationMinutes
    } else { 1440 }
    $script:ui.RunHours.Text = [string][Math]::Floor($duration / 60)
    $script:ui.RunMinutes.Text = [string]($duration % 60)
    $script:ui.RunPackLimit.Text = if ($prefs.maxPacks -ge 0 -and $prefs.maxPacks -le 99999) { [string]$prefs.maxPacks } else { '0' }
    $script:ui.PackPriority.SelectedIndex = switch ($prefs.packPriority) {
        'gold' { 1 }
        'basic' { 2 }
        default { 0 }
    }
}

function Save-PanelOptions {
    [int]$hours = 0
    [int]$minutes = 0
    if (![int]::TryParse($script:ui.RunHours.Text, [ref]$hours) -or
        ![int]::TryParse($script:ui.RunMinutes.Text, [ref]$minutes) -or
        $hours -lt 0 -or $hours -gt 999 -or $minutes -lt 0 -or $minutes -gt 59 -or
        ($hours -eq 0 -and $minutes -eq 0)) {
        throw '请填写有效时长。小时可填 0–999，分钟可填 0–59，合计至少 1 分钟。'
    }
    [int]$packLimit = 0
    if (![int]::TryParse($script:ui.RunPackLimit.Text,[ref]$packLimit) -or $packLimit -lt 0 -or $packLimit -gt 99999) {
        throw '包数上限可填 0–99,999。填 0 时只按时长结束。'
    }
    $nameMode = switch ($script:ui.NamePicker.SelectedIndex) {
        1 { 'fixed' }
        2 { 'off' }
        default { 'fictional' }
    }
    $fixedName = $script:ui.FixedName.Text.Trim()
    if ($nameMode -eq 'fixed' -and (!$fixedName -or $fixedName.Length -gt 20 -or $fixedName -match '[\p{Cc}\p{Cf}]')) {
        throw '固定姓名需要填写 1–20 个字符。'
    }
    $prefs = [ordered]@{
        speed = if ($script:ui.SpeedPicker.SelectedIndex -eq 1) { 'standard' } else { 'fast' }
        nameMode = $nameMode
        fixedName = if ($nameMode -eq 'fixed') { $fixedName } else { '' }
        durationMinutes = $hours * 60 + $minutes
        maxPacks = $packLimit
        packPriority = switch ($script:ui.PackPriority.SelectedIndex) {
            1 { 'gold' }
            2 { 'basic' }
            default { 'current' }
        }
    }
    [IO.Directory]::CreateDirectory($script:data) | Out-Null
    $tempPath = "$script:settingsFile.$PID.tmp"
    [IO.File]::WriteAllText($tempPath,($prefs | ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
    if ([IO.File]::Exists($script:settingsFile)) {
        [IO.File]::Replace($tempPath,$script:settingsFile,[NullString]::Value)
    } else {
        [IO.File]::Move($tempPath,$script:settingsFile)
    }
    return $prefs
}

function Set-MiniMode([bool]$Compact) {
    if ($script:compact -eq $Compact) { return }
    $script:compact = $Compact
    if ($Compact) {
        $script:largeWidth = $window.Width
        $script:largeHeight = $window.Height
        $window.MinWidth = 325
        $window.MinHeight = 214
        $window.Width = 350
        $window.Height = 237
        $window.WindowStyle = 'ToolWindow'
        $window.ResizeMode = 'NoResize'
        $script:ui.FullPanel.Visibility = 'Collapsed'
        $script:ui.MiniPanel.Visibility = 'Visible'
        $window.Topmost = [bool]$script:ui.PinMini.IsChecked
    } else {
        $window.WindowStyle = 'SingleBorderWindow'
        $window.ResizeMode = 'CanResize'
        $window.MinWidth = 950
        $window.MinHeight = 730
        $window.Width = $script:largeWidth
        $window.Height = $script:largeHeight
        $window.Topmost = $false
        $script:ui.MiniPanel.Visibility = 'Collapsed'
        $script:ui.FullPanel.Visibility = 'Visible'
    }
    Update-Panel
}

function Show-PanelFromTray {
    if ($script:trayIcon) { $script:trayIcon.Visible = $false }
    $window.Show()
    if ($window.WindowState -eq 'Minimized') { $window.WindowState = 'Normal' }
    $window.Activate() | Out-Null
    Update-Panel
}

function Hide-PanelToTray {
    if (!$script:trayIcon) {
        Add-Type -AssemblyName System.Windows.Forms, System.Drawing
        $script:trayIcon = [Windows.Forms.NotifyIcon]::new()
        $icon = Join-Path $script:root '100BCards.ico'
        if (Test-Path -LiteralPath $icon) {
            $script:trayIcon.Icon = [Drawing.Icon]::new($icon)
        } else {
            $script:trayIcon.Icon = [Drawing.SystemIcons]::Application.Clone()
        }
        $script:trayIcon.Text = '100BCards 抽卡控制台'
        $menu = [Windows.Forms.ContextMenuStrip]::new()
        $showMenu = $menu.Items.Add('打开控制台')
        $showMenu.Add_Click({ Show-PanelFromTray })
        $toggleMenu = $menu.Items.Add('暂停或继续抽卡')
        $toggleMenu.Add_Click({
            try { Update-Panel; Toggle-Run } catch { Show-PanelFromTray; Set-Notice $_.Exception.Message }
        })
        $exitMenu = $menu.Items.Add('关闭控制台')
        $exitMenu.Add_Click({ $window.Close() })
        $script:trayIcon.ContextMenuStrip = $menu
        $script:trayIcon.Add_DoubleClick({ Show-PanelFromTray })
    }
    $script:trayIcon.Visible = $true
    $window.Hide()
}

function Update-Panel {
    $latest = Read-PanelJson $script:stateFile
    if ($latest) { $script:model = $latest }
    $current = $script:model
    $slotDisplay = if ($script:saveSlot) { $script:saveSlot } else { '原存档' }
    $script:ui.CurrentSlotText.Text = "1000 亿分之一 · $slotDisplay"
    $running = $current -and $current.state -ne 'stopped' -and $null -ne (Get-OwnedProcess $current)
    $paused = [IO.File]::Exists($script:pauseFile)
    $displayState = if ($running) { if ($paused) { 'paused' } else { $current.state } } else { 'stopped' }
    $labels = @{
        action='自动抽卡中'; card='正在翻卡'; loading='正在载入游戏'; unavailable='正在重试连接'; cooldown='等待市场重置'
        transition='等待游戏动画'; dialog='等待游戏弹窗'; unknown='等待回到主页'; empty='等待市场开放'
        gallery='正在查看图鉴'; paused='已暂停'; stopped='已停止'; recovering='正在恢复浏览器'; stalled='等待重试操作'
        chests='正在领取升级宝箱'; nameRequired='等待填写卡包姓名'; browse='正在查看卡片'
    }
    $script:ui.StateText.Text = if ($labels.ContainsKey($displayState)) { $labels[$displayState] } else { '正在读取游戏' }
    if ($displayState -eq 'card' -and $current.cardIndex -and $current.cardTotal) {
        $script:ui.StateText.Text = "正在翻第 $($current.cardIndex) / $($current.cardTotal) 张"
    }
    $dotColor = if ($displayState -in 'stalled','unavailable','dialog','recovering') { '#F9C981' }
        elseif ($displayState -in 'paused','stopped','unknown','gallery') { '#AEBED0' }
        else { '#70E0B7' }
    $script:ui.StateDot.Fill = [Windows.Media.BrushConverter]::new().ConvertFromString($dotColor)
    $script:ui.PacksText.Text = if ($null -ne $current.packs) { [string]$current.packs } else { '—' }
    $script:ui.StockText.Text = if ($null -ne $current.details.totalStock) { [string]$current.details.totalStock }
        elseif ($null -ne $current.stock) { [string]$current.stock } else { '—' }
    $level = $current.details.level
    $script:ui.LevelText.Text = if ($null -ne $level) {
        $description = "等级 $level"
        if ($current.details.experienceLimit) {
            $description += " · 经验格 $($current.details.experience) / $($current.details.experienceLimit)"
        }
        $description
    } else { '等级 —' }
    $script:ui.ChestsText.Text = if ($null -ne $current.chests) { "升级宝箱 $($current.chests) 个" } else { '升级宝箱 —' }
    $end = $current.deadlineUtc
    $script:ui.DeadlineText.Text = if ($end) {
        (Convert-PanelTime $end).ToString('MM 月 dd 日 HH:mm')
    } else { '开始后计时' }
    $market = $current.market
    $script:ui.BaseClock.Text = Get-Clock $market.baseSeconds $market.observedUtc '待检查'
    $script:ui.ShelfClock.Text = Get-Clock $market.shelfSeconds $market.observedUtc '待检查'
    $goldLevel = [regex]::Match([string]$market.goldLabel, '(?i)(?:(\d+)\s*[级級]|level\s*(\d+))')
    $goldNumber = if ($goldLevel.Success) { $goldLevel.Groups[1].Value + $goldLevel.Groups[2].Value }
    $goldDefault = if ($goldNumber) { "$goldNumber 级解锁" } else { '待检查' }
    $script:ui.GoldClock.Text = Get-Clock $market.goldSeconds $market.observedUtc $goldDefault
    $script:ui.RunButton.Content = if (!$running) { '开始抽卡' } elseif ($paused) { '继续抽卡' } else { '暂停抽卡' }
    $script:ui.StopButton.IsEnabled = [bool]($running -and $current.stopFile)
    $script:ui.GalleryButton.IsEnabled = [bool]$running
    $script:ui.GameButton.IsEnabled = [bool]$running
    $script:ui.MarketButton.IsEnabled = [bool]($running -and !$paused)
    $script:ui.UpdatedText.Text = if ($current.updatedUtc) {
        '更新于 ' + (Convert-PanelTime $current.updatedUtc).ToString('HH:mm:ss')
    } else { '等待数据' }
    $owned = $current.collection
    if ($owned -and $null -ne $owned.ssr -and $null -ne $owned.ur) {
        $script:ui.DrawCount.Text = "图鉴持有 · SSR $($owned.ssr) · UR $($owned.ur)"
        $script:ui.DrawCount.ToolTip = '核对于 ' + (Convert-PanelTime $owned.verifiedUtc).ToString('HH:mm:ss')
    }
    $script:ui.MiniState.Text = $script:ui.StateText.Text
    $script:ui.MiniPacks.Text = $script:ui.PacksText.Text
    $script:ui.MiniLevel.Text = $script:ui.LevelText.Text
    $script:ui.MiniClock.Text = $script:ui.BaseClock.Text
    $script:ui.MiniStock.Text = "库存 $($script:ui.StockText.Text)"
    $script:ui.MiniRun.Content = $script:ui.RunButton.Content
    if (!$script:compact) {
        Update-Activity $current
        Update-DrawPanel
    }
}

function Toggle-Run {
    $running = $script:model -and $script:model.state -ne 'stopped' -and $null -ne (Get-OwnedProcess $script:model)
    if ($running) {
        if ([IO.File]::Exists($script:pauseFile)) {
            [IO.File]::Delete($script:pauseFile)
            Set-Notice '已请求继续抽卡，打开主页即可继续。'
        } else {
            Write-PanelRequest $script:pauseFile
            Set-Notice '已暂停，当前进度已保留。'
        }
        return
    }

    [IO.Directory]::CreateDirectory($script:data) | Out-Null
    if (($script:launchProcess -and !$script:launchProcess.HasExited) -or (Test-ControllerRunLocked $script:data)) {
        throw '此存档的游戏正在启动或退出，请稍等。'
    }
    $prefs = Save-PanelOptions
    $untilUtc = [DateTime]::UtcNow.AddMinutes($prefs.durationMinutes).ToString('o')
    $runStamp = [DateTime]::UtcNow.ToString("yyyyMMdd'T'HHmmssfff'Z'")
    $stop = Join-Path $script:data "stop-panel-$runStamp.request"
    [IO.File]::Delete($stop)
    [IO.File]::Delete($script:pauseFile)
    $engine = Join-Path $script:root 'Run-100BCards.ps1'
    $arguments = '-NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -File "{0}" -Visible -StopFile "{1}" -RunUntilUtc "{2}" -MaxPacks {3}' -f $engine,$stop,$untilUtc,$prefs.maxPacks
    if ($script:saveSlot) { $arguments += ' -SaveSlot "' + $script:saveSlot + '"' }
    $powerShell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $script:launchProcess = Start-Process -FilePath $powerShell -ArgumentList $arguments -WorkingDirectory $script:root -WindowStyle Hidden -PassThru
    Set-Notice '正在启动当前存档。'
}

Load-PanelOptions
if ($startupNote) { Set-Notice $startupNote }
$script:ui.ToolsButton.Add_Click({
    try {
        Initialize-ControllerToolsWindow
        $script:toolsWindow.Owner = $window
        [void]$script:toolsWindow.ShowDialog()
    } catch { Set-Notice $_.Exception.Message }
    finally { $script:toolsWindow = $null; $script:toolsUi = $null }
})
$script:ui.NamePicker.Add_SelectionChanged({
    $script:ui.FixedName.IsEnabled = $script:ui.NamePicker.SelectedIndex -eq 1
})
$script:ui.SaveOptions.Add_Click({
    try {
        $null = Save-PanelOptions
        Set-Notice '已保存当前存档的设置。时长与包数上限从下一轮生效。'
    } catch { Set-Notice $_.Exception.Message }
})
$script:ui.MiniButton.Add_Click({ Set-MiniMode $true })
$script:ui.MiniRestore.Add_Click({ Set-MiniMode $false })
$script:ui.MiniRun.Add_Click({
    try { Toggle-Run; Update-Panel } catch { Set-MiniMode $false; Set-Notice $_.Exception.Message }
})
$script:ui.PinMini.Add_Checked({ if ($script:compact) { $window.Topmost = $true } })
$script:ui.PinMini.Add_Unchecked({ $window.Topmost = $false })
$script:ui.TrayButton.Add_Click({ try { Hide-PanelToTray } catch { Set-Notice $_.Exception.Message } })
$script:ui.MiniTray.Add_Click({ try { Hide-PanelToTray } catch { Set-MiniMode $false; Set-Notice $_.Exception.Message } })

$script:ui.DrawTab.Add_Click({ Select-PanelTab $true; Update-DrawPanel -Force })
$script:ui.ActivityTab.Add_Click({ Select-PanelTab $false })
Update-DrawPanel -Force

$script:ui.RunButton.Add_Click({
    try { Toggle-Run; Update-Panel } catch { Set-Notice $_.Exception.Message }
})
$script:ui.GalleryButton.Add_Click({
    try {
        Write-PanelRequest $script:galleryFile
        Set-Notice '正在打开图鉴，查看时自动暂停开包。'
        Show-GameWindow
    } catch { Set-Notice $_.Exception.Message }
})
$script:ui.MarketButton.Add_Click({
    try {
        Write-PanelRequest $script:marketFile
        Set-Notice '已请求检查市场可领取卡包。'
    } catch { Set-Notice $_.Exception.Message }
})
$script:ui.GameButton.Add_Click({ Show-GameWindow })
$script:ui.StopButton.Add_Click({
    try {
        $stop = [IO.Path]::GetFullPath($script:model.stopFile)
        if ((Split-Path -Parent $stop) -ne $script:data -or (Split-Path -Leaf $stop) -notmatch '^stop-panel-\d{8}T\d{9}Z\.request$') {
            throw '无法验证当前任务的停止标记。'
        }
        Write-PanelRequest $stop
        Set-Notice '已请求结束本轮，正在保存进度。'
    } catch { Set-Notice $_.Exception.Message }
})

if ($Verify) {
    if ($VerifyCompact) { Set-MiniMode $true }
    if ($VerifyTools) {
        Initialize-ControllerToolsWindow
        "Tools tabs initialized. Save: $($script:toolsUi.ToolsCurrentSlot.Text)"
        $script:toolsWindow.Close()
    }
    $window.Measure([Windows.Size]::new($window.Width,$window.Height))
    $window.Arrange([Windows.Rect]::new(0,0,$window.Width,$window.Height))
    $window.UpdateLayout()
    Update-Panel
    if ($PreviewPath) {
        $window.ShowActivated = $false
        $window.ShowInTaskbar = $false
        $window.Show()
        [void]$window.Dispatcher.Invoke([Action]{},[Windows.Threading.DispatcherPriority]::ApplicationIdle)
        $window.UpdateLayout()
        Update-Panel
        $window.UpdateLayout()
        [void]$window.Dispatcher.Invoke([Action]{},[Windows.Threading.DispatcherPriority]::Render)
        $width = [int][Math]::Ceiling($window.Width)
        $height = [int][Math]::Ceiling($window.Height)
        $bitmap = [Windows.Media.Imaging.RenderTargetBitmap]::new($width,$height,96,96,[Windows.Media.PixelFormats]::Pbgra32)
        $bitmap.Render($window)
        $encoder = [Windows.Media.Imaging.PngBitmapEncoder]::new()
        $encoder.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($bitmap))
        $previewFile = [IO.File]::Open($PreviewPath,'CreateNew','Write','None')
        try { $encoder.Save($previewFile) } finally { $previewFile.Dispose(); $window.Close() }
    }
    [pscustomobject]@{
        State = $script:ui.StateText.Text
        Packs = $script:ui.PacksText.Text
        Stock = $script:ui.StockText.Text
        Base = $script:ui.BaseClock.Text
        Shelf = $script:ui.ShelfClock.Text
        Gold = $script:ui.GoldClock.Text
        ActivityRows = $script:ui.ActivityList.Items.Count
        DrawRows = $script:ui.DrawList.Items.Count
        VisibleRarities = ($script:ui.DrawList.Items | ForEach-Object { $_.Rarity } | Sort-Object -Unique) -join ", "
        Deadline = $script:ui.DeadlineText.Text
        Chests = $script:ui.ChestsText.Text
        Compact = $script:compact
        Level = $script:ui.LevelText.Text
        RunHours = $script:ui.RunHours.Text
        RunMinutes = $script:ui.RunMinutes.Text
        PackLimit = $script:ui.RunPackLimit.Text
        PackPriority = $script:ui.PackPriority.Text
        SaveSlot = $script:ui.CurrentSlotText.Text
        CollectionDisplay = $script:ui.DrawCount.Text
    } | Format-List
    return
}

$timer = [Windows.Threading.DispatcherTimer]::new()
$timer.Interval = [TimeSpan]::FromSeconds(1)
$timer.Add_Tick({
    if ($window.IsVisible) {
        try { Update-Panel } catch { Set-Notice ('暂时读不到状态。' + $_.Exception.Message) }
    }
})
$window.Add_Loaded({ Update-Panel; $timer.Start() })
$script:ui.ProgressChart.Add_SizeChanged({ Update-Activity $script:model })
$window.Add_Closed({
    $timer.Stop()
    if ($script:trayIcon) {
        $script:trayIcon.Visible = $false
        $script:trayIcon.Icon.Dispose()
        $script:trayIcon.ContextMenuStrip.Dispose()
        $script:trayIcon.Dispose()
    }
})
[void]$window.ShowDialog()

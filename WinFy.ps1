[CmdletBinding(PositionalBinding = $false)]
param([switch]$SelfTest, [string]$Capture = '')

if ($Capture -and [IO.Path]::GetExtension($Capture) -ne '.png') {
    Write-Error 'Capture path must end with .png'
    exit 1
}

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase

# hide the console window (the launcher starts us with a console)
try {
    Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class WinFyConsole {
    [DllImport("kernel32.dll")] public static extern IntPtr GetConsoleWindow();
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
}
"@ -ErrorAction Stop
    $consoleHandle = [WinFyConsole]::GetConsoleWindow()
    if ($consoleHandle -ne [IntPtr]::Zero) { [WinFyConsole]::ShowWindow($consoleHandle, 0) | Out-Null }
} catch { }

$script:Root = ''
$commandPath = $MyInvocation.MyCommand.Path
if ($commandPath) { $script:Root = Split-Path -Parent $commandPath }
if (-not $script:Root -or -not (Test-Path -LiteralPath (Join-Path $script:Root 'WinFy.engine.ps1'))) {
    $candidates = @()
    try { $candidates += Split-Path -Parent ([System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName) } catch { }
    try { $candidates += [System.AppDomain]::CurrentDomain.BaseDirectory } catch { }
    $candidates += (Get-Location).Path
    foreach ($candidate in $candidates) {
        if ($candidate -and (Test-Path -LiteralPath (Join-Path $candidate 'WinFy.engine.ps1'))) {
            $script:Root = $candidate
            break
        }
    }
    if (-not $script:Root) { $script:Root = (Get-Location).Path }
}
$script:Engine = Join-Path $script:Root 'WinFy.engine.ps1'
$script:LogDir = Join-Path $script:Root 'logs'
$script:Proc = $null
$script:CurrentLog = ''
$script:LastLogLength = -1
$script:AllowFx = -not [bool]$Capture
$script:IsReady = $false
$script:AutoRan = $false

$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="WinFy Setup"
        Width="960" Height="740"
        WindowStartupLocation="CenterScreen"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        ResizeMode="NoResize" SnapsToDevicePixels="True" UseLayoutRounding="True"
        TextOptions.TextFormattingMode="Display"
        Foreground="#F2F2F4" FontFamily="Segoe UI">
  <Window.Resources>
    <SolidColorBrush x:Key="Ink" Color="#F2F2F4"/>
    <SolidColorBrush x:Key="InkDim" Color="#7B7B84"/>
    <SolidColorBrush x:Key="InkFaint" Color="#55555D"/>
    <SolidColorBrush x:Key="Line" Color="#19191E"/>
    <SolidColorBrush x:Key="Card" Color="#0D0D10"/>
    <SolidColorBrush x:Key="CardSoft" Color="#0B0B0D"/>
    <SolidColorBrush x:Key="Stroke" Color="#1D1D22"/>
    <SolidColorBrush x:Key="StrokeHi" Color="#33333A"/>

    <DropShadowEffect x:Key="CardShadow" Color="#000000" BlurRadius="34" ShadowDepth="0" Opacity="0.62"/>

    <Style x:Key="BtnBase" TargetType="Button">
      <Setter Property="Background" Value="#151519"/>
      <Setter Property="Foreground" Value="#F2F2F4"/>
      <Setter Property="BorderBrush" Value="#26262C"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="Padding" Value="17,10"/>
      <Setter Property="FontSize" Value="12.5"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="Bd" Background="{TemplateBinding Background}"
                    BorderBrush="{TemplateBinding BorderBrush}"
                    BorderThickness="{TemplateBinding BorderThickness}"
                    CornerRadius="17" Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center" RecognizesAccessKey="True"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="Bd" Property="Opacity" Value="0.86"/>
              </Trigger>
              <Trigger Property="IsPressed" Value="True">
                <Setter TargetName="Bd" Property="Opacity" Value="0.68"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter TargetName="Bd" Property="Opacity" Value="0.26"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="PrimaryBtn" TargetType="Button" BasedOn="{StaticResource BtnBase}">
      <Setter Property="Background" Value="#FFFFFF"/>
      <Setter Property="Foreground" Value="#08080A"/>
      <Setter Property="BorderBrush" Value="#FFFFFF"/>
      <Setter Property="Padding" Value="22,11"/>
      <Setter Property="FontWeight" Value="Bold"/>
    </Style>

    <Style x:Key="GhostBtn" TargetType="Button" BasedOn="{StaticResource BtnBase}">
      <Setter Property="Background" Value="#111115"/>
      <Setter Property="Foreground" Value="#E6E6EA"/>
      <Setter Property="BorderBrush" Value="#24242A"/>
    </Style>

    <Style x:Key="DangerBtn" TargetType="Button" BasedOn="{StaticResource BtnBase}">
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="Foreground" Value="#A6A6AE"/>
      <Setter Property="BorderBrush" Value="#26262C"/>
    </Style>

    <Style x:Key="StopBtn" TargetType="Button" BasedOn="{StaticResource BtnBase}">
      <Setter Property="Background" Value="#FFFFFF"/>
      <Setter Property="Foreground" Value="#08080A"/>
      <Setter Property="BorderBrush" Value="#FFFFFF"/>
      <Setter Property="FontWeight" Value="Bold"/>
    </Style>

    <Style x:Key="ChromeBtn" TargetType="Button">
      <Setter Property="Width" Value="30"/>
      <Setter Property="Height" Value="30"/>
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="Foreground" Value="#86868E"/>
      <Setter Property="FontFamily" Value="Segoe MDL2 Assets"/>
      <Setter Property="FontSize" Value="10"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="Bd" Background="{TemplateBinding Background}" CornerRadius="15">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="Bd" Property="Background" Value="#1B1B20"/>
                <Setter Property="Foreground" Value="#FFFFFF"/>
              </Trigger>
              <Trigger Property="IsPressed" Value="True">
                <Setter TargetName="Bd" Property="Opacity" Value="0.55"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="CloseBtn" TargetType="Button" BasedOn="{StaticResource ChromeBtn}">
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="Bd" Background="{TemplateBinding Background}" CornerRadius="15">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="Bd" Property="Background" Value="#FFFFFF"/>
                <Setter Property="Foreground" Value="#08080A"/>
              </Trigger>
              <Trigger Property="IsPressed" Value="True">
                <Setter TargetName="Bd" Property="Opacity" Value="0.75"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style TargetType="CheckBox">
      <Setter Property="Foreground" Value="#DCDCE1"/>
      <Setter Property="FontSize" Value="12.5"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="CheckBox">
            <Grid Background="Transparent">
              <Grid.ColumnDefinitions>
                <ColumnDefinition Width="Auto"/>
                <ColumnDefinition Width="*"/>
              </Grid.ColumnDefinitions>
              <Border x:Name="Box" Width="20" Height="20" CornerRadius="10"
                      Background="Transparent" BorderBrush="#3A3A42" BorderThickness="1.5"
                      VerticalAlignment="Center">
                <Path x:Name="Check" Data="M 0 3.2 L 3.4 6.6 L 9.8 0" Stroke="#08080A" StrokeThickness="2"
                      StrokeStartLineCap="Round" StrokeEndLineCap="Round" StrokeLineJoin="Round"
                      Stretch="Uniform" Margin="4.5" Visibility="Collapsed"/>
              </Border>
              <ContentPresenter Grid.Column="1" Margin="11,0,0,0" VerticalAlignment="Center"/>
            </Grid>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="Box" Property="BorderBrush" Value="#8B8B94"/>
              </Trigger>
              <Trigger Property="IsChecked" Value="True">
                <Setter TargetName="Box" Property="Background" Value="#FFFFFF"/>
                <Setter TargetName="Box" Property="BorderBrush" Value="#FFFFFF"/>
                <Setter TargetName="Check" Property="Visibility" Value="Visible"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter Property="Opacity" Value="0.34"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style TargetType="ScrollBar">
      <Setter Property="Width" Value="8"/>
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ScrollBar">
            <Grid Background="Transparent" Margin="0,2">
              <Track x:Name="PART_Track" IsDirectionReversed="True"
                     Minimum="{TemplateBinding Minimum}" Maximum="{TemplateBinding Maximum}"
                     Value="{TemplateBinding Value}" ViewportSize="{TemplateBinding ViewportSize}">
                <Track.DecreaseRepeatButton>
                  <RepeatButton Command="{x:Static ScrollBar.PageUpCommand}" Opacity="0" Focusable="False"/>
                </Track.DecreaseRepeatButton>
                <Track.Thumb>
                  <Thumb>
                    <Thumb.Template>
                      <ControlTemplate TargetType="Thumb">
                        <Border Background="#2C2C33" CornerRadius="4" Margin="1,0"/>
                      </ControlTemplate>
                    </Thumb.Template>
                  </Thumb>
                </Track.Thumb>
                <Track.IncreaseRepeatButton>
                  <RepeatButton Command="{x:Static ScrollBar.PageDownCommand}" Opacity="0" Focusable="False"/>
                </Track.IncreaseRepeatButton>
              </Track>
            </Grid>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
  </Window.Resources>

  <Grid Margin="0">
    <Border x:Name="RootCard" CornerRadius="24" BorderBrush="#1C1C21"
            BorderThickness="1">
      <Border.Background>
        <LinearGradientBrush StartPoint="0,0" EndPoint="0,1">
          <GradientStop Color="#0C0C0F" Offset="0"/>
          <GradientStop Color="#060607" Offset="1"/>
        </LinearGradientBrush>
      </Border.Background>
      <Grid>
        <Grid.RowDefinitions>
          <RowDefinition Height="52"/>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="*"/>
        </Grid.RowDefinitions>

        <!-- W watermark backdrop -->
        <Image x:Name="BgW" Grid.RowSpan="3" Stretch="Uniform" IsHitTestVisible="False"
               HorizontalAlignment="Center" VerticalAlignment="Center"
               Margin="30,46,30,18" Opacity="0.10">
          <Image.Effect>
            <BlurEffect Radius="1.1"/>
          </Image.Effect>
          <Image.OpacityMask>
            <RadialGradientBrush Center="0.5,0.5" GradientOrigin="0.5,0.5" RadiusX="0.66" RadiusY="0.66">
              <GradientStop Color="#FFFFFFFF" Offset="0.30"/>
              <GradientStop Color="#00FFFFFF" Offset="1"/>
            </RadialGradientBrush>
          </Image.OpacityMask>
        </Image>

        <!-- top hairline -->
        <Border Grid.Row="0" Height="1" VerticalAlignment="Top" Margin="70,0" CornerRadius="1">
          <Border.Background>
            <LinearGradientBrush StartPoint="0,0" EndPoint="1,0">
              <GradientStop Color="#00FFFFFF" Offset="0"/>
              <GradientStop Color="#59FFFFFF" Offset="0.5"/>
              <GradientStop Color="#00FFFFFF" Offset="1"/>
            </LinearGradientBrush>
          </Border.Background>
        </Border>

        <!-- custom title bar -->
        <Grid Grid.Row="0" x:Name="TitleBar" Background="Transparent">
          <StackPanel Orientation="Horizontal" VerticalAlignment="Center" Margin="22,0,0,0">
            <Border Width="22" Height="22" CornerRadius="11" Background="#FFFFFF">
              <TextBlock Text="W" Foreground="#08080A" FontSize="11" FontWeight="Bold"
                         HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <TextBlock Text="WinFy Setup" Foreground="#EDEDF0" FontSize="12.5" FontWeight="SemiBold"
                       VerticalAlignment="Center" Margin="9,0,0,0"/>
            <Border Width="1" Height="12" Background="#26262B" Margin="12,0,12,0" VerticalAlignment="Center"/>
            <TextBlock Text="I N S T A L L E R" Foreground="#5E5E66" FontSize="9.5" VerticalAlignment="Center"/>
          </StackPanel>
          <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,16,0">
            <Border Background="#101014" BorderBrush="#22222A" BorderThickness="1" CornerRadius="12"
                    Padding="10,4" Margin="0,0,12,0" VerticalAlignment="Center">
              <TextBlock Text="v1.1" Foreground="#7C7C85" FontSize="9.5" FontWeight="SemiBold"/>
            </Border>
            <Button x:Name="BtnMin" Style="{StaticResource ChromeBtn}" Content="&#xE921;"/>
            <Button x:Name="BtnClose" Style="{StaticResource CloseBtn}" Content="&#xE8BB;" Margin="4,0,0,0"/>
          </StackPanel>
        </Grid>

        <!-- busy line -->
        <Border x:Name="BusyTrack" Grid.Row="1" Height="2" Margin="22,0,22,0" CornerRadius="1"
                Background="#151519" ClipToBounds="True" Visibility="Collapsed">
          <Border x:Name="BusyBar" Width="150" HorizontalAlignment="Left" CornerRadius="1">
            <Border.Background>
              <LinearGradientBrush StartPoint="0,0" EndPoint="1,0">
                <GradientStop Color="#00FFFFFF" Offset="0"/>
                <GradientStop Color="#FFFFFFFF" Offset="0.5"/>
                <GradientStop Color="#00FFFFFF" Offset="1"/>
              </LinearGradientBrush>
            </Border.Background>
            <Border.RenderTransform>
              <TranslateTransform x:Name="BusyShift" X="-170"/>
            </Border.RenderTransform>
          </Border>
        </Border>

        <!-- content -->
        <Grid Grid.Row="2" Margin="30,8,30,22">
          <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
          </Grid.RowDefinitions>

          <!-- hero -->
          <Grid Grid.Row="0" Margin="0,6,0,0">
            <StackPanel VerticalAlignment="Center" Margin="0,0,150,0">
              <TextBlock Text="Listen to Spotify, ad-free" Foreground="#F5F5F7" FontSize="26"
                         FontWeight="Bold" TextTrimming="CharacterEllipsis"/>
              <TextBlock Text="Installs Spotify Desktop + Spicetify + adblock.js automatically on launch"
                         Foreground="#77777F" FontSize="12" Margin="1,5,0,0" TextTrimming="CharacterEllipsis"/>
            </StackPanel>
            <Border x:Name="ReadyPill" HorizontalAlignment="Right" VerticalAlignment="Top"
                    CornerRadius="15" BorderThickness="1" BorderBrush="#26262C" Background="Transparent"
                    Padding="13,6" Margin="0,8,2,0">
              <TextBlock x:Name="TxtReady" Text="SETUP NEEDED" Foreground="#87878F" FontSize="9.5" FontWeight="Bold"/>
            </Border>
          </Grid>

          <!-- decorative ring (zero-size host so it never affects layout) -->
          <Canvas Grid.Row="0" Grid.RowSpan="3" HorizontalAlignment="Right" VerticalAlignment="Top"
                  Width="0" Height="0" ClipToBounds="False" IsHitTestVisible="False">
            <Ellipse Width="210" Height="210" Canvas.Left="-235" Canvas.Top="-74"
                     Stroke="#FFFFFF" StrokeThickness="1" Opacity="0.04"/>
          </Canvas>

          <!-- status card -->
          <Border Grid.Row="1" Margin="0,20,0,0" Background="#0D0D10" BorderBrush="#1B1B20"
                  BorderThickness="1" CornerRadius="20" Padding="20,8">
            <StackPanel>
              <Border Padding="0,9,0,10" BorderBrush="#18181D" BorderThickness="0,0,0,1">
                <Grid>
                  <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="18"/>
                    <ColumnDefinition Width="98"/>
                    <ColumnDefinition Width="*"/>
                  </Grid.ColumnDefinitions>
                  <Ellipse x:Name="DotSpotify" Width="8" Height="8" Fill="#2E2E35" VerticalAlignment="Center"/>
                  <TextBlock Grid.Column="1" Text="SPOTIFY" FontSize="10" FontWeight="SemiBold"
                             Foreground="#63636C" VerticalAlignment="Center"/>
                  <TextBlock x:Name="ValSpotify" Grid.Column="2" Text="Checking..." FontSize="12.5"
                             Foreground="#EDEDF0" VerticalAlignment="Center" TextTrimming="CharacterEllipsis"/>
                </Grid>
              </Border>
              <Border Padding="0,9,0,10" BorderBrush="#18181D" BorderThickness="0,0,0,1">
                <Grid>
                  <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="18"/>
                    <ColumnDefinition Width="98"/>
                    <ColumnDefinition Width="*"/>
                  </Grid.ColumnDefinitions>
                  <Ellipse x:Name="DotSpicetify" Width="8" Height="8" Fill="#2E2E35" VerticalAlignment="Center"/>
                  <TextBlock Grid.Column="1" Text="SPICETIFY" FontSize="10" FontWeight="SemiBold"
                             Foreground="#63636C" VerticalAlignment="Center"/>
                  <TextBlock x:Name="ValSpicetify" Grid.Column="2" Text="Checking..." FontSize="12.5"
                             Foreground="#EDEDF0" VerticalAlignment="Center" TextTrimming="CharacterEllipsis"/>
                </Grid>
              </Border>
              <Border Padding="0,9,0,2">
                <Grid>
                  <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="18"/>
                    <ColumnDefinition Width="98"/>
                    <ColumnDefinition Width="*"/>
                  </Grid.ColumnDefinitions>
                  <Ellipse x:Name="DotNoAds" Width="8" Height="8" Fill="#2E2E35" VerticalAlignment="Center"/>
                  <TextBlock Grid.Column="1" Text="NO-ADS" FontSize="10" FontWeight="SemiBold"
                             Foreground="#63636C" VerticalAlignment="Center"/>
                  <TextBlock x:Name="ValNoAds" Grid.Column="2" Text="Checking..." FontSize="12.5"
                             Foreground="#EDEDF0" VerticalAlignment="Center" TextTrimming="CharacterEllipsis"/>
                </Grid>
              </Border>
            </StackPanel>
          </Border>

          <!-- options -->
          <StackPanel Grid.Row="2" Margin="2,18,0,0">
            <CheckBox x:Name="ChkNoAds" IsChecked="True"
                      Content="Install No-Ads extension (adblock.js) automatically"/>
            <CheckBox x:Name="ChkRemoveStore" Margin="0,12,0,0" IsEnabled="False"
                      Content="Remove Microsoft Store Spotify before installing (required if Store version is present)"/>
            <TextBlock Foreground="#60606A" FontSize="11" Margin="31,11,0,0" TextWrapping="Wrap"
                       Text="Warning: ad-blocking extensions may violate Spotify's Terms of Use and put your account at risk · Not affiliated with Spotify"/>
          </StackPanel>

          <!-- actions -->
          <Grid Grid.Row="3" Margin="0,20,0,0">
            <StackPanel Orientation="Horizontal">
              <Button x:Name="BtnInstall" Style="{StaticResource PrimaryBtn}" Content="Install / Repair All"/>
              <Button x:Name="BtnRepair" Style="{StaticResource GhostBtn}" Content="Repair after Spotify update" Margin="10,0,0,0"/>
              <Button x:Name="BtnUninstall" Style="{StaticResource DangerBtn}" Content="Revert changes" Margin="10,0,0,0"/>
            </StackPanel>
            <StackPanel Orientation="Horizontal" HorizontalAlignment="Right">
              <Button x:Name="BtnStop" Style="{StaticResource StopBtn}" Content="Stop" Margin="0,0,10,0" Visibility="Collapsed"/>
              <Button x:Name="BtnLaunch" Style="{StaticResource GhostBtn}" Content="Open Spotify"/>
            </StackPanel>
          </Grid>

          <!-- log -->
          <Border Grid.Row="4" Margin="0,20,0,0" Background="#0B0B0D" BorderBrush="#1A1A1F"
                  BorderThickness="1" CornerRadius="20" Padding="18,14,14,12">
            <Grid>
              <Grid.RowDefinitions>
                <RowDefinition Height="Auto"/>
                <RowDefinition Height="*"/>
              </Grid.RowDefinitions>
              <Grid Grid.Row="0" Margin="0,0,4,10">
                <Grid.ColumnDefinitions>
                  <ColumnDefinition Width="Auto"/>
                  <ColumnDefinition Width="*"/>
                  <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>
                <TextBlock Text="LOG" Foreground="#5B5B64" FontSize="9.5" FontWeight="Bold" VerticalAlignment="Center"/>
                <Border Grid.Column="1" Height="1" Background="#17171C" Margin="12,0,12,0" VerticalAlignment="Center"/>
                <TextBlock x:Name="TxtStatus" Grid.Column="2" Text="Ready" Foreground="#6E6E77"
                           FontSize="11" VerticalAlignment="Center" TextTrimming="CharacterEllipsis" MaxWidth="520"/>
              </Grid>
              <TextBox x:Name="TxtLog" Grid.Row="1" Background="Transparent" Foreground="#A7A7AF"
                       BorderThickness="0" FontFamily="Consolas, Segoe UI" FontSize="11.5"
                       IsReadOnly="True" AcceptsReturn="True" TextWrapping="Wrap"
                       VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled"
                       VerticalContentAlignment="Top" Padding="0" MinHeight="120"/>
              <TextBlock x:Name="TxtLogEmpty" Grid.Row="1" Margin="2,2,0,0" VerticalAlignment="Top"
                         Text="No logs yet — choose an action above to start" Foreground="#46464F"
                         FontSize="11.5" IsHitTestVisible="False"/>
            </Grid>
          </Border>

          <!-- footer -->
          <TextBlock Grid.Row="5" Margin="2,12,0,0" FontSize="10" Foreground="#4B4B53"
                     TextTrimming="CharacterEllipsis"
                     Text="WinFy uses Spicetify to modify the Spotify client · Ad blocking may violate Spotify's ToS · Use at your own risk"/>
        </Grid>
      </Grid>
    </Border>

    <!-- launch splash: transparent window, only the W is visible -->
    <Grid x:Name="SplashLayer" Background="Transparent" Visibility="Collapsed" IsHitTestVisible="False">
      <Image x:Name="SplashW" Stretch="Uniform" Width="430" Opacity="0">
        <Image.Effect>
          <DropShadowEffect Color="#FFFFFF" BlurRadius="70" ShadowDepth="0" Opacity="0.18"/>
        </Image.Effect>
      </Image>
    </Grid>
  </Grid>
</Window>
'@

# ---------------------------------------------------------------- single instance
if (-not $SelfTest -and -not $Capture) {
    try {
        $script:Mutex = New-Object System.Threading.Mutex -ArgumentList @($false, 'Local\WinFy_SingleInstance')
        if (-not $script:Mutex.WaitOne(0)) { exit 0 }
    } catch { }
}

# ---------------------------------------------------------------- load window
$doc = New-Object System.Xml.XmlDocument
$doc.LoadXml($xaml)
$reader = New-Object System.Xml.XmlNodeReader($doc)
$window = [Windows.Markup.XamlReader]::Load($reader)

$script:UI = @{
    Window        = $window
    RootCard      = $window.FindName('RootCard')
    TitleBar      = $window.FindName('TitleBar')
    BtnMin        = $window.FindName('BtnMin')
    BtnClose      = $window.FindName('BtnClose')
    BusyTrack     = $window.FindName('BusyTrack')
    BusyBar       = $window.FindName('BusyBar')
    BusyShift     = $window.FindName('BusyShift')
    ReadyPill     = $window.FindName('ReadyPill')
    TxtReady      = $window.FindName('TxtReady')
    DotSpotify    = $window.FindName('DotSpotify')
    ValSpotify    = $window.FindName('ValSpotify')
    DotSpicetify  = $window.FindName('DotSpicetify')
    ValSpicetify  = $window.FindName('ValSpicetify')
    DotNoAds      = $window.FindName('DotNoAds')
    ValNoAds      = $window.FindName('ValNoAds')
    ChkNoAds      = $window.FindName('ChkNoAds')
    ChkRemoveStore= $window.FindName('ChkRemoveStore')
    BtnInstall    = $window.FindName('BtnInstall')
    BtnRepair     = $window.FindName('BtnRepair')
    BtnUninstall  = $window.FindName('BtnUninstall')
    BtnLaunch     = $window.FindName('BtnLaunch')
    BtnStop       = $window.FindName('BtnStop')
    TxtLog        = $window.FindName('TxtLog')
    TxtLogEmpty   = $window.FindName('TxtLogEmpty')
    TxtStatus     = $window.FindName('TxtStatus')
    BgW           = $window.FindName('BgW')
    SplashLayer   = $window.FindName('SplashLayer')
    SplashW       = $window.FindName('SplashW')
}

$wImage = Join-Path $script:Root 'assets\winfy-w.png'
if (Test-Path -LiteralPath $wImage) {
    try {
        $bitmap = New-Object System.Windows.Media.Imaging.BitmapImage
        $bitmap.BeginInit()
        $bitmap.CacheOption = [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad
        $bitmap.UriSource = New-Object Uri -ArgumentList $wImage
        $bitmap.EndInit()
        $bitmap.Freeze()
        $script:UI['BgW'].Source = $bitmap
        $script:UI['SplashW'].Source = $bitmap
    } catch { }
}

$ico = Join-Path $script:Root 'assets\winfy.ico'
if (Test-Path -LiteralPath $ico) {
    try { $window.Icon = [Windows.Media.Imaging.BitmapFrame]::Create([Uri]$ico) } catch { }
}

try {
    Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class WinFyNative {
    [DllImport("dwmapi.dll", PreserveSig = true)]
    public static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int attrValue, int attrSize);
}
"@ -ErrorAction Stop
} catch { }

$window.Add_SourceInitialized({
    try {
        $helper = New-Object System.Windows.Interop.WindowInteropHelper -ArgumentList $script:UI.Window
        $value = 1
        [WinFyNative]::DwmSetWindowAttribute($helper.Handle, 20, [ref]$value, 4) | Out-Null
        [WinFyNative]::DwmSetWindowAttribute($helper.Handle, 19, [ref]$value, 4) | Out-Null
    } catch { }
})

# ---------------------------------------------------------------- ui helpers
function Get-Brush {
    param([string]$Hex)
    $color = [System.Windows.Media.ColorConverter]::ConvertFromString($Hex)
    return (New-Object System.Windows.Media.SolidColorBrush -ArgumentList $color)
}

$script:DotOn = Get-Brush '#FFFFFF'
$script:DotWarn = Get-Brush '#8E8E97'
$script:DotOff = Get-Brush '#2C2C33'
$script:DotGlow = New-Object System.Windows.Media.Effects.DropShadowEffect
$script:DotGlow.Color = [System.Windows.Media.Colors]::White
$script:DotGlow.BlurRadius = 10
$script:DotGlow.ShadowDepth = 0
$script:DotGlow.Opacity = 0.85

function Set-DotState {
    param($Dot, [string]$State)
    switch ($State) {
        'on' {
            $Dot.Fill = $script:DotOn
            $Dot.Effect = $script:DotGlow
        }
        'warn' {
            $Dot.Fill = $script:DotWarn
            $Dot.Effect = $null
        }
        default {
            $Dot.Fill = $script:DotOff
            $Dot.Effect = $null
        }
    }
}

$script:BusyAnimation = New-Object System.Windows.Media.Animation.DoubleAnimation
$script:BusyAnimation.From = -170.0
$script:BusyAnimation.To = 940.0
$script:BusyAnimation.Duration = New-Object System.Windows.Duration -ArgumentList ([TimeSpan]::FromMilliseconds(1150))
$script:BusyAnimation.RepeatBehavior = [System.Windows.Media.Animation.RepeatBehavior]::Forever

function Invoke-StatusJson {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = 'powershell.exe'
    $psi.Arguments = '-NoProfile -ExecutionPolicy Bypass -File "' + $script:Engine + '" -Action Status -Json'
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $p = [System.Diagnostics.Process]::Start($psi)
    $out = $p.StandardOutput.ReadToEnd()
    $p.WaitForExit()
    return $out
}

function Update-Status {
    $ui = $script:UI
    $ui['TxtStatus'].Text = 'Checking status...'
    $status = $null
    try {
        $raw = Invoke-StatusJson
        $status = $raw | ConvertFrom-Json
    } catch {
        $ui['TxtStatus'].Text = 'Status check failed'
        return
    }

    if ($status.spotifyDesktop) {
        Set-DotState $ui['DotSpotify'] 'on'
        $text = 'Desktop ready'
        if ($status.spotifyVersion) { $text = $text + ' · v' + $status.spotifyVersion }
        $ui['ValSpotify'].Text = $text
    } elseif ($status.spotifyStore) {
        Set-DotState $ui['DotSpotify'] 'warn'
        $ui['ValSpotify'].Text = 'Microsoft Store v' + $status.storeVersion + ' — Desktop version required'
    } else {
        Set-DotState $ui['DotSpotify'] 'off'
        $ui['ValSpotify'].Text = 'Not installed'
    }

    if ($status.spicetify) {
        Set-DotState $ui['DotSpicetify'] 'on'
        $ui['ValSpicetify'].Text = ('Installed ' + $status.spicetifyVersion).Trim()
    } else {
        Set-DotState $ui['DotSpicetify'] 'off'
        $ui['ValSpicetify'].Text = 'Not installed'
    }

    if ($status.noAdsFile -and $status.noAdsConfigured) {
        Set-DotState $ui['DotNoAds'] 'on'
        $ui['ValNoAds'].Text = 'Ready (adblock.js)'
    } elseif ($status.noAdsConfigured) {
        Set-DotState $ui['DotNoAds'] 'warn'
        $ui['ValNoAds'].Text = 'Configured but file missing — run Install to repair'
    } elseif ($status.noAdsFile) {
        Set-DotState $ui['DotNoAds'] 'warn'
        $ui['ValNoAds'].Text = 'adblock.js found but not enabled in config'
    } else {
        Set-DotState $ui['DotNoAds'] 'off'
        $ui['ValNoAds'].Text = 'Not installed'
    }

    $ready = ([bool]$status.spotifyDesktop) -and
             ([bool]$status.spicetify) -and ([bool]$status.noAdsFile) -and
             ([bool]$status.noAdsConfigured) -and ([bool]$status.patched)
    $script:IsReady = $ready
    if ($ready) {
        $ui['ReadyPill'].Background = $script:DotOn
        $ui['ReadyPill'].BorderBrush = $script:DotOn
        $ui['TxtReady'].Foreground = Get-Brush '#08080A'
        $ui['TxtReady'].Text = 'READY'
    } else {
        $ui['ReadyPill'].Background = [System.Windows.Media.Brushes]::Transparent
        $ui['ReadyPill'].BorderBrush = Get-Brush '#26262C'
        $ui['TxtReady'].Foreground = Get-Brush '#87878F'
        $ui['TxtReady'].Text = 'SETUP NEEDED'
    }

    $hasStore = [bool]$status.spotifyStore
    $ui['ChkRemoveStore'].IsEnabled = $hasStore
    $script:HasStore = $hasStore
    $script:HasDesktop = [bool]$status.spotifyDesktop
    if ($hasStore -and -not $script:HasDesktop) {
        $ui['ChkRemoveStore'].IsChecked = $true
    }
    elseif (-not $hasStore) {
        $ui['ChkRemoveStore'].IsChecked = $false
    }

    $ui['TxtStatus'].Text = 'Last checked ' + (Get-Date -Format 'HH:mm:ss')
}

function Set-Busy {
    param([bool]$Busy)
    $ui = $script:UI
    $ui['BtnInstall'].IsEnabled = -not $Busy
    $ui['BtnRepair'].IsEnabled = -not $Busy
    $ui['BtnUninstall'].IsEnabled = -not $Busy
    $ui['BtnLaunch'].IsEnabled = -not $Busy
    $ui['ChkNoAds'].IsEnabled = -not $Busy
    $ui['ChkRemoveStore'].IsEnabled = $false
    if ($Busy) {
        $ui['BtnStop'].Visibility = 'Visible'
        $ui['BusyTrack'].Visibility = 'Visible'
        $ui['BusyShift'].BeginAnimation([System.Windows.Media.TranslateTransform]::XProperty, $script:BusyAnimation)
    } else {
        $ui['BtnStop'].Visibility = 'Collapsed'
        $ui['BusyShift'].BeginAnimation([System.Windows.Media.TranslateTransform]::XProperty, $null)
        $ui['BusyTrack'].Visibility = 'Collapsed'
    }
}

function Update-Tail {
    if (-not $script:CurrentLog) { return }
    $text = ''
    $stream = $null
    $reader = $null
    try {
        $stream = [IO.File]::Open($script:CurrentLog, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
        $reader = New-Object System.IO.StreamReader -ArgumentList $stream, ([Text.Encoding]::UTF8)
        $text = $reader.ReadToEnd()
    } catch {
        return
    } finally {
        if ($reader) { $reader.Dispose() }
        elseif ($stream) { $stream.Dispose() }
    }
    if ($text.Length -ne $script:LastLogLength) {
        $script:UI['TxtLog'].Text = $text
        $script:LastLogLength = $text.Length
        if ($text.Length -gt 0) {
            $script:UI['TxtLogEmpty'].Visibility = [System.Windows.Visibility]::Collapsed
        } else {
            $script:UI['TxtLogEmpty'].Visibility = [System.Windows.Visibility]::Visible
        }
        $script:UI['TxtLog'].ScrollToEnd()
    }
    if ($script:Proc -and $script:Proc.HasExited) {
        $script:TailTimer.Stop()
        $code = 0
        try { $code = [int]$script:Proc.ExitCode } catch { }
        $script:Proc = $null
        $message = 'Failed (exit ' + $code + ') — see log'
        if ($code -eq 0) { $message = 'Completed' }
        elseif ($code -eq 11) { $message = 'Install Spotify Desktop first' }
        elseif ($code -eq 12) { $message = 'Remove Store Spotify first — tick the option and try again' }
        Set-Busy $false
        Update-Status
        $script:UI['TxtStatus'].Text = $message
    }
}

function Start-Work {
    param([string]$WorkAction)
    if ($script:Proc -and -not $script:Proc.HasExited) { return }
    if (-not (Test-Path -LiteralPath $script:Engine)) {
        [System.Windows.MessageBox]::Show('File not found: ' + $script:Engine, 'WinFy Setup', 'OK', 'Error') | Out-Null
        return
    }
    if ($WorkAction -eq 'Install' -and $script:HasStore -and -not $script:HasDesktop) {
        $text = "Microsoft Store Spotify is installed and blocks Spotify Desktop.`n`nRemove the Store version first — your account and playlists are safe (they live in your Spotify account).`n`nContinue?"
        $answer = [System.Windows.MessageBox]::Show($text, 'WinFy Setup', 'YesNo', 'Warning')
        if ($answer -ne [System.Windows.MessageBoxResult]::Yes) { return }
        $script:UI['ChkRemoveStore'].IsChecked = $true
    }
    if (-not (Test-Path -LiteralPath $script:LogDir)) {
        New-Item -ItemType Directory -Path $script:LogDir -Force | Out-Null
    }
    $log = Join-Path $script:LogDir ($WorkAction.ToLowerInvariant() + '-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.log')
    $arguments = @(
        '-NoProfile',
        '-ExecutionPolicy', 'Bypass',
        '-WindowStyle', 'Hidden',
        '-File', ('"' + $script:Engine + '"'),
        '-Action', $WorkAction,
        '-LogPath', ('"' + $log + '"')
    )
    # Setup (the automatic run when WinFy opens) has to install No-Ads too,
    # otherwise a missing adblock.js is never restored.
    $noAdsActions = @('Setup', 'Install', 'Repair')
    if (([bool]$script:UI['ChkNoAds'].IsChecked) -and ($noAdsActions -contains $WorkAction)) {
        $arguments += '-NoAds'
    }
    if (($WorkAction -eq 'Install') -and ([bool]$script:UI['ChkRemoveStore'].IsChecked)) {
        $arguments += '-RemoveStore'
    }
    $script:CurrentLog = $log
    $script:LastLogLength = -1
    $script:UI['TxtLog'].Text = ''
    $script:UI['TxtLogEmpty'].Visibility = [System.Windows.Visibility]::Visible
    $script:UI['TxtStatus'].Text = 'Working: ' + $WorkAction
    Set-Busy $true
    $script:Proc = Start-Process -FilePath 'powershell.exe' -ArgumentList $arguments -WindowStyle Hidden -PassThru
    $script:TailTimer.Start()
}

# ---------------------------------------------------------------- events
$script:TailTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:TailTimer.Interval = [TimeSpan]::FromMilliseconds(400)
$script:TailTimer.Add_Tick({ Update-Tail })

$script:UI['BtnInstall'].Add_Click({ Start-Work 'Install' })
$script:UI['BtnRepair'].Add_Click({ Start-Work 'Repair' })
$script:UI['BtnLaunch'].Add_Click({ Start-Work 'Launch' })

$script:UI['BtnUninstall'].Add_Click({
    $text = "Revert modifications and restore Spotify to normal?`n`nSpicetify will stay installed, but Spotify will be unpatched and adblock.js will be removed."
    $answer = [System.Windows.MessageBox]::Show($text, 'WinFy Setup', 'YesNo', 'Warning')
    if ($answer -eq [System.Windows.MessageBoxResult]::Yes) { Start-Work 'Uninstall' }
})

$script:UI['BtnStop'].Add_Click({
    if ($script:Proc -and -not $script:Proc.HasExited) {
        try { & taskkill.exe /PID $script:Proc.Id /T /F | Out-Null } catch { }
        $script:TailTimer.Stop()
        $script:Proc = $null
        Set-Busy $false
        Update-Status
        $script:UI['TxtStatus'].Text = 'Stopped by user'
    }
})

$window.Add_Closing({
    param($sender, $eventArgs)
    if ($script:Proc -and -not $script:Proc.HasExited) {
        $answer = [System.Windows.MessageBox]::Show('A task is still running. Stop it and close the app?', 'WinFy Setup', 'YesNo', 'Warning')
        if ($answer -ne [System.Windows.MessageBoxResult]::Yes) {
            $eventArgs.Cancel = $true
            return
        }
        try { & taskkill.exe /PID $script:Proc.Id /T /F | Out-Null } catch { }
    }
})

$script:UI['TitleBar'].Add_MouseLeftButtonDown({
    try { $script:UI.Window.DragMove() } catch { }
})

$script:UI['BtnMin'].Add_Click({
    $script:UI.Window.WindowState = [System.Windows.WindowState]::Minimized
})

$script:UI['BtnClose'].Add_Click({
    $script:UI.Window.Close()
})

function New-WinFyFade {
    param([double]$From, [double]$To, [int]$Milliseconds)
    $animation = New-Object System.Windows.Media.Animation.DoubleAnimation
    $animation.From = $From
    $animation.To = $To
    $animation.Duration = New-Object System.Windows.Duration -ArgumentList ([TimeSpan]::FromMilliseconds($Milliseconds))
    $ease = New-Object System.Windows.Media.Animation.CubicEase
    $ease.EasingMode = [System.Windows.Media.Animation.EasingMode]::EaseInOut
    $animation.EasingFunction = $ease
    return $animation
}

$window.Add_Loaded({
    $splash = $false
    if ($script:AllowFx -and $script:UI['SplashW'].Source) {
        $splash = $true
        $script:UI['RootCard'].Opacity = 0
        $script:UI['SplashLayer'].Visibility = 'Visible'
        $script:UI['SplashW'].BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-WinFyFade -From 0 -To 1 -Milliseconds 320))
    }
    if ($script:AllowFx) {
        $window.Opacity = 0
        $fade = New-Object System.Windows.Media.Animation.DoubleAnimation
        $fade.From = 0.0
        $fade.To = 1.0
        $fade.Duration = New-Object System.Windows.Duration -ArgumentList ([TimeSpan]::FromMilliseconds(260))
        $window.BeginAnimation([System.Windows.Window]::OpacityProperty, $fade)
    }

    if ($splash) {
        $script:SplashTimer = New-Object System.Windows.Threading.DispatcherTimer
        $script:SplashTimer.Interval = [TimeSpan]::FromMilliseconds(1550)
        $script:SplashTimer.Add_Tick({
            try { $script:SplashTimer.Stop() } catch { }
            try {
                $script:UI['RootCard'].BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-WinFyFade -From 0 -To 1 -Milliseconds 560))
                $script:UI['SplashW'].BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-WinFyFade -From 1 -To 0 -Milliseconds 430))
                $script:SplashHideTimer = New-Object System.Windows.Threading.DispatcherTimer
                $script:SplashHideTimer.Interval = [TimeSpan]::FromMilliseconds(520)
                $script:SplashHideTimer.Add_Tick({
                    try { $script:SplashHideTimer.Stop() } catch { }
                    try { $script:UI['SplashLayer'].Visibility = 'Collapsed' } catch { }
                    try { $script:UI['SplashW'].BeginAnimation([System.Windows.UIElement]::OpacityProperty, $null) } catch { }
                })
                $script:SplashHideTimer.Start()
            } catch { }
        })
        $script:SplashTimer.Start()
    }

    try { $window.Activate() } catch { }
    try { Update-Status } catch { $script:UI['TxtStatus'].Text = 'Status check failed' }

    # Auto-setup: just opening WinFy installs Spicetify and applies the patch.
    if ($script:AllowFx -and -not $script:AutoRan -and $script:HasDesktop -and -not $script:IsReady) {
        $script:AutoRan = $true
        Start-Work 'Setup'
    }
})

# ---------------------------------------------------------------- run
if ($Capture) {
    try {
        try { Update-Status } catch { }
        $wpx = 960
        $hpx = 740
        $content = $window.Content
        $content.Measure((New-Object System.Windows.Size -ArgumentList $wpx, $hpx))
        $content.Arrange((New-Object System.Windows.Rect -ArgumentList 0, 0, $wpx, $hpx))
        $content.UpdateLayout()
        $bmp = New-Object System.Windows.Media.Imaging.RenderTargetBitmap -ArgumentList $wpx, $hpx, 96, 96, ([System.Windows.Media.PixelFormats]::Pbgra32)
        $bmp.Render($content)
        $encoder = New-Object System.Windows.Media.Imaging.PngBitmapEncoder
        $encoder.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($bmp))
        $stream = [System.IO.File]::Create($Capture)
        $encoder.Save($stream)
        $stream.Dispose()
        Write-Host ('CAPTURE OK: ' + $Capture)
        exit 0
    } catch {
        Write-Error ('CAPTURE FAILED: ' + $_.Exception.Message)
        exit 1
    }
}

if ($SelfTest) {
    try {
        Update-Status
        $parts = @($script:UI['ValSpotify'].Text, $script:UI['ValSpicetify'].Text, $script:UI['ValNoAds'].Text)
        Write-Host ('STATUS OK: ' + ($parts -join ' | '))
        Write-Host 'SELFTEST OK'
        exit 0
    } catch {
        Write-Error ('SELFTEST FAILED: ' + $_.Exception.Message)
        exit 1
    }
}

$window.ShowDialog() | Out-Null
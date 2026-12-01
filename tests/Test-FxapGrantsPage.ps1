# Run with Windows PowerShell 5.1; this test never displays a window or starts a component.
#requires -Version 5.1
param([string]$PreviewPath = '')

$ErrorActionPreference = 'Stop'
if ([Threading.Thread]::CurrentThread.GetApartmentState() -ne [Threading.ApartmentState]::STA) {
    throw 'Run this test with powershell.exe -STA.'
}
Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase
Add-Type -AssemblyName System.Windows.Forms

$repoRoot = Split-Path -Parent $PSScriptRoot
$appRoot = Join-Path $repoRoot 'app'
$tempRoot = Join-Path ([IO.Path]::GetTempPath()) ('ck-fxap-grants-page-' + [Guid]::NewGuid().ToString('N'))
$assertions = 0
$global:FxapGrantsTestActions = @{}
$global:FxapGrantsTestLaunches = New-Object Collections.Generic.List[object]

function Assert-FxapGrantsPage {
    param([bool]$Condition, [string]$Message)
    $script:assertions++
    if (-not $Condition) { throw $Message }
}

try {
    New-Item -ItemType Directory -Path $tempRoot -Force | Out-Null
    Import-Module (Join-Path $appRoot 'modules\UiKit.psm1') -Force
    Import-Module (Join-Path $appRoot 'modules\ToolboxConfig.psm1') -Force
    [void](Initialize-CkToolboxConfig -Path (Join-Path $tempRoot 'config.json'))
    [void](Set-CkTheme -Theme Dark)

    function global:Get-CkNodeInfo { return [pscustomobject]@{ Ok = $true; Path = 'C:\fixture\node.exe'; Label = 'Node.js test'; Version = 'test' } }
    function global:Get-CkJavaInfo { return [pscustomobject]@{ Ok = $false; Path = ''; Version = ''; Reason = 'test: no Java' } }
    function global:Get-CkDotNet8Info { return [pscustomobject]@{ Ok = $false } }
    function global:Register-CkButtonAction {
        param($Button, $Action, $OnError)
        $global:FxapGrantsTestActions[$Button.Name] = $Action
    }
    function global:Start-CkLoggedProcess {
        param($FileName, $Arguments, $WorkingDirectory, $Dispatcher, $OnOutput, $OnExit, $OnError)
        $global:FxapGrantsTestLaunches.Add([pscustomobject]@{
            Arguments = $Arguments; OnOutput = $OnOutput; OnExit = $OnExit
        })
        return [pscustomobject]@{ Process = [pscustomobject]@{ HasExited = $false } }
    }

    $componentRoot = Join-Path $tempRoot 'fxap-decryptor'
    $registry = Get-Content -LiteralPath (Join-Path $appRoot 'config\tools.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    $tool = @($registry | Where-Object { $_.id -eq 'fxap-decryptor' })[0]
    foreach ($relative in $tool.component.requiredFiles) {
        $file = Join-Path $componentRoot $relative
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $file))
        [IO.File]::WriteAllText($file, 'test fixture')
    }
    # No health URL: constructing the real WPF page cannot make a network request.
    [IO.File]::WriteAllText((Join-Path $componentRoot 'component-manifest.json'), '{}')
    $componentScript = Join-Path $componentRoot 'index.js'
    [IO.File]::WriteAllText($componentScript, '// supports --grants-file')
    $context = [pscustomobject]@{
        Paths = [pscustomobject]@{ FxapDecryptorDir = $componentRoot; FxapDecryptorScript = $componentScript }
        Dispatcher = [System.Windows.Threading.Dispatcher]::CurrentDispatcher
    }
    . (Join-Path $appRoot 'pages\FxapDecryptorPage.ps1')
    $page = New-CkFxapDecryptorPage -Context $context
    Assert-FxapGrantsPage ($page.Root -is [System.Windows.UIElement]) 'Page root is not a WPF element.'
    foreach ($name in @('GrantsFileBox','ChooseGrantsFileButton','ClearGrantsFileButton')) {
        Assert-FxapGrantsPage ($null -ne $page.Root.FindName($name)) "Missing control: $name"
    }
    foreach ($name in @('ChooseGrantsFileButton','ClearGrantsFileButton','StartButton')) {
        Assert-FxapGrantsPage ($global:FxapGrantsTestActions.ContainsKey($name)) "Missing action: $name"
    }
    $inputBox = $page.Root.FindName('InputBox')
    $grantsBox = $page.Root.FindName('GrantsFileBox')
    $inputPath = Join-Path $tempRoot '中文 资源 [test]'
    [void][IO.Directory]::CreateDirectory($inputPath)
    $inputBox.Text = $inputPath
    $page.Root.FindName('AutoOpenBox').IsChecked = $false
    $runAction = $global:FxapGrantsTestActions.StartButton
    $startAction = $runAction.Module.SessionState.PSVariable.GetValue('startAction')
    $state = $startAction.Module.SessionState.PSVariable.GetValue('state')
    Assert-FxapGrantsPage ($null -ne $state) 'Start action did not capture page state.'
    $state.ReportRoot = Join-Path $tempRoot 'reports'

    & $runAction
    $launch = $global:FxapGrantsTestLaunches[0]
    Assert-FxapGrantsPage (($launch.Arguments -join '|') -ceq "$componentScript|$inputPath") 'No-file invocation changed the original arguments.'
    Assert-FxapGrantsPage (-not $grantsBox.IsEnabled) 'Grants path must be disabled while running.'
    Assert-FxapGrantsPage (-not $page.Root.FindName('ChooseGrantsFileButton').IsEnabled) 'Picker must be disabled while running.'
    Assert-FxapGrantsPage (-not $page.Root.FindName('ClearGrantsFileButton').IsEnabled) 'Clear action must be disabled while running.'
    & $launch.OnExit 0
    Assert-FxapGrantsPage $grantsBox.IsEnabled 'Grants path was not restored after exit.'
    $report = Get-Content -LiteralPath $state.JsonReportPath -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert-FxapGrantsPage ([string]$report.grantsFile -ceq '') 'No-file report should record no Grants file.'

    $grantsPath = Join-Path $tempRoot '导出 文件 [01].txt'
    [IO.File]::WriteAllText($grantsPath, 'private-jwt-content-fixture')
    $grantsBox.Text = $grantsPath
    $page.Root.FindName('CfxKeyBox').Password = 'cfxk_test'
    & $runAction
    $launch = $global:FxapGrantsTestLaunches[1]
    Assert-FxapGrantsPage (($launch.Arguments -join '|') -ceq "$componentScript|--grants-file|$grantsPath|cfxk_test|$inputPath") 'Selected-file arguments were not preserved with CFX key and Unicode paths.'
    & $launch.OnOutput '  Key material source: selected Grants.txt (grants, grants_clk)'
    & $launch.OnExit 0
    $reportText = [IO.File]::ReadAllText($state.JsonReportPath)
    $report = $reportText | ConvertFrom-Json
    Assert-FxapGrantsPage ([string]$report.grantsFile -ceq $grantsPath) 'Report did not record the selected file path.'
    Assert-FxapGrantsPage (-not $reportText.Contains('private-jwt-content-fixture')) 'Report exposed file contents.'
    Assert-FxapGrantsPage (-not $reportText.Contains('cfxk_test')) 'Report exposed the CFX key.'
    Assert-FxapGrantsPage ([IO.File]::ReadAllText($grantsPath) -ceq 'private-jwt-content-fixture') 'Page modified the selected file.'

    [IO.File]::WriteAllText($componentScript, '// old component')
    $caught = ''
    try { & $runAction } catch { $caught = $_.Exception.Message }
    Assert-FxapGrantsPage ($caught -like '*请先更新组件*') 'Old components should request an update only when a Grants file is selected.'
    Assert-FxapGrantsPage ($global:FxapGrantsTestLaunches.Count -eq 2) 'An unsupported component was launched with the new flag.'
    & $global:FxapGrantsTestActions.ClearGrantsFileButton
    Assert-FxapGrantsPage ($grantsBox.Text -ceq '') 'Clear action did not clear the file selection.'
    $page.Root.FindName('CfxKeyBox').Clear()
    & $runAction
    Assert-FxapGrantsPage ($global:FxapGrantsTestLaunches.Count -eq 3) 'Clearing the selection should allow the old component to use the original flow.'
    & $global:FxapGrantsTestLaunches[2].OnExit 0

    if ($PreviewPath) {
        $grantsBox.Text = $grantsPath
        $page.Root.FindName('ResultStatus').Text = '等待任务'
        $page.Root.FindName('LogBox').Text = '页面布局预览；测试目录，未启动实际组件。'
        $canvas = New-Object System.Windows.Controls.Border
        $canvas.Background = Get-CkThemeBrush '#0B0D10'
        $canvas.Child = $page.Root
        $size = New-Object Windows.Size(1020, 1430)
        $canvas.Measure($size)
        $canvas.Arrange((New-Object Windows.Rect($size)))
        $canvas.UpdateLayout()
        $bitmap = New-Object Windows.Media.Imaging.RenderTargetBitmap(1020, 1430, 96, 96, [Windows.Media.PixelFormats]::Pbgra32)
        $bitmap.Render($canvas)
        $encoder = New-Object Windows.Media.Imaging.PngBitmapEncoder
        $encoder.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($bitmap))
        $stream = [IO.File]::Create([IO.Path]::GetFullPath($PreviewPath))
        try { $encoder.Save($stream) } finally { $stream.Dispose() }
    }
    Write-Output "FXAP Grants page regression passed: $assertions assertions; no windows, network requests, or actual component processes."
} finally {
    $resolvedTemp = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\') + '\'
    $resolvedFixture = [IO.Path]::GetFullPath($tempRoot)
    if (-not $resolvedFixture.StartsWith($resolvedTemp, [StringComparison]::OrdinalIgnoreCase)) {
        throw "Refusing to delete a fixture outside the temporary directory: $resolvedFixture"
    }
    if (Test-Path -LiteralPath $resolvedFixture) { Remove-Item -LiteralPath $resolvedFixture -Recurse -Force }
}

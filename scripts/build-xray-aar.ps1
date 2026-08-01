param(
    [string]$BuildRoot,
    [string]$OutputPath
)

$ErrorActionPreference = 'Stop'
$projectRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path

function Resolve-ProjectPath([string]$Path, [string]$DefaultRelativePath) {
    $value = if ([string]::IsNullOrWhiteSpace($Path)) { $DefaultRelativePath } else { $Path }
    if ([IO.Path]::IsPathRooted($value)) {
        return [IO.Path]::GetFullPath($value)
    }
    return [IO.Path]::GetFullPath((Join-Path $projectRoot $value))
}

function Invoke-Checked([scriptblock]$Command, [string]$Description) {
    & $Command
    if ($LASTEXITCODE -ne 0) {
        throw "$Description failed with exit code $LASTEXITCODE."
    }
}

$buildRoot = Resolve-ProjectPath $BuildRoot '.build'
$outputPath = Resolve-ProjectPath $OutputPath 'V2rayNG\app\libs\libv2ray.aar'
$xrayRoot = Join-Path $buildRoot 'xray-core-v26.7.28'
$androidLibSourceRoot = Join-Path $projectRoot 'AndroidLibXrayLite'
$androidLibRoot = Join-Path $buildRoot 'AndroidLibXrayLite-v26.7.28'
$patchPath = Join-Path $projectRoot 'patches\xray-core-allow-insecure.patch'
$xrayCommit = '5ca6f4b7d4dc20a881d4330e498892697627ec0c'
$androidLibCommit = 'b21389865ed69ba01e81c1521965c27832a33cf9'
$goBin = Join-Path $buildRoot 'tools\go-bin'
$assetRoot = Join-Path $androidLibRoot 'assets'
$assetDownloadRoot = Join-Path $buildRoot 'asset-download'
$assetDownloadScript = Join-Path $assetDownloadRoot 'gen_assets.sh'
$gitBash = Join-Path $env:ProgramFiles 'Git\bin\bash.exe'
$bash = if (Test-Path $gitBash) { $gitBash } else { (Get-Command bash -ErrorAction Stop).Source }

New-Item -ItemType Directory -Force -Path $buildRoot, $goBin, (Split-Path -Parent $outputPath) | Out-Null

if (-not (Test-Path (Join-Path $xrayRoot '.git'))) {
    Invoke-Checked { git clone --no-checkout https://github.com/XTLS/Xray-core.git $xrayRoot } 'Cloning Xray-core'
    Invoke-Checked { git -C $xrayRoot checkout --detach $xrayCommit } 'Checking out Xray-core'
}

$head = (& git -C $xrayRoot rev-parse HEAD).Trim()
if ($LASTEXITCODE -ne 0 -or $head -ne $xrayCommit) {
    throw "Expected $xrayRoot to be at $xrayCommit, but found $head. Use a new -BuildRoot to preserve the existing directory."
}

& git -C $xrayRoot diff --quiet
if ($LASTEXITCODE -eq 0) {
    Invoke-Checked { git -C $xrayRoot apply --check $patchPath } 'Checking Xray patch'
    Invoke-Checked { git -C $xrayRoot apply $patchPath } 'Applying Xray patch'
} else {
    & git -C $xrayRoot apply --reverse --check $patchPath
    if ($LASTEXITCODE -ne 0) {
        throw "The existing Xray worktree has changes other than the required patch. Use a new -BuildRoot to preserve it."
    }
}

if (-not (Test-Path (Join-Path $androidLibRoot '.git'))) {
    Invoke-Checked { git clone --no-checkout $androidLibSourceRoot $androidLibRoot } 'Cloning AndroidLibXrayLite'
    Invoke-Checked { git -C $androidLibRoot checkout --detach $androidLibCommit } 'Checking out AndroidLibXrayLite'
}

$androidHead = (& git -C $androidLibRoot rev-parse HEAD).Trim()
if ($LASTEXITCODE -ne 0 -or $androidHead -ne $androidLibCommit) {
    throw "Expected $androidLibRoot to be at $androidLibCommit, but found $androidHead. Use a new -BuildRoot to preserve the existing directory."
}

# 让 gomobile 生成的临时模块也能关闭 workspace，同时固定使用补丁后的 Xray。
$androidXrayPath = '../xray-core-v26.7.28'
$replaceArg = "-replace=github.com/xtls/xray-core=$androidXrayPath"
$replaceCommand = "set `"GOWORK=off`"&& go -C `"$androidLibRoot`" mod edit `"$replaceArg`""
Invoke-Checked { cmd.exe /d /c $replaceCommand } 'Pinning local patched Xray module'

New-Item -ItemType Directory -Force -Path $assetDownloadRoot, (Join-Path $assetDownloadRoot 'data'), $assetRoot | Out-Null
$assetScriptText = [IO.File]::ReadAllText((Join-Path $androidLibRoot 'gen_assets.sh'))
$assetScriptText = $assetScriptText.Replace("`r`n", "`n").Replace("`r", "`n")
[IO.File]::WriteAllText($assetDownloadScript, $assetScriptText, [Text.UTF8Encoding]::new($false))

Push-Location $assetDownloadRoot
try {
    Invoke-Checked { & $bash './gen_assets.sh' 'download' } 'Downloading Xray geodata assets'
    Copy-Item -Path (Join-Path $assetDownloadRoot 'data\*.dat') -Destination $assetRoot -Force
} finally {
    Pop-Location
}

$xrayTestAssets = Join-Path $xrayRoot 'resources'
New-Item -ItemType Directory -Force -Path $xrayTestAssets | Out-Null
Copy-Item -LiteralPath (Join-Path $assetRoot 'geoip.dat') -Destination $xrayTestAssets -Force
Copy-Item -LiteralPath (Join-Path $assetRoot 'geosite.dat') -Destination $xrayTestAssets -Force

$previousGoWork = $env:GOWORK
$previousGoBin = $env:GOBIN
$previousPath = $env:Path
$env:GOBIN = $goBin
try {
    # Xray 自身的测试直接在固定源码模块中运行，不需要 workspace 合并。
    $xrayTestCommand = "set `"GOWORK=off`"&& go -C `"$xrayRoot`" test ./transport/internet/tls ./infra/conf"
    cmd.exe /d /c $xrayTestCommand
    if ($LASTEXITCODE -ne 0) {
        throw "Running Xray TLS tests failed with exit code $LASTEXITCODE."
    }

    Push-Location $androidLibRoot
    try {
        $gomobileInstallCommand = "set `"GOWORK=off`"&& go -C `"$androidLibRoot`" install golang.org/x/mobile/cmd/gomobile"
        Invoke-Checked { cmd.exe /d /c $gomobileInstallCommand } 'Installing pinned gomobile'
        $gomobile = Join-Path $goBin 'gomobile.exe'
        # gomobile 会在默认 GOPATH 的 pkg/gomobile 下查找 gobind，初始化前不能保留 GOBIN。
        Remove-Item Env:GOBIN -ErrorAction SilentlyContinue
        $goPath = (& go env GOPATH).Trim()
        $env:Path = "$(Join-Path $goPath 'bin');$env:Path"
        $gomobileInitCommand = "set `"GOWORK=off`"&& cd /d `"$androidLibRoot`"&& `"$gomobile`" init"
        Invoke-Checked { cmd.exe /d /c $gomobileInitCommand } 'Initializing gomobile'
        $gomobileBindCommand = "set `"GOWORK=off`"&& cd /d `"$androidLibRoot`"&& `"$gomobile`" bind -v -androidapi 24 -trimpath `"-ldflags=-s -w -buildid= -checklinkname=0`" -o `"$outputPath`" ./"
        Invoke-Checked { cmd.exe /d /c $gomobileBindCommand } 'Building libv2ray.aar'
    } finally {
        Pop-Location
    }
} finally {
    $env:GOWORK = $previousGoWork
    $env:GOBIN = $previousGoBin
    $env:Path = $previousPath
}

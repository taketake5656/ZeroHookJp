# ZeroHook 日本語版をビルドする
#   powershell -NoProfile -ExecutionPolicy Bypass -File .\tools\i18n\Build-Japanese.ps1 [-ScriptOnly] [-RequireRoslyn]
# 本家一式を out\ja\ にコピーし、コードパッチと辞書を当てて、本家の Build-ZeroHook.ps1 で out\ja\ZeroHook.exe を作る。
# 本家のファイルは書き換えない。
[CmdletBinding()]
param(
    [switch]$ScriptOnly,     # exe を作らず、out\ja\ZeroHook.ps1 までにする
    [switch]$RequireRoslyn   # 本家の Build-ZeroHook.ps1 にそのまま渡す
)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'ZeroHookI18n.psm1') -Force

$root = Get-ZhRepoRoot
$outDir = Join-Path $root 'out\ja'

# 1) 置換と検証（ファイルに書く前に全部済ませる）
$result = Invoke-ZhTranslation -Root $root
Write-ZhReport $result
if ($result.ErrorCount -gt 0) {
    Write-Host ''
    Write-Host 'エラーがあるためビルドを中止しました。' -ForegroundColor Red
    exit 1
}

# 2) out\ja\ を作り直す（前回の exe と .bak は残す。使用中の検出は本家のビルドスクリプトに任せる）
if (Test-Path -LiteralPath $outDir) {
    Get-ChildItem -LiteralPath $outDir -Force | Where-Object { $_.Name -notlike 'ZeroHook.exe*' } |
        Remove-Item -Recurse -Force
} else {
    New-Item -ItemType Directory -Path $outDir -Force | Out-Null
}
Copy-Item -LiteralPath (Join-Path $root 'Build-ZeroHook.ps1') -Destination $outDir
New-Item -ItemType Directory -Path (Join-Path $outDir 'launcher'), (Join-Path $outDir 'assets') -Force | Out-Null
Copy-Item -Path (Join-Path $root 'launcher\*') -Destination (Join-Path $outDir 'launcher') -Recurse
Copy-Item -LiteralPath (Join-Path $root 'assets\ZeroHook.ico') -Destination (Join-Path $outDir 'assets')

# 3) 置換後のファイルを書く。ps1 と、変更した C# は UTF-8（BOM 付き）
foreach ($f in (Get-ZhSourceFiles)) {
    $dest = Join-Path $outDir ($f -replace '/', '\')
    if ($f.EndsWith('.ps1') -or $result.Changed[$f]) {
        Write-ZhTextFile -Path $dest -Text $result.Texts[$f] -Bom
    }
}
$outScript = Join-Path $outDir 'ZeroHook.ps1'
Write-Host ''
Write-Host "スクリプト：$outScript"

if ($ScriptOnly) {
    Write-Host '-ScriptOnly のため、exe は作りません。'
    exit 0
}

# 4) 本家のビルドスクリプトを Windows PowerShell 5.1 で実行する
#    （pwsh から呼ぶと、参照する System.Management.Automation.dll が .NET Framework 用でなくなるため）
$winPs = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
$buildArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $outDir 'Build-ZeroHook.ps1'))
if ($RequireRoslyn) { $buildArgs += '-RequireRoslyn' }
Write-Host ''
& $winPs @buildArgs
if ($LASTEXITCODE -ne 0) {
    Write-Host "exe のビルドに失敗しました（終了コード $LASTEXITCODE）。" -ForegroundColor Red
    exit 1
}
$exe = Join-Path $outDir 'ZeroHook.exe'
Write-Host ''
Write-Host "完成：$exe" -ForegroundColor Green
exit 0

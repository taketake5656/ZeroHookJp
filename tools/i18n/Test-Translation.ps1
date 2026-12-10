# 辞書とコードパッチを検証する（ファイルは書き換えない）
#   powershell -NoProfile -ExecutionPolicy Bypass -File .\tools\i18n\Test-Translation.ps1
# エラーがあれば終了コード 1
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'ZeroHookI18n.psm1') -Force

$result = Invoke-ZhTranslation
Write-ZhReport $result
if ($result.ErrorCount -gt 0) { exit 1 }
exit 0

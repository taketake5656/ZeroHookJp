# 画面に出そうな文字列の候補を抽出して i18n\candidates.csv を作る（本家を取り込んだ後に必ず実行）
#   powershell -NoProfile -ExecutionPolicy Bypass -File .\tools\i18n\Extract-Strings.ps1
# 列：file, scope, kind（xaml / assign / arg / log / cs）, line（参考）, count, cmp（比較にも使われている）, override（XAML の値をコードが上書きする）, en, status（new / done / todo / skip）, id
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'ZeroHookI18n.psm1') -Force

$root = Get-ZhRepoRoot
$rows = Get-ZhCandidates -Root $root
$out = Join-Path $root 'i18n\candidates.csv'
$rows | Sort-Object file, line | Export-Csv -LiteralPath $out -NoTypeInformation -Encoding UTF8

Write-Host "候補 $($rows.Count) 件 → $out"
$rows | Group-Object kind | Sort-Object Name | ForEach-Object { Write-Host ("  {0,-7} {1} 件" -f $_.Name, $_.Count) }
$rows | Group-Object status | Sort-Object Name | ForEach-Object { Write-Host ("  status={0,-5} {1} 件" -f $_.Name, $_.Count) }
$cmp = @($rows | Where-Object { $_.cmp })
if ($cmp.Count -gt 0) { Write-Host "  比較にも使われている候補（cmp）：$($cmp.Count) 件。訳す前に使われ方を確認する" -ForegroundColor Yellow }
$ov = @($rows | Where-Object { $_.override })
if ($ov.Count -gt 0) { Write-Host "  コードが上書きする XAML（override）：$($ov.Count) 件。コード側の文字列も訳す" -ForegroundColor Yellow }

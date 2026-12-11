# ZeroHook 日本語化：共通処理（AST 解析、置換、検証）
# 仕様は docs/ja/DESIGN.md の 4〜6 章。Windows PowerShell 5.1 で動くように書く。

Set-StrictMode -Version 2.0

$Script:XamlNs = 'schemas.microsoft.com/winfx/2006/xaml/presentation'
$Script:XamlAttrRx = [regex]'(?<=\s)(Text|Content|ToolTip|Title|Header)="([^"]*)"'
$Script:PsVarRx = [regex]'\G\$(?:[A-Za-z_]\w*:)?[A-Za-z_]\w*|\G\$[_?$]'
$Script:FormatRx = [regex]'\G\{\d+(?:,\s*-?\d+)?(?::[^}]*)?\}'
$Script:EntityRx = [regex]'\G&(#x?[0-9A-Fa-f]+|[A-Za-z]+);'
$Script:LongVowelWords = @('ユーザー','フォルダー','ドライバー','ブラウザー','コントローラー','レイヤー','フィルター','パラメーター','カテゴリー','メモリー','ブロッカー','スキャナー','プロテクター','クリーナー','ランチャー','モニター','アダプター')
$Script:SourceFiles = @('ZeroHook.ps1', 'launcher/ZeroHookLauncher.cs', 'launcher/ZeroHookNative.cs')
$Script:Sep = [string][char]1

# ---------------------------------------------------------------- 基本

function Get-ZhRepoRoot {
    return (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..')).Path
}

function Get-ZhSourceFiles { return $Script:SourceFiles }

function Get-ZhProp {
    param($Object, [string]$Name, $Default = $null)
    if ($null -eq $Object) { return $Default }
    $p = $Object.PSObject.Properties[$Name]
    if ($null -eq $p -or $null -eq $p.Value) { return $Default }
    return $p.Value
}

function Read-ZhTextFile {
    param([Parameter(Mandatory = $true)][string]$Path)
    $bytes = [System.IO.File]::ReadAllBytes($Path)
    $hasBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
    $skip = 0
    if ($hasBom) { $skip = 3 }
    $enc = New-Object System.Text.UTF8Encoding($false, $true)
    return [pscustomobject]@{ Text = $enc.GetString($bytes, $skip, $bytes.Length - $skip); HasBom = $hasBom }
}

function Write-ZhTextFile {
    param([Parameter(Mandatory = $true)][string]$Path, [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Text, [switch]$Bom)
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    [System.IO.File]::WriteAllText($Path, $Text, (New-Object System.Text.UTF8Encoding([bool]$Bom)))
}

function Read-ZhJson {
    param([Parameter(Mandatory = $true)][string]$Path)
    return ((Read-ZhTextFile $Path).Text | ConvertFrom-Json)
}

function New-ZhIssue {
    param([string]$Level, [string]$Code, [string]$Id, [string]$Message)
    return [pscustomobject]@{ Level = $Level; Code = $Code; Id = $Id; Message = $Message }
}

function Get-ZhLineStarts {
    param([string]$Text)
    $starts = New-Object System.Collections.Generic.List[int]
    $starts.Add(0)
    $i = $Text.IndexOf([char]10)
    while ($i -ge 0) { $starts.Add($i + 1); $i = $Text.IndexOf([char]10, $i + 1) }
    return ,($starts.ToArray())
}

function Get-ZhLineNumber {
    param([int[]]$LineStarts, [int]$Offset)
    $idx = [Array]::BinarySearch($LineStarts, $Offset)
    if ($idx -ge 0) { return $idx + 1 }
    return (-bnot $idx)
}

function Get-ZhOccurrenceCount {
    param([string]$Text, [string]$Find)
    if (-not $Find) { return 0 }
    $n = 0
    $i = $Text.IndexOf($Find, 0, [StringComparison]::Ordinal)
    while ($i -ge 0) { $n++; $i = $Text.IndexOf($Find, $i + $Find.Length, [StringComparison]::Ordinal) }
    return $n
}

# ---------------------------------------------------------------- PowerShell の文字列リテラル

function Get-ZhEnclosingFunction {
    param($Ast)
    $p = $Ast.Parent
    while ($null -ne $p) {
        if ($p -is [System.Management.Automation.Language.FunctionDefinitionAst]) { return $p.Name }
        $p = $p.Parent
    }
    return $null
}

function Test-ZhIsMainXamlAssignment {
    param($Ast)
    $p = $Ast.Parent
    if ($p -is [System.Management.Automation.Language.CommandExpressionAst]) { $p = $p.Parent }
    if ($p -is [System.Management.Automation.Language.AssignmentStatementAst]) {
        return ($p.Left.Extent.Text -match '\$Xaml$')
    }
    return $false
}

# ZeroHook.ps1 などを解析し、置換の対象になりうる文字列の一覧を返す
#   Kind = string（ダブルクォートの通常の文字列）/ xaml（XAML ヒアストリング内の属性値）
#   Content はソース上の中身（エスケープもそのまま）。Start/Length はファイル内の位置
function Get-ZhPsLiterals {
    param([Parameter(Mandatory = $true)][string]$Text)
    $tokens = $null
    $parseErrors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseInput($Text, [ref]$tokens, [ref]$parseErrors)
    $lineStarts = Get-ZhLineStarts $Text
    $nodes = $ast.FindAll({
            param($n)
            ($n -is [System.Management.Automation.Language.StringConstantExpressionAst]) -or
            ($n -is [System.Management.Automation.Language.ExpandableStringExpressionAst])
        }, $true)
    $list = New-Object System.Collections.Generic.List[object]
    $docs = New-Object System.Collections.Generic.List[object]
    $xamlCount = @{}
    foreach ($n in $nodes) {
        $type = [string]$n.StringConstantType
        $ext = $n.Extent
        $func = Get-ZhEnclosingFunction $n
        if ($type -eq 'DoubleQuoted') {
            $raw = $ext.Text
            if ($raw.Length -lt 2) { continue }
            $scope = 'top'
            if ($func) { $scope = "func:$func" }
            $list.Add([pscustomobject]@{
                    Kind = 'string'; Scope = $scope; Attr = $null
                    Start = $ext.StartOffset + 1; Length = $raw.Length - 2
                    Content = $raw.Substring(1, $raw.Length - 2)
                    Line = $ext.StartLineNumber; Ast = $n
                })
        } elseif ($type -eq 'DoubleQuotedHereString') {
            $raw = $ext.Text
            if ($raw.IndexOf($Script:XamlNs, [StringComparison]::Ordinal) -lt 0) { continue }
            $key = '(top)'
            if ($func) { $key = $func }
            if ($xamlCount.ContainsKey($key)) { $xamlCount[$key]++ } else { $xamlCount[$key] = 1 }
            $num = $xamlCount[$key]
            if (-not $func -and (Test-ZhIsMainXamlAssignment $n)) {
                $scope = 'xaml:Main'
            } else {
                $name = $key
                if (-not $func) { $name = 'top' }
                $scope = "xaml:$name"
                if ($num -gt 1) { $scope = "xaml:$name#$num" }
            }
            $docs.Add([pscustomobject]@{ Scope = $scope; Line = $ext.StartLineNumber; Ast = $n })
            foreach ($m in $Script:XamlAttrRx.Matches($raw)) {
                $g = $m.Groups[2]
                # この属性を持つ要素の x:Name（コードで上書きされるかどうかの判定に使う）
                $tagStart = $raw.LastIndexOf('<', $m.Index)
                $tagEnd = $raw.IndexOf('>', $m.Index)
                $elName = ''
                if ($tagStart -ge 0 -and $tagEnd -gt $tagStart) {
                    $nm = [regex]::Match($raw.Substring($tagStart, $tagEnd - $tagStart), 'x:Name="(\w+)"')
                    if ($nm.Success) { $elName = $nm.Groups[1].Value }
                }
                $start = $ext.StartOffset + $g.Index
                $list.Add([pscustomobject]@{
                        Kind = 'xaml'; Scope = $scope; Attr = $m.Groups[1].Value; Element = $elName
                        Start = $start; Length = $g.Length; Content = $g.Value
                        Line = (Get-ZhLineNumber $lineStarts $start); Ast = $null
                    })
            }
        }
    }
    return [pscustomobject]@{ Ast = $ast; ParseErrors = $parseErrors; Literals = $list; XamlDocs = $docs }
}

# ---------------------------------------------------------------- C# の文字列リテラル

function Get-ZhCsLiterals {
    param([Parameter(Mandatory = $true)][string]$Text)
    $list = New-Object System.Collections.Generic.List[object]
    $stack = New-Object System.Collections.Generic.List[string]
    $lineStarts = Get-ZhLineStarts $Text
    $pending = $null
    $expectName = $false
    $len = $Text.Length
    $i = 0
    while ($i -lt $len) {
        $c = $Text[$i]
        $n1 = [char]0
        if ($i + 1 -lt $len) { $n1 = $Text[$i + 1] }
        if ($c -eq [char]'/' -and $n1 -eq [char]'/') {
            $j = $Text.IndexOf([char]10, $i); if ($j -lt 0) { $j = $len }; $i = $j; continue
        }
        if ($c -eq [char]'/' -and $n1 -eq [char]'*') {
            $j = $Text.IndexOf('*/', $i + 2, [StringComparison]::Ordinal); if ($j -lt 0) { $j = $len - 2 }; $i = $j + 2; continue
        }
        if ($c -eq [char]"'") {
            $i++
            while ($i -lt $len -and $Text[$i] -ne [char]"'") { if ($Text[$i] -eq [char]'\') { $i++ }; $i++ }
            $i++; continue
        }
        if ($c -eq [char]'"' -or (($c -eq [char]'@' -or $c -eq [char]'$') -and ($n1 -eq [char]'"' -or (($n1 -eq [char]'@' -or $n1 -eq [char]'$') -and $i + 2 -lt $len -and $Text[$i + 2] -eq [char]'"')))) {
            $q = $Text.IndexOf([char]'"', $i)
            $prefix = $Text.Substring($i, $q - $i)
            $verbatim = $prefix.Contains('@')
            $interp = $prefix.Contains('$')
            $s = $q + 1
            $k = $s
            while ($k -lt $len) {
                $ch = $Text[$k]
                if ($verbatim) {
                    if ($ch -eq [char]'"') { if ($k + 1 -lt $len -and $Text[$k + 1] -eq [char]'"') { $k += 2; continue }; break }
                } else {
                    if ($ch -eq [char]'\') { $k += 2; continue }
                    if ($ch -eq [char]'"') { break }
                }
                $k++
            }
            if (-not $verbatim -and -not $interp) {
                $cls = ''
                for ($x = $stack.Count - 1; $x -ge 0; $x--) { if ($stack[$x]) { $cls = $stack[$x]; break } }
                $list.Add([pscustomobject]@{
                        Kind = 'cs'; Scope = "cs:$cls"; Attr = $null
                        Start = $s; Length = $k - $s; Content = $Text.Substring($s, $k - $s)
                        Line = (Get-ZhLineNumber $lineStarts $s); Ast = $null
                    })
            }
            $i = $k + 1; continue
        }
        if ([char]::IsLetter($c) -or $c -eq [char]'_') {
            $j = $i
            while ($j -lt $len -and ([char]::IsLetterOrDigit($Text[$j]) -or $Text[$j] -eq [char]'_')) { $j++ }
            $word = $Text.Substring($i, $j - $i)
            if ($expectName) { $pending = $word; $expectName = $false }
            elseif ($word -ceq 'class' -or $word -ceq 'struct') { $expectName = $true }
            $i = $j; continue
        }
        if ($c -eq [char]'{') { $stack.Add([string]$pending); $pending = $null }
        elseif ($c -eq [char]'}') { if ($stack.Count -gt 0) { $stack.RemoveAt($stack.Count - 1) } }
        elseif ($c -eq [char]';') { $pending = $null; $expectName = $false }
        $i++
    }
    return [pscustomobject]@{ Literals = $list }
}

# ---------------------------------------------------------------- 訳文の検査

function Get-ZhBalancedEnd {
    param([string]$s, [int]$Open)
    $depth = 0
    $q = [char]0
    for ($k = $Open; $k -lt $s.Length; $k++) {
        $ch = $s[$k]
        if ($q -ne [char]0) { if ($ch -eq $q) { $q = [char]0 }; continue }
        if ($ch -eq [char]'"' -or $ch -eq [char]"'") { $q = $ch; continue }
        if ($ch -eq [char]'(') { $depth++ }
        elseif ($ch -eq [char]')') { $depth--; if ($depth -eq 0) { return $k } }
    }
    return -1
}

# 訳文で保たなければならないトークン（プレースホルダ）を取り出す
#   Tokens：$変数、$(...)、${...}、{0}、`n などのエスケープ、&#x...; など
#   Named ：&amp; などの名前付き実体参照（警告のみ）
# 英語の複数形の語尾だけを付けるトークン：$(if (...) { 's' })、$(if (...) { 'es' } else { '' }) など
$Script:PluralRx = '(?i)^\$\(if \([^{}]*\) \{\s*[''"]e?s[''"]\s*\}(\s*else\s*\{\s*(''''|"")\s*\})?\)$'
function Get-ZhPlaceholders {
    param([string]$s, [string]$Kind)
    $tokens = New-Object System.Collections.Generic.List[string]
    $named = New-Object System.Collections.Generic.List[string]
    $i = 0
    while ($i -lt $s.Length) {
        $ch = $s[$i]
        if ($Kind -eq 'cs') {
            if ($ch -eq [char]'\' -and $i + 1 -lt $s.Length) {
                $nx = [string]$s[$i + 1]
                if ('nrt0'.Contains($nx)) { $tokens.Add('\' + $nx) }
                $i += 2; continue
            }
        } else {
            if ($ch -eq [char]'`' -and $i + 1 -lt $s.Length) {
                $nx = [string]$s[$i + 1]
                if ('nrt0'.Contains($nx)) { $tokens.Add('`' + $nx) }
                $i += 2; continue
            }
            if ($ch -eq [char]'$' -and $i + 1 -lt $s.Length) {
                $nx = $s[$i + 1]
                if ($nx -eq [char]'(') {
                    $e = Get-ZhBalancedEnd $s ($i + 1)
                    if ($e -lt 0) { $e = $s.Length - 1 }
                    $tokens.Add($s.Substring($i, $e - $i + 1)); $i = $e + 1; continue
                }
                if ($nx -eq [char]'{') {
                    $e = $s.IndexOf([char]'}', $i)
                    if ($e -lt 0) { $e = $s.Length - 1 }
                    $tokens.Add($s.Substring($i, $e - $i + 1)); $i = $e + 1; continue
                }
                $m = $Script:PsVarRx.Match($s, $i)
                if ($m.Success -and $m.Index -eq $i) { $tokens.Add($m.Value); $i += $m.Length; continue }
            }
        }
        if ($ch -eq [char]'{') {
            $m = $Script:FormatRx.Match($s, $i)
            if ($m.Success -and $m.Index -eq $i) { $tokens.Add($m.Value); $i += $m.Length; continue }
        }
        if ($Kind -eq 'xaml' -and $ch -eq [char]'&') {
            $m = $Script:EntityRx.Match($s, $i)
            if ($m.Success -and $m.Index -eq $i) {
                if ($m.Groups[1].Value.StartsWith('#')) { $tokens.Add($m.Value) } else { $named.Add($m.Value) }
                $i += $m.Length; continue
            }
        }
        $i++
    }
    return [pscustomobject]@{ Tokens = $tokens.ToArray(); Named = $named.ToArray() }
}

function Get-ZhSortedJoin {
    param([string[]]$Items)
    if ($null -eq $Items -or $Items.Count -eq 0) { return '' }
    $a = [string[]]$Items.Clone()
    [Array]::Sort($a, [StringComparer]::Ordinal)
    return ($a -join $Script:Sep)
}

# 訳文のエスケープの誤りを返す（なければ空）
function Test-ZhEscaping {
    param([string]$s, [string]$Kind)
    $problems = New-Object System.Collections.Generic.List[string]
    if ($s -match "[\r\n]") { $problems.Add('改行がそのまま入っている（`n や &#10; を使う）') }
    $quotes = @([char]'"', [char]0x201C, [char]0x201D, [char]0x201E)
    switch ($Kind) {
        'string' {
            $i = 0
            while ($i -lt $s.Length) {
                $ch = $s[$i]
                if ($ch -eq [char]'`') { $i += 2; continue }
                # $(...) の中は引用符を使える。中身が原文と同じことはプレースホルダの検査で確かめる
                if ($ch -eq [char]'$' -and $i + 1 -lt $s.Length -and $s[$i + 1] -eq [char]'(') {
                    $e = Get-ZhBalancedEnd $s ($i + 1)
                    if ($e -gt $i) { $i = $e + 1; continue }
                }
                if ($quotes -contains $ch) {
                    if ($i + 1 -lt $s.Length -and ($quotes -contains $s[$i + 1])) { $i += 2; continue }
                    $problems.Add('エスケープしていない " がある（`" と書く。“ ” も PowerShell では引用符になる）'); break
                }
                $i++
            }
        }
        'xaml' {
            if ($s.Contains('"')) { $problems.Add('XAML 属性に " がある（&quot; と書く）') }
            if ($s.Contains('<')) { $problems.Add('XAML 属性に < がある（&lt; と書く）') }
            if ([regex]::IsMatch($s, '&(?!(#x?[0-9A-Fa-f]+|[A-Za-z]+);)')) { $problems.Add('XAML 属性に裸の & がある（&amp; と書く）') }
        }
        'cs' {
            $i = 0
            while ($i -lt $s.Length) {
                if ($s[$i] -eq [char]'\') { $i += 2; continue }
                if ($s[$i] -eq [char]'"') { $problems.Add('エスケープしていない " がある（\" と書く）'); break }
                $i++
            }
        }
    }
    return ,($problems.ToArray())
}

function Get-ZhLongVowelHits {
    param([string]$s)
    return @($Script:LongVowelWords | Where-Object { $s.Contains($_) })
}

# ---------------------------------------------------------------- 置換

function Invoke-ZhCodePatches {
    param([hashtable]$Texts, [object[]]$Patches, $Issues)
    $applied = New-Object System.Collections.Generic.List[object]
    $ids = @{}
    foreach ($p in $Patches) {
        $id = [string](Get-ZhProp $p 'id' '(id なし)')
        $file = [string](Get-ZhProp $p 'file' '')
        $find = [string](Get-ZhProp $p 'find' '')
        $replace = [string](Get-ZhProp $p 'replace' '')
        $expect = [int](Get-ZhProp $p 'count' 1)
        if ($ids.ContainsKey($id)) { $Issues.Add((New-ZhIssue 'error' 'patch.dup' $id 'パッチの id が重複している')) }
        $ids[$id] = $true
        if (-not $Texts.ContainsKey($file)) { $Issues.Add((New-ZhIssue 'error' 'patch.file' $id "対象外のファイル：$file")); continue }
        if (-not $find) { $Issues.Add((New-ZhIssue 'error' 'patch.find' $id 'find が空')); continue }
        $n = Get-ZhOccurrenceCount $Texts[$file] $find
        if ($n -ne $expect) {
            $Issues.Add((New-ZhIssue 'error' 'patch.count' $id "find の一致が $n 件（期待は $expect 件）。本家が変わった可能性がある"))
            continue
        }
        $Texts[$file] = $Texts[$file].Replace($find, $replace)
        $applied.Add([pscustomobject]@{ Id = $id; File = $file; Count = $n })
    }
    return ,($applied.ToArray())
}

function Get-ZhEntryKey {
    param($Entry)
    return ([string](Get-ZhProp $Entry 'file' '')) + $Script:Sep + ([string](Get-ZhProp $Entry 'scope' '')) + $Script:Sep + ([string](Get-ZhProp $Entry 'en' ''))
}

# 1 ファイル分の辞書置換。Literals は Get-ZhPsLiterals / Get-ZhCsLiterals の結果
function Invoke-ZhDictionary {
    param([string]$Text, $Literals, [object[]]$Entries, $Issues)
    $byContent = New-Object 'System.Collections.Generic.Dictionary[string,System.Collections.Generic.List[object]]' ([StringComparer]::Ordinal)
    foreach ($l in $Literals) {
        $bucket = $null
        if (-not $byContent.TryGetValue($l.Content, [ref]$bucket)) {
            $bucket = New-Object System.Collections.Generic.List[object]
            $byContent.Add($l.Content, $bucket)
        }
        $bucket.Add($l)
    }
    $repls = New-Object System.Collections.Generic.List[object]
    $results = New-Object System.Collections.Generic.List[object]
    foreach ($e in $Entries) {
        $id = [string](Get-ZhProp $e 'id' '')
        $scope = [string](Get-ZhProp $e 'scope' '')
        $en = [string](Get-ZhProp $e 'en' '')
        $ja = [string](Get-ZhProp $e 'ja' '')
        $status = [string](Get-ZhProp $e 'status' '')
        $expect = [int](Get-ZhProp $e 'count' 1)
        $hits = @()
        $bucket = $null
        if ($byContent.TryGetValue($en, [ref]$bucket)) {
            $hits = @($bucket | Where-Object { $scope -eq 'global' -or $_.Scope -eq $scope })
        }
        $n = $hits.Count
        $results.Add([pscustomobject]@{ Id = $id; Status = $status; Matched = $n; Expected = $expect })
        if ($status -eq 'done') {
            if ($n -eq 0) { $Issues.Add((New-ZhIssue 'error' 'unused' $id "使われていない訳（scope=$scope に一致する文字列がない）")); continue }
            if ($n -ne $expect) { $Issues.Add((New-ZhIssue 'error' 'count' $id "一致が $n 件（count は $expect）")); continue }
            if (-not $ja) { $Issues.Add((New-ZhIssue 'error' 'ja.empty' $id 'status=done なのに ja が空')); continue }
            $kinds = @($hits | ForEach-Object { $_.Kind } | Select-Object -Unique)
            $bad = $false
            foreach ($kind in $kinds) {
                $pe = Get-ZhPlaceholders $en $kind
                $pj = Get-ZhPlaceholders $ja $kind
                # 英語の複数形の s / es を付けるだけのトークンは、日本語では使わない（GLOSSARY.md 2.3）
                $need = [string[]]@($pe.Tokens | Where-Object { $_ -cnotmatch $Script:PluralRx })
                if ((Get-ZhSortedJoin $need) -cne (Get-ZhSortedJoin $pj.Tokens)) {
                    $Issues.Add((New-ZhIssue 'error' 'placeholder' $id ("プレースホルダが違う。en: [" + ($pe.Tokens -join ', ') + "] / ja: [" + ($pj.Tokens -join ', ') + "]")))
                    $bad = $true
                }
                # &amp; を「と」「・」に書き換えて減らすのは認める（GLOSSARY.md 2.2）。増えたり別のものになったときだけ警告
                $rest = New-Object System.Collections.Generic.List[string]
                foreach ($x in $pe.Named) { $rest.Add($x) }
                $extra = @($pj.Named | Where-Object { -not $rest.Remove($_) })
                if ($extra.Count -gt 0) {
                    $Issues.Add((New-ZhIssue 'warning' 'entity' $id ("実体参照の数が違う（&amp; を「と」に書き換えた場合などは問題ない）。en: [" + ($pe.Named -join ', ') + "] / ja: [" + ($pj.Named -join ', ') + "]")))
                }
                foreach ($prob in (Test-ZhEscaping $ja $kind)) { $Issues.Add((New-ZhIssue 'error' 'escape' $id $prob)); $bad = $true }
            }
            foreach ($w in (Get-ZhLongVowelHits $ja)) { $Issues.Add((New-ZhIssue 'warning' 'longvowel' $id "長音付きの語：$w（GLOSSARY.md 2.1）")) }
            if ($bad) { continue }
            foreach ($h in $hits) { $repls.Add([pscustomobject]@{ Start = $h.Start; Length = $h.Length; Text = $ja; Id = $id }) }
        } elseif ($status -eq 'todo' -or $status -eq 'skip') {
            if ($n -eq 0) { $Issues.Add((New-ZhIssue 'warning' 'stale' $id "($status) 一致する文字列がない。本家で変わった可能性がある")) }
            elseif ($n -ne $expect) { $Issues.Add((New-ZhIssue 'warning' 'count' $id "($status) 一致が $n 件（count は $expect）")) }
        } else {
            $Issues.Add((New-ZhIssue 'error' 'status' $id "status が不正：$status"))
        }
    }
    $sorted = @($repls | Sort-Object Start)
    $sb = New-Object System.Text.StringBuilder ($Text.Length + 4096)
    $pos = 0
    foreach ($r in $sorted) {
        if ($r.Start -lt $pos) { $Issues.Add((New-ZhIssue 'error' 'overlap' $r.Id '別の訳と置換範囲が重なっている（$(...) の中と外を両方訳した可能性）')); continue }
        [void]$sb.Append($Text, $pos, $r.Start - $pos)
        [void]$sb.Append($r.Text)
        $pos = $r.Start + $r.Length
    }
    [void]$sb.Append($Text, $pos, $Text.Length - $pos)
    return [pscustomobject]@{ Text = $sb.ToString(); Replaced = $sorted.Count; Results = $results.ToArray() }
}

# ---------------------------------------------------------------- XAML の検査

function ConvertTo-ZhNeutralXaml {
    param([string]$s)
    $sb = New-Object System.Text.StringBuilder ($s.Length)
    $i = 0
    while ($i -lt $s.Length) {
        $ch = $s[$i]
        if ($ch -eq [char]'$' -and $i + 1 -lt $s.Length) {
            $nx = $s[$i + 1]
            if ($nx -eq [char]'(') {
                $e = Get-ZhBalancedEnd $s ($i + 1)
                if ($e -ge 0) { [void]$sb.Append('0'); $i = $e + 1; continue }
            } elseif ($nx -eq [char]'{') {
                $e = $s.IndexOf([char]'}', $i)
                if ($e -ge 0) { [void]$sb.Append('0'); $i = $e + 1; continue }
            } else {
                $m = $Script:PsVarRx.Match($s, $i)
                if ($m.Success -and $m.Index -eq $i) { [void]$sb.Append('0'); $i += $m.Length; continue }
            }
        }
        [void]$sb.Append($ch)
        $i++
    }
    return $sb.ToString()
}

function Test-ZhXamlDoc {
    param($Doc)
    try {
        $x = New-Object System.Xml.XmlDocument
        $x.LoadXml((ConvertTo-ZhNeutralXaml ([string]$Doc.Ast.Value)))
        return $null
    } catch {
        return $_.Exception.Message
    }
}

# ---------------------------------------------------------------- 候補の抽出

$Script:ArgCommands = @('Step-BugReportProgress', 'Show-ZeroHookMessage', 'New-UiText', 'New-UiPill', 'Add-UiCard',
    'New-GuideStatePill', 'New-GuideLine', 'Add-GuideCard', 'Add-GuideTerms', 'Add-GuideIntro', 'Set-UiProgressWaiting')
$Script:LogCommands = @('Add-Log', 'Add-HookLog')
$Script:ExcludedFunctions = @('Get-PatchNotes', 'Get-BugReportText', 'Export-SystemScanForGS')
$Script:WordRx = [regex]'[A-Za-z].*[A-Za-z]'

# 文字列がどこで使われているか：arg / log / assign / $null（候補でない）
function Get-ZhStringRole {
    param($Ast)
    $p = $Ast.Parent
    while ($null -ne $p) {
        if ($p -is [System.Management.Automation.Language.CommandAst]) {
            $name = $p.GetCommandName()
            if ($Script:ArgCommands -contains $name) { return 'arg' }
            if ($Script:LogCommands -contains $name) { return 'log' }
            return $null
        }
        if ($p -is [System.Management.Automation.Language.AssignmentStatementAst]) {
            if ($p.Left.Extent.Text -match '\.(Text|Content|ToolTip|Header|Title)$') { return 'assign' }
            return $null
        }
        if ($p -is [System.Management.Automation.Language.FunctionDefinitionAst]) { return $null }
        $p = $p.Parent
    }
    return $null
}

# 比較（-eq、-match、-in、switch など）に使われている文字列の中身の集合
function Get-ZhComparedStrings {
    param($Ast)
    $set = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    $isStr = {
        param($x)
        ($x -is [System.Management.Automation.Language.StringConstantExpressionAst]) -or
        ($x -is [System.Management.Automation.Language.ExpandableStringExpressionAst])
    }
    $cmpRx = '^(I|C)?(eq|ne|match|notmatch|like|notlike|in|notin|contains|notcontains)$'
    foreach ($b in $Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.BinaryExpressionAst] }, $true)) {
        if ([string]$b.Operator -notmatch $cmpRx) { continue }
        foreach ($side in @($b.Left, $b.Right)) {
            if (& $isStr $side) { [void]$set.Add([string]$side.Value) }
            elseif ($side -is [System.Management.Automation.Language.ArrayLiteralAst]) {
                foreach ($el in $side.Elements) { if (& $isStr $el) { [void]$set.Add([string]$el.Value) } }
            }
        }
    }
    foreach ($sw in $Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.SwitchStatementAst] }, $true)) {
        foreach ($cl in $sw.Clauses) { if (& $isStr $cl.Item1) { [void]$set.Add([string]$cl.Item1.Value) } }
    }
    return ,$set
}

# 画面に出そうな文字列の候補を返す（scope と en でまとめる）
function Get-ZhCandidates {
    param([string]$Root = (Get-ZhRepoRoot), [string]$DictionaryPath)
    if (-not $DictionaryPath) { $DictionaryPath = Join-Path $Root 'i18n\ja.json' }
    $entries = @(Get-ZhProp (Read-ZhJson $DictionaryPath) 'entries' @())
    $byKey = @{}
    foreach ($e in $entries) {
        $k = Get-ZhEntryKey $e
        if (-not $byKey.ContainsKey($k)) { $byKey[$k] = $e }
    }

    $rows = New-Object System.Collections.Generic.List[object]
    $index = @{}
    $addRow = {
        param($file, $lit, $kind, $cmp, $over = $false)
        $key = $file + $Script:Sep + $lit.Scope + $Script:Sep + $lit.Content
        if ($index.ContainsKey($key)) { $index[$key].count++; return }
        $status = 'new'; $id = ''
        $e = $null
        foreach ($k in @($key, ($file + $Script:Sep + 'global' + $Script:Sep + $lit.Content))) {
            if ($byKey.ContainsKey($k)) { $e = $byKey[$k]; break }
        }
        if ($e) { $status = [string](Get-ZhProp $e 'status' ''); $id = [string](Get-ZhProp $e 'id' '') }
        $row = [pscustomobject]@{
            file = $file; scope = $lit.Scope; kind = $kind; line = $lit.Line; count = 1
            cmp = $(if ($cmp) { 'cmp' } else { '' }); override = $(if ($over) { 'override' } else { '' }); en = $lit.Content; status = $status; id = $id
        }
        $index[$key] = $row
        $rows.Add($row)
    }

    $text = (Read-ZhTextFile (Join-Path $Root 'ZeroHook.ps1')).Text
    $parsed = Get-ZhPsLiterals $text
    $cmpSet = Get-ZhComparedStrings $parsed.Ast
    # コードで「$名前.Content = ...」や「FindName("名前").Text = ...」のように代入している要素と属性
    $overridden = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    $ovRx = [regex]'(?:\$(?:Script:)?(\w+)|FindName\("(\w+)"\))\.(Text|Content|ToolTip|Title|Header)\s*=(?!=)'
    foreach ($m in $ovRx.Matches($text)) {
        $nm = $m.Groups[1].Value
        if (-not $nm) { $nm = $m.Groups[2].Value }
        [void]$overridden.Add($nm + '.' + $m.Groups[3].Value)
    }
    foreach ($lit in $parsed.Literals) {
        if (-not $Script:WordRx.IsMatch($lit.Content)) { continue }
        if ($lit.Kind -eq 'xaml') {
            if ($lit.Content.StartsWith('{')) { continue }
            $ov = ($lit.Element -and $overridden.Contains($lit.Element + '.' + $lit.Attr))
            & $addRow 'ZeroHook.ps1' $lit 'xaml' $false $ov
            continue
        }
        if ($lit.Scope -like 'func:*' -and $Script:ExcludedFunctions -contains $lit.Scope.Substring(5)) { continue }
        $role = Get-ZhStringRole $lit.Ast
        if (-not $role) { continue }
        & $addRow 'ZeroHook.ps1' $lit $role ($cmpSet.Contains([string]$lit.Ast.Value))
    }

    $csFile = 'launcher/ZeroHookLauncher.cs'
    $cs = Get-ZhCsLiterals (Read-ZhTextFile (Join-Path $Root $csFile)).Text
    foreach ($lit in $cs.Literals) {
        if ($lit.Scope -ne 'cs:LauncherSplash') { continue }
        if (-not $Script:WordRx.IsMatch($lit.Content)) { continue }
        & $addRow $csFile $lit 'cs' $false
    }
    return ,($rows.ToArray())
}

# ---------------------------------------------------------------- 全体

# 本家のファイルを読み、コードパッチと辞書を当てて、結果と検査結果を返す（ファイルには書かない）
function Invoke-ZhTranslation {
    param(
        [string]$Root = (Get-ZhRepoRoot),
        [string]$DictionaryPath,
        [string]$PatchPath
    )
    if (-not $DictionaryPath) { $DictionaryPath = Join-Path $Root 'i18n\ja.json' }
    if (-not $PatchPath) { $PatchPath = Join-Path $Root 'i18n\ja.code-patches.json' }
    $issues = New-Object System.Collections.Generic.List[object]

    $dict = Read-ZhJson $DictionaryPath
    $entries = @(Get-ZhProp $dict 'entries' @())
    $patches = @(Get-ZhProp (Read-ZhJson $PatchPath) 'patches' @())

    $texts = @{}
    $original = @{}
    foreach ($f in $Script:SourceFiles) {
        $t = (Read-ZhTextFile (Join-Path $Root $f)).Text
        $texts[$f] = $t
        $original[$f] = $t
    }

    # 辞書の形式
    $keys = New-Object System.Collections.Hashtable ([StringComparer]::Ordinal)
    $idSeen = @{}
    $usable = New-Object System.Collections.Generic.List[object]
    foreach ($e in $entries) {
        $id = [string](Get-ZhProp $e 'id' '')
        foreach ($req in @('id', 'file', 'scope', 'en', 'status')) {
            if (-not [string](Get-ZhProp $e $req '')) { $issues.Add((New-ZhIssue 'error' 'field' $id "$req がない")) }
        }
        if ($id) {
            if ($idSeen.ContainsKey($id)) { $issues.Add((New-ZhIssue 'error' 'id.dup' $id 'id が重複している')) }
            $idSeen[$id] = $true
        }
        $file = [string](Get-ZhProp $e 'file' '')
        if ($file -and -not ($Script:SourceFiles -contains $file)) { $issues.Add((New-ZhIssue 'error' 'file' $id "対象外のファイル：$file")) }
        $k = Get-ZhEntryKey $e
        if ($keys.ContainsKey($k)) {
            # 重複したほうは置換に使わない（先に書かれたほうだけを使う）
            $issues.Add((New-ZhIssue 'error' 'dup' $id "同じ scope と en の組が $($keys[$k]) にもある"))
        } else {
            $keys[$k] = $id
            $usable.Add($e)
        }
    }

    # 本家のバージョン
    $appVersion = $null
    $mv = [regex]::Match($original['ZeroHook.ps1'], '\$AppVersion\s*=\s*"([^"]+)"')
    if ($mv.Success) { $appVersion = $mv.Groups[1].Value }
    $dictVersion = [string](Get-ZhProp (Get-ZhProp $dict 'upstream' $null) 'appVersion' '')
    if ($appVersion -and $dictVersion -and $appVersion -ne $dictVersion) {
        $issues.Add((New-ZhIssue 'warning' 'version' '' "辞書は v$dictVersion 用、本家は v$appVersion。取り込み後の確認が済んだら ja.json の upstream を更新する"))
    }

    # 1) コードパッチ
    $applied = Invoke-ZhCodePatches -Texts $texts -Patches $patches -Issues $issues

    # 2) 辞書
    $fileStats = New-Object System.Collections.Generic.List[object]
    $allResults = New-Object System.Collections.Generic.List[object]
    foreach ($f in $Script:SourceFiles) {
        $fileEntries = @($usable | Where-Object { [string](Get-ZhProp $_ 'file' '') -eq $f })
        if ($f.EndsWith('.ps1')) {
            $parsed = Get-ZhPsLiterals $texts[$f]
            if ($parsed.ParseErrors.Count -gt 0) {
                $issues.Add((New-ZhIssue 'error' 'syntax' '' "$f：コードパッチの後で構文エラー（$($parsed.ParseErrors[0].Message)）"))
            }
            $res = Invoke-ZhDictionary -Text $texts[$f] -Literals $parsed.Literals -Entries $fileEntries -Issues $issues
            $texts[$f] = $res.Text
            $literalCount = $parsed.Literals.Count
        } else {
            if ($fileEntries.Count -eq 0) {
                $fileStats.Add([pscustomobject]@{ File = $f; Literals = $null; Replaced = 0 })
                continue
            }
            $parsedCs = Get-ZhCsLiterals $texts[$f]
            $res = Invoke-ZhDictionary -Text $texts[$f] -Literals $parsedCs.Literals -Entries $fileEntries -Issues $issues
            $texts[$f] = $res.Text
            $literalCount = $parsedCs.Literals.Count
        }
        foreach ($r in $res.Results) { $allResults.Add($r) }
        $fileStats.Add([pscustomobject]@{ File = $f; Literals = $literalCount; Replaced = $res.Replaced })
    }

    # 3) 置換後の検証（構文と XAML）
    $f = 'ZeroHook.ps1'
    if ($texts[$f] -cne $original[$f]) {
        $after = Get-ZhPsLiterals $texts[$f]
        foreach ($pe in @($after.ParseErrors | Select-Object -First 5)) {
            $issues.Add((New-ZhIssue 'error' 'syntax' '' "$f $($pe.Extent.StartLineNumber) 行：$($pe.Message)"))
        }
        $before = Get-ZhPsLiterals $original[$f]
        $baseErr = @{}
        foreach ($d in $before.XamlDocs) { $baseErr[$d.Scope] = Test-ZhXamlDoc $d }
        foreach ($d in $after.XamlDocs) {
            $err = Test-ZhXamlDoc $d
            if (-not $err) { continue }
            if ($baseErr.ContainsKey($d.Scope) -and $baseErr[$d.Scope]) {
                $issues.Add((New-ZhIssue 'warning' 'xaml.base' $d.Scope "本家の時点で XML として読めないため検査できない：$err"))
            } else {
                $issues.Add((New-ZhIssue 'error' 'xaml' $d.Scope "置換後の XAML が不正（$($d.Line) 行目から）：$err"))
            }
        }
    }

    $stats = [ordered]@{ done = 0; todo = 0; skip = 0 }
    foreach ($e in $entries) {
        $s = [string](Get-ZhProp $e 'status' '')
        if ($stats.Contains($s)) { $stats[$s]++ }
    }

    $changed = @{}
    foreach ($k in $texts.Keys) { $changed[$k] = ($texts[$k] -cne $original[$k]) }

    return [pscustomobject]@{
        Root = $Root; AppVersion = $appVersion
        Texts = $texts; Original = $original; Changed = $changed
        Patches = $applied; Files = $fileStats.ToArray(); Results = $allResults.ToArray()
        Stats = $stats; Issues = $issues.ToArray()
        ErrorCount = @($issues | Where-Object { $_.Level -eq 'error' }).Count
        WarningCount = @($issues | Where-Object { $_.Level -eq 'warning' }).Count
    }
}

function Write-ZhReport {
    param($Result)
    Write-Host ("本家 ZeroHook v{0}" -f $Result.AppVersion)
    Write-Host ''
    Write-Host 'コードパッチ：'
    foreach ($p in $Result.Patches) { Write-Host ("  {0,-20} {1} 件  {2}" -f $p.Id, $p.Count, $p.File) }
    Write-Host '辞書：'
    foreach ($fs in $Result.Files) {
        if ($null -eq $fs.Literals) { Write-Host ("  {0,-30} （辞書のエントリなし）" -f $fs.File) }
        else { Write-Host ("  {0,-30} 置換 {1} 件 / 候補のリテラル {2} 件" -f $fs.File, $fs.Replaced, $fs.Literals) }
    }
    Write-Host ("  エントリ：done {0} / todo {1} / skip {2}" -f $Result.Stats.done, $Result.Stats.todo, $Result.Stats.skip)
    Write-Host ''
    foreach ($i in $Result.Issues) {
        $label = 'エラー'
        $color = 'Red'
        if ($i.Level -ne 'error') { $label = '警告'; $color = 'Yellow' }
        $idPart = ''
        if ($i.Id) { $idPart = " [$($i.Id)]" }
        Write-Host ("{0}（{1}）{2} {3}" -f $label, $i.Code, $idPart, $i.Message) -ForegroundColor $color
    }
    $color = 'Green'
    if ($Result.ErrorCount -gt 0) { $color = 'Red' } elseif ($Result.WarningCount -gt 0) { $color = 'Yellow' }
    Write-Host ("エラー {0} 件、警告 {1} 件" -f $Result.ErrorCount, $Result.WarningCount) -ForegroundColor $color
}

Export-ModuleMember -Function Get-ZhRepoRoot, Get-ZhSourceFiles, Get-ZhProp, Read-ZhTextFile, Write-ZhTextFile, Read-ZhJson,
    Get-ZhPsLiterals, Get-ZhCsLiterals, Get-ZhPlaceholders, Test-ZhEscaping, Invoke-ZhCodePatches, Invoke-ZhDictionary,
    Invoke-ZhTranslation, Write-ZhReport, Test-ZhXamlDoc, Get-ZhCandidates

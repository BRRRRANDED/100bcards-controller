function Get-ControllerDataPath([string]$Root, [string]$SaveSlot) {
    $data = Join-Path $Root 'data'
    if (!$SaveSlot) { return $data }
    if ($SaveSlot -notmatch '^[\p{L}\p{Nd}][\p{L}\p{Nd}_-]{0,23}$') {
        throw '存档名可用 1–24 个汉字、字母或数字，并可在中间使用下划线或连字符。'
    }
    $path = Join-Path (Join-Path $data 'slots') ('slot-' + $SaveSlot)
    foreach ($directory in @($data, (Split-Path -Parent $path), $path)) {
        if ([IO.Directory]::Exists($directory) -and
            ([IO.File]::GetAttributes($directory) -band [IO.FileAttributes]::ReparsePoint)) {
            throw '存档目录不能是文件夹链接。'
        }
    }
    return $path
}

function Set-ControllerText([string]$Path, [string]$Content) {
    $temporary = "$Path.$([guid]::NewGuid().ToString('N')).tmp"
    try {
        [IO.File]::WriteAllText($temporary, $Content, [Text.UTF8Encoding]::new($false))
        if ([IO.File]::Exists($Path)) {
            [IO.File]::Replace($temporary, $Path, [NullString]::Value)
        } else {
            [IO.File]::Move($temporary, $Path)
        }
    } finally {
        [IO.File]::Delete($temporary)
    }
}

function Test-ControllerRunLocked([string]$Data) {
    $path = Join-Path $Data 'run.lock'
    if (![IO.File]::Exists($path)) { return $false }
    try {
        $handle = [IO.File]::Open($path, 'Open', 'Read', 'None')
        $handle.Dispose()
        return $false
    } catch [IO.FileNotFoundException] {
        return $false
    } catch [IO.IOException] {
        return $true
    }
}

function Get-SharedGiftCodes([string]$Text) {
    if ($Text.Length -gt 40000) { throw '礼物清单最多 40,000 个字符。' }
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($line in ($Text -split '\r?\n')) {
        $code = $line.Trim() -replace '^(?:SSR|UR)[ \t:：]+', ''
        if (!$code -or $code.StartsWith('#')) { continue }
        if ($code -notmatch '^(?:[A-Z0-9]{25}|(?:[A-Z0-9]{5}-){4}[A-Z0-9]{5})$') {
            throw '每行填写一个游戏官网复制的礼物代码，可加 SSR 或 UR 前缀。'
        }
        $code = $code.Replace('-','').ToUpperInvariant()
        if ($seen.Add($code)) {
            if ($seen.Count -gt 30) { throw '每批最多导入 30 个不同代码。' }
            $code
        }
    }
}

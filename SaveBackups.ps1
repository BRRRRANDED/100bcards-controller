function Get-SaveStorage([string]$Data) {
    $path = $Data
    foreach ($folder in @('', 'chrome-profile', 'Default', 'Local Storage', 'leveldb')) {
        if ($folder) { $path = Join-Path $path $folder }
        if ([IO.Directory]::Exists($path) -and
            ([IO.File]::GetAttributes($path) -band [IO.FileAttributes]::ReparsePoint)) {
            throw '存档目录不能包含文件夹链接。'
        }
    }
    return $path
}

function Get-LocalBackupFolder([string]$Root) {
    $data = Join-Path $Root 'data'
    $backups = Join-Path $data 'backups'
    foreach ($path in @($data,$backups)) {
        if ([IO.Directory]::Exists($path) -and
            ([IO.File]::GetAttributes($path) -band [IO.FileAttributes]::ReparsePoint)) {
            throw '备份目录不能包含文件夹链接。'
        }
    }
    return $backups
}

function Copy-LocalSave([string]$Source, [string]$Destination) {
    $database = Get-SaveStorage $Source
    if (![IO.File]::Exists((Join-Path $database 'CURRENT'))) { throw '此存档还没有可备份的游戏进度。' }
    $destination = [IO.Path]::GetFullPath($Destination)
    $parent = [IO.Path]::GetDirectoryName($destination)
    $stage = [IO.Path]::GetFullPath((Join-Path $parent ('.copy-' + [guid]::NewGuid().ToString('N'))))
    $runLock = $storageLock = $null
    $created = $false
    try {
        try {
            $runLock = [IO.File]::Open((Join-Path $Source 'run.lock'),'OpenOrCreate','ReadWrite','None')
            $lockFile = Join-Path $database 'LOCK'
            if ([IO.File]::Exists($lockFile) -and
                ([IO.File]::GetAttributes($lockFile) -band [IO.FileAttributes]::ReparsePoint)) {
                throw '数据库锁文件不能是链接。'
            }
            $storageLock = [IO.File]::Open($lockFile,'OpenOrCreate','ReadWrite','None')
        } catch [IO.IOException] { throw '请先结束本轮，等游戏退出后再操作存档。' }

        $files = @(Get-ChildItem -LiteralPath $database -File | Where-Object {
            $_.Name -cmatch '^(?:CURRENT|MANIFEST-[0-9]+|[0-9]+\.(?:ldb|log|sst))$'
        })
        foreach ($file in $files) {
            if ($file.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw '数据库文件不能是链接。' }
        }
        $current = $files | Where-Object Name -ceq 'CURRENT'
        if (!$current -or $current.Length -gt 128) { throw '游戏存档缺少有效的数据库清单。' }
        $manifest = [IO.File]::ReadAllText($current.FullName).Trim()
        if ($manifest -cnotmatch '^MANIFEST-[0-9]+$' -or $manifest -cnotin $files.Name) { throw '游戏存档缺少有效的数据库清单。' }

        $targetDb = Get-SaveStorage $stage
        [IO.Directory]::CreateDirectory($targetDb) | Out-Null
        $created = $true
        foreach ($file in $files) { [IO.File]::Copy($file.FullName,(Join-Path $targetDb $file.Name)) }
        $prefs = Get-Item -LiteralPath (Join-Path $Source 'settings.json') -ErrorAction SilentlyContinue
        if ($prefs -and !$prefs.PSIsContainer -and $prefs.Length -le 4096 -and
            !($prefs.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            [IO.File]::Copy($prefs.FullName,(Join-Path $stage 'settings.json'))
        }
        [IO.Directory]::Move($stage,$destination)
        $created = $false
    } finally {
        if ($storageLock) { $storageLock.Dispose() }
        if ($runLock) { $runLock.Dispose() }
        if ($created) {
            $resolved = (Resolve-Path -LiteralPath $stage).Path
            if ($resolved -eq $stage -and [IO.Path]::GetDirectoryName($resolved) -eq $parent -and
                [IO.Path]::GetFileName($resolved) -cmatch '^\.copy-[a-f0-9]{32}$' -and
                !([IO.File]::GetAttributes($resolved) -band [IO.FileAttributes]::ReparsePoint)) {
                [IO.Directory]::Delete($resolved,$true)
            }
        }
    }
}

function New-LocalSaveBackup([string]$Root, [string]$Source) {
    $name = 'backup-' + [DateTime]::Now.ToString('yyyyMMdd-HHmmss-fff') + '-' + [guid]::NewGuid().ToString('N').Substring(0,4)
    Copy-LocalSave $Source (Join-Path (Get-LocalBackupFolder $Root) $name)
    return $name
}

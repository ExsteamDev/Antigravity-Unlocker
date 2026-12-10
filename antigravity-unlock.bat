@echo off
setlocal
set "AG_SELF=%~f0"
set "AG_MODE=%~1"
set "AG_PATH=%~2"
set "AG_CP="
for /f "tokens=2 delims=:" %%a in ('chcp') do set "AG_CP=%%a"
if defined AG_CP for /f "tokens=* delims= " %%b in ("%AG_CP%") do set "AG_CP=%%b"
chcp 65001 >nul
powershell -NoProfile -ExecutionPolicy Bypass -Command "$raw=[IO.File]::ReadAllText($env:AG_SELF,[Text.Encoding]::UTF8); $m='#==='+'PS-BEGIN'+'===#'; $i=$raw.LastIndexOf($m); if($i -lt 0){throw 'payload marker not found'}; Invoke-Expression $raw.Substring($i+$m.Length)"
set "RC=%ERRORLEVEL%"
if defined AG_CP chcp %AG_CP% >nul
endlocal & exit /b %RC%
#===PS-BEGIN===#
$ErrorActionPreference = 'Stop'
$enc   = [Text.Encoding]::GetEncoding(28591)
$FROM  = 'ineligible'
$TO    = 'inexigible'
$chunk = 4MB
if ($env:AG_CHUNK_BYTES) { $chunk = [int]$env:AG_CHUNK_BYTES }

function Get-Sha([string]$p) { (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash }

function Test-Locked([string]$p) {
    try { $f = [IO.File]::Open($p, 'Open', 'ReadWrite', 'None'); $f.Close(); return $false }
    catch { return $true }
}

function Test-PE([string]$p) {
    try {
        $fs = [IO.File]::OpenRead($p)
        try {
            $b = New-Object byte[] 2
            $n = $fs.Read($b, 0, 2)
            return ($n -eq 2 -and $b[0] -eq 0x4D -and $b[1] -eq 0x5A)
        } finally { $fs.Close() }
    } catch { return $false }
}

function Count-Stream {
    param([string]$Path, [string[]]$Needles, [int]$ChunkSize)
    $counts = @{}
    $hold = 0
    foreach ($n in $Needles) {
        $counts[$n] = 0
        if ($n.Length - 1 -gt $hold) { $hold = $n.Length - 1 }
    }
    $fs = [IO.File]::OpenRead($Path)
    try {
        $buf = New-Object byte[] ($ChunkSize + $hold)
        $carry = 0
        while ($true) {
            $read = $fs.Read($buf, $carry, $ChunkSize)
            $len = $carry + $read
            if ($len -eq 0) { break }
            $slice = New-Object byte[] $len
            [Array]::Copy($buf, 0, $slice, 0, $len)
            $s = $enc.GetString($slice)
            foreach ($n in $Needles) {
                $i = 0
                while (($i = $s.IndexOf($n, $i, [StringComparison]::Ordinal)) -ge 0) {
                    $counts[$n] = $counts[$n] + 1
                    $i += $n.Length
                }
            }
            if ($read -lt $ChunkSize) { break }
            $carry = [Math]::Min($hold, $len)
            [Array]::Copy($slice, $len - $carry, $buf, 0, $carry)
        }
    } finally { $fs.Close() }
    return $counts
}

function Patch-Stream {
    param([string]$Src, [string]$Dst, [string]$From, [string]$To, [int]$ChunkSize)
    $hold = $From.Length - 1
    $replaced = 0
    $fsIn = [IO.File]::Open($Src, 'Open', 'Read', 'Read')
    try {
        $fsOut = [IO.File]::Open($Dst, 'Create', 'Write', 'None')
        try {
            $buf = New-Object byte[] ($ChunkSize + $hold)
            $carry = 0
            while ($true) {
                $read = $fsIn.Read($buf, $carry, $ChunkSize)
                $len = $carry + $read
                if ($len -eq 0) { break }
                $slice = New-Object byte[] $len
                [Array]::Copy($buf, 0, $slice, 0, $len)
                $s = $enc.GetString($slice)
                if ($s.Contains($From)) {
                    $i = 0
                    while (($i = $s.IndexOf($From, $i, [StringComparison]::Ordinal)) -ge 0) {
                        $replaced = $replaced + 1
                        $i += $From.Length
                    }
                    $s = $s.Replace($From, $To)
                }
                $bytes = $enc.GetBytes($s)
                if ($read -lt $ChunkSize) { $fsOut.Write($bytes, 0, $bytes.Length); break }
                $writeLen = [Math]::Max(0, $bytes.Length - $hold)
                if ($writeLen -gt 0) { $fsOut.Write($bytes, 0, $writeLen) }
                $carry = $bytes.Length - $writeLen
                [Array]::Copy($bytes, $writeLen, $buf, 0, $carry)
            }
        } finally { $fsOut.Close() }
    } finally { $fsIn.Close() }
    return $replaced
}

function Get-Targets {
    $roots = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    $bases = @()
    if ($env:LOCALAPPDATA) { $bases += (Join-Path $env:LOCALAPPDATA 'Programs') }
    if ($env:ProgramFiles) { $bases += $env:ProgramFiles }
    if (${env:ProgramFiles(x86)}) { $bases += ${env:ProgramFiles(x86)} }
    foreach ($b in $bases) {
        foreach ($n in @('antigravity', 'Antigravity', 'Antigravity IDE')) {
            $p = Join-Path $b $n
            if (Test-Path -LiteralPath $p -PathType Container) { $null = $roots.Add($p) }
        }
    }
    foreach ($hive in @('HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*')) {
        Get-ItemProperty $hive -ErrorAction SilentlyContinue |
            Where-Object { $_.DisplayName -like '*Antigravity*' -and $_.InstallLocation } |
            ForEach-Object {
                $loc = $_.InstallLocation.TrimEnd('\')
                if (Test-Path -LiteralPath $loc -PathType Container) { $null = $roots.Add($loc) }
            }
    }
    $cands = New-Object System.Collections.Generic.List[string]
    foreach ($r in $roots) {
        $cands.Add((Join-Path $r 'agy.exe'))
        $cands.Add((Join-Path $r 'resources\bin\language_server.exe'))
        $cands.Add((Join-Path $r 'resources\app\extensions\antigravity\bin\language_server_windows_x64.exe'))
        $cands.Add((Join-Path $r 'resources\app\extensions\antigravity\bin\language_server.exe'))
        foreach ($dir in @((Join-Path $r 'resources\bin'), (Join-Path $r 'resources\app\extensions\antigravity\bin'))) {
            if (Test-Path -LiteralPath $dir -PathType Container) {
                Get-ChildItem -LiteralPath $dir -File -Filter 'language_server*' -ErrorAction SilentlyContinue |
                    ForEach-Object {
                        if ($_.Name -notlike '*.orig' -and $_.Name -notlike '*.orig.*' -and $_.Name -notlike '*.agtmp') { $cands.Add($_.FullName) }
                    }
            }
        }
    }
    if ($env:USERPROFILE) { $cands.Add((Join-Path $env:USERPROFILE '.gemini\bin\agy.exe')) }
    $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    $out = New-Object System.Collections.Generic.List[string]
    foreach ($c in $cands) {
        if (-not (Test-Path -LiteralPath $c -PathType Leaf)) { continue }
        $full = [IO.Path]::GetFullPath($c)
        if ($seen.Add($full)) { $out.Add($full) }
    }
    return @($out)
}

$interactive = $false
$mode = ''
$stdinOk = -not [Console]::IsInputRedirected
if ($env:AG_MODE) {
    $mode = $env:AG_MODE.ToLowerInvariant()
} elseif (-not $stdinOk) {
    Write-Host 'Режим не задан, а ввод перенаправлен — интерактивное меню недоступно.' -ForegroundColor Red
    Write-Host 'Запусти с аргументом: patch, check или revert.' -ForegroundColor DarkGray
    exit 2
} else {
    $interactive = $true
    Write-Host ''
    Write-Host '  [1] Пропатчить клиент (включить вход)' -ForegroundColor Cyan
    Write-Host '  [2] Проверить состояние патча'
    Write-Host '  [3] Откатить патч'
    Write-Host '  [0] Выход'
    Write-Host ''
    $choice = (Read-Host 'Выбери 1, 2 или 3 (0 - выход)').Trim()
    switch ($choice) {
        '1' { $mode = 'patch' }
        '2' { $mode = 'check' }
        '3' { $mode = 'revert' }
        '0' { exit 0 }
        default { Write-Host 'Неверный выбор.' -ForegroundColor Red; exit 2 }
    }
}

if ($mode -in @('help','-h','--help','/?')) {
    Write-Host ''
    Write-Host 'Antigravity Unlocker'
    Write-Host ''
    Write-Host '  antigravity-unlock.bat            меню'
    Write-Host '  antigravity-unlock.bat patch      пропатчить клиент'
    Write-Host '  antigravity-unlock.bat check      проверить состояние'
    Write-Host '  antigravity-unlock.bat revert     откатить патч'
    Write-Host '  antigravity-unlock.bat help       эта справка'
    Write-Host ''
    Write-Host 'Вторым аргументом можно передать путь к конкретному файлу.'
    if ($interactive -and $stdinOk) { Read-Host 'Нажми Enter, чтобы закрыть' | Out-Null }
    exit 0
}

if ($mode -notin @('patch','check','revert')) {
    Write-Host ('Неизвестный режим: {0}' -f $mode) -ForegroundColor Red
    exit 2
}

if ($env:AG_PATH) {
    if (Test-Path -LiteralPath $env:AG_PATH -PathType Container) {
        Write-Host 'Второй аргумент должен быть файлом, а не папкой.' -ForegroundColor Red
        exit 2
    }
    $targets = @($env:AG_PATH)
} else {
    $targets = @(Get-Targets)
}

if (-not $targets -or $targets.Count -eq 0) {
    Write-Host 'Не найдено ни одного файла клиента Antigravity.' -ForegroundColor Red
    Write-Host 'Укажи путь вторым аргументом, если клиент установлен нестандартно.' -ForegroundColor DarkGray
    if ($interactive -and $stdinOk) { Read-Host 'Нажми Enter, чтобы закрыть' | Out-Null }
    exit 1
}

Write-Host ''
Write-Host ('Режим: {0}' -f $mode) -ForegroundColor Cyan
$patched = 0; $already = 0; $reverted = 0; $skipped = 0; $failed = 0

foreach ($t in $targets) {
    Write-Host ''
    Write-Host ('=== {0}' -f $t)
    if ($t -like '*.orig' -or $t -like '*.orig.*' -or $t -like '*.agtmp') {
        Write-Host '  это резервная копия или временный файл, пропускаю' -ForegroundColor Yellow
        $skipped++
        continue
    }
    $tmp = "$t.agtmp"
    try {
        if (Test-Locked $t) {
            Write-Host '  ФАЙЛ ЗАНЯТ ПРОЦЕССОМ. Закрой Antigravity полностью и запусти скрипт заново.' -ForegroundColor Red
            $failed++
            continue
        }
        if (-not (Test-PE $t)) {
            Write-Host '  это не PE-файл, пропускаю' -ForegroundColor Yellow
            $skipped++
            continue
        }

        $c = Count-Stream -Path $t -Needles @($FROM,$TO) -ChunkSize $chunk
        $cFrom = $c[$FROM]; $cTo = $c[$TO]
        $sizeMb = [math]::Round((Get-Item -LiteralPath $t).Length / 1MB, 1)
        Write-Host ('  {0}: {1}    {2}: {3}    размер: {4} МБ' -f $FROM, $cFrom, $TO, $cTo, $sizeMb)

        if ($mode -eq 'check') { continue }

        if ($mode -eq 'revert') {
            if ($cTo -eq 0) {
                Write-Host '  патча нет, откатывать нечего' -ForegroundColor Yellow
                continue
            }
            $orig = "$t.orig"
            $sameSize = (Test-Path -LiteralPath $orig) -and ((Get-Item -LiteralPath $orig).Length -eq (Get-Item -LiteralPath $t).Length)
            if ($sameSize) {
                [IO.File]::Copy($orig, $t, $true)
                Write-Host '  восстановлено из резервной копии .orig' -ForegroundColor Green
                $reverted++
            } else {
                $n = Patch-Stream -Src $t -Dst $tmp -From $TO -To $FROM -ChunkSize $chunk
                if ($n -eq 0) { throw 'нечего откатывать' }
                $v = Count-Stream -Path $tmp -Needles @($FROM,$TO) -ChunkSize $chunk
                if ($v[$TO] -ne 0) { throw 'проверка отката не прошла' }
                try { [IO.File]::Replace($tmp, $t, $null) } catch { Move-Item -LiteralPath $tmp -Destination $t -Force }
                Write-Host ('  откат обратной заменой ({0} шт.)' -f $n) -ForegroundColor Green
                $reverted++
            }
            continue
        }

        if ($cFrom -eq 0) {
            if ($cTo -gt 0) {
                Write-Host '  уже пропатчено, ничего не делаю' -ForegroundColor Yellow
                $already++
            } else {
                Write-Host '  сигнатура не найдена — файл не тот или сборка другая' -ForegroundColor Yellow
                $skipped++
            }
            continue
        }

        $orig = "$t.orig"
        if (Test-Path -LiteralPath $orig) {
            if ((Get-Sha $orig) -eq (Get-Sha $t)) {
                Write-Host '  резервная копия актуальна' -ForegroundColor DarkGray
            } else {
                $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
                Move-Item -LiteralPath $orig -Destination "$orig.$stamp"
                Write-Host ("  старая копия переименована: {0}" -f "$orig.$stamp") -ForegroundColor DarkGray
                [IO.File]::Copy($t, $orig, $false)
                Write-Host '  создана новая резервная копия .orig' -ForegroundColor DarkGray
            }
        } else {
            [IO.File]::Copy($t, $orig, $false)
            Write-Host '  резервная копия создана: .orig' -ForegroundColor DarkGray
        }

        $free = [int64]::MaxValue
        try { $free = [int64](Get-Item -LiteralPath $t).PSDrive.Free } catch { }
        $need = (Get-Item -LiteralPath $t).Length
        if ($free -lt $need) {
            Write-Host '  ВНИМАНИЕ: на диске мало свободного места, патч может не записаться' -ForegroundColor Yellow
        }

        $n = Patch-Stream -Src $t -Dst $tmp -From $FROM -To $TO -ChunkSize $chunk
        if ((Get-Item -LiteralPath $t).Length -ne (Get-Item -LiteralPath $tmp).Length) {
            throw 'размер файла изменился — патч отменён'
        }
        $v = Count-Stream -Path $tmp -Needles @($FROM,$TO) -ChunkSize $chunk
        if ($v[$FROM] -ne 0 -or $v[$TO] -ne $n) {
            throw 'проверка не прошла — патч отменён'
        }
        try { [IO.File]::Replace($tmp, $t, $null) } catch { Move-Item -LiteralPath $tmp -Destination $t -Force }

        $f = Count-Stream -Path $t -Needles @($FROM,$TO) -ChunkSize $chunk
        Write-Host ('  ГОТОВО: заменено {0} шт. -> {1}: {2}, {3}: {4}' -f $n, $FROM, $f[$FROM], $TO, $f[$TO]) -ForegroundColor Green
        if ($f[$FROM] -ne 0) {
            Write-Host '  ВНИМАНИЕ: остались вхождения, проверь результат' -ForegroundColor Red
            $failed++
        } else {
            $patched++
        }
    } catch {
        Write-Host ('  ОШИБКА: {0}' -f $_.Exception.Message) -ForegroundColor Red
        try { if (Test-Path -LiteralPath $tmp) { [IO.File]::Delete($tmp) } } catch { }
        $failed++
    }
}

Write-Host ''
$exitCode = 0
if ($mode -eq 'patch' -and $patched -eq 0 -and $already -eq 0) { $exitCode = 1 }
if ($failed -gt 0) { $exitCode = 1 }

if ($failed -gt 0) {
    Write-Host 'Завершено с ошибками.' -ForegroundColor Red
} elseif ($exitCode -ne 0) {
    Write-Host 'Ничего не изменено: подходящих файлов не найдено.' -ForegroundColor Yellow
} else {
    Write-Host 'Готово.' -ForegroundColor Green
    if ($mode -eq 'patch') {
        Write-Host 'Дальше: закрой Antigravity, запусти заново, Ctrl+Shift+P -> Antigravity: Reset Onboarding, войди.' -ForegroundColor Cyan
        Write-Host 'Если клиент обновится, патч слетит — запусти скрипт ещё раз.' -ForegroundColor DarkGray
    }
}
if ($interactive -and $stdinOk) { Read-Host 'Нажми Enter, чтобы закрыть окно' | Out-Null }
exit $exitCode
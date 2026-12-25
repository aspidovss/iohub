<#
.SYNOPSIS
  Скачивает интерфейс web.io.vision в папку vendor/io-web, чтобы программу собиралась без сети.

.DESCRIPTION
  Интерфейс — это одностаничное приложение: браузер сохраняет только тот экран, который
  открыт, а остальные модули, картинки клавиатур и шрифты подгружаются по ходу работы.
  Скрипт делает два шага:

    1. берёт сохранённую браузером страницу (Ctrl+S) и собирает из неё чистый index.html
       без внешних ссылок и без битого тега <script ... .download>;
    2. обходит все ссылки найденного JavaScript и CSS и докачивает то, чего нет на диске,
       повторяя, пока список не опустеет — так попадают и модули поздней загрузки.

  По умолчанию всё лежит рядом с репозиторием: «IO Hub.html» и «IO Hub_files/» — то, что
  сохранил браузер, а результат — в vendor/io-web/. Папки сохранения в git не попадают.

  После скрипта нужно собрать интерфейс заново:

    python desktop/prepare_webview.py
    cd desktop ; cargo tauri build

  Имена файлов у сборки меняются с каждым релизом производителя. Если поменялось имя
  главного файла, проверьте якорь правок в desktop/prepare_webview.py и запустите
  desktop/tools/find_firmware_urls.py.

.PARAMETER Base
  Откуда качать недостающие файлы. По умолчанию https://web.io.vision

.PARAMETER Root
  Корень репозитория. По умолчанию — папка на два уровня выше этого скрипта.

.PARAMETER SavedHtml
  Сохранённая браузером страница. По умолчанию «<Root>/IO Hub.html».

.PARAMETER SavedDir
  Папка с файлами сохранения. По умолчанию «<Root>/IO Hub_files».

.PARAMETER OutDir
  Куда складывать дамп. По умолчанию «<Root>/vendor/io-web».

.PARAMETER FromServer
  Взять index.html прямо с сервера: сохранённая браузером страница тогда не нужна.
  Так удобнее обновляться на новый релиз производителя — не надо открывать Ctrl+S.

.EXAMPLE
  .\desktop\tools\fetch-site.ps1
  Сохранить дамп в vendor/io-web тем, что лежит рядом с репозиторием.

.EXAMPLE
  .\desktop\tools\fetch-site.ps1 -FromServer -OutDir .\.fetch\app
  Скачать свежую сборку с сервера в отдельную папку и сравнить с тем, что у нас.

.EXAMPLE
  .\desktop\tools\fetch-site.ps1 -OutDir .\.fetch\app
  Потренироваться в отдельной папке, не трогая дамп в репозитории.
#>
[CmdletBinding()]
param(
  [string]$Base = 'https://web.io.vision',
  [string]$Root = '',
  [string]$SavedHtml = '',
  [string]$SavedDir = '',
  [string]$OutDir = '',
  [switch]$FromServer
)

$ErrorActionPreference = 'Stop'
# Индикатор скачивания у Invoke-WebRequest в PowerShell 5.1 отъедает половину времени:
# на сотнях мелких файлов без него быстрее в разы.
$ProgressPreference = 'SilentlyContinue'

if (-not $Root) { $Root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot) }
if (-not $SavedHtml) { $SavedHtml = Join-Path $Root 'IO Hub.html' }
if (-not $SavedDir) { $SavedDir = Join-Path $Root 'IO Hub_files' }
if (-not $OutDir) { $OutDir = Join-Path $Root 'vendor\io-web' }

# Путь, переданный в параметрах, может быть относительным. Cmdlet'ы понимают его относительно
# текущей папки PowerShell, а .NET-вызовы (Запись файла, проверка границы папки вывода) —
# относительно папки процесса, и это разные папки. Разворачиваем всё в абсолютные сразу.
foreach ($name in @('SavedHtml', 'SavedDir', 'OutDir')) {
  $v = (Get-Variable -Name $name).Value
  if ($v -and -not [System.IO.Path]::IsPathRooted($v)) {
    Set-Variable -Name $name -Value ([System.IO.Path]::GetFullPath((Join-Path (Get-Location).Path $v)))
  }
}

if (-not $FromServer) {
  foreach ($p in @($SavedHtml, $SavedDir)) {
    if (-not (Test-Path -LiteralPath $p)) {
      throw "Нет «$p». Откройте $Base в браузере, сохраните страницу целиком (Ctrl+S) и повторите, " +
            'или запустите скрипт с -FromServer.'
    }
  }
} else {
  # Свежая сборка доступна прямо с сервера: index.html там отдаётся как есть, и сохранение
  # браузером нужно только чтобы убедиться, что браузер видит ровно ту же страницу.
  $SavedHtml = Join-Path $env:TEMP 'iohub-index-live.html'
  Invoke-WebRequest -Uri "$Base/" -OutFile $SavedHtml -UseBasicParsing -TimeoutSec 60 -ErrorAction Stop
  Write-Host "Страница взята с $Base/ (без сохранения браузером)."
}

New-Item -ItemType Directory -Force -Path "$OutDir\assets" | Out-Null

# Имена главного файла и стилей берём из сохранённой страницы: у каждой сборки они свои.
$full = Get-Content -LiteralPath $SavedHtml -Raw -Encoding UTF8
$cut = $full.IndexOf('<body')
if ($cut -lt 0) { throw "В файле «$SavedHtml» нет тега <body> — похоже, страница сохранена не целиком (нужно «Страница полностью»). " }
$head = $full.Substring(0, $cut)
$savedLeaf = Split-Path -Leaf $SavedDir

function Find-Saved([string]$name) {
  # Браузер сохраняет главный модуль с суффиксом .download, а иногда и с другим именем.
  $clean = $name -replace '\.download$', ''
  foreach ($cand in @($clean, "$clean.download")) {
    $p = Join-Path $SavedDir $cand
    if (Test-Path -LiteralPath $p) { return $p }
  }
  $stem = [System.IO.Path]::GetFileNameWithoutExtension($clean)
  $ext = [System.IO.Path]::GetExtension($clean)
  $hit = Get-ChildItem -LiteralPath $SavedDir -Filter ($stem + '*' + $ext + '*') | Select-Object -First 1
  if ($hit) { return $hit.FullName }
  return $null
}

# Имя файла стилей привязано к слову index только в ранних сборках производителя: с 0.8.20
# стили называются случайным именем (rHTeCzRd.css). Поэтому сначала ищем подключение
# stylesheet — оно надёжнее имени, — а слово index оставляем запасным путём для старых дампов.
$cssName = ([regex]::Match($head, '<link[^>]*rel="stylesheet"[^>]*href="[^"]*?([\w.\-]+\.css)"').Groups[1].Value)
if (-not $cssName) {
  $cssName = ([regex]::Match($head, 'href="[^"]*?(index[^"/"]+\.css)"').Groups[1].Value)
}
$jsName = [regex]::Match($head, '(?:src|href)="[^"]*?(index[^"/"]+\.js)[^"]*"').Groups[1].Value
if (-not $cssName -or -not $jsName) {
  throw "В сохранённой странице не найдены главный модуль или стили: js=«$jsName» css=«$cssName»."
}

if ($FromServer) {
  # Сохранения браузером нет, поэтому главный модуль и стили поедут в общую очередь
  # и скачаются с сервера наравне с остальными файлами.
  $mainAssets = @("assets/$jsName", "assets/$cssName")
} else {
  $cssSrc = Find-Saved $cssName
  $jsSrc = Find-Saved $jsName
  foreach ($pair in @(@($jsSrc, $jsName), @($cssSrc, $cssName))) {
    if (-not $pair[0]) { throw "В папке сохранения нет файла «$($pair[1])»." }
    Copy-Item -LiteralPath $pair[0] -Destination "$OutDir\assets\$($pair[1])" -Force
  }
  $mainAssets = @()
}
Write-Host "Главный модуль: $jsName ; стили: $cssName"

# Шапка сохранённой страницы: путь к файлам сохранения меняем на локальный /assets/,
# ссылки на чужой домен выбрасываем — программа работает без интернета.
# Браузер пишет имя папки то с пробелом, то как %20, и при повторном сохранении добавляет
# «(2)», поэтому дальше проверяем, что подмена действительно сработала.
$savedPattern = '(?:\./)?' + ([regex]::Escape($savedLeaf) -replace '\\ ', '(?:%20| )') + '[\\/]'
$head = $head -replace $savedPattern, '/assets/'
if ($head -match $savedPattern) {
  throw "Не переписал пути к «$savedLeaf»: в шапке остались ссылки внутрь папки сохранения. " +
        'Передайте скрипту ровно ту папку, которую создал браузер (-SavedDir), и перезапустите.'
}
$head = [regex]::Replace($head, '<link[^>]*href="https?://[^"]*"[^>]*>\s*', '')
$head = [regex]::Replace($head, '<script[^>]*src="https?://[^"]*"[^>]*>\s*</script>', '')
# Сохранённая страница ссылается на главный модуль как на файл .download — такой ссылки в
# программе быть не должно, настоящий тег подключения пишется ниже. При скачивании с сервера
# модуль назван правильно, но он уже подключён в шапке: убираем и его, чтобы не подключался
# дважды (тело страницы ниже пишет единственное подключение).
$head = [regex]::Replace($head, '<script[^>]*\.download[^>]*>\s*</script>', '')
if ($FromServer) {
  $head = [regex]::Replace($head, '<script[^>]*type="module"[^>]*>\s*</script>', '')
}
$html = $head + "<body>`n" +
  '<div id="app"></div>' + "`n" +
  "<script type=`"module`" crossorigin src=`"/assets/$jsName`"></script>`n" +
  "</body>`n</html>`n"
# Без BOM: страницы он не смущает, а диффы и проверка файлов — да.
[System.IO.File]::WriteAllText((Join-Path $OutDir 'index.html'), $html, (New-Object System.Text.UTF8Encoding($false)))

$queue = New-Object System.Collections.Generic.Queue[string]
$seen = New-Object System.Collections.Generic.HashSet[string]
# Куда пишем, в абсолютном виде: по этой границе проверяем каждый путь из чужого JS.
$OutFull = [System.IO.Path]::GetFullPath($OutDir) + [System.IO.Path]::DirectorySeparatorChar

function Add-Refs([string]$t) {
  $found = @()
  # Пути вида assets/... и devices/..., в том числе с ../ в начале.
  $found += [regex]::Matches($t, '(?:\.\./)*((?:assets|devices)/[A-Za-z0-9_.\-/]+\.(?:js|css|svg|json|png|woff2))') |
    ForEach-Object { $_.Groups[1].Value }
  # Файлы, которые собираются назвать по маске имя-хеш.js, но путь к которым собран из частей.
  # Модули поздней загрузки бывают с коротким случайным именем (DCOG-vzQ.js), не подходящим
# под маску «имя-хеш», поэтому их добавляют ссылки modulepreload из шапки страницы.
$found += [regex]::Matches($t, '(?<![A-Za-z0-9_\-])([A-Za-z0-9_\-]+-[A-Za-z0-9_\-]{6,10}\.js)') |
    ForEach-Object { 'assets/' + $_.Groups[1].Value }
  $found += [regex]::Matches($t, '([A-Za-z0-9_\-]+\.woff2)') | ForEach-Object { 'assets/' + $_.Groups[1].Value }
  foreach ($f in $found) {
    # .. внутри пути позволил бы записать файл за пределы папки вывода.
    if ($f -match '\.\.') { continue }
    if ($seen.Add($f)) { $queue.Enqueue($f) }
  }
}

# Ответ: ok | notfound | timeout | net | outside. Разные исходы держим раздельно: «файла нет
# на сервере» здесь норма, а «сети нет» — поломка, о которой надо сказать громко.
function Get-Asset([string]$rel) {
  $dest = Join-Path $OutDir ($rel -replace '/', '\')
  if (-not [System.IO.Path]::GetFullPath($dest).StartsWith($OutFull)) { return 'outside' }
  if (Test-Path -LiteralPath $dest) { return 'ok' }
  New-Item -ItemType Directory -Force -Path (Split-Path $dest) | Out-Null
  try {
    Invoke-WebRequest -Uri "$Base/$rel" -OutFile $dest -UseBasicParsing -TimeoutSec 30 -ErrorAction Stop
    return 'ok'
  } catch {
    if (Test-Path -LiteralPath $dest) { Remove-Item -LiteralPath $dest -Force }
    # $_ это ErrorRecord: сложить его со строкой нельзя, берём текст исключения.
    if ($_.Exception.Message -match 'timed out') { return 'timeout' }
    $code = 0
    if ($_.Exception.Response) { $code = [int]$_.Exception.Response.StatusCode }
    if ($code -ge 400 -and $code -lt 500) { return 'notfound' }
    return 'net'
  }
}

# Главный модуль и стили: при сохранении браузером они уже лежат в дампе, при скачивании
# с сервера их нужно достать первыми — из них читается остальной список файлов.
foreach ($e in $mainAssets) {
  if ($seen.Add($e)) {
    $st = Get-Asset $e
    if ($st -eq 'notfound' -or $st -eq 'outside') { throw "С $Base нет файла «$e» — страница и файлы с сервера разные?" }
    if ($st -ne 'ok') { throw "Файл «$e» не скачался ($st): проверьте сеть и запустите скрипт снова." }
  }
}

# Список файлов читаем из главного модуля и стилей: он и есть источник всех остальных ссылок.
Add-Refs (Get-Content -LiteralPath "$OutDir\assets\$jsName" -Raw -Encoding UTF8)
Add-Refs (Get-Content -LiteralPath "$OutDir\assets\$cssName" -Raw -Encoding UTF8)

# Пути, названные прямо в шапке страницы (modulepreload, дополнительные стили).
foreach ($r in [regex]::Matches($head, '(?:\.\./|/)*((?:assets|devices)/[A-Za-z0-9_.\-/]+\.(?:js|css))')) {
  if ($seen.Add($r.Groups[1].Value)) { $queue.Enqueue($r.Groups[1].Value) }
}

$ok = 0
$notFound = @()
$netFail = @()
$timeouts = 0
$misses = 0
while ($queue.Count -gt 0) {
  $r = $queue.Dequeue()
  $st = Get-Asset $r
  if ($st -eq 'ok') {
    $ok++
    $misses = 0
    if ($ok % 40 -eq 0) { Write-Host "  скачано $ok, в очереди ещё $($queue.Count)…" }
    if ($r -match '\.(js|css)$') {
      Add-Refs (Get-Content -LiteralPath (Join-Path $OutDir ($r -replace '/', '\')) -Raw -Encoding UTF8)
    }
  } elseif ($st -eq 'timeout' -or $st -eq 'net') {
    if ($st -eq 'timeout') { $timeouts++ }
    $netFail += $r
    $misses++
    if ($misses -ge 5) {
      throw "Подряд $misses файлов не скачались (таймауты или сетевые ошибки) — похоже, интернета нет " +
            'или он закрыт прокси. Проверьте сеть и запустите скрипт снова: уже скачанное он пропустит.'
    }
  } else {
    # notfound и outside: качать нечего, но это не поломка сети.
    $misses = 0
    $notFound += $r
  }
}

Write-Host ""
Write-Host "Скачано или уже было: $ok ; всего уникальных ссылок: $($seen.Count)"
if ($timeouts) {
  Write-Host "ВАЖНО: $timeouts обращений не дождались ответа за 30 секунд — похоже, сети нет или"
  Write-Host "она закрыта (корпоративный прокси, файрвол). Это не «файла нет на сервере»: запустите"
  Write-Host "скрипт ещё раз, когда сеть появится, — уже скачанное он пропустит."
}
Write-Host "Не найдено на сервере (404): $($notFound.Count) — часть путей приложение собирает на лету"
Write-Host "(картинки .art.js, схемы .svg, описания .kle.json их нет в открытом доступе, это нормально)."
$serious = @($notFound | Where-Object { $_ -match '\.(js|css|woff2)$' -and $_ -notmatch '\.art\.js$' })
if ($serious.Count) {
  Write-Host "Стоит проверить вручную:"
  $serious | ForEach-Object { Write-Host "  $_" }
} else {
  Write-Host "Среди нескачанного нет ни модулей, ни стилей, ни шрифтов."
}
Write-Host ""
Write-Host "Старые файлы скрипт не удаляет: в $OutDir могут остаться модули от прошлой"
Write-Host "сборки производителя. Для чистого дампа очистите папку вывода и запустите заново."
Write-Host "Дальше: python desktop/prepare_webview.py, затем сборка. Если имя главного файла"
Write-Host "изменилось, поправьте якорь правок в desktop/prepare_webview.py."
if ($netFail.Count) {
  Write-Host ""
  Write-Host "НЕ СКАЧАЛОСЬ ПО СЕТИ: $($netFail.Count) — дамп неполный, в сборку так ехать нельзя:"
  $netFail | ForEach-Object { Write-Host "  $_" }
  exit 1
}

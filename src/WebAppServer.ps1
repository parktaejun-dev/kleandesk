# =====================================================================
# v3.0 Edge --app 로컬 웹앱 서버 (127.0.0.1 루프백 전용, 외부 통신 0%)
# =====================================================================
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms, System.Drawing

$script:WebAppHtmlB64 = '__WEBAPP_HTML_B64__'
$script:AppIcoB64 = '__APP_ICO_B64__'
$script:WebLastMsg = ''

function Get-FreeLoopbackPort {
    $l = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
    $l.Start()
    $p = $l.LocalEndpoint.Port
    $l.Stop()
    return $p
}

function Find-AppBrowserExe {
    $candidates = @(
        (Join-Path $env:ProgramFiles 'Microsoft\Edge\Application\msedge.exe'),
        (Join-Path ${env:ProgramFiles(x86)} 'Microsoft\Edge\Application\msedge.exe'),
        (Join-Path $env:LOCALAPPDATA 'Microsoft\Edge\Application\msedge.exe'),
        (Join-Path $env:ProgramFiles 'Google\Chrome\Application\chrome.exe'),
        (Join-Path ${env:ProgramFiles(x86)} 'Google\Chrome\Application\chrome.exe')
    )
    foreach ($c in $candidates) {
        if ($c -and [IO.File]::Exists($c)) { return $c }
    }
    return $null
}

function Send-HttpBytes($Response, [byte[]]$Bytes, [string]$ContentType, [int]$StatusCode = 200) {
    $Response.StatusCode = $StatusCode
    $Response.ContentType = $ContentType
    $Response.ContentLength64 = $Bytes.Length
    $Response.OutputStream.Write($Bytes, 0, $Bytes.Length)
    $Response.OutputStream.Close()
}

function Send-HttpJson($Response, $Obj, [int]$StatusCode = 200) {
    $json = $Obj | ConvertTo-Json -Depth 6 -Compress
    $bytes = [Text.Encoding]::UTF8.GetBytes($json)
    Send-HttpBytes $Response $bytes 'application/json; charset=utf-8' $StatusCode
}

function Read-HttpJsonBody($Request) {
    if (-not $Request.HasEntityBody) { return @{} }
    $sr = [IO.StreamReader]::new($Request.InputStream, [Text.Encoding]::UTF8)
    try { $raw = $sr.ReadToEnd() } finally { $sr.Dispose() }
    if ([string]::IsNullOrWhiteSpace($raw)) { return @{} }
    return ($raw | ConvertFrom-Json)
}

function Initialize-WebEngineBridge {
    $script:AppVersion = '1.0'
    $script:table = New-Object System.Data.DataTable
    [void]$script:table.Columns.Add('선택', [bool])
    [void]$script:table.Columns.Add('그룹')
    [void]$script:table.Columns.Add('이름')
    [void]$script:table.Columns.Add('폴더')
    [void]$script:table.Columns.Add('크기(MB)', [double])
    [void]$script:table.Columns.Add('크기(바이트)', [long])
    [void]$script:table.Columns.Add('수정일', [datetime])
    [void]$script:table.Columns.Add('비고')
    [void]$script:table.Columns.Add('이동할 위치')
    [void]$script:table.Columns.Add('전체경로')

    $script:txtRoot   = [pscustomobject]@{ Text = [Environment]::GetFolderPath('DesktopDirectory') }
    $script:numLarge  = [pscustomobject]@{ Value = 100 }
    $script:numOld    = [pscustomobject]@{ Value = 3 }
    $script:numMinDup = [pscustomobject]@{ Value = 0 }
    $script:cmbKeep   = [pscustomobject]@{ SelectedIndex = 0 }
    $script:chkOpen   = [pscustomobject]@{ Checked = $false }
    $script:lblInfo   = [pscustomobject]@{ Text = '' }
    $script:form      = $null
    $script:grid      = [pscustomobject]@{ SelectedRows = @(); DataSource = $script:table }
    $script:grid | Add-Member -MemberType ScriptMethod -Name EndEdit -Value { return $true } -Force

    # 헤드리스 API용 브릿지 오버라이드
    function script:Show-Msg([string]$text, [string]$icon = 'Information') { $script:WebLastMsg = $text }
    function script:Confirm-Msg([string]$text) { return $true }
    function script:Set-Status([string]$text) { $script:WebLastStatus = $text }
    function script:Pulse([string]$message) { if ($script:Cancel) { throw [OperationCanceledException]::new() } }
    function script:Set-Busy([bool]$b) { $script:Busy = $b; if (-not $b) { $script:Cancel = $false } }
    function script:Show-Count { }
    function script:Update-Count {
        $k = 0; $mb = 0.0
        foreach ($r in $script:table.Rows) { if ($r['선택']) { $k++; $mb += [double]$r['크기(MB)'] } }
        $script:SelCount = $k; $script:SelMB = $mb
    }
    function script:Format-Grid { }
    function script:Format-UXGrid { }
    function script:Update-PathPreview { }
    function script:Update-QuarantineIndicator { }
    function script:Update-LicenseTitle { }
    function script:Start-Template([string]$title, [string]$desc) {
        $root = Get-Root; if (-not $root) { return $null }
        $script:Cancel = $false
        $script:LastTemplate = $title
        $script:LastDesc = $desc
        $script:table.BeginLoadData()
        $script:table.Rows.Clear()
        try {
            $scan = Get-Scan $root
            if ($script:Cancel) { $script:table.EndLoadData(); return $null }
            return @{ Root=$root; Scan=$scan }
        } catch {
            try { $script:table.EndLoadData() } catch {}
            throw
        }
    }
    function script:End-Template([string]$msg) {
        try { $script:table.EndLoadData() } catch {}
        Update-Count
        $script:WebLastStatus = $msg
    }

    [void](Load-OfflineLicense)
}

function Convert-TableToWebRows {
    $arr = [Collections.Generic.List[object]]::new()
    foreach ($r in $script:table.Rows) {
        $mod = ''
        try { if ($r['수정일'] -is [datetime]) { $mod = $r['수정일'].ToString('yyyy-MM-dd HH:mm') } } catch {}
        $arr.Add([ordered]@{
            checked  = [bool]$r['선택']
            group    = [string]$r['그룹']
            name     = [string]$r['이름']
            folder   = [string]$r['폴더']
            sizeMB   = [double]$r['크기(MB)']
            modified = $mod
            note     = [string]$r['비고']
            dest     = [string]$r['이동할 위치']
            fullPath = [string]$r['전체경로']
        })
    }
    return ,$arr.ToArray()
}

function Handle-WebApiRequest([string]$Path, $Body) {
    switch ($Path) {
        '/api/init' {
            Load-WidgetPrefs
            $desk = [Environment]::GetFolderPath('DesktopDirectory')
            $hoDst = if ([IO.Directory]::Exists('D:\')) { 'D:\인수인계_패키지' } else { $desk }
            return @{
                ok = $true; version = $script:AppVersion; desktopPath = $desk;
                defaultHandoverDst = $hoDst; userName = $env:USERNAME;
                widgetOn = [bool]($null -ne $script:WpfWidget);
                activeCharacter = [string]$script:CurrentCharId;
                deviceCode = (Get-DeviceCode);
                license = @{
                    valid = [bool]($script:LicenseState -and $script:LicenseState.Valid)
                    name  = if ($script:LicenseState) { [string]$script:LicenseState.Name } else { '' }
                    email = if ($script:LicenseState) { [string]$script:LicenseState.Email } else { '' }
                }
            }
        }
        '/api/browse-folder' {
            $own = [Windows.Forms.Form]::new()
            $own.TopMost = $true; $own.ShowInTaskbar = $false; $own.Opacity = 0
            $own.StartPosition = 'CenterScreen'; $own.Size = [Drawing.Size]::new(1,1)
            $d = [Windows.Forms.FolderBrowserDialog]::new()
            $d.Description = '정리할 폴더를 선택하세요'
            $p = ''
            try {
                $own.Show(); $own.Activate(); $own.BringToFront()
                $res = $d.ShowDialog($own)
                if ($res -eq 'OK') { $p = $d.SelectedPath }
            } finally {
                $d.Dispose(); $own.Close(); $own.Dispose()
            }
            return @{ ok = $true; path = $p }
        }
        '/api/browse-file' {
            $own = [Windows.Forms.Form]::new()
            $own.TopMost = $true; $own.ShowInTaskbar = $false; $own.Opacity = 0
            $own.StartPosition = 'CenterScreen'; $own.Size = [Drawing.Size]::new(1,1)
            $o = [Windows.Forms.OpenFileDialog]::new()
            $o.Title = '비교할 문서 선택'
            $o.Filter = '지원 문서 (*.hwp;*.hwpx;*.docx;*.xlsx;*.pptx;*.pdf;*.txt;*.csv;*.md)|*.hwp;*.hwpx;*.docx;*.xlsx;*.pptx;*.pdf;*.txt;*.csv;*.md|모든 파일 (*.*)|*.*'
            if ($Body.initDir -and [IO.Directory]::Exists([string]$Body.initDir)) { $o.InitialDirectory = [string]$Body.initDir }
            $p = ''
            try {
                $own.Show(); $own.Activate(); $own.BringToFront()
                $res = $o.ShowDialog($own)
                if ($res -eq 'OK') { $p = $o.FileName }
            } finally {
                $o.Dispose(); $own.Close(); $own.Dispose()
            }
            return @{ ok = $true; path = $p }
        }
        '/api/open-explorer' {
            if ($Body.path -and (Test-PathAny ([string]$Body.path))) { Open-InExplorer ([string]$Body.path) }
            return @{ ok = $true }
        }
        '/api/home-summary' {
            $root = [string]$Body.root
            if (-not $root -or -not [IO.Directory]::Exists($root)) { throw '유효한 폴더 경로가 아닙니다.' }
            if ($script:txtRoot.Text -ne $root) { $script:txtRoot.Text = $root; $script:Cache = $null }
            $sw = [Diagnostics.Stopwatch]::StartNew()
            $scan = Get-Scan $root
            $totalFiles = if ($scan -and $scan.Files) { $scan.Files.Count } else { 0 }

            # 1) 추천 일괄 정리 (중복 + 임시 + 빈폴더)
            Run-Batch
            $recRows = @($script:table.Rows | Where-Object { [bool]$_['선택'] })
            $recPaths = @($recRows | ForEach-Object { [string]$_['전체경로'] })
            $dupCount = 0; $dupMB = 0.0; $junkCount = 0; $junkMB = 0.0
            foreach ($r in $recRows) {
                $g = [string]$r['그룹']
                $mb = [double]$r['크기(MB)']
                if ($g -like '*중복*') { $dupCount++; $dupMB += $mb }
                else { $junkCount++; $junkMB += $mb }
            }
            $recMB = [math]::Round($dupMB + $junkMB, 1)

            # 2) 버전 후보 빠른 집계
            $verGroups = @{}
            foreach ($f in $scan.Files) {
                $vb = Get-VersionBase ([IO.Path]::GetFileNameWithoutExtension($f.Name))
                if (-not $vb) { continue }
                $k = ($f.DirectoryName + '|' + $vb + '|' + $f.Extension).ToLowerInvariant()
                if (-not $verGroups.ContainsKey($k)) { $verGroups[$k] = [Collections.Generic.List[IO.FileInfo]]::new() }
                $verGroups[$k].Add($f)
            }
            $verCount = 0; $verMB = 0.0
            foreach ($k in $verGroups.Keys) {
                $g = $verGroups[$k]
                if ($g.Count -lt 2) { continue }
                $sorted = @($g | Sort-Object LastWriteTime -Descending)
                for ($i = 1; $i -lt $sorted.Count; $i++) { $verCount++; $verMB += ($sorted[$i].Length / 1MB) }
            }

            # 3) 30일+ 오래된 파일 빠른 집계
            $cut = (Get-Date).AddDays(-30)
            $oldCount = 0; $oldMB = 0.0
            foreach ($f in $scan.Files) {
                if ($f.LastWriteTime -lt $cut) { $oldCount++; $oldMB += ($f.Length / 1MB) }
            }
            $sw.Stop()
            return @{
                ok = $true; totalFiles = $totalFiles; scanSec = [math]::Round($sw.Elapsed.TotalSeconds, 1);
                recommendedCount = $recRows.Count; recommendedMB = $recMB; recommendedPaths = $recPaths;
                dupCount = $dupCount; dupMB = [math]::Round($dupMB, 1);
                verCount = $verCount; verMB = [math]::Round($verMB, 1);
                junkCount = $junkCount; junkMB = [math]::Round($junkMB, 1);
                oldCount = $oldCount; oldMB = [math]::Round($oldMB, 1)
            }
        }
        '/api/scan' {
            $root = [string]$Body.root
            if (-not $root -or -not [IO.Directory]::Exists($root)) { throw '유효한 폴더 경로가 아닙니다.' }
            if ($script:txtRoot.Text -ne $root) { $script:txtRoot.Text = $root; $script:Cache = $null }
            $mode = [string]$Body.mode
            switch ($mode) {
                'batch'      { Run-Batch }
                'duplicates' { Find-Duplicates }
                'versions'   { Find-Versions }
                'copynames'  { Find-CopyNames }
                'old30'      { Find-OldDays 30 }
                'old3y'      { Find-Old }
                'large'      { Find-Large }
                'junk'       { Find-Junk }
                'emptydirs'  { Find-EmptyDirs }
                'broken'     {
                    $null = Start-Template '빈 파일 / 깨진 바로가기' '크기가 0바이트인 빈 파일과 대상이 사라진 깨진 바로가기(.lnk)를 찾습니다.'
                    $scan = Get-Scan $root
                    $wsh = $null
                    try { $wsh = New-Object -ComObject WScript.Shell } catch {}
                    $script:table.BeginLoadData()
                    try {
                        foreach ($f in $scan.Files) {
                            if ($f.Length -eq 0) {
                                $r = $script:table.NewRow()
                                $r['선택'] = $true; $r['그룹'] = '0바이트 빈 파일'; $r['이름'] = $f.Name
                                $r['폴더'] = $f.DirectoryName; $r['크기(MB)'] = 0.0; $r['크기(바이트)'] = 0
                                $r['수정일'] = $f.LastWriteTime; $r['비고'] = '내용 없는 빈 파일 (0B)'
                                $r['이동할 위치'] = ''; $r['전체경로'] = $f.FullName
                                [void]$script:table.Rows.Add($r)
                            }
                        }
                        # .lnk 파일은 일반 문서 스캔에서 제외되므로 안전하게 별도 열거
                        if ($wsh) {
                            $stk = [Collections.Generic.Stack[IO.DirectoryInfo]]::new()
                            $stk.Push([IO.DirectoryInfo]::new($root))
                            while ($stk.Count -gt 0) {
                                $curD = $stk.Pop()
                                try {
                                    foreach ($lf in $curD.GetFiles('*.lnk')) {
                                        try {
                                            $sc = $wsh.CreateShortcut($lf.FullName)
                                            $tp = [string]$sc.TargetPath
                                            if ($tp -and -not [IO.File]::Exists($tp) -and -not [IO.Directory]::Exists($tp)) {
                                                $r = $script:table.NewRow()
                                                $r['선택'] = $true; $r['그룹'] = '깨진 바로가기'; $r['이름'] = $lf.Name
                                                $r['폴더'] = $lf.DirectoryName; $r['크기(MB)'] = [math]::Round($lf.Length / 1MB, 3)
                                                $r['크기(바이트)'] = $lf.Length; $r['수정일'] = $lf.LastWriteTime
                                                $r['비고'] = "대상 없음: $tp"; $r['이동할 위치'] = ''; $r['전체경로'] = $lf.FullName
                                                [void]$script:table.Rows.Add($r)
                                            }
                                        } catch {}
                                    }
                                    foreach ($sd in $curD.GetDirectories()) {
                                        if (($sd.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
                                        if ($script:SkipNames -contains $sd.Name) { continue }
                                        if ($sd.Name.StartsWith('_삭제예정')) { continue }
                                        $stk.Push($sd)
                                    }
                                } catch {}
                            }
                        }
                    } finally {
                        $script:table.EndLoadData()
                        if ($wsh) { try { [Runtime.InteropServices.Marshal]::ReleaseComObject($wsh) | Out-Null } catch {} }
                    }
                    Set-Status "빈 파일 / 깨진 바로가기 $($script:table.Rows.Count)건 발견"
                }
                'pii'        { Find-SensitiveInfo }
                'plandocs'   { Plan-Docs }
                'planphotos' { Plan-Photos }
                default      { Run-Batch }
            }
            return @{
                ok = $true; title = [string]$script:LastTemplate; desc = [string]$script:LastDesc;
                status = [string]$script:WebLastStatus; rows = (Convert-TableToWebRows)
            }
        }
        '/api/preview' {
            $p = [string]$Body.path
            if (-not $p -or -not [IO.File]::Exists($p)) { return @{ ok = $true; text = '미리보기 없음 (일반 파일 또는 폴더)' } }
            $fi = [IO.FileInfo]::new($p)
            $ext = $fi.Extension.ToLowerInvariant()
            if ($ext -eq '.zip') {
                try {
                    Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction SilentlyContinue
                    $za = [IO.Compression.ZipFile]::OpenRead($p)
                    try {
                        $entries = @($za.Entries | Where-Object { $_.Name })
                        $totBytes = [long]0
                        foreach ($en in $entries) { $totBytes += $en.Length }
                        $sb = [Text.StringBuilder]::new()
                        [void]$sb.AppendLine("[ZIP 압축 파일 안쪽 목록] 총 $($entries.Count)개 파일 ($([math]::Round($totBytes/1MB,2)) MB)")
                        [void]$sb.AppendLine(('─' * 44))
                        $lim = [math]::Min($entries.Count, 180)
                        for ($i = 0; $i -lt $lim; $i++) {
                            $en = $entries[$i]
                            $sz = if ($en.Length -ge 1MB) { "$([math]::Round($en.Length/1MB,1)) MB" } else { "$([math]::Round($en.Length/1KB,1)) KB" }
                            [void]$sb.AppendLine("$($en.FullName)  ($sz)")
                        }
                        if ($entries.Count -gt $lim) { [void]$sb.AppendLine("... 외 $($entries.Count - $lim)개 파일") }
                        return @{ ok = $true; text = $sb.ToString() }
                    } finally { $za.Dispose() }
                } catch {
                    return @{ ok = $true; text = "ZIP 파일을 읽을 수 없습니다: $($_.Exception.Message)" }
                }
            }
            if ($script:SensitiveDocExts -notcontains $ext) {
                return @{ ok = $true; text = '문서(HWP, HWPX, DOCX, XLSX, PPTX, PDF, TXT) 및 ZIP 압축 파일 미리보기를 지원합니다.' }
            }
            $txt = Read-DocumentText $fi
            if (-not $txt) { $txt = '(추출된 텍스트 없음)' }
            elseif ($txt.Length -gt 2400) { $txt = $txt.Substring(0, 2400) + "`r`n..." }
            return @{ ok = $true; text = $txt }
        }
        '/api/quarantine' {
            $root = [string]$Body.root
            $paths = @($Body.paths)
            if (-not $paths.Count) { throw '선택된 항목이 없습니다.' }
            $script:txtRoot.Text = $root
            $set = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
            foreach ($p in $paths) { [void]$set.Add([string]$p) }
            foreach ($r in $script:table.Rows) { $r['선택'] = $set.Contains([string]$r['전체경로']) }
            $before = $paths.Count
            Action-ToTrashFolder
            return @{ ok = $true; moved = $before; message = [string]$script:WebLastMsg }
        }
        '/api/undo' {
            if ($Body.root) { $script:txtRoot.Text = [string]$Body.root }
            $script:WebLastMsg = ''
            Action-Undo
            return @{ ok = $true; message = if ($script:WebLastMsg) { $script:WebLastMsg } else { '마지막 이동 작업을 되돌렸습니다.' } }
        }
        '/api/organize' {
            if ($Body.root) { $script:txtRoot.Text = [string]$Body.root }
            $items = @($Body.items)
            if (-not $items.Count) { throw '분류 이동할 항목이 없습니다.' }
            $set = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
            foreach ($it in $items) { [void]$set.Add([string]$it.path) }
            foreach ($r in $script:table.Rows) { $r['선택'] = $set.Contains([string]$r['전체경로']) }
            Action-Organize
            return @{ ok = $true; moved = $items.Count }
        }
        '/api/export-csv' {
            $desk = [Environment]::GetFolderPath('DesktopDirectory')
            $outPath = Join-Path $desk ('파일정리_목록_' + (Get-Date -Format 'yyyyMMdd_HHmmss') + '.csv')
            $rows = @($Body.rows)
            $csvLines = @($rows | Select-Object @{N='그룹';E={$_.group}},@{N='파일명';E={$_.name}},@{N='크기(MB)';E={$_.sizeMB}},@{N='수정일';E={$_.modified}},@{N='안내';E={$_.note}},@{N='전체경로';E={$_.fullPath}} | ConvertTo-Csv -NoTypeInformation)
            [IO.File]::WriteAllText($outPath, ($csvLines -join "`r`n"), [Text.UTF8Encoding]::new($true))
            return @{ ok = $true; path = $outPath }
        }
        '/api/diff-pairs' {
            $root = [string]$Body.root
            $pairs = Get-AutoDiffPairs $root
            $arr = @($pairs | ForEach-Object { @{ label=$_.Label; oldPath=$_.OldPath; newPath=$_.NewPath } })
            return @{ ok = $true; pairs = $arr }
        }
        '/api/diff' {
            $l = [string]$Body.leftPath; $r = [string]$Body.rightPath
            if (-not ([IO.File]::Exists($l) -and [IO.File]::Exists($r))) { throw '비교할 두 파일을 모두 선택해 주세요.' }
            $res = Compare-DocumentTexts $l $r
            $lines = @($res.Lines | ForEach-Object { @{ kind=$_.Kind; leftNo=$_.LeftNo; rightNo=$_.RightNo; text=$_.Text } })
            return @{
                ok = $true; added = $res.Added; removed = $res.Removed; equal = $res.Equal;
                similarity = $res.Similarity; lines = $lines
            }
        }
        '/api/diff-export' {
            $res = Compare-DocumentTexts ([string]$Body.leftPath) ([string]$Body.rightPath)
            $desk = [Environment]::GetFolderPath('DesktopDirectory')
            $outPath = Join-Path $desk ('문서비교_' + (Get-Date -Format 'yyyyMMdd_HHmmss') + '.html')
            Export-DiffHtml $res $outPath
            return @{ ok = $true; path = $outPath }
        }
        '/api/handover' {
            $script:Cancel = $false
            $res = New-HandoverPackage -SourceRoot ([string]$Body.sourceRoot) -DestBase ([string]$Body.destBase) -Title ([string]$Body.title) -Owner ([string]$Body.owner) -Dept ([string]$Body.dept) -Receiver ([string]$Body.receiver) -Approver ([string]$Body.approver) -ExcludeDuplicates ([bool]$Body.excludeDuplicates) -SeparateOldVersions ([bool]$Body.separateOldVersions)
            return @{
                ok = $true; packageDir = $res.PackageDir; hwpxPath = [string]$res.HwpxPath; htmlPath = [string]$res.HtmlPath;
                copied = $res.Copied; oldSeparated = $res.OldSeparated; dupSkipped = $res.DupSkipped;
                totalMB = [math]::Round($res.TotalBytes / 1MB, 2)
            }
        }
        '/api/license/activate' {
            $res = Save-OfflineLicense ([string]$Body.code)
            if (-not $res.Valid) { throw $res.Reason }
            return @{ ok = $true; license = @{ valid=$true; name=$res.Name; email=$res.Email } }
        }
        '/api/widget' {
            $act = [string]$Body.action
            if ($Body.charId) { Set-ActiveCharacter ([string]$Body.charId) }
            if ($act -eq 'toggle') {
                if ($script:WpfWidget) { Stop-DesktopWidget } else { Show-DesktopWidget }
            }
            return @{ ok = $true; widgetOn = [bool]($null -ne $script:WpfWidget) }
        }
        '/api/native-tool' {
            if ($Body.root) { $script:txtRoot.Text = [string]$Body.root }
            switch ([string]$Body.tool) {
                'backup'     { Show-UpgradeBackup }
                'restore'    { Show-PcRestore }
                'quarantine' { Show-QuarantineManager }
            }
            return @{ ok = $true }
        }
        '/api/folder-sizes' {
            $root = [string]$Body.root
            if (-not $root -or -not [IO.Directory]::Exists($root)) { throw '유효한 폴더 경로가 아닙니다.' }
            if ($script:txtRoot.Text -ne $root) { $script:txtRoot.Text = $root; $script:Cache = $null }
            $scan = Get-Scan $root
            $rootNorm = $root.TrimEnd('\')
            $map = @{}
            $totalBytes = [long]0
            $totalFiles = 0
            foreach ($f in $scan.Files) {
                $totalBytes += $f.Length
                $totalFiles++
                $dir = $f.DirectoryName.TrimEnd('\')
                if ($dir.Equals($rootNorm, [StringComparison]::OrdinalIgnoreCase)) {
                    $key = '__ROOT__'
                    $label = '(현재 폴더 바로 아래 파일)'
                    $fullP = $rootNorm
                    $isRoot = $true
                } else {
                    $rel = $dir.Substring($rootNorm.Length).TrimStart('\')
                    $topName = ($rel -split '\\')[0]
                    $key = $topName.ToLowerInvariant()
                    $label = $topName
                    $fullP = Join-Path $rootNorm $topName
                    $isRoot = $false
                }
                if (-not $map.ContainsKey($key)) {
                    $map[$key] = @{ name = $label; fullPath = $fullP; bytes = [long]0; fileCount = 0; isRootFiles = $isRoot }
                }
                $map[$key].bytes += $f.Length
                $map[$key].fileCount++
            }
            $list = @($map.Values | Sort-Object { $_.bytes } -Descending | ForEach-Object {
                $pct = if ($totalBytes -gt 0) { [math]::Round(($_.bytes * 100.0) / $totalBytes, 1) } else { 0.0 }
                @{
                    name = $_.name; fullPath = $_.fullPath;
                    sizeMB = [math]::Round($_.bytes / 1MB, 2);
                    fileCount = $_.fileCount; pct = $pct; isRootFiles = $_.isRootFiles
                }
            })
            return @{
                ok = $true; root = $rootNorm;
                totalMB = [math]::Round($totalBytes / 1MB, 2);
                totalFiles = $totalFiles; folders = $list
            }
        }
        '/api/rename-preview' {
            $root = [string]$Body.root
            if (-not $root -or -not [IO.Directory]::Exists($root)) { throw '유효한 폴더 경로가 아닙니다.' }
            $includeSub = [bool]$Body.includeSub
            $ruleDate = [bool]$Body.ruleDatePrefix
            $ruleStrip = [bool]$Body.ruleStripNoise
            $ruleNum = [bool]$Body.ruleNumbering
            $findTxt = [string]$Body.findText
            $repTxt = [string]$Body.replaceText
            $extFilter = ([string]$Body.extFilter).Trim().ToLowerInvariant()

            $files = if ($includeSub) {
                @((Get-Scan $root).Files)
            } else {
                try { @([IO.DirectoryInfo]::new($root).GetFiles() | Sort-Object Name) } catch { @() }
            }
            if ($extFilter) {
                $exts = @($extFilter -split '[,;\s]+' | Where-Object { $_ } | ForEach-Object { if ($_.StartsWith('.')) { $_ } else { '.' + $_ } })
                if ($exts.Count -gt 0) {
                    $files = @($files | Where-Object { $exts -contains $_.Extension.ToLowerInvariant() })
                }
            }

            $rows = [Collections.Generic.List[object]]::new()
            $usedByDir = @{}
            $padWidth = [math]::Max(2, ([string]$files.Count).Length)
            $seq = 0
            foreach ($f in $files) {
                $seq++
                $base = [IO.Path]::GetFileNameWithoutExtension($f.Name)
                $ext  = $f.Extension
                $newBase = $base

                if ($ruleStrip) {
                    $newBase = [regex]::Replace($newBase, '\s*[-_]?\s*복사본(\s*\(\d+\))?', '')
                    $newBase = [regex]::Replace($newBase, '\s*\(\d+\)\s*$', '')
                    $newBase = [regex]::Replace($newBase, '([_\-\s]+(진짜최종|최종본|최종|수정본|수정|final|v\d+))+$', '', 'IgnoreCase')
                    $newBase = $newBase.Trim(' ', '_', '-')
                }
                if ($findTxt) {
                    $newBase = $newBase.Replace($findTxt, $repTxt)
                }
                if ($ruleDate) {
                    if ($newBase -notmatch '^\d{8}[_\-\s]' -and $newBase -notmatch '^\d{4}-\d{2}-\d{2}[_\-\s]') {
                        $newBase = $f.LastWriteTime.ToString('yyyyMMdd') + '_' + $newBase
                    }
                }
                if ($ruleNum) {
                    $prefix = $seq.ToString().PadLeft($padWidth, '0') + '_'
                    if (-not $newBase.StartsWith($prefix)) { $newBase = $prefix + $newBase }
                }
                # 윈도우 금지 문자 제거
                $newBase = [regex]::Replace($newBase, '[\\/:*?"<>|]', '_').Trim()
                if (-not $newBase) { $newBase = $base }
                $cand = $newBase + $ext
                if ($cand -ceq $f.Name) { continue }

                $dirKey = $f.DirectoryName.ToLowerInvariant()
                if (-not $usedByDir.ContainsKey($dirKey)) {
                    $usedByDir[$dirKey] = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
                }
                $uSet = $usedByDir[$dirKey]
                $finalName = $cand
                $n = 2
                while ($uSet.Contains($finalName) -or ([IO.File]::Exists((Join-Path $f.DirectoryName $finalName)) -and -not $finalName.Equals($f.Name, [StringComparison]::OrdinalIgnoreCase))) {
                    $finalName = "${newBase}_${n}${ext}"
                    $n++
                }
                [void]$uSet.Add($finalName)
                $rows.Add(@{
                    oldName = $f.Name; newName = $finalName; dir = $f.DirectoryName;
                    fullPath = $f.FullName; modified = $f.LastWriteTime.ToString('yyyy-MM-dd')
                })
            }
            return @{ ok = $true; totalScanned = $files.Count; rows = @($rows) }
        }
        '/api/rename-apply' {
            $items = @($Body.items)
            if (-not $items.Count) { throw '변경할 항목을 선택해 주세요.' }
            $log = [Collections.Generic.List[object]]::new()
            $renamed = 0
            foreach ($it in $items) {
                $src = [string]$it.fullPath
                $nn  = [string]$it.newName
                if (-not $src -or -not $nn -or -not [IO.File]::Exists($src)) { continue }
                $dir = [IO.Path]::GetDirectoryName($src)
                $dst = Join-Path $dir $nn
                if ($src.Equals($dst, [StringComparison]::OrdinalIgnoreCase)) { continue }
                if ([IO.File]::Exists($dst)) { continue }
                [IO.File]::Move($src, $dst)
                $log.Add(@{ from = $src; to = $dst })
                $renamed++
            }
            if ($log.Count -gt 0) { $script:LastRenameLog = @($log); $script:Cache = $null }
            return @{ ok = $true; renamed = $renamed; canUndo = ($log.Count -gt 0) }
        }
        '/api/rename-undo' {
            if (-not $script:LastRenameLog -or $script:LastRenameLog.Count -eq 0) {
                throw '되돌릴 이름 변경 기록이 없습니다.'
            }
            $restored = 0
            for ($i = $script:LastRenameLog.Count - 1; $i -ge 0; $i--) {
                $entry = $script:LastRenameLog[$i]
                if ([IO.File]::Exists($entry.to) -and -not [IO.File]::Exists($entry.from)) {
                    [IO.File]::Move($entry.to, $entry.from)
                    $restored++
                }
            }
            $script:LastRenameLog = @()
            $script:Cache = $null
            return @{ ok = $true; restored = $restored }
        }
        '/api/export-pii-report' {
            $desk = [Environment]::GetFolderPath('DesktopDirectory')
            $nowStr = Get-Date -Format 'yyyy-MM-dd HH:mm'
            $outPath = Join-Path $desk ('보안점검_개인정보_보고서_' + (Get-Date -Format 'yyyyMMdd_HHmmss') + '.csv')
            $rows = @($Body.rows)
            $csvLines = @($rows | Select-Object `
                @{N='점검일시';E={$nowStr}}, `
                @{N='점검자';E={$env:USERNAME}}, `
                @{N='검출구분';E={$_.group}}, `
                @{N='파일명';E={$_.name}}, `
                @{N='크기(MB)';E={$_.sizeMB}}, `
                @{N='수정일';E={$_.modified}}, `
                @{N='검출내용';E={$_.note}}, `
                @{N='전체경로';E={$_.fullPath}} | ConvertTo-Csv -NoTypeInformation)
            [IO.File]::WriteAllText($outPath, ($csvLines -join "`r`n"), [Text.UTF8Encoding]::new($true))
            return @{ ok = $true; path = $outPath; count = $rows.Count }
        }
        '/api/export-tree' {
            $root = [string]$Body.root
            $fmt  = ([string]$Body.format).ToLowerInvariant()
            if (-not $root -or -not [IO.Directory]::Exists($root)) { throw '유효한 폴더 경로가 아닙니다.' }
            $scan = Get-Scan $root
            $rootNorm = $root.TrimEnd('\')
            $desk = [Environment]::GetFolderPath('DesktopDirectory')
            $ts = Get-Date -Format 'yyyyMMdd_HHmmss'
            if ($fmt -eq 'csv') {
                $outPath = Join-Path $desk "폴더목록_${ts}.csv"
                $csvLines = @($scan.Files | Sort-Object FullName | Select-Object `
                    @{N='상대경로';E={$_.FullName.Substring($rootNorm.Length).TrimStart('\')}}, `
                    @{N='파일명';E={$_.Name}}, `
                    @{N='확장자';E={$_.Extension.ToLowerInvariant()}}, `
                    @{N='크기(MB)';E={[math]::Round($_.Length/1MB,3)}}, `
                    @{N='수정일';E={$_.LastWriteTime.ToString('yyyy-MM-dd HH:mm')}}, `
                    @{N='전체경로';E={$_.FullName}} | ConvertTo-Csv -NoTypeInformation)
                [IO.File]::WriteAllText($outPath, ($csvLines -join "`r`n"), [Text.UTF8Encoding]::new($true))
                return @{ ok = $true; path = $outPath; count = $scan.Files.Count }
            } else {
                $outPath = Join-Path $desk "폴더구조_${ts}.txt"
                $sb = [Text.StringBuilder]::new()
                $totBytes = [long]0
                foreach ($f in $scan.Files) { $totBytes += $f.Length }
                [void]$sb.AppendLine("폴더 구조 보고서: $rootNorm")
                [void]$sb.AppendLine("생성일시: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') | 총 파일: $($scan.Files.Count)개 | 총 용량: $([math]::Round($totBytes/1MB,2)) MB")
                [void]$sb.AppendLine(('=' * 60))
                $grouped = $scan.Files | Group-Object DirectoryName | Sort-Object Name
                foreach ($g in $grouped) {
                    $relDir = $g.Name.TrimEnd('\').Substring($rootNorm.Length).TrimStart('\')
                    if (-not $relDir) { $relDir = '(루트 폴더)' }
                    $dirMB = [math]::Round((($g.Group | Measure-Object Length -Sum).Sum) / 1MB, 2)
                    [void]$sb.AppendLine("")
                    [void]$sb.AppendLine("[$relDir] ($($g.Count)개, $dirMB MB)")
                    foreach ($f in ($g.Group | Sort-Object Name)) {
                        $sz = if ($f.Length -ge 1MB) { "$([math]::Round($f.Length/1MB,1)) MB" } else { "$([math]::Round($f.Length/1KB,1)) KB" }
                        [void]$sb.AppendLine("  ├─ $($f.Name)  [$sz | $($f.LastWriteTime.ToString('yyyy-MM-dd'))]")
                    }
                }
                [IO.File]::WriteAllText($outPath, $sb.ToString(), [Text.UTF8Encoding]::new($true))
                return @{ ok = $true; path = $outPath; count = $scan.Files.Count }
            }
        }
        '/api/folder-diff' {
            $lRoot = [string]$Body.leftRoot
            $rRoot = [string]$Body.rightRoot
            if (-not $lRoot -or -not [IO.Directory]::Exists($lRoot)) { throw '왼쪽(기준) 폴더 경로가 올바르지 않습니다.' }
            if (-not $rRoot -or -not [IO.Directory]::Exists($rRoot)) { throw '오른쪽(비교) 폴더 경로가 올바르지 않습니다.' }
            $lNorm = $lRoot.TrimEnd('\'); $rNorm = $rRoot.TrimEnd('\')
            $lScan = Get-SingleRootScan $lNorm
            $rScan = Get-SingleRootScan $rNorm
            $lMap = @{}; foreach ($f in $lScan.Files) { $rel = $f.FullName.Substring($lNorm.Length).TrimStart('\'); $lMap[$rel.ToLowerInvariant()] = @{ rel=$rel; fi=$f } }
            $rMap = @{}; foreach ($f in $rScan.Files) { $rel = $f.FullName.Substring($rNorm.Length).TrimStart('\'); $rMap[$rel.ToLowerInvariant()] = @{ rel=$rel; fi=$f } }
            $allKeys = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
            foreach ($k in $lMap.Keys) { [void]$allKeys.Add($k) }
            foreach ($k in $rMap.Keys) { [void]$allKeys.Add($k) }
            $rows = [Collections.Generic.List[object]]::new()
            $cntL = 0; $cntR = 0; $cntD = 0; $cntS = 0
            foreach ($k in ($allKeys | Sort-Object)) {
                $inL = $lMap.ContainsKey($k); $inR = $rMap.ContainsKey($k)
                if ($inL -and -not $inR) {
                    $cntL++; $fi = $lMap[$k].fi
                    $rows.Add(@{ status='left_only'; relPath=$lMap[$k].rel; leftSizeMB=[math]::Round($fi.Length/1MB,2); rightSizeMB=$null; leftMod=$fi.LastWriteTime.ToString('yyyy-MM-dd HH:mm'); rightMod=''; leftPath=$fi.FullName; rightPath='' })
                } elseif (-not $inL -and $inR) {
                    $cntR++; $fi = $rMap[$k].fi
                    $rows.Add(@{ status='right_only'; relPath=$rMap[$k].rel; leftSizeMB=$null; rightSizeMB=[math]::Round($fi.Length/1MB,2); leftMod=''; rightMod=$fi.LastWriteTime.ToString('yyyy-MM-dd HH:mm'); leftPath=''; rightPath=$fi.FullName })
                } else {
                    $fl = $lMap[$k].fi; $fr = $rMap[$k].fi
                    $sameSize = ($fl.Length -eq $fr.Length)
                    $sameTime = ([math]::Abs(($fl.LastWriteTime - $fr.LastWriteTime).TotalSeconds) -le 2)
                    if ($sameSize -and $sameTime) {
                        $cntS++
                    } else {
                        $cntD++
                        $rows.Add(@{ status='diff'; relPath=$lMap[$k].rel; leftSizeMB=[math]::Round($fl.Length/1MB,2); rightSizeMB=[math]::Round($fr.Length/1MB,2); leftMod=$fl.LastWriteTime.ToString('yyyy-MM-dd HH:mm'); rightMod=$fr.LastWriteTime.ToString('yyyy-MM-dd HH:mm'); leftPath=$fl.FullName; rightPath=$fr.FullName })
                    }
                }
            }
            return @{
                ok = $true; leftCount = $lScan.Files.Count; rightCount = $rScan.Files.Count;
                leftOnly = $cntL; rightOnly = $cntR; modified = $cntD; same = $cntS;
                rows = @($rows)
            }
        }
        '/api/create-shortcut' {
            Load-WidgetPrefs
            $cid = if ($Body.charId -and $script:CharacterMap.Contains([string]$Body.charId)) { [string]$Body.charId } else { [string]$script:CurrentCharId }
            if (-not $script:CharacterMap.Contains($cid)) { $cid = 'folder' }
            $cInfo = $script:CharacterMap[$cid]
            $desk = [Environment]::GetFolderPath('DesktopDirectory')
            $icoDir = Join-Path $env:LOCALAPPDATA 'OfflineFileCleaner'
            if (-not [IO.Directory]::Exists($icoDir)) { [void][IO.Directory]::CreateDirectory($icoDir) }
            $icoPath = Join-Path $icoDir ("icon_${cid}.ico")
            # 선택한 캐릭터 128x128 PNG를 Windows 표준 PNG-in-ICO 포맷으로 직접 변환 (캐시 충돌 방지)
            if ($cInfo -and $cInfo.B64) {
                $png = [Convert]::FromBase64String($cInfo.B64)
                $ms = [IO.MemoryStream]::new()
                $bw = [IO.BinaryWriter]::new($ms)
                $bw.Write([uint16]0)        # reserved
                $bw.Write([uint16]1)        # type: 1 = ICO
                $bw.Write([uint16]1)        # image count
                $bw.Write([byte]128)        # width
                $bw.Write([byte]128)        # height
                $bw.Write([byte]0)          # color count
                $bw.Write([byte]0)          # reserved
                $bw.Write([uint16]1)        # planes
                $bw.Write([uint16]32)       # bpp
                $bw.Write([uint32]$png.Length)
                $bw.Write([uint32]22)       # offset = 6 + 16
                $bw.Write($png)
                $bw.Flush()
                [IO.File]::WriteAllBytes($icoPath, $ms.ToArray())
                $bw.Dispose(); $ms.Dispose()
            } elseif ($script:AppIcoB64 -and $script:AppIcoB64 -ne '__APP_ICO_B64__') {
                [IO.File]::WriteAllBytes($icoPath, [Convert]::FromBase64String($script:AppIcoB64))
            }
            $psExe = Join-Path $PSHOME 'powershell.exe'
            $targetPs1 = if ($script:EntryScript -and [IO.File]::Exists($script:EntryScript)) { $script:EntryScript } else { throw '실행 스크립트 경로를 찾을 수 없습니다.' }
            $wsh = New-Object -ComObject WScript.Shell
            try {
                $sc1 = $wsh.CreateShortcut((Join-Path $desk '업무망 파일정리 도우미.lnk'))
                $sc1.TargetPath = $psExe
                $sc1.Arguments = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -STA -File `"$targetPs1`""
                $sc1.WorkingDirectory = [IO.Path]::GetDirectoryName($targetPs1)
                $sc1.WindowStyle = 7
                if ([IO.File]::Exists($icoPath)) { $sc1.IconLocation = "$icoPath,0" }
                $sc1.Description = '업무망 파일정리 도우미 (오프라인)'
                $sc1.Save()

                $sc2 = $wsh.CreateShortcut((Join-Path $desk '파일정리 캐릭터 위젯.lnk'))
                $sc2.TargetPath = $psExe
                $sc2.Arguments = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -STA -File `"$targetPs1`" -WidgetOnly"
                $sc2.WorkingDirectory = [IO.Path]::GetDirectoryName($targetPs1)
                $sc2.WindowStyle = 7
                if ([IO.File]::Exists($icoPath)) { $sc2.IconLocation = "$icoPath,0" }
                $sc2.Description = '바탕화면 파일정리 캐릭터 위젯 단독 실행'
                $sc2.Save()
            } finally {
                [Runtime.InteropServices.Marshal]::ReleaseComObject($wsh) | Out-Null
            }
            return @{ ok = $true; charName = $cInfo.Name; message = "바탕화면에 [$($cInfo.Name)] 아이콘으로 바로가기 2개를 만들었습니다." }
        }
        '/api/cancel' {
            $script:Cancel = $true
            return @{ ok = $true }
        }
        default { throw "알 수 없는 요청: $Path" }
    }
}

function Start-WebAppServer {
    Initialize-WebEngineBridge
    if ($BuildOnly) { return }

    if ($CreateShortcut) {
        try {
            $res = Handle-WebApiRequest '/api/create-shortcut' @{}
            [Windows.Forms.MessageBox]::Show($res.message, '바로가기 생성 완료', 'OK', 'Information') | Out-Null
        } catch {
            [Windows.Forms.MessageBox]::Show($_.Exception.Message, '바로가기 생성 오류', 'OK', 'Error') | Out-Null
        }
        return
    }

    # 단독 위젯 모드 (-WidgetOnly): 네이티브 WPF Dispatcher로 0ms 지연 부드러운 드래그/호버 실행
    if ($WidgetOnly) {
        try {
            Show-DesktopWidget
            if ($script:WpfWidget) {
                [Windows.Threading.Dispatcher]::Run()
            }
        } finally {
            Stop-DesktopWidget
        }
        return
    }

    # 기본 실행 시 바탕화면 캐릭터 위젯 자동 ON
    try { Show-DesktopWidget } catch {}

    $htmlBytes = [Convert]::FromBase64String($script:WebAppHtmlB64)
    $port = Get-FreeLoopbackPort
    $prefix = "http://127.0.0.1:$port/"
    $script:WebAppUrl = $prefix
    $listener = [System.Net.HttpListener]::new()
    $listener.Prefixes.Add($prefix)
    $listener.Start()

    $browserProc = $null
    try {
        $exe = Find-AppBrowserExe
        if ($exe) {
            $profDir = Join-Path $env:TEMP 'OfflineFileCleanerEdgeApp'
            $args = "--app=$prefix --window-size=1380,860 --user-data-dir=`"$profDir`" --no-first-run --disable-features=msEdgeSidebarV2"
            $browserProc = Start-Process -FilePath $exe -ArgumentList $args -PassThru
        } else {
            Start-Process $prefix
        }

        $swStart = [Diagnostics.Stopwatch]::StartNew()
        $servedAny = $false
        $running = $true
        while ($running -and $listener.IsListening) {
            $ctxTask = $listener.GetContextAsync()
            while (-not $ctxTask.IsCompleted) {
                if ($script:WpfWidget) { Invoke-WpfDoEvents }
                if ($browserProc -and $browserProc.HasExited) {
                    if (-not $servedAny -or $swStart.Elapsed.TotalSeconds -lt 8) {
                        # Edge 멀티프로세스 인계로 초기 프로세스가 바로 종료된 경우 서버를 끄지 않고 /api/shutdown 비콘으로 종료
                        $browserProc = $null
                    } else {
                        $running = $false; break
                    }
                }
                Start-Sleep -Milliseconds 12
            }
            if (-not $running) { break }
            $ctx = $ctxTask.GetAwaiter().GetResult()
            $req = $ctx.Request
            $resp = $ctx.Response
            $path = $req.Url.AbsolutePath
            try {
                if ($path -eq '/' -or $path -eq '/index.html') {
                    $servedAny = $true
                    Send-HttpBytes $resp $htmlBytes 'text/html; charset=utf-8'
                } elseif ($path -eq '/favicon.ico') {
                    $icoBytes = if ($script:AppIcoB64 -and $script:AppIcoB64 -ne '__APP_ICO_B64__') { [Convert]::FromBase64String($script:AppIcoB64) } else { [byte[]]@() }
                    Send-HttpBytes $resp $icoBytes 'image/x-icon'
                } elseif ($path -eq '/api/shutdown') {
                    Send-HttpJson $resp @{ ok = $true }
                    $running = $false
                } elseif ($path.StartsWith('/api/')) {
                    $body = Read-HttpJsonBody $req
                    $result = Handle-WebApiRequest $path $body
                    Send-HttpJson $resp $result
                } else {
                    Send-HttpJson $resp @{ ok = $false; error = 'Not Found' } 404
                }
            } catch {
                try { Send-HttpJson $resp @{ ok = $false; error = $_.Exception.Message } 200 } catch {}
            }
        }
    } finally {
        try { $listener.Stop(); $listener.Close() } catch {}
        Stop-DesktopWidget
        Reset-SimilaritySession
        Stop-PdfWorker
    }
}

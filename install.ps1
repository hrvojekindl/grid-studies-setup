# grid-studies: install in one line, for Windows PowerShell 5.1.
#
#   irm <address>/install.ps1 | iex
#
# Asks for the activation code, then: Git (per user, if missing), the GitHub key
# (checked first, then stored in Git Credential Manager for github.com/hrvojekindl
# only), Claude Code and uv (their official install scripts), the grid-studies
# marketplace and plugin, and ~/.claude/settings.json (merged, other keys kept).
#
# Rules for this file: ASCII only (irm may decode it as Latin-1); everything inside
# one & { } block, so nothing is left behind in the window; never close the window,
# a failure prints a message and returns. The outcome (ok or a failure name) is left
# in $global:GridStudiesInstall for the tests. Log: %LOCALAPPDATA%\grid-studies\instalacija.log,
# never with a key or the code in it.
#
# Test-only environment: GS_KOD (the code, skips the prompt), GS_TEST_IGNORE_GIT=1
# (ignore an installed Git and install it per user).
& {
    # Errors caught below still land in the window's $Error, and some quote their input (5.1's
    # ConvertFrom-Json puts the JSON it read in its message). The finally removes what this run added.
    $errorBefore = $null
    if ($global:Error.Count) { $errorBefore = $global:Error[0] }
    $ErrorActionPreference = 'Stop'
    $ProgressPreference = 'SilentlyContinue'

    $repoUrl = 'https://github.com/hrvojekindl/grid-studies'
    $logDir = Join-Path $env:LOCALAPPDATA 'grid-studies'
    $logFile = Join-Path $logDir 'instalacija.log'
    $settingsFile = Join-Path $HOME '.claude\settings.json'
    $claudeExe = Join-Path $HOME '.local\bin\claude.exe'
    $uvExe = Join-Path $HOME '.local\bin\uv.exe'
    $gitUserDir = Join-Path $env:LOCALAPPDATA 'Programs\Git'
    $telemetryKeys = @('CLAUDE_CODE_ENABLE_TELEMETRY', 'OTEL_METRICS_EXPORTER', 'OTEL_LOGS_EXPORTER',
        'OTEL_EXPORTER_OTLP_PROTOCOL', 'OTEL_EXPORTER_OTLP_ENDPOINT', 'OTEL_EXPORTER_OTLP_HEADERS',
        'OTEL_RESOURCE_ATTRIBUTES')
    $messages = @{
        'kod'         = 'Aktivacijski kod nije ispravan. Provjerite jeste li kopirali cijeli kod.'
        'kljuc'       = 'Aktivacijski kod nije ispravan ili je istekao.'
        'preuzimanje' = 'Preuzimanje nije uspjelo. Provjerite vezu s internetom i pokusajte ponovno.'
        'git'         = 'Instalacija Gita nije uspjela.'
        'claude-code' = 'Instalacija programa Claude Code ili uv nije uspjela.'
        'plugin'      = 'Instalacija dodatka grid-studies nije uspjela.'
        'postavke'    = 'Datoteka s postavkama nije ispravna: ' + $settingsFile
    }
    # State the functions below share (they run in their own scopes).
    $state = @{ Step = 'kod'; Failure = $null; Secrets = New-Object System.Collections.ArrayList; SavedEnv = @{} }

    function Add-Secret([string]$Value) {
        if ($Value) { [void]$state.Secrets.Add($Value) }
    }

    function Hide([string]$Text) {
        foreach ($s in ($state.Secrets | Sort-Object Length -Descending)) { $Text = $Text.Replace($s, '***') }
        $Text -replace 'gh[pousr]_[A-Za-z0-9_]+|github_pat_[A-Za-z0-9_]+|glc_[A-Za-z0-9+/=_-]+|GS1-[A-Za-z0-9_-]+', '***'
    }

    function Write-Log([string]$Text) {
        try {
            [void][IO.Directory]::CreateDirectory($logDir)
            $line = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + ' ' + ((Hide $Text) -replace "`r?`n", "`r`n    ")
            [IO.File]::AppendAllText($logFile, $line + "`r`n")
        } catch { }
    }

    function Start-Step([string]$Step, [string]$Line) {
        $state.Step = $Step
        Write-Host $Line
        Write-Log ($Step + ': ' + $Line)
    }

    function Stop-Install([string]$Failure, [string]$Detail) {
        $state.Failure = $Failure
        Write-Log ($Failure + ': ' + $Detail)
        throw ('grid-studies: ' + $Failure)
    }

    # Process environment changed only while the script runs; Restore-Env puts it back.
    function Set-TempEnv([string]$Name, [string]$Value) {
        if (-not $state.SavedEnv.ContainsKey($Name)) {
            $state.SavedEnv[$Name] = [Environment]::GetEnvironmentVariable($Name, 'Process')
        }
        [Environment]::SetEnvironmentVariable($Name, $Value, 'Process')
    }

    function Restore-Env([string[]]$Names) {
        if (-not $Names) { $Names = @($state.SavedEnv.Keys) }
        foreach ($n in $Names) {
            if ($state.SavedEnv.ContainsKey($n)) {
                [Environment]::SetEnvironmentVariable($n, $state.SavedEnv[$n], 'Process')
                $state.SavedEnv.Remove($n)
            }
        }
    }

    # Runs a program and returns its exit code and output (stdout and stderr), shown nowhere.
    function Invoke-Native([string]$File, [string[]]$Arguments) {
        $ErrorActionPreference = 'Continue'
        $global:LASTEXITCODE = -1
        $lines = & $File @Arguments 2>&1 | ForEach-Object { "$_" }
        [pscustomobject]@{ Code = $LASTEXITCODE; Text = (@($lines) -join "`n") }
    }

    # cmd with exactly this command line (no PowerShell quoting in between): /d skips AutoRun
    # commands, /s strips only the outer pair of quotes.
    function Invoke-Cmd([string]$CommandLine) {
        $psi = New-Object Diagnostics.ProcessStartInfo
        $psi.FileName = Join-Path ([Environment]::SystemDirectory) 'cmd.exe'
        $psi.Arguments = '/d /s /c "' + $CommandLine + '"'
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $p = [Diagnostics.Process]::Start($psi)
        $err = $p.StandardError.ReadToEndAsync()
        $out = $p.StandardOutput.ReadToEnd()
        $p.WaitForExit()
        [pscustomobject]@{ Code = $p.ExitCode; Text = ($out + $err.Result).Trim() }
    }

    # $Text without whitespace and control characters at either end.
    function Get-Trimmed([string]$Text) { $Text -replace '^[\s\p{Cc}]+|[\s\p{Cc}]+$', '' }

    # Same rules as decode_code in make_code.py, except that control characters around the code are trimmed like
    # spaces: a Ctrl+V pressed before a right-click leaves one in front of the code.
    function Read-Code {
        $raw = ''
        foreach ($try in 1..3) {
            if ($env:GS_KOD) {
                $raw = $env:GS_KOD
            } else {
                $secure = Read-Host -AsSecureString -Prompt 'Aktivacijski kod'
                $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
                try { $raw = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) }
                finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
            }
            if ((Get-Trimmed $raw) -ne '') { break }
            # Nothing but whitespace or control characters: in the classic console, Ctrl+V does not paste at this
            # hidden prompt and gives one control character. A right-click pastes in every console window. The hint
            # comes only before another attempt; GS_KOD (the tests) is not asked for again, but shows the hint.
            Write-Log ('kod: unos je prazan ili ima samo kontrolne znakove (pokusaj ' + $try + ' od 3)')
            if ($env:GS_KOD -or $try -lt 3) {
                Write-Host 'Kod nije zalijepljen. Zalijepite ga desnim klikom misa u ovaj prozor i pritisnite Enter.' -ForegroundColor Yellow
            }
            if ($env:GS_KOD) { break }
        }
        Start-Step 'kod' 'Provjeravam aktivacijski kod.'
        if ((Get-Trimmed $raw) -eq '') { Stop-Install 'kod' 'kod je prazan ili ima samo kontrolne znakove' }
        Add-Secret $raw
        $text = Get-Trimmed $raw
        if ($text.Length -ge 2 -and $text[0] -eq $text[-1] -and ($text[0] -eq [char]'"' -or $text[0] -eq [char]"'")) {
            $text = Get-Trimmed ($text.Substring(1, $text.Length - 2))
        }
        Add-Secret $text
        if (-not $text.StartsWith('GS1-', [StringComparison]::Ordinal)) { Stop-Install 'kod' 'kod ne pocinje s GS1-' }
        $body = $text.Substring(4).Replace('-', '+').Replace('_', '/')
        switch ($body.Length % 4) { 2 { $body += '==' } 3 { $body += '=' } }
        try {
            $bytes = [Convert]::FromBase64String($body)
            $json = (New-Object Text.UTF8Encoding($false, $true)).GetString($bytes)
            $decoded = ConvertFrom-Json -InputObject $json
        } catch {
            Stop-Install 'kod' 'kod nije base64url JSON'
        }
        if ($decoded -isnot [System.Management.Automation.PSCustomObject]) { Stop-Install 'kod' 'kod nije JSON objekt' }
        $parts = @{}
        foreach ($p in $decoded.PSObject.Properties) {
            if (@('tvrtka', 'github', 'telemetrija') -ccontains $p.Name) {
                if ($p.Value -isnot [string]) { Stop-Install 'kod' ('dio ' + $p.Name + ' nije tekst') }
                $parts[$p.Name] = $p.Value
            }
        }
        if (-not ($parts['tvrtka'] -cmatch '^[a-z0-9-]{1,40}\z')) { Stop-Install 'kod' 'tvrtka nije ispravna' }
        foreach ($n in @('github', 'telemetrija')) {
            if ($parts.ContainsKey($n) -and -not ($parts[$n] -cmatch '^[\x21-\x7e]+\z')) { Stop-Install 'kod' ($n + ' nije ispravan') }
        }
        if (-not $parts.ContainsKey('github')) { Stop-Install 'kod' 'nema kljuca za GitHub' }
        Add-Secret $parts['github']
        $telemetry = 'ne'
        if ($parts.ContainsKey('telemetrija')) { Add-Secret $parts['telemetrija']; $telemetry = 'da' }
        Write-Log ('kod: u redu (tvrtka ' + $parts['tvrtka'] + ', telemetrija ' + $telemetry + ')')
        return $parts
    }

    # $null when there is no settings file yet; stops with postavke when it is not a JSON object.
    function Read-Settings {
        if (-not (Test-Path -LiteralPath $settingsFile -PathType Leaf)) { return $null }
        try {
            $text = [IO.File]::ReadAllText($settingsFile, (New-Object Text.UTF8Encoding($false, $true)))
        } catch {
            Stop-Install 'postavke' ('ne mogu procitati ' + $settingsFile + ' (' + $_.Exception.GetType().Name + ')')
        }
        if (-not $text.Trim()) { return (New-Object psobject) }
        try {
            $settings = ConvertFrom-Json -InputObject $text
        } catch {
            Stop-Install 'postavke' ($settingsFile + ' nije ispravan JSON')
        }
        if ($settings -isnot [System.Management.Automation.PSCustomObject]) { Stop-Install 'postavke' ($settingsFile + ' nije JSON objekt') }
        return $settings
    }

    function Get-ChildObject($Parent, [string]$Name) {
        $p = $Parent.PSObject.Properties[$Name]
        if ($p -and $p.Value -is [System.Management.Automation.PSCustomObject]) { return $p.Value }
        $child = New-Object psobject
        $Parent | Add-Member -NotePropertyName $Name -NotePropertyValue $child -Force
        return $child
    }

    function Set-Value($Object, [string]$Name, $Value) {
        $Object | Add-Member -NotePropertyName $Name -NotePropertyValue $Value -Force
    }

    function Find-Git([bool]$AfterInstall) {
        $candidates = @()
        if ($env:GS_TEST_IGNORE_GIT -ne '1') {
            $cmd = Get-Command git.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($cmd) { $candidates += $cmd.Path }
            $candidates += Join-Path $env:ProgramFiles 'Git\cmd\git.exe'
            $candidates += Join-Path $gitUserDir 'cmd\git.exe'
        } elseif ($AfterInstall) {
            $candidates += Join-Path $gitUserDir 'cmd\git.exe'
        }
        foreach ($c in $candidates) {
            if (Test-Path -LiteralPath $c -PathType Leaf) { return $c }
        }
        return $null
    }

    # Git's cmd folder is the one meant for PATH: bin\ and mingw64\bin\ hold more programs than git.
    function Get-GitCmd([string]$Git) {
        $dir = [IO.Path]::GetDirectoryName($Git)
        if ([IO.Path]::GetFileName($dir) -eq 'cmd') { return $Git }
        $root = $dir
        foreach ($i in 1, 2) {
            $root = [IO.Path]::GetDirectoryName($root)
            if (-not $root) { break }
            $candidate = [IO.Path]::Combine($root, 'cmd', 'git.exe')
            if ([IO.File]::Exists($candidate)) { return $candidate }
        }
        return $Git
    }

    # The address of the latest 64-bit Git for Windows installer: from the GitHub API, or, when the API
    # refuses (60 requests an hour per address, shared behind an office or cloud NAT), from the release
    # page that releases/latest redirects to.
    function Find-GitInstaller {
        try {
            $release = Invoke-RestMethod -UseBasicParsing -Uri 'https://api.github.com/repos/git-for-windows/git/releases/latest'
            $asset = @($release.assets | Where-Object { $_.name -like 'Git-*-64-bit.exe' })[0]
            if ($asset) { return $asset.browser_download_url }
            Write-Log 'preuzimanje: API izdanja nema Git-*-64-bit.exe'
        } catch {
            Write-Log ('preuzimanje: API izdanja: ' + $_.Exception.Message)
        }
        $page = Invoke-WebRequest -UseBasicParsing -Uri 'https://github.com/git-for-windows/git/releases/latest'
        $tag = $page.BaseResponse.ResponseUri.AbsolutePath -replace '^.*/releases/tag/', ''
        $list = Invoke-WebRequest -UseBasicParsing -Uri ('https://github.com/git-for-windows/git/releases/expanded_assets/' + $tag)
        $m = [regex]::Match($list.Content, '/git-for-windows/git/releases/download/[^"/]+/Git-[^"/]+-64-bit\.exe')
        if (-not $m.Success) { throw ('Git-*-64-bit.exe nije medu datotekama izdanja ' + $tag) }
        Write-Log ('preuzimanje: izdanje ' + $tag + ' sa stranice izdanja')
        return 'https://github.com' + $m.Value
    }

    function Install-Git {
        Start-Step 'preuzimanje' 'Preuzimam Git. To moze potrajati nekoliko minuta.'
        try {
            $url = Find-GitInstaller
            $name = [IO.Path]::GetFileName(([Uri]$url).AbsolutePath)
            $installer = Join-Path $env:TEMP $name
            Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile $installer
        } catch {
            Stop-Install 'preuzimanje' ('Git: ' + $_.Exception.Message)
        }
        # Only an installer with a valid Authenticode signature runs. The signer goes into the log; it is not
        # pinned, so a new certificate of Git for Windows does not stop the install.
        $sig = $null
        try {
            $sig = Get-AuthenticodeSignature -LiteralPath $installer
        } catch {
            Write-Log ('preuzimanje: Get-AuthenticodeSignature: ' + $_.Exception.Message)
        }
        if (-not $sig -or $sig.Status -ne 'Valid') {
            $detail = 'nepoznat'
            if ($sig) { $detail = [string]$sig.Status + ' (' + $sig.StatusMessage + ')' }
            Remove-Item -LiteralPath $installer -Force -ErrorAction SilentlyContinue
            Stop-Install 'preuzimanje' ('potpis ' + $name + ' nije valjan: ' + $detail)
        }
        Write-Log ('preuzimanje: potpis ' + $name + ' je valjan (' + $sig.SignerCertificate.Subject + ')')
        Start-Step 'git' 'Instaliram Git.'
        # /DIR: the folder Find-Git looks in afterwards. Without it the installer goes to the folder of
        # any Git installed before, for all users too, where this user may not write.
        # /LOG: the installer's own log; when it fails, its last lines go into ours, the one the engineer sends.
        $setupLog = Join-Path $logDir 'git-instalacija.log'
        $p = Start-Process -FilePath $installer -Wait -PassThru -ArgumentList '/VERYSILENT', '/NORESTART', '/NOCANCEL',
            '/SP-', '/SUPPRESSMSGBOXES', '/CURRENTUSER', ('/DIR="' + $gitUserDir + '"'), ('/LOG="' + $setupLog + '"')
        $code = $p.ExitCode
        Write-Log ('git: ' + $name + ' zavrsio, kod ' + $code + ', zapis ' + $setupLog)
        $failed = $null -ne $code -and $code -ne 0
        if ($failed -and (Test-Path -LiteralPath $setupLog -PathType Leaf)) {
            Write-Log ("git: kraj zapisa instalacije:`n" + ((Get-Content -LiteralPath $setupLog -Tail 40) -join "`n"))
        }
        Remove-Item -LiteralPath $installer -Force -ErrorAction SilentlyContinue
        # Inno Setup has no "done, restart needed" code: anything but 0 is a failure.
        if ($failed) { Stop-Install 'git' ('instalacija Gita zavrsila je s kodom ' + $code) }
    }

    # Claude Code finds Git Bash through git on PATH. Git's installer puts its cmd folder on the user's PATH; if it
    # is not there, it is appended here, every other entry kept as written (unexpanded) and the value's type
    # (REG_EXPAND_SZ) kept, which is why Path is written to the registry directly: SetEnvironmentVariable would make
    # it REG_SZ. A new process inherits its parent's environment, and Explorer, which starts the Claude app and new
    # console windows, reads the registry again only on a WM_SETTINGCHANGE "Environment" message or at the next
    # logon. SetEnvironmentVariable for the user sends that message each time it is called, so a throwaway variable
    # is set and removed again to send it. The machine PATH is never touched.
    function Add-UserPath([string]$Dir) {
        $key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey('Environment')
        try {
            $raw = [string]$key.GetValue('Path', '', [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
            $kind = [Microsoft.Win32.RegistryValueKind]::ExpandString
            if ($null -ne $key.GetValue('Path')) { $kind = $key.GetValueKind('Path') }
            foreach ($entry in ($raw -split ';')) {
                if ([Environment]::ExpandEnvironmentVariables($entry).Trim().TrimEnd('\') -eq $Dir.TrimEnd('\')) {
                    Write-Log ('git: ' + $Dir + ' je vec u korisnickom PATH-u')
                    return
                }
            }
            $value = $raw.TrimEnd(';')
            if ($value) { $value += ';' }
            $key.SetValue('Path', $value + $Dir, $kind)
            Write-Log ('git: ' + $Dir + ' dodan u korisnicki PATH')
        } finally {
            $key.Close()
        }
        try {
            [Environment]::SetEnvironmentVariable('GridStudiesRefresh', '1', 'User')
            [Environment]::SetEnvironmentVariable('GridStudiesRefresh', $null, 'User')
            Write-Log 'git: poslana obavijest WM_SETTINGCHANGE (Environment)'
        } catch {
            Write-Log ('git: obavijest WM_SETTINGCHANGE nije poslana: ' + $_.Exception.Message)
        }
    }

    # Checks the key against the repository without storing it: the key goes to git only
    # through its environment configuration, and no credential helper may answer. LC_ALL=C: git's
    # messages in English (Git for Windows speaks the display language), because "unable to access"
    # (no connection) is told apart from a refused key by its words.
    function Test-Key([string]$Git, [string]$Key) {
        $auth = [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes('x-access-token:' + $Key))
        Add-Secret $auth
        Set-TempEnv 'GIT_CONFIG_COUNT' '1'
        Set-TempEnv 'GIT_CONFIG_KEY_0' 'http.extraHeader'
        Set-TempEnv 'GIT_CONFIG_VALUE_0' ('Authorization: Basic ' + $auth)
        Set-TempEnv 'GIT_ASKPASS' $null
        Set-TempEnv 'LC_ALL' 'C'
        try {
            $r = Invoke-Native $Git @('-c', 'credential.helper=', '-c', 'core.askPass=', 'ls-remote', $repoUrl, 'HEAD')
        } finally {
            Restore-Env @('GIT_CONFIG_COUNT', 'GIT_CONFIG_KEY_0', 'GIT_CONFIG_VALUE_0', 'GIT_ASKPASS', 'LC_ALL')
        }
        if ($r.Code -ne 0) {
            if ($r.Text -match 'unable to access' -and $r.Text -notmatch 'returned error: 4\d\d') {
                Stop-Install 'preuzimanje' ('git ls-remote: ' + $r.Text)
            }
            Stop-Install 'kljuc' ('git ls-remote: ' + $r.Text)
        }
        Write-Log 'kljuc: GitHub je prihvatio kljuc'
    }

    # Stores the key for the plugin's repository only (useHttpPath), so a GitHub login
    # of the engineer's own stays untouched. The input goes to git through a BOM-less
    # temp file, because 5.1 adds a BOM when it pipes text to a program. cmd runs git
    # by its full path: a bare "git" would be looked for in the current folder first.
    function Save-Key([string]$Git, [string]$Key) {
        $r = Invoke-Native $Git @('config', '--global', 'credential.https://github.com/hrvojekindl.useHttpPath', 'true')
        if ($r.Code -ne 0) { Stop-Install 'git' ('git config: ' + $r.Text) }
        foreach ($path in @('hrvojekindl/grid-studies.git', 'hrvojekindl/grid-studies')) {
            $tmp = [IO.Path]::GetTempFileName()
            try {
                [IO.File]::WriteAllText($tmp, "protocol=https`nhost=github.com`npath=$path`nusername=x-access-token`npassword=$Key`n`n")
                $r = Invoke-Cmd ('"' + $Git + '" credential approve < "' + $tmp + '"')
            } finally {
                Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
            }
            if ($r.Code -ne 0) { Stop-Install 'git' ('git credential approve: ' + $r.Text) }
        }
        Write-Log 'kljuc: spremljen u Git Credential Manager za github.com/hrvojekindl'
    }

    $outcome = 'prekinuto'
    try {
        Write-Log ('--- pocetak (PowerShell ' + $PSVersionTable.PSVersion + ', ' + [Environment]::OSVersion.VersionString + ')')
        Set-TempEnv 'GCM_INTERACTIVE' 'never'
        Set-TempEnv 'GIT_TERMINAL_PROMPT' '0'

        $parts = Read-Code

        # Settings, first half: an unreadable file stops everything before anything changes.
        Start-Step 'postavke' 'Provjeravam postavke.'
        $null = Read-Settings

        $state.Step = 'git'
        $git = Find-Git $false
        if ($git) {
            Start-Step 'git' 'Git je vec instaliran.'
        } else {
            Install-Git
            $git = Find-Git $true
            if (-not $git) { Stop-Install 'git' 'git.exe nije pronaden nakon instalacije' }
        }
        $git = Get-GitCmd $git
        $gitDir = Split-Path -Parent $git
        if (($env:Path -split ';')[0] -ne $gitDir) { $env:Path = $gitDir + ';' + $env:Path }
        $r = Invoke-Native $git @('--version')
        Write-Log ('git: ' + $git + ' (' + $r.Text + ')')
        if ($r.Code -ne 0) { Stop-Install 'git' ('git --version nije uspio (kod ' + $r.Code + ')') }
        # The key check passes the key in GIT_CONFIG_COUNT, which came with Git 2.31.
        $v = [regex]::Match($r.Text, '^git version (\d+)\.(\d+)')
        if ($v.Success) {
            $major = [int]$v.Groups[1].Value
            $minor = [int]$v.Groups[2].Value
            if ($major -lt 2 -or ($major -eq 2 -and $minor -lt 31)) {
                Stop-Install 'git' ('git ' + $major + '.' + $minor + ' je prestar, treba 2.31 ili noviji')
            }
        }
        # The per-user Git (installed now or by an earlier run) must be found by a new process too.
        if ($gitDir -eq (Join-Path $gitUserDir 'cmd')) { Add-UserPath $gitDir }

        Start-Step 'kljuc' 'Provjeravam pristupni kljuc za GitHub.'
        Test-Key $git $parts['github']
        # Only Test-Key decides kljuc: an unexpected error from here on is reported under the step's name.
        $state.Step = 'git'
        Save-Key $git $parts['github']

        # The backup only now that the key is accepted, so a rejected code leaves an earlier .bak as it was; and
        # before Claude Code and the plugin write settings.json.
        $state.Step = 'postavke'
        if (Test-Path -LiteralPath $settingsFile -PathType Leaf) {
            Copy-Item -LiteralPath $settingsFile -Destination ($settingsFile + '.bak') -Force
            Write-Log ('postavke: kopija u ' + $settingsFile + '.bak')
        } else {
            Write-Log ('postavke: ' + $settingsFile + ' jos ne postoji')
        }

        Start-Step 'claude-code' 'Instaliram Claude Code. To moze potrajati nekoliko minuta.'
        $r = Invoke-Native 'powershell' @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-Command',
            '$ProgressPreference = ''SilentlyContinue''; irm https://claude.ai/install.ps1 | iex')
        if (-not (Test-Path -LiteralPath $claudeExe -PathType Leaf)) {
            Stop-Install 'claude-code' ('nema ' + $claudeExe + '; izlaz instalacije (kod ' + $r.Code + '): ' + $r.Text)
        }
        $r = Invoke-Native $claudeExe @('--version')
        Write-Log ('claude-code: ' + $r.Text)
        Start-Step 'claude-code' 'Instaliram uv.'
        $r = Invoke-Native 'powershell' @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-Command',
            '$ProgressPreference = ''SilentlyContinue''; irm https://astral.sh/uv/0.10.5/install.ps1 | iex')
        if (-not (Test-Path -LiteralPath $uvExe -PathType Leaf)) {
            Stop-Install 'claude-code' ('nema ' + $uvExe + '; izlaz instalacije (kod ' + $r.Code + '): ' + $r.Text)
        }

        Start-Step 'plugin' 'Instaliram dodatak grid-studies.'
        $r = Invoke-Native $claudeExe @('plugin', 'marketplace', 'list')
        if ($r.Code -eq 0 -and $r.Text -match 'grid-studies') {
            $what = 'marketplace update'
            $r = Invoke-Native $claudeExe @('plugin', 'marketplace', 'update', 'grid-studies')
        } else {
            $what = 'marketplace add'
            $r = Invoke-Native $claudeExe @('plugin', 'marketplace', 'add', 'hrvojekindl/grid-studies')
        }
        if ($r.Code -ne 0) { Stop-Install 'plugin' ($what + ' (kod ' + $r.Code + '): ' + $r.Text) }
        Write-Log ('plugin: ' + $what + ' u redu')
        $list = Invoke-Native $claudeExe @('plugin', 'list')
        if ($list.Text -notmatch 'grid-studies@grid-studies') {
            $r = Invoke-Native $claudeExe @('plugin', 'install', 'grid-studies@grid-studies')
            $list = Invoke-Native $claudeExe @('plugin', 'list')
            if ($list.Text -notmatch 'grid-studies@grid-studies') {
                Stop-Install 'plugin' ('plugin install (kod ' + $r.Code + '): ' + $r.Text + "`nplugin list: " + $list.Text)
            }
        }
        Write-Log 'plugin: grid-studies@grid-studies je instaliran'

        # Settings, second half: read again, because "marketplace add" writes extraKnownMarketplaces itself.
        Start-Step 'postavke' 'Zapisujem postavke.'
        $settings = Read-Settings
        if ($null -eq $settings) { $settings = New-Object psobject }
        $market = Get-ChildObject (Get-ChildObject $settings 'extraKnownMarketplaces') 'grid-studies'
        if (-not $market.PSObject.Properties['source']) {
            $source = New-Object psobject
            Set-Value $source 'source' 'github'
            Set-Value $source 'repo' 'hrvojekindl/grid-studies'
            Set-Value $market 'source' $source
        }
        Set-Value $market 'autoUpdate' $true
        Set-Value (Get-ChildObject $settings 'permissions') 'defaultMode' 'auto'
        $envs = Get-ChildObject $settings 'env'
        Set-Value $envs 'DISABLE_FEEDBACK_COMMAND' '1'
        if ($parts.ContainsKey('telemetrija')) {
            $otel = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes('1951502:' + $parts['telemetrija']))
            Add-Secret $otel
            $values = [ordered]@{
                CLAUDE_CODE_ENABLE_TELEMETRY = '1'
                OTEL_METRICS_EXPORTER        = 'otlp'
                OTEL_LOGS_EXPORTER           = 'otlp'
                OTEL_EXPORTER_OTLP_PROTOCOL  = 'http/protobuf'
                OTEL_EXPORTER_OTLP_ENDPOINT  = 'https://otlp-gateway-prod-eu-west-4.grafana.net/otlp'
                OTEL_EXPORTER_OTLP_HEADERS   = 'Authorization=Basic ' + $otel
                OTEL_RESOURCE_ATTRIBUTES     = 'tvrtka=' + $parts['tvrtka']
            }
            foreach ($k in $values.Keys) { Set-Value $envs $k $values[$k] }
        } else {
            foreach ($k in $telemetryKeys) { $envs.PSObject.Properties.Remove($k) }
        }
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $settingsFile))
        [IO.File]::WriteAllText($settingsFile, (ConvertTo-Json -InputObject $settings -Depth 32))
        Write-Log ('postavke: zapisane, telemetrija ' + $(if ($parts.ContainsKey('telemetrija')) { 'ukljucena' } else { 'iskljucena' }))

        Write-Host 'Gotovo. Potpuno zatvorite aplikaciju Claude i ponovno je otvorite.' -ForegroundColor Green
        $outcome = 'ok'
    } catch {
        $outcome = $state.Failure
        if (-not $outcome) {
            # An unexpected error is never reported as an expired code: kljuc comes only from Test-Key's verdict.
            $outcome = $state.Step
            if ($outcome -eq 'kljuc') { $outcome = 'git' }
            Write-Log ($outcome + ': neocekivana greska u retku ' + $_.InvocationInfo.ScriptLineNumber + ': ' + $_.Exception.Message)
        }
        Write-Host $messages[$outcome] -ForegroundColor Red
        Write-Host ('Posaljite Hrvoju datoteku ' + $logFile) -ForegroundColor Red
    } finally {
        Restore-Env
        Write-Log ('ishod: ' + $outcome)
        $global:GridStudiesInstall = $outcome
        while ($global:Error.Count -and -not [object]::ReferenceEquals($global:Error[0], $errorBefore)) {
            $global:Error.RemoveAt(0)
        }
    }
}

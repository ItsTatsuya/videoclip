# Videoclip installer for Windows PowerShell 5.1+ / PowerShell 7.
# Run again to update. Preferences remain outside the plugin directory.
# Installs the latest GitHub release after checking it against the release's SHA256SUMS.
# A fresh install asks for a few settings; -Defaults skips the questions.
# -SkipFfmpeg is intended for offline installer tests or externally managed dependencies.
param(
    [string]$ConfigDir,
    [switch]$SkipFfmpeg,
    [switch]$Defaults
)

& {
    $ErrorActionPreference = 'Stop'

    $ffmpegPackageId = 'Gyan.FFmpeg.Shared'
    $ffmpegArchiveUri = 'https://www.gyan.dev/ffmpeg/builds/ffmpeg-release-essentials.zip'

    function Test-FfmpegExecutable {
        param([string]$Path)

        if (-not $Path -or -not (Test-Path -LiteralPath $Path -PathType Leaf)) {
            return $false
        }
        try {
            $output = & $Path '-version' 2>&1
            return ($LASTEXITCODE -eq 0 -and (($output -join "`n") -match '(?im)^ffmpeg version'))
        } catch {
            return $false
        }
    }

    function Normalize-InstallerPath {
        param([string]$Path)

        $normalized = $Path.Trim().Trim('"')
        try { $normalized = [IO.Path]::GetFullPath($normalized) } catch { }
        while ($normalized.Length -gt 3 -and
                ($normalized.EndsWith([char]92) -or $normalized.EndsWith([char]47))) {
            $normalized = $normalized.Substring(0, $normalized.Length - 1)
        }
        return $normalized
    }

    function Test-SameInstallerPath {
        param(
            [string]$Left,
            [string]$Right
        )
        if (-not $Left -or -not $Right) { return $false }
        return (Normalize-InstallerPath $Left) -ieq (Normalize-InstallerPath $Right)
    }

    function Get-FfmpegExecutable {
        param([string]$AdditionalRoot)

        # OnPath is true when PATH already resolves FFmpeg, so the installer leaves PATH alone.
        foreach ($commandName in @('ffmpeg.exe', 'ffmpeg')) {
            $command = Get-Command $commandName -CommandType Application -ErrorAction SilentlyContinue |
                Select-Object -First 1
            if ($command -and (Test-FfmpegExecutable $command.Path)) {
                return @{ Path = $command.Path; OnPath = $true }
            }
        }

        $candidates = @()
        $knownPaths = @()
        if ($env:ProgramData) {
            $knownPaths += Join-Path $env:ProgramData 'chocolatey\bin\ffmpeg.exe'
        }
        if ($env:USERPROFILE) {
            $knownPaths += Join-Path $env:USERPROFILE 'scoop\shims\ffmpeg.exe'
        }
        if ($env:LOCALAPPDATA) {
            $knownPaths += Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Links\ffmpeg.exe'
        }
        if ($env:ProgramFiles) {
            $knownPaths += Join-Path $env:ProgramFiles 'ffmpeg\bin\ffmpeg.exe'
            $knownPaths += Join-Path $env:ProgramFiles 'FFmpeg\bin\ffmpeg.exe'
        }
        if (${env:ProgramFiles(x86)}) {
            $knownPaths += Join-Path ${env:ProgramFiles(x86)} 'ffmpeg\bin\ffmpeg.exe'
            $knownPaths += Join-Path ${env:ProgramFiles(x86)} 'FFmpeg\bin\ffmpeg.exe'
        }
        if ($AdditionalRoot) { $knownPaths += $AdditionalRoot }

        foreach ($knownPath in $knownPaths) {
            if (Test-Path -LiteralPath $knownPath -PathType Leaf) {
                $candidates += $knownPath
            } elseif (Test-Path -LiteralPath $knownPath -PathType Container) {
                $candidates += Get-ChildItem -LiteralPath $knownPath -Filter 'ffmpeg.exe' -File -Recurse -ErrorAction SilentlyContinue |
                    Select-Object -ExpandProperty FullName
            }
        }

        # A portable winget package may not update the current process PATH.
        if ($env:LOCALAPPDATA) {
            $wingetPackages = Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Packages'
            if (Test-Path -LiteralPath $wingetPackages -PathType Container) {
                # Only FFmpeg's own packages; other packages may bundle ffmpeg.exe beside unrelated tools.
                $candidates += Get-ChildItem -LiteralPath $wingetPackages -Directory -Filter 'Gyan.FFmpeg*' -ErrorAction SilentlyContinue |
                    Get-ChildItem -Filter 'ffmpeg.exe' -File -Recurse -ErrorAction SilentlyContinue |
                    Select-Object -ExpandProperty FullName
            }
        }

        foreach ($candidate in $candidates) {
            if (Test-FfmpegExecutable $candidate) { return @{ Path = $candidate; OnPath = $false } }
        }
        return $null
    }

    function Test-PersistedPathEntry {
        param([string]$Directory)

        foreach ($scope in @('User', 'Machine')) {
            $value = [Environment]::GetEnvironmentVariable('Path', $scope)
            if (-not $value) { continue }
            foreach ($entry in $value -split ';') {
                if (Test-SameInstallerPath ([Environment]::ExpandEnvironmentVariables($entry)) $Directory) { return $true }
            }
        }
        return $false
    }

    function Add-FfmpegToUserPath {
        param([string]$Directory)

        if (-not (Test-Path -LiteralPath $Directory -PathType Container)) {
            throw "FFmpeg directory does not exist: $Directory"
        }
        $Directory = Normalize-InstallerPath $Directory
        $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
        $userEntries = if ($userPath) { $userPath -split ';' } else { @() }
        $inUserPath = $false
        foreach ($entry in $userEntries) {
            if (Test-SameInstallerPath $entry $Directory) {
                $inUserPath = $true
                break
            }
        }
        if (-not $inUserPath) {
            $newUserPath = if ($userPath) { "$userPath;$Directory" } else { $Directory }
            [Environment]::SetEnvironmentVariable('Path', $newUserPath, 'User')
            Write-Host "Added FFmpeg to the user PATH: $Directory"
        }

        $processEntries = if ($env:Path) { $env:Path -split ';' } else { @() }
        $inProcessPath = $false
        foreach ($entry in $processEntries) {
            if (Test-SameInstallerPath $entry $Directory) {
                $inProcessPath = $true
                break
            }
        }
        if (-not $inProcessPath) {
            $env:Path = if ($env:Path) { "$Directory;$env:Path" } else { $Directory }
        }
    }

    function Refresh-ProcessPath {
        $values = @(
            [Environment]::GetEnvironmentVariable('Path', 'Process'),
            [Environment]::GetEnvironmentVariable('Path', 'User'),
            [Environment]::GetEnvironmentVariable('Path', 'Machine')
        )
        $entries = @()
        foreach ($value in $values) {
            if ($value) { $entries += $value -split ';' }
        }
        $env:Path = ($entries | Where-Object { $_ }) -join ';'
    }

    function Install-FfmpegFromArchive {
        param([string]$InstallRoot)

        $temporary = Join-Path ([IO.Path]::GetTempPath()) ('videoclip-ffmpeg-' + [guid]::NewGuid().ToString('N'))
        try {
            New-Item -ItemType Directory -Path $temporary | Out-Null
            $zip = Join-Path $temporary 'ffmpeg.zip'
            Write-Host "Downloading FFmpeg from $ffmpegArchiveUri..."
            [Net.ServicePointManager]::SecurityProtocol =
                [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
            Invoke-WebRequest -UseBasicParsing -Uri $ffmpegArchiveUri -OutFile $zip
            $checksumFile = Join-Path $temporary 'ffmpeg.zip.sha256'
            Invoke-WebRequest -UseBasicParsing -Uri "$ffmpegArchiveUri.sha256" -OutFile $checksumFile
            $expected = ((Get-Content -LiteralPath $checksumFile -Raw).Trim() -split '\s+')[0]
            $actual = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash
            if ($actual -ine $expected) {
                throw "The FFmpeg download failed its SHA-256 check (expected $expected, got $actual)."
            }
            New-Item -ItemType Directory -Force -Path $InstallRoot | Out-Null
            Expand-Archive -LiteralPath $zip -DestinationPath $InstallRoot -Force
        } finally {
            if (Test-Path -LiteralPath $temporary) {
                Remove-Item -LiteralPath $temporary -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
        return Get-FfmpegExecutable -AdditionalRoot $InstallRoot
    }

    function Test-CanPrompt {
        if ($Defaults -or [Console]::IsInputRedirected -or -not [Environment]::UserInteractive) { return $false }
        return -not ([Environment]::GetCommandLineArgs() | Where-Object { $_ -like '-NonI*' })
    }

    function Read-Choice {
        param([string]$Prompt, [string]$Default, [string[]]$Allowed)

        while ($true) {
            $answer = (Read-Host "$Prompt [$Default]").Trim()
            if (-not $answer) { return $Default }
            if (-not $Allowed -or $Allowed -contains $answer.ToLowerInvariant()) {
                return $(if ($Allowed) { $answer.ToLowerInvariant() } else { $answer })
            }
            Write-Host "Enter one of: $($Allowed -join ', ')"
        }
    }

    function Read-InstallSettings {
        Write-Host ''
        Write-Host 'Set up Videoclip. Press Enter to keep a default; change anything later with p in mpv.'
        $settings = [ordered]@{}
        $settings.video_folder_path = Read-Choice 'Folder for video clips' '~/Videos'
        $settings.audio_folder_path = Read-Choice 'Folder for audio clips' '~/Music'
        $settings.video_format = Read-Choice 'Video format (mp4, vp9, vp8)' 'mp4' @('mp4', 'vp9', 'vp8')
        if ($settings.video_format -eq 'mp4') {
            $gpus = @(Get-CimInstance Win32_VideoController -ErrorAction SilentlyContinue |
                ForEach-Object { $_.Name } | Where-Object { $_ -match 'NVIDIA|AMD|Radeon|Intel' })
            if ($gpus) { Write-Host "Graphics: $($gpus -join ', ')" }
            $settings.video_encoder = Read-Choice 'Encoder: cpu, or gpu (falls back to cpu if unsupported)' 'cpu' @('cpu', 'gpu')
        }
        $settings.video_height = Read-Choice 'Video height (240, 360, 480, 720, 1080, 1440, 2160)' '480' `
            @('240', '360', '480', '720', '1080', '1440', '2160')
        Write-Host ''
        return $settings
    }

    function Write-InstallConfig {
        param([string]$Template, [string]$Destination, [System.Collections.IDictionary]$Settings)

        $lines = foreach ($line in Get-Content -LiteralPath $Template -Encoding UTF8) {
            $key = ($line -split '=', 2)[0]
            if ($line -match '^[a-z_]+=' -and $Settings.Contains($key)) { "$key=$($Settings[$key])" } else { $line }
        }
        [IO.File]::WriteAllLines($Destination, [string[]]$lines, (New-Object Text.UTF8Encoding $false))
    }

    function Ensure-Ffmpeg {
        Refresh-ProcessPath
        $ffmpeg = Get-FfmpegExecutable
        if (-not $ffmpeg) {
            $winget = Get-Command winget.exe -CommandType Application -ErrorAction SilentlyContinue
            if ($winget) {
                Write-Host 'FFmpeg was not found. Installing it with winget...'
                try {
                    & $winget.Path install --id $ffmpegPackageId --exact --source winget `
                        --accept-source-agreements --accept-package-agreements --disable-interactivity
                    if ($LASTEXITCODE -ne 0) {
                        Write-Warning "winget exited with code $LASTEXITCODE. Trying the portable fallback."
                    }
                } catch {
                    Write-Warning "winget could not install FFmpeg: $($_.Exception.Message)"
                }
                Refresh-ProcessPath
                $ffmpeg = Get-FfmpegExecutable
            }
        }

        if (-not $ffmpeg) {
            if (-not $env:LOCALAPPDATA) {
                throw 'FFmpeg is required, but LOCALAPPDATA is unavailable for the portable fallback.'
            }
            $installRoot = Join-Path $env:LOCALAPPDATA 'videoclip\ffmpeg'
            try {
                $ffmpeg = Install-FfmpegFromArchive -InstallRoot $installRoot
            } catch {
                throw "FFmpeg is required for stream copy and the FFmpeg backend, but installation failed. Install FFmpeg manually and put it on PATH. $($_.Exception.Message)"
            }
        }

        if (-not $ffmpeg) {
            throw 'FFmpeg installation finished without a usable ffmpeg.exe.'
        }
        $directory = Split-Path -Parent $ffmpeg.Path
        if (-not $ffmpeg.OnPath) {
            Add-FfmpegToUserPath -Directory $directory
        } elseif (-not (Test-PersistedPathEntry $directory)) {
            Write-Warning "FFmpeg at $($ffmpeg.Path) is only on this session's PATH. Add $directory to your PATH if mpv cannot find FFmpeg."
        }
        Write-Host "FFmpeg is ready: $($ffmpeg.Path)"
    }

    if (-not $ConfigDir) { $ConfigDir = $env:MPV_HOME }
    if (-not $ConfigDir) {
        $mpvExe = Get-Command mpv.exe -ErrorAction SilentlyContinue
        if (-not $mpvExe) {
            $mpvExe = Get-Process mpv -ErrorAction SilentlyContinue | Select-Object -First 1
        }
        if ($mpvExe -and $mpvExe.Path) {
            $portable = Join-Path (Split-Path -Parent $mpvExe.Path) 'portable_config'
            if (Test-Path -LiteralPath $portable -PathType Container) { $ConfigDir = $portable }
        }
    }
    if (-not $ConfigDir) { $ConfigDir = Join-Path $env:APPDATA 'mpv' }
    $ConfigDir = [IO.Path]::GetFullPath($ConfigDir)
    $scripts = Join-Path $ConfigDir 'scripts'
    $options = Join-Path $ConfigDir 'script-opts'
    $target = Join-Path $scripts 'videoclip'
    if (Test-Path -LiteralPath (Join-Path $target '.git')) {
        throw "This is a Git checkout. Update it with git pull, or move it out of scripts before installing: $target"
    }
    if ((Test-Path -LiteralPath $target) -and
        -not (Test-Path -LiteralPath (Join-Path $target 'main.lua') -PathType Leaf)) {
        throw "The destination contains an unrecognized install. Move it aside first: $target"
    }
    # Do not follow a junction/symlink when moving an existing installation.
    if ((Test-Path -LiteralPath $target) -and
        ((Get-Item -LiteralPath $target).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "The plugin directory is a link. Use its real configuration directory: $target"
    }
    if (-not $SkipFfmpeg) {
        # The default mpv backend works without FFmpeg, so a failed setup must not block the plugin.
        try { Ensure-Ffmpeg }
        catch {
            Write-Warning "FFmpeg was not set up: $($_.Exception.Message)"
            Write-Warning 'Videoclip will still be installed. Clips use mpv by default; install FFmpeg later for stream copy or the FFmpeg backend.'
        }
    }
    $temporary = Join-Path ([IO.Path]::GetTempPath()) ('videoclip-' + [guid]::NewGuid().ToString('N'))
    $backup = $null
    $stage = $null
    try {
        New-Item -ItemType Directory -Path $temporary | Out-Null
        $release = 'https://github.com/ItsTatsuya/videoclip/releases/latest/download'
        $zip = Join-Path $temporary 'videoclip-installer.zip'
        $checksums = Join-Path $temporary 'SHA256SUMS'
        Write-Host 'Downloading Videoclip...'
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        Invoke-WebRequest -UseBasicParsing -Uri "$release/videoclip-installer.zip" -OutFile $zip
        Invoke-WebRequest -UseBasicParsing -Uri "$release/SHA256SUMS" -OutFile $checksums
        $expected = $null
        foreach ($line in Get-Content -LiteralPath $checksums) {
            $fields = $line.Trim() -split '\s+'
            if ($fields.Count -eq 2 -and $fields[1].TrimStart('*') -eq 'videoclip-installer.zip') { $expected = $fields[0] }
        }
        $actual = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash
        if (-not $expected -or $actual -ine $expected) {
            throw 'The download failed its SHA-256 check. Your installed plugin has not been changed.'
        }
        Expand-Archive -LiteralPath $zip -DestinationPath $temporary
        $source = Join-Path $temporary 'videoclip'
        foreach ($required in @('main.lua', 'videoclip/main.lua', 'videoclip/videoclip.lua', 'videoclip/config/default_config.conf')) {
            if (-not (Test-Path -LiteralPath (Join-Path $source $required) -PathType Leaf)) {
                throw 'The download is incomplete. Your installed plugin has not been changed.'
            }
        }
        New-Item -ItemType Directory -Force -Path $scripts, $options | Out-Null
        # Stage on the same volume, outside scripts so mpv cannot load it early.
        $stage = Join-Path $ConfigDir ('videoclip-stage-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $stage | Out-Null
        Copy-Item -LiteralPath (Join-Path $source 'main.lua'), (Join-Path $source 'LICENSE') -Destination $stage
        Copy-Item -LiteralPath (Join-Path $source 'videoclip') -Destination $stage -Recurse
        $configFile = Join-Path $options 'videoclip.conf'
        if (-not (Test-Path -LiteralPath $configFile)) {
            $settings = if (Test-CanPrompt) { Read-InstallSettings } else { @{} }
            Write-InstallConfig -Template (Join-Path $source 'videoclip/config/default_config.conf') `
                -Destination $configFile -Settings $settings
        }
        if (Test-Path -LiteralPath $target) {
            $backupRoot = Join-Path $ConfigDir 'videoclip-backups'
            New-Item -ItemType Directory -Force -Path $backupRoot | Out-Null
            $backup = Join-Path $backupRoot ([guid]::NewGuid().ToString('N'))
            # Both paths are literal children of the chosen configuration directory.
            Move-Item -LiteralPath $target -Destination $backup
        }
        try { Move-Item -LiteralPath $stage -Destination $target }
        catch {
            if ($backup -and -not (Test-Path -LiteralPath $target)) {
                Move-Item -LiteralPath $backup -Destination $target
            }
            throw
        }
        $stage = $null
        Write-Host "Installed: $target"
        Write-Host "Preferences: $configFile"
        if ($backup) { Write-Host "Previous version: $backup" }
        Write-Host 'Restart mpv, open a video, and press c. Press p then s to save preferences.'
    }
    finally {
        # Only remove this invocation's randomly named temporary download directory.
        $tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
        $resolvedTemp = [IO.Path]::GetFullPath($temporary)
        if ($resolvedTemp.StartsWith($tempRoot, [StringComparison]::OrdinalIgnoreCase) -and
            (Split-Path -Leaf $resolvedTemp) -match '^videoclip-[a-f0-9]{32}$' -and
            (Test-Path -LiteralPath $resolvedTemp)) {
            Remove-Item -LiteralPath $resolvedTemp -Recurse -Force
        }
        # Leave a failed staging directory intact for diagnosis; never delete an install.
        if ($stage) { Write-Warning "Unfinished staging directory: $stage" }
    }
}

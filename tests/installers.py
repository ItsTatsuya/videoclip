"""Offline installer integration checks; run with Python 3 from any directory."""
import hashlib
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import tarfile
import tempfile
import time
import zipfile

ROOT = Path(__file__).resolve().parents[1]


def run(args, **kwargs):
    result = subprocess.run(args, capture_output=True, text=True, **kwargs)
    if result.returncode:
        raise AssertionError(result.stdout + result.stderr)


def verify(config):
    assert (config / 'scripts/videoclip/main.lua').is_file()
    assert (config / 'scripts/videoclip/videoclip/main.lua').is_file()
    assert (config / 'script-opts/videoclip.conf').is_file()


TEMPLATE = (ROOT / 'videoclip/config/default_config.conf').read_text(encoding='utf-8').splitlines()


def assert_config(path, **changes):
    """The written config is the template with only `changes` applied to its key=value lines."""
    expected = [key + '=' + changes[key] if key in changes else line
                for line in TEMPLATE for key in [line.split('=', 1)[0]]]
    actual = path.read_text(encoding='utf-8').splitlines()
    assert actual == expected, '\n'.join(sorted(set(actual) ^ set(expected)))


def psquote(value):
    return "'" + str(value).replace("'", "''") + "'"


def shellpath(value):
    value = Path(value).as_posix()
    if os.name == 'nt' and value[1:3] == ':/':
        return '/' + value[0].lower() + value[2:]
    return value


def release_stub(archive, sums):
    """PowerShell Invoke-WebRequest stub that serves the release archive and its SHA256SUMS."""
    return ("function Invoke-WebRequest { param($Uri,$OutFile,[switch]$UseBasicParsing)\n"
            "  if ($Uri -like '*/SHA256SUMS') { Set-Content -LiteralPath $OutFile -Value " + psquote(sums) + " }\n"
            "  else { Copy-Item -LiteralPath " + psquote(archive) + " -Destination $OutFile } }\n")


def prompt_checks(powershell, work, script, archive, sums):
    """Setup questions on a hidden console of their own, so stdin is not redirected; Read-Host is stubbed."""
    config = work / 'PS prompt config'
    log = work / 'asked.txt'
    answers = ['D:\\My Clips', '', 'webm', 'MP4', 'GPU', '720']
    stub = ("$answers = [Collections.Queue]@(" + ', '.join(psquote(a) for a in answers) + ")\n"
            "function Read-Host { param($Prompt) Add-Content -LiteralPath " + psquote(log) + " $Prompt; $answers.Dequeue() }\n")
    command = "$ErrorActionPreference='Stop'\n" + release_stub(archive, sums) + stub + '& ' + psquote(script) \
        + ' -ConfigDir ' + psquote(config) + ' -SkipFfmpeg'
    startup = subprocess.STARTUPINFO()
    startup.dwFlags |= subprocess.STARTF_USESHOWWINDOW
    startup.wShowWindow = 0

    def install(extra=''):
        # Capturing output would hand the child this process's redirected stdin.
        return subprocess.run([powershell, '-NoProfile', '-Command', command + extra], timeout=120,
                              creationflags=subprocess.CREATE_NEW_CONSOLE, startupinfo=startup).returncode

    assert install() == 0
    asked = log.read_text(encoding='utf-8').splitlines()
    # The invalid format answer is asked again.
    assert len(asked) == 6 and asked[2] == asked[3] and asked[2].startswith('Video format'), asked
    assert_config(config / 'script-opts/videoclip.conf', video_folder_path='D:\\My Clips',
                  video_format='mp4', video_encoder='gpu', video_height='720')

    # -Defaults skips the questions even with a console.
    shutil.rmtree(config)
    log.unlink()
    assert install(' -Defaults') == 0
    assert not log.exists()
    assert_config(config / 'script-opts/videoclip.conf')
    print('PowerShell: setup questions, validation and -Defaults passed.')


def shell_prompt_checks(shell, work, prefix, command):
    """Setup questions in install.sh: answers on fd 3 everywhere, and a real terminal where pty exists."""
    conf = work / 'sh prompt.conf'
    shutil.copy(ROOT / 'videoclip/config/default_config.conf', conf)
    answers = work / 'answers.txt'
    answers.write_text('D:/My Clips\n\nwebm\nVP9\n1080\n', newline='\n')
    script = shellpath(ROOT / 'docs/install.sh')
    harness = ('eval "$(sed \'$d\' ' + shlex.quote(script) + ')"\nexec 3<' + shlex.quote(shellpath(answers))
               + '\nconfigure ' + shlex.quote(shellpath(conf)) + '\n')
    result = subprocess.run([shell, '--noprofile', '--norc'], input=harness, capture_output=True, text=True)
    assert result.returncode == 0 and 'Enter one of: mp4 vp9 vp8' in result.stdout, result.stdout + result.stderr
    assert_config(conf, video_folder_path='D:/My Clips', video_format='vp9', video_height='1080')

    if os.name != 'nt':
        import pty
        config = work / 'shell prompt config'
        pid, fd = pty.fork()
        if pid == 0:
            os.execv(shell, [shell, '--noprofile', '--norc', '-c',
                             prefix + command.replace(shlex.quote(shellpath(work / 'shell config & spaces')),
                                                      shlex.quote(str(config)))])
        os.write(fd, b'~/Clips\n\n\ngpu\n720\n')
        output = b''
        while True:
            try:
                chunk = os.read(fd, 4096)
            except OSError:
                break
            if not chunk:
                break
            output += chunk
        _, status = os.waitpid(pid, 0)
        assert status == 0 and b'Folder for video clips' in output, output.decode(errors='replace')
        assert_config(config / 'script-opts/videoclip.conf', video_folder_path='~/Clips',
                      video_encoder='gpu', video_height='720')
        print('Shell: setup questions on a real terminal passed.')
    print('Shell: setup question parsing and validation passed.')


def ffmpeg_checks(powershell, work, script, plugin_archive, plugin_sums):
    """FFmpeg setup in an isolated profile: no FFmpeg on PATH, winget unavailable."""
    home = work / 'ffmpeg home'
    local = home / 'Local'
    # Another package's ffmpeg.exe must not be picked up or added to PATH.
    other = local / 'Microsoft/WinGet/Packages/Other.Tool_8wekyb3d8bbwe/bin'
    other.mkdir(parents=True)
    fake = other / 'ffmpeg.exe'
    source = 'class P { static int Main() { System.Console.WriteLine("ffmpeg version fake"); return 0; } }'
    run([powershell, '-NoProfile', '-NonInteractive', '-Command',
         'Add-Type -OutputType ConsoleApplication -OutputAssembly ' + psquote(fake) + ' -TypeDefinition ' + psquote(source)])
    assert subprocess.run([str(fake), '-version'], capture_output=True, text=True).stdout.startswith('ffmpeg version')

    archive = work / 'ffmpeg.zip'
    with zipfile.ZipFile(archive, 'w') as zipped:
        zipped.writestr('ffmpeg-test/bin/readme.txt', 'no binary')
    system = Path(os.environ['SystemRoot'])
    env = dict(os.environ, LOCALAPPDATA=str(local), USERPROFILE=str(home), ProgramData=str(home),
               ProgramFiles=str(home), PATH=os.pathsep.join([str(system / 'System32'),
               str(system / 'System32/WindowsPowerShell/v1.0')]))
    env['ProgramFiles(x86)'] = str(home)

    config = work / 'ffmpeg config'

    def install(digest):
        # The installer reloads PATH from the registry, so hide commands instead of trimming PATH.
        stub = ("function Get-Command { [CmdletBinding()] param([Parameter(Position=0)]$Name, $CommandType) }\n"
                "function Invoke-WebRequest { param($Uri,$OutFile,[switch]$UseBasicParsing)\n"
                "  if ($Uri -like '*.sha256') { Set-Content -LiteralPath $OutFile -Value " + psquote(digest) + " }\n"
                "  elseif ($Uri -like '*/SHA256SUMS') { Set-Content -LiteralPath $OutFile -Value " + psquote(plugin_sums) + " }\n"
                "  elseif ($Uri -like '*videoclip-installer.zip') { Copy-Item -LiteralPath " + psquote(plugin_archive) + " -Destination $OutFile }\n"
                "  else { Copy-Item -LiteralPath " + psquote(archive) + " -Destination $OutFile } }\n")
        command = stub + '& ' + psquote(script) + ' -ConfigDir ' + psquote(config)
        result = subprocess.run([powershell, '-NoProfile', '-NonInteractive', '-Command', command],
                                capture_output=True, text=True, env=env)
        # FFmpeg is optional: its failure is a warning and the plugin still installs.
        assert result.returncode == 0, result.stdout + result.stderr
        assert 'Videoclip will still be installed' in result.stdout + result.stderr, result.stdout + result.stderr
        verify(config)
        return result.stdout + result.stderr

    # A regression would write the real user PATH, so restore it whatever happens.
    read_path = "[Environment]::GetEnvironmentVariable('Path', 'User')"
    user_path = subprocess.run([powershell, '-NoProfile', '-Command', read_path],
                               capture_output=True, text=True).stdout.rstrip('\r\n')
    try:
        output = install('0' * 64)
        assert 'SHA-256' in output, output
        assert not (local / 'videoclip/ffmpeg').exists()
        output = install(hashlib.sha256(archive.read_bytes()).hexdigest())
        assert 'without a usable ffmpeg.exe' in output, output
        assert (local / 'videoclip/ffmpeg/ffmpeg-test').is_dir()
    finally:
        if subprocess.run([powershell, '-NoProfile', '-Command', read_path],
                          capture_output=True, text=True).stdout.rstrip('\r\n') != user_path:
            run([powershell, '-NoProfile', '-Command',
                 "[Environment]::SetEnvironmentVariable('Path', " + psquote(user_path) + ", 'User')"])
            raise AssertionError('The installer changed the user PATH; it was restored.')
    print('PowerShell: FFmpeg checksum, package selection and optional FFmpeg passed.')


def main():
    # Launched from PowerShell 7, Windows PowerShell inherits pwsh's module path and can't find Get-FileHash.
    os.environ.pop('PSModulePath', None)
    with tempfile.TemporaryDirectory(prefix='videoclip-install-tests-') as work:
        work = Path(work)
        # Same layout as the release assets built by `make`.
        archive = work / 'videoclip-installer.zip'
        tarball = work / 'videoclip-installer.tar.gz'
        files = [ROOT / 'main.lua', ROOT / 'LICENSE'] + list((ROOT / 'videoclip').rglob('*'))
        with zipfile.ZipFile(archive, 'w') as zipped, tarfile.open(tarball, 'w:gz') as tar:
            for path in files:
                if path.is_file():
                    name = 'videoclip/' + path.relative_to(ROOT).as_posix()
                    zipped.write(path, name)
                    tar.add(path, arcname=name)
        sums = ''.join(hashlib.sha256(path.read_bytes()).hexdigest() + ' *' + path.name + '\n'
                       for path in (archive, tarball))
        bad_sums = '0' * 64 + ' *' + archive.name + '\n' + '0' * 64 + ' *' + tarball.name + '\n'

        powershell = shutil.which('powershell') or shutil.which('pwsh')
        if powershell:
            config = work / 'PS config & spaces'
            script = ROOT / 'docs/install.ps1'

            def install(fail=False, checksums=sums):
                stub = "function Invoke-WebRequest { throw 'Simulated network failure' }\n" if fail else release_stub(archive, checksums)
                command = "$ErrorActionPreference='Stop'\n" + stub + '& ' + psquote(script) + ' -ConfigDir ' + psquote(config) + ' -SkipFfmpeg'
                if fail or checksums != sums:
                    command = "$ErrorActionPreference='Stop'\n" + stub + "try { & " + psquote(script) + ' -ConfigDir ' + psquote(config) + ' -SkipFfmpeg' + "; throw 'Expected rejection' } catch { if ($_.Exception.Message -eq 'Expected rejection') { throw }; Write-Output 'Expected installer rejection' }"
                run([powershell, '-NoProfile', '-NonInteractive', '-Command', command])

            install()
            verify(config)
            settings = config / 'script-opts/videoclip.conf'
            assert_config(settings)
            settings.write_text('# preserved\n')
            old = config / 'scripts/videoclip/old-version.txt'
            old.write_text('previous plugin')
            install()
            assert settings.read_text() == '# preserved\n'
            assert not old.exists()
            assert list((config / 'videoclip-backups').rglob('old-version.txt'))
            before = (config / 'scripts/videoclip/main.lua').read_bytes()
            install(fail=True)
            assert before == (config / 'scripts/videoclip/main.lua').read_bytes()
            (config / 'scripts/videoclip/main.lua').write_text('-- installed copy\n')
            install(checksums=bad_sums)
            assert (config / 'scripts/videoclip/main.lua').read_text() == '-- installed copy\n'
            (config / 'scripts/videoclip/main.lua').write_bytes(before)
            # Repeated updates keep only the newest three backups.
            for _ in range(4):
                install()
            assert len([p for p in (config / 'videoclip-backups').iterdir() if p.is_dir()]) == 3
            # A Git-managed install must remain untouched.
            (config / 'scripts/videoclip/.git').mkdir()
            install(fail=True)
            assert before == (config / 'scripts/videoclip/main.lua').read_bytes()

            # A relative -ConfigDir follows PowerShell's current location; -Uninstall keeps preferences.
            # LOCALAPPDATA points into the work folder so a real portable FFmpeg is never touched.
            env = dict(os.environ, LOCALAPPDATA=str(work / 'uninstall local'))
            portable = work / 'uninstall local/videoclip/ffmpeg'
            portable.mkdir(parents=True)
            relative = "Set-Location -LiteralPath " + psquote(work) + "\n& " + psquote(script) + " -ConfigDir 'PS relative'"
            run([powershell, '-NoProfile', '-NonInteractive', '-Command',
                 "$ErrorActionPreference='Stop'\n" + release_stub(archive, sums) + relative + ' -SkipFfmpeg'], env=env)
            verify(work / 'PS relative')
            run([powershell, '-NoProfile', '-NonInteractive', '-Command', relative + ' -Uninstall'], env=env)
            assert not (work / 'PS relative/scripts/videoclip').exists()
            assert (work / 'PS relative/script-opts/videoclip.conf').is_file()
            assert not portable.exists()
            print('PowerShell: fresh install, update, backup pruning, preferences, failed download, checksum, '
                  'Git protection, relative -ConfigDir and uninstall passed.')
            if os.name == 'nt':
                prompt_checks(powershell, work, script, archive, sums)
                ffmpeg_checks(powershell, work, script, archive, sums)
        else:
            print('PowerShell tests skipped: runtime unavailable.')

        shell = shutil.which('bash')
        if os.name == 'nt':
            candidate = Path('C:/Program Files/Git/bin/bash.exe')
            shell = str(candidate) if candidate.exists() else None
        if shell:
            config = work / 'shell config & spaces'
            command = 'sh ' + shlex.quote(shellpath(ROOT / 'docs/install.sh')) + ' ' + shlex.quote(shellpath(config))
            # The installer runs without Git; curl is replaced with a local fixture.
            mock = work / 'mock'
            mock.mkdir()
            curl = mock / 'curl'
            sums_file = work / 'SHA256SUMS'

            def serve(checksums):
                sums_file.write_text(checksums, newline='\n')
                curl.write_text('#!/bin/sh\nurl=\nwhile [ "$#" -gt 0 ]; do\n case "$1" in http*) url=$1 ;; esac\n'
                                ' if [ "$1" = "-o" ]; then\n  case "$url" in *SHA256SUMS) cp ' + shlex.quote(shellpath(sums_file)) + ' "$2" ;;'
                                ' *) cp ' + shlex.quote(shellpath(tarball)) + ' "$2" ;; esac\n  exit\n fi\n shift\ndone\nexit 1\n',
                                newline='\n')
                curl.chmod(0o755)

            serve(sums)
            prefix = 'set -eu\nPATH=' + shlex.quote(shellpath(mock)) + ':"$PATH"\nexport PATH\n'
            run([shell, '--noprofile', '--norc'], input=prefix + command)
            verify(config)
            settings = config / 'script-opts/videoclip.conf'
            # No terminal, so no questions: the template is installed unchanged.
            assert_config(settings)
            shell_prompt_checks(shell, work, prefix, command)
            settings.write_text('# preserved\n')
            (config / 'scripts/videoclip/old-version.txt').write_text('previous plugin')
            run([shell, '--noprofile', '--norc'], input=prefix + command)
            assert settings.read_text() == '# preserved\n'
            assert list((config / 'videoclip-backups').rglob('old-version.txt'))
            before = (config / 'scripts/videoclip/main.lua').read_bytes()
            serve(bad_sums)
            run([shell, '--noprofile', '--norc'], input=prefix + 'if ' + command + '; then exit 1; fi')
            assert before == (config / 'scripts/videoclip/main.lua').read_bytes()
            curl.write_text('#!/bin/sh\nexit 22\n')
            run([shell, '--noprofile', '--norc'], input=prefix + 'if ' + command + '; then exit 1; fi')
            assert before == (config / 'scripts/videoclip/main.lua').read_bytes()
            serve(sums)
            # Repeated updates keep only the newest three backups (ls -t needs distinct timestamps).
            for _ in range(4):
                time.sleep(1.1)
                run([shell, '--noprofile', '--norc'], input=prefix + command)
            assert len([p for p in (config / 'videoclip-backups').iterdir() if p.is_dir()]) == 3
            # The plugin folder gets normal permissions, not mktemp's 0700.
            if os.name != 'nt':
                assert (config / 'scripts/videoclip').stat().st_mode & 0o055 == 0o055
            uninstall = 'sh ' + shlex.quote(shellpath(ROOT / 'docs/install.sh')) + ' --uninstall ' + shlex.quote(shellpath(config))
            run([shell, '--noprofile', '--norc'], input=prefix + uninstall)
            assert not (config / 'scripts/videoclip').exists() and not (config / 'videoclip-backups').exists()
            assert settings.read_text() == '# preserved\n'
            run([shell, '--noprofile', '--norc'], input=prefix + command)
            before = (config / 'scripts/videoclip/main.lua').read_bytes()
            (config / 'scripts/videoclip/.git').mkdir()
            run([shell, '--noprofile', '--norc'], input=prefix + 'if ' + command + '; then exit 1; fi')
            assert before == (config / 'scripts/videoclip/main.lua').read_bytes()
            print('Shell: fresh install, update, backup pruning, permissions, uninstall, preferences, '
                  'failed download, checksum, Git protection passed.')
        else:
            print('Shell tests skipped: runtime unavailable.')


if __name__ == '__main__':
    main()

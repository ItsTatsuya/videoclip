## Installation

The installers download this release and verify it against `SHA256SUMS`.
Run them again to update; your `videoclip.conf` is kept.

Windows (PowerShell):

```powershell
& ([scriptblock]::Create((Invoke-RestMethod 'https://itstatsuya.github.io/videoclip/install.ps1')))
```

Linux and macOS:

```sh
curl -fsSL https://itstatsuya.github.io/videoclip/install.sh | sh
```

To install by hand, extract `videoclip-installer.zip` into your `mpv/scripts` directory.
It contains the `videoclip/` script directory. Start from `videoclip.conf` if you want the example configuration
in `script-opts/videoclip.conf`.

See [Installation](https://github.com/ItsTatsuya/videoclip#installation) and
[Configuration](https://github.com/ItsTatsuya/videoclip#configuration) for details.

## Issues

Report problems at [ItsTatsuya/videoclip issues](https://github.com/ItsTatsuya/videoclip/issues).

This is a fork of [Ajatt-Tools/videoclip](https://github.com/Ajatt-Tools/videoclip).

## Changes

# Plex Media Server (TV tuner)

[Plex Media Server](https://www.plex.tv) for Home Assistant with a USB DVB TV tuner (built for the
Hauppauge WinTV-dualHD, ATSC/QAM) passed through, so Plex Live TV & DVR can use it.

It is the community [Plex app](https://github.com/hassio-addons/app-plex) by Franck Nijhof
(MIT licence, copy in [LICENSE.md](LICENSE.md)), run from the upstream prebuilt image, with one
change: the extra `devices:` entries for `/dev/dvb/adapter0` and `/dev/dvb/adapter1`. The upstream
app's device list is fixed, so a tuner cannot be added to it from the UI.

Supported architectures: `amd64`, `aarch64`.

See [DOCS.md](DOCS.md) for setup, Live TV & DVR configuration and how to move an existing Plex
library over from the upstream app. The icon and logo are copied from the upstream app.

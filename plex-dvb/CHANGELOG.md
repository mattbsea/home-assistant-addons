# Changelog

The version number is the upstream [hassio-addons/app-plex](https://github.com/hassio-addons/app-plex)
release this app runs. Supervisor pulls the image tag equal to `version:`, so it cannot carry a
local suffix such as `-dvb.1`.

## 4.1.4

### Changed
- Follow upstream hassio-addons/app-plex 4.1.4 (image `ghcr.io/hassio-addons/plex/{arch}:4.1.4`).

## 4.1.3

### Added
- Initial release: the upstream community Plex Media Server app v4.1.3 (prebuilt image
  `ghcr.io/hassio-addons/plex/{arch}:4.1.3`, nothing is built here) with the Hauppauge
  WinTV-dualHD passed through: `/dev/dvb/adapter0` and `/dev/dvb/adapter1`
  (`frontend0`, `demux0`, `dvr0`, `net0`), on top of upstream's `/dev/dri*` and `/dev/vchiq`.
- Same options, ports, web UI, mapped folders and backup exclusions as upstream.
- Migration notes for moving an existing Plex library from the upstream app (see DOCS.md).
- `.github/workflows/plex-dvb-upstream.yml` opens a PR when upstream publishes a new release.

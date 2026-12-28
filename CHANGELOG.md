# Changelog

All notable changes to LabPC are recorded here. The format follows
Keep a Changelog; versions use semantic versioning.

## [Unreleased]

## [0.1.0] - 2026-12-28

### Added
- Cross-distro installer (`install.sh`) and uninstaller (`uninstall.sh`) for
  Fedora, Debian/Ubuntu, and Arch on systemd with rootless Podman.
- Interactive setup for credentials, provider keys, projects directory,
  devbox, registry, database, and the optional sampleapp testbox.
- Latest-stable dependency resolution with `--update`, `--update-packages`,
  `--update-skills`, `--versions`, and `--locked`.
- Dynamic devbox UID/GID via container build args; writability probe for
  opencode state volumes.
- Built-in `sampleapp` testbox fixture replacing the retired farmerapp
  fixture; multi-project compose engine retained.
- Optional extra skills/plugins under `devbox/extras/`.
- Minimal CI for shell syntax, shellcheck, and JSON validation.

### Changed
- LabPC is now the only supported product. ProDesk/PROD/LAB material moved to
  `docs/archive/prodesk/`; farmerapp-specific material moved to
  `docs/archive/farmerapp/`.
- Active documentation consolidated into README, architecture, runbook,
  troubleshooting, security, and the app deployment guide.
- Compose files require explicit secrets; weak test-password fallbacks removed.
- Postgres major is pinned to the existing `pgdata` major; fresh installs use
  the latest stable image.
- Vendored skills refreshed from upstream latest; skill test fixtures are
  excluded from the image and release archive.

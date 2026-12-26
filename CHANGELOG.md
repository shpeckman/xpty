# Changelog

All notable changes to this project are documented in this file.

## [0.5.0] - 2026-12-26

### Added

- add timeout to Xpty.run and Xpty.capture

### Fixed

- keep all Xpty.run output, stop the command when writing fails

## [0.4.0] - 2026-12-21

### Added

- add Xpty.run and Xpty.capture

## [0.3.0] - 2026-12-21

### Added

- add signal_foreground and ci for linux and macos

## [0.2.0] - 2026-12-21

### Added

- add each_output reader loop and SIGWINCH size following

## [0.1.0] - 2026-12-21

### Added

- accept any stdio in spawn and add close_slave

## [0.0.0] - 2026-12-21

### Added

- port xpty unix pseudo-terminals to crystal

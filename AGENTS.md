# AGENTS.md

- **Low memory footprint**: Treat RAM as a first-class constraint — reuse views/buffers, release hidden UI state, avoid idle background polling, and avoid pulling heavy OS asset catalogs or large static caches into memory.
- **High speed (startup & GUI)**: Keep launch and every interaction snappy — keep I/O and Git work off the main thread, prefer incremental updates over full rescans/redraws, and avoid redundant allocations on hot UI paths.
- **Small executable & bundle**: Keep dependencies minimal, avoid bloated crate features or unoptimized assets, and keep release builds dead-stripped and stripped. Measure binary size, footprint, and `tests/performance.sh` when making changes.

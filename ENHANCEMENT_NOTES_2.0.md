# Cortex 2.0 / MiniMemory 0.10 enhancement notes

## Implemented in this source update

- MiniMemory version 0.10.0.
- Optional DuckDuckGo search integration (`.[research]`).
- Optional Google Custom Search JSON API support for existing credential holders only.
- Bounded page extraction for public HTML/plain-text pages.
- Explicit low-confidence `web_research` memory storage.
- Project inspection and text-file reading.
- Explicitly approved file updates with timestamped backups.
- Source ZIP creation that excludes common secret files, VCS metadata, dependency caches and build folders.
- Path traversal and symlink rejection for project file operations.
- Cortex terminal stdout/stderr buffering is bounded.
- Android/iOS terminal unavailability now explains the supported Termux/remote-CI route rather than silently implying native shell support.
- Cortex no longer reports deployment success when it only completed local verification; deployment is marked skipped until a deployment provider is configured.

## Platform reality

The Python MiniMemory CLI can run on desktop Python environments and Android Termux (subject to Python/dependency availability). The Flutter mobile app sandbox is not a universal terminal host. iOS does not permit general-purpose child-process execution; Android app sandbox access is also not equivalent to Termux shell access. Use a local CLI/Termux process or authenticated remote CI/worker for those environments.

## Google search availability

Google's Custom Search JSON API is closed to new customers and existing users have a transition deadline of 2027-01-01. The integration is therefore compatibility-only, not the default for new installs. DuckDuckGo is the default optional provider. Search provider failures are surfaced; the agent must not invent results.

## Not claimed as complete

- No automatic arbitrary command execution from research content.
- No silent writes: file updates require explicit CLI approval.
- No unattended deployment; a real deployment provider and user authorization are still required.
- Flutter app build/test on Windows, Linux, macOS, Android and iOS must be run in their respective CI/build environments.

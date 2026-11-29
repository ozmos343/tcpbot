# [0] Operations, Deployment & Hot-Reloading Guide

This document describes how to deploy, run, supervise, and dynamically hot-reload **[0]** without dropping IRC connections.

---

## 1. Environment & Prerequisites

### Recommended Platform
- **OS:** Linux or Windows Subsystem for Linux (WSL 2 / Arch Linux / Ubuntu).
- **Ruby:** 3.4.x (or 3.2+).
- **SQLite:** 3.40+ (embedded via `sqlite3` gem 2.x).
- **Bundler:** 2.6+.

### Installing Dependencies
```bash
bundle install
```

---

## 2. Running the Bot

### Starting in Foreground
```bash
./extendobot
```

### Starting in Background (tmux / screen)
For persistent production runs:
```bash
tmux new -s zero
cd "/path/to/extendobot"
./extendobot
# Detach with Ctrl+B then D
```

### Systemd Service Template (`/etc/systemd/system/extendobot.service`)
```ini
[Unit]
Description=[0] IRC Daemon
After=network.target

[Service]
Type=simple
User=oz
WorkingDirectory=/home/oz/extendobot
ExecStart=/usr/bin/bundle exec ./extendobot
Restart=on-failure
RestartSec=5s

[Install]
WantedBy=multi-user.target
```

---

## 3. Intelligent Hot-Reloading (`Util::HotReloader`)

`[0]` features a zero-downtime hot-reload engine in [classes/HotReloader.rb](file:///g:/My%20Drive/RAG/The%20Living%20Wiki/agent-projects/NEWPC/extendobot/classes/HotReloader.rb). You can edit core files or plugins on disk while the bot is active in channels; the bot automatically picks up the modifications without dropping IRC connections.

### Safety Invariants
1. **Debounce Timer:** Waits 2.0 seconds after the last file write before triggering, preventing partial-write reloads during multi-file edits.
2. **Pre-Flight Syntax Validation:** Tests `ruby -c <file>` in a separate process before loading. If you introduce a syntax error, the reloader **rejects the reload and logs the error**, keeping the currently running plugin intact in memory.
3. **Cinch Matcher Re-Registration:** Re-registers Cinch matchers, hooks, and executors across all active bot instances in `BotFamily`.

---

## 4. In-Chat Dynamic Plugin Management (`plugins/DynPlug.rb`)

Administrators (ACL >= 100) can control plugins directly from IRC:

| Command | Description |
|---|---|
| `:plug.reload <name>` | Syntax-checks and reloads `<name>` plugin live. |
| `:plug.reload all` | Full system reload of all 28 plugins across all connected bots. |
| `:plug.hotswap` | Syntax-checks and reloads both core files (`classes/`) and all plugins. |
| `:plug.load <name>` | Loads a newly placed plugin from disk without restarting. |
| `:plug.unload <name>` | Unloads a plugin from all running bot instances. |
| `:plug.dynload <name> <url>` | Downloads a Ruby plugin from `<url>` into `plugins/` and loads it immediately. |

---

## 5. Pre-Deployment Verification (`verify.rb`)

Before committing changes or deploying to production, run the automated verification harness:
```bash
bundle exec ruby verify.rb
```

### Verification Checks Performed:
1. **Core Database Connection:** Verifies SQLite3 connectivity to `etc/extendobot.sqlite3`.
2. **Excuses & Success Subsystems:** Verifies procedural string generators.
3. **Art Database:** Tests `etc/art.sqlite3` and verifies the 56,443 indexed entries.
4. **All 28 Plugins:** Sequentially loads and instantiates every active plugin in `plugins/` to ensure zero syntax errors, missing dependencies, or unhandled variable collisions.

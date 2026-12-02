# extendobot — index

Extensible Ruby (Cinch) IRC bot (`TCPBot`) with SQLite3 persistence, hot-reloading plugins, flood throttling, and AI integration. Active Git repo lives at `C:\projects\extendobot` (`ozmos343/tcpbot`).

## key files & directories
- `extendobot` — main executable entrypoint
- `classes/`, `mixins/`, `plugins/` — core bot classes, mixins, and 28+ hot-reloadable plugins
- `db/`, `setup_db.py` — SQLite3 schema & database setup
- `docs/` — architecture, plugin development, database, auth, and operations guides
- `verify.rb`, `test_*.rb` — verification and unit test scripts
- `Gemfile`, `Rakefile`, `README.md`, `manifest.md` — dependencies, docs, and complex manifest

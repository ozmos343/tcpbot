# manifest — agent-projects/extendobot

- **reads:** `etc/` server/bot configs, `db/` SQLite databases (`extendobot.sqlite3`, `art.sqlite3`), `.env` (local only, never synced), IRC server streams
- **writes:** `db/extendobot.sqlite3`, `db/art.sqlite3`, IRC channel messages
- **provides:** TCPBot (`extendobot`) — Ruby (Cinch) extensible IRC bot with SQLite3 persistence, hot-reloading plugins (`plugins/`), flood throttling, and local LLM/Ollama integration
- **needs:** Ruby 3.x, Bundler (`Gemfile`), SQLite3, IRC network access
- **entry point:** `./extendobot` (or `bundle exec ruby extendobot`)
- **tests:** `bundle exec ruby verify.rb` (and `test_*.rb`)

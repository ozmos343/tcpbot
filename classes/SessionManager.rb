# frozen_string_literal: true

require 'singleton'
require 'json'
require_relative 'Util'

# SessionManager
#
# Manages multi-user, multi-context conversational sessions for the AI plugin.
#
# Key Features:
# - Channel Shared Session: By default, users in a channel converse within a shared "main" session.
# - User Session Isolation: Users can switch to their own private or named session in the channel
#   without affecting other participants (e.g. `:ai.session switch coding`).
# - Full SQLite Persistence: Session histories, summaries, model overrides, and user session maps
#   survive bot restarts and plugin reloads.
# - Session Forking & Branching: Fork any existing session into a new branch (`:ai.session fork <new>`).
# - Custom Models & System Prompts per Session: Pin a specialized persona or provider to a session.
# - Display Thinking Setting: Per-session or per-channel toggle for visible reasoning (`on`, `off`, `summary`, `paste`).
class SessionManager
  include Singleton

  DEFAULT_SESSION = 'main'
  VALID_THINKING_MODES = %w[off on summary paste].freeze

  # Opens the shared SQLite handle and preloads session-selection maps; histories themselves load lazily per session.
  def initialize
    @mutex = Mutex.new
    @sessions = {} # "#{server}:#{target}:#{name}" => session_hash
    @channel_sessions = {} # "#{server}:#{target}" => session_name
    @user_sessions = {} # "#{server}:#{target}:#{nick}" => session_name
    @db = Util::Util.instance.instance_variable_get(:@db)
    preload_maps!
  end

  # Resolves the active session name for a given user in a target (channel or PM).
  # If the user has an explicit session selected, returns that; otherwise returns the channel's active session.
  #
  # @param server [String] IRC server identifier
  # @param target [String] Channel name or PM nick (lowercase)
  # @param nick [String] User nickname
  # @return [String] Active session name
  def resolve_session_name(server, target, nick)
    server = server.to_s.downcase.strip
    target = target.to_s.downcase.strip
    nick = nick.to_s.downcase.strip

    @mutex.synchronize do
      user_key = "#{server}:#{target}:#{nick}"
      return @user_sessions[user_key] if @user_sessions.key?(user_key)

      chan_key = "#{server}:#{target}"
      @channel_sessions[chan_key] || DEFAULT_SESSION
    end
  end

  # Returns the active channel-wide default session name.
  def channel_session(server, target)
    server = server.to_s.downcase.strip
    target = target.to_s.downcase.strip
    @mutex.synchronize { @channel_sessions["#{server}:#{target}"] || DEFAULT_SESSION }
  end

  # Sets the active channel-wide default session name.
  def set_channel_session(server, target, name)
    server = server.to_s.downcase.strip
    target = target.to_s.downcase.strip
    name = sanitize_name(name)

    @mutex.synchronize do
      @channel_sessions["#{server}:#{target}"] = name
      conf = Util::Util.instance.getCollection("extendobot", "config")
      conf.update_one(
        { 'server' => server, 'key' => "ai_chan_session_#{target}" },
        { 'val' => name },
        upsert: true
      )
    end
    get_or_create(server, target, name)
    name
  end

  # Returns the explicit personal session for a user, or nil if using channel default.
  def user_session(server, target, nick)
    server = server.to_s.downcase.strip
    target = target.to_s.downcase.strip
    nick = nick.to_s.downcase.strip

    @mutex.synchronize { @user_sessions["#{server}:#{target}:#{nick}"] }
  end

  # Switches a user's personal session.
  def set_user_session(server, target, nick, name)
    server = server.to_s.downcase.strip
    target = target.to_s.downcase.strip
    nick = nick.to_s.downcase.strip
    name = sanitize_name(name)

    @mutex.synchronize do
      @user_sessions["#{server}:#{target}:#{nick}"] = name
      @db.execute(
        "INSERT INTO ai_user_session_map (server, target, nick, session_name) VALUES (?, ?, ?, ?)
         ON CONFLICT(server, target, nick) DO UPDATE SET session_name = excluded.session_name",
        [server, target, nick, name]
      )
    end
    get_or_create(server, target, name, created_by: nick)
    name
  end

  # Detaches a user's personal session override so they follow the channel session.
  def detach_user_session(server, target, nick)
    server = server.to_s.downcase.strip
    target = target.to_s.downcase.strip
    nick = nick.to_s.downcase.strip

    @mutex.synchronize do
      @user_sessions.delete("#{server}:#{target}:#{nick}")
      @db.execute("DELETE FROM ai_user_session_map WHERE server = ? AND target = ? AND nick = ?", [server, target, nick])
    end
  end

  # Fetches or creates a session.
  #
  # @param server [String] Server
  # @param target [String] Channel/PM
  # @param name [String] Session name
  # @param created_by [String, nil] Creator nick
  # @return [Hash] Session data structure
  def get_or_create(server, target, name, created_by: nil)
    server = server.to_s.downcase.strip
    target = target.to_s.downcase.strip
    name = sanitize_name(name)
    key = "#{server}:#{target}:#{name}"

    @mutex.synchronize do
      return @sessions[key] if @sessions[key]

      # Check database
      row = @db.get_first_row(
        "SELECT * FROM ai_sessions WHERE server = ? AND target = ? AND name = ? LIMIT 1",
        [server, target, name]
      )

      if row
        msgs = JSON.parse(row['messages_json']) rescue []
        @sessions[key] = {
          server: server,
          target: target,
          name: name,
          messages: msgs,
          summary: row['summary'],
          summarized_count: row['summarized_count'] || 0,
          provider: row['provider'],
          model: row['model'],
          system_prompt: row['system_prompt'],
          thinking_mode: row['thinking_mode'],
          created_by: row['created_by'],
          created_at: row['created_at'],
          updated_at: row['updated_at']
        }
      else
        now = Time.now.to_i
        @db.execute(
          "INSERT INTO ai_sessions (server, target, name, messages_json, summary, summarized_count, created_by, created_at, updated_at)
           VALUES (?, ?, ?, '[]', NULL, 0, ?, ?, ?)",
          [server, target, name, created_by || 'system', now, now]
        )
        @sessions[key] = {
          server: server,
          target: target,
          name: name,
          messages: [],
          summary: nil,
          summarized_count: 0,
          provider: nil,
          model: nil,
          system_prompt: nil,
          thinking_mode: nil,
          created_by: created_by || 'system',
          created_at: now,
          updated_at: now
        }
      end

      @sessions[key]
    end
  end

  # Appends a user/assistant turn to the session and persists it.
  def add_turn(server, target, name, user_turn, assistant_turn)
    server = server.to_s.downcase.strip
    target = target.to_s.downcase.strip
    name = sanitize_name(name)
    key = "#{server}:#{target}:#{name}"

    @mutex.synchronize do
      sess = @sessions[key] || get_or_create_unlocked(server, target, name)
      sess[:messages] << { role: "user", content: user_turn }
      sess[:messages] << { role: "assistant", content: assistant_turn }
      sess[:updated_at] = Time.now.to_i

      @db.execute(
        "UPDATE ai_sessions SET messages_json = ?, updated_at = ? WHERE server = ? AND target = ? AND name = ?",
        [JSON.generate(sess[:messages]), sess[:updated_at], server, target, name]
      )
      sess
    end
  end

  # Updates summary and truncated messages for a session.
  def set_summary(server, target, name, summary_text, summarized_count, remaining_messages)
    server = server.to_s.downcase.strip
    target = target.to_s.downcase.strip
    name = sanitize_name(name)
    key = "#{server}:#{target}:#{name}"

    @mutex.synchronize do
      sess = @sessions[key] || get_or_create_unlocked(server, target, name)
      sess[:summary] = summary_text
      sess[:summarized_count] = (sess[:summarized_count] || 0) + summarized_count
      sess[:messages] = remaining_messages
      sess[:updated_at] = Time.now.to_i

      @db.execute(
        "UPDATE ai_sessions SET summary = ?, summarized_count = ?, messages_json = ?, updated_at = ?
         WHERE server = ? AND target = ? AND name = ?",
        [sess[:summary], sess[:summarized_count], JSON.generate(sess[:messages]), sess[:updated_at], server, target, name]
      )
      sess
    end
  end

  # Clears history and summary for a session.
  def clear(server, target, name)
    server = server.to_s.downcase.strip
    target = target.to_s.downcase.strip
    name = sanitize_name(name)
    key = "#{server}:#{target}:#{name}"

    @mutex.synchronize do
      sess = @sessions[key] || get_or_create_unlocked(server, target, name)
      count = sess[:messages].length + (sess[:summarized_count] || 0)
      sess[:messages] = []
      sess[:summary] = nil
      sess[:summarized_count] = 0
      sess[:updated_at] = Time.now.to_i

      @db.execute(
        "UPDATE ai_sessions SET messages_json = '[]', summary = NULL, summarized_count = 0, updated_at = ?
         WHERE server = ? AND target = ? AND name = ?",
        [sess[:updated_at], server, target, name]
      )
      count
    end
  end

  # Forks an existing session into a new session.
  def fork(server, target, from_name, to_name, created_by)
    server = server.to_s.downcase.strip
    target = target.to_s.downcase.strip
    from_name = sanitize_name(from_name)
    to_name = sanitize_name(to_name)

    src = get_or_create(server, target, from_name)
    now = Time.now.to_i

    @mutex.synchronize do
      cloned_messages = src[:messages].map { |m| { role: m[:role] || m['role'], content: m[:content] || m['content'] } }

      @db.execute(
        "INSERT INTO ai_sessions (server, target, name, messages_json, summary, summarized_count, provider, model, system_prompt, thinking_mode, created_by, created_at, updated_at)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
         ON CONFLICT(server, target, name) DO UPDATE SET
           messages_json = excluded.messages_json,
           summary = excluded.summary,
           summarized_count = excluded.summarized_count,
           updated_at = excluded.updated_at",
        [
          server, target, to_name, JSON.generate(cloned_messages),
          src[:summary], src[:summarized_count], src[:provider], src[:model],
          src[:system_prompt], src[:thinking_mode], created_by, now, now
        ]
      )

      @sessions["#{server}:#{target}:#{to_name}"] = {
        server: server,
        target: target,
        name: to_name,
        messages: cloned_messages,
        summary: src[:summary],
        summarized_count: src[:summarized_count],
        provider: src[:provider],
        model: src[:model],
        system_prompt: src[:system_prompt],
        thinking_mode: src[:thinking_mode],
        created_by: created_by,
        created_at: now,
        updated_at: now
      }
    end
    to_name
  end

  # Deletes a session (cannot delete DEFAULT_SESSION).
  def delete(server, target, name)
    server = server.to_s.downcase.strip
    target = target.to_s.downcase.strip
    name = sanitize_name(name)
    return [false, "cannot delete default session '#{DEFAULT_SESSION}'"] if name == DEFAULT_SESSION

    @mutex.synchronize do
      key = "#{server}:#{target}:#{name}"
      @sessions.delete(key)
      @db.execute("DELETE FROM ai_sessions WHERE server = ? AND target = ? AND name = ?", [server, target, name])
      @db.execute("DELETE FROM ai_user_session_map WHERE server = ? AND target = ? AND session_name = ?", [server, target, name])

      # Clear user session maps pointing to this
      @user_sessions.reject! { |_k, v| v == name }
      if @channel_sessions["#{server}:#{target}"] == name
        @channel_sessions["#{server}:#{target}"] = DEFAULT_SESSION
      end
    end
    [true, "session '#{name}' deleted"]
  end

  # Lists all sessions in a channel/PM.
  def list(server, target)
    server = server.to_s.downcase.strip
    target = target.to_s.downcase.strip

    rows = @db.execute(
      "SELECT name, messages_json, summary, summarized_count, provider, model, created_by, updated_at
       FROM ai_sessions WHERE server = ? AND target = ? ORDER BY updated_at DESC",
      [server, target]
    )

    # Ensure default session is listed even if empty
    found_default = rows.any? { |r| r['name'] == DEFAULT_SESSION }
    unless found_default
      get_or_create(server, target, DEFAULT_SESSION)
      rows = @db.execute(
        "SELECT name, messages_json, summary, summarized_count, provider, model, created_by, updated_at
         FROM ai_sessions WHERE server = ? AND target = ? ORDER BY updated_at DESC",
        [server, target]
      )
    end

    chan_active = channel_session(server, target)

    rows.map do |r|
      msgs = JSON.parse(r['messages_json']) rescue []
      {
        name: r['name'],
        msg_count: msgs.length,
        summarized_count: r['summarized_count'] || 0,
        has_summary: !r['summary'].nil? && !r['summary'].empty?,
        provider: r['provider'],
        model: r['model'],
        created_by: r['created_by'],
        updated_at: r['updated_at'],
        is_channel_default: (r['name'] == chan_active)
      }
    end
  end

  # Sets an attribute on a session (:provider, :model, :system_prompt, :thinking_mode).
  def set_attr(server, target, name, attr, val)
    server = server.to_s.downcase.strip
    target = target.to_s.downcase.strip
    name = sanitize_name(name)
    attr = attr.to_sym

    sess = get_or_create(server, target, name)
    @mutex.synchronize do
      sess[attr] = val
      sess[:updated_at] = Time.now.to_i
      col = attr.to_s
      @db.execute(
        "UPDATE ai_sessions SET #{col} = ?, updated_at = ? WHERE server = ? AND target = ? AND name = ?",
        [val, sess[:updated_at], server, target, name]
      )
    end
    sess
  end

  # Resolves effective thinking mode for a context:
  # 1. Session override if specified
  # 2. Target/channel setting
  # 3. Server default ('on')
  def thinking_mode(server, target, session_name = nil)
    server = server.to_s.downcase.strip
    target = target.to_s.downcase.strip

    if session_name
      sess = get_or_create(server, target, session_name)
      return sess[:thinking_mode].downcase if sess[:thinking_mode] && VALID_THINKING_MODES.include?(sess[:thinking_mode].downcase)
    end

    conf = Util::Util.instance.getCollection("extendobot", "config")
    row = conf.find({ 'server' => server, 'key' => "ai_thinking_#{target}" }).first
    row ||= conf.find({ 'server' => server, 'key' => "ai_thinking_default" }).first
    val = row ? row['val'].to_s.downcase.strip : 'on'
    VALID_THINKING_MODES.include?(val) ? val : 'on'
  end

  # Sets target/channel thinking mode ('off', 'on', 'summary', 'paste').
  def set_thinking_mode(server, target, mode)
    server = server.to_s.downcase.strip
    target = target.to_s.downcase.strip
    mode = mode.to_s.downcase.strip
    return false unless VALID_THINKING_MODES.include?(mode)

    conf = Util::Util.instance.getCollection("extendobot", "config")
    conf.update_one(
      { 'server' => server, 'key' => "ai_thinking_#{target}" },
      { 'val' => mode },
      upsert: true
    )
    true
  end

  private

  # Session names become lookup keys and command arguments, so they are forced to a short lowercase slug; empty input means the default session.
  # @param name [String]
  # @return [String]
  def sanitize_name(name)
    clean = name.to_s.downcase.strip.gsub(/[^a-z0-9_\-]/, '')
    clean.empty? ? DEFAULT_SESSION : clean[0..31]
  end

  # Caller must hold @mutex. Cache-first, then SQLite, then insert -- so concurrent first messages cannot create duplicate sessions.
  # @return [Hash] mutable session hash (symbol keys)
  def get_or_create_unlocked(server, target, name)
    key = "#{server}:#{target}:#{name}"
    return @sessions[key] if @sessions[key]

    row = @db.get_first_row(
      "SELECT * FROM ai_sessions WHERE server = ? AND target = ? AND name = ? LIMIT 1",
      [server, target, name]
    )

    if row
      msgs = JSON.parse(row['messages_json']) rescue []
      @sessions[key] = {
        server: server,
        target: target,
        name: name,
        messages: msgs,
        summary: row['summary'],
        summarized_count: row['summarized_count'] || 0,
        provider: row['provider'],
        model: row['model'],
        system_prompt: row['system_prompt'],
        thinking_mode: row['thinking_mode'],
        created_by: row['created_by'],
        created_at: row['created_at'],
        updated_at: row['updated_at']
      }
    else
      now = Time.now.to_i
      @db.execute(
        "INSERT INTO ai_sessions (server, target, name, messages_json, summary, summarized_count, created_by, created_at, updated_at)
         VALUES (?, ?, ?, '[]', NULL, 0, 'system', ?, ?)",
        [server, target, name, now, now]
      )
      @sessions[key] = {
        server: server,
        target: target,
        name: name,
        messages: [],
        summary: nil,
        summarized_count: 0,
        provider: nil,
        model: nil,
        system_prompt: nil,
        thinking_mode: nil,
        created_by: 'system',
        created_at: now,
        updated_at: now
      }
    end
    @sessions[key]
  end

  # Restores per-user and per-channel session selections at boot so a restart does not silently drop everyone back to 'main'.
  def preload_maps!
    # Preload user session mappings
    @db.execute("SELECT server, target, nick, session_name FROM ai_user_session_map").each do |row|
      @user_sessions["#{row['server']}:#{row['target']}:#{row['nick']}"] = row['session_name']
    end

    # Preload channel sessions
    conf = Util::Util.instance.getCollection("extendobot", "config")
    conf.find({}).each do |row|
      if row['key'] =~ /\Aai_chan_session_(.+)\z/
        target = $1
        @channel_sessions["#{row['server']}:#{target}"] = row['val']
      end
    end
  end
end

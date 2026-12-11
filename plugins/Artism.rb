# frozen_string_literal: true

require 'cinch'
require 'open-uri'
require 'ansirc'
require 'uri'
require 'net/http'
require 'prime'
require 'sqlite3'
require 'zlib'
require 'digest'

require_relative '../classes/Util.rb'

# ANSI and ASCII art browser, player, and capture studio.
#
# Connects to `etc/art.sqlite3` containing 56,443 indexed ANSI art entries,
# provides flood-safe streaming with configurable delays, and supports
# interactive multi-line IRC paste capture.
#
# @author [0] Core Team
class Artism
  include Cinch::Plugin
  include Hooks::ACLHook
  include Util::PluginHelper
  include Util::PasteMaker
  set :prefix, /^:/

  @clist = %w{
    art art.play art.random art.list art.search art.query
    art.listen art.done art.cancel art.status
    art.user art.mine art.info art.throttle
  }

  @@commands["art"] = ":art [<name>] - play art by <name>, or play random art if no name given"
  @@commands["art.play"] = ":art.play <name> - play a specific art file"
  @@commands["art.random"] = ":art.random - play a random art file"
  @@commands["art.list"] = ":art.list [/regex/[i]] - list available art files with optional filter"
  @@commands["art.search"] = ":art.search <query> - search available art files (alias for :art.list)"
  @@commands["art.query"] = ":art.query <query> - query available art files (alias for :art.list)"
  @@commands["art.listen"] = ":art.listen <name> - begin capturing pasted ANSI/ASCII art under <name>"
  @@commands["art.done"] = ":art.done - finish capturing and save art to SQLite with your provenance"
  @@commands["art.cancel"] = ":art.cancel - cancel the active art capture session"
  @@commands["art.status"] = ":art.status - check status of active art capture session"
  @@commands["art.user"] = ":art.user [<nick>] - list art saved by <nick> (defaults to yourself)"
  @@commands["art.mine"] = ":art.mine - list art saved by you"
  @@commands["art.info"] = ":art.info <name> - view provenance and details for an art file"
  @@commands["art.throttle"] = ":art.throttle [<param> <val>] - view or configure flood throttling for art playback"

  # Top-level and sub-level command matches
  match(/art$/, method: :artspew)
  match(/art\s+([^.\s][^\s]*)/, method: :play_art) # :art <name> (not :art.sub)

  match(/art\.play (.+)/, method: :play_art)
  match(/art\.random/, method: :artspew)
  match(/art\.rand/, method: :artspew)

  match(/art\.list(?:\s+(.+))?$/, method: :artlist)
  match(/art\.search(?:\s+(.+))?$/, method: :artlist)
  match(/art\.query(?:\s+(.+))?$/, method: :artlist)

  match(/art\.listen\s+(?:\(?([^\)\s]+)\)?)/, method: :start_listen)
  match(/art\.capture\s+(?:\(?([^\)\s]+)\)?)/, method: :start_listen)

  match(/art\.done$/, method: :save_listen)
  match(/art\.cancel$/, method: :cancel_listen)
  match(/art\.abort$/, method: :cancel_listen)
  match(/art\.status$/, method: :listen_status)

  match(/art\.user(?:\s+(.+))?$/, method: :list_user_art)
  match(/art\.author(?:\s+(.+))?$/, method: :list_user_art)
  match(/art\.mine$/, method: :list_my_art)

  match(/art\.info (.+)/, method: :art_info)
  match(/art\.throttle(?:\s+(.+))?$/, method: :art_throttle)

  # Passive listener to capture lines when in listen mode
  listen_to :message, method: :capture_line

  timer 30.minutes, method: :gather_files

  # Opens the art database lazily via {#art_db}; capture state starts empty per plugin instance.
  def initialize(*args)
    super
    @db_path = File.expand_path("../etc/art.sqlite3", __dir__)
    @files = []
    @listening_sessions = {}
    @listen_mutex = Mutex.new
    gather_files
  end

  # @return [SQLite3::Database] memoized etc/art.sqlite3 handle (string-keyed rows)
  def art_db
    @art_db ||= SQLite3::Database.new(@db_path, results_as_hash: true)
  end

  # @return [Array] indexed art entries available for playback/listing
  def gather_files
    puts "[Artism] Loading art index from #{@db_path}..."
    if File.exist?(@db_path)
      @files = art_db.execute("SELECT name FROM art").map { |r| r['name'] }
      puts "[Artism] Successfully indexed #{@files.length} art files."
    else
      puts "[Artism] Warning: #{@db_path} not found!"
      @files = []
    end
  end

  # ==========================================
  # Art Playback & Listing
  # ==========================================

  def play_art(m, art)
    art = art.strip
    exc = Util::Util.instance.getExcuse
    row = art_db.get_first_row(
      "SELECT a.name, a.author, a.created_at, b.content FROM art a JOIN blobs b ON a.blob_id = b.blob_id WHERE a.name = ? OR a.name LIKE ? LIMIT 1",
      [art, "%/#{art}"]
    )

    if row.nil?
      m.reply "#{m.user.nick}: #{exc} (#{art} does not appear to EXIST smfh lern2type)"
    else
      begin
        author_tag = row['author'] ? " [saved by: #{row['author']}]" : ""
        header = "%s %s%s" % [Format(:red, "Now playing: "), Format(:red, :bold, row['name']), author_tag]
        raw_art = Zlib::Inflate.inflate(row['content'])
        lines = raw_art.split(/\r?\n/)
        send_throttled_lines(m, lines, 'art', header: header)
      rescue => e
        m.reply "#{m.user.nick}: #{exc}\n(THERE WAS A FUCKIN ERROR OR SOME SHIT IDK: #{e})"
      end
    end
  end

  # Command handler: plays a random art piece through the throttled streamer.
  def artspew(m)
    row = art_db.get_first_row("SELECT name FROM art ORDER BY RANDOM() LIMIT 1")
    if row
      play_art(m, row['name'])
    else
      m.reply "#{m.user.nick}: no art available in database"
    end
  end

  # Command handler: lists/searches art names; long results overflow to paste instead of flooding.
  def artlist(m, query = nil)
    list = []
    if query.nil? || query.strip.empty?
      list = @files
    else
      clean_q = query.strip
      sluice = if clean_q =~ /^\/(.+)\/([iI])?$/
        $2 ? Regexp.new($1, Regexp::IGNORECASE) : Regexp.new($1)
      else
        Regexp.new(Regexp.escape(clean_q), Regexp::IGNORECASE)
      end rescue /#{Regexp.escape(clean_q)}/i

      list = @files.select { |f| f.encode('UTF-8', invalid: :replace, undef: :replace).match?(sluice) }
    end

    if list.empty?
      m.reply "#{m.user.nick}: no art files matched '#{query}'."
      return
    end

    if list.length <= 15
      m.reply "#{m.user.nick}: #{list.length} result(s) found: " + list.join(", ")
    else
      selection = list.take(15).join(", ")
      m.reply "#{m.user.nick}: #{list.length} results found! First 15: #{selection}"

      title = query ? "ANSI Art matching '#{query}' (#{list.length} files)" : "ANSI Art List (#{list.length} files)"
      link = paste(list.join("\n"), title)
      if link
        m.reply "#{m.user.nick}: for the rest, pls refer to: #{link}"
      else
        m.reply "#{m.user.nick}: (plus #{list.length - 15} more)"
      end
    end
  end

  # ==========================================
  # Art Listen / Capture Feature
  # ==========================================

  def start_listen(m, name)
    clean_name = name.to_s.strip.gsub(/^[\(\[\<]|[\)\]\>]$/, '')
    if clean_name.empty?
      m.reply "#{m.user.nick}: please specify a valid name for the art file (e.g. :art.listen myart)"
      return
    end

    # Check if art already exists
    existing = art_db.get_first_row("SELECT name, author FROM art WHERE name = ? COLLATE NOCASE", [clean_name])
    warning = existing ? " (Warning: '#{existing['name']}' already exists and will be overwritten)" : ""

    key = m.user.nick.downcase
    @listen_mutex.synchronize do
      @listening_sessions[key] = {
        name: clean_name,
        channel: m.channel ? m.channel.name : nil,
        buffer: [],
        started_at: Time.now
      }
    end

    m.reply "#{m.user.nick}: [Artism] Now listening for '#{clean_name}'#{warning}. Paste your art now! Send :art.done when finished or :art.cancel to abort."
  end

  # Listener feeding an active :art.listen capture; lines from other users/channels are ignored so a capture cannot be hijacked mid-paste.
  def capture_line(m)
    return if m.user.nil?
    key = m.user.nick.downcase

    # Don't capture bot control commands as part of the art
    return if m.message =~ /^:(?:art\.(?:done|cancel|abort|status|listen|capture))/

    @listen_mutex.synchronize do
      session = @listening_sessions[key]
      return unless session

      # Only capture in the same channel or in PM
      channel_match = (session[:channel].nil? && m.channel.nil?) || (m.channel && m.channel.name.downcase == session[:channel].to_s.downcase)
      if channel_match
        session[:buffer] << m.message
      end
    end
  end

  # Command handler (:art.done): persists the captured art with the capturer's provenance.
  def save_listen(m)
    key = m.user.nick.downcase
    session = nil

    @listen_mutex.synchronize do
      session = @listening_sessions.delete(key)
    end

    unless session
      m.reply "#{m.user.nick}: you are not currently in an :art.listen session. Start one with :art.listen <name>."
      return
    end

    if session[:buffer].empty?
      m.reply "#{m.user.nick}: no lines were captured for '#{session[:name]}'. Session aborted."
      return
    end

    raw_content = session[:buffer].join("\n")
    line_count = session[:buffer].length
    compressed = Zlib::Deflate.deflate(raw_content, Zlib::BEST_COMPRESSION)
    hash = Digest::SHA256.hexdigest(raw_content)

    begin
      # Check if blob already exists
      existing_blob = art_db.get_first_row("SELECT blob_id FROM blobs WHERE hash = ?", [hash])
      blob_id = nil
      if existing_blob
        blob_id = existing_blob['blob_id']
      else
        art_db.execute(
          "INSERT INTO blobs (hash, size, content) VALUES (?, ?, ?)",
          [hash, raw_content.bytesize, SQLite3::Blob.new(compressed)]
        )
        blob_id = art_db.last_insert_row_id
      end

      # Provenance: use authname if user is identified, otherwise nick
      author = (m.user.authed? && m.user.authname) ? m.user.authname : m.user.nick
      now_str = Time.now.utc.strftime("%Y-%m-%d %H:%M:%S")

      art_db.execute(
        "INSERT OR REPLACE INTO art (name, blob_id, author, created_at, lines) VALUES (?, ?, ?, ?, ?)",
        [session[:name], blob_id, author, now_str, line_count]
      )

      # Update in-memory file index
      @files << session[:name] unless @files.any? { |f| f.casecmp(session[:name]).zero? }

      m.reply "#{m.user.nick}: successfully saved '#{session[:name]}' (#{line_count} lines, #{raw_content.bytesize} bytes) with provenance author '#{author}'!"
    rescue => e
      m.reply "#{m.user.nick}: error saving art to database: #{e.message}"
    end
  end

  # Command handler discarding the active capture without saving.
  def cancel_listen(m)
    key = m.user.nick.downcase
    session = nil

    @listen_mutex.synchronize do
      session = @listening_sessions.delete(key)
    end

    if session
      m.reply "#{m.user.nick}: cancelled art capture for '#{session[:name]}' (#{session[:buffer].length} lines discarded)."
    else
      m.reply "#{m.user.nick}: you have no active :art.listen session."
    end
  end

  # Command handler reporting the active capture, if any.
  def listen_status(m)
    key = m.user.nick.downcase
    session = @listen_mutex.synchronize { @listening_sessions[key] }

    if session
      elapsed = (Time.now - session[:started_at]).to_i
      m.reply "#{m.user.nick}: active capture for '#{session[:name]}' - #{session[:buffer].length} lines captured (#{elapsed}s elapsed). Send :art.done to save."
    else
      m.reply "#{m.user.nick}: you do not have an active :art.listen session."
    end
  end

  # ==========================================
  # Provenance & Metadata Commands
  # ==========================================

  # Command handler listing art saved by the sender.
  def list_my_art(m)
    list_user_art(m, nil)
  end

  # Command handler listing art saved by another nick.
  def list_user_art(m, user_query)
    target_author = if user_query && !user_query.strip.empty?
      user_query.strip
    else
      (m.user.authed? && m.user.authname) ? m.user.authname : m.user.nick
    end

    rows = art_db.execute(
      "SELECT name, created_at, lines FROM art WHERE author LIKE ? ORDER BY created_at DESC",
      [target_author]
    )

    if rows.empty?
      m.reply "#{m.user.nick}: no art found saved by '#{target_author}'."
      return
    end

    items = rows.map do |r|
      lines_info = r['lines'] ? " (#{r['lines']} lines)" : ""
      "#{r['name']}#{lines_info}"
    end

    if items.length <= 15
      m.reply "#{m.user.nick}: art saved by '#{target_author}' (#{items.length}): " + items.join(", ")
    else
      selection = items.take(15).join(", ")
      m.reply "#{m.user.nick}: '#{target_author}' saved #{items.length} art pieces! First 15: #{selection}"
      title = "Art saved by #{target_author} (#{items.length} pieces)"
      link = paste(items.join("\n"), title)
      if link
        m.reply "#{m.user.nick}: for the rest, pls refer to: #{link}"
      else
        m.reply "#{m.user.nick}: (plus #{items.length - 15} more)"
      end
    end
  end

  # Command handler showing provenance/details for one art piece.
  def art_info(m, art_name)
    art_name = art_name.strip
    row = art_db.get_first_row(
      "SELECT a.name, a.author, a.created_at, a.lines, b.size, b.hash FROM art a JOIN blobs b ON a.blob_id = b.blob_id WHERE a.name = ? OR a.name LIKE ? LIMIT 1",
      [art_name, "%/#{art_name}"]
    )

    if row.nil?
      m.reply "#{m.user.nick}: art file '#{art_name}' not found."
    else
      author = row['author'] || 'legacy / imported'
      saved = row['created_at'] || 'initial import'
      lines = row['lines'] ? "#{row['lines']} lines" : 'unmeasured'
      size = "#{row['size']} bytes"
      hash_short = row['hash'] ? row['hash'][0..9] : 'unknown'
      m.reply "#{m.user.nick}: [Artism] '#{row['name']}' | Author: #{author} | Saved: #{saved} | Length: #{lines} | Size: #{size} | SHA: #{hash_short}"
    end
  end

  # Command handler viewing/setting the 'art' throttle tag (see Util::ThrottleManager).
  def art_throttle(m, args = nil)
    server = Util::Util.instance.hton("#{m.bot.config.server}:#{m.bot.config.port}") rescue 'default'
    if args.nil? || args.strip.empty?
      cfg = Util::ThrottleManager.get(server, 'art')
      status = cfg[:enabled] ? "ENABLED" : "DISABLED"
      m.reply "#{m.user.nick}: [Art Throttle] status: #{status} | group_size: #{cfg[:group_size]} lines | line_delay: #{cfg[:line_delay]}s | group_delay: #{cfg[:group_delay]}s (use :throttle.set art <param> <val> to change)"
    else
      tokens = args.strip.split(/\s+/)
      throttle_plugin = Throttle.allocate
      throttle_plugin.instance_variable_set(:@bot, m.bot)
      if tokens.length == 1 && (tokens[0] == "toggle" || tokens[0] == "on" || tokens[0] == "off")
        throttle_plugin.cmd_toggle(m, 'art')
      elsif tokens.length >= 2
        throttle_plugin.cmd_set(m, 'art', tokens[0], tokens[1])
      else
        m.reply "#{m.user.nick}: usage: :art.throttle or :art.throttle <param> <val> (e.g. :art.throttle line_delay 0.4)"
      end
    end
  end
end

# frozen_string_literal: true

require 'cinch'
require_relative 'Util'
require_relative 'Hooks'

# Standard base class for [0] IRC plugins.
#
# Inherit from `PluginBase` to build clean, low-friction plugins with declarative
# command registration, automatic NickServ ACL gating, SQLite persistence,
# non-blocking async operations, and flood-safe reply streaming.
#
# @example Defining a simple plugin
#   class PingPong < PluginBase
#     cmd "ping", desc: ":ping - replies with pong"
#
#     def ping(m)
#       m.reply "pong"
#     end
#   end
#
# @author [0] Core Team
class PluginBase
  include Cinch::Plugin
  include Util::PluginHelper
  include Util::PasteMaker
  include Hooks::ACLHook

  set :prefix, /^:/

  class << self
    # Hook called when PluginBase is subclassed. Ensures Cinch::Plugin
    # modules, prefix settings, and command registries are correctly isolated.
    #
    # @param subclass [Class] The child plugin class
    def inherited(subclass)
      super
      subclass.class_eval do
        include Cinch::Plugin
        include Util::PluginHelper
        include Util::PasteMaker
        include Hooks::ACLHook
        set :prefix, /^:/
        @clist = []
      end
    end

    # Listener registration with automatic reload deduplication.
    def listen_to(*types, **options)
      if respond_to?(:listeners) && listeners
        target_method = options[:method]
        listeners.reject! { |l| types.include?(l.event) && (target_method.nil? || l.method == target_method) }
      end
      super
    end

    # Declarative command registration.
    # Automatically registers Cinch matchers, adds entry to `@@commands` for `:help`
    # and `:commands`, and optionally gates execution by NickServ ACL level.
    #
    # @param pattern_or_str [String, Regexp] The command string (e.g. `"echo <text>"`) or custom Regexp
    # @param desc [String, nil] Description text shown in `:help` and `:commands`
    # @param method [Symbol, nil] The method to invoke (defaults to sanitized command name)
    # @param name [String, nil] Explicit command name for the help index
    # @param acl [Integer] Minimum NickServ ACL level required (0 = public, 50 = mod, 100 = admin)
    #
    # @example Simple command
    #   cmd "ping", desc: ":ping - health check", method: :ping
    #
    # @example Command with arguments
    #   cmd "echo <text>", desc: ":echo <text> - repeat text", method: :echo
    #
    # @example Protected admin command
    #   cmd "kick <user>", desc: ":kick <user> - kick user", acl: 50, method: :kick
    def cmd(pattern_or_str, desc: nil, method: nil, name: nil, acl: 0)
      @clist ||= []
      Util::PluginHelper.class_variable_get(:@@commands) rescue Util::PluginHelper.class_variable_set(:@@commands, {})
      all_cmds = Util::PluginHelper.class_variable_get(:@@commands)

      if pattern_or_str.is_a?(Regexp)
        cmd_name = name || pattern_or_str.source.scan(/[a-zA-Z0-9_-]+/).first || "cmd"
        match_rxp = pattern_or_str
      else
        str = pattern_or_str.to_s.strip.sub(/^:/, '')
        parts = str.split(/\s+/, 2)
        root = parts.first
        cmd_name = name || root

        if parts.length > 1
          # If arguments specified (e.g. "echo <text>"), match command with whitespace and arguments
          match_rxp = /#{Regexp.escape(root)}\s+(.+)$/
        else
          # Standalone command
          match_rxp = /#{Regexp.escape(root)}$/
        end
      end

      clean_name = cmd_name.to_s.sub(/^:/, '')
      @clist << clean_name unless @clist.include?(clean_name)

      if desc
        prefix_char = desc.start_with?(":") ? "" : ":"
        all_cmds[clean_name] = "#{prefix_char}#{desc}"
      else
        all_cmds[clean_name] = ":#{clean_name}"
      end

      # Target method
      handler_method = method || clean_name.tr('.-', '_').to_sym

      # Deduplicate matchers on reload to prevent duplicate handlers firing
      matchers.reject! { |existing| existing.pattern == match_rxp } if respond_to?(:matchers)

      # If ACL level required, create an ACL-enforced wrapper
      if acl && acl.to_i > 0
        wrapper_name = :"_acl_gate_#{handler_method}_#{acl}"
        define_method(wrapper_name) do |m, *args|
          return unless check_acl!(m, acl.to_i)
          send(handler_method, m, *args)
        end
        match match_rxp, method: wrapper_name
      else
        match match_rxp, method: handler_method
      end
    end

    # Declarative subcommand registration under a top-level namespace.
    #
    # @param root [String] Top-level namespace root (e.g. `"todo"` or `"art"`)
    # @param sub_pattern [String] Subcommand pattern (e.g. `"add <item>"` or `"list"`)
    # @param desc [String, nil] Description shown in `:help` and `:commands`
    # @param method [Symbol, nil] Target handler method
    # @param acl [Integer] Minimum NickServ ACL level required
    #
    # @example Registering subcommands
    #   subcmd "todo", "add <item>", desc: ":todo.add <item> - add item", method: :add_todo
    #   subcmd "todo", "list", desc: ":todo.list - view items", method: :list_todos
    def subcmd(root, sub_pattern, desc: nil, method: nil, acl: 0)
      clean_root = root.to_s.sub(/^:/, '')
      clean_sub = sub_pattern.to_s.strip.sub(/^:/, '')
      sub_first = clean_sub.split(/\s+/).first
      full_name = "#{clean_root}.#{sub_first}"

      parts = clean_sub.split(/\s+/, 2)
      if parts.length > 1
        rxp = /#{Regexp.escape(clean_root)}\.#{Regexp.escape(sub_first)}\s+(.+)$/
      else
        rxp = /#{Regexp.escape(clean_root)}\.#{Regexp.escape(sub_first)}$/
      end

      full_desc = desc || "#{full_name} - #{full_name} command"
      cmd(rxp, name: full_name, desc: full_desc, method: method, acl: acl)
    end
  end

  # --- INSTANCE HELPERS ---

  # Access SQLite table using Mongo-like document collection API.
  #
  # @param table [String, Symbol] The table / collection name
  # @param db_name [String] Database namespace (defaults to `"extendobot"`)
  # @return [Util::SQLiteCollection] Collection wrapper providing find, insert_one, update_one, delete_one
  #
  # @example Querying a collection
  #   reminders = db("reminders").find({ "user" => m.user.nick }).to_a
  def db(table, db_name = "extendobot")
    Util::Util.instance.getCollection(db_name, table.to_s)
  end

  # Returns normalized server key (e.g. "ircd.chat:6697" -> "ircd_chat_6697").
  #
  # @param m [Cinch::Message] The incoming IRC message
  # @return [String] Normalized database-safe server key
  def server_id(m)
    Util::Util.instance.hton("#{m.bot.config.server}:#{m.bot.config.port}") rescue (m.bot.config.server || "default")
  end

  # Returns destination channel name (if message originated in channel) or user nick (if via PM).
  #
  # @param m [Cinch::Message] The incoming IRC message
  # @return [String] Channel name (e.g. `"#tcpdirect"`) or sender's nickname
  def target_name(m)
    m.channel ? m.channel.name : m.user.nick
  end

  # Returns target recipient object suitable for direct replies or messages.
  #
  # @param m [Cinch::Message] The incoming IRC message
  # @return [Cinch::Channel, Cinch::User] Target channel or user
  def target_recipient(m)
    m.channel || m.user
  end

  # Validates whether the sender is authenticated with NickServ and has sufficient ACL level.
  #
  # @param m [Cinch::Message] The incoming IRC message
  # @param required_level [Integer] Required permission level (0-9001)
  # @param silent [Boolean] If true, suppresses automatic denial reply to IRC
  # @return [Boolean] True if access granted, false otherwise
  def check_acl!(m, required_level = 0, silent: false)
    return true if required_level <= 0

    self.class.class_variable_set(:@@levelRequired, required_level)
    passed = aclcheck(m)
    unless passed
      m.reply("#{m.user.nick}: access denied (level #{required_level}+ required)") unless silent
    end
    passed
  end

  # Executes a block asynchronously in a background thread to prevent blocking IRC event loop.
  # Automatically traps unhandled exceptions, logs backtraces, and replies with a randomized excuse.
  #
  # @param m [Cinch::Message, nil] Optional message context for error notifications
  # @yield Block of code to execute in background
  # @return [Thread] The spawned background thread
  def async(m = nil, &block)
    Thread.new do
      begin
        block.call
      rescue => e
        puts "[#{self.class.name}] Background error: #{e.class}: #{e.message}\n#{e.backtrace.take(5).join("\n")}"
        if m
          exc = Util::Util.instance.getExcuse rescue "an unexpected error occurred"
          m.reply("#{m.user.nick}: #{exc} (error in #{self.class.name})") rescue nil
        end
      end
    end
  end

  # Sends short text directly to IRC, or automatically uploads to pastebin if output exceeds threshold.
  #
  # @param m [Cinch::Message] The incoming IRC message
  # @param lines [Array<String>, String] Output lines to deliver
  # @param max_lines [Integer] Maximum lines to print inline (default: 4)
  # @param title [String, nil] Title for pastebin upload
  # @return [void]
  def reply_or_paste(m, lines, max_lines: 4, title: nil)
    clean_lines = lines.is_a?(String) ? lines.split(/\r?\n/) : lines.map(&:to_s)
    clean_lines = clean_lines.reject { |l| l.strip.empty? }

    return if clean_lines.empty?

    if clean_lines.length <= max_lines && clean_lines.join(" ").length <= 400
      clean_lines.each { |l| m.reply l }
    else
      clean_lines.take(max_lines - 1).each { |l| m.reply l }
      link = paste(clean_lines.join("\n"), title || "#{self.class.name} output")
      if link
        m.reply("for the rest, pls refer to: #{link}")
      else
        m.reply("... [output truncated: #{clean_lines.length - (max_lines - 1)} more lines; pastebin upload failed]")
      end
    end
  end

  # Streams multi-line output using dual-interval flood throttling in a background thread.
  #
  # @param m [Cinch::Message] The incoming IRC message
  # @param lines [Array<String>, String] Text lines to stream
  # @param tag [String, nil] Throttle profile tag (defaults to lowercase class name)
  # @param header [String, nil] Optional header message sent before stream starts
  # @return [void]
  def throttle_stream(m, lines, tag = nil, header: nil)
    cmd_tag = tag || self.class.name.downcase
    send_throttled_lines(m, lines, cmd_tag, header: header)
  end

  # Generates a random humorous excuse string from the database.
  #
  # @return [String] Random excuse
  def excuse
    Util::Util.instance.getExcuse
  end

  # Generates a random success celebration string from the database.
  #
  # @return [String] Random success phrase
  def success_msg
    Util::Util.instance.getSuccess
  end
end

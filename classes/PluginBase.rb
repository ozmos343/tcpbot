# frozen_string_literal: true

require 'cinch'
require_relative 'Util'
require_relative 'Hooks'

# PluginBase: Standard base class for [0] IRC plugins
#
# Provides:
# - Automatic Cinch::Plugin setup with standard ':' command prefix
# - Declarative command & subcommand registration (automatic @clist and @@commands)
# - Integrated NickServ ACL checking and rejection handling
# - Convenient database access (MongoDB-like SQLite collection API)
# - Safe async execution (background threads with error trapping & excuses)
# - Smart output helpers (auto-pastebin overflow, flood throttling)
class PluginBase
  include Cinch::Plugin
  include Util::PluginHelper
  include Util::PasteMaker
  include Hooks::ACLHook

  set :prefix, /^:/

  class << self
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

    # Declarative command registration
    #
    # Usage:
    #   cmd "ping", desc: "health check", method: :ping
    #   cmd "echo <text>", desc: "echo text back to user", method: :echo
    #   cmd "ban <user>", desc: "ban a user", acl: 100, method: :ban
    #   cmd /custom\s+(\d+)/, name: "custom", desc: "custom regex handler", method: :custom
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

    # Declarative subcommand registration
    #
    # Usage:
    #   subcmd "todo", "add <item>", desc: "add todo item", method: :add_todo
    #   subcmd "todo", "list", desc: "list your todo items", method: :list_todos
    #   subcmd "todo", "clear", desc: "clear todo items", acl: 50, method: :clear_todos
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

  # Access SQLite table with Mongo-like API (find, insert_one, update_one, delete_one)
  def db(table, db_name = "extendobot")
    Util::Util.instance.getCollection(db_name, table.to_s)
  end

  # Normalized server key (e.g. "ircd.chat:6697" -> "ircd_chat_6697")
  def server_id(m)
    Util::Util.instance.hton("#{m.bot.config.server}:#{m.bot.config.port}") rescue (m.bot.config.server || "default")
  end

  # Channel name (if message was sent in channel) or user nick (if sent via PM)
  def target_name(m)
    m.channel ? m.channel.name : m.user.nick
  end

  # Channel or PM recipient for replies
  def target_recipient(m)
    m.channel || m.user
  end

  # Verify ACL level against NickServ authenticated account
  def check_acl!(m, required_level = 0, silent: false)
    return true if required_level <= 0

    self.class.class_variable_set(:@@levelRequired, required_level)
    passed = aclcheck(m)
    unless passed
      m.reply("#{m.user.nick}: access denied (level #{required_level}+ required)") unless silent
    end
    passed
  end

  # Asynchronous background execution (prevents blocking IRC event loop)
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

  # Send short response inline, or upload to pastebin/sprunge if output exceeds max_lines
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

  # Flood-throttled delivery for long output / art banners
  def throttle_stream(m, lines, tag = nil, header: nil)
    cmd_tag = tag || self.class.name.downcase
    send_throttled_lines(m, lines, cmd_tag, header: header)
  end

  # Excuse generator
  def excuse
    Util::Util.instance.getExcuse
  end

  # Success generator
  def success_msg
    Util::Util.instance.getSuccess
  end
end

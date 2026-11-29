# frozen_string_literal: true

require 'cinch'
require_relative '../classes/Util.rb'

# Command discovery, plugin inventory, and hierarchical command navigation.
#
# Categorizes top-level commands, tracks subcommands marked with asterisks (`*`),
# and filters out legacy aliases for a clean IRC interface.
#
# @author [0] Core Team
class PlugTool
  include Cinch::Plugin
  include Util::PluginHelper
  @clist = %w{plug plug.list plug.commands}
  @@commands["plug"] = ":plug - produce list of plugins available"
  @@commands["plug.list"] = ":plug.list [.enabled|.disabled] - list plugins (optional filter)"
  @@commands["plug.commands"] = ":plug.commands [<cmd>|<plugin>] - produce subcommands for <cmd> or commands for <plugin>"
  @@commands["plugs"] = ":plugs - produce list of plugins available"
  @@commands["commands"] = ":commands [<cmd>|<plugin>] - produce top-level commands, subcommands for <cmd>, or commands for <plugin>"
  set :prefix, /^:/

  # Hierarchical matches
  match /plug$/, method: :interstitial
  match /plug\.list(?:\s+(.+))?$/, method: :interstitial
  match /plug\.commands(?:\s+(.+))?$/, method: :pluginfo

  # Legacy aliases
  match /commands(?:\s+(.+))?$/, method: :pluginfo
  match /plugs(?:\s+(.+))?$/, method: :interstitial

  # Literal :command handler: deliberately fail with an excuse
  match /^command(?:\s+.*)?$/, method: :literal_command

  KNOWN_ALIASES = %w{
    join part stay github
    add-excuse add-success
    dynload reload unload load coreload hotswap plugs
    exec eval chainsaw cowsay figlet fortune
    remind-me list-reminders rm-reminder
    acl-get acl-ls acl-add acl-rm acl-mod
    ++ -- s// s/// m//
  }.freeze

  # Deliberate failure excuse for users sending literal `:command`.
  #
  # @param m [Cinch::Message] The incoming IRC message
  # @return [void]
  def literal_command(m)
    exc = Util::Util.instance.getExcuse
    m.reply "#{m.user.nick}: #{exc}"
  end

  # Routes plugin list requests with optional filter.
  #
  # @param m [Cinch::Message] The incoming IRC message
  # @param filter [String, nil] Filter flag (.enabled, .disabled, or nil)
  # @return [void]
  def interstitial(m, filter = nil) 
    filter = filter.to_s.strip unless filter.nil?
    case filter
    when ".enabled"
      plugs(m, :enabled)
    when ".disabled"
      plugs(m, :disabled)
    else
      plugs(m, :all)
    end
  end

  # Lists plugins loaded in memory matching filter.
  #
  # @param m [Cinch::Message] The incoming IRC message
  # @param opt [Symbol] Filter option (:enabled, :disabled, :all)
  # @return [void]
  def plugs(m, opt) 
    plugins = Dir.glob("./plugins/*.rb").map do |plugin|
      plugname = File.basename(plugin, ".*")
      next nil unless Object.const_defined?(plugname)
      enabled = m.bot.config.plugins.plugins.include?(Object.const_get(plugname)) rescue false
      ret = (opt == :enabled  &&  enabled) ||
            (opt == :disabled && !enabled) ||
            (opt == :all                 ) ? plugname : nil
      ret
    end.compact.sort

    m.reply("#{plugins.length} plugins (#{opt}): " + plugins.join(" "))
  end

  # Displays top-level commands, or drills down into subcommands for target command.
  #
  # @param m [Cinch::Message] The incoming IRC message
  # @param query [String, nil] Command name or plugin name
  # @return [void]
  def pluginfo(m, query = nil)
    all_cmds = Util::PluginHelper.class_variable_get(:@@commands)

    # Subcommands mapping by root
    subs_by_root = Hash.new { |h, k| h[k] = [] }
    all_cmds.keys.each do |c|
      clean = c.sub(/^:/, '').strip
      if clean.include?('.')
        root = clean.split('.').first.downcase
        subs_by_root[root] << clean
      end
    end

    if query && !query.strip.empty?
      target = query.strip.sub(/^:/, '').downcase

      # Check if user asked for legacy aliases
      if target == "aliases" || target == "alias"
        alias_cmds = KNOWN_ALIASES.select { |a| all_cmds.key?(a) || all_cmds.key?(":#{a}") }
        formatted = alias_cmds.map { |a| a =~ /^[^a-zA-Z0-9]/ ? a : ":#{a}" }.sort
        m.reply("#{m.user.nick}: Legacy command aliases (#{formatted.length}): " + formatted.join(" "))
        return
      end

      # 1. Check if target is a root command that has subcommands (e.g. 'art', 'ai', 'acl', 'bot')
      subs = subs_by_root[target]

      # Special mapping: if target is 'toilet', include both 'toilet.*' and 'unix.toilet.*'
      if target == 'toilet'
        subs += all_cmds.keys.map { |c| c.sub(/^:/, '') }.select { |c| c.start_with?("unix.toilet.") || c.start_with?("toilet.") }
      end
      subs = subs.uniq.sort

      if !subs.empty?
        formatted = subs.map { |c| ":#{c}" }
        m.reply("#{m.user.nick}: Subcommands for :#{target} (#{formatted.length}): " + formatted.join(" "))
        m.reply("(Use :help <subcommand> for usage and options)")
        return
      end

      # 2. Check if target is a standalone top-level command
      if all_cmds.key?(target) || all_cmds.key?(":#{target}")
        help_desc = all_cmds[target] || all_cmds[":#{target}"]
        m.reply("#{m.user.nick}: :#{target} is a standalone command with no subcommands.")
        m.reply("  #{help_desc}")
        return
      end

      # 3. Check if target is a plugin name (e.g. 'Artism', 'Ollama', 'PlugTool')
      bot = m.bot
      plugin_class = bot.plugins.map(&:class).find { |k| k.name.downcase == target || k.name.downcase == target.sub(/plugin$/, '') }
      if plugin_class
        clist = plugin_class.instance_variable_get(:@clist) || []
        formatted = clist.map { |c| c.start_with?(":") ? c : ":#{c}" }.sort
        m.reply("#{m.user.nick}: Commands registered by plugin #{plugin_class.name} (#{formatted.length}): " + formatted.join(" "))
        return
      end

      m.reply("#{m.user.nick}: no command, root, or plugin found matching '#{query}'. Send :commands for the list.")
    else
      # Top-level commands view:
      # Exclude subcommands (containing '.') and legacy aliases
      toplevel = all_cmds.keys.map { |c| c.sub(/^:/, '').strip }.reject do |c|
        c.include?('.') || KNOWN_ALIASES.include?(c)
      end.uniq.sort

      display = toplevel.map do |cmd|
        has_subs = subs_by_root.key?(cmd.downcase) && !subs_by_root[cmd.downcase].empty?
        has_subs ? ":#{cmd}*" : ":#{cmd}"
      end

      # Chunk cleanly to fit comfortably within IRC limits
      chunks = []
      current_chunk = []
      current_len = 0
      display.each do |cmd|
        if current_len + cmd.length + 1 > 360
          chunks << current_chunk.join(" ")
          current_chunk = [cmd]
          current_len = cmd.length
        else
          current_chunk << cmd
          current_len += cmd.length + 1
        end
      end
      chunks << current_chunk.join(" ") unless current_chunk.empty?

      m.reply("#{m.user.nick}: Commands (* has subcommands):")
      chunks.each do |chunk|
        m.reply("  " + chunk)
      end
      m.reply("Send :commands <cmd> (e.g. :commands art) to view subcommands, or :help <cmd> for usage.")
    end
  end
end

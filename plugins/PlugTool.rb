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
  @@commands["plug.list.enabled"] = ":plug.list .enabled - list currently loaded and enabled plugins"
  @@commands["plug.list.disabled"] = ":plug.list .disabled - list currently disabled plugins"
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
  match /command(?:\s+.*)?$/, method: :literal_command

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
    exc = Util::Util.instance.getExcuse(m)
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

      # 1. Check if target is a root command or branch that has subcommands (e.g. 'art', 'ai', 'ai.boost', 'context')
      matching_cmds = all_cmds.keys.map { |c| c.sub(/^:/, '').strip }.select do |c|
        c.downcase.start_with?("#{target}.")
      end

      # If no direct match, check if target is an unambiguous child branch (e.g. 'boost' -> 'ai.boost', 'context' -> 'ai.context')
      if matching_cmds.empty? && !target.include?('.')
        matching_branches = all_cmds.keys.map { |c| c.sub(/^:/, '').strip }.select do |c|
          c.downcase.include?(".#{target}.")
        end
        if !matching_branches.empty?
          first_match = matching_branches.first.downcase
          idx = first_match.index(".#{target}.")
          target = first_match[0..(idx + target.length)]
          matching_cmds = all_cmds.keys.map { |c| c.sub(/^:/, '').strip }.select do |c|
            c.downcase.start_with?("#{target}.")
          end
        end
      end

      # Special mapping: if target is 'toilet', include both 'toilet.*' and 'unix.toilet.*'
      if target == 'toilet'
        matching_cmds += all_cmds.keys.map { |c| c.sub(/^:/, '') }.select { |c| c.start_with?("unix.toilet.") || c.start_with?("toilet.") }
      end
      matching_cmds = matching_cmds.uniq.sort

      if !matching_cmds.empty?
        prefix_pattern = /\A#{Regexp.escape(target)}\./i
        immediate_words = {}

        matching_cmds.each do |c|
          remainder = c.sub(prefix_pattern, '')
          parts = remainder.split('.')
          word = parts.first.downcase
          has_children = parts.length > 1 || matching_cmds.any? { |other| other.downcase.start_with?("#{target}.#{word}.") }
          immediate_words[word] ||= has_children
          immediate_words[word] = true if has_children
        end

        items = immediate_words.keys.sort.map do |word|
          immediate_words[word] ? "#{word}*" : word
        end

        chunks = []
        current_chunk = []
        current_len = 0
        items.each do |item|
          if current_len + item.length + 1 > 360
            chunks << current_chunk.join(" ")
            current_chunk = [item]
            current_len = item.length
          else
            current_chunk << item
            current_len += item.length + 1
          end
        end
        chunks << current_chunk.join(" ") unless current_chunk.empty?

        m.reply("#{m.user.nick}: subcommands for :#{target}:")
        chunks.each do |chunk|
          m.reply("  " + chunk)
        end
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

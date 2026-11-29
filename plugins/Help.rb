# frozen_string_literal: true

require 'cinch'
require_relative '../classes/Util.rb'

# Hierarchical command and topic help browser.
#
# Resolves exact command names, prefix namespaces (e.g. "art" matching all "art.*"),
# or searches command descriptions for keywords.
#
# @author [0] Core Team
class Help
  include Cinch::Plugin
  include Util::PluginHelper
  @clist = %w{help}
  @@commands["help"] = ":help [<cmd>|<category>] - produce help for <cmd> or list subcommands for <category>"
  set :prefix, /^:/
  match /help(?:\s+(.+))?$/, method: :gethelp

  # Look up help documentation for a specific command, namespace, or topic.
  #
  # @param m [Cinch::Message] The incoming IRC message
  # @param topic [String, nil] Target command or category
  # @return [void]
  def gethelp(m, topic = nil)
    cmds = self.class.class_eval { @@commands }
    if topic.nil? || topic.strip.empty?
      roots = cmds.keys.map { |k| k.sub(/^:/, '').split(/[\.\-\s]/).first }.uniq.sort
      m.reply("#{m.user.nick}: Available command categories: " + roots.map { |r| ":#{r}" }.join(" ") + " | Use :help <topic> or :commands for full list.")
      return
    end

    target = topic.strip.sub(/^:/, '')

    # 1. Exact match
    if cmds[target]
      m.reply(cmds[target])
      return
    elsif cmds[":#{target}"]
      m.reply(cmds[":#{target}"])
      return
    end

    # 2. Hierarchical / prefix match (e.g. 'art' matches 'art', 'art.play', 'art.listen' etc.)
    matched = cmds.select do |k, v|
      clean_k = k.sub(/^:/, '')
      clean_k == target || clean_k.start_with?("#{target}.") || clean_k.start_with?("#{target}-")
    end

    if matched.empty?
      # 3. Keyword search in descriptions
      matched = cmds.select { |k, v| k.include?(target) || v.downcase.include?(target.downcase) }
    end

    if matched.empty?
      m.reply("#{m.user.nick}: no help found for '#{topic}'. Try :commands to see all commands.")
    elsif matched.length == 1
      m.reply(matched.values.first)
    else
      # Multiple matches: show summary
      entries = matched.map { |k, v| v }
      if entries.length <= 6
        entries.each { |line| m.reply(line) }
      else
        m.reply("#{m.user.nick}: #{matched.length} commands for '#{target}': " + matched.keys.map { |k| k.start_with?(":") ? k : ":#{k}" }.join(", "))
        m.reply("Use :help <specific_cmd> for details.")
      end
    end
  end
end

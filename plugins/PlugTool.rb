require 'cinch'
require_relative '../classes/Util.rb'

class PlugTool
  include Cinch::Plugin
  include Util::PluginHelper
  @clist = %w{plug plug.list plug.commands}
  @@commands["plug"] = ":plug - produce list of plugins available"
  @@commands["plug.list"] = ":plug.list [.enabled|.disabled] - list plugins (optional filter)"
  @@commands["plug.commands"] = ":plug.commands [<plugin>] - produce commands for <plugin>, or all commands if no plugin given"
  @@commands["plugs"] = ":plugs - produce list of plugins available"
  @@commands["commands"] = ":commands [<plugin>] - produce commands for <plugin>, or list of all commands if no plugin is given"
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

  def literal_command(m)
    exc = Util::Util.instance.getExcuse
    m.reply "#{m.user.nick}: #{exc}"
  end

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

  def pluginfo(m, modname = nil)
    bot = m.bot
    if modname && !modname.strip.empty?
      clean_mod = modname.strip
      if File.exist?("plugins/#{clean_mod}.rb")
        begin
          kc = Kernel.const_get(clean_mod)
          i = bot.plugins.detect { |x| x.class == kc }
          if i.nil?
            m.reply("#{clean_mod} not loaded currently: " + Util::Util.instance.getExcuse)
          else
            clist = i.class.instance_variable_get(:@clist) || []
            formatted = clist.map { |c| c.start_with?(":") ? c : ":#{c}" }.sort
            m.reply("Commands for #{clean_mod} (#{formatted.length}): " + formatted.join(", "))
          end
        rescue Exception => e
          m.reply("Error inspecting #{clean_mod}: #{e.message}")
        end
      else
        m.reply("Plugin #{clean_mod} not found: " + Util::Util.instance.getExcuse)
      end
    else
      # All commands: safely read keys without mutating @@commands
      all_cmds = Util::PluginHelper.class_variable_get(:@@commands)
      formatted = all_cmds.keys.map { |c| c.start_with?(":") ? c : ":#{c}" }.sort.uniq

      # Chunk to fit comfortably within IRC line limits (~400 bytes)
      chunks = []
      current_chunk = []
      current_len = 0
      formatted.each do |cmd|
        if current_len + cmd.length + 1 > 380
          chunks << current_chunk.join(" ")
          current_chunk = [cmd]
          current_len = cmd.length
        else
          current_chunk << cmd
          current_len += cmd.length + 1
        end
      end
      chunks << current_chunk.join(" ") unless current_chunk.empty?

      m.reply("#{m.user.nick}: #{formatted.length} available commands:")
      chunks.each do |chunk|
        m.reply("  " + chunk)
      end
      m.reply("(Use :help <command> for syntax and usage details)")
    end
  end
end

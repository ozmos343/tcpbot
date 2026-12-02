# encoding: utf-8
require 'cinch'
require_relative '../classes/Util.rb'

# Configures dynamic flood rate-limiting parameters across commands.
#
# Allows operators to tune group sizing, line delays, and group delays
# to eliminate `Excess Flood` kills during large text streaming.
#
# @author [0] Core Team
class Throttle
  include Cinch::Plugin
  include Hooks::ACLHook
  include Util::PluginHelper

  set :prefix, /^:/

  @clist = %w{throttle throttle.get throttle.set throttle.toggle throttle.reset}
  @@commands["throttle"] = ":throttle [<target>] - show flood throttle settings for <target> (targets: default, art, toilet, cowsay, fortune)"
  @@commands["throttle.get"] = ":throttle.get [<target>] - show flood throttle settings for <target>"
  @@commands["throttle.set"] = ":throttle.set <target> <param> <val> - (ACL >= 50) set param (enabled|group_size|line_delay|group_delay) for <target>"
  @@commands["throttle.toggle"] = ":throttle.toggle <target> - (ACL >= 50) quickly toggle throttling on/off for <target>"
  @@commands["throttle.reset"] = ":throttle.reset <target> - (ACL >= 50) reset <target> throttling to default values"

  match(/throttle(?:\s+([^\s]+))?$/, method: :cmd_get)
  match(/throttle\.get(?:\s+([^\s]+))?$/, method: :cmd_get)
  match(/throttle\.set\s+([^\s]+)\s+([^\s]+)\s+([^\s]+)$/, method: :cmd_set)
  match(/throttle\.toggle\s+([^\s]+)$/, method: :cmd_toggle)
  match(/throttle\.reset\s+([^\s]+)$/, method: :cmd_reset)

  KNOWN_TARGETS = %w{default art toilet cowsay fortune}.freeze

  # Displays current throttle configurations for a command or all known targets.
  #
  # @param m [Cinch::Message] The incoming IRC message
  # @param target [String, nil] Target command tag (e.g. "art", "toilet", or nil for summary)
  # @return [void]
  def cmd_get(m, target = nil)
    server = Util::Util.instance.hton("#{m.bot.config.server}:#{m.bot.config.port}") rescue 'default'

    if target && !target.strip.empty?
      t = target.strip.downcase
      cfg = Util::ThrottleManager.get(server, t)
      status_str = cfg[:enabled] ? "ENABLED" : "DISABLED"
      m.reply "#{m.user.nick}: [Throttle: '#{t}'] status: #{status_str} | group_size: #{cfg[:group_size]} lines | line_delay: #{sprintf('%.2f', cfg[:line_delay])}s | group_delay: #{sprintf('%.2f', cfg[:group_delay])}s"
    else
      # Summary across known targets
      parts = KNOWN_TARGETS.map do |t|
        cfg = Util::ThrottleManager.get(server, t)
        status = cfg[:enabled] ? "ON" : "OFF"
        "#{t} (#{cfg[:group_size]} lines, #{cfg[:line_delay]}s/#{cfg[:group_delay]}s, #{status})"
      end
      m.reply "#{m.user.nick}: [Throttle Settings] " + parts.join(" | ")
      m.reply "Usage: :throttle.set <target> <group_size|line_delay|group_delay|enabled> <val> (or :throttle.toggle <target>)"
    end
  end

  # Modifies a throttling parameter for a command target.
  #
  # @param m [Cinch::Message] The incoming IRC message
  # @param target [String] Command tag (e.g. "art" or "default")
  # @param param [String] Parameter name (group_size, line_delay, group_delay, enabled)
  # @param val [String] New value
  # @return [void]
  def cmd_set(m, target, param, val)
    @@levelRequired = 50
    unless aclcheck(m)
      m.reply "#{m.user.nick}: access denied (level 50+ required to configure throttling)"
      return
    end

    server = Util::Util.instance.hton("#{m.bot.config.server}:#{m.bot.config.port}") rescue 'default'
    t = target.strip.downcase
    p = param.strip.downcase
    v = val.strip.downcase

    canonical_param = case p
    when "group_size", "size", "lines", "burst"
      "group_size"
    when "line_delay", "line", "delay", "ms"
      "line_delay"
    when "group_delay", "group", "pause", "burst_delay"
      "group_delay"
    when "enabled", "enable", "on", "active"
      "enabled"
    else
      nil
    end

    if canonical_param.nil?
      m.reply "#{m.user.nick}: unknown throttle parameter '#{param}'. Valid parameters: group_size, line_delay, group_delay, enabled"
      return
    end

    saved_val = nil
    case canonical_param
    when "enabled"
      saved_val = (v == "1" || v == "true" || v == "on" || v == "yes") ? "1" : "0"
    when "group_size"
      num = v.to_i
      if num < 1 || num > 50
        m.reply "#{m.user.nick}: group_size must be between 1 and 50 lines."
        return
      end
      saved_val = num.to_s
    when "line_delay"
      f = v.to_f
      # Auto-convert ms to seconds if user supplied integer > 10 (e.g. 350 -> 0.35)
      f /= 1000.0 if f > 10.0
      if f < 0.0 || f > 10.0
        m.reply "#{m.user.nick}: line_delay must be between 0.0 and 10.0 seconds."
        return
      end
      saved_val = f.round(3).to_s
    when "group_delay"
      f = v.to_f
      f /= 1000.0 if f > 10.0
      if f < 0.0 || f > 30.0
        m.reply "#{m.user.nick}: group_delay must be between 0.0 and 30.0 seconds."
        return
      end
      saved_val = f.round(3).to_s
    end

    Util::ThrottleManager.set(server, t, canonical_param, saved_val)
    cfg = Util::ThrottleManager.get(server, t)
    status_str = cfg[:enabled] ? "ENABLED" : "DISABLED"
    m.reply "#{m.user.nick}: updated throttle for '#{t}' -> #{canonical_param} = #{saved_val} (status: #{status_str}, #{cfg[:group_size]} lines/group, #{cfg[:line_delay]}s line delay, #{cfg[:group_delay]}s group delay)"
  end

  # Toggles rate limiting enabled status on or off for a command target.
  #
  # @param m [Cinch::Message] The incoming IRC message
  # @param target [String] Command tag
  # @return [void]
  def cmd_toggle(m, target)
    @@levelRequired = 50
    unless aclcheck(m)
      m.reply "#{m.user.nick}: access denied (level 50+ required to configure throttling)"
      return
    end

    server = Util::Util.instance.hton("#{m.bot.config.server}:#{m.bot.config.port}") rescue 'default'
    t = target.strip.downcase
    cfg = Util::ThrottleManager.get(server, t)
    new_state = !cfg[:enabled]
    Util::ThrottleManager.set(server, t, "enabled", new_state ? "1" : "0")

    state_word = new_state ? "ENABLED" : "DISABLED"
    m.reply "#{m.user.nick}: throttling for '#{t}' is now #{state_word}."
  end

  # Resets throttle settings for a target back to default values.
  #
  # @param m [Cinch::Message] The incoming IRC message
  # @param target [String] Command tag
  # @return [void]
  def cmd_reset(m, target)
    @@levelRequired = 50
    unless aclcheck(m)
      m.reply "#{m.user.nick}: access denied (level 50+ required to configure throttling)"
      return
    end

    server = Util::Util.instance.hton("#{m.bot.config.server}:#{m.bot.config.port}") rescue 'default'
    t = target.strip.downcase
    conf = Util::Util.instance.getCollection("extendobot", "config")
    %w{enabled group_size line_delay group_delay}.each do |k|
      conf.delete_one({ 'server' => server, 'key' => "throttle_#{t}_#{k}" })
    end

    cfg = Util::ThrottleManager.get(server, t)
    m.reply "#{m.user.nick}: reset throttling for '#{t}' to defaults (enabled: #{cfg[:enabled]}, group_size: #{cfg[:group_size]}, line_delay: #{cfg[:line_delay]}s, group_delay: #{cfg[:group_delay]}s)."
  end
end

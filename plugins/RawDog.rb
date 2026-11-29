require 'cinch'
require 'open-uri'
require_relative '../classes/Util.rb'
require_relative '../classes/Sandbox.rb'

class RawDog
  include Cinch::Plugin
  include Hooks::ACLHook
  include Util::PluginHelper
  set :prefix, /^:/
  @clist = %w{raw raw.exec raw.eval}
  @@commands["raw"] = ":raw <cmd> - run <cmd> in sandboxed shell (ACL >= 9001)"
  @@commands["raw.exec"] = ":raw.exec <cmd> - run <cmd> in sandboxed shell (ACL >= 9001)"
  @@commands["raw.eval"] = ":raw.eval <rcode> - evaluate <rcode> in isolated Ruby sandbox (ACL >= 9001)"
  @@commands["exec"] = ":exec <cmd> - alias for :raw"
  @@commands["eval"] = ":eval <rcode> - evaluate <rcode> as ruby code"
  @@levelRequired = 9001

  # Hierarchical matches
  match /raw$/, method: :raw_help
  match /raw\s+([^.\s].*)/, method: :raw
  match /raw\.exec (.+)/, method: :raw
  match /raw\.eval (.+)/, method: :reval

  # Legacy aliases
  match /exec (.+)/, method: :raw
  match /eval (.+)/, method: :reval

  def raw_help(m)
    m.reply "#{m.user.nick}: :raw <cmd> or :raw.exec <cmd> runs terminal commands; :raw.eval <code> evaluates Ruby in an isolated subprocess."
  end

  def raw(m, cmd)
    unless aclcheck(m)
      e = Util::Util.instance.getExcuse
      m.reply "#{m.user.nick}: #{e} (access level 9001+ required)"
      return
    end

    res = Util::Sandbox.exec_command(cmd)
    if res[:success]
      res[:output].each_line do |line|
        m.reply line.chomp
      end
    else
      m.reply "[Sandbox Error] #{res[:output]}"
    end
  end

  def reval(m, code)
    unless aclcheck(m)
      e = Util::Util.instance.getExcuse
      m.reply "#{m.user.nick}: #{e} (access level 9001+ required)"
      return
    end

    res = Util::Sandbox.eval_ruby(code)
    if res[:success]
      res[:output].each_line do |line|
        m.reply line.chomp
      end
    else
      m.reply "[Sandbox Ruby Error] #{res[:output]}"
    end
  end
end

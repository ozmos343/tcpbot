require 'cinch'
require 'open-uri'
require_relative '../classes/Util.rb'
require_relative '../classes/Sandbox.rb'

class RawCmd
  include Cinch::Plugin
  include Hooks::ACLHook
  include Util::PluginHelper
  set :prefix, /^:/
  @clist = %w{raw eval}
  @@commands["raw"] = ":raw <cmd> - run <cmd> in sandboxed shell (ACL >= 9001)"
  @@commands["eval"] = ":eval <rcode> - evaluate <rcode> in isolated Ruby sandbox (ACL >= 9001)"
  @@levelRequired = 9001
  match /raw (.+)/, method: :raw
  match /eval (.+)/, method: :reval

  def raw(m, cmd)
    unless aclcheck(m)
      m.reply "#{m.user.nick}: quit trynna hax nga"
      return
    end

    res = Util::Sandbox.exec_command(cmd)
    res[:output].each_line do |line|
      m.reply line.chomp
    end
  end

  def reval(m, code)
    unless aclcheck(m)
      m.reply "#{m.user.nick}: quit trynna hax nga"
      return
    end

    res = Util::Sandbox.eval_ruby(code)
    res[:output].each_line do |line|
      m.reply line.chomp
    end
  end
end

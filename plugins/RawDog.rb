require 'cinch'
require 'open-uri'
require_relative '../classes/Util.rb'
class RawDog
  include Cinch::Plugin
  include Hooks::ACLHook
  include Util::PluginHelper
  set :prefix, /^:/
  @clist = %w{raw raw.exec raw.eval}
  @@commands["raw"] = ":raw <cmd> - run <cmd> through terminal (requires ACL >= 9001)"
  @@commands["raw.exec"] = ":raw.exec <cmd> - run <cmd> through terminal (requires ACL >= 9001)"
  @@commands["raw.eval"] = ":raw.eval <rcode> - evaluate <rcode> as ruby code (requires ACL >= 9001)"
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
    m.reply "#{m.user.nick}: :raw <cmd> or :raw.exec <cmd> runs terminal commands; :raw.eval <code> evaluates Ruby."
  end


  def raw(m, cmd)
    response = ""
    if(!aclcheck(m)) 
      e = Util::Util.instance.getExcuse()
      response = "#{m.user.nick}: #{e} (yo access level waaay 2 low, playboiiii))"
    else 
      output = IO.popen(cmd, :err => [:child, :out]) do |io|
        io.read
      end
      if($?.success?)
        response = output
      else 
        exc = Util::Util.instance.getExcuse()
        response = "#{m.user.nick}: #{exc} (there was an error running your command...)\n"
        response << "err: #{output}"
      end
    end
    m.reply(response)
  end

  def reval(m, code) 
    response = ""
    if(!aclcheck(m)) 
      e = Util::Util.instance.getExcuse()
      response = "#{e} (YOU LACK THE PROPER ACCESS AND PROLLY R A SKID N E WAZE)"
    else 
      begin
        response = eval(code)
      rescue Exception => exc
        response = exc.to_s.gsub(/for \#.+$/i,"")
      end
    end
    m.reply(response);
  end
end

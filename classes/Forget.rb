require 'cinch'
require 'open-uri'
require_relative '../classes/Util.rb'
# Plugin (despite living in classes/): +:forget <plug>+ unregisters a loaded
# plugin from the running bot without deleting its file, so {DynPlug} or a
# hot reload can bring it back. ACL-gated; see Hooks::ACLHook for why the
# check is NickServ-account based rather than nick based.
class Forget
	include Cinch::Plugin
	include Hooks::ACLHook
	include Util::PluginHelper
	set :prefix, /^:/
	@@commands["forget"] = ":forget <plug> - 'forget' a plugin (disable <plug>)"
	@@levelRequired = 10
	match /forget ([a-zA-Z][a-zA-Z0-9]+)/;
	
	# @param m [Cinch::Message]
	# @param modname [String] plugin class name as loaded from plugins/
	# @return [void]
	def execute(m, modname) 
		aclcheck(m)
		if(!aclcheck(m)) 
			m.reply("#{m.user.nick}: your access level is not high enough for this command.")
			return
		end
		ibot = Util::BotFamily.instance.get(Util::Util.instance.hton("#{m.bot.config.server}:#{m.bot.config.port}")).bot
		plug = Kernel.const_get(modname)
		require "./plugins/#{modname}.rb"
		ibot.plugins.unregister_plugin(plug)
		m.reply("#{modname} forgotten successfully")
	end
end
		
	

# frozen_string_literal: true

require 'cinch'
require 'open-uri'
require_relative '../classes/Util.rb'

# In-chat dynamic loading, unloading, and hot-reloading of plugins and core files.
#
# @author [0] Core Team
class DynPlug
	include Cinch::Plugin
	include Hooks::ACLHook
	include Util::PluginHelper
	set :prefix, /^:/
	@clist = %w{plug.load plug.unload plug.reload plug.dynload plug.hotswap plug.coreload}
	@@commands["plug.load"] = ":plug.load <plugname> - load plugin source"
	@@commands["plug.unload"] = ":plug.unload <plugname> - unload plugin source"
	@@commands["plug.reload"] = ":plug.reload <plugname>|all - reload plugin source (or 'all' for full system hotswap)"
	@@commands["plug.dynload"] = ":plug.dynload <plugname> <url> - dynamically load a plugin from <url>"
	@@commands["plug.hotswap"] = ":plug.hotswap - syntax check and reload all core files and plugins"
	@@commands["plug.coreload"] = ":plug.coreload - syntax check and reload all core files and plugins"
	@@commands["dynload"] = ":dynload <plugname> <url> - dynamically load a plugin from <url> using <plugname> as plugin name"
	@@commands["reload"] = ":reload <plugname>|all - reload plugin source (or 'all' for full system hotswap)"
	@@commands["unload"] = ":unload <plugname> - unload plugin source"
	@@commands["load"] = ":load <plugname> - load plugin source"
	@@commands["coreload"] = ":coreload - syntax check and reload all core files and plugins"
	@@commands["hotswap"] = ":hotswap - syntax check and reload all core files and plugins"
	@@levelRequired = 10

	# Hierarchical matches
	match /plug\.dynload ([a-zA-Z][a-zA-Z0-9]+) (.+)/, method: :dynload
	match /plug\.reload ([a-zA-Z][a-zA-Z0-9]+)/, method: :reload
	match /plug\.unload ([a-zA-Z][a-zA-Z0-9]+)/, method: :unload
	match /plug\.load ([a-zA-Z][a-zA-Z0-9]+)/, method: :mload
	match /plug\.coreload/, method: :coreload
	match /plug\.hotswap/, method: :hotswap

	# Legacy aliases
	match /dynload ([a-zA-Z][a-zA-Z0-9]+) (.+)/, method: :dynload
	match /reload ([a-zA-Z][a-zA-Z0-9]+)/, method: :reload
	match /unload ([a-zA-Z][a-zA-Z0-9]+)/, method: :unload
	match /load ([a-zA-Z][a-zA-Z0-9]+)/, method: :mload
	match /coreload/, method: :coreload
	match /hotswap/, method: :hotswap
	
	
	def dynload(m, modname, url) 
		if(!aclcheck(m)) 
			m.reply("#{m.user.nick}: your access level is not high enough for this command.")
			return
		end
		begin
			if(File.exist?("./plugins/#{modname}.rb")) 
				m.reply("plugin with name #{modname} already exists")
				return false;
			end
			content = ""
			begin 
				open(url) do |f|
					content = f.read
					content.gsub!(%r{</?[^>]+?>}, '')
					open("./plugins/#{modname}.rb", "w") do |plugin|
						plugin.write content
					end
				end
			rescue Exception => error
				m.user.send("Error downloading #{modname}: #{error}")
			end
			load "./plugins/#{modname}.rb";
			ibot = Util::BotFamily.instance.get(Util::Util.instance.hton("#{m.bot.config.server}:#{m.bot.config.port}")).bot
			ibot.plugins.register_plugin(Object.const_get(modname))
			m.reply("#{modname} added successfully")
		rescue Exception => error
			m.user.send "Error loading #{modname}: #{error}"
			m.reply "Error loading, deleting downloaded module. Check privmsg for details"
			m.user.send "#{modname}.rb deleted" if File.unlink "./plugins/#{modname}.rb"
		end
	end

	def reload(m, modname) 
		if(!aclcheck(m)) 
			m.reply("#{m.user.nick}: your access level is not high enough for this command.")
			return
		end
		if modname.downcase == "all"
			hotswap(m)
			return
		end
		unload(m, modname)
		mload(m, modname)
	end
	def unload(m, modname) 
		if(!aclcheck(m)) 
			m.reply("#{m.user.nick}: your access level is not high enough for this command.")
			return
		end
		if(File.exist?("./plugins/#{modname}.rb")) 
				
			ibot = Util::BotFamily.instance.get(Util::Util.instance.hton("#{m.bot.config.server}:#{m.bot.config.port}")).bot
			i = ibot.plugins.find_index { |x| x.class == Kernel.const_get(modname) }
			if(i == nil) 
				m.reply("#{modname} not loaded currently")
			else 
				ibot.plugins.unregister_plugin(ibot.bot.plugins[i])
				m.reply("#{modname} unloaded successfully")
			end
		else 
			m.reply("#{modname} not found...")
		end
	end

	def mload(m, modname) 
		if(!aclcheck(m)) 
			m.reply("#{m.user.nick}: your access level is not high enough for this command.")
			return
		end
		if(File.exist?("./plugins/#{modname}.rb")) 	
			ibot = Util::BotFamily.instance.get(Util::Util.instance.hton("#{m.bot.config.server}:#{m.bot.config.port}")).bot
			i = ibot.plugins.find_index { |x| x.class == modname }
			if(i != nil) 
				m.reply("#{modname} already loaded; try :reload instead")
			else 
				begin
					load "./plugins/#{modname}.rb"
				rescue Exception => error
					m.reply "Error loading #{modname}. check privmsg for details"
					m.user.send "Error loading #{modname}: #{error}"
					return
				end
				ibot.plugins.register_plugin(Object.const_get(modname))
				m.reply("#{modname} loaded successfully")
			end	
		else 
			m.reply("#{modname} not found...")
		end
	end

    def hotswap(m)
        response = "#{m.user.nick}: "
        if(!aclcheck(m)) 
            response << "your access level is not high enough for this command."
        else
            success, msg = Util::HotReloader.instance.reload_all("IRC command by #{m.user.nick}")
            response << msg
        end
        m.reply response
    end

    def coreload(m)
        hotswap(m)
    end
            




end

		
	

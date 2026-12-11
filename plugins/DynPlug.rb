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
	
	
	# ACL-gated: fetches plugin source from a URL and loads it live. This is remote code execution by design -- the ACL check is the only gate, keep its level high.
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

	# ACL-gated: reloads one plugin file (or all, via hotswap) on the running bot.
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
	# ACL-gated: unregisters a plugin without deleting its file.
	def unload(m, modname) 
		if(!aclcheck(m)) 
			m.reply("#{m.user.nick}: your access level is not high enough for this command.")
			return
		end
		targets = m.bot.plugins.to_a.select { |p| p.class.name.casecmp?(modname) }
		if targets.empty?
			m.reply("#{modname} not loaded currently")
		else 
			targets.each { |p| m.bot.plugins.unregister_plugin(p) }
			m.reply("#{modname} unloaded successfully (#{targets.size} instance(s) removed)")
		end
	end

	# ACL-gated: loads a plugin from plugins/ by class name.
	def mload(m, modname) 
		if(!aclcheck(m)) 
			m.reply("#{m.user.nick}: your access level is not high enough for this command.")
			return
		end
		plugin_file = "./plugins/#{modname}.rb"
		unless File.exist?(plugin_file)
			m.reply("#{modname} not found...")
			return
		end

		# Unregister any existing instances first to prevent duplicates
		m.bot.plugins.to_a.select { |p| p.class.name.casecmp?(modname) }.each do |p|
			m.bot.plugins.unregister_plugin(p) rescue nil
		end

		# Clear class matchers and listeners before re-evaluating
		if Object.const_defined?(modname)
			klass = Object.const_get(modname)
			klass.matchers.clear if klass.respond_to?(:matchers)
			klass.listeners.clear if klass.respond_to?(:listeners)
		end

		begin
			load plugin_file
		rescue Exception => error
			m.reply "Error loading #{modname}. check privmsg for details"
			m.user.send "Error loading #{modname}: #{error}"
			return
		end

		klass = Object.const_get(modname) rescue nil
		if klass
			m.bot.plugins.register_plugin(klass)
			m.reply("#{modname} loaded successfully")
		else
			m.reply("Could not resolve class constant #{modname}")
		end
	end

    # ACL-gated: full syntax-checked reload of core files and plugins (Util::HotReloader); aborts untouched on any syntax error.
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

    # Alias path to the same full reload as {#hotswap}.
    def coreload(m)
        hotswap(m)
    end
            




end

		
	

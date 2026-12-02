# frozen_string_literal: true

require 'cinch'
require_relative '../classes/Util.rb'

# Procedural excuse generation, celebration phrases, and project links.
#
# @author [0] Core Team
class Circumstantial
	include Cinch::Plugin
	include Util::PluginHelper
	@clist = %w{excuse excuse.add success success.add bot.github}
	@@commands["excuse"] = ":excuse - get a random excuse (expands dynamic variables like {nick}, {someone}, {channel}, {err}, {pct})"
	@@commands["excuse.add"] = ":excuse.add <excuse> - add an excuse. vars: {nick}/{user}, {someone}/{randuser}, {channel}, {bot}, {server}, {time}, {date}, {day}, {rand}, {pct}, {hex}, {err}, {cmd}"
	@@commands["success"] = ":success - get a random success message (expands dynamic variables)"
	@@commands["success.add"] = ":success.add <msg> - add a success message. vars: {nick}/{user}, {someone}/{randuser}, {channel}, {bot}, {server}, {time}, {date}, {day}, {rand}, {pct}, {hex}, {err}, {cmd}"
	@@commands["bot.github"] = ":bot.github - get github url for [0]"
	@@commands["add-excuse"] = ":add-excuse <excuse> - procrastinate more, bot!"
	@@commands["add-success"] = ":add-success <msg> - add a success message. be a community!"
	@@commands["github"] = ":github - get github url for [0]"
	set :prefix, /^:/

	# Hierarchical matches
	match /excuse$/, method: :excuse
	match /excuse\.add (.+)/, method: :excuse_add
	match /success$/, method: :success
	match /success\.add (.+)/, method: :success_add
	match /bot\.github$/, method: :github

	# Legacy aliases
	match /add-excuse (.+)/, method: :excuse_add
	match /add-success (.+)/, method: :success_add
	match /github$/, method: :github

	# Returns GitHub repository URL.
	#
	# @param m [Cinch::Message] The incoming IRC message
	# @return [void]
	def github (m)
		m.reply "http://github.com/oz-codes/extendobot/tree/tcpbot"
	end

	# Returns a random procedural excuse.
	#
	# @param m [Cinch::Message] The incoming IRC message
	# @return [void]
	def excuse (m)
                e = Util::Util.instance.getExcuse(m)
		m.reply("#{m.user.nick}: #{e}")
	end

	# Returns a random procedural success phrase.
	#
	# @param m [Cinch::Message] The incoming IRC message
	# @return [void]
	def success (m)
                e = Util::Util.instance.getSuccess(m)
		m.reply("#{m.user.nick}: #{e}")
	end

	# Adds a new excuse to the database.
	#
	# @param m [Cinch::Message] The incoming IRC message
	# @param exc [String] Excuse text
	# @return [void]
	def excuse_add (m, exc)
		res = Util::Util.instance.addExcuse(exc)
		puts "add excuse res #{res}"
		if(res > 0) 
			puts "SUCKESS"
			success(m)
		else
			puts "failers"
			excuse(m)
		end
	end

	# Adds a new success celebration phrase to the database.
	#
	# @param m [Cinch::Message] The incoming IRC message
	# @param suc [String] Success text
	# @return [void]
	def success_add (m, suc)
		res = Util::Util.instance.addSuccess(suc)
		puts "add success res #{res}"
		if(res > 0)
			puts "SUCCESS!"
			success(m)
		else
			puts "FAILER!!"
			excuse(m)
		end
	end	
end
		
	

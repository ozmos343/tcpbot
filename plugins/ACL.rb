# frozen_string_literal: true

require 'cinch'
require 'open-uri'
require_relative '../classes/Util.rb'

# Manages Access Control List (ACL) permissions tied to NickServ accounts.
#
# Prevents nickname spoofing by verifying account authentication before
# granting permission levels (0-9001).
#
# @author [0] Core Team
class ACL
	include Cinch::Plugin
	include Hooks::ACLHook
	include Util::PluginHelper
	include Util::ACLHelper
	set :prefix, /^:/
	@clist = %w{acl acl.ls acl.get acl.add acl.rm acl.mod}
	@@commands["acl"] = ":acl - list all ACL settings"
	@@commands["acl.ls"] = ":acl.ls - list all ACL settings"
	@@commands["acl.get"] = ":acl.get <user> - get ACL level for <user>"
	@@commands["acl.add"] = ":acl.add <user> <level> - add <user> with ACL <level>"
	@@commands["acl.rm"] = ":acl.rm <user> - revoke <user>'s ACL"
	@@commands["acl.mod"] = ":acl.mod <user> <level> - set <user>'s ACL to <level>"

	@@levelRequired = 100

	# Hierarchical syntax: :acl[.sub]
	match /acl$/, method: :aclls
	match /acl\.ls$/, method: :aclls
	match /acl\.list$/, method: :aclls
	match /acl\.get (.+)/, method: :aclget
	match /acl\.add (.+) (\d+)/, method: :acladd
	match /acl\.rm (.+)/, method: :aclrm
	match /acl\.del (.+)/, method: :aclrm
	match /acl\.mod (.+) (\d+)/, method: :aclmod
	match /acl\.set (.+) (\d+)/, method: :aclmod

	# Legacy backward-compatible aliases
	match /acl-get (.+)/, method: :aclget
	match /acl-ls$/, method: :aclls
	match /acl-add (.+) (\d+)/, method: :acladd
	match /acl-rm (.+)/, method: :aclrm
	match /acl-mod (.+) (\d+)/, method: :aclmod
	
	# Retrieves ACL permission level for specified user.
	#
	# @param m [Cinch::Message] The incoming IRC message
	# @param username [String] Target user nick or NickServ account
	# @return [void]
	def aclget(m, username) 
		aclcheck(m)
		if(!aclcheck(m)) 
			m.reply("#{m.user.nick}: your access level is not high enough for this command.")
			return
		end
		get_acl(m,username)
	end

	# Lists all ACL entries registered for the current server.
	#
	# @param m [Cinch::Message] The incoming IRC message
	# @return [void]
	def aclls(m) 
		list_acl(m)
	end

	# Adds a new user to the ACL registry.
	#
	# @param m [Cinch::Message] The incoming IRC message
	# @param username [String] Target user nick or NickServ account
	# @param level [String, Integer] Permission level to assign
	# @return [void]
	def acladd(m, username, level) 
		aclcheck(m)
		if(!aclcheck(m)) 
			m.reply("#{m.user.nick}: your access level is not high enough for this command.")
			return
		end
		add_acl(m,username,level)
	end

	# Revokes ACL permissions for the specified user.
	#
	# @param m [Cinch::Message] The incoming IRC message
	# @param username [String] Target user nick or NickServ account
	# @return [void]
	def aclrm(m, username) 
		aclcheck(m)
		if(!aclcheck(m)) 
			m.reply("#{m.user.nick}: your access level is not high enough for this command.")
			return
		end
		rm_acl(m,username)
	end

	# Modifies the ACL permission level for an existing user.
	#
	# @param m [Cinch::Message] The incoming IRC message
	# @param username [String] Target user nick or NickServ account
	# @param level [String, Integer] New permission level to set
	# @return [void]
	def aclmod(m, username, level) 
		aclcheck(m)
		if(!aclcheck(m)) 
			m.reply("#{m.user.nick}: your access level is not high enough for this command.")
			return
		end
		set_acl(m,username,level)
	end
end

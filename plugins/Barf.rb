# frozen_string_literal: true

require 'cinch'
require_relative '../classes/Util.rb'

# Playful IRC reaction tool.
#
# @author [0] Core Team
class Barf
	include Cinch::Plugin
	include Util::PluginHelper
	set :prefix, /^:/
	@clist = ["barf"]
	@@commands["barf"] = ":barf <user>: barfs on <user>"
	match /barf( .+)?/, method: :barf;
	
	# Performs a humorous barfing action reaction directed at user.
	#
	# @param m [Cinch::Message] The incoming IRC message
	# @param user [String, nil] Target nickname
	# @return [void]
	def barf(m, user = nil)
		target = ""
		case user
			when nil
				target = m.user
			else
				target = user.strip
		end
		m.action_reply "barfs on #{target}" 
	end
end

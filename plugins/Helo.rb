# frozen_string_literal: true

require 'cinch'
require_relative '../classes/Util.rb'

# Simple greeting and connectivity test plugin.
#
# @author [0] Core Team
class Helo
	include Cinch::Plugin
	include Util::PluginHelper
	set :prefix, /^:/
	@clist = %w{helo}
	@@commands["helo"] = ":helo - say helo"
	match /helo/;
	
	# Greets the sender.
	#
	# @param m [Cinch::Message] The incoming IRC message
	# @return [void]
	def execute(m)
		m.reply "helo #{m.user.name}" 
	end
end
		
	

# frozen_string_literal: true

require 'cinch'
require_relative '../classes/Util.rb'

# In-channel user karma voting and tallying.
#
# Tracks user++ and user-- interactions and tallies total scores.
#
# @author [0] Core Team
class Voteage
	include Util::PluginHelper
	include Cinch::Plugin
	@clist = %w{-- ++ score}
	set :prefix, /^:/
	@@commands["++"] = "(user)++ - upvote user"
	@@commands["--"] = "(user)-- - downvote user"
	@@commands["score"] = ":score <user> - get user score"
	match(/score (.+)/, method: :score)

	listen_to :channel

	# Listens for karma upvote and downvote suffixes in messages.
	#
	# @param m [Cinch::Message] The incoming IRC message
	# @return [void]
	def listen(m)
		if(match = /(.+)(\+\+|--)/.match(m.message))
			db = Util::Util.instance.getCollection("extendobot","votes")
			val = 0
			case match[2]
			when "++"
				val = 1
			when "--"
				val = -1
			end
			user = match[1]
			users = m.channel.users.to_a
			modeList = users.detect { |usr| usr[0].nick == user } 
			if(modeList.nil?) 
				return
			end
			db.insert_one({
				"user" => user,
				"server" => Util::Util.instance.hton("#{m.bot.config.server}:#{m.bot.config.port}"),
				"voter" => m.user.nick,
				"value" => val
			})
		end
	end

	# Retrieves aggregated karma score for specified user.
	#
	# @param m [Cinch::Message] The incoming IRC message
	# @param user [String] Nickname to query
	# @return [void]
	def score(m, user)
		user.strip!
		server = Util::Util.instance.hton("#{m.bot.config.server}:#{m.bot.config.port}")
		row = Util::Util.instance.db.get_first_row(
			"SELECT COALESCE(SUM(value), 0) AS total FROM votes WHERE user = ? AND server = ?",
			user, server
		)
		score = row ? row['total'].to_i : 0
		m.reply "#{user} total score: #{score}"
	end
end



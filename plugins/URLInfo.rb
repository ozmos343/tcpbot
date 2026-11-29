# frozen_string_literal: true

require 'open-uri'
require 'cinch'
require 'nokogiri'

# Automatically scrapes and displays web page titles for links posted in chat.
#
# @author [0] Core Team
class URLInfo
	include Cinch::Plugin
	listen_to :channel
	
	# Scrapes titles from links posted in channel.
	#
	# @param m [Cinch::Message] The incoming IRC message
	# @return [void]
	def listen(m)
		urls = URI.extract(m.message, ["http", "https"])
		urls.map { |url|
			page = Nokogiri::HTML(open(url,{ssl_verify_mode: OpenSSL::SSL::VERIFY_NONE}))
			m.reply("Title: " << page.css("title").text << " (via #{url})")
		}
	end
end

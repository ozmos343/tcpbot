# encoding: utf-8
require 'cinch'
require 'fmylife'
require_relative '../classes/Util.rb'

# Fetches stories from the FMyLife feed.
#
# @author [0] Core Team
class FuckMyLife
        include Cinch::Plugin
	include Util::PluginHelper
        set :prefix, /^:/
	#@clist = %w{fml}
        #@@commands["fml"] = ":fml - fuck everyone's life"
        extend Hooks::ACLHook
        #match /fml$/, method: :fml

        # Fetches and returns an FML story.
        #
        # @param m [Cinch::Message] The incoming IRC message
        # @return [void]
        def fml (m)
	end
end

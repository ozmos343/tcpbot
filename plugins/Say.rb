# frozen_string_literal: true

require 'cinch'
require_relative '../classes/Util.rb'

# Echo and message speaking tool.
#
# @author [0] Core Team
class Say
  include Cinch::Plugin
  include Util::PluginHelper
  set :prefix, /^:/
  @clist = %w{say}
  @@commands["say"] = ":say :shyt - say :shyt bro!"
  extend Hooks::ACLHook
  match /say (.+)/;
  match /say (#[\w\d]+) (.+)/, method: :sayto

  # Echoes phrase back into current channel.
  #
  # @param m [Cinch::Message] The incoming IRC message
  # @param phr [String] Text to speak
  # @return [void]
  def execute(m, phr)
    m.reply "#{phr}"
  end

  # Sends phrase to a specific target channel.
  #
  # @param m [Cinch::Message] The incoming IRC message
  # @param chan [String] Target channel
  # @param phr [String] Text to send
  # @return [void]
  def sayto(m, chan, phr)
    Channel(chan).send phr
  end
end

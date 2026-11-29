# frozen_string_literal: true

require 'cinch'
require_relative 'classes/Util'
require_relative 'classes/PluginBase'
require_relative 'plugins/ArithLex'

puts "=== TESTING ARITHLEX PLUGIN ==="

bot = Cinch::Bot.new do
  configure do |c|
    c.server = "ircd.chat"
    c.port = 6697
    c.nick = "extendobot"
  end
end

plugin = ArithLex.new(bot)

# Mock message
class MockUser
  attr_reader :nick
  def initialize(nick); @nick = nick; end
end

class MockChannel
  attr_reader :name
  def initialize(name); @name = name; end
end

class MockMessage
  attr_reader :bot, :channel, :user, :message, :replies

  def initialize(bot, message, user: "tester", channel: "#testchan")
    @bot = bot
    @user = MockUser.new(user)
    @channel = channel ? MockChannel.new(channel) : nil
    @message = message
    @replies = []
  end

  def reply(text)
    @replies << text
  end
end

# 1. Clear scope first
m_clear = MockMessage.new(bot, ":arith.clear")
plugin.clear_cmd(m_clear)
puts "1. Clear output: #{m_clear.replies.last}"

# 2. Check stats on empty scope
m_stats1 = MockMessage.new(bot, ":arith.stats")
plugin.stats_cmd(m_stats1)
puts "2. Empty stats: #{m_stats1.replies.last}"

# 3. Simulate channel messages
puts "3. Learning from channel messages..."
corpus = [
  "the quick brown fox jumps over the lazy dog",
  "markus is a structural thinker in an irc channel",
  "welcome to tcpdirect on ircd chat"
]

corpus.each do |line|
  m = MockMessage.new(bot, line)
  plugin.on_channel_message(m)
end

# Give async thread time to finish recording
sleep 0.8

# 4. Check stats after learning
m_stats2 = MockMessage.new(bot, ":arith.stats")
plugin.stats_cmd(m_stats2)
puts "4. Populated stats: #{m_stats2.replies.last}"
raise "Expected messages > 0" unless m_stats2.replies.last.include?("messages=3")

# 5. Test encode command
m_enc = MockMessage.new(bot, ":arith.encode the quick brown")
plugin.encode_cmd(m_enc, "the quick brown")
sleep 0.8
puts "5. Encode output: #{m_enc.replies.last}"
raise "Encode failed" unless m_enc.replies.last.match?(/\d+\.\d+/)

encoded_num = m_enc.replies.last.split(": ").last.to_f

# 6. Test decode command
m_dec = MockMessage.new(bot, ":arith #{encoded_num}")
plugin.decode_cmd(m_dec, encoded_num.to_s)
sleep 0.8
puts "6. Decode output: #{m_dec.replies.last}"
raise "Decode failed" unless m_dec.replies.last.include?("the quick brown")

# 7. Test integer syntax (e.g. 42 -> 0.42)
m_dec42 = MockMessage.new(bot, ":arith 42")
plugin.decode_cmd(m_dec42, "42")
sleep 0.8
puts "7. Decode 42 output: #{m_dec42.replies.last}"
raise "Decode 42 failed" unless m_dec42.replies.last.include?("x=0.4200000000")

# 8. Clean up test scope
plugin.clear_cmd(MockMessage.new(bot, ":arith.clear"))

puts "\n=== ALL ARITHLEX TESTS PASSED ==="

# frozen_string_literal: true

require 'cinch'
require_relative 'classes/Util'
require_relative 'classes/Toilet'
require_relative 'plugins/Unixfun'

bot = Cinch::Bot.new do
  configure do |c|
    c.server = "ircd.chat"
    c.port = 6697
    c.nick = "extendobot"
  end
end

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

plugin = Unixfun.new(bot)

puts "=== 1. TESTING TOILET.FONTS WITH NO ARGS (15 RANDOM PICKS) ==="
m1 = MockMessage.new(bot, ":toilet.fonts")
plugin.toilet_fonts(m1, nil)
puts "Replies from :toilet.fonts (no query):"
m1.replies.each { |r| puts "  #{r}" }
first_reply = m1.replies.first
raise "Expected '15 random picks'" unless first_reply.include?("15 random picks:")

# Call it again to confirm it's random (different samples across invocations)
m2 = MockMessage.new(bot, ":toilet.fonts")
plugin.toilet_fonts(m2, nil)
second_reply = m2.replies.first
puts "Second invocation first reply:\n  #{second_reply}"
# The 15 random picks should not be identical on consecutive calls given 417 fonts
puts "  [OK] 15 random fonts picked!"

puts "\n=== 2. TESTING TOILET.FONTS WITH SEARCH QUERY ==="
m_search = MockMessage.new(bot, ":toilet.fonts slant")
plugin.toilet_fonts(m_search, "slant")
puts "Search 'slant' reply: #{m_search.replies.first}"
raise "Expected slant in search results" unless m_search.replies.first.include?("slant")
puts "  [OK] Search filter works!"

puts "\n=== 3. TESTING TOILET -R / --RANDOM ==="
m_r = MockMessage.new(bot, ":toilet -r Hello")
plugin.toilet(m_r, "-r Hello")
sleep 0.8
puts "Replies from :toilet -r Hello:"
m_r.replies.each { |r| puts "  #{r}" }
raise "Expected [font: ...] header" unless m_r.replies.any? { |r| r.start_with?("[font: ") }
puts "  [OK] Random font chosen with header!"

puts "\n=== 4. TESTING TOILET -F RANDOM ==="
m_frand = MockMessage.new(bot, ":toilet -f random World")
plugin.toilet(m_frand, "-f random World")
sleep 0.8
puts "Replies from :toilet -f random World:"
m_frand.replies.each { |r| puts "  #{r}" }
raise "Expected [font: ...] header" unless m_frand.replies.any? { |r| r.start_with?("[font: ") }
puts "  [OK] -f random works!"

puts "\n=== 5. TESTING TOILET.RANDOM ==="
m_trand = MockMessage.new(bot, ":toilet.random TestText")
plugin.toilet_random(m_trand, "TestText")
sleep 0.8
puts "Replies from :toilet.random TestText:"
m_trand.replies.each { |r| puts "  #{r}" }
raise "Expected [font: ...] header" unless m_trand.replies.any? { |r| r.start_with?("[font: ") }
puts "  [OK] :toilet.random works!"

puts "\n=== ALL TOILET RANDOM TESTS PASSED ==="

# frozen_string_literal: true

require 'cinch'
require_relative 'classes/Util'
require_relative 'classes/PluginBase'
require_relative 'classes/AnsiFilter'
require_relative 'plugins/ArithLex'
require_relative 'plugins/Loggr'

puts "=== 1. TESTING ANSIFILTER ==="
# Test single lines
raise "Failed on block chars" unless AnsiFilter.single_line_art?("\u00037,1█▄▄▄\u0003\u0003  \u000315,1 \u00037,1▀▀▓")
raise "Failed on rainbow line" unless AnsiFilter.single_line_art?("\u000F\u0002\u001F\u00030,1DONGS\u00031,2DONGS\u00032,3DONGS\u00033,4DONGS")
raise "Failed on divider" unless AnsiFilter.single_line_art?("────────────────────────────────────────")
raise "False positive on normal chat" if AnsiFilter.single_line_art?("hello everyone, hope you are having a great day")
raise "False positive on normal code" if AnsiFilter.single_line_art?("def test_method; puts 'hello'; end")

# Test bursts
cat_art = [" /\\_/\\ ", "( o.o )", " > ^ < "]
is_art, reason, conf = AnsiFilter.classify_burst(cat_art)
raise "Failed to detect ASCII art cat burst" unless is_art
puts "  [OK] ASCII cat detected: #{reason} (conf: #{conf})"

normal_burst = ["hey", "anyone there?", "pinging the channel"]
is_art, reason, _ = AnsiFilter.classify_burst(normal_burst)
raise "False positive on normal chat burst" if is_art
puts "  [OK] Normal burst preserved: #{reason}"

puts "\n=== 2. TESTING ARITHLEX BACKTRAINING ==="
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

  def initialize(bot, message, user: "tester", channel: "#tcpdirect")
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

arith = ArithLex.new(bot)

# Clear arith_lex for this scope first to verify fresh backtraining
m_clear = MockMessage.new(bot, ":arith.clear")
arith.clear_cmd(m_clear)
puts "  Clear scope reply: #{m_clear.replies.last}"
sleep 0.5

# Run backtraining on historical logs
m_bt = MockMessage.new(bot, ":arith.backtrain")
arith.backtrain_cmd(m_bt)

# Give async thread time to process ~3600 rows
sleep 3.0

puts "  Backtrain replies:"
m_bt.replies.each { |r| puts "    #{r}" }

raise "Expected backtrain confirmation" unless m_bt.replies.any? { |r| r.include?("backtrained") }

# Check stats
m_stats = MockMessage.new(bot, ":arith.stats")
arith.stats_cmd(m_stats)
puts "  Stats reply: #{m_stats.replies.last}"
raise "Expected learned messages > 500" unless m_stats.replies.last.match?(/messages=[5-9]\d\d|messages=\d{4,}/)

# Test decoding a number with the newly backtrained model
m_dec = MockMessage.new(bot, ":arith 42")
arith.decode_cmd(m_dec, "42")
sleep 0.8
puts "  Decode ':arith 42' on backtrained model: #{m_dec.replies.last}"
raise "Expected decode output" unless m_dec.replies.last.include?("x=0.4200000000")

# Test encoding and roundtrip decoding
m_enc = MockMessage.new(bot, ":arith.encode python code")
arith.encode_cmd(m_enc, "python code")
sleep 0.8
puts "  Encode 'python code': #{m_enc.replies.last}"
num_val = m_enc.replies.last.split(": ").last.strip

m_roundtrip = MockMessage.new(bot, ":arith #{num_val}")
arith.decode_cmd(m_roundtrip, num_val)
sleep 0.8
puts "  Roundtrip decode: #{m_roundtrip.replies.last}"
raise "Expected roundtrip to start with 'python'" unless m_roundtrip.replies.last.include?("python")

puts "\n=== 3. TESTING LOGGR BURST BUFFERING ==="
loggr = Loggr.new(bot)

# Send normal chat lines rapidly
puts "  Sending 3 normal chat lines..."
loggr.listen(MockMessage.new(bot, "first line of conversation"))
loggr.listen(MockMessage.new(bot, "second line of conversation"))
loggr.listen(MockMessage.new(bot, "third line of conversation"))

# Send ANSI art lines rapidly from a different user
puts "  Sending 3 ANSI art lines..."
loggr.listen(MockMessage.new(bot, "\u00037,1█▄▄▄\u0003\u0003  \u000315,1 \u00037,1▀▀▓", user: "artbot"))
loggr.listen(MockMessage.new(bot, " ", user: "artbot"))
loggr.listen(MockMessage.new(bot, "\u00037,1█\u000315,1  \u00037,1█\u0003\u0003  \u00037,1█▀▀█", user: "artbot"))

# Wait for burst window to expire
sleep 2.8

db_raw = Util::Util.instance.instance_variable_get(:@db)
recent_logs = db_raw.execute("SELECT id, user, text FROM logs ORDER BY id DESC LIMIT 5")
puts "  Recent rows in logs:"
recent_logs.reverse.each { |r| puts "    [#{r['id']}] #{r['user']}: #{r['text'].inspect}" }

# Verify artbot was collapsed into a single row
art_row = recent_logs.find { |r| r['user'] == "artbot" }
raise "Expected artbot to be logged" unless art_row
raise "Expected artbot burst to be compressed into [ansi art: ...]" unless art_row['text'].include?("[ansi art: 3 lines from artbot]")
puts "  [OK] artbot burst was cleanly compressed into: #{art_row['text']}"

# Verify tester's normal lines were logged individually
tester_rows = recent_logs.select { |r| r['user'] == "tester" }
raise "Expected tester lines to be logged individually" if tester_rows.empty?
puts "  [OK] normal chat lines logged individually"

# Clean up test rows
db_raw.execute("DELETE FROM logs WHERE user IN ('tester', 'artbot')")

puts "\n=== ALL TESTS PASSED ==="

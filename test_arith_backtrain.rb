# frozen_string_literal: true

require 'cinch'
require_relative 'classes/Util'
require_relative 'classes/PluginBase'
require_relative 'classes/AnsiFilter'
require_relative 'plugins/ArithLex'
require_relative 'plugins/Loggr'

puts "=== 1. TESTING ANSIFILTER ==="
raise "Failed on block chars" unless AnsiFilter.single_line_art?("\u00037,1█▄▄▄\u0003\u0003  \u000315,1 \u00037,1▀▀▓")
raise "Failed on rainbow line" unless AnsiFilter.single_line_art?("\u000F\u0002\u001F\u00030,1DONGS\u00031,2DONGS\u00032,3DONGS\u00033,4DONGS")
raise "Failed on divider" unless AnsiFilter.single_line_art?("────────────────────────────────────────")
raise "False positive on normal chat" if AnsiFilter.single_line_art?("hello everyone, hope you are having a great day")

cat_art = [" /\\_/\\ ", "( o.o )", " > ^ < "]
is_art, reason, conf = AnsiFilter.classify_burst(cat_art)
raise "Failed to detect ASCII art cat burst" unless is_art
puts "  [OK] ASCII cat detected: #{reason} (conf: #{conf})"

puts "\n=== 2. TESTING RELOAD MATCHER DEDUPLICATION ==="
initial_matchers = ArithLex.matchers.length
puts "  Initial ArithLex matchers: #{initial_matchers}"
5.times { load File.expand_path("plugins/ArithLex.rb", __dir__) }
puts "  Matchers after 5 reloads: #{ArithLex.matchers.length}"
raise "Duplicate matchers detected on reload!" unless ArithLex.matchers.length == initial_matchers
puts "  [OK] Zero matcher duplication on reload!"

puts "\n=== 3. TESTING MARKOVIAN $PUSH SQLITE FIX ==="
db_mkv = Util::Util.instance.getCollection("markov", "ngrams")
db_mkv.update_one({:head => "eyup"}, {:'$push' => {:tails => {:'$each' => ["i", "need"]}}}, {upsert: true})
mkv_row = Util::Util.instance.instance_variable_get(:@db).get_first_row("SELECT * FROM markov_ngrams WHERE head = ?", "eyup")
puts "  Markov row for 'eyup': #{mkv_row.inspect}"
raise "Expected markov tails to include 'need'" unless mkv_row['tails'].include?("need")
puts "  [OK] Markovian $push works without SQLite syntax error!"

puts "\n=== 4. TESTING ARITHLEX BACKTRAINING (LOCAL & GLOBAL) ==="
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

# Clear arith_lex for channel and global scope first
arith.clear_cmd(MockMessage.new(bot, ":arith.clear"))
arith.clear_global_cmd(MockMessage.new(bot, ":arith.global.clear"))
sleep 0.5

# Run backtraining in #tcpdirect
m_bt = MockMessage.new(bot, ":arith.backtrain")
arith.backtrain_cmd(m_bt)
sleep 3.0

puts "  Backtrain reply: #{m_bt.replies.last}"
raise "Expected backtrain confirmation" unless m_bt.replies.any? { |r| r.include?("backtrained") }

# Check stats in channel
m_stats_chan = MockMessage.new(bot, ":arith.stats", channel: "#tcpdirect")
arith.stats_cmd(m_stats_chan)
puts "  Channel stats: #{m_stats_chan.replies.last}"
raise "Expected channel stats to mention global" unless m_stats_chan.replies.last.include?("global:")

# Check stats in PRIVMSG (channel = nil)
m_stats_pm = MockMessage.new(bot, ":arith.stats", channel: nil)
arith.stats_cmd(m_stats_pm)
puts "  PM stats (should target global): #{m_stats_pm.replies.last}"
raise "Expected PM stats to be global scope" unless m_stats_pm.replies.last.include?("scope=ircd.chat:6697:global")
raise "Expected global messages > 0 in PM" unless m_stats_pm.replies.last.match?(/messages=[1-9]\d*/)

# Decode in PRIVMSG (should decode seamlessly via global model!)
m_dec_pm = MockMessage.new(bot, ":arith 42", channel: nil)
arith.decode_cmd(m_dec_pm, "42")
sleep 0.8
puts "  PM decode ':arith 42': #{m_dec_pm.replies.last}"
raise "Expected global decode in PM" unless m_dec_pm.replies.last.include?("x=0.4200000000")

# Decode in an UNTRAINED channel (should fall back to global model seamlessly!)
m_dec_fallback = MockMessage.new(bot, ":arith 42", channel: "#emptychan")
arith.decode_cmd(m_dec_fallback, "42")
sleep 0.8
puts "  Fallback decode in empty channel: #{m_dec_fallback.replies.last}"
raise "Expected fallback decode" unless m_dec_fallback.replies.last.include?("[global]")

# Test explicit global command
m_dec_glob = MockMessage.new(bot, ":arith.global 42", channel: "#tcpdirect")
arith.decode_global_cmd(m_dec_glob, "42")
sleep 0.8
puts "  Explicit global decode: #{m_dec_glob.replies.last}"
raise "Expected explicit global decode" unless m_dec_glob.replies.last.include?("[global]")

puts "\n=== 5. TESTING LOGGR BURST BUFFERING ==="
loggr = Loggr.new(bot)
loggr.listen(MockMessage.new(bot, "testing normal message one"))
loggr.listen(MockMessage.new(bot, "testing normal message two"))
loggr.listen(MockMessage.new(bot, "\u00037,1█▄▄▄\u0003\u0003  \u000315,1 \u00037,1▀▀▓", user: "artbot"))
loggr.listen(MockMessage.new(bot, "\u00037,1█\u000315,1  \u00037,1█\u0003\u0003  \u00037,1█▀▀█", user: "artbot"))
sleep 2.8

db_raw = Util::Util.instance.instance_variable_get(:@db)
recent_logs = db_raw.execute("SELECT id, user, text FROM logs ORDER BY id DESC LIMIT 5")
art_row = recent_logs.find { |r| r['user'] == "artbot" }
raise "Expected artbot burst to be compressed" unless art_row && art_row['text'].include?("[ansi art: 2 lines from artbot]")
puts "  [OK] artbot burst compressed cleanly: #{art_row['text']}"

# Clean up test rows
db_raw.execute("DELETE FROM logs WHERE user IN ('tester', 'artbot')")

puts "\n=== ALL TESTS PASSED SUCCESSFULLY ==="

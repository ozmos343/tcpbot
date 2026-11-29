# frozen_string_literal: true

require 'cinch'
require 'open-uri'
require_relative '../classes/Util.rb'

# In-channel sed-style regex text substitution and message search across channel logs.
#
# Supports:
# - `s/<search>/<replace>/[g]` syntax to correct typos in recent channel messages.
# - `m/<search>/[flags]` and `q/<search>/[flags]` syntax to search channel history:
#   - `m/<search>/` - returns single most recent matching message
#   - `m/<search>/g` - searches all channel history; displays up to 4 inline or uploads full results to pastebin
#   - `m/<search>/i` - case-insensitive search
#   - `m/<search>/gi` - global and case-insensitive search
#
# @author [0] Core Team
class Regices
  include Cinch::Plugin
  include Hooks::ACLHook
  include Util::PluginHelper
  include Util::PasteMaker

  set :prefix, /^s/
  @clist = %w{s/// m// q//}
  @@commands["s///"] = "s/<search>/<replacement>/[g] - replace <search> with <replacement> from recent messages (g is global)"
  @@commands["m//"]  = "m/<search>/[flags] - search logs (flags: g = search all history & return all matches; i = case-insensitive)"
  @@commands["q//"]  = "q/<search>/[flags] - alias for m//"

  match /\/(.+?)\/(.+?)(?:\/(g)?)?$/, method: :replace
  match /\/(.+)\/([a-zA-Z]*)$/, method: :search, prefix: /^[mq]/

  # Replaces occurrences of search pattern with replacement in recent channel log.
  #
  # @param m [Cinch::Message] The incoming IRC message
  # @param search [String] Search pattern
  # @param replace [String] Replacement string
  # @param global [String, nil] If "g", replaces all occurrences
  # @return [void]
  def replace(m, search, replace, global = nil)
    db = Util::Util.instance.getCollection("extendobot", "logs")
    server_key = Util::Util.instance.hton("#{m.bot.config.server}:#{m.bot.config.port}") rescue (m.bot.config.server || "default")
    chan_name = m.channel ? m.channel.name : nil

    filter = {
      "server" => server_key,
      "text"   => /#{search}/
    }
    filter["channel"] = chan_name if chan_name

    res = db.find(filter).limit(30).sort({ "time" => -1 })
    debug "rcvd regex: s/#{search}/#{replace}"

    if res.count > 0
      row = res.to_a.detect do |x|
        t = x['text'] || x[:text]
        t && !t.match(/^s\//)
      end

      if row.nil?
        m.reply("could not find any messages matching /#{search}/")
        return
      end

      user = row['user'] || row[:user]
      prefix = user_prefix(m, user)
      out = String.new
      out << "What #{user} %s to say was:\n" % [Format(:italic, :bold, "meant")]
      out << "<#{prefix}#{user}> "
      method = (global != nil) ? :gsub : :sub
      text_val = row['text'] || row[:text] || ""
      out << text_val.send(method, /#{search}/, replace)
      m.reply(out)
    else
      m.reply("could not find any messages matching /#{search}/")
    end
  end

  # Searches logged channel messages using regex or substring match.
  #
  # Without the `g` flag, returns the single most recent matching message.
  # With the `g` flag, searches the entire history:
  # - If 1-4 matches, prints all matches directly in channel with timestamps.
  # - If >4 matches, prints the 3 most recent and uploads the full list to pastebin.
  #
  # @param m [Cinch::Message] The incoming IRC message
  # @param search [String] Search query pattern
  # @param flags [String] Optional regex flags (e.g. "g", "i", "gi")
  # @return [void]
  def search(m, search, flags = "")
    db = Util::Util.instance.getCollection("extendobot", "logs")
    server_key = Util::Util.instance.hton("#{m.bot.config.server}:#{m.bot.config.port}") rescue (m.bot.config.server || "default")
    chan_name = m.channel ? m.channel.name : nil

    flags_str = flags.to_s.downcase
    is_global = flags_str.include?('g')
    is_case_insensitive = flags_str.include?('i')

    begin
      regex_opts = is_case_insensitive ? Regexp::IGNORECASE : 0
      rxp = Regexp.new(search, regex_opts)
    rescue RegexpError
      rxp = Regexp.new(Regexp.escape(search), is_case_insensitive ? Regexp::IGNORECASE : 0)
    end

    filter = { "server" => server_key }
    filter["channel"] = chan_name if chan_name

    all_rows = db.find(filter).sort({ "time" => -1 }).to_a

    # Filter matching rows, skipping command invocations
    matching_rows = []
    all_rows.each do |row|
      text = row['text'] || row[:text] || ""
      next if text =~ /^[mqs]\//
      next if text =~ /^:[a-zA-Z]/
      matching_rows << row if text.match?(rxp)
    end

    debug "rcvd match regex: m/#{search}/#{flags} (matches: #{matching_rows.length})"

    if matching_rows.empty?
      m.reply("can't find any message matching /#{search}/")
      return
    end

    if !is_global
      # Return single most recent match
      row = matching_rows.first
      user = row['user'] || row[:user]
      text = row['text'] || row[:text]
      prefix = user_prefix(m, user)
      m.reply("<#{prefix}#{user}> #{text}")
    else
      # Global search across all history
      chronological = matching_rows.reverse
      formatted_lines = chronological.map { |r| format_log_entry(m, r) }
      total = formatted_lines.length

      if total <= 4
        formatted_lines.each { |line| m.reply line }
      else
        # Display 3 most recent matches inline
        recent_3 = formatted_lines.last(3)
        recent_3.each { |line| m.reply line }

        # Upload full archive to pastebin
        paste_title = "Search matches for /#{search}/ in #{chan_name || 'logs'}"
        link = paste(formatted_lines.join("\n"), paste_title)
        if link
          m.reply("for the rest (#{total} total matches), pls refer to: #{link}")
        else
          m.reply("... [#{total} total matches found; pastebin upload failed]")
        end
      end
    end
  end

  private

  # Retrieves the channel prefix symbol for a given user (e.g. '@', '+', '~', '%', '&').
  #
  # @param m [Cinch::Message] IRC message context
  # @param user_nick [String] Nickname to inspect
  # @return [String] Mode prefix character or empty string
  def user_prefix(m, user_nick)
    return "" unless m.channel && m.channel.users

    prefixes = [
      ['q', '~'],
      ['a', '&'],
      ['o', '@'],
      ['h', '%'],
      ['+', 'v']
    ]

    mode_list = m.channel.users.detect { |usr, _modes| usr.nick == user_nick }
    return "" unless mode_list

    user_modes = mode_list[1] || []
    sel = prefixes.detect { |pfx| user_modes.include?(pfx[0]) }
    sel ? sel[1] : ""
  end

  # Formats a database log row into a timestamped IRC message line.
  #
  # @param m [Cinch::Message] IRC message context
  # @param row [Hash] Database row from logs table
  # @return [String] Formatted line "[YYYY-MM-DD HH:MM] <nick> message"
  def format_log_entry(m, row)
    user = row['user'] || row[:user] || "unknown"
    text = row['text'] || row[:text] || ""
    time_val = row['time'] || row[:time] || 0
    time_str = Time.at(time_val.to_i).strftime("%Y-%m-%d %H:%M")
    prefix = user_prefix(m, user)
    "[#{time_str}] <#{prefix}#{user}> #{text}"
  end
end

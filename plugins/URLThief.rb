# frozen_string_literal: true

require 'cinch'
require 'open-uri'
require 'uri'
require_relative '../classes/Util.rb'

# In-channel link sniffer and searchable URL archive.
#
# Listens to chat messages for HTTP/HTTPS links, retrieves their titles,
# and stores them in SQLite with random recall and search functions.
#
# @author [0] Core Team
class URLThief
  include Cinch::Plugin
  include Hooks::ACLHook
  include Util::PluginHelper
  include Util::PasteMaker
  listen_to :channel
  set :prefix, /^:/
  @clist = %w{url url.rand url.find url.list}
  @@commands["url"] = ":url - spit out a random url from the url db (or view subcommands)"
  @@commands["url.rand"] = ":url.rand - spit out a random url from the url db"
  match /url$/, method: :url_rand
  match /url\.rand/, method: :url_rand
  @@commands["url.find"] = ":url.find [<query>|/<regex>/] - search through url list to find matching urls"
  @@commands["url.list"] = ":url.list [<query>|/<regex>/] - list/search through stored urls"
  match /url\.(find|list)(?:\s+(.+))?$/, method: :url_find

  # Searches stored URLs matching query or regex pattern.
  #
  # @param m [Cinch::Message] The incoming IRC message
  # @param action [String] Action name ("find" or "list")
  # @param query [String, nil] Search keyword or /regex/
  # @return [void]
  def url_find(m, action, query = nil) 
    db = Util::Util.instance.getCollection("extendobot", "urls")

    rx = if query && !query.strip.empty?
      clean_q = query.strip
      if clean_q =~ /^\/(.+)\/([iI])?$/
        $2 ? Regexp.new($1, Regexp::IGNORECASE) : Regexp.new($1)
      else
        Regexp.new(Regexp.escape(clean_q), Regexp::IGNORECASE)
      end rescue /#{Regexp.escape(clean_q)}/i
    else
      //
    end

    res = db.find({ "url" => rx }).to_a

    if res.empty?
      exc = Util::Util.instance.getExcuse
      m.reply "#{m.user.nick}: #{exc} (couldn't find anything matching '#{query}')"
      return
    end

    urls = res.map { |e| e['url'] }.compact.uniq

    if urls.length <= 5
      m.reply "#{m.user.nick}: #{urls.length} result(s) found for '#{query}': " + urls.join(", ")
    else
      selection = urls.take(5).join(", ")
      m.reply "#{m.user.nick}: #{urls.length} results found for '#{query}'! First 5: #{selection}"
      title = query ? "URLs matching '#{query}' (#{urls.length} links)" : "URLs List (#{urls.length} links)"
      p = paste(urls.join("\n"), title)
      if p
        m.reply "#{m.user.nick}: for the rest, pls refer to: #{p}"
      else
        m.reply "#{m.user.nick}: (plus #{urls.length - 5} more)"
      end
    end
  end

  # Command handler replying with a random archived URL.
  def url_rand(m)
    server = Util::Util.instance.hton(m.bot)
    row = Util::Util.instance.db.get_first_row(
      "SELECT url FROM urls WHERE server = ? ORDER BY RANDOM() LIMIT 1",
      server
    )
    if row.nil?
      exc = Util::Util.instance.getExcuse
      m.reply("#{m.user.nick}: #{exc} (couldn't find a url lol)")
    else
      m.reply("#{m.user.nick}: #{row['url']}")
    end
  end

  # Channel listener archiving posted URLs with titles; the bot's own output is excluded so paste/overflow links do not archive themselves.
  def listen(m)
    text = m.message
    #user = m.user.nick
    #return if (["sayok","g1mp","van","durnkb0t", "[0]"].include? user)

    return if m.message.match /^:/
    channel = m.channel.name
    schemes = %w{http https ftp gemini gopher irc ssh}
    urxp = URI.regexp(schemes)
    if(text.match(urxp))
      debug "got urlz in msg: #{text}."
      urls = URI.extract(text,schemes)
      debug "url list:" + urls.join(', ')
      urls.each { |url| 
        db = Util::Util.instance.getCollection("extendobot","urls") 
        tm = Time.now.to_i
        server = Util::Util.instance.hton("#{m.bot.config.server}:#{m.bot.config.port}")
        puts "inserting #{url} into db..."
        db.insert_one({'channel' => channel, 'url' => url, 'time' => tm, 'server' => server})
      }
    else 
      puts "oops no urls in '#{text}'"
    end
  end
end

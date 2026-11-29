# frozen_string_literal: true

require 'cinch'
require 'open-uri'
require_relative '../classes/Util.rb'

# Core operational controls for [0]: channel join/part, autojoin persistence,
# connection status, and NickServ identification management.
#
# @author [0] Core Team
class BotTools
  include Cinch::Plugin
  include Hooks::ACLHook
  include Util::PluginHelper
  set :prefix, /^:/
  @clist = %w{bot bot.join bot.part bot.stay bot.ident bot.setpass}
  @@commands["bot"] = ":bot - display bot info, channels, and status"
  @@commands["bot.join"] = ":bot.join <channel> - join channel"
  @@commands["bot.part"] = ":bot.part <channel> - part channel"
  @@commands["bot.stay"] = ":bot.stay <channel> - join channel, and add it to autojoin for future sessions"
  @@commands["bot.ident"] = ":bot.ident - (Admin) send NickServ IDENTIFY using stored password"
  @@commands["bot.setpass"] = ":bot.setpass <password> - (Superadmin, PM only) save NickServ password and identify immediately"
  @@commands["join"] = ":join <channel> - join channel"
  @@commands["part"] = ":part <channel> - part channel"
  @@commands["stay"] = ":stay <channel> - join channel, and add it to autojoin for future sessions"
  @@levelRequired = 10

  # Hierarchical matches
  match(/bot$/, method: :bot_status)
  match(/bot\.join (#?.+)/, method: :join)
  match(/bot\.part (#?.+)/, method: :part)
  match(/bot\.stay (#?.+)/, method: :stay)
  match(/bot\.ident(?:ify)?$/, method: :ident)
  match(/bot\.setpass\s+(.+)$/, method: :setpass)

  # Legacy aliases
  match(/join (#?.+)/, method: :join)
  match(/part (#?.+)/, method: :part)
  match(/stay (#?.+)/, method: :stay)

  # Reports connection status, current network, and list of joined channels.
  #
  # @param m [Cinch::Message] The incoming IRC message
  # @return [void]
  def bot_status(m)
    chans = m.bot.channels.map(&:name).join(", ")
    m.reply "#{m.user.nick}: [[0]] connected to #{m.bot.config.server}:#{m.bot.config.port} as #{m.bot.nick}. Channels: #{chans}"
  end

  # Joins target IRC channel.
  #
  # @param m [Cinch::Message] The incoming IRC message
  # @param chan [String] Target channel name
  # @return [void]
  def join(m, chan)
    chan = "##{chan}" if !chan.match(/^#/)
    response = "#{m.user.nick}: " 
    if(!aclcheck(m)) 
      response << Util::Util.instance.getExcuse() << " (you lack sufficient privs bruh)"
    else
      bot = m.bot
      idx = bot.channels.any? { |x| x.name == chan }
      if(!idx) 
        bot.join(chan)
        response << "joined #{chan}"
      else 
        response << "already in #{chan} hurr dee derp"
      end
    end
    m.reply response
  end

  # Parts target IRC channel.
  #
  # @param m [Cinch::Message] The incoming IRC message
  # @param chan [String] Target channel name
  # @return [void]
  def part(m, chan)
    chan = "##{chan}" if !chan.match(/^#/)
    response = "#{m.user.nick}: " 
    if(!aclcheck(m)) 
      response << Util::Util.instance.getExcuse() << " (where dem privileges @ doe playboi???)"
    else
      bot = m.bot
      idx = bot.channels.any? { |x| x.name == chan }
      if(!idx) 
        response << "parting #{chan}"
        bot.part(chan)
      else 
        response << "not in #{chan} ya styoobid"
      end
    end
    m.reply(response)
  end

  # Joins channel and saves to autojoin database for future sessions.
  #
  # @param m [Cinch::Message] The incoming IRC message
  # @param chan [String] Target channel name
  # @return [void]
  def stay(m, chan)
    debug "request to joinstay chan #{chan}"
    chan = "##{chan}" if !chan.match(/^#/)
    bot = m.bot
    response = "#{m.user.nick}: "
    if(!aclcheck(m))
      response << Util::Util.instance.getExcuse() << " (lol privilege checc, niec try bruh)"
    else 
      if(bot.config.channels.any? { |c| chan == c })
        response << "bruh im already autojoining there anyway. wtf lol"
      else 
        response <<  "adding #{chan} to autojoin...."
        server = Util::Util.instance.hton(bot)
        debug "adding #{chan} to autojoin, server: #{server}"
        Util::Util.instance.addautojoin(server,chan)
        response << "\n and joining #{chan} now..."
        bot.join(chan)
      end
    end
    m.reply response
  end

  # Sends NickServ IDENTIFY using the password saved in SQLite.
  #
  # @param m [Cinch::Message] The incoming IRC message
  # @return [void]
  def ident(m)
    @@levelRequired = 100
    unless aclcheck(m)
      m.reply "#{m.user.nick}: access denied (admin privilege required)"
      return
    end

    server = Util::Util.instance.hton("#{m.bot.config.server}:#{m.bot.config.port}")
    conf = Util::Util.instance.getCollection("extendobot", "config")
    row = conf.find({ 'key' => 'pass', 'server' => server }).first
    if row && row['val']
      m.bot.User("NickServ").send("IDENTIFY #{row['val']}")
      m.reply "#{m.user.nick}: sent IDENTIFY to NickServ on #{server}."
    else
      m.reply "#{m.user.nick}: no password configured for server '#{server}'. Set one via PM with :bot.setpass <password> or python setup_db.py set-pass."
    end
  end

  # Sets the NickServ password in database and identifies immediately.
  # Must be issued in private message (/msg [0]) by Superadmin (ACL 9001).
  #
  # @param m [Cinch::Message] The incoming IRC message
  # @param password [String] NickServ password
  # @return [void]
  def setpass(m, password)
    @@levelRequired = 9001
    unless aclcheck(m)
      m.reply "#{m.user.nick}: access denied (superadmin privilege required)"
      return
    end

    if m.channel
      m.reply "#{m.user.nick}: FOR YOUR SECURITY, NEVER SEND PASSWORDS IN A PUBLIC CHANNEL! Please send :bot.setpass to me privately in PM."
      return
    end

    pwd = password.strip
    if pwd.empty?
      m.reply "Password cannot be empty."
      return
    end

    server = Util::Util.instance.hton("#{m.bot.config.server}:#{m.bot.config.port}")
    conf = Util::Util.instance.getCollection("extendobot", "config")
    conf.update_one(
      { 'server' => server, 'key' => 'pass' },
      { 'val' => pwd },
      upsert: true
    )

    m.bot.User("NickServ").send("IDENTIFY #{pwd}")
    m.reply "Successfully saved NickServ password in database for '#{server}' and sent IDENTIFY to NickServ."
  end
end




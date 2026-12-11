# frozen_string_literal: true

require 'cinch'
require 'shellwords'
require 'uri'
require 'net/http'
require_relative '../classes/Util.rb'
require_relative '../classes/Sandbox.rb'
require_relative '../classes/Toilet.rb'

# Terminal fun utilities: pure-Ruby TOIlet & FIGlet text banners with rainbow filters,
# cowsay speech bubbles, fortunes, and font discovery with flood-safe throttling.
#
# @author [0] Core Team
class Unixfun
  include Cinch::Plugin
  include Util::PluginHelper
  include Util::PasteMaker
  set :prefix, /^:/

  @clist = %w{unix unix.fortune unix.cowsay unix.figlet unix.toilet unix.toilet.fonts unix.toilet.random unix.toilet.throttle}
  @@commands["unix"] = ":unix - display a random *nix fortune"
  @@commands["unix.fortune"] = ":unix.fortune - *nix fortunes"
  @@commands["unix.cowsay"] = ":unix.cowsay <string> - cowsay with speech bubble"
  @@commands["unix.figlet"] = ":unix.figlet <string> - render banner with FIGlet/TOIlet"
  @@commands["unix.toilet"] = ":unix.toilet [-f font|-r] [--rainbow|--metal] [-F border] <text> - render TOIlet banner with IRC colours (use -r for random font)"
  @@commands["unix.toilet.fonts"] = ":unix.toilet.fonts [filter] - list 15 random fonts (or search with filter)"
  @@commands["unix.toilet.random"] = ":unix.toilet.random [--rainbow|--metal] <text> - render TOIlet banner using a random font"
  @@commands["unix.toilet.throttle"] = ":unix.toilet.throttle [<param> <val>] - view or configure flood throttling for TOIlet banners"
  @@commands["toilet"] = ":toilet [-f font|-r] [--rainbow|--metal] <text> - render TOIlet banner with IRC colours (use -r for random font)"
  @@commands["toilet.fonts"] = ":toilet.fonts [filter] - list 15 random fonts (or search with filter)"
  @@commands["toilet.random"] = ":toilet.random [--rainbow|--metal] <text> - render TOIlet banner using a random font"
  @@commands["toilet.throttle"] = ":toilet.throttle [<param> <val>] - view or configure flood throttling for TOIlet banners"
  @@commands["figlet"] = ":figlet <string> - invoke figlet banner with IRC formatting"
  @@commands["cowsay"] = ":cowsay <string> - invoke cowsay with string"
  @@commands["fortune"] = ":fortune - display random *nix fortune"

  # Hierarchical matches
  match /unix$/, method: :fortune
  match /unix\.fortune$/, method: :fortune
  match /unix\.cowsay (.+)/, method: :cowsay
  match /unix\.figlet (.+)/, method: :figlet
  match /unix\.toilet\.fonts(?:\s+(.+))?$/, method: :toilet_fonts
  match /unix\.toilet\.random(?:\s+(.+))?$/, method: :toilet_random
  match /unix\.toilet\.throttle(?:\s+(.+))?$/, method: :toilet_throttle
  match /unix\.toilet(?:\s+(.+))?$/, method: :toilet

  # Legacy aliases
  match /fortunes?$/, method: :fortune
  match /cowsay (.+)/, method: :cowsay
  match /figlet (.+)/, method: :figlet
  match /toilet\.fonts(?:\s+(.+))?$/, method: :toilet_fonts
  match /toilet\.random(?:\s+(.+))?$/, method: :toilet_random
  match /toilet\.throttle(?:\s+(.+))?$/, method: :toilet_throttle
  match /toilet(?:\s+(.+))?$/, method: :toilet

  # Builds the shared TOIlet renderer once; fonts parse lazily and cache inside it.
  def initialize(*args)
    super
    @toilet = Util::Toilet.new
  end

  # Command handler replying with a random fortune.
  def fortune(m)
    res = Util::Sandbox.exec_command("fortune -s", timeout_sec: 3.0, max_lines: 6)
    if res[:success]
      res[:output].each_line { |line| m.reply line.chomp }
    else
      m.reply "#{m.user.nick}: #{Util::Util.instance.getExcuse}"
    end
  end

  # Command handler rendering a cowsay bubble in pure Ruby (no shelling out for chat text).
  def cowsay(m, str)
    str = str.to_s.strip
    cmd = "cowsay -W 45 -- #{str.shellescape}"
    res = Util::Sandbox.exec_command(cmd, timeout_sec: 3.0, max_lines: 15)
    if res[:success]
      res[:output].each_line { |line| m.reply line.chomp }
    else
      bubble = ruby_cowsay(str)
      bubble.each_line { |l| m.reply l.chomp }
    end
  end

  # Command handler rendering a FIGlet/TOIlet banner.
  def figlet(m, str)
    toilet(m, str)
  end

  # Command handler listing a sample of fonts, or search matches when filtered -- the full font list would flood.
  def toilet_fonts(m, filter = nil)
    fonts = @toilet.available_fonts

    if fonts.empty?
      m.reply "#{m.user.nick}: no TOIlet/FIGlet fonts found on system or in etc/fonts/."
      return
    end

    if filter && !filter.strip.empty?
      clean_filter = filter.strip
      rx = clean_filter.start_with?("/") && clean_filter.end_with?("/") ?
        Regexp.new(clean_filter[1..-2], Regexp::IGNORECASE) :
        Regexp.new(Regexp.escape(clean_filter), Regexp::IGNORECASE) rescue /#{clean_filter}/i
      matched = fonts.select { |f| f.match?(rx) }
      if matched.empty?
        m.reply "#{m.user.nick}: no fonts matched '#{filter}'."
      elsif matched.length <= 15
        m.reply "#{m.user.nick}: #{matched.length} font(s) matched '#{filter}': " + matched.join(", ")
      else
        selection = matched.take(15).join(", ")
        m.reply "#{m.user.nick}: #{matched.length} fonts matched! First 15: #{selection}"
        title = "TOIlet/FIGlet fonts matching '#{filter}' (#{matched.length} fonts)"
        link = paste(matched.join("\n"), title)
        if link
          m.reply "#{m.user.nick}: for the rest, pls refer to: #{link}"
        else
          m.reply "#{m.user.nick}: (plus #{matched.length - 15} more)"
        end
      end
    else
      sample = fonts.sample(15).sort
      selection = sample.join(", ")
      m.reply "#{m.user.nick}: #{fonts.length} fonts available! 15 random picks: #{selection}"
      title = "TOIlet/FIGlet Fonts (#{fonts.length} available)"
      link = paste(fonts.join("\n"), title)
      if link
        m.reply "#{m.user.nick}: for the rest, pls refer to: #{link}"
      end
      m.reply "Usage: :toilet [-f font|-r] [--rainbow|--metal] [-F border] <text> (or :toilet.fonts <search> to filter)"
    end
  end

  # Command handler rendering with a random font; output goes through the throttle streamer.
  def toilet_random(m, args)
    if args.nil? || args.strip.empty?
      m.reply "#{m.user.nick}: usage: :toilet.random [--rainbow|--metal] [-F border] <text>"
      return
    end
    toilet(m, "-r #{args}")
  end

  # Command handler parsing -f/-r/--rainbow/--metal/-F options and rendering the banner.
  def toilet(m, args)
    if args.nil? || args.strip.empty?
      m.reply "#{m.user.nick}: usage: :toilet [-f font|-r] [--rainbow|--metal] [-F border] <text> (or :toilet.fonts to list fonts)"
      return
    end

    tokens = Shellwords.split(args) rescue args.split
    font = nil
    random_font = false
    filters = []
    text_parts = []

    idx = 0
    while idx < tokens.length
      tok = tokens[idx]
      case tok
      when "-f", "--font"
        idx += 1
        font = tokens[idx]
      when "-r", "--random", "-rnd"
        random_font = true
      when "-F", "--filter"
        idx += 1
        filters << tokens[idx] if tokens[idx]
      when "--rainbow"
        filters << "rainbow"
      when "--metal"
        filters << "metal"
      when "--border"
        filters << "border"
      when "--crop"
        filters << "crop"
      when "--flip"
        filters << "flip"
      when "--flop"
        filters << "flop"
      else
        text_parts << tok
      end
      idx += 1
    end

    text = text_parts.join(" ")
    if text.empty?
      m.reply "#{m.user.nick}: please provide text to render (e.g. :toilet --rainbow Hello)"
      return
    end

    is_random = false
    if random_font || font.to_s.casecmp("random").zero? || font.to_s.casecmp("rnd").zero?
      avail = @toilet.available_fonts
      font = avail.empty? ? 'standard' : avail.sample
      is_random = true
    end

    # Default to rainbow filter if neither font nor filters were specified
    filters << "rainbow" if filters.empty? && font.nil?

    header = is_random ? "[font: #{font}]" : nil

    # Try pure Ruby TOIlet engine first (portable, packaged fonts)
    begin
      lines = @toilet.render(text, font_name: font || 'standard', filters: filters, format: :irc)
      send_throttled_lines(m, lines, 'toilet', header: header)
      return
    rescue => err
      # If a random font failed to render, try another random font
      if is_random
        fallback_font = (@toilet.available_fonts - [font]).sample || 'standard'
        header = "[font: #{fallback_font}]"
        begin
          lines = @toilet.render(text, font_name: fallback_font, filters: filters, format: :irc)
          send_throttled_lines(m, lines, 'toilet', header: header)
          return
        rescue => _
        end
      end

      # Fallback to system binary if available
      cmd_parts = ["toilet", "--irc"]
      filters.each { |f| cmd_parts << "-F" << f }
      cmd_parts << "-f" << font if font
      cmd_parts << "--" << text

      escaped_cmd = cmd_parts.map(&:shellescape).join(" ")
      res = Util::Sandbox.exec_command(escaped_cmd, timeout_sec: 4.0, max_lines: 100)
      if res[:success]
        output_lines = res[:output].split(/\r?\n/).reject { |l| l.strip.empty? }
        send_throttled_lines(m, output_lines, 'toilet', header: header)
      else
        m.reply "#{m.user.nick}: [TOIlet Error] #{err.message}"
      end
    end
  end

  private

  # Pure-Ruby cowsay bubble builder; width-capped so long input wraps instead of flooding.
  def ruby_cowsay(text)
    words = text.split
    lines = []
    current = ""
    words.each do |w|
      if current.length + w.length + 1 > 40
        lines << current
        current = w
      else
        current = current.empty? ? w : "#{current} #{w}"
      end
    end
    lines << current unless current.empty?

    max_w = lines.map(&:length).max || 0
    top = " " + ("_" * (max_w + 2))
    bottom = " " + ("-" * (max_w + 2))

    body = if lines.length == 1
      ["< #{lines[0].ljust(max_w)} >"]
    else
      lines.map.with_index do |l, i|
        left = (i == 0) ? "/" : (i == lines.length - 1 ? "\\" : "|")
        right = (i == 0) ? "\\" : (i == lines.length - 1 ? "/" : "|")
        "#{left} #{l.ljust(max_w)} #{right}"
      end
    end

    cow = <<~'COW'
            \   ^__^
             \  (oo)\_______
                (__)\       )\/\
                    ||----w |
                    ||     ||
    COW

    ([top] + body + [bottom, cow]).join("\n")
  end

  # Command handler viewing/setting the banner throttle tag (see Util::ThrottleManager).
  def toilet_throttle(m, args = nil)
    server = Util::Util.instance.hton("#{m.bot.config.server}:#{m.bot.config.port}") rescue 'default'
    if args.nil? || args.strip.empty?
      cfg = Util::ThrottleManager.get(server, 'toilet')
      status = cfg[:enabled] ? "ENABLED" : "DISABLED"
      m.reply "#{m.user.nick}: [TOIlet Throttle] status: #{status} | group_size: #{cfg[:group_size]} lines | line_delay: #{cfg[:line_delay]}s | group_delay: #{cfg[:group_delay]}s (use :throttle.set toilet <param> <val> to change)"
    else
      tokens = args.strip.split(/\s+/)
      throttle_plugin = Throttle.allocate
      throttle_plugin.instance_variable_set(:@bot, m.bot)
      if tokens.length == 1 && (tokens[0] == "toggle" || tokens[0] == "on" || tokens[0] == "off")
        throttle_plugin.cmd_toggle(m, 'toilet')
      elsif tokens.length >= 2
        throttle_plugin.cmd_set(m, 'toilet', tokens[0], tokens[1])
      else
        m.reply "#{m.user.nick}: usage: :toilet.throttle or :toilet.throttle <param> <val> (e.g. :toilet.throttle enabled false)"
      end
    end
  end
end

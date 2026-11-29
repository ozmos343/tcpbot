require 'cinch'
require 'open-uri'
require 'ansirc'
require 'uri'
require 'net/http'
require 'prime'
require 'sqlite3'
require 'zlib'

require_relative '../classes/Util.rb'

class Artism
  include Cinch::Plugin
  include Hooks::ACLHook
  include Util::PluginHelper
  include Util::PasteMaker
  set :prefix, /^:/

  @clist = %w{art.list art.play art.random}
  @@commands["art.list"] = ":art.list [/regex/[i]] - list all the available art to play; optional regex to filter it down (and you can do /regex/i for case insensitivity dawg)"
  match(/art\.list\s*$/, method: :artlist)
  match(/art\.list (\/(.+)\/(i)?)/, method: :artlist)

  @@commands["art.play"] = ":art.play <name> - play a specific file, :art.list can be used to see what is available"
  match(/art\.play (.+)/, method: :play_art)

  @@commands["art.random"] = ":art.random - play a random art file, who cares what it might be?"
  match(/art\.random/, method: :artspew)

  timer 30.minutes, method: :gather_files

  def initialize(*args)
    super
    @db_path = File.expand_path("../etc/art.sqlite3", __dir__)
    @files = []
    gather_files
  end

  def art_db
    @art_db ||= SQLite3::Database.new(@db_path, results_as_hash: true)
  end

  def gather_files
    puts "[Artism] Loading art index from #{@db_path}..."
    if File.exist?(@db_path)
      @files = art_db.execute("SELECT name FROM art").map { |r| r['name'] }
      puts "[Artism] Successfully indexed #{@files.length} art files."
    else
      puts "[Artism] Warning: #{@db_path} not found!"
      @files = []
    end
  end

  def play_art(m, art)
    art = art.strip
    response = ""
    exc = Util::Util.instance.getExcuse
    row = art_db.get_first_row(
      "SELECT a.name, b.content FROM art a JOIN blobs b ON a.blob_id = b.blob_id WHERE a.name = ? OR a.name LIKE ? LIMIT 1",
      art, "%/#{art}"
    )

    if row.nil?
      response << "#{m.user.nick}: #{exc} (#{art} does not appear to EXIST smfh lern2type)"
    else
      begin
        response << "%s %s\n" % [Format(:red, "Now playing: "), Format(:red, :bold, row['name'])]
        raw_art = Zlib::Inflate.inflate(row['content'])
        response << raw_art
      rescue => e
        response = "#{m.user.nick}: #{exc}\n(THERE WAS A FUCKIN ERROR OR SOME SHIT IDK: #{e})"
      end
    end
    m.reply response
  end

  def artspew(m)
    row = art_db.get_first_row("SELECT name FROM art ORDER BY RANDOM() LIMIT 1")
    if row
      play_art(m, row['name'])
    else
      m.reply "#{m.user.nick}: no art available in database"
    end
  end

  def artlist(m, *args)
    regex, target, cs = args
    response = "#{m.user.nick}: "
    list = []
    if regex.nil?
      list = @files
    else
      sluice = cs.nil? ? /#{target}/ : /#{target}/i
      list = @files.select { |f| f.encode('UTF-8', invalid: :replace, undef: :replace).match?(sluice) }
    end

    if list.length > 20
      title = "ANSI Art List"
      title << " (#{regex})" if regex
      code = list.join("\n")
      begin
        link = paste(code, title)
        if link.nil?
          response << "#{list.length} results were found. First 15: " << list.take(15).join(", ")
        else
          response << "#{list.length} results were found; please visit #{link} to see the full list"
        end
      rescue => ex
        response << Util::Util.instance.getExcuse << " (showing first 15): " << list.take(15).join(", ")
      end
    else
      response << "here are the #{list.length} result(s) found.\n" << list.join(", ")
    end
    m.reply response
  end
end

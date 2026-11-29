#!/usr/bin/env ruby

require_relative './classes/Util'

puts "== TESTING EXTENDOBOT CORE =="
util = Util::Util.instance
puts "1. Database connected: #{util.db.class}"
puts "2. Excuses test: #{util.getExcuse}"
puts "3. Success test: #{util.getSuccess}"

puts "\n== TESTING ART DATABASE =="
art_db = SQLite3::Database.new(File.expand_path('./etc/art.sqlite3', __dir__), results_as_hash: true)
count = art_db.get_first_row("SELECT count(*) AS cnt FROM art")['cnt']
puts "Found #{count} indexed art files in etc/art.sqlite3"

puts "\n== TESTING PLUGIN LOADING =="
plugins_dir = File.expand_path('./plugins', __dir__)
Pathname.glob("#{plugins_dir}/*.rb").each do |plugin_path|
  base = File.basename(plugin_path, '.rb')
  begin
    load plugin_path
    if Object.const_defined?(base)
      puts "  [OK] #{base}"
    else
      puts "  [WARN] #{base} loaded but constant not found"
    end
  rescue => e
    puts "  [ERROR] #{base}: #{e}"
  end
end

puts "\n== ALL CHECKS COMPLETE =="

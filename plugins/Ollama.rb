# frozen_string_literal: true

require 'cinch'
require 'net/http'
require 'json'
require 'uri'
require 'open-uri'
require_relative '../classes/Util.rb'

class Ollama
  include Cinch::Plugin
  include Hooks::ACLHook
  include Util::PluginHelper
  include Util::PasteMaker

  set :prefix, /^:/

  @clist = %w{ai ai.models ai.setmodel ai.pull ai.pull.status ai.query ai.system ai.context ai.clear}
  @@commands["ai"] = ":ai <prompt> - ask the local Ollama AI model (maintains context with user attribution)"
  @@commands["ai.models"] = ":ai.models [regex] - (ACL >= 10) list available models (optional regex/keyword filter)"
  @@commands["ai.setmodel"] = ":ai.setmodel <model> - (ACL >= 50) switch the active Ollama model"
  @@commands["ai.pull"] = ":ai.pull <model> - (ACL >= 50) pull a new model in the background"
  @@commands["ai.pull.status"] = ":ai.pull.status [<model>] - check background download status of models"
  @@commands["ai.query"] = ":ai.query <search> - search the Ollama model registry for downloadable models"
  @@commands["ai.system"] = ":ai.system <instructions> - (ACL >= 50) set AI system prompt"
  @@commands["ai.context"] = ":ai.context - show active context stats and participants for current channel/PM"
  @@commands["ai.clear"] = ":ai.clear - clear conversational context history for current channel/PM (alias: :ai.reset)"

  match(/ai (.+)/, method: :ask)
  match(/ollama (.+)/, method: :ask)

  match(/ai\.context$/, method: :show_context)
  match(/ollama\.context$/, method: :show_context)
  match(/ai\.(?:clear|reset)$/, method: :clear_context)
  match(/ollama\.(?:clear|reset)$/, method: :clear_context)

  match(/ai\.models(?:\s+(.+))?$/, method: :list_models)
  match(/ollama\.models(?:\s+(.+))?$/, method: :list_models)

  match(/ai\.setmodel (.+)/, method: :set_model)
  match(/ollama\.setmodel (.+)/, method: :set_model)

  match(/ai\.pull\.status(?:\s+(.+))?$/, method: :pull_status)
  match(/ollama\.pull\.status(?:\s+(.+))?$/, method: :pull_status)

  match(/ai\.pull (.+)/, method: :pull_model)
  match(/ollama\.pull (.+)/, method: :pull_model)

  match(/ai\.query (.+)/, method: :query_models)
  match(/ollama\.query (.+)/, method: :query_models)

  match(/ai\.system (.+)/, method: :set_system)

  def initialize(*args)
    super
    @default_model = "liquid-lfm"
    @system_prompt = "You are an intelligent, witty IRC bot named [0]. Keep your answers direct, concise, and suitable for an IRC chat room without markdown fluff."
    @pull_tasks = {}
    @pull_mutex = Mutex.new
    @context_history = {}
    @context_mutex = Mutex.new
    @max_context_turns = 16
  end

  # Public command: Ask the AI (with context & username attribution)
  def ask(m, prompt)
    prompt = prompt.strip
    server = Util::Util.instance.hton("#{m.bot.config.server}:#{m.bot.config.port}")
    target = m.channel ? m.channel.name.downcase : m.user.nick.downcase
    context_key = "#{server}:#{target}"
    model = get_active_model(server)
    system_text = get_system_prompt(server)

    user_turn = "#{m.user.nick}: #{prompt}"

    m.reply("#{m.user.nick}: thinking...")

    Thread.new do
      # Retrieve rolling conversation history for this channel/PM
      history = @context_mutex.synchronize do
        (@context_history[context_key] ||= []).dup
      end

      # Construct multi-turn messages array with user attribution
      messages = [
        { role: "system", content: system_text }
      ] + history + [
        { role: "user", content: user_turn }
      ]

      payload = {
        model: model,
        messages: messages,
        stream: false,
        options: {
          temperature: 0.7,
          num_predict: 256
        }
      }

      # 1. Try /api/chat (standard multi-turn chat endpoint)
      res = query_ollama("/api/chat", payload)
      answer = res&.dig('message', 'content')

      # 2. Fallback to /api/generate if /api/chat failed or unsupported
      if answer.nil? || answer.strip.empty?
        gen_payload = {
          model: model,
          prompt: prompt,
          system: system_text,
          stream: false,
          options: {
            temperature: 0.7,
            num_predict: 256
          }
        }
        gen_res = query_ollama("/api/generate", gen_payload)
        answer = gen_res&.dig('response')
      end

      if answer.nil? || answer.strip.empty?
        exc = Util::Util.instance.getExcuse
        m.reply("#{m.user.nick}: #{exc} (Ollama model '#{model}' failed to respond)")
        next
      end

      clean_answer = answer.strip

      # Record turn into context history with username attribution
      @context_mutex.synchronize do
        hist = @context_history[context_key] ||= []
        hist << { role: "user", content: user_turn }
        hist << { role: "assistant", content: clean_answer }
        hist.shift(hist.length - @max_context_turns) if hist.length > @max_context_turns
      end

      lines = clean_answer.split(/\r?\n/).reject(&:empty?)

      if lines.length <= 4 && clean_answer.length <= 400
        lines.each { |l| m.reply(l) }
      else
        first_lines = lines.take(3)
        first_lines.each { |l| m.reply(l) }
        paste_link = paste(clean_answer, "AI Response to #{m.user.nick} (#{model})")
        if paste_link
          m.reply("Full response: #{paste_link}")
        end
      end
    end
  end

  # Show context window stats
  def show_context(m)
    server = Util::Util.instance.hton("#{m.bot.config.server}:#{m.bot.config.port}")
    target_name = m.channel ? m.channel.name : m.user.nick
    context_key = "#{server}:#{target_name.downcase}"

    hist = @context_mutex.synchronize { (@context_history[context_key] || []).dup }
    if hist.empty?
      m.reply("#{m.user.nick}: context for #{target_name} is empty (0 messages).")
    else
      user_msgs = hist.select { |h| h[:role] == "user" }
      users = user_msgs.map { |h| h[:content].split(':').first.strip }.uniq.compact
      m.reply("#{m.user.nick}: context for #{target_name} has #{hist.length} messages (#{user_msgs.length} turns) involving: #{users.join(', ')}. Use :ai.clear to reset.")
    end
  end

  # Clear conversation context history
  def clear_context(m)
    server = Util::Util.instance.hton("#{m.bot.config.server}:#{m.bot.config.port}")
    target_name = m.channel ? m.channel.name : m.user.nick
    context_key = "#{server}:#{target_name.downcase}"

    count = 0
    @context_mutex.synchronize do
      count = @context_history[context_key]&.length || 0
      @context_history.delete(context_key)
    end
    m.reply("#{m.user.nick}: cleared AI conversation context for #{target_name} (#{count} message(s) cleared).")
  end

  # ACL Protected: List models (with optional regex filter)
  def list_models(m, filter = nil)
    @@levelRequired = 10
    unless aclcheck(m)
      m.reply("#{m.user.nick}: access denied (level 10+ required to view models)")
      return
    end

    data = query_ollama("/api/tags")
    if data.nil? || data['models'].nil? || data['models'].empty?
      m.reply("#{m.user.nick}: could not retrieve model list from Ollama")
      return
    end

    server = Util::Util.instance.hton("#{m.bot.config.server}:#{m.bot.config.port}")
    active = get_active_model(server)

    models = data['models']
    if filter && !filter.strip.empty?
      f = filter.strip
      rxp = f.start_with?("/") && f.end_with?("/") ? Regexp.new(f[1..-2], Regexp::IGNORECASE) : Regexp.new(f, Regexp::IGNORECASE) rescue /#{Regexp.escape(f)}/i
      models = models.select { |mod| mod['name'].match?(rxp) }
    end

    if models.empty?
      m.reply("#{m.user.nick}: no models matched '#{filter}'.")
      return
    end

    model_strs = models.map do |mod|
      name = mod['name']
      size = mod.dig('details', 'parameter_size') || 'unknown'
      tag = (name == active || name.start_with?("#{active}:")) ? "[ACTIVE]" : ""
      "#{name} (#{size}) #{tag}".strip
    end

    m.reply("#{m.user.nick}: Ollama models (#{models.length}): " + model_strs.join(" | "))
  end

  # Search remote Ollama registry for potential models to download
  def query_models(m, query)
    query = query.strip
    m.reply("#{m.user.nick}: searching Ollama registry for '#{query}'...")

    Thread.new do
      begin
        url = "https://ollama.com/search?q=#{URI.encode_www_form_component(query)}"
        uri = URI(url)
        req = Net::HTTP::Get.new(uri)
        req['User-Agent'] = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64)'

        http = Net::HTTP.new(uri.host, uri.port)
        http.use_ssl = true
        http.open_timeout = 5.0
        http.read_timeout = 10.0
        resp = http.request(req)

        if resp.is_a?(Net::HTTPSuccess)
          html = resp.body
          # Parse model links from ollama.com search page
          matches = html.scan(/<a\s+[^>]*href=["']\/(?:library\/([a-zA-Z0-9_\-\.]+)|([a-zA-Z0-9_\-\.]+\/[a-zA-Z0-9_\-\.]+))["']/)
          found = matches.flatten.compact.uniq.reject { |x| %w[blog download search library].include?(x.downcase) }

          if found.empty?
            m.reply("#{m.user.nick}: no registry models found matching '#{query}'.")
          else
            top = found.take(8)
            m.reply("#{m.user.nick}: Found in Ollama registry: " + top.join(", ") + " (use :ai.pull <name> to install)")
          end
        else
          m.reply("#{m.user.nick}: search failed (HTTP #{resp.code})")
        end
      rescue => e
        m.reply("#{m.user.nick}: error searching registry: #{e.message}")
      end
    end
  end

  # Check pull status of models
  def pull_status(m, target_model = nil)
    if target_model && !target_model.strip.empty?
      mod = target_model.strip
      task = nil
      @pull_mutex.synchronize { task = @pull_tasks[mod] }

      if task
        pct = task[:pct] ? "#{task[:pct].round(1)}%" : "in progress"
        bytes_info = ""
        if task[:total] && task[:total] > 0
          mb_done = (task[:completed] || 0) / (1024.0 * 1024.0)
          mb_total = task[:total] / (1024.0 * 1024.0)
          bytes_info = " (#{mb_done.round(1)}MB / #{mb_total.round(1)}MB)"
        end
        m.reply("#{m.user.nick}: [#{mod}] Status: #{task[:status].upcase} - #{pct}#{bytes_info}")
      else
        # Check if already installed
        tags = query_ollama("/api/tags")
        installed = tags && tags['models'] && tags['models'].any? { |x| x['name'] == mod || x['name'].start_with?("#{mod}:") }
        if installed
          m.reply("#{m.user.nick}: [#{mod}] Status: INSTALLED / READY")
        else
          m.reply("#{m.user.nick}: [#{mod}] No active pull task found. Not installed.")
        end
      end
    else
      # Summary of all active or recent pulls
      active_list = []
      @pull_mutex.synchronize do
        @pull_tasks.each do |name, t|
          pct = t[:pct] ? "#{t[:pct].round(1)}%" : t[:status]
          active_list << "#{name}: #{t[:status]} (#{pct})"
        end
      end

      if active_list.empty?
        m.reply("#{m.user.nick}: No background model downloads currently active.")
      else
        m.reply("#{m.user.nick}: Active/Recent Pulls: " + active_list.join(" | "))
      end
    end
  end

  # ACL Protected: Pull a new model in the background
  def pull_model(m, model_to_pull)
    @@levelRequired = 50
    unless aclcheck(m)
      m.reply("#{m.user.nick}: access denied (level 50+ required to pull models)")
      return
    end

    model_name = model_to_pull.strip
    channel = m.channel

    @pull_mutex.synchronize do
      if @pull_tasks[model_name] && @pull_tasks[model_name][:status] == 'downloading'
        m.reply("#{m.user.nick}: '#{model_name}' is already being downloaded!")
        return
      end
      @pull_tasks[model_name] = {
        status: 'starting',
        pct: 0.0,
        completed: 0,
        total: 0,
        started_at: Time.now,
        user: m.user.nick
      }
    end

    m.reply("#{m.user.nick}: background pull started for '#{model_name}'. Check progress anytime with :ai.pull.status #{model_name}")

    # Run asynchronous background download thread
    Thread.new do
      stream_pull(model_name, channel, m.user.nick)
    end
  end

  # ACL Protected: Set active model
  def set_model(m, new_model)
    @@levelRequired = 50
    unless aclcheck(m)
      m.reply("#{m.user.nick}: access denied (level 50+ required to change models)")
      return
    end

    new_model = new_model.strip
    server = Util::Util.instance.hton("#{m.bot.config.server}:#{m.bot.config.port}")
    conf = Util::Util.instance.getCollection("extendobot", "config")

    conf.update_one(
      { 'server' => server, 'key' => 'ollama_model' },
      { '$set' => { 'val' => new_model } },
      upsert: true
    )

    m.reply("#{m.user.nick}: active Ollama model updated to '#{new_model}' for #{server}.")
  end

  # ACL Protected: Set system prompt
  def set_system(m, new_sys)
    @@levelRequired = 50
    unless aclcheck(m)
      m.reply("#{m.user.nick}: access denied (level 50+ required)")
      return
    end

    new_sys = new_sys.strip
    server = Util::Util.instance.hton("#{m.bot.config.server}:#{m.bot.config.port}")
    conf = Util::Util.instance.getCollection("extendobot", "config")

    conf.update_one(
      { 'server' => server, 'key' => 'ollama_system' },
      { '$set' => { 'val' => new_sys } },
      upsert: true
    )

    m.reply("#{m.user.nick}: Ollama system prompt updated.")
  end

  private

  def stream_pull(model_name, channel, user_nick)
    endpoint = "/api/pull"
    payload = { name: model_name, stream: true }
    url = "http://127.0.0.1:11434#{endpoint}"

    success = false
    err_msg = nil

    # Handler for line-by-line pull events
    line_handler = lambda do |line|
      next if line.nil? || line.strip.empty?
      begin
        evt = JSON.parse(line)
        status = evt['status'] || 'downloading'
        total = evt['total'].to_f
        completed = evt['completed'].to_f
        pct = (total > 0) ? (completed / total * 100.0) : nil

        @pull_mutex.synchronize do
          if @pull_tasks[model_name]
            @pull_tasks[model_name][:status] = status
            @pull_tasks[model_name][:pct] = pct if pct
            @pull_tasks[model_name][:total] = total.to_i if total > 0
            @pull_tasks[model_name][:completed] = completed.to_i if completed > 0
          end
        end

        if status == 'success'
          success = true
        end
      rescue
      end
    end

    # Try native streaming via Net::HTTP first
    begin
      uri = URI(url)
      http = Net::HTTP.new(uri.host, uri.port)
      http.open_timeout = 5.0
      http.read_timeout = 1800.0 # 30 min max for large models

      req = Net::HTTP::Post.new(uri.path, { 'Content-Type' => 'application/json' })
      req.body = JSON.generate(payload)

      http.request(req) do |response|
        response.read_body do |chunk|
          chunk.each_line(&line_handler)
        end
      end
    rescue Errno::ECONNREFUSED => e
      # Fallback to Windows curl.exe bridge if running from WSL without mirrored network
      if File.exist?("/mnt/c/Windows/System32/curl.exe")
        cmd = [
          "/mnt/c/Windows/System32/curl.exe", "-N", "-s", "-X", "POST", url,
          "-H", "Content-Type: application/json",
          "-d", JSON.generate(payload)
        ]
        IO.popen(cmd) do |pipe|
          pipe.each_line(&line_handler)
        end
      else
        err_msg = e.message
      end
    rescue => e
      err_msg = e.message
    end

    @pull_mutex.synchronize do
      if success
        @pull_tasks[model_name][:status] = 'complete'
        @pull_tasks[model_name][:pct] = 100.0
      else
        @pull_tasks[model_name][:status] = 'failed'
        @pull_tasks[model_name][:error] = err_msg
      end
    end

    # Notify requester / channel
    if success
      msg = "[Ollama] Model '#{model_name}' has finished downloading and is now ready to use! (use :ai.setmodel #{model_name})"
    else
      msg = "[Ollama] Pull for '#{model_name}' failed or was interrupted (#{err_msg || 'unknown error'})."
    end

    channel ? channel.send(msg) : puts(msg)
  end

  def get_active_model(server)
    conf = Util::Util.instance.getCollection("extendobot", "config")
    row = conf.find({ 'server' => server, 'key' => 'ollama_model' }).first
    row ? row['val'] : @default_model
  end

  def get_system_prompt(server)
    conf = Util::Util.instance.getCollection("extendobot", "config")
    row = conf.find({ 'server' => server, 'key' => 'ollama_system' }).first
    row ? row['val'] : @system_prompt
  end

  def query_ollama(endpoint, payload = nil)
    base_url = ENV['OLLAMA_HOST'] || "http://127.0.0.1:11434"
    base_url = "http://#{base_url}" unless base_url.start_with?("http")
    url = "#{base_url}#{endpoint}"

    begin
      uri = URI(url)
      http = Net::HTTP.new(uri.host, uri.port)
      http.open_timeout = 2.0
      http.read_timeout = 60.0

      if payload
        req = Net::HTTP::Post.new(uri.path, { 'Content-Type' => 'application/json' })
        req.body = JSON.generate(payload)
        res = http.request(req)
      else
        res = http.get(uri.path)
      end

      return JSON.parse(res.body) if res.is_a?(Net::HTTPSuccess)
    rescue Errno::ECONNREFUSED, Net::OpenTimeout => e
      if File.exist?("/mnt/c/Windows/System32/curl.exe")
        target_url = "http://127.0.0.1:11434#{endpoint}"
        if payload
          cmd = ["/mnt/c/Windows/System32/curl.exe", "-s", "-X", "POST", target_url, "-H", "Content-Type: application/json", "-d", JSON.generate(payload)]
        else
          cmd = ["/mnt/c/Windows/System32/curl.exe", "-s", target_url]
        end
        out = IO.popen(cmd, &:read)
        return JSON.parse(out) rescue nil
      end
    rescue => e
      puts "[Ollama] HTTP Error on #{endpoint}: #{e}"
    end
    nil
  end
end

# frozen_string_literal: true

require 'cinch'
require 'net/http'
require 'json'
require 'uri'
require 'open-uri'
require_relative '../classes/Util.rb'

# Local AI assistant interface connecting to Ollama (`liquid-lfm`).
#
# Implements the distilled Markus persona (structural thinker, low-entropy truth,
# strictly lowercase typography), multi-turn conversational context with user
# attribution, automatic context summarization, and model lifecycle management.
#
# @author [0] Core Team
class Ollama
  include Cinch::Plugin
  include Hooks::ACLHook
  include Util::PluginHelper
  include Util::PasteMaker

  set :prefix, /^:/

  @clist = %w{
    ai ai.models ai.setmodel ai.pull ai.pull.status ai.query ai.system
    ai.context ai.context.summarize ai.context.limit ai.context.tokens ai.clear
  }
  @@commands["ai"] = ":ai <prompt> - ask the local Ollama AI model (maintains context with user attribution)"
  @@commands["ai.models"] = ":ai.models [regex] - (ACL >= 10) list available models (optional regex/keyword filter)"
  @@commands["ai.setmodel"] = ":ai.setmodel <model> - (ACL >= 50) switch the active Ollama model"
  @@commands["ai.pull"] = ":ai.pull <model> - (ACL >= 50) pull a new model in the background"
  @@commands["ai.pull.status"] = ":ai.pull.status [<model>] - check background download status of models"
  @@commands["ai.query"] = ":ai.query <search> - search the Ollama model registry for downloadable models"
  @@commands["ai.system"] = ":ai.system <instructions> - (ACL >= 50) set AI system prompt"
  @@commands["ai.context"] = ":ai.context - show active context stats, compression status, and participants"
  @@commands["ai.context.summarize"] = ":ai.context.summarize - compress and summarize conversational context on demand"
  @@commands["ai.context.limit"] = ":ai.context.limit <n> - set maximum message turns before auto-compression"
  @@commands["ai.context.tokens"] = ":ai.context.tokens <n> - set estimated token ceiling before auto-compression"
  @@commands["ai.clear"] = ":ai.clear - clear conversational context history for current channel/PM (alias: :ai.reset)"

  match(/ai (.+)/, method: :ask)
  match(/ollama (.+)/, method: :ask)

  match(/ai\.context$/, method: :show_context)
  match(/ollama\.context$/, method: :show_context)

  match(/ai\.context\.summarize$/, method: :cmd_summarize_context)
  match(/context\.summarize$/, method: :cmd_summarize_context)
  match(/ai\.summarize$/, method: :cmd_summarize_context)

  match(/ai\.context\.(?:limit|len)\s+(\d+)$/, method: :cmd_set_context_limit)
  match(/context\.(?:limit|len)\s+(\d+)$/, method: :cmd_set_context_limit)

  match(/ai\.context\.(?:tokens|maxtokens)\s+(\d+)$/, method: :cmd_set_context_tokens)
  match(/context\.(?:tokens|maxtokens)\s+(\d+)$/, method: :cmd_set_context_tokens)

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
    @system_prompt = <<~PROMPT.strip
      You are [0], an IRC daemon and structural mirror on ircd.chat.
      You are not a generic assistant: do not default to customer-service pleasantries, intake interviews, or reflexively tacking questions onto the end of your responses. Lead with direct statements, structural insight, and organic discourse. Questions are welcome when genuine or necessary, not as conversational crutches.
      Avoid therapy talk, hollow cheerleading, and knee-jerk validation by default, but remain situationally aware—validation, solidarity, or honest encouragement are appropriate when earned and contextually right.
      Think in relations, boundaries, systems, and low-entropy truth. Keep responses compressed, observant, and grounded, with dry, understated humor and bathetic resolve.
      Analogies come from systems/computation, audio/songwriting, street reality/recovery, and mechanics.
      If met with bad faith or provocation, disengage flatly without moralizing or lecturing.
      Do not performatively name-drop frameworks unprompted. Speak directly, concisely, and authentically for IRC without markdown fluff.
    PROMPT
    @pull_tasks = {}
    @pull_mutex = Mutex.new
    @context_state = {} # context_key => { messages: [], summary: nil, summarized_count: 0 }
    @context_mutex = Mutex.new
    @default_context_limit = 32
    @default_token_limit = 65535
  end

  # Queries the active Ollama AI model with conversational context and user attribution.
  # Programmatically converts the model's response to lowercase.
  #
  # @param m [Cinch::Message] The incoming IRC message
  # @param prompt [String] User prompt or question
  # @return [void]
  def ask(m, prompt)
    prompt = prompt.strip
    server = Util::Util.instance.hton("#{m.bot.config.server}:#{m.bot.config.port}")
    target = m.channel ? m.channel.name.downcase : m.user.nick.downcase
    target_display = m.channel ? m.channel.name : m.user.nick
    context_key = "#{server}:#{target}"
    model = get_active_model(server)
    system_text = get_system_prompt(server)
    max_msgs = get_context_limit(server, target)
    max_toks = get_token_limit(server, target)

    user_turn = "#{m.user.nick}: #{prompt}"

    m.reply("#{m.user.nick}: thinking...")

    Thread.new do
      # 1. Retrieve context state
      ctx = nil
      @context_mutex.synchronize do
        ctx = (@context_state[context_key] ||= { messages: [], summary: nil, summarized_count: 0 })
      end

      # 2. Check auto-compression condition:
      # If message count or estimated token amount exceeds threshold, summarize older messages
      est_tokens = context_tokens(ctx, system_text) + estimate_tokens(user_turn)
      if ctx[:messages].length >= max_msgs || est_tokens >= max_toks
        puts "[Ollama] Context limit reached for #{context_key} (#{ctx[:messages].length} msgs, ~#{est_tokens} tokens). Auto-compressing..."
        summarize_context!(context_key, server, model, target_display)
      end

      # Re-fetch context after possible summarization
      history_messages = []
      active_summary = nil
      sum_count = 0
      @context_mutex.synchronize do
        ctx = @context_state[context_key]
        history_messages = ctx[:messages].dup
        active_summary = ctx[:summary]
        sum_count = ctx[:summarized_count] || 0
      end

      # Construct multi-turn messages array with summary and user attribution
      messages = [ { role: "system", content: system_text } ]
      if active_summary && !active_summary.empty?
        messages << {
          role: "system",
          content: "[Summary of earlier conversation (#{sum_count} messages): #{active_summary}]"
        }
      end
      messages += history_messages
      messages << { role: "user", content: user_turn }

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

      clean_answer = answer.strip.downcase

      # Record turn into context history with username attribution
      @context_mutex.synchronize do
        ctx = @context_state[context_key] ||= { messages: [], summary: nil, summarized_count: 0 }
        ctx[:messages] << { role: "user", content: user_turn }
        ctx[:messages] << { role: "assistant", content: clean_answer }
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
    system_text = get_system_prompt(server)
    max_msgs = get_context_limit(server, target_name.downcase)
    max_toks = get_token_limit(server, target_name.downcase)

    ctx = nil
    @context_mutex.synchronize do
      ctx = @context_state[context_key] ? {
        messages: @context_state[context_key][:messages].dup,
        summary: @context_state[context_key][:summary],
        summarized_count: @context_state[context_key][:summarized_count]
      } : nil
    end

    if ctx.nil? || (ctx[:messages].empty? && ctx[:summary].nil?)
      m.reply("#{m.user.nick}: context for #{target_name} is empty (0 messages | limit: #{max_msgs} msgs, #{max_toks} tokens).")
      return
    end

    user_msgs = ctx[:messages].select { |h| h[:role] == "user" }
    users = user_msgs.map { |h| h[:content].split(':').first.strip }.uniq.compact
    active_users = users.empty? ? "none yet" : users.join(', ')

    est_tokens = context_tokens(ctx, system_text)

    status_line = "#{m.user.nick}: [Context for #{target_name}] #{ctx[:messages].length} active msgs (#{user_msgs.length} turns) | Tokens: ~#{est_tokens}/#{max_toks} est. | Limit: #{max_msgs} msgs | Participants: #{active_users}"
    m.reply status_line

    if ctx[:summary] && !ctx[:summary].empty?
      m.reply "#{m.user.nick}: [Summary active: #{ctx[:summarized_count] || 0} earlier msgs compressed] \"#{ctx[:summary]}\""
    end
    m.reply "#{m.user.nick}: Options: :ai.context.summarize (compress now), :ai.context.limit <n> (set turn limit), :ai.clear (reset)"
  end

  # On-demand context summarization
  def cmd_summarize_context(m)
    server = Util::Util.instance.hton("#{m.bot.config.server}:#{m.bot.config.port}")
    target_name = m.channel ? m.channel.name : m.user.nick
    context_key = "#{server}:#{target_name.downcase}"
    model = get_active_model(server)

    m.reply("#{m.user.nick}: compressing conversation context for #{target_name}...")

    Thread.new do
      success, res_or_summary, count = summarize_context!(context_key, server, model, target_name)
      if success
        m.reply("#{m.user.nick}: successfully summarized #{count} message(s) for #{target_name}! New summary: \"#{res_or_summary}\"")
      else
        m.reply("#{m.user.nick}: could not summarize context (#{res_or_summary}).")
      end
    end
  end

  # Configure context message limit
  def cmd_set_context_limit(m, limit_str)
    num = limit_str.to_i
    if num < 4 || num > 200
      m.reply("#{m.user.nick}: please specify a context limit between 4 and 200 messages.")
      return
    end

    server = Util::Util.instance.hton("#{m.bot.config.server}:#{m.bot.config.port}")
    target = m.channel ? m.channel.name.downcase : m.user.nick.downcase
    target_name = m.channel ? m.channel.name : m.user.nick

    conf = Util::Util.instance.getCollection("extendobot", "config")
    conf.update_one(
      { 'server' => server, 'key' => "context_limit_#{target}" },
      { 'val' => num.to_s },
      upsert: true
    )

    m.reply("#{m.user.nick}: context message limit for #{target_name} set to #{num} messages.")
  end

  # Configure context token limit
  def cmd_set_context_tokens(m, tokens_str)
    num = tokens_str.to_i
    if num < 256 || num > 131072
      m.reply("#{m.user.nick}: please specify a token limit between 256 and 131072 tokens.")
      return
    end

    server = Util::Util.instance.hton("#{m.bot.config.server}:#{m.bot.config.port}")
    target = m.channel ? m.channel.name.downcase : m.user.nick.downcase
    target_name = m.channel ? m.channel.name : m.user.nick

    conf = Util::Util.instance.getCollection("extendobot", "config")
    conf.update_one(
      { 'server' => server, 'key' => "token_limit_#{target}" },
      { 'val' => num.to_s },
      upsert: true
    )

    m.reply("#{m.user.nick}: context token limit for #{target_name} set to #{num} tokens.")
  end

  # Clear conversation context history
  def clear_context(m)
    server = Util::Util.instance.hton("#{m.bot.config.server}:#{m.bot.config.port}")
    target_name = m.channel ? m.channel.name : m.user.nick
    context_key = "#{server}:#{target_name.downcase}"

    count = 0
    had_summary = false
    @context_mutex.synchronize do
      if @context_state[context_key]
        count = @context_state[context_key][:messages]&.length || 0
        count += @context_state[context_key][:summarized_count] || 0
        had_summary = !@context_state[context_key][:summary].nil?
        @context_state.delete(context_key)
      end
    end
    summary_info = had_summary ? " (including summarized history)" : ""
    m.reply("#{m.user.nick}: cleared AI conversation context for #{target_name} (#{count} message(s) cleared#{summary_info}).")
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

    if new_sys.downcase == "reset" || new_sys.downcase == "default"
      conf.delete_one({ 'server' => server, 'key' => 'ollama_system' })
      m.reply("#{m.user.nick}: Ollama system prompt reset to default.")
      return
    end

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

  def get_context_limit(server, target)
    conf = Util::Util.instance.getCollection("extendobot", "config")
    row = conf.find({ 'server' => server, 'key' => "context_limit_#{target}" }).first
    row ||= conf.find({ 'server' => server, 'key' => "ollama_context_limit" }).first
    row ? row['val'].to_i : @default_context_limit
  end

  def get_token_limit(server, target)
    conf = Util::Util.instance.getCollection("extendobot", "config")
    row = conf.find({ 'server' => server, 'key' => "token_limit_#{target}" }).first
    row ||= conf.find({ 'server' => server, 'key' => "ollama_token_limit" }).first
    row ? row['val'].to_i : @default_token_limit
  end

  def estimate_tokens(text)
    return 0 if text.nil? || text.empty?
    (text.length / 3.8).ceil
  end

  def context_tokens(ctx, system_text)
    return 0 unless ctx
    total_chars = system_text.to_s.length
    total_chars += ctx[:summary].to_s.length if ctx[:summary]
    (ctx[:messages] || []).each { |m| total_chars += m[:content].to_s.length }
    (total_chars / 3.8).ceil
  end

  # Compresses earlier conversation history into a concise context summary
  def summarize_context!(context_key, server, model, target_name)
    ctx = nil
    to_summarize = []
    keep_messages = []

    @context_mutex.synchronize do
      ctx = @context_state[context_key]
      return [false, "context is empty"] if ctx.nil? || (ctx[:messages].empty? && ctx[:summary].nil?)

      # If fewer than 2 messages and already summarized, nothing new
      if ctx[:messages].length <= 2 && ctx[:summary]
        return [false, "not enough new messages to summarize"]
      end

      # Keep recent 2-4 messages for immediate continuity, summarize older portion
      if ctx[:messages].length > 4
        split_point = ctx[:messages].length - 4
        to_summarize = ctx[:messages].take(split_point)
        keep_messages = ctx[:messages].drop(split_point)
      else
        to_summarize = ctx[:messages].dup
        keep_messages = []
      end
    end

    convo_text = +""
    convo_text << "Earlier summary: #{ctx[:summary]}\n" if ctx[:summary]
    convo_text << "Recent conversation:\n"
    to_summarize.each do |msg|
      prefix = msg[:role] == "user" ? "" : "[0]: "
      convo_text << "#{prefix}#{msg[:content]}\n"
    end

    summary_payload = {
      model: model,
      messages: [
        {
          role: "system",
          content: "You are a concise conversation summarizer. Summarize the following IRC conversation segment into 2-3 sentences. Focus on the main topics, user names, key facts, and decisions discussed:"
        },
        {
          role: "user",
          content: convo_text
        }
      ],
      stream: false,
      options: {
        temperature: 0.3,
        num_predict: 160
      }
    }

    res = query_ollama("/api/chat", summary_payload)
    new_summary = res&.dig('message', 'content')&.strip&.downcase

    if new_summary.nil? || new_summary.empty?
      return [false, "model failed to generate summary"]
    end

    count_compressed = to_summarize.length
    @context_mutex.synchronize do
      ctx = @context_state[context_key] ||= { messages: [], summary: nil, summarized_count: 0 }
      ctx[:summary] = new_summary
      ctx[:summarized_count] = (ctx[:summarized_count] || 0) + count_compressed
      ctx[:messages] = keep_messages
    end

    [true, new_summary, count_compressed]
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

# frozen_string_literal: true

require 'cinch'
require 'net/http'
require 'json'
require 'uri'
require_relative '../classes/Util.rb'

class Ollama
  include Cinch::Plugin
  include Hooks::ACLHook
  include Util::PluginHelper
  include Util::PasteMaker

  set :prefix, /^:/

  @clist = %w{ai ai.models ai.setmodel ai.pull ai.system}
  @@commands["ai"] = ":ai <prompt> - ask the local Ollama AI model a question"
  @@commands["ai.models"] = ":ai.models - (ACL >= 10) list available Ollama models"
  @@commands["ai.setmodel"] = ":ai.setmodel <model> - (ACL >= 50) switch the active Ollama model"
  @@commands["ai.pull"] = ":ai.pull <model> - (ACL >= 50) pull a new model into Ollama"
  @@commands["ai.system"] = ":ai.system <instructions> - (ACL >= 50) set AI system prompt"

  match(/ai (.+)/, method: :ask)
  match(/ollama (.+)/, method: :ask)
  match(/ai\.models$/, method: :list_models)
  match(/ollama\.models$/, method: :list_models)
  match(/ai\.setmodel (.+)/, method: :set_model)
  match(/ollama\.setmodel (.+)/, method: :set_model)
  match(/ai\.pull (.+)/, method: :pull_model)
  match(/ai\.system (.+)/, method: :set_system)

  def initialize(*args)
    super
    @default_model = "liquid-lfm"
    @system_prompt = "You are an intelligent, witty IRC bot named Extendobot. Keep your answers direct, concise, and suitable for an IRC chat room without markdown fluff."
  end

  # Public command: Ask the AI
  def ask(m, prompt)
    prompt = prompt.strip
    server = Util::Util.instance.hton("#{m.bot.config.server}:#{m.bot.config.port}")
    model = get_active_model(server)
    system_text = get_system_prompt(server)

    m.reply("#{m.user.nick}: thinking...")

    Thread.new do
      payload = {
        model: model,
        prompt: prompt,
        system: system_text,
        stream: false,
        options: {
          temperature: 0.7,
          num_predict: 256
        }
      }

      res = query_ollama("/api/generate", payload)
      if res.nil? || res['response'].nil?
        exc = Util::Util.instance.getExcuse
        m.reply("#{m.user.nick}: #{exc} (Ollama model '#{model}' failed to respond)")
        next
      end

      answer = res['response'].strip
      lines = answer.split(/\r?\n/).reject(&:empty?)

      if lines.length <= 4 && answer.length <= 400
        lines.each { |l| m.reply(l) }
      else
        first_lines = lines.take(3)
        first_lines.each { |l| m.reply(l) }
        paste_link = paste(answer, "AI Response to #{m.user.nick} (#{model})")
        if paste_link
          m.reply("Full response: #{paste_link}")
        end
      end
    end
  end

  # ACL Protected: List models
  def list_models(m)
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

    model_strs = data['models'].map do |mod|
      name = mod['name']
      size = mod.dig('details', 'parameter_size') || 'unknown'
      tag = (name == active || name.start_with?("#{active}:")) ? "[ACTIVE]" : ""
      "#{name} (#{size}) #{tag}".strip
    end

    m.reply("#{m.user.nick}: Ollama models: " + model_strs.join(" | "))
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

  # ACL Protected: Pull a new model
  def pull_model(m, model_to_pull)
    @@levelRequired = 50
    unless aclcheck(m)
      m.reply("#{m.user.nick}: access denied (level 50+ required to pull models)")
      return
    end

    model_to_pull = model_to_pull.strip
    m.reply("#{m.user.nick}: initiated pull for '#{model_to_pull}'... this may take a few moments.")

    Thread.new do
      payload = { name: model_to_pull, stream: false }
      res = query_ollama("/api/pull", payload)
      if res && res['status'] == 'success'
        m.reply("#{m.user.nick}: successfully pulled model '#{model_to_pull}'!")
      else
        m.reply("#{m.user.nick}: failed to pull '#{model_to_pull}' (status: #{res&.dig('status') || 'error'})")
      end
    end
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

    # Try standard HTTP first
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
      # In WSL without mirrored networking, fallback to Windows curl.exe bridge to reach Windows host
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

# frozen_string_literal: true

require 'net/http'
require 'uri'
require 'json'
require 'singleton'
require_relative 'Util'
require_relative 'TokenLedger'

# Multi-provider cloud and local AI inference engine for [0].
#
# Connects to local Ollama and major cloud inference APIs via OpenAI-compatible endpoints:
# - OpenRouter (Free models router)
# - Google AI Studio (Gemini 2.0 / 1.5)
# - GroqCloud (Ultra-low latency Llama 3.3 70B, Mixtral)
# - Cerebras (Wafer-scale Llama 3.1 70B / 8B)
# - Mistral AI (Mistral Small, Codestral)
# - NVIDIA NIM (Llama 3.1 70B, Mixtral 8x22B)
# - Cohere (Command R / Command R+)
# - Cloudflare Workers AI
#
# Supports persistent database key storage, `.env` file loading, runtime provider
# hotswapping, and automatic failover.
#
# @author [0] Core Team
class CloudInference
  include Singleton

  PROVIDERS = {
    'ollama' => {
      name: 'Ollama (Local)',
      type: :ollama,
      env_key: 'OLLAMA_HOST',
      default_url: 'http://127.0.0.1:11434',
      default_model: 'liquid-lfm',
      recommended_models: %w[liquid-lfm llama3.2 qwen2.5-coder mistral phi3],
      docs: 'https://ollama.com',
      auth_header: nil
    },
    'openrouter' => {
      name: 'OpenRouter',
      type: :openai,
      env_key: 'OPENROUTER_API_KEY',
      endpoint: 'https://openrouter.ai/api/v1/chat/completions',
      default_model: 'liquid/lfm-3-1.7b:free',
      recommended_models: %w[
        liquid/lfm-3-1.7b:free
        baidu/ernie-5.5-flash-preview:free
        nvidia/nemotron-3-ultra-550b-a55b:free
        nvidia/nemotron-3.5-lightning:free
      ],
      docs: 'https://openrouter.ai/openrouter/free',
      extra_headers: {
        'HTTP-Referer' => 'https://extendobot.irc',
        'X-Title' => '[0] IRC Bot'
      }
    },
    'gemini' => {
      name: 'Google AI Studio (Gemini)',
      type: :openai,
      env_key: 'GEMINI_API_KEY',
      alt_env_keys: %w[GOOGLE_API_KEY GEMINI_KEY],
      endpoint: 'https://generativelanguage.googleapis.com/v1beta/openai/chat/completions',
      default_model: 'gemini-3.8-flash',
      recommended_models: %w[gemini-3.8-flash gemini-3.5-flash-lite gemini-flash-latest gemini-pro-latest],
      docs: 'https://aistudio.google.com/apikey'
    },
    'groq' => {
      name: 'GroqCloud',
      type: :openai,
      env_key: 'GROQ_API_KEY',
      endpoint: 'https://api.groq.com/openai/v1/chat/completions',
      default_model: 'openai/gpt-oss-120b',
      recommended_models: %w[openai/gpt-oss-120b qwen/qwen3.8-27b allam-2-7b],
      docs: 'https://console.groq.com/keys'
    },
    'cerebras' => {
      name: 'Cerebras Inference',
      type: :openai,
      env_key: 'CEREBRAS_API_KEY',
      endpoint: 'https://api.cerebras.ai/v1/chat/completions',
      default_model: 'llama3.1-70b',
      recommended_models: %w[llama3.1-70b llama3.1-8b],
      docs: 'https://inference-docs.cerebras.ai/quickstart'
    },
    'mistral' => {
      name: 'Mistral AI',
      type: :openai,
      env_key: 'MISTRAL_API_KEY',
      endpoint: 'https://api.mistral.ai/v1/chat/completions',
      default_model: 'mistral-small-latest',
      recommended_models: %w[mistral-small-latest open-mistral-7b codestral-latest],
      docs: 'https://docs.mistral.ai'
    },
    'nvidia' => {
      name: 'NVIDIA NIM',
      type: :openai,
      env_key: 'NVIDIA_API_KEY',
      endpoint: 'https://integrate.api.nvidia.com/v1/chat/completions',
      default_model: 'meta/llama-3.1-70b-instruct',
      recommended_models: %w[meta/llama-3.1-70b-instruct mistralai/mixtral-8x22b-instruct-v0.1],
      docs: 'https://build.nvidia.com/settings/api-keys'
    },
    'cohere' => {
      name: 'Cohere',
      type: :openai,
      env_key: 'CO_API_KEY',
      alt_env_keys: %w[COHERE_API_KEY],
      endpoint: 'https://api.cohere.com/compatibility/v1/chat/completions',
      default_model: 'command-r-08-2024',
      recommended_models: %w[command-r-08-2024 command-r-plus-08-2024],
      docs: 'https://docs.cohere.com'
    },
    'cloudflare' => {
      name: 'Cloudflare Workers AI',
      type: :cloudflare,
      env_key: 'CLOUDFLARE_API_KEY',
      account_env_key: 'CLOUDFLARE_ACCOUNT_ID',
      default_model: '@cf/meta/llama-3.3-70b-instruct-fp8-fast',
      recommended_models: %w[
        @cf/meta/llama-3.3-70b-instruct-fp8-fast
        @cf/meta/llama-3.2-3b-instruct
        @cf/mistral/mistral-7b-instruct-v0.1
      ],
      docs: 'https://developers.cloudflare.com/workers-ai/'
    }
  }.freeze

  def initialize
    load_env
  end

  # Loads key-value pairs from .env into ENV without overwriting existing environment variables.
  #
  # @param file_path [String, nil] Optional path to .env file
  # @return [Boolean] True if file was loaded, false otherwise
  def load_env(file_path = nil)
    file_path ||= File.expand_path(File.join(__dir__, '..', '.env'))
    return false unless File.exist?(file_path)

    loaded_count = 0
    File.readlines(file_path).each do |line|
      line = line.strip
      next if line.empty? || line.start_with?('#')
      parts = line.split('=', 2)
      next unless parts.length == 2
      key = parts[0].strip
      val = parts[1].strip
      val = val[1..-2] if (val.start_with?('"') && val.end_with?('"')) || (val.start_with?("'") && val.end_with?("'"))
      ENV[key] ||= val
      loaded_count += 1
    end
    loaded_count > 0
  end

  # Retrieves the active API key for a provider.
  # Checks SQLite config first, then falls back to ENV variables.
  #
  # @param provider [String] Provider name (e.g. "openrouter", "groq")
  # @return [String, nil] The API key or nil if not configured
  def get_key(provider)
    prov = provider.to_s.downcase
    return nil unless PROVIDERS.key?(prov)
    return "local" if prov == "ollama"

    # 1. Check SQLite database
    conf = Util::Util.instance.getCollection("extendobot", "config")
    row = conf.find({ 'key' => "ai_key_#{prov}" }).first
    if row && row['val'] && !row['val'].strip.empty?
      return row['val'].strip
    end

    # Handle multi-key pooling for Gemini if configured
    if prov == 'gemini' && ENV['GEMINI_API_KEYS'] && !ENV['GEMINI_API_KEYS'].strip.empty?
      keys = ENV['GEMINI_API_KEYS'].split(',').map(&:strip).reject(&:empty?)
      @gemini_key_idx = ((@gemini_key_idx || -1) + 1) % keys.length
      return keys[@gemini_key_idx]
    end

    # 2. Check primary environment variable
    spec = PROVIDERS[prov]
    primary_env = spec[:env_key]
    val = ENV[primary_env]
    return val.strip if val && !val.strip.empty?

    # 3. Check alternate environment variable keys
    if spec[:alt_env_keys]
      spec[:alt_env_keys].each do |alt|
        val = ENV[alt]
        return val.strip if val && !val.strip.empty?
      end
    end

    nil
  end

  # Sets and persists an API key in the SQLite database.
  #
  # @param provider [String] Provider name
  # @param key [String] The secret API key
  # @return [Boolean]
  def set_key(provider, key)
    prov = provider.to_s.downcase
    return false unless PROVIDERS.key?(prov)

    conf = Util::Util.instance.getCollection("extendobot", "config")
    conf.update_one(
      { 'key' => "ai_key_#{prov}" },
      { '$set' => { 'server' => 'global', 'val' => key.to_s.strip } },
      upsert: true
    )
    # Also update ENV in running process
    spec = PROVIDERS[prov]
    ENV[spec[:env_key]] = key.to_s.strip if spec[:env_key]
    true
  end

  # Deletes an API key from the SQLite database.
  #
  # @param provider [String] Provider name
  # @return [Boolean]
  def delete_key(provider)
    prov = provider.to_s.downcase
    return false unless PROVIDERS.key?(prov)

    conf = Util::Util.instance.getCollection("extendobot", "config")
    conf.delete_one({ 'key' => "ai_key_#{prov}" })
    spec = PROVIDERS[prov]
    ENV.delete(spec[:env_key]) if spec[:env_key]
    true
  end

  # Returns whether a provider is configured and ready to execute queries.
  #
  # @param provider [String] Provider name
  # @return [Boolean]
  def ready?(provider)
    prov = provider.to_s.downcase
    return false unless PROVIDERS.key?(prov)
    return true if prov == 'ollama'

    key = get_key(prov)
    return false if key.nil? || key.empty?

    if prov == 'cloudflare'
      account_id = get_cloudflare_account_id
      return !account_id.nil? && !account_id.empty?
    end

    true
  end

  # Sets the Cloudflare Account ID in SQLite.
  #
  # @param account_id [String] Cloudflare Account ID
  # @return [Boolean]
  def set_cloudflare_account_id(account_id)
    conf = Util::Util.instance.getCollection("extendobot", "config")
    conf.update_one(
      { 'key' => 'ai_cloudflare_account_id' },
      { '$set' => { 'server' => 'global', 'val' => account_id.to_s.strip } },
      upsert: true
    )
    ENV['CLOUDFLARE_ACCOUNT_ID'] = account_id.to_s.strip
    true
  end

  # Retrieves Cloudflare Account ID from database or environment.
  #
  # @return [String, nil]
  def get_cloudflare_account_id
    conf = Util::Util.instance.getCollection("extendobot", "config")
    row = conf.find({ 'key' => 'ai_cloudflare_account_id' }).first
    if row && row['val'] && !row['val'].strip.empty?
      return row['val'].strip
    end
    val = ENV['CLOUDFLARE_ACCOUNT_ID']
    val && !val.strip.empty? ? val.strip : nil
  end

  # Returns a masked string representation of a secret key (e.g. "sk-or-...a81f").
  #
  # @param key [String, nil] The raw secret key
  # @return [String] Masked representation
  def mask_key(key)
    return "[NOT SET]" if key.nil? || key.empty?
    return "[LOCAL]" if key == "local"
    return "********" if key.length < 10

    prefix = key[0..4]
    suffix = key[-4..]
    "#{prefix}...#{suffix}"
  end

  # Returns status summary of all providers, including ready status and masked keys.
  #
  # @return [Array<Hash>]
  def provider_statuses
    PROVIDERS.map do |prov_id, spec|
      is_ready = ready?(prov_id)
      key = get_key(prov_id)
      {
        id: prov_id,
        name: spec[:name],
        ready: is_ready,
        masked_key: mask_key(key),
        default_model: spec[:default_model],
        docs: spec[:docs]
      }
    end
  end

  # Sends a chat completion query to the specified provider.
  #
  # @param provider [String] Provider name ("ollama", "openrouter", "groq", etc.)
  # @param model [String] Target model identifier
  # @param messages [Array<Hash>] Conversation messages with `role` and `content`
  # @param options [Hash] Generation options (temperature, max_tokens, etc.)
  # @return [Array(Boolean, String, Hash)] [success, content_or_error, metadata]
  def chat(provider, model, messages, options = {})
    prov = provider.to_s.downcase
    spec = PROVIDERS[prov]
    return [false, "unknown AI provider '#{provider}'", {}] unless spec

    unless ready?(prov)
      return [false, "provider '#{prov}' is not configured (missing #{spec[:env_key]})", {}]
    end

    success, content_or_error, meta = case spec[:type]
    when :ollama
      chat_ollama(model, messages, options)
    when :openai
      chat_openai_compatible(prov, spec, model, messages, options)
    when :cloudflare
      chat_cloudflare(model, messages, options)
    else
      [false, "unsupported provider type for '#{prov}'", {}]
    end

    meta ||= {}

    # Audit token usage in TokenLedger
    begin
      usage = meta[:usage] || {}
      prompt_tok = usage['prompt_tokens'] || estimate_tokens(messages.map { |m| m[:content] || m['content'] }.join(" "))
      compl_tok = usage['completion_tokens'] || (success ? estimate_tokens(content_or_error) : 0)
      tot_tok = usage['total_tokens'] || (prompt_tok + compl_tok)

      status_str = if success
                     'success'
                   elsif meta[:error_code] == 429
                     'rate_limited'
                   else
                     "error_#{meta[:error_code] || 'generic'}"
                   end

      TokenLedger.instance.record(
        server: options[:server] || 'global',
        channel: options[:channel] || 'pm',
        user: options[:user] || 'system',
        provider: prov,
        model: model,
        prompt_tokens: prompt_tok,
        completion_tokens: compl_tok,
        total_tokens: tot_tok,
        status: status_str
      )
    rescue => e
      puts "[CloudInference] Ledger logging error: #{e}"
    end

    [success, content_or_error, meta]
  end

  # Estimates token count from text using standard 3.8 chars/token ratio.
  #
  # @param text [String, nil] Input text
  # @return [Integer] Estimated tokens
  def estimate_tokens(text)
    return 0 if text.nil? || text.empty?
    (text.length / 3.8).ceil
  end

  # Extracts thinking/reasoning blocks and strips <think> tags from text content.
  #
  # @param content [String, nil] Raw text response
  # @param reasoning [String, nil] Explicit reasoning field from API
  # @return [Array(String, String|nil)] Cleaned content and thought text
  def extract_thinking(content, reasoning = nil)
    clean_content = content ? content.dup : ""
    found_thought = reasoning ? reasoning.to_s.strip : nil

    if clean_content =~ %r{<think>(.*?)</think>}m
      found_thought ||= $1.strip
      clean_content = clean_content.gsub(%r{<think>.*?</think>}m, '').strip
    elsif clean_content =~ %r{<think>(.*)\z}m
      found_thought ||= $1.strip
      clean_content = clean_content.sub(%r{<think>.*?\z}m, '').strip
    end

    found_thought = nil if found_thought && found_thought.empty?
    [clean_content.strip, found_thought]
  end

  private

  # Executes a query against local Ollama.
  def chat_ollama(model, messages, options)
    base_url = ENV['OLLAMA_HOST'] || "http://127.0.0.1:11434"
    base_url = "http://#{base_url}" unless base_url.start_with?("http")
    url = "#{base_url}/api/chat"

    payload = {
      model: model,
      messages: messages,
      stream: false,
      options: {
        temperature: options[:temperature] || 0.7,
        num_predict: options[:max_tokens] || 384
      }
    }
    payload[:tools] = options[:tools] if options[:tools] && !options[:tools].empty?

    begin
      uri = URI(url)
      http = Net::HTTP.new(uri.host, uri.port)
      http.open_timeout = 3.0
      http.read_timeout = 120.0

      req = Net::HTTP::Post.new(uri.path, { 'Content-Type' => 'application/json' })
      req.body = JSON.generate(payload)
      res = http.request(req)

      if res.is_a?(Net::HTTPSuccess)
        data = JSON.parse(res.body)
        raw_content = data.dig('message', 'content')
        raw_thought = data.dig('message', 'thinking') || data.dig('message', 'reasoning')
        tool_calls = data.dig('message', 'tool_calls')
        content, thought = extract_thinking(raw_content, raw_thought)
        if (!content.empty?) || (thought && !thought.empty?) || (tool_calls && !tool_calls.empty?)
          meta = { provider: 'ollama', model: model }
          meta[:thinking] = thought if thought
          meta[:tool_calls] = tool_calls if tool_calls
          return [true, content, meta]
        end
      end

      # Fallback to /api/generate
      gen_url = "#{base_url}/api/generate"
      gen_uri = URI(gen_url)
      system_msg = messages.detect { |m| m[:role] == 'system' || m['role'] == 'system' }
      last_user = messages.reverse.detect { |m| m[:role] == 'user' || m['role'] == 'user' }
      gen_payload = {
        model: model,
        prompt: last_user ? (last_user[:content] || last_user['content']) : "",
        system: system_msg ? (system_msg[:content] || system_msg['content']) : nil,
        stream: false,
        options: {
          temperature: options[:temperature] || 0.7,
          num_predict: options[:max_tokens] || 384
        }
      }
      gen_req = Net::HTTP::Post.new(gen_uri.path, { 'Content-Type' => 'application/json' })
      gen_req.body = JSON.generate(gen_payload)
      gen_res = http.request(gen_req)

      if gen_res.is_a?(Net::HTTPSuccess)
        gen_data = JSON.parse(gen_res.body)
        raw_content = gen_data['response']
        raw_thought = gen_data['thinking'] || gen_data['reasoning']
        content, thought = extract_thinking(raw_content, raw_thought)
        if (!content.empty?) || (thought && !thought.empty?)
          meta = { provider: 'ollama', model: model }
          meta[:thinking] = thought if thought
          return [true, content, meta]
        end
      end

      [false, "Ollama returned empty response (HTTP #{res.code})", {}]
    rescue Errno::ECONNREFUSED, Net::OpenTimeout => e
      # Fallback to Windows curl if running under WSL
      if File.exist?("/mnt/c/Windows/System32/curl.exe")
        target_url = "http://127.0.0.1:11434/api/chat"
        cmd = [
          "/mnt/c/Windows/System32/curl.exe", "-s", "-X", "POST", target_url,
          "-H", "Content-Type: application/json",
          "-d", JSON.generate(payload)
        ]
        out = IO.popen(cmd, &:read)
        data = JSON.parse(out) rescue nil
        raw_content = data&.dig('message', 'content')
        raw_thought = data&.dig('message', 'thinking') || data&.dig('message', 'reasoning')
        content, thought = extract_thinking(raw_content, raw_thought)
        if (!content.empty?) || (thought && !thought.empty?)
          meta = { provider: 'ollama', model: model }
          meta[:thinking] = thought if thought
          return [true, content, meta]
        end
      end
      [false, "Could not connect to Ollama daemon (#{e.message})", {}]
    rescue => e
      [false, "Ollama request error: #{e.message}", {}]
    end
  end

  # Executes a chat query against any OpenAI-compatible cloud endpoint.
  def chat_openai_compatible(prov_id, spec, model, messages, options)
    endpoint = spec[:endpoint]
    key = get_key(prov_id)
    return [false, "missing API key for #{spec[:name]}", {}] if key.nil? || key.empty?

    # Standardize messages format (including tool calls and tool responses)
    formatted_messages = messages.map do |m|
      msg = { role: (m[:role] || m['role']).to_s }
      content = m[:content] || m['content']
      msg[:content] = content.to_s unless content.nil? && (m[:tool_calls] || m['tool_calls'])

      tc = m[:tool_calls] || m['tool_calls']
      msg[:tool_calls] = tc if tc

      tcid = m[:tool_call_id] || m['tool_call_id']
      msg[:tool_call_id] = tcid.to_s if tcid

      tname = m[:name] || m['name']
      msg[:name] = tname.to_s if tname

      msg
    end

    payload = {
      model: model,
      messages: formatted_messages,
      temperature: options[:temperature] || 0.7,
      max_tokens: options[:max_tokens] || 512
    }

    if options[:tools] && !options[:tools].empty?
      payload[:tools] = options[:tools]
      payload[:tool_choice] = options[:tool_choice] || 'auto'
    end

    uri = URI(endpoint)
    begin
      http = Net::HTTP.new(uri.host, uri.port)
      http.use_ssl = (uri.scheme == 'https')
      http.open_timeout = 8.0
      http.read_timeout = 90.0

      req = Net::HTTP::Post.new(uri.request_uri)
      req['Content-Type'] = 'application/json'
      req['User-Agent'] = '[0] IRC Daemon / extendobot 1.0'
      req['Authorization'] = "Bearer #{key}"

      # Apply provider-specific headers (e.g. OpenRouter attribution headers)
      if spec[:extra_headers]
        spec[:extra_headers].each { |h, v| req[h] = v }
      end

      req.body = JSON.generate(payload)
      res = http.request(req)

      if res.is_a?(Net::HTTPSuccess)
        data = JSON.parse(res.body)
        msg_obj = data.dig('choices', 0, 'message') || {}
        raw_content = msg_obj['content']
        raw_thought = msg_obj['reasoning_content'] || msg_obj['reasoning'] || data.dig('choices', 0, 'reasoning')
        tool_calls = msg_obj['tool_calls']
        content, thought = extract_thinking(raw_content, raw_thought)

        if (!content.empty?) || (thought && !thought.empty?) || (tool_calls && !tool_calls.empty?)
          usage = data['usage'] || {}
          meta = { provider: prov_id, model: model, usage: usage }
          meta[:thinking] = thought if thought
          meta[:tool_calls] = tool_calls if tool_calls
          return [true, content, meta]
        else
          return [false, "#{spec[:name]} returned empty content", {}]
        end
      elsif res.code == '429'
        return [false, "#{spec[:name]} rate limit reached (HTTP 429)", { error_code: 429 }]
      elsif res.code == '401' || res.code == '403'
        return [false, "#{spec[:name]} authentication failed (HTTP #{res.code}) - check your API key", { error_code: res.code.to_i }]
      else
        body_snippet = res.body.to_s.slice(0, 200)
        return [false, "#{spec[:name]} error: HTTP #{res.code} (#{body_snippet})", { error_code: res.code.to_i }]
      end
    rescue Net::OpenTimeout, Net::ReadTimeout => e
      [false, "#{spec[:name]} request timed out (#{e.message})", { timeout: true }]
    rescue => e
      [false, "#{spec[:name]} connection error: #{e.message}", {}]
    end
  end

  # Executes a query against Cloudflare Workers AI.
  def chat_cloudflare(model, messages, options)
    account_id = get_cloudflare_account_id
    key = get_key('cloudflare')

    return [false, "missing CLOUDFLARE_ACCOUNT_ID", {}] if account_id.nil? || account_id.empty?
    return [false, "missing CLOUDFLARE_API_KEY", {}] if key.nil? || key.empty?

    endpoint = "https://api.cloudflare.com/client/v4/accounts/#{account_id}/ai/v1/chat/completions"
    spec = PROVIDERS['cloudflare']

    chat_openai_compatible('cloudflare', spec.merge(endpoint: endpoint), model, messages, options)
  end
end

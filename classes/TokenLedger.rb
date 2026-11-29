# frozen_string_literal: true

require 'singleton'
require 'time'
require_relative 'Util'

# Token usage ledger and quota tracker for local and cloud AI inference.
#
# Tracks per-request prompt, completion, and total tokens in SQLite table `ai_usage_ledger`.
# Enforces configurable daily and monthly cycles, tracks rate-limit cooldowns,
# and provides automatic provider rotation when quotas are reached.
#
# @author [0] Core Team
class TokenLedger
  include Singleton

  DEFAULT_QUOTAS = {
    'groq' => { daily_tokens: 500_000, daily_requests: 14_400, monthly_tokens: 0 },
    'openrouter' => { daily_tokens: 0, daily_requests: 200, monthly_tokens: 0 },
    'gemini' => { daily_tokens: 1_000_000, daily_requests: 1_500, monthly_tokens: 0 },
    'cerebras' => { daily_tokens: 1_000_000, daily_requests: 14_400, monthly_tokens: 0 },
    'mistral' => { daily_tokens: 150_000, daily_requests: 1_000, monthly_tokens: 0 },
    'nvidia' => { daily_tokens: 100_000, daily_requests: 500, monthly_tokens: 0 },
    'cohere' => { daily_tokens: 100_000, daily_requests: 1_000, monthly_tokens: 0 },
    'cloudflare' => { daily_tokens: 100_000, daily_requests: 1_000, monthly_tokens: 0 },
    'ollama' => { daily_tokens: 0, daily_requests: 0, monthly_tokens: 0 } # 0 = unlimited
  }.freeze

  def initialize
    @db = Util::Util.instance.instance_variable_get(:@db)
    seed_default_quotas
  end

  # Seeds default provider quotas into `ai_quotas` if not already present.
  #
  # @return [void]
  def seed_default_quotas
    DEFAULT_QUOTAS.each do |prov, q|
      @db.execute(
        "INSERT OR IGNORE INTO ai_quotas (provider, daily_tokens, daily_requests, monthly_tokens, paused, cooldown_until) VALUES (?, ?, ?, ?, 0, 0)",
        [prov, q[:daily_tokens], q[:daily_requests], q[:monthly_tokens]]
      )
    end
  rescue => e
    puts "[TokenLedger] Seeding quotas error: #{e}"
  end

  # Records an inference query and token consumption to the ledger.
  # Automatically detects HTTP 429 rate-limiting and initiates cooldown.
  #
  # @param server [String] IRC server key
  # @param channel [String] IRC channel or PM
  # @param user [String] Nickname of user who prompted
  # @param provider [String] Provider identifier ("groq", "openrouter", etc.)
  # @param model [String] Model name
  # @param prompt_tokens [Integer] Prompt token count
  # @param completion_tokens [Integer] Completion token count
  # @param total_tokens [Integer] Total token count
  # @param cost [Float] Optional cost estimate in USD
  # @param status [String] Status ("success", "rate_limited", "error")
  # @return [Integer] Inserted record ID
  def record(server:, channel:, user:, provider:, model:, prompt_tokens: 0, completion_tokens: 0, total_tokens: 0, cost: 0.0, status: 'success')
    prov = provider.to_s.downcase
    now = Time.now.to_i

    # Auto-calculate total if omitted
    tot = total_tokens.to_i > 0 ? total_tokens.to_i : (prompt_tokens.to_i + completion_tokens.to_i)

    @db.execute(
      <<~SQL,
        INSERT INTO ai_usage_ledger
          (timestamp, server, channel, user, provider, model, prompt_tokens, completion_tokens, total_tokens, cost, status)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
      SQL
      [now, server.to_s, channel.to_s, user.to_s, prov, model.to_s, prompt_tokens.to_i, completion_tokens.to_i, tot, cost.to_f, status.to_s]
    )

    # If rate-limited (HTTP 429) or missing model (HTTP 404), place provider in cooldown
    if status == 'rate_limited' || status.to_s.include?('429')
      trigger_cooldown(prov, 3600, reason: "HTTP 429 Rate Limit")
    elsif status.to_s.include?('404')
      trigger_cooldown(prov, 600, reason: "HTTP 404 Model Not Found")
    end

    @db.last_insert_row_id
  rescue => e
    puts "[TokenLedger] Record error: #{e}"
    nil
  end

  # Checks whether a provider is eligible to receive queries in rotation.
  #
  # @param provider [String] Provider name
  # @return [Boolean] True if provider is ready and has remaining quota
  def available_for_rotation?(provider)
    prov = provider.to_s.downcase
    return true if prov == 'ollama' # Local Ollama is always available

    quota_row = @db.get_first_row("SELECT * FROM ai_quotas WHERE provider = ?", prov)
    return true unless quota_row

    # 1. Check if manually paused
    return false if quota_row['paused'].to_i == 1

    # 2. Check if currently cooling down from a 429 or threshold breach
    now = Time.now.to_i
    return false if quota_row['cooldown_until'].to_i > now

    # 3. Check daily token limit
    daily_limit = quota_row['daily_tokens'].to_i
    if daily_limit > 0
      used = get_provider_daily_tokens(prov)
      return false if used >= daily_limit
    end

    # 4. Check daily request limit
    daily_req_limit = quota_row['daily_requests'].to_i
    if daily_req_limit > 0
      reqs = get_provider_daily_requests(prov)
      return false if reqs >= daily_req_limit
    end

    true
  rescue => e
    puts "[TokenLedger] available_for_rotation? error: #{e}"
    true
  end

  # Selects the next available provider when the current one is exhausted or in cooldown.
  #
  # @param current [String] Current provider that failed or exceeded quota
  # @param boost [Boolean] Whether selecting for power-boost mode
  # @return [Array(String, String)] [next_provider, default_model]
  def next_rotation_provider(current: nil, boost: false)
    # Priority list of cloud providers (verified active providers prioritized)
    candidates = %w[groq cloudflare cohere openrouter gemini cerebras mistral nvidia]
    candidates.delete(current.to_s.downcase) if current

    # Pick first ready and unexhausted cloud provider
    candidates.each do |cand|
      if CloudInference.instance.ready?(cand) && available_for_rotation?(cand)
        spec = CloudInference::PROVIDERS[cand]
        return [cand, spec[:default_model]]
      end
    end

    # Ultimate fallback is local Ollama
    ['ollama', CloudInference::PROVIDERS['ollama'][:default_model]]
  end

  # Triggers a temporary cooldown period for a provider.
  #
  # @param provider [String] Provider name
  # @param seconds [Integer] Duration of cooldown in seconds (default: 3600 = 1 hour)
  # @param reason [String, nil] Optional diagnostic reason
  # @return [void]
  def trigger_cooldown(provider, seconds = 3600, reason: nil)
    prov = provider.to_s.downcase
    cooldown_time = Time.now.to_i + seconds
    @db.execute(
      "UPDATE ai_quotas SET cooldown_until = ? WHERE provider = ?",
      [cooldown_time, prov]
    )
    puts "[TokenLedger] Provider '#{prov}' entered cooldown until #{Time.at(cooldown_time)} (#{reason || 'quota/rate-limit'})"
  end

  # Resets cooldown and clears temporary suspension for a provider.
  #
  # @param provider [String] Provider name
  # @return [void]
  def reset_cooldown(provider)
    prov = provider.to_s.downcase
    @db.execute(
      "UPDATE ai_quotas SET cooldown_until = 0 WHERE provider = ?",
      [prov]
    )
  end

  # Pauses a provider, removing it from automatic rotation.
  #
  # @param provider [String] Provider name
  # @return [void]
  def pause(provider)
    prov = provider.to_s.downcase
    @db.execute("UPDATE ai_quotas SET paused = 1 WHERE provider = ?", [prov])
  end

  # Resumes a paused provider, restoring it to automatic rotation.
  #
  # @param provider [String] Provider name
  # @return [void]
  def resume(provider)
    prov = provider.to_s.downcase
    @db.execute("UPDATE ai_quotas SET paused = 0, cooldown_until = 0 WHERE provider = ?", [prov])
  end

  # Sets or updates quota limits for a provider.
  #
  # @param provider [String] Provider name
  # @param type [Symbol, String] :daily_tokens, :daily_requests, or :monthly_tokens
  # @param limit [Integer] Limit amount (0 to remove limit)
  # @return [Boolean]
  def set_quota(provider, type, limit)
    prov = provider.to_s.downcase
    col = case type.to_s.downcase
          when 'tokens', 'daily_tokens' then 'daily_tokens'
          when 'requests', 'daily_requests' then 'daily_requests'
          when 'monthly', 'monthly_tokens' then 'monthly_tokens'
          else return false
          end

    @db.execute(
      "INSERT INTO ai_quotas (provider, #{col}) VALUES (?, ?) ON CONFLICT(provider) DO UPDATE SET #{col} = excluded.#{col}",
      [prov, limit.to_i]
    )
    true
  end

  # Returns detailed daily usage summary for all providers or a specific provider.
  #
  # @param provider [String, nil] Optional provider filter
  # @param date [Time] UTC date (defaults to today)
  # @return [Array<Hash>] Usage stats per provider
  def daily_summary(provider = nil, date = Time.now.utc)
    start_of_day = Time.utc(date.year, date.month, date.day).to_i

    sql = <<~SQL
      SELECT
        provider,
        COUNT(*) AS requests,
        SUM(prompt_tokens) AS prompt_tokens,
        SUM(completion_tokens) AS completion_tokens,
        SUM(total_tokens) AS total_tokens,
        SUM(CASE WHEN status != 'success' THEN 1 ELSE 0 END) AS errors
      FROM ai_usage_ledger
      WHERE timestamp >= ?
    SQL
    params = [start_of_day]

    if provider
      sql += " AND provider = ?"
      params << provider.to_s.downcase
    end

    sql += " GROUP BY provider ORDER BY total_tokens DESC"

    rows = @db.execute(sql, params)
    rows.map do |r|
      prov = r['provider']
      q_row = @db.get_first_row("SELECT * FROM ai_quotas WHERE provider = ?", prov) || {}

      daily_token_quota = q_row['daily_tokens'].to_i
      daily_req_quota = q_row['daily_requests'].to_i

      tot_tok = r['total_tokens'].to_i
      tot_req = r['requests'].to_i

      pct_tok = daily_token_quota > 0 ? (tot_tok.to_f / daily_token_quota * 100.0).round(1) : nil
      pct_req = daily_req_quota > 0 ? (tot_req.to_f / daily_req_quota * 100.0).round(1) : nil

      {
        provider: prov,
        requests: tot_req,
        prompt_tokens: r['prompt_tokens'].to_i,
        completion_tokens: r['completion_tokens'].to_i,
        total_tokens: tot_tok,
        errors: r['errors'].to_i,
        token_quota: daily_token_quota,
        request_quota: daily_req_quota,
        pct_tokens: pct_tok,
        pct_requests: pct_req,
        paused: q_row['paused'].to_i == 1,
        cooling_down: q_row['cooldown_until'].to_i > Time.now.to_i,
        cooldown_remaining_min: [((q_row['cooldown_until'].to_i - Time.now.to_i) / 60.0).ceil, 0].max
      }
    end
  end

  # Returns detailed monthly usage summary for all providers.
  #
  # @param date [Time] UTC date
  # @return [Array<Hash>]
  def monthly_summary(date = Time.now.utc)
    start_of_month = Time.utc(date.year, date.month, 1).to_i

    sql = <<~SQL
      SELECT
        provider,
        COUNT(*) AS requests,
        SUM(prompt_tokens) AS prompt_tokens,
        SUM(completion_tokens) AS completion_tokens,
        SUM(total_tokens) AS total_tokens
      FROM ai_usage_ledger
      WHERE timestamp >= ?
      GROUP BY provider
      ORDER BY total_tokens DESC
    SQL

    rows = @db.execute(sql, [start_of_month])
    rows.map do |r|
      {
        provider: r['provider'],
        requests: r['requests'].to_i,
        prompt_tokens: r['prompt_tokens'].to_i,
        completion_tokens: r['completion_tokens'].to_i,
        total_tokens: r['total_tokens'].to_i
      }
    end
  end

  # Returns top users by token consumption in the current daily cycle.
  #
  # @param limit [Integer] Maximum users to return
  # @param date [Time] UTC date
  # @return [Array<Hash>]
  def top_users(limit = 5, date = Time.now.utc)
    start_of_day = Time.utc(date.year, date.month, date.day).to_i

    sql = <<~SQL
      SELECT
        user,
        COUNT(*) AS requests,
        SUM(total_tokens) AS total_tokens
      FROM ai_usage_ledger
      WHERE timestamp >= ?
      GROUP BY user
      ORDER BY total_tokens DESC
      LIMIT ?
    SQL

    @db.execute(sql, [start_of_day, limit.to_i]).map do |r|
      {
        user: r['user'],
        requests: r['requests'].to_i,
        total_tokens: r['total_tokens'].to_i
      }
    end
  end

  # Returns quota and rotation status for all supported providers.
  #
  # @return [Array<Hash>]
  def quota_statuses
    now = Time.now.to_i
    start_of_day = Time.utc(Time.now.utc.year, Time.now.utc.month, Time.now.utc.day).to_i

    CloudInference::PROVIDERS.keys.map do |prov|
      q_row = @db.get_first_row("SELECT * FROM ai_quotas WHERE provider = ?", prov) || {}
      usage_row = @db.get_first_row(
        "SELECT COUNT(*) AS reqs, SUM(total_tokens) AS toks FROM ai_usage_ledger WHERE provider = ? AND timestamp >= ?",
        [prov, start_of_day]
      ) || {}

      daily_tokens = usage_row['toks'].to_i
      daily_reqs = usage_row['reqs'].to_i

      token_quota = q_row['daily_tokens'].to_i
      req_quota = q_row['daily_requests'].to_i

      is_paused = q_row['paused'].to_i == 1
      is_cooling = q_row['cooldown_until'].to_i > now
      cool_min = is_cooling ? ((q_row['cooldown_until'].to_i - now) / 60.0).ceil : 0

      pct_tok = token_quota > 0 ? (daily_tokens.to_f / token_quota * 100.0).round(1) : nil
      pct_req = req_quota > 0 ? (daily_reqs.to_f / req_quota * 100.0).round(1) : nil

      is_exhausted = (token_quota > 0 && daily_tokens >= token_quota) || (req_quota > 0 && daily_reqs >= req_quota)
      in_rotation = !is_paused && !is_cooling && !is_exhausted && CloudInference.instance.ready?(prov)

      {
        provider: prov,
        name: CloudInference::PROVIDERS[prov][:name],
        in_rotation: in_rotation,
        ready: CloudInference.instance.ready?(prov),
        paused: is_paused,
        cooling_down: is_cooling,
        cooldown_remaining_min: cool_min,
        exhausted: is_exhausted,
        daily_tokens: daily_tokens,
        token_quota: token_quota,
        pct_tokens: pct_tok,
        daily_requests: daily_reqs,
        request_quota: req_quota,
        pct_requests: pct_req
      }
    end
  end

  private

  def get_provider_daily_tokens(prov)
    start_of_day = Time.utc(Time.now.utc.year, Time.now.utc.month, Time.now.utc.day).to_i
    row = @db.get_first_row(
      "SELECT SUM(total_tokens) AS toks FROM ai_usage_ledger WHERE provider = ? AND timestamp >= ?",
      [prov, start_of_day]
    )
    row ? row['toks'].to_i : 0
  end

  def get_provider_daily_requests(prov)
    start_of_day = Time.utc(Time.now.utc.year, Time.now.utc.month, Time.now.utc.day).to_i
    row = @db.get_first_row(
      "SELECT COUNT(*) AS cnt FROM ai_usage_ledger WHERE provider = ? AND timestamp >= ?",
      [prov, start_of_day]
    )
    row ? row['cnt'].to_i : 0
  end
end

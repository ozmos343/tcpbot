# frozen_string_literal: true

require 'net/http'
require 'uri'
require 'json'
require 'singleton'
require_relative 'CloudInference'

# Thin HTTP ledger & quota client backed by 343-harness (`GET /usage`, `GET /quota`,
# `POST /quota/action`). Eliminates double bookkeeping and keeps the SQLite ledger
# owned exclusively by 343-harness.
class TokenLedger
  include Singleton

  # No-op: 343-harness records every completion directly into its SQLite ledger.
  def record(**_kwargs)
    nil
  end

  # Rotation and quota gating are enforced server-side by 343-harness.
  def available_for_rotation?(_provider)
    true
  end

  # Rotation is decided inside 343-harness; this always answers the auto-routing sentinel for legacy callers.
  # @return [Array(String, String)] ['harness', 'auto']
  def next_rotation_provider(current: nil, boost: false)
    ['harness', 'auto']
  end

  # No-op: cooldowns are enforced server-side by 343-harness; kept so legacy call sites need no branching.
  def trigger_cooldown(_provider, _seconds = 3600, reason: nil)
    nil
  end

  # Asks the harness to clear a provider cooldown (quota action 'reset').
  # @param provider [String] live provider name
  # @return [Hash, nil] harness response, nil on failure
  def reset_cooldown(provider)
    post_quota_action(provider: provider, action: 'reset')
  end

  # Asks the harness to drain a provider from rotation (quota action 'pause').
  # @param provider [String]
  # @return [Hash, nil]
  def pause(provider)
    post_quota_action(provider: provider, action: 'pause')
  end

  # Asks the harness to return a provider to rotation (quota action 'resume').
  # @param provider [String]
  # @return [Hash, nil]
  def resume(provider)
    post_quota_action(provider: provider, action: 'resume')
  end

  # @param provider [String]
  # @param type [String, Symbol] quota kind (e.g. tokens/requests)
  # @param limit [Integer] 0 means unlimited
  # @return [Boolean] true only when the harness confirms
  def set_quota(provider, type, limit)
    res = post_quota_action(
      provider: provider,
      action: 'set_quota',
      quota_type: type.to_s,
      limit: limit.to_i
    )
    res && res['ok'] == true
  end

  # Queries GET /usage?period=daily from 343-harness.
  def daily_summary(provider = nil, _date = nil)
    path = '/usage?period=daily'
    path += "&provider=#{URI.encode_www_form_component(provider.to_s.downcase)}" if provider
    data = get_json(path)
    return [] unless data && data['daily'].is_a?(Array)

    data['daily'].map do |r|
      {
        provider: r['provider'].to_s,
        requests: r['requests'].to_i,
        prompt_tokens: r['prompt_tokens'].to_i,
        completion_tokens: r['completion_tokens'].to_i,
        total_tokens: r['total_tokens'].to_i,
        errors: r['errors'].to_i,
        token_quota: r['token_quota'].to_i,
        request_quota: r['request_quota'].to_i,
        pct_tokens: r['pct_tokens'],
        pct_requests: r['pct_requests'],
        paused: !!r['paused'],
        cooling_down: !!r['cooling_down'],
        cooldown_remaining_min: (r['cooldown_remaining_secs'].to_i / 60.0).ceil
      }
    end
  end

  # Queries GET /usage?period=monthly from 343-harness.
  def monthly_summary(_date = nil)
    data = get_json('/usage?period=monthly')
    return [] unless data && data['monthly'].is_a?(Array)

    data['monthly'].map do |r|
      {
        provider: r['provider'].to_s,
        requests: r['requests'].to_i,
        prompt_tokens: r['prompt_tokens'].to_i,
        completion_tokens: r['completion_tokens'].to_i,
        total_tokens: r['total_tokens'].to_i
      }
    end
  end

  # Per-user ranking is not exposed by the harness usage API; returns empty rather than fabricating a leaderboard.
  # @return [Array] always empty
  def top_users(_limit = 5, _date = nil)
    []
  end

  # Queries GET /quota from 343-harness.
  def quota_statuses
    data = get_json('/quota')
    return [] unless data && data['quotas'].is_a?(Array)

    data['quotas'].map do |r|
      {
        provider: r['provider'].to_s,
        name: r['provider'].to_s,
        in_rotation: !!r['in_rotation'],
        ready: !!r['ready'],
        paused: !!r['paused'],
        cooling_down: !!r['cooling_down'],
        cooldown_remaining_min: (r['cooldown_remaining_secs'].to_i / 60.0).ceil,
        exhausted: !!r['exhausted'],
        daily_tokens: r['daily_tokens'].to_i,
        token_quota: r['token_quota'].to_i,
        pct_tokens: r['pct_tokens'],
        daily_requests: r['daily_requests'].to_i,
        request_quota: r['request_quota'].to_i,
        pct_requests: r['pct_requests']
      }
    end
  end

  private

  # Authenticated harness GET with short timeouts; failures log and return nil so IRC commands degrade to a message, not an exception.
  # @param path [String] path + query on the harness base URL
  # @return [Hash, nil]
  def get_json(path)
    base = CloudInference.instance.harness_url
    tok = CloudInference.instance.harness_token
    uri = URI("#{base}#{path}")

    http = Net::HTTP.new(uri.host, uri.port)
    http.use_ssl = (uri.scheme == 'https')
    http.open_timeout = 3.0
    http.read_timeout = 8.0

    req = Net::HTTP::Get.new(uri.request_uri)
    req['Authorization'] = "Bearer #{tok}" if tok
    res = http.request(req)
    return nil unless res.is_a?(Net::HTTPSuccess)

    JSON.parse(res.body)
  rescue => e
    puts "[TokenLedger] Harness GET #{path} failed: #{e.message}"
    nil
  end

  # Authenticated harness POST to /quota/action; same fail-soft contract as {#get_json}.
  # @param payload [Hash] JSON body
  # @return [Hash, nil]
  def post_quota_action(payload)
    base = CloudInference.instance.harness_url
    tok = CloudInference.instance.harness_token
    uri = URI("#{base}/quota/action")

    http = Net::HTTP.new(uri.host, uri.port)
    http.use_ssl = (uri.scheme == 'https')
    http.open_timeout = 3.0
    http.read_timeout = 8.0

    req = Net::HTTP::Post.new(uri.request_uri)
    req['Content-Type'] = 'application/json'
    req['Authorization'] = "Bearer #{tok}" if tok
    req.body = JSON.generate(payload)
    res = http.request(req)
    return nil unless res.is_a?(Net::HTTPSuccess)

    JSON.parse(res.body)
  rescue => e
    puts "[TokenLedger] Harness POST /quota/action failed: #{e.message}"
    nil
  end
end

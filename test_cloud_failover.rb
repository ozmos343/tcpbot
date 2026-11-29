# frozen_string_literal: true

require_relative 'classes/Util'
require_relative 'classes/CloudInference'
require_relative 'classes/TokenLedger'
require_relative 'classes/SessionManager'

puts "=== TESTING CLOUD INFERENCE & FAILOVER ==="

ci = CloudInference.instance
tl = TokenLedger.instance

puts "1. Provider readiness:"
puts "   groq ready? #{ci.ready?('groq')} | in rotation? #{tl.available_for_rotation?('groq')}"
puts "   cloudflare ready? #{ci.ready?('cloudflare')} | in rotation? #{tl.available_for_rotation?('cloudflare')}"
puts "   cohere ready? #{ci.ready?('cohere')} | in rotation? #{tl.available_for_rotation?('cohere')}"

# 2. Test Groq live
puts "\n2. Testing Groq live with openai/gpt-oss-120b..."
ok, ans, meta = ci.chat('groq', 'openai/gpt-oss-120b', [{ role: 'user', content: 'say pong' }])
puts "   Groq result: ok=#{ok}, ans='#{ans}', thinking=#{meta[:thinking] ? 'yes' : 'no'}"
raise "Groq chat failed: #{ans}" unless ok

# 3. Test Cloudflare live
puts "\n3. Testing Cloudflare live with @cf/meta/llama-3.3-70b-instruct-fp8-fast..."
ok, ans, meta = ci.chat('cloudflare', '@cf/meta/llama-3.3-70b-instruct-fp8-fast', [{ role: 'user', content: 'say pong' }])
puts "   Cloudflare result: ok=#{ok}, ans='#{ans}'"
raise "Cloudflare chat failed: #{ans}" unless ok

# 4. Test Cohere live
puts "\n4. Testing Cohere live with command-r-08-2024..."
ok, ans, meta = ci.chat('cohere', 'command-r-08-2024', [{ role: 'user', content: 'say pong' }])
puts "   Cohere result: ok=#{ok}, ans='#{ans}'"
raise "Cohere chat failed: #{ans}" unless ok

# 5. Test cascading failover simulation
puts "\n5. Testing cascading failover simulation..."
bad_provider = 'groq'
bad_model = 'llama-3.3-70b-versatile'
messages = [{ role: 'user', content: 'say failover works' }]

# First try bad model
success, answer, meta = ci.chat(bad_provider, bad_model, messages)
puts "   Initial call (#{bad_provider}:#{bad_model}): success=#{success}, error='#{answer}'"
raise "Bad model unexpectedly succeeded" if success

# Now simulate cascading failover logic
attempted = [bad_provider.to_s.downcase]
failover_priority = %w[groq cloudflare cohere openrouter gemini cerebras mistral nvidia ollama]
failover_winner = nil

failover_priority.each do |cand_prov|
  break if success
  next if attempted.include?(cand_prov)
  next unless ci.ready?(cand_prov)
  next unless tl.available_for_rotation?(cand_prov)

  cand_model = CloudInference::PROVIDERS[cand_prov][:default_model]
  puts "   Cascading failover -> trying #{cand_prov}:#{cand_model}..."
  attempted << cand_prov

  fb_success, fb_answer, fb_meta = ci.chat(cand_prov, cand_model, messages)
  if fb_success
    success = true
    failover_winner = "#{cand_prov}:#{cand_model}"
    answer = fb_answer
    meta = fb_meta
    break
  else
    puts "   Candidate #{cand_prov} also failed: #{fb_answer}"
  end
end

puts "   Failover succeeded via: #{failover_winner}!"
puts "   Final answer: #{answer}"
raise "Cascading failover failed" unless success && failover_winner

puts "\n=== ALL CLOUD INFERENCE & FAILOVER TESTS PASSED ==="

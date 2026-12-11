# encoding: utf-8
require 'cinch'
require_relative '../classes/Util.rb'

# Social interaction triggers and pattern reaction engine.
#
# @author [0] Core Team
class SocialEyes
  include Util::PluginHelper

  # One trigger rule: a Regexp plus the callable that produces the reply text.
  Opticon = Struct.new(:match, :callback) do
    # @return [Boolean] rule is usable; invalid specs are dropped at build time
    def valid?; match.is_a?(Regexp) && callback.respond_to?(:call); end
    # @return [MatchData, nil]
    def test(str); str.match(match); end
    # @return [String] reply text from the rule's callback
    def stdout; callback.call; end
    # Replaces the trigger regexp in place.
    def match!(m); self.match = m; end
    # Replaces the reply callback in place.
    def callback!(&cb); self.callback = cb; end
  end
  # Builds the trigger table and per-trigger cooldowns; cooldowns exist so ambient triggers cannot be farmed into flood.
  def initialize(*args)
    super
    @responses = [
      { :match => /^h$/i, :response => "h" },
      { :match => /^same\s*$/i, :response => "[✔] Same" },
      { :match => /^hi$/i, :response => "yes helo" },
      { :match => /^the$/i, :response => "the" },
      { :match => /^(5 *|(5 )+)$/, :method => :five_alive },
      { :match => /good bot/i, :method => Util::Util.instance.method(:getSuccess)},
      { :match => /bad bot/i, :method => Util::Util.instance.method(:getExcuse)},
      { :match => /queed squad/i, :response => "QUEED SQUAD RE%" }, 
      { :match => /re%/i, :response => "RE% 5 EVR"  }
    ]
    @actions = @responses.map { |i| mak i }
    @cooldowns = {}
    @cooldown_seconds = 5
    @cooldown_mutex = Mutex.new
  end
  
  # @return [String] contents of a random file from etc/5ive
  def five_alive
    files = Dir.glob("*", base: "etc/5ive")
    file = files.sample
    res = File.open("etc/5ive/#{file}") { |f|
      f.read
    }
    return res
  end

  # Normalizes a trigger spec (fixed response or method) into an Opticon.
  # @raise [RuntimeError] when the spec has no match
  def mak(spec)
    raise "no match provided" if spec[:match].nil?
    match = spec[:match]
    action = nil
    if spec[:method].is_a?(Symbol)
      spec[:method] = self.method(spec[:method])
    end
    if spec[:response] && spec[:method].nil?
      action = ->() { spec[:response] }
    elsif spec[:method].nil? || !spec[:method].respond_to?(:call)
      raise "the method provided was either missing, or not callable: #{spec[:method].inspect}"
    else
      action = spec[:method]
    end
    add_act do |act|
      act.match! match
      act.callback! &action
    end
  end

  # Registers a trigger action built from the current spec state.
  def add_act
    act = Opticon.new
    raise "block required" unless block_given?
    yield act
    if act.valid?
      act
    else
      raise "invalid action: #{act.inspect}"
    end
  end

  # @return [String, nil] reply for the first matching trigger, nil when nothing matches or cooldown suppresses it
  def scan(msg)
    @actions.find { |i| i.test(msg) }
  end
  include Cinch::Plugin
  listen_to :message

  # Channel listener: ambient triggers only, command-prefixed lines belong to plugins.
  def listen(m)
    msg = m.message
    return if msg.nil? || msg.empty?

    action = scan(msg)
    return if action.nil?

    # Cooldown protection per trigger pattern to prevent spamming
    key = action.match.to_s
    now = Time.now.to_f
    @cooldown_mutex.synchronize do
      last_time = @cooldowns[key] || 0.0
      return if (now - last_time) < @cooldown_seconds
      @cooldowns[key] = now
    end

    response = action.stdout
    m.reply response if response && !response.to_s.empty?
  end

end



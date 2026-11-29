# encoding: utf-8
require 'cinch'
require_relative '../classes/Util.rb'

class HHH
  include Util::PluginHelper
  include Cinch::Plugin

  listen_to :message

  def initialize(*args)
    super
    @responses = {
      :h    => { :match => /^h$/i, :response => "h" },
      :same => { :match => /^same\s*$/i, :response => "[✔] Same" },
      :hi   => { :match => /^hi$/i, :response => "yes helo" }
    }
    @can_speak = @responses.keys
    @offset = 10
    @mutex = Mutex.new
  end

  def listen(m)
    msg = m.message
    target = nil
    response = nil

    @responses.each do |k, v|
      if msg.match(v[:match])
        target = k
        response = v[:response]
        break
      end
    end

    return unless target && response

    can_reply = false
    @mutex.synchronize do
      if @can_speak.include?(target)
        can_reply = true
        @can_speak.delete(target)
      end
    end

    if can_reply
      m.reply response
      Timer(@offset, shots: 1) do
        @mutex.synchronize do
          @can_speak << target unless @can_speak.include?(target)
        end
      end
    end
  end
end

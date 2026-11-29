require 'cinch'
require_relative 'Util.rb'

module Hooks
  module AuthHook
    include Cinch::Plugin
    hook :pre, { method: :is_authed }

    def is_authed(m)
      return false unless m.user

      # Check NickServ identification
      authed = false
      begin
        if m.user.authname && !m.user.authname.empty?
          authed = true
        elsif m.user.authed?
          authed = true
        end
      rescue => e
        puts "[AuthHook] Error checking auth: #{e}"
      end

      Thread.current[:authpass] = authed
      authed
    end
  end

  module ACLHook
    include Cinch::Plugin
    @@levelRequired = 0

    def aclcheck(m)
      return false unless m.user

      nick = m.user.nick
      name = Util::Util.instance.hton("#{m.bot.config.server}:#{m.bot.config.port}")
      users = Util::Util.instance.getCollection("acl", "users")

      # 1. Check if user is authenticated with NickServ
      is_identified = false
      auth_account = nil

      begin
        if m.user.authname && !m.user.authname.empty?
          is_identified = true
          auth_account = m.user.authname
        elsif m.user.authed?
          is_identified = true
          auth_account = m.user.nick
        end
      rescue => e
        puts "[ACLHook] Warning: error checking NickServ auth for #{nick}: #{e}"
      end

      # Reject if not identified with NickServ
      unless is_identified
        puts "[ACLHook] REJECTED: User '#{nick}' is NOT identified with NickServ (spoofing prevented)."
        Thread.current[:aclpass] = false
        Thread.current[:result] = { :level => 0, :unauthed => true }
        return false
      end

      # 2. Match ACL on either authenticated account name or nick
      res = nil
      res = users.find({ 'user' => auth_account, 'server' => name }).first if auth_account
      res ||= users.find({ 'user' => nick, 'server' => name }).first

      Thread.current[:result] = res
      res = { :level => 0 } if res.nil?

      user_level = res[:level] ? res[:level].to_i : 0
      req_level = @@levelRequired ? @@levelRequired.to_i : 0

      if user_level >= req_level
        puts "[ACLHook] APPROVED: '#{nick}' (account: '#{auth_account}') has level #{user_level} >= #{req_level}."
        Thread.current[:aclpass] = true
        true
      else
        puts "[ACLHook] DENIED: '#{nick}' (account: '#{auth_account}') has level #{user_level} < #{req_level}."
        Thread.current[:aclpass] = false
        false
      end
    end
  end
end

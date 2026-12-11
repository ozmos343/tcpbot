require 'cinch'
require_relative 'Util.rb'

# Pre-command authentication hooks shared by plugins. Identity here is the NickServ account, never the bare nick: nicks are claimable, accounts are not.
module Hooks
  # Records NickServ identification in thread-local storage for the handler that follows (Cinch hooks run on the handler thread).
  module AuthHook
    include Cinch::Plugin
    hook :pre, { method: :is_authed }

    # @param m [Cinch::Message]
    # @return [Boolean] true when the sender is NickServ-identified; also sets +Thread.current[:authpass]+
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

  # ACL gate mixed into plugins. A sender who is not NickServ-identified is
  # rejected outright (spoofing prevention), then the highest matching ACL row
  # across account/nick and canonical server keys wins, because historical rows
  # were written under several server-key spellings.
  module ACLHook
    include Cinch::Plugin
    @@levelRequired = 0

    # @param m [Cinch::Message]
    # @param required_level [Integer, nil] explicit floor; nil falls back to the
    #   including plugin's +@@levelRequired+ (0 = public)
    # @return [Boolean] also records +Thread.current[:aclpass]+ and +[:result]+
    def aclcheck(m, required_level = nil)
      return false unless m.user

      nick = m.user.nick
      host_port = "#{m.bot.config.server}:#{m.bot.config.port}"
      name = Util::Util.instance.hton(host_port)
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
        Thread.current[:result] = { 'level' => 0, :level => 0, :unauthed => true }
        return false
      end

      # 2. Match ACL on either authenticated account name or nick across canonical server keys
      server_candidates = [name, host_port, m.bot.config.server.to_s].uniq.reject(&:empty?)
      begin
        db = Util::Util.instance.instance_variable_get(:@db)
        srv_row = db.get_first_row("SELECT name FROM servers WHERE host = ? LIMIT 1", [m.bot.config.server.to_s])
        server_candidates << srv_row['name'] if srv_row && srv_row['name'] && !server_candidates.include?(srv_row['name'])
      rescue => _e
        nil
      end

      user_candidates = [auth_account, nick].compact.flat_map { |u| [u, u.downcase] }.uniq.reject(&:empty?)

      matched_rows = []
      server_candidates.each do |srv|
        user_candidates.each do |u|
          row = users.find({ 'user' => u, 'server' => srv }).first
          matched_rows << row if row
        end
      end

      res = matched_rows.max_by { |r| (r['level'] || r[:level] || 0).to_i }

      Thread.current[:result] = res
      res = { 'level' => 0, :level => 0 } if res.nil?

      raw_level = res['level'] || res[:level]
      user_level = raw_level ? raw_level.to_i : 0
      req_level = if !required_level.nil?
                    required_level.to_i
                  elsif defined?(@@levelRequired) && @@levelRequired
                    @@levelRequired.to_i
                  else
                    0
                  end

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

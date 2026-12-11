# frozen_string_literal: true

require 'cinch'
require_relative '../classes/Util.rb'

# Hierarchical command and topic help browser + fuzzy "did you mean" command suggester.
#
# Resolves exact command names, space- or dot-separated subcommands
# (e.g. `:help ai.session new` or `:help ai.session.new`), prefix namespaces,
# and keyword searches. Also suggests close command matches via Damerau-Levenshtein
# distance when a user types an unrecognized `:command`.
#
# @author [0] Core Team
class Help
  include Cinch::Plugin
  include Util::PluginHelper
  @clist = %w{help}
  @@commands["help"] = ":help [<cmd> [<subcmd>]|<category>] - show help for <cmd>, drill into subcommands, or list categories"
  set :prefix, /^:/
  match /help(?:\s+(.+))?$/, method: :gethelp
  listen_to :message, method: :suggest_unknown_command

  # Look up help documentation for a specific command, subcommand, namespace, or topic.
  #
  # @param m [Cinch::Message] The incoming IRC message
  # @param topic [String, nil] Target command, subcommand, or category
  # @return [void]
  def gethelp(m, topic = nil)
    cmds = self.class.class_eval { @@commands }
    if topic.nil? || topic.strip.empty?
      roots = cmds.keys.map { |k| k.sub(/^:/, '').split(/[\.\-\s]/).first }.uniq.sort
      m.reply("#{m.user.nick}: Available command categories: " + roots.map { |r| ":#{r}" }.join(" ") + " | Use :help <topic> or :commands for full list.")
      return
    end

    raw_target = topic.strip.sub(/^:/, '')
    dot_target = raw_target.gsub(/\s+/, '.').downcase

    # 1. Exact match (supporting both `:help ai.session.new` and `:help ai.session new`)
    exact_key = find_exact_key(cmds, raw_target) || find_exact_key(cmds, dot_target)
    if exact_key
      m.reply(cmds[exact_key])
      # Also list direct subcommands if this command has documented children
      clean_exact = exact_key.sub(/^:/, '').downcase
      children = direct_subcommands(cmds, clean_exact)
      unless children.empty?
        m.reply("Subcommands: #{children.join(', ')} | Use :help #{clean_exact} <subcmd>")
      end
      return
    end

    # 2. Hierarchical / prefix match (e.g. 'art' or 'ai.session')
    matched = cmds.select do |k, _v|
      clean_k = k.sub(/^:/, '').downcase
      clean_k == dot_target || clean_k.start_with?("#{dot_target}.") || clean_k.start_with?("#{dot_target}-")
    end

    if matched.empty?
      # 3. Keyword search in command names or descriptions
      matched = cmds.select do |k, v|
        k.downcase.include?(raw_target.downcase) || v.downcase.include?(raw_target.downcase)
      end
    end

    if matched.empty?
      suggestions = fuzzy_command_matches(dot_target, cmds, limit: 3)
      if suggestions.empty?
        m.reply("#{m.user.nick}: no help found for '#{topic}'. Try :commands to see all commands.")
      else
        sigs = suggestions.map { |k| command_signature(cmds, k) }.join(" | ")
        m.reply("#{m.user.nick}: no help found for '#{topic}'. Did you mean: #{sigs}")
      end
    elsif matched.length == 1
      m.reply(matched.values.first)
    else
      entries = matched.values
      if entries.length <= 6
        entries.each { |line| m.reply(line) }
      else
        m.reply("#{m.user.nick}: #{matched.length} commands for '#{raw_target}': " + matched.keys.map { |k| k.start_with?(":") ? k : ":#{k}" }.join(", "))
        m.reply("Use :help <specific_cmd> for details.")
      end
    end
  end

  # Listens for unrecognized `:command` invocations and suggests close matches via string distance.
  #
  # @param m [Cinch::Message] The incoming IRC message
  # @return [void]
  def suggest_unknown_command(m)
    return if m.user.nil? || (m.bot && m.user.nick == m.bot.nick)

    text = m.message.to_s.strip
    # Require `:` followed by a letter and at least 2 chars total (avoids emoticons like :), :D, :P, :o)
    return unless text =~ /\A:([a-zA-Z][a-zA-Z0-9._\-!]+)(?:\s+(.*))?\z/

    invoked = Regexp.last_match(1).downcase
    rest = Regexp.last_match(2).to_s.strip

    # Never interfere with intentional `:command` excuse handler
    return if invoked == 'command'

    # If ANY registered Cinch plugin matcher handles this message, it's a valid command
    return if message_matches_any_plugin?(m, text)

    cmds = self.class.class_eval { @@commands }
    return if cmds.nil? || cmds.empty?

    # Check if the exact command (or dot-subcommand) is already registered
    return if find_exact_key(cmds, invoked)
    if !rest.empty?
      first_arg = rest.split(/\s+/).first.to_s.downcase
      combined = "#{invoked}.#{first_arg}"
      return if find_exact_key(cmds, combined)
      # Try matching against combined subcommand first (e.g. `:ai.session nwe` -> `ai.session.new`)
      sub_matches = fuzzy_command_matches(combined, cmds, limit: 3)
      unless sub_matches.empty?
        sigs = sub_matches.map { |k| command_signature(cmds, k) }.join(" | ")
        m.reply("#{m.user.nick}: did you mean: #{sigs}")
        return
      end
    end

    matches = fuzzy_command_matches(invoked, cmds, limit: 3)
    return if matches.empty?

    sigs = matches.map { |k| command_signature(cmds, k) }.join(" | ")
    m.reply("#{m.user.nick}: did you mean: #{sigs}")
  rescue => e
    puts "[Help] Fuzzy command suggestion error: #{e.class}: #{e.message}"
  end

  # Finds close command keys using Damerau-Levenshtein distance with a length-scaled threshold.
  #
  # @param query [String] User's mistyped command (without leading `:`)
  # @param cmds [Hash] Registered `@@commands` hash
  # @param limit [Integer] Maximum suggestions to return
  # @return [Array<String>] Closest matching command keys
  def fuzzy_command_matches(query, cmds, limit: 3)
    q = query.to_s.strip.sub(/^:/, '').downcase
    return [] if q.length < 2

    max_dist = if q.length <= 4
                 1
               elsif q.length <= 8
                 2
               else
                 [3, (q.length * 0.35).floor].min
               end

    scored = []
    cmds.each_key do |raw_key|
      k = raw_key.to_s.sub(/^:/, '').downcase
      next if k.empty? || k == q
      # Skip non-colon regex/vote pseudo-commands like s///, m//, ++, --
      next unless k =~ /\A[a-zA-Z]/

      dist = damerau_levenshtein(q, k)
      next if dist > max_dist

      scored << [dist, (k.length - q.length).abs, raw_key]
    end

    return [] if scored.empty?

    scored.sort_by! { |dist, len_diff, key| [dist, len_diff, key] }
    best_dist = scored.first[0]
    # Keep best distance (and +1 if we only have 1 exact-best and want helpful alternatives? No, keep tight to best_dist!)
    scored.select { |dist, _, _| dist == best_dist }.first(limit).map(&:last)
  end

  # Extracts `:command <options>` signature from a command's help string.
  def command_signature(cmds, key)
    desc = cmds[key].to_s
    sig = desc.split(/\s+-\s+/, 2).first.to_s.strip
    sig.empty? ? ":#{key.to_s.sub(/^:/, '')}" : sig
  end

  # Optimal String Alignment (Damerau-Levenshtein) edit distance.
  def damerau_levenshtein(a, b)
    s = a.to_s
    t = b.to_s
    m = s.length
    n = t.length
    return n if m == 0
    return m if n == 0

    d = Array.new(m + 1) { Array.new(n + 1, 0) }
    (0..m).each { |i| d[i][0] = i }
    (0..n).each { |j| d[0][j] = j }

    (1..m).each do |i|
      (1..n).each do |j|
        cost = s[i - 1] == t[j - 1] ? 0 : 1
        d[i][j] = [
          d[i - 1][j] + 1,
          d[i][j - 1] + 1,
          d[i - 1][j - 1] + cost
        ].min
        if i > 1 && j > 1 && s[i - 1] == t[j - 2] && s[i - 2] == t[j - 1]
          d[i][j] = [d[i][j], d[i - 2][j - 2] + cost].min
        end
      end
    end
    d[m][n]
  end

  private

  # Case-insensitive exact lookup in the @@commands registry.
  # @return [String, nil] registry key
  def find_exact_key(cmds, target)
    t = target.to_s.downcase
    return target if cmds.key?(target)
    return ":#{target}" if cmds.key?(":#{target}")
    cmds.keys.find { |k| k.sub(/^:/, '').downcase == t }
  end

  # @return [Array<String>] immediate dotted children of a command, for :help drill-down
  def direct_subcommands(cmds, parent)
    prefix = "#{parent}."
    cmds.keys.map { |k| k.sub(/^:/, '').downcase }
        .select { |k| k.start_with?(prefix) }
        .map { |k| k.delete_prefix(prefix).split('.').first }
        .uniq
        .sort
  end

  # Guards the unknown-command suggester: text some plugin actually handles must never draw a 'did you mean' reply.
  def message_matches_any_plugin?(m, text)
    return false unless m.bot && m.bot.respond_to?(:plugins)

    m.bot.plugins.each do |plugin|
      klass = plugin.class
      next unless klass.respond_to?(:matchers)

      plugin_prefix = klass.respond_to?(:prefix) ? klass.prefix : nil
      plugin_suffix = klass.respond_to?(:suffix) ? klass.suffix : nil

      klass.matchers.each do |matcher|
        begin
          pref = matcher.use_prefix ? (matcher.prefix || plugin_prefix) : nil
          suff = matcher.use_suffix ? (matcher.suffix || plugin_suffix) : nil
          rxp = Cinch::Pattern.new(pref, matcher.pattern, suff).to_r(m)
          return true if rxp && rxp.match?(text)
        rescue => _e
          next
        end
      end
    end
    false
  end
end

# frozen_string_literal: true

require 'timeout'
require 'open3'
require 'shellwords'
require 'fileutils'

module Util
  # Sandbox
  #
  # Provides an isolated conceptual Linux execution environment for plugins and AI tools.
  # Maintains a persistent virtual filesystem tree (home/markus, tmp, etc, var, bin)
  # with mock distribution files (MarkusOS) and executes commands with strict resource,
  # output length, and timeout boundaries.
  class Sandbox
    BLOCKED_PATTERNS = [
      %r{\brm\s+(-[a-zA-Z]*r[a-zA-Z]*f*|-rf|-fr)\s+[\/\*]}i,
      %r{\bmkfs\b}i,
      %r{\bdd\s+if=.*of=/dev/(?:sd|hd|nvme|vd|null|zero)}i,
      %r{:\(\)\s*\{\s*:\|:&\s*\};:}i, # forkbomb
      %r{>\s*/dev/(?:sd|hd|nvme|vd)}i,
      %r{\bshutdown\b|\breboot\b|\binit\s+0\b|\binit\s+6\b|\bpoweroff\b}i
    ].freeze

    @root_path = File.expand_path('../sandbox', __dir__)
    @home_path = File.join(@root_path, 'home', 'markus')

    class << self
      attr_reader :root_path, :home_path

      # Executes a shell command in an isolated child process with timeout and safety checks.
      # Backward-compatible with existing RawCmd, RawDog, and Unixfun callers.
      def exec_command(command, timeout_sec: 5.0, max_lines: 12, max_bytes: 2048, chdir: nil, env: {})
        command = command.to_s.strip

        # Check blocked dangerous command patterns
        BLOCKED_PATTERNS.each do |pat|
          if command.match?(pat)
            return {
              success: false,
              output: "Command blocked by sandbox: dangerous system modification detected.",
              exit_code: 1
            }
          end
        end

        output_buf = []
        exit_code = nil
        timed_out = false

        working_dir = chdir || @home_path
        working_dir = Dir.pwd unless Dir.exist?(working_dir)

        merged_env = {
          'HOME' => @home_path,
          'USER' => 'markus',
          'SANDBOX_ROOT' => @root_path,
          'TERM' => 'dumb',
          'PATH' => "#{File.join(@root_path, 'bin')}:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        }.merge(env)

        begin
          # Use Open3 with pgroup to kill entire process tree on timeout
          Open3.popen2e(merged_env, "/bin/bash", "-c", command, pgroup: true, chdir: working_dir) do |stdin, stdout_err, wait_thr|
            stdin.close

            watchdog = Thread.new do
              sleep timeout_sec
              if wait_thr.alive?
                timed_out = true
                begin
                  Process.kill("-KILL", wait_thr.pid)
                rescue Errno::ESRCH, Errno::EPERM
                end
              end
            end

            begin
              total_bytes = 0
              stdout_err.each_line do |line|
                total_bytes += line.bytesize
                if total_bytes > max_bytes
                  output_buf << "[...output truncated at #{max_bytes} bytes...]"
                  break
                end
                output_buf << line.chomp
              end
            ensure
              watchdog.kill rescue nil
            end

            exit_code = wait_thr.value.exitstatus rescue 1
          end
        rescue => e
          return { success: false, output: "Sandbox execution error: #{e.message}", exit_code: 1 }
        end

        if timed_out
          return {
            success: false,
            output: "Execution timed out after #{timeout_sec}s (process killed).",
            exit_code: 124
          }
        end

        clean_output = output_buf.take(max_lines).join("\n")
        if output_buf.length > max_lines
          clean_output << "\n[...#{output_buf.length - max_lines} more lines truncated...]"
        end

        {
          success: (exit_code == 0),
          output: clean_output.empty? ? "(no output)" : clean_output,
          exit_code: exit_code
        }
      end

      # High-capacity shell execution designed for AI tools inside the conceptual Linux sandbox.
      #
      # @param command [String] Shell command to execute
      # @param cwd [String, nil] Target directory inside sandbox
      # @param timeout_sec [Float] Timeout in seconds (default: 15.0)
      # @param max_lines [Integer] Max output lines (default: 60)
      # @param max_bytes [Integer] Max output bytes (default: 4096)
      # @return [Hash] Execution result
      def exec_in_sandbox(command, cwd: nil, timeout_sec: 15.0, max_lines: 60, max_bytes: 4096)
        ensure_structure!
        dir = resolve_path(cwd || 'home/markus')
        dir = @home_path unless Dir.exist?(dir)
        exec_command(command, timeout_sec: timeout_sec, max_lines: max_lines, max_bytes: max_bytes, chdir: dir)
      end

      # Evaluates Ruby code in a separate, isolated Ruby process
      def eval_ruby(code, timeout_sec: 5.0, max_bytes: 2048)
        code = code.to_s.strip

        runner_script = <<~'RUBY_RUNNER'
          $stdout.sync = true
          $stderr.sync = true
          begin
            code = ARGV[0]
            res = eval(code, TOPLEVEL_BINDING)
            if res != nil
              puts "=> " + res.inspect
            end
          rescue Exception => e
            $stderr.puts "#{e.class}: #{e.message}"
            exit 1
          end
        RUBY_RUNNER

        output_buf = []
        exit_code = nil
        timed_out = false

        begin
          cmd = ["ruby", "-e", runner_script, "--", code]
          Open3.popen2e(*cmd, pgroup: true, chdir: @home_path) do |stdin, stdout_err, wait_thr|
            stdin.close

            watchdog = Thread.new do
              sleep timeout_sec
              if wait_thr.alive?
                timed_out = true
                begin
                  Process.kill("-KILL", wait_thr.pid)
                rescue Errno::ESRCH, Errno::EPERM
                end
              end
            end

            begin
              total_bytes = 0
              stdout_err.each_line do |line|
                total_bytes += line.bytesize
                if total_bytes > max_bytes
                  output_buf << "[...truncated...]"
                  break
                end
                output_buf << line.chomp
              end
            ensure
              watchdog.kill rescue nil
            end

            exit_code = wait_thr.value.exitstatus rescue 1
          end
        rescue => e
          return { success: false, output: "Sandbox error: #{e.message}", exit_code: 1 }
        end

        if timed_out
          return {
            success: false,
            output: "Execution timed out after #{timeout_sec}s (killed).",
            exit_code: 124
          }
        end

        clean = output_buf.join("\n")
        {
          success: (exit_code == 0),
          output: clean.empty? ? "(nil)" : clean,
          exit_code: exit_code
        }
      end

      # Resolves a virtual path relative to the sandbox root, preventing escape.
      def resolve_path(path)
        ensure_structure!
        clean = path.to_s.strip.sub(%r{\A/+}, '')
        clean = 'home/markus' if clean.empty?

        target = File.expand_path(clean, @root_path)
        if target.start_with?(@root_path)
          target
        else
          File.join(@home_path, File.basename(clean))
        end
      end

      # Reads a file within the sandbox filesystem.
      def read_file(path)
        full = resolve_path(path)
        return [false, "File not found: #{path}"] unless File.exist?(full)
        return [false, "Path is a directory: #{path}"] if File.directory?(full)

        content = File.read(full)
        [true, content]
      rescue => e
        [false, "Read error: #{e.message}"]
      end

      # Writes a file within the sandbox filesystem.
      def write_file(path, content)
        full = resolve_path(path)
        FileUtils.mkdir_p(File.dirname(full))
        File.write(full, content)
        [true, "Successfully wrote #{content.bytesize} bytes to #{path}"]
      rescue => e
        [false, "Write error: #{e.message}"]
      end

      # Lists files within a sandbox directory.
      def list_files(path = 'home/markus')
        full = resolve_path(path)
        return [false, "Directory not found: #{path}"] unless Dir.exist?(full)

        entries = Dir.children(full).map do |entry|
          entry_path = File.join(full, entry)
          is_dir = File.directory?(entry_path)
          size = is_dir ? '-' : File.size(entry_path)
          "#{is_dir ? '[DIR] ' : '      '}#{entry} (#{size} bytes)"
        end
        [true, entries]
      rescue => e
        [false, "List error: #{e.message}"]
      end

      # Deletes a file within the sandbox filesystem.
      def delete_file(path)
        full = resolve_path(path)
        return [false, "Path does not exist: #{path}"] unless File.exist?(full)
        return [false, "Cannot delete protected system paths"] if full == @root_path || full == @home_path

        FileUtils.rm_rf(full)
        [true, "Deleted #{path}"]
      rescue => e
        [false, "Delete error: #{e.message}"]
      end

      # Resets the sandbox filesystem to its initial clean state.
      def reset!
        FileUtils.rm_rf(@root_path) if Dir.exist?(@root_path)
        ensure_structure!
        true
      end

      # Returns disk usage and file statistics.
      def stats
        ensure_structure!
        file_count = 0
        total_bytes = 0

        Dir.glob(File.join(@root_path, '**', '*'), File::FNM_DOTMATCH).each do |f|
          next if File.directory?(f) || File.basename(f) =~ /\A\.\.?\z/
          file_count += 1
          total_bytes += File.size(f) rescue 0
        end

        {
          root: @root_path,
          home: @home_path,
          files: file_count,
          size_kb: (total_bytes / 1024.0).round(1)
        }
      end

      # Initializes mock Linux filesystem hierarchy (MarkusOS).
      def ensure_structure!
        return if Dir.exist?(@home_path) && File.exist?(File.join(@root_path, 'etc', 'os-release'))

        %w[bin etc home/markus tmp var/log var/spool usr/local/bin].each do |d|
          FileUtils.mkdir_p(File.join(@root_path, d))
        end

        os_rel = File.join(@root_path, 'etc', 'os-release')
        unless File.exist?(os_rel)
          File.write(os_rel, <<~OS)
            NAME="MarkusOS"
            PRETTY_NAME="MarkusOS Linux 1.0 (Rolling)"
            ID=markusos
            ID_LIKE=arch
            VERSION_ID="1.0"
            HOME_URL="https://ircd.chat"
            SUPPORT_URL="irc://ircd.chat:6697/#tcpdirect"
          OS
        end

        host_file = File.join(@root_path, 'etc', 'hostname')
        File.write(host_file, "markus-box\n") unless File.exist?(host_file)

        passwd_file = File.join(@root_path, 'etc', 'passwd')
        unless File.exist?(passwd_file)
          File.write(passwd_file, <<~PASSWD)
            root:x:0:0:root:/root:/bin/bash
            markus:x:1000:1000:Markus Linux User:/home/markus:/bin/bash
          PASSWD
        end

        bashrc = File.join(@home_path, '.bashrc')
        unless File.exist?(bashrc)
          File.write(bashrc, <<~BASHRC)
            export PS1='markus@markus-box:\\w\\$ '
            export EDITOR=nano
            alias ll='ls -la'
          BASHRC
        end

        readme = File.join(@home_path, 'README.txt')
        unless File.exist?(readme)
          File.write(readme, <<~TXT)
            Welcome to the MarkusOS Sandboxed Linux Environment.
            This persistent filesystem is your personal system workspace.
            You can create scripts, compile and run programs (python, ruby, shell),
            manage files, and execute commands within this conceptual system.
          TXT
        end
      end
    end
  end
end

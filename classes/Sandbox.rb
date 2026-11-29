require 'timeout'
require 'open3'
require 'shellwords'

module Util
  class Sandbox
    BLOCKED_PATTERNS = [
      %r{\brm\s+(-[a-zA-Z]*r[a-zA-Z]*f*|-rf|-fr)\s+[\/\*]}i,
      %r{\bmkfs\b}i,
      %r{\bdd\s+if=.*of=/dev/(?:sd|hd|nvme|vd|null|zero)}i,
      %r{:\(\)\s*\{\s*:\|:&\s*\};:}i, # forkbomb
      %r{>\s*/dev/(?:sd|hd|nvme|vd)}i,
      %r{\bshutdown\b|\breboot\b|\binit\s+0\b|\binit\s+6\b|\bpoweroff\b}i
    ].freeze

    # Executes a shell command in an isolated child process with timeout and safety checks
    def self.exec_command(command, timeout_sec: 5.0, max_lines: 12, max_bytes: 2048)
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

      begin
        # Use Open3 with pgroup to kill entire process tree on timeout
        Open3.popen2e("/bin/sh", "-c", command, pgroup: true) do |stdin, stdout_err, wait_thr|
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

    # Evaluates Ruby code in a separate, isolated Ruby process
    def self.eval_ruby(code, timeout_sec: 5.0, max_bytes: 2048)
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
        Open3.popen2e(*cmd, pgroup: true) do |stdin, stdout_err, wait_thr|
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
  end
end

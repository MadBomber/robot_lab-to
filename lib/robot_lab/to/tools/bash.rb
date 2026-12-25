# frozen_string_literal: true

require "open3"

module RobotLab
  module To
    module Tools
      # Run a shell command in the working directory and return combined
      # stdout+stderr plus the exit status. Output is capped, and at the timeout
      # the command is stopped along with its whole process group, so a runaway
      # process can't stall an overnight loop. There is always a timeout: the
      # LLM can choose its length but cannot turn it off.
      #
      # The timeout covers the command, not what it leaves behind: a command
      # that starts a server in the background and exits returns then, and the
      # server keeps running.
      class Bash < FileTool
        DEFAULT_TIMEOUT = 120
        MAX_OUTPUT = 30_000
        # Seconds to keep reading after the command exits, when a background
        # process still holds its output open.
        OUTPUT_LINGER = 1

        description <<~DESC
          Run a shell command in the project directory and return its combined
          output and exit status. Use for building, testing, listing, and git.
        DESC

        parameter :command, type: "string", description: "The shell command to run"
        parameter :timeout, type: "integer", description: "Seconds before the command is killed", required: false

        # @param timeout [Numeric] seconds a command may run when the LLM gives
        #   no usable timeout of its own
        def initialize(robot: nil, timeout: DEFAULT_TIMEOUT)
          super(robot: robot)
          @default_timeout = timeout
        end

        def execute(command:, timeout: nil, **)
          out, status = run(command, timeout.to_i)
          format_result(out, status)
        end

        # Run `command`, returning [combined_output, status_string].
        # status_string is "0".."n" for an exit code, "" for a command killed by
        # a signal, or "timeout"/"error: ...". Stopping a command that ignores
        # SIGTERM takes up to ProcessGroup::KILL_GRACE seconds more.
        #
        # The command gets an empty stdin, so one that reads it sees EOF instead
        # of hanging until the timeout.
        #
        # @param timeout [Numeric, nil] see #limit_for
        # @return [Array(String, String)]
        def run(command, timeout)
          (buffer,), status = Open3.popen2e(command, chdir: Dir.pwd, pgroup: true) do |stdin, out, wait|
            stdin.close
            ProcessGroup.collect([out], wait, limit_for(timeout), linger: OUTPUT_LINGER)
          end
          [buffer.force_encoding(Encoding.default_external), status ? status.exitstatus.to_s : "timeout"]
        rescue SystemCallError, IOError => e
          ["", "error: #{e.message}"]
        end

        # The limit to enforce: the requested one, or the default when that is
        # missing, zero or negative. ProcessGroup takes 0 and nil as "no limit",
        # so neither may reach it.
        #
        # @return [Numeric] always positive
        def limit_for(timeout)
          [timeout, @default_timeout].find { |seconds| seconds&.positive? } || DEFAULT_TIMEOUT
        end

        private

        def format_result(out, status)
          body = out.length > MAX_OUTPUT ? "#{out[0, MAX_OUTPUT]}\n[output truncated]" : out
          "[exit #{status}]\n#{body}"
        end
      end
    end
  end
end

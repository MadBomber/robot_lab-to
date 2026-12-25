# frozen_string_literal: true

require "open3"

module RobotLab
  module To
    # Runs an independent verification command (e.g. the test suite) to confirm
    # a robot's self-reported success before the orchestrator commits.
    #
    # This is the single-robot translation of separation-of-duties: the deciding
    # authority is a real command run by the orchestrator, not the robot, so the
    # robot cannot self-certify a passing verdict. A non-zero exit -- or a
    # timeout -- fails the gate.
    #
    # The timeout bounds the command itself, not just its output: a command that
    # ignores SIGTERM, closes its output, or leaves a background child holding
    # the output open is still stopped, along with its whole process group. The
    # output captured before the timeout is kept, since it usually explains the
    # hang.
    #
    # A command that cannot be started (no such program, no such work_dir) fails
    # the gate too, with the error as its output; neither method raises for it.
    class Verifier
      MAX_OUTPUT = 4_000
      # A line of more than 300 characters, captured as its first and last 150.
      LONG_EXCERPT = /\A(.{150}).+(.{150})\z/

      # The outcome of one command. timed_out tells a command that was stopped
      # at the limit from one that finished with a non-zero exit; both have
      # passed: false.
      Result = Data.define(:passed, :output, :timed_out) do
        def initialize(**fields) = super(timed_out: false, **fields)

        def passed?    = passed
        def timed_out? = timed_out
      end

      # The outcome of one command with stdout and stderr kept apart, neither of
      # them clamped. A nil status means the command did not finish: it could not
      # be started (error says why), or it was stopped at the timeout.
      Streams = Data.define(:stdout, :stderr, :status, :error) do
        def initialize(stdout: "", stderr: "", status: nil, error: nil) = super

        def timed_out? = status.nil? && error.nil?

        # Say on one line why the command did not deliver.
        #
        # @param problem [String] what is missing, for a command that did run
        # @return [String] e.g. "no number on stdout (exit 1): boom at line 42"
        def explain(problem)
          return "could not start: #{error}" if error

          ["#{problem} (#{ending})", excerpt].reject(&:empty?).join(": ")
        end

        # @return [String] how a finished command ended
        def ending
          status.signaled? ? "signal #{status.termsig}" : "exit #{status.exitstatus}"
        end

        # stderr on one line, empty when there is none. A long one keeps both
        # ends: the message comes first in some languages and last in others.
        def excerpt
          stderr.split.join(" ").sub(LONG_EXCERPT, '\1 ... \2')
        end
      end

      # @param command [String] shell command to run
      # @param work_dir [String] directory to run it in
      # @param timeout [Numeric, nil] seconds the command may run; 0 or nil
      #   means no limit. Stopping a command that ignores SIGTERM takes up to
      #   ProcessGroup::KILL_GRACE seconds more.
      def initialize(command, work_dir: Dir.pwd, timeout: 600)
        @command  = command
        @work_dir = work_dir
        @timeout  = timeout
      end

      # @return [Result] the verdict and the command's combined stdout+stderr,
      #   clamped to MAX_OUTPUT; a timeout adds a note after the clamped output
      def run
        (output,), status = capture
        text = clamp(output)
        return Result.new(passed: status.success?, output: text) if status

        Result.new(passed: false, timed_out: true,
                   output: "#{text}\n[verification timed out after #{@timeout}s]".lstrip)
      rescue SystemCallError => e
        Result.new(passed: false, output: "[verification could not start: #{e.message}]")
      end

      # Run the command under the same limit as #run, but keep stdout and stderr
      # apart. For a command whose stdout is data rather than a verdict.
      #
      # @return [Streams]
      def run_streams
        (stdout, stderr), status = capture_streams
        Streams.new(stdout: stdout, stderr: stderr, status: status)
      rescue SystemCallError => e
        Streams.new(error: e.message)
      end

      private

      # @return [Array(Array(String), Process::Status|nil)] the combined output,
      #   and the status (nil = timed out)
      def capture
        # pgroup: true makes the child lead its own process group, so a timeout
        # can stop the whole process tree (test runners spawn children).
        Open3.popen2e(@command, chdir: @work_dir, pgroup: true) do |stdin, out, wait|
          stdin.close
          ProcessGroup.supervise([out], wait, @timeout)
        end
      end

      # @return [Array(Array(String, String), Process::Status|nil)] stdout and
      #   stderr, and the status (nil = timed out)
      def capture_streams
        Open3.popen3(@command, chdir: @work_dir, pgroup: true) do |stdin, out, err, wait|
          stdin.close
          ProcessGroup.supervise([out, err], wait, @timeout)
        end
      end

      def clamp(text)
        t = text.to_s.strip
        t.length > MAX_OUTPUT ? "#{t[0, MAX_OUTPUT]}\n[output truncated]" : t
      end
    end
  end
end

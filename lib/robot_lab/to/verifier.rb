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
    class Verifier
      MAX_OUTPUT = 4_000

      # The outcome of one command. timed_out tells a command that was stopped
      # at the limit from one that finished with a non-zero exit; both have
      # passed: false.
      Result = Data.define(:passed, :output, :timed_out) do
        def initialize(**fields) = super(timed_out: false, **fields)

        def passed?    = passed
        def timed_out? = timed_out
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
        output, status = capture
        text = clamp(output)
        return Result.new(passed: status.success?, output: text) if status

        Result.new(passed: false, timed_out: true,
                   output: "#{text}\n[verification timed out after #{@timeout}s]".lstrip)
      end

      private

      # @return [Array(String, Process::Status|nil)] output and status (nil =
      #   timed out)
      def capture
        # pgroup: true makes the child lead its own process group, so a timeout
        # can stop the whole process tree (test runners spawn children).
        Open3.popen2e(@command, chdir: @work_dir, pgroup: true) do |stdin, out, wait|
          stdin.close
          ProcessGroup.supervise(out, wait, @timeout)
        end
      end

      def clamp(text)
        t = text.to_s.strip
        t.length > MAX_OUTPUT ? "#{t[0, MAX_OUTPUT]}\n[output truncated]" : t
      end

      # Bounds a child process that leads its own process group. The approach is
      # the one RobotLab::Sandbox::Executor uses in robot_lab-sandbox.
      module ProcessGroup
        # Seconds a timed-out process group gets between SIGTERM and SIGKILL.
        KILL_GRACE = 2
        # Seconds between liveness checks while waiting out KILL_GRACE.
        POLL       = 0.05

        module_function

        # Collect the output of a running child until it has exited and its
        # output has ended, or until limit seconds pass. In the latter case its
        # process group is stopped.
        #
        # @param out [IO] the child's combined stdout+stderr
        # @param wait [Process::Waiter] the child's wait thread
        # @param limit [Numeric, nil] seconds; 0 or nil means no limit
        # @param grace [Numeric] seconds between SIGTERM and SIGKILL
        # @return [Array(String, Process::Status|nil)] output and status (nil =
        #   timed out; the output is whatever was captured before the kill)
        def supervise(out, wait, limit, grace: KILL_GRACE)
          buffer = String.new
          reader = Thread.new { drain(out, buffer) }
          return [text(buffer), wait.value] if finished_within?(limit, wait, reader)

          terminate(wait.pid, grace: grace)
          reader.join(POLL)
          reader.kill
          [text(buffer), nil]
        end

        # Append everything readable from io to buffer until EOF.
        def drain(io, buffer)
          loop { buffer << io.readpartial(4096).b }
        rescue IOError
          nil # EOF (EOFError is an IOError), or the stream was closed under us
        end

        # One deadline covers both threads.
        #
        # @return [Boolean] whether the process exited and its output hit EOF
        #   before limit seconds elapsed
        def finished_within?(limit, wait, reader)
          return [wait, reader].all?(&:join) if limit.nil? || limit.zero?

          deadline = monotonic + limit
          [wait, reader].all? { |thread| thread.join([deadline - monotonic, 0].max) }
        end

        def monotonic
          Process.clock_gettime(Process::CLOCK_MONOTONIC)
        end

        # The captured bytes in the default external encoding (what a plain read
        # returns). Invalid bytes are replaced: a kill can cut a character in
        # half, and String#strip raises on that.
        def text(buffer)
          buffer.dup.force_encoding(Encoding.default_external).scrub
        end

        # Stop the process group led by pid: SIGTERM, then SIGKILL for whatever
        # is still alive after grace seconds. Never raises.
        def terminate(pid, grace: KILL_GRACE)
          return nil unless signal("TERM", pid)

          deadline = monotonic + grace
          sleep(POLL) while alive?(pid) && monotonic < deadline
          signal("KILL", pid)
          nil
        end

        # @return [Boolean] whether the group led by pid still has members
        def alive?(pid)
          signal(0, pid)
        end

        # Signal the process group whose id is pid. The child leads its group,
        # so the group id is its pid; using it directly, instead of asking
        # Process.getpgid, still reaches the group after the leader has exited.
        #
        # @return [Boolean] whether the signal was delivered. Refuses pids <= 1
        #   (0, 1 and negative numbers would address this process's own group,
        #   launchd/init, or every process we may signal) and our own group.
        def signal(name, pid)
          return false unless pid.is_a?(Integer) && pid > 1 && pid != Process.getpgrp

          Process.kill(name, -pid)
          true
        rescue SystemCallError
          false # no such group (already gone), or not ours to signal
        end
      end
    end
  end
end

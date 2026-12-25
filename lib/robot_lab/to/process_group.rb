# frozen_string_literal: true

module RobotLab
  module To
    # Bounds a child process that leads its own process group (spawn it with
    # pgroup: true). Used by Verifier and Tools::Bash. The approach is the one
    # RobotLab::Sandbox::Executor uses in robot_lab-sandbox.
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
      # @param outs [Array<IO>] the child's output streams: one when stdout and
      #   stderr are combined, two when they are kept apart. All are drained at
      #   once, so a child that fills one pipe cannot block.
      # @param wait [Process::Waiter] the child's wait thread
      # @param limit [Numeric, nil] seconds; 0 or nil means no limit
      # @param grace [Numeric] seconds between SIGTERM and SIGKILL
      # @return [Array(Array<String>, Process::Status|nil)] the output of each
      #   stream, in the order given, and the status (nil = timed out; the
      #   output is whatever was captured before the kill)
      def supervise(outs, wait, limit, grace: KILL_GRACE)
        buffers, status = collect(outs, wait, limit, grace: grace)
        [buffers.map { |buffer| text(buffer) }, status]
      end

      # Like supervise, but returns the raw bytes, and with linger the limit
      # covers only the child itself: once it has exited, output still held open
      # by a background process is read for at most linger seconds per stream,
      # and that process is left running.
      #
      # The group is also stopped when an exception (such as the Interrupt
      # raised on Ctrl-C) cuts the wait short: the terminal does not signal a
      # child in its own group, and Open3 would wait for it to finish.
      #
      # @param linger [Numeric, nil] seconds to wait for the output to end after
      #   the child has exited; nil means the output is subject to limit
      # @return [Array(Array<String>, Process::Status|nil)] the binary output of
      #   each stream and the status (nil = timed out)
      # :reek:TooManyStatements -- start the readers, wait, let them linger, and
      # always clean up: one lifecycle whose steps share the readers and verdict.
      def collect(outs, wait, limit, grace: KILL_GRACE, linger: nil)
        buffers  = outs.map { String.new }
        readers  = outs.zip(buffers).map { |out, buffer| Thread.new { drain(out, buffer) } }
        finished = finished_within?(limit, wait, *(readers unless linger))
        readers.each { |reader| reader.join(linger) } if finished
        [buffers, (wait.value if finished)]
      ensure
        terminate(wait.pid, grace: grace) unless finished
        readers.each { |reader| reader.join(POLL) }.each(&:kill)
      end

      # Append everything readable from io to buffer until EOF.
      def drain(io, buffer)
        loop { buffer << io.readpartial(4096).b }
      rescue IOError
        nil # EOF (EOFError is an IOError), or the stream was closed under us
      end

      # One deadline covers all the threads.
      #
      # @param threads [Array<Thread>] the child's wait thread, and its output
      #   reader when the output is subject to the limit too
      # @return [Boolean] whether every thread ended before limit seconds elapsed
      def finished_within?(limit, *threads)
        return threads.all?(&:join) if limit.nil? || limit.zero?

        deadline = monotonic + limit
        threads.all? { |thread| thread.join([deadline - monotonic, 0].max) }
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

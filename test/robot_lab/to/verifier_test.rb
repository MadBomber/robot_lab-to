# frozen_string_literal: true

require "test_helper"

module RobotLab
  module To
    class VerifierTest < Minitest::Test
      def test_zero_exit_passes
        assert Verifier.new("true").run.passed?
      end

      def test_nonzero_exit_does_not_pass
        refute Verifier.new("exit 7").run.passed?
      end

      def test_captures_command_output
        result = Verifier.new("echo marker_xyz; exit 1").run
        refute result.passed?
        assert_includes result.output, "marker_xyz"
      end

      def test_runs_in_work_dir
        with_tmp_dir do |dir|
          dir.join("sentinel_file").write("x")
          result = Verifier.new("ls", work_dir: dir.to_s).run
          assert result.passed?
          assert_includes result.output, "sentinel_file"
        end
      end

      def test_timeout_fails_and_reports
        result = Verifier.new("sleep 5", timeout: 0.2).run
        refute result.passed?
        assert_includes result.output, "timed out"
      end

      def test_result_tells_a_timeout_from_a_failed_command
        assert Verifier.new("sleep 5", timeout: 0.2).run.timed_out?
        refute Verifier.new("exit 7").run.timed_out?
        refute Verifier.new("true").run.timed_out?
      end

      def test_result_defaults_to_not_timed_out
        refute Verifier::Result.new(passed: false, output: "boom").timed_out?
      end

      def test_output_is_clamped
        result = Verifier.new(%q(ruby -e 'print "a" * 6000')).run
        assert result.passed?
        assert_operator result.output.length, :<=, Verifier::MAX_OUTPUT + 32
        assert_includes result.output, "truncated"
      end

      def test_signaled_command_does_not_pass
        refute Verifier.new("kill -KILL $$").run.passed?
      end

      def test_invalid_bytes_in_output_do_not_raise
        result = Verifier.new(%q(printf 'ok \343'; exit 0)).run
        assert result.passed?
        assert_includes result.output, "ok"
      end

      def test_zero_and_nil_timeout_mean_no_limit
        [0, nil].each do |timeout|
          result = Verifier.new("sleep 0.2; echo done", timeout: timeout).run
          assert result.passed?
          assert_equal "done", result.output
        end
      end

      def test_combines_stdout_and_stderr
        assert_equal "out\nerr", Verifier.new("echo out; echo err >&2").run.output
      end

      def test_command_that_cannot_be_started_fails_with_the_error
        result = Verifier.new("no_such_command_xyz").run
        refute result.passed?
        refute result.timed_out?
        assert_equal "[verification could not start: No such file or directory - no_such_command_xyz]", result.output
      end

      def test_missing_work_dir_fails_with_the_error
        result = Verifier.new("true", work_dir: "/no/such/dir").run
        refute result.passed?
        assert_includes result.output, "/no/such/dir"
      end

      def test_run_streams_keeps_stdout_and_stderr_apart
        streams = Verifier.new("echo out; echo err >&2; exit 3").run_streams
        assert_equal ["out\n", "err\n", 3], [streams.stdout, streams.stderr, streams.status.exitstatus]
        refute streams.timed_out?
      end

      def test_run_streams_reports_a_start_error_instead_of_raising
        [Verifier.new("no_such_command_xyz"), Verifier.new("true", work_dir: "/no/such/dir")].each do |verifier|
          streams = verifier.run_streams
          refute streams.timed_out?
          assert_includes streams.explain("no number"), "could not start: No such file or directory"
        end
      end

      def test_run_streams_stops_the_command_at_the_timeout
        streams = Verifier.new("echo started; echo why >&2; sleep 30", timeout: LIMIT).run_streams
        assert streams.timed_out?
        assert_equal "started\n", streams.stdout
        assert_equal "why\n", streams.stderr
      end

      def test_explain_names_a_signal
        assert_equal "no number (signal 9)", Verifier.new("kill -KILL $$").run_streams.explain("no number")
      end

      def test_excerpt_is_one_line_and_keeps_both_ends_of_a_long_stderr
        assert_empty Verifier::Streams.new(stderr: " \n").excerpt
        assert_equal "a b", Verifier::Streams.new(stderr: "a\n  b\n").excerpt
        long = Verifier::Streams.new(stderr: "first #{"x" * 2_000} last").excerpt
        assert long.start_with?("first ")
        assert long.end_with?(" last")
        assert_equal 305, long.length
      end

      # The commands below print before they hang. The limit leaves room for a
      # slow start on a loaded machine; the 30s sleep is far past every bound.
      LIMIT = 1.0
      # Limit + SIGKILL grace + generous slack, still well short of the sleep.
      BOUND = LIMIT + ProcessGroup::KILL_GRACE + 8

      def test_timeout_keeps_partial_output
        assert_stopped("echo started; sleep 30")
      end

      def test_timeout_stops_a_command_that_ignores_term
        assert_stopped("trap '' TERM; echo started; sleep 30")
      end

      def test_timeout_stops_a_command_that_closed_its_output
        assert_stopped("echo started; exec >/dev/null 2>&1; sleep 30")
      end

      def test_timeout_stops_a_background_child_that_outlives_the_leader
        with_tmp_dir do |dir|
          pid_file = dir.join("child.pid")
          assert_stopped("(trap '' TERM; exec sleep 30) & echo $! > #{pid_file}; echo started")
          assert_gone(Integer(pid_file.read))
        end
      end

      def test_timeout_note_survives_clamping
        result = Verifier.new("printf 'a%.0s' $(seq 6000); sleep 30", timeout: LIMIT).run
        refute result.passed?
        assert_includes result.output, "[output truncated]"
        assert result.output.end_with?("[verification timed out after #{LIMIT}s]")
      end

      def test_timeout_without_output_reports_only_the_note
        assert_equal "[verification timed out after 0.2s]", Verifier.new("sleep 30", timeout: 0.2).run.output
      end

      private

      def assert_stopped(command)
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        result  = Verifier.new(command, timeout: LIMIT).run
        elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started

        assert_equal false, result.passed?
        assert_equal "started\n[verification timed out after #{LIMIT}s]", result.output
        assert_operator elapsed, :>=, LIMIT
        assert_operator elapsed, :<, BOUND
      end

      # A killed orphan stays visible until init reaps it, so allow a moment.
      def assert_gone(pid)
        100.times do
          Process.kill(0, pid)
          sleep 0.05
        end
        flunk "process #{pid} is still running"
      rescue Errno::ESRCH
        pass
      end
    end
  end
end

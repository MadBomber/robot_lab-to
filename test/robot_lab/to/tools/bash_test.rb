# frozen_string_literal: true

require "test_helper"

module RobotLab
  module To
    module Tools
      class BashTest < Minitest::Test
        def test_runs_command_and_reports_exit_zero
          out = Bash.new.execute(command: "echo hello")
          assert_includes out, "[exit 0]"
          assert_includes out, "hello"
        end

        def test_captures_nonzero_exit
          out = Bash.new.execute(command: "exit 3")
          assert_includes out, "[exit 3]"
        end

        def test_captures_stderr
          out = Bash.new.execute(command: "echo oops 1>&2")
          assert_includes out, "oops"
        end

        def test_run_returns_output_and_status
          out, status = Bash.new.run("printf abc", 5)
          assert_equal "abc", out
          assert_equal "0", status
        end

        def test_signal_killed_command_has_an_empty_exit_status
          assert_equal "[exit ]\n", Bash.new.execute(command: "kill -KILL $$")
        end

        def test_output_is_capped
          out = Bash.new.execute(command: "head -c 40000 /dev/zero | tr '\\0' a")
          assert_equal "[exit 0]\n#{"a" * Bash::MAX_OUTPUT}\n[output truncated]", out
        end

        def test_invalid_bytes_are_returned_as_they_are
          out, status = Bash.new.run(%q(printf '\377abc'), 10)
          assert_equal "0", status
          assert_equal "\xFFabc", out
        end

        def test_unusable_working_directory_is_an_error
          Dir.stub(:pwd, "/no/such/directory") do
            out, status = Bash.new.run("true", 10)
            assert_empty out
            assert_match(/\Aerror: /, status)
          end
        end

        def test_stdin_is_empty_rather_than_open
          assert_result "done\n", "0", Bash.new.run("cat; echo done", 20)
        end

        def test_limit_is_the_requested_timeout_when_positive
          assert_equal 5, Bash.new(timeout: 9).limit_for(5)
        end

        def test_limit_cannot_be_turned_off
          [nil, 0, -5].each do |timeout|
            assert_equal 9, Bash.new(timeout: 9).limit_for(timeout)
            assert_equal Bash::DEFAULT_TIMEOUT, Bash.new(timeout: timeout).limit_for(timeout)
          end
        end

        def test_unusable_timeouts_from_the_llm_get_the_default_limit
          tool = Bash.new(timeout: 0.3)
          [0, "soon"].each do |timeout|
            assert_equal "[exit timeout]\n", tool.execute(command: "sleep 30", timeout: timeout)
          end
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

        def test_timeout_stops_background_children
          with_tmp_dir do |dir|
            pid_file = dir.join("child.pid")
            assert_stopped("(trap '' TERM; exec sleep 30) & echo $! > #{pid_file}; echo started; wait")
            assert_gone(Integer(pid_file.read))
          end
        end

        # `server &`: the call returns once the shell exits, although the server
        # still holds the output open, and the server is left running.
        def test_background_process_outlives_a_command_that_finished
          with_tmp_dir do |dir|
            pid_file = dir.join("server.pid")
            result = Bash.new.run("sleep 30 & echo $! > #{pid_file}; echo started", 20)
            pid = Integer(pid_file.read)
            assert_result "started\n", "0", result
            assert_equal 1, Process.kill(0, pid)
          ensure
            Process.kill("KILL", pid) if pid
          end
        end

        def test_output_printed_just_after_the_shell_exits_is_kept
          assert_result "now\nlate\n", "0", Bash.new.run("(sleep 0.2; echo late) & echo now", 20)
        end

        private

        def assert_result(output, status, result)
          assert_equal [output, status], result
        end

        # Also checks that no thread leaks an exception trace to stderr.
        def assert_stopped(command)
          started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          assert_silent { assert_result "started\n", "timeout", Bash.new.run(command, LIMIT) }
          elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started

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
end

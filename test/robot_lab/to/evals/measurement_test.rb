# frozen_string_literal: true

require "test_helper"

module RobotLab
  module To
    module Evals
      class MeasurementTest < Minitest::Test
        def test_first_number
          { "87.5" => 87.5, "score: -3 of 10" => -3.0, "none" => nil, "" => nil }.each do |text, expected|
            assert_equal [expected], [Measurement.first_number(text)]
          end
        end

        def test_take_returns_a_value_without_a_problem
          assert_equal Measurement.new(value: 12.0, problem: nil), Measurement.take("echo 12")
        end

        def test_take_finds_a_number_past_the_output_clamp
          command = %q(ruby -e 'print "a" * 6000, " 0.7"')
          assert_in_delta 0.7, Measurement.take(command).value
        end

        # Well past the size of a pipe buffer (64 KB).
        def test_take_is_not_blocked_by_a_chatty_stderr
          command = %q(ruby -e '$stderr.print "7" * 300_000; print 0.7')
          assert_in_delta 0.7, Measurement.take(command, timeout: 20).value
        end

        def test_take_runs_in_work_dir
          with_tmp_dir do |dir|
            dir.join("score").write("9")
            assert_in_delta 9.0, Measurement.take("cat score", work_dir: dir.to_s).value
          end
        end

        def test_from_reports_a_timeout_even_with_a_number
          assert_equal Measurement.new(value: nil, problem: "timed out after 3s"),
                       Measurement.from(Verifier::Streams.new(stdout: "99"), timeout: 3)
        end

        def test_from_reports_a_start_error
          assert_equal "could not start: nope", Measurement.from(Verifier::Streams.new(error: "nope")).problem
        end
      end
    end
  end
end

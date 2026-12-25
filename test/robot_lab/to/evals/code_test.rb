# frozen_string_literal: true

require "test_helper"

module RobotLab
  module To
    module Evals
      class CodeTest < Minitest::Test
        def test_no_verify_and_no_measure_is_open_gate_and_progress
          score = Code.new.score(context)
          assert score.gate_ok?
          assert score.improved?, "any change is progress when nothing is measured"
          refute score.met_target?
          assert_nil score.value
        end

        def test_passing_verify_opens_the_gate
          assert Code.new(verify: "true").score(context).gate_ok?
        end

        def test_failing_verify_closes_the_gate_and_captures_output
          score = Code.new(verify: "echo boom; exit 1").score(context)
          refute score.gate_ok?
          assert_includes score.output, "boom"
        end

        def test_measure_parses_first_number_as_value
          score = Code.new(measure: "echo 87.5").score(context)
          assert_in_delta 87.5, score.value
        end

        def test_improved_when_value_beats_parent
          score = Code.new(measure: "echo 90").score(context(previous_value: 80.0))
          assert score.improved?
        end

        def test_not_improved_when_value_does_not_beat_parent
          score = Code.new(measure: "echo 90").score(context(previous_value: 95.0))
          refute score.improved?
        end

        def test_first_measured_iteration_counts_as_improvement
          score = Code.new(measure: "echo 12").score(context(previous_value: nil))
          assert score.improved?
        end

        def test_met_target_when_value_reaches_target
          assert Code.new(measure: "echo 90", target: 90.0).score(context).met_target?
        end

        def test_not_met_target_below_target
          refute Code.new(measure: "echo 89", target: 90.0).score(context).met_target?
        end

        def test_no_target_never_meets
          refute Code.new(measure: "echo 500").score(context).met_target?
        end

        def test_detail_summarizes_gate_and_measure
          detail = Code.new(verify: "true", measure: "echo 42").score(context).detail
          assert_includes detail, "verify=true"
          assert_includes detail, "measure=42"
        end

        def test_measure_that_hangs_silently_has_no_value_and_is_no_improvement
          assert_timed_out Code.new(measure: "sleep 30", timeout: 1).score(context(previous_value: 0.5))
        end

        def test_measure_that_prints_then_hangs_ignores_the_partial_number
          assert_timed_out Code.new(measure: "echo 99; sleep 30", timeout: 1).score(context(previous_value: 0.5))
        end

        def test_timed_out_measure_does_not_meet_the_target
          assert_timed_out Code.new(measure: "echo 99; sleep 30", target: 1.0, timeout: 1).score(context)
        end

        def test_timed_out_measure_keeps_the_gate_verdict_and_output
          score = Code.new(verify: "echo boom; exit 1", measure: "sleep 30", timeout: 1).score(context)
          refute score.gate_ok?
          assert_equal "boom", score.output
          assert_equal "verify=false measure=timed out after 1s", score.detail
        end

        # The verdict comes from Result#timed_out?, not from the output text.
        def test_finished_measure_that_mentions_a_timeout_still_scores
          score = Code.new(measure: "echo '[verification timed out after 7s]'").score(context(previous_value: 1.0))
          assert_in_delta 7.0, score.value
          assert score.improved?
        end

        def test_measure_that_prints_no_number_is_no_improvement
          ["echo done", "true"].each do |measure|
            assert_unmeasured "no number on stdout (exit 0)", score_measure(measure)
          end
        end

        def test_number_on_stderr_is_not_the_score
          assert_unmeasured "no number on stdout (exit 1): boom at line 42",
                            score_measure('echo "boom at line 42" >&2; exit 1')
        end

        def test_warning_on_stderr_does_not_replace_the_score
          score = score_measure('echo "warning: 3 deprecations" >&2; echo 0.7')
          assert_in_delta 0.7, score.value
          assert score.improved?
          refute score.met_target?
        end

        def test_nonzero_exit_keeps_a_number_on_stdout
          score = score_measure("echo 0.7; exit 1")
          assert_in_delta 0.7, score.value
          assert score.improved?
        end

        def test_measure_that_cannot_be_started_is_no_improvement
          assert_unmeasured "could not start: No such file or directory", score_measure("no_such_command_xyz")
        end

        def test_unmeasured_first_iteration_is_no_improvement
          refute Code.new(measure: "echo done").score(context(previous_value: nil)).improved?
        end

        def test_verify_that_cannot_be_started_closes_the_gate
          score = Code.new(verify: "no_such_command_xyz").score(context)
          refute score.gate_ok?
          refute score.improved?
          assert_includes score.output, "could not start: No such file or directory"
        end

        def test_missing_work_dir_closes_the_gate_and_gives_no_score
          score = Code.new(verify: "true", measure: "echo 5", work_dir: "/no/such/dir").score(context)
          refute score.gate_ok?
          assert_nil score.value
          assert_includes score.output, "/no/such/dir"
          assert_includes score.detail, "measure=could not start"
        end

        private

        def score_measure(measure)
          Code.new(verify: "true", measure: measure, target: 1.0).score(context(previous_value: 0.5))
        end

        def assert_timed_out(score)
          assert_unmeasured "timed out after 1s", score
        end

        def assert_unmeasured(problem, score)
          assert score.gate_ok?
          assert_nil score.value
          refute score.improved?
          refute score.met_target?
          assert_includes score.detail, "measure=#{problem}"
        end

        def context(previous_value: nil)
          Context.new(work_dir: Dir.pwd, previous_ref: "HEAD", previous_value: previous_value,
                      objective: "obj", iteration: 1)
        end
      end
    end
  end
end

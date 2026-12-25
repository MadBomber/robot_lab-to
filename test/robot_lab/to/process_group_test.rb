# frozen_string_literal: true

require "test_helper"
require "open3"

module RobotLab
  module To
    class ProcessGroupTest < Minitest::Test
      Group = ProcessGroup

      def test_signal_refuses_ids_that_are_not_a_child_group
        Process.stub(:kill, ->(*) { flunk "must not signal" }) do
          [nil, "5", -1, 0, 1, Process.getpgrp].each { |pid| refute Group.signal("TERM", pid) }
        end
      end

      def test_signal_addresses_the_group_not_the_process
        sent = nil
        Process.stub(:kill, ->(*args) { sent = args }) do
          assert Group.signal("TERM", 99_999_999)
        end
        assert_equal ["TERM", -99_999_999], sent
      end

      def test_signal_is_false_when_the_group_is_gone
        Process.stub(:kill, ->(*) { raise Errno::ESRCH }) do
          refute Group.signal("TERM", 99_999_999)
          refute Group.alive?(99_999_999)
        end
      end

      def test_terminate_kills_after_the_grace_period
        assert_equal %w[TERM KILL], signals_sent(0.1) { true }
      end

      def test_terminate_stops_at_a_group_that_is_already_gone
        assert_equal ["TERM"], signals_sent(0.1) { raise Errno::ESRCH }
      end

      def test_drain_collects_until_eof
        IO.pipe do |reader, writer|
          writer.write("a" * 5_000)
          writer.close
          buffer = +""
          Group.drain(reader, buffer)
          assert_equal 5_000, buffer.length
        end
      end

      def test_text_replaces_a_character_cut_in_half
        assert_predicate Group.text("ok \xE3".b), :valid_encoding?
      end

      def test_finished_within_needs_both_the_process_and_its_output
        done    = Thread.new { nil }
        hanging = Thread.new { sleep }
        assert Group.finished_within?(1, done, done)
        refute Group.finished_within?(0.05, done, hanging)
        refute Group.finished_within?(0.05, hanging, done)
      ensure
        hanging&.kill
      end

      def test_finished_within_ignores_output_it_is_not_given
        assert Group.finished_within?(1, Thread.new { nil })
      end

      def test_collect_returns_raw_bytes_and_supervise_valid_text
        assert_equal "\xFFabc".b, spawn_group(%q(printf '\377abc')) { |out, wait| Group.collect([out], wait, 10) }.flatten.first
        assert_equal "\uFFFDabc", spawn_group(%q(printf '\377abc')) { |out, wait| Group.supervise([out], wait, 10) }.flatten.first
      end

      def test_collect_without_linger_holds_background_output_to_the_limit
        (output,), status = spawn_group("sleep 30 & echo started") { |out, wait| Group.collect([out], wait, 1) }
        assert_nil status
        assert_equal "started\n", output
      end

      def test_collect_with_linger_returns_after_the_child_exits
        pid = nil
        (output,), status = spawn_group("sleep 30 & echo started") do |out, wait|
          pid = wait.pid
          Group.collect([out], wait, 20, linger: 0.1)
        end
        assert_predicate status, :success?
        assert_equal "started\n", output
        assert Group.alive?(pid), "the background process must be left running"
      ensure
        Group.terminate(pid) if pid
      end

      def test_supervise_keeps_the_streams_apart_and_in_order
        texts, status = Open3.popen3("echo out; printf 'err\\377' >&2", pgroup: true) do |stdin, out, err, wait|
          stdin.close
          Group.supervise([out, err], wait, 10)
        end
        assert_predicate status, :success?
        assert_equal ["out\n", "err\uFFFD"], texts
      end

      def test_collect_stops_the_group_when_interrupted
        pid = nil
        runner = Thread.new do
          spawn_group("sleep 30") do |out, wait|
            pid = wait.pid
            Group.collect([out], wait, 20)
          end
        rescue Interrupt
          :interrupted
        end
        sleep 0.01 until pid && runner.status == "sleep"
        runner.raise(Interrupt)
        assert runner.join(10), "the interrupt must not wait for the command"
        assert_equal :interrupted, runner.value
      end

      private

      def spawn_group(command)
        Open3.popen2e(command, pgroup: true) do |stdin, out, wait|
          stdin.close
          yield out, wait
        end
      end

      # Names of the real signals terminate sends, leaving out liveness checks.
      def signals_sent(grace)
        sent = []
        Process.stub(:kill, lambda { |name, _pid|
          sent << name
          yield
        }) { Group.terminate(99_999_999, grace: grace) }
        sent - [0]
      end
    end
  end
end

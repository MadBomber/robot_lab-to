# frozen_string_literal: true

module RobotLab
  module To
    module Evals
      # What a measure command yielded: a value, or the problem that kept it from
      # having one. Exactly one of the two is nil.
      #
      # The value is the first number on stdout. The exit status does not matter:
      # some valid measures exit non-zero, such as a linter that found problems.
      # stderr is never searched for a number; it only explains a missing one.
      Measurement = Data.define(:value, :problem) do
        # Run command and read its measurement. Never raises for a command that
        # cannot be started; that is a problem like any other.
        #
        # @param timeout [Numeric, nil] seconds; 0 or nil means no limit
        # @return [Measurement]
        def self.take(command, work_dir: Dir.pwd, timeout: 600)
          from(Verifier.new(command, work_dir: work_dir, timeout: timeout).run_streams, timeout: timeout)
        end

        # @param streams [Verifier::Streams]
        # @param timeout [Numeric, nil] the limit the command ran under
        # @return [Measurement]
        def self.from(streams, timeout: nil)
          return new(value: nil, problem: "timed out after #{timeout}s") if streams.timed_out?

          value = first_number(streams.stdout)
          new(value: value, problem: (streams.explain("no number on stdout") unless value))
        end

        # @return [Float, nil]
        def self.first_number(text)
          text[/-?\d+(?:\.\d+)?/]&.to_f
        end
      end
    end
  end
end

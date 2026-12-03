# frozen_string_literal: true

module RubyCdk
  module Cli
    # The repeatable -c/--context options: "KEY=VALUE" words that become the
    # context an app reads through RubyCdk::App#context and
    # RubyCdk::App#try_get_context.
    #
    # This is the command line's context, not the lookup cache of
    # RubyCdk::Context (the cdk.context.json of decision D-022): the two are
    # separate on purpose.
    module ContextOptions
      # The words as a Hash of String keys and values. An option that was not
      # given, or an empty list, is no context. A value may hold "=" itself;
      # only the first one separates the key. Raises Cli::Usage for a word
      # without "=", a blank key, or a key given twice.
      def self.parse(words, command:)
        Array(words).each_with_object({}) do |word, context|
          key, value = word.to_s.split("=", 2)
          if value.nil?
            Kernel.raise Usage.new("-c/--context takes KEY=VALUE, and #{word.to_s.strip.inspect} is not one",
              next_step: next_step(command))
          end
          if key.strip.empty?
            Kernel.raise Usage.new("-c/--context needs a key before the first =, and #{word.inspect} has none",
              next_step: next_step(command))
          end
          if context.key?(key)
            Kernel.raise Usage.new("-c/--context names #{key.inspect} twice: #{context[key].inspect} and #{value.inspect}",
              next_step: "Run `ruby-cdk #{command}` again with #{key}=VALUE once.")
          end

          context[key] = value
        end
      end

      def self.next_step(command)
        "Run `ruby-cdk #{command}` again with -c KEY=VALUE."
      end
      private_class_method :next_step
    end
  end
end

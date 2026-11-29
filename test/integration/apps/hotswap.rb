# frozen_string_literal: true

require "ruby-cdk"

module Integration
  module Apps
    # The stack of the hotswap scenario (test/integration/aws/lambda.rb): one
    # Lambda function whose code is a zipped directory, with the role that runs
    # it and the log group its logs land in.
    #
    # The scenario builds this class again for each of its legs, with other
    # arguments, because `--hotswap` classifies a diff of the deployed template
    # against the synthesized one: a leg that changed only a parameter's value
    # would synthesize the same template, and the fast path would never run.
    # The keyword arguments are what the legs vary, and each is a different
    # thing to the fast path (lib/ruby_cdk/deploy/hotswap.rb):
    #
    #   memory_size, description    function properties the fast path carries
    #   role_description            a change to another resource, which refuses
    #
    # The function's name comes from `unique_name`, stable across deploys and
    # made of the stack's env, so the log group's name is a literal, as in
    # examples/lambda, and the function's name is written in the template: the
    # fast path reports a function by that name.
    class Hotswap < RubyCdk::Stack
      # The directory the asset zips: the handler file and nothing else.
      CODE_DIR = File.join(__dir__, "hotswap")

      attr_reader :role, :function

      # The keyword arguments other than those of RubyCdk::Stack are the two
      # groups above; nil is the construct's own default, and writes no
      # property. They are kept in one variable of this class's own: a Stack
      # has a `@description` of its own, the template's, which the superclass
      # assigns in its initialize.
      def initialize(scope, id, memory_size: 128, description: nil, role_description: nil, **options)
        @varying = { memory_size: memory_size, description: description, role_description: role_description }
        super(scope, id, **options)
      end

      def build
        @role = RubyCdk::IAM::Role.new(self, "Role",
          assumed_by: "lambda.amazonaws.com",
          managed_policy_arns: [ RubyCdk::Lambda::Function::BASIC_EXECUTION_POLICY_ARN ],
          description: @varying[:role_description])
        @function = RubyCdk::Lambda::Function.new(self, "Fn",
          code: asset.zip(CODE_DIR),
          handler: "app.handler",
          role: @role,
          function_name: function_name,
          memory_size: @varying[:memory_size],
          description: @varying[:description])
      end

      private

      # "<stack name>-function-<8 hex>": needs the concrete env every
      # integration app is built with.
      def function_name
        @function_name ||= unique_name("function")
      end
    end
  end
end

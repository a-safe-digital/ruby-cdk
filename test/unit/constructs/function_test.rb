# frozen_string_literal: true

require "test_helper"
require "ruby_cdk/constructs"
require "ruby_cdk/test"
require "support/core_helpers"

# This tool's own tests of the Lambda function, what no CDK case reaches here
# (docs/07-testing.md section 10): the log group that travels with the
# function, the runtime default, and the two ways the function can be used
# twice in one stack.
class ConstructsFunctionTest < CoreHelpers::TestCase
  INLINE_CODE = { "ZipFile" => "export.handler" }.freeze

  def test_the_default_runtime_is_the_one_pinned_in_the_file_header
    built, fn = build_stack do
      RubyCdk::Lambda::Function.new(self, "Fn", code: INLINE_CODE, handler: "app.handler")
    end

    assert_equal RubyCdk::Lambda::Function::DEFAULT_RUNTIME, fn.runtime
    template(built).has_resource_properties("AWS::Lambda::Function", {
      "Runtime" => RubyCdk::Lambda::Function::DEFAULT_RUNTIME
    })
  end

  # The CDK's two name validations and the description check
  # (function.ts:1009-1022 at the pinned commit), which the origin's own test
  # file does not exercise: 64 characters and the name's alphabet, 256 for the
  # description. The origin has no cases for them, so the parity header does
  # not move.
  def test_a_name_over_64_characters_is_refused_with_the_cdk_s_words
    error = assert_raises(RubyCdk::UsageError) do
      build_stack do
        RubyCdk::Lambda::Function.new(self, "Fn", code: INLINE_CODE, handler: "app.handler",
          function_name: "a" * 65)
      end
    end

    assert_match(/Function name can not be longer than 64 characters but has 65/, error.message)
  end

  def test_a_name_with_characters_outside_the_cdk_s_alphabet_is_refused
    error = assert_raises(RubyCdk::UsageError) do
      build_stack do
        RubyCdk::Lambda::Function.new(self, "Fn", code: INLINE_CODE, handler: "app.handler",
          function_name: "has space")
      end
    end

    assert_match(/Function name has space can contain only letters, numbers, hyphens, or underscores/, error.message)
  end

  def test_a_description_over_256_characters_is_refused
    error = assert_raises(RubyCdk::UsageError) do
      build_stack do
        RubyCdk::Lambda::Function.new(self, "Fn", code: INLINE_CODE, handler: "app.handler",
          description: "d" * 257)
      end
    end

    assert_match(/Function description can not be longer than 256 characters but has 257/, error.message)
  end

  def test_a_valid_name_and_description_are_written
    built, = build_stack do
      RubyCdk::Lambda::Function.new(self, "Fn", code: INLINE_CODE, handler: "app.handler",
        function_name: "valid-name_1", description: "kept")
    end

    template(built).has_resource_properties("AWS::Lambda::Function", {
      "FunctionName" => "valid-name_1",
      "Description" => "kept"
    })
  end

  def test_a_function_used_twice_carries_two_roles_two_log_groups_and_two_functions
    app = build_app(env: TEST_ENV)
    stack = RubyCdk::Stack.new(app, "stack") do
      RubyCdk::Lambda::Function.new(self, "Fn", code: INLINE_CODE, handler: "a.handler", function_name: "one")
      RubyCdk::Lambda::Function.new(self, "Fn2", code: INLINE_CODE, handler: "b.handler", function_name: "two")
    end
    template = RubyCdk::Test.template(stack)

    template.resource_count_is("AWS::Lambda::Function", 2)
    template.resource_count_is("AWS::IAM::Role", 2)
    template.resource_count_is("AWS::Logs::LogGroup", 2)
    template.has_resource_properties("AWS::Logs::LogGroup", { "LogGroupName" => "/aws/lambda/one" })
    template.has_resource_properties("AWS::Logs::LogGroup", { "LogGroupName" => "/aws/lambda/two" })
  end

  def test_a_function_without_a_name_creates_a_log_group_without_a_name
    built, = build_stack do
      RubyCdk::Lambda::Function.new(self, "Fn", code: INLINE_CODE, handler: "app.handler")
    end

    template(built).has_resource_properties("AWS::Logs::LogGroup", {
      "LogGroupName" => RubyCdk::Test.absent(),
      "RetentionInDays" => 731
    })
  end

  def test_a_role_given_to_the_function_is_used_not_replaced
    built, (role, fn) = build_stack do
      role = RubyCdk::IAM::Role.new(self, "Custom", assumed_by: "lambda.amazonaws.com")
      fn = RubyCdk::Lambda::Function.new(self, "Fn", code: INLINE_CODE, handler: "app.handler", role: role)
      [ role, fn ]
    end

    assert_equal role, fn.role
    template(built).has_resource_properties("AWS::Lambda::Function", {
      "Role" => { "Fn::GetAtt" => [ "CustomResource", "Arn" ] }
    })
    template(built).resource_count_is("AWS::IAM::Role", 1)
  end

  def test_a_grant_to_the_function_s_role_lands_on_the_service_role
    built, fn = build_stack do
      RubyCdk::Lambda::Function.new(self, "Fn", code: INLINE_CODE, handler: "app.handler")
    end

    grant = fn.grant_invoke(fn.role)

    assert grant.applied?
    template(built).has_resource_properties("AWS::IAM::Policy", {
      "PolicyDocument" => {
        "Statement" => [ {
          "Action" => "lambda:InvokeFunction",
          "Effect" => "Allow",
          "Resource" => [
            { "Fn::Join" => [ "", [ { "Fn::GetAtt" => [ "FnResource", "Arn" ] }, ":*" ] ] },
            { "Fn::GetAtt" => [ "FnResource", "Arn" ] }
          ]
        } ],
        "Version" => "2012-10-17"
      },
      "Roles" => [ { "Ref" => "FnServiceRoleResource" } ]
    })
  end

  def test_code_that_is_neither_an_asset_nor_a_hash_is_refused
    error = assert_raises(RubyCdk::UsageError) do
      build_stack { RubyCdk::Lambda::Function.new(self, "Fn", code: "app.rb", handler: "app.handler") }
    end

    assert_match(/the code must be an asset of the stack/, error.message)
  end

  def test_an_empty_runtime_or_handler_is_refused
    assert_raises(RubyCdk::UsageError) do
      build_stack { RubyCdk::Lambda::Function.new(self, "Fn", code: INLINE_CODE, handler: "") }
    end
    assert_raises(RubyCdk::UsageError) do
      build_stack { RubyCdk::Lambda::Function.new(self, "Fn", code: INLINE_CODE, handler: "app.handler", runtime: "") }
    end
  end

  def test_the_log_retention_travels_to_the_log_group
    built, fn = build_stack do
      RubyCdk::Lambda::Function.new(self, "Fn", code: INLINE_CODE, handler: "app.handler", function_name: "fn", log_retention: 14)
    end

    assert_equal 14, fn.log_group.retention_days
    template(built).has_resource_properties("AWS::Logs::LogGroup", { "RetentionInDays" => 14 })
  end

  def test_function_name_permission_validations_and_log_group_helpers
    built, pair = build_stack do
      fn = RubyCdk::Lambda::Function.new(self, "Fn", code: INLINE_CODE, handler: "app.handler")
      role = RubyCdk::IAM::Role.new(self, "Reader", assumed_by: "lambda.amazonaws.com")
      fn.log_group.grant_read_write(role)
      [ fn, role ]
    end
    fn, = pair

    assert_equal({ "Ref" => "FnResource" }, fn.function_name)
    assert_equal({ "Ref" => "FnLogGroupResource" }, fn.log_group.log_group_name)
    template(built).has_resource_properties("AWS::IAM::Policy", {
      "PolicyDocument" => {
        "Statement" => [ {
          "Action" => RubyCdk::Logs::LogGroup::READ_ACTIONS + RubyCdk::Logs::LogGroup::WRITE_ACTIONS,
          "Effect" => "Allow",
          "Resource" => RubyCdk::Test.any_value
        } ]
      }
    })

    assert_raises(RubyCdk::UsageError) { fn.add_permission("BadAct", principal: "events.amazonaws.com", action: "") }
    assert_raises(RubyCdk::UsageError) { fn.add_permission("BadPrin", principal: "") }
    assert_raises(RubyCdk::UsageError) { fn.add_permission("BadArn", principal: "events.amazonaws.com", source_arn: 123) }
    assert_raises(RubyCdk::UsageError) { fn.add_permission("BadAcct", principal: "events.amazonaws.com", source_account: 123) }
    assert_raises(RubyCdk::UsageError) { build_stack { RubyCdk::Logs::LogGroup.new(self, "L", log_group_name: "") } }
    assert_raises(RubyCdk::UsageError) { build_stack { RubyCdk::Logs::LogGroup.new(self, "L", retention_days: 0) } }
  end

  private

  # One stack in an App with the test env, whose build is the block. Answers
  # [stack, the block's value].
  def build_stack(&body)
    app = build_app(env: TEST_ENV)
    value = nil
    built = RubyCdk::Stack.new(app, "Stack") do
      value = instance_eval(&body)
    end
    [ built, value ]
  end

  def template(stack)
    RubyCdk::Test.template(stack)
  end
end

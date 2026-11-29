# frozen_string_literal: true

# Ported from the AWS CDK.
#
#   Origin:  packages/aws-cdk/test/cli/diff-options.test.ts,
#            in aws/aws-cdk-cli
#   Commit:  f7c9dca95f440a076c2abd61b66b984624b8548e (main, read on 2026-11-29)
#   Licence: Apache-2.0
#
# The origin holds 10 test declarations and 3 test.each tables with 9 rows
# between them: 19 cases. Each ported one keeps its name, as a comment above
# the test. The scenarios there run the CDK's `exec` over the parsed words
# with CdkToolkit.diff mocked, and read the options the mock was called with;
# here they run `ruby-cdk diff` in process, over an app of one stack, with the
# scripted fake of deploy/fakes.rb answering get_template, and read the exit
# code the option decided.
#
# Changed, with nothing else in a scenario, an input or an outcome:
#   - "passes --fail-on=%s through to CdkToolkit.diff" read the category off
#     the mock's argument. Here it is read off what it decides: each row
#     diffs the one stack whose change is of that kind alone and asserts exit
#     1, which no other category gives there (never: exit 0 whatever the diff).
#   - The origin's app is `echo` and no stack synthesizes, the toolkit being
#     mocked; the stacks here are synthesized, so each case names the stack
#     whose diff holds the kind of change it needs.
#   - "defaults to never when the enableDiffNoFail feature flag is enabled"
#     sets the CDK's context flag aws-cdk:enableDiffNoFail=true. This tool has
#     no context; the flag is on when nothing configures it (aws-cdk-lib,
#     cx-api/lib/features.ts:196-213 at 2.260.0), so the default is the same
#     never.
#
# Not ported, with the reason, case by case:
#
#   This tool's diff reads the deployed template through get_template and
#   prices replacements from the schema model; it creates no change set
#   (architecture section 10), so the origin's options for its change-set
#   method have no counterpart:
#   - diff --change-set-name > passes through to CdkToolkit.diff; defaults to
#     undefined; cannot be used with --method=template; cannot be used with
#     --no-change-set (there is no --change-set-name, --method or
#     --no-change-set here);
#   - diff --parameters > passes global and stack-qualified values, preserving
#     equals signs and empty values; defaults to an empty map; uses the last
#     value for a repeated key (diff takes no --parameters: it passes nothing
#     to CloudFormation to resolve);
#   - diff --parameters > rejects parameters for template comparison
#     (test.each: --method=template; --no-change-set;
#     --template=old-template.json), 3 cases (none of the three options exists
#     here).
#
# Parity: 19 cases in the origin; 9 ported; 10 not ported; 5 tests.

require "test_helper"
require "support/cli_helpers"

module CdkCli
  # The options of `diff` as the CDK's CLI hands them to its toolkit: the
  # describe('diff --fail-on') of the origin.
  class DiffOptionsTest < CliHelpers::TestCase
    QUEUE_30 = 'resource("Queue", "AWS::SQS::Queue", properties: { "VisibilityTimeout" => 30 })'
    QUEUE_60 = 'resource("Queue", "AWS::SQS::Queue", properties: { "VisibilityTimeout" => 60 })'
    ROLE = 'resource("Role", "AWS::IAM::Role", properties: { "AssumeRolePolicyDocument" => { "Statement" => { "Effect" => "Allow", ' \
      '"Principal" => { "Service" => "lambda.amazonaws.com" }, "Action" => "sts:AssumeRole" } } })'
    OLD_BUCKET = 'resource("Bucket", "AWS::S3::Bucket", properties: { "BucketName" => "old-name" })'
    NEW_BUCKET = 'resource("Bucket", "AWS::S3::Bucket", properties: { "BucketName" => "new-name" })'

    # The stacks the rows diff, each as [ what is deployed, what the app has ]:
    # a queue updated in place (a difference that neither broadens nor
    # destroys), the same queue (no difference), a role added (broadening), and
    # a bucket renamed (destructive: BucketName is create-only).
    IN_PLACE = [ QUEUE_30, QUEUE_60 ].freeze
    UNCHANGED = [ QUEUE_30, QUEUE_30 ].freeze
    BROADENING = [ QUEUE_30, "#{QUEUE_30}\n    #{ROLE}" ].freeze
    DESTRUCTIVE = [ OLD_BUCKET, NEW_BUCKET ].freeze

    def setup
      super
      @client = RubyCdk::Deploy::Fakes::CfnClient.new
      @aws = CliHelpers::FakeAws.new(cfn: @client)
    end

    def app_of(resources)
      <<~RUBY
        require "ruby-cdk"
        RubyCdk::App.new do |app|
          RubyCdk::Stack.new(app, "A") do
            #{resources}
          end
        end
      RUBY
    end

    # The stack as it was is synthesized first, so that the fake holds exactly
    # the template this tool writes for it; then the app becomes what it has.
    def given(stack)
      deployed, current = stack
      write_app(app_of(deployed))
      synthesized = cli("synth", "--quiet", "--out", "deployed")
      assert_equal 0, synthesized.code, "the deployed state synthesizes"
      @client.stack("A", status: "CREATE_COMPLETE", template: File.read(File.join(@dir, "deployed", "A.template.json")))
      write_app(app_of(current))
    end

    # test.each(['never', 'any-change', 'broadening', 'destructive'])
    # ('passes --fail-on=%s through to CdkToolkit.diff')
    def test_passes_fail_on_through
      [
        # [ failOn, the stack whose diff holds that kind of change alone, the exit code ]
        [ "never", IN_PLACE, 0 ],
        [ "any-change", IN_PLACE, 1 ],
        [ "broadening", BROADENING, 1 ],
        [ "destructive", DESTRUCTIVE, 1 ]
      ].each do |fail_on, stack, expected|
        given(stack)

        result = cli("diff", "A", "--fail-on=#{fail_on}", aws: @aws)

        assert_equal expected, result.code, "--fail-on=#{fail_on}"
      end
    end

    # test('--fail is an alias for --fail-on=any-change')
    def test_fail_is_an_alias_for_fail_on_any_change
      given(IN_PLACE)
      assert_equal 1, cli("diff", "A", "--fail", aws: @aws).code, "a difference: exit 1, as any-change"

      given(UNCHANGED)
      assert_equal 0, cli("diff", "A", "--fail", aws: @aws).code, "and no difference: exit 0, as any-change"
    end

    # test('--no-fail is an alias for --fail-on=never')
    def test_no_fail_is_an_alias_for_fail_on_never
      given(BROADENING)
      assert_equal 0, cli("diff", "A", "--no-fail", aws: @aws).code, "a broadening diff: exit 0, as never"

      given(DESTRUCTIVE)
      assert_equal 0, cli("diff", "A", "--no-fail", aws: @aws).code, "and a destructive one"
    end

    # test('defaults to never when the enableDiffNoFail feature flag is enabled')
    def test_defaults_to_never_when_the_enable_diff_no_fail_feature_flag_is_enabled
      given(BROADENING)
      assert_equal 0, cli("diff", "A", aws: @aws).code

      given(DESTRUCTIVE)
      assert_equal 0, cli("diff", "A", aws: @aws).code
    end

    # test.each(['--fail', ...], ['--no-fail', ...])('cannot be used with %s')
    def test_cannot_be_used_with
      {
        "--fail" => "--fail cannot be used with --fail-on, use --fail-on=any-change instead of --fail",
        "--no-fail" => "--no-fail cannot be used with --fail-on, use --fail-on=never instead of --no-fail"
      }.each do |flag, message|
        given(BROADENING)

        result = cli("diff", "A", flag, "--fail-on=broadening", aws: @aws)

        assert_equal 1, result.code, flag
        assert_includes result.err.string, message, flag
      end
    end
  end
end

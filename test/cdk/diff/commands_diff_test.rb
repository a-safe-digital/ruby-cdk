# frozen_string_literal: true

# Ported from the AWS CDK.
#
#   Origin:  packages/aws-cdk/test/commands/diff.test.ts,
#            in aws/aws-cdk-cli
#   Commit:  f7c9dca95f440a076c2abd61b66b984624b8548e (main, read on 2026-11-29;
#            first read at eca1b73d682d7763955bec30ab5dd52bbc4327b6 on 2026-11-25)
#   Licence: Apache-2.0
#
# The origin holds 52 test declarations and 2 test.each tables with 9 rows
# between them: 61 cases. (The first count here said 52, leaving the two tables
# out.) Each ported one keeps its name, as a comment above the test, and what
# it expects. The scenarios there run the CDK's diff command against a mock
# CloudFormation and read the exit code and the printed text; here they run
# `ruby-cdk diff` in process, over the app of four stacks the origin's
# beforeEach builds (A, B and C depending on A, D on its own), with the
# scripted fake of deploy/fakes.rb answering get_template: nothing deployed for
# A, B and C, and A's own template already deployed for D, which is what the
# origin's readCurrentTemplateWithNestedStacks mock answers.
#
# Changed, with nothing else in a scenario, an input or an outcome:
#   - toolkit.diff({ failOn: RequireApproval.X }) is `ruby-cdk diff
#     --fail-on=X`, the CDK's own words for it.
#   - "throws an error during diffs on stack with error metadata" expects the
#     synthesis to be rejected with "Synthesis finished with errors". Here the
#     pipeline raises at synthesis and the command line reports exit code 2
#     (architecture section 14): the assert names the exit code and the rule.
#   - "diff creates changeset for new stacks" proves the diff reaches the
#     account for a stack that does not exist. This tool's diff creates no
#     change set: it reads get_template, answers nil for the absent stack, and
#     diffs against nothing. The assert is on the outcome the CDK's case
#     protects -- a new stack diffs successfully and everything is an Add.
#   - The cases of the two --fail-on describes name `method: 'template'`;
#     this tool has the one method, the templates against get_template, so
#     they run the same templates against the stack the fake holds. The new
#     template is synthesized here, where the origin's MockCloudExecutable
#     hands it over as written: a resource keeps the DeletionPolicy and the
#     UpdateReplacePolicy this tool writes for its type. The deployed template
#     is the origin's with the format version this tool writes, so that a
#     stack the origin leaves unchanged is unchanged here too.
#
# Not ported, with the reason, case by case:
#
#   This tool's diff reads the deployed template through get_template and
#   prices replacements from the schema model; it creates no change set
#   (architecture section 10), so everything the origin's cases prove about
#   its change-set path has no counterpart:
#   - fixed template > fixed template with valid templates (--template PATH
#     is not an option here; backlog);
#   - import existing resources > import action in change set output; import
#     action in change set output when not using --import-exsting-resources;
#   - when invoked with method=template; passes the change set name to
#     createDiffChangeSet; passes global parameters to the change set with
#     stack-qualified overrides; when invoked with local template path;
#   - imports > imports render correctly for a nonexistant stack and diff
#     creates a changeset; imports render correctly for an existing stack and
#     diff creates a changeset (import is not in this version);
#   - stack exists checks > diff does not check for stack existence with
#     method=template; method=auto falls back to template diff when
#     stackExists call fails; method=change-set throws when stackExists call
#     fails; method=change-set creates changeset for new stacks (there is no
#     method table: the one path is template against get_template).
#
#   A later wave builds what these need:
#   - nested stacks > diff can diff nested stacks...; diff falls back to
#     non-changeset diff for nested stacks; when quiet mode is enabled, nested
#     stacks with no diffs...; when quiet mode is enabled, nested stacks with
#     diffs...; diff --security-only counts nested stacks with security
#     changes; diff --security-only --quiet suppresses stacks without security
#     changes (nested stacks are not in this version).
#
#   A difference by design, each recorded in architecture section 21:
#   - --strict > --strict does not obscure CDK::Metadata or
#     CheckBootstrapVersion; --no-strict obscures CDK::Metadata and
#     CheckBootstrapVersion (this tool synthesizes neither resource nor rule);
#   - stack display names > diff should display stack paths instead of logical
#     IDs; diff should fall back to logical ID if display name is not available
#     (logical IDs are the ids the user writes, D-004);
#   - environment annotation > the stack header shows the environment...; the
#     stack header is unannotated...; an environment-agnostic stack shows the
#     resolved environment...; diffing against a local template does not
#     resolve the environment (this header carries the stack's name alone);
#   - --fail-on > --fail-on=broadening works when comparing against a local
#     template; --fail-on=broadening works with --security-only when comparing
#     against a local template; --fail-on=destructive > detects destructive
#     changes when comparing against a local template (--template PATH is not
#     an option here; backlog);
#   - --fail-on=broadening detects broadening changes in nested stacks;
#     --fail-on=destructive > detects destructive changes in nested stacks
#     (nested stacks are not in this version);
#   - --fail-on=destructive > shows the construct path of a resource like the
#     diff does; takes the construct path from the cloud assembly like the
#     diff does (there is no construct path here: no aws:cdk:path metadata is
#     written or read, D-004, and the list names the logical ID alone);
#   - --fail-on=destructive > does not fail on replacements that the change
#     set says will not happen (there is no change set to say so: the schema
#     model prices BucketName as create-only, and the replacement is listed);
#   - --fail-on=destructive > does not fail on changes that are omitted as
#     mangled non-ASCII characters (this tool mangles nothing, so the change
#     stands and the replacement is listed).
#
# Parity: 61 cases in the origin; 25 ported; 36 not ported; 18 tests.

require "test_helper"
require "support/cli_helpers"

module CdkDiff
  # The app the origin's beforeEach builds: A with one resource, B and C
  # depending on it, D on its own. C carries the synthesis issue the origin's
  # error metadata stands for.
  class CommandsDiffTest < CliHelpers::TestCase
    APP = <<~RUBY
      require "ruby-cdk"
      RubyCdk::App.new do |app|
        RubyCdk::Stack.new(app, "A") do
          resource("Resource", "AWS::SQS::Queue")
        end
        b = RubyCdk::Stack.new(app, "B") do
          resource("Resource", "AWS::SQS::Queue")
        end
        b.add_dependency(app.stacks.find { |stack| stack.stack_name == "A" })
        c = RubyCdk::Stack.new(app, "C") do
          resource("Resource", "AWS::SQS::Queue")
        end
        c.add_dependency(app.stacks.find { |stack| stack.stack_name == "A" })
        RubyCdk::Stack.new(app, "D") do
          resource("Resource", "AWS::SQS::Queue")
        end
      end
    RUBY

    # The app of the "error metadata" case: stack C carries a property the
    # schema model does not know, which the pipeline rejects at synthesis --
    # this tool's counterpart of the origin's error metadata entry.
    BROKEN_APP = <<~RUBY
      require "ruby-cdk"
      RubyCdk::App.new do |app|
        RubyCdk::Stack.new(app, "C") do
          resource("Resource", "AWS::SQS::Queue", properties: { "NotARealProperty" => 1 })
        end
      end
    RUBY

    # The deployed stack the origin's mock answers for D: the template the app
    # synthesizes for it, so nothing differs. Everything else is deployed as
    # nothing.
    DEPLOYED_D = {
      "AWSTemplateFormatVersion" => "2010-09-09",
      "Resources" => { "Resource" => { "Type" => "AWS::SQS::Queue" } }
    }

    def setup
      super
      write_app(APP)
      @client = RubyCdk::Deploy::Fakes::CfnClient.new
      @client.stack("D", status: "CREATE_COMPLETE", template: DEPLOYED_D)
      @aws = CliHelpers::FakeAws.new(cfn: @client)
    end

    def test_diff_can_diff_multiple_stacks
      # `diff B` brings A, because B depends on it and a deploy would deploy it.
      result = cli("diff", "B", aws: @aws)

      assert_equal 0, result.code
      assert_includes result.err.string, "Stack A"
      assert_includes result.err.string, "Stack B"
      assert_includes result.err.string, "Number of stacks with differences: 2"
      assert_includes result.err.string, "Including dependency stacks: A"
    end

    def test_diff_number_of_stack_diffs_not_resource_diffs
      result = cli("diff", "A", "D", aws: @aws)

      assert_equal 0, result.code
      assert_includes result.err.string, "Stack A"
      assert_includes result.err.string, "Stack D"
      assert_includes result.err.string, "Number of stacks with differences: 1"
    end

    def test_exits_with_1_with_diffs_and_fail_set_to_true
      result = cli("diff", "A", "--fail-on=any-change", aws: @aws)

      assert_equal 1, result.code
      assert_includes result.err.string, "Number of stacks with differences: 1"
    end

    def test_throws_an_error_if_no_valid_stack_names_given
      result = cli("diff", "X", "Y", "Z", aws: @aws)

      assert_equal 1, result.code
      assert_includes result.err.string, "No stacks match the name(s) X, Y, Z"
    end

    def test_exits_with_1_with_diff_in_first_stack_but_not_in_second_stack_and_fail_set_to_true
      result = cli("diff", "A", "D", "--fail-on=any-change", aws: @aws)

      assert_equal 1, result.code
      assert_includes result.err.string, "Number of stacks with differences: 1"
    end

    def test_throws_an_error_during_diffs_on_stack_with_error_metadata
      write_app(BROKEN_APP)
      result = cli("diff", "C", aws: @aws)

      # The synthesis is what fails, before any diff: exit code 2, and the
      # report names the rule that caught the property.
      assert_equal 2, result.code
      assert_match(/NotARealProperty|V\d+/, result.err.string)
    end

    def test_when_quiet_mode_is_enabled_stacks_with_no_diffs_should_not_print_stack_name_and_no_differences
      result = cli("diff", "D", "--quiet", aws: @aws)

      assert_equal 0, result.code
      refute_includes result.err.string, "Stack D"
      refute_includes result.err.string, "There were no differences"
      assert_includes result.err.string, "Number of stacks with differences: 0"
    end

    def test_when_quiet_mode_is_enabled_stacks_with_diffs_should_print_stack_name
      result = cli("diff", "A", "--quiet", aws: @aws)

      assert_equal 0, result.code
      assert_includes result.err.string, "Stack A"
      assert_includes result.err.string, "Number of stacks with differences: 1"
    end

    def test_a_stack_that_is_not_deployed_diffs_against_nothing_and_everything_is_an_add
      # The CDK's "diff creates changeset for new stacks": the diff of a stack
      # that does not exist reaches the account and succeeds. Here it reads
      # get_template, answers nil, and everything is an Add.
      result = cli("diff", "A", aws: @aws)

      assert_equal 0, result.code
      assert_includes result.err.string, "[+] AWS::SQS::Queue Resource"
    end

    # describe('--fail-on'): stack A against the origin's deployedTemplate, a
    # queue; its lines here, and the template this tool synthesizes for it.

    FAIL_ON_DEPLOYED = {
      "AWSTemplateFormatVersion" => "2010-09-09",
      "Resources" => { "Queue" => { "Type" => "AWS::SQS::Queue", "Properties" => { "VisibilityTimeout" => 30 } } }
    }.freeze
    QUEUE_30 = 'resource("Queue", "AWS::SQS::Queue", properties: { "VisibilityTimeout" => 30 })'
    QUEUE_60 = 'resource("Queue", "AWS::SQS::Queue", properties: { "VisibilityTimeout" => 60 })'
    BROADENING_ROLE = 'resource("Role", "AWS::IAM::Role", properties: { "AssumeRolePolicyDocument" => { ' \
      '"Version" => "2012-10-17", "Statement" => [ { "Effect" => "Allow", ' \
      '"Principal" => { "Service" => "lambda.amazonaws.com" }, "Action" => "sts:AssumeRole" } ] } })'

    # The app of the --fail-on describes: stack A, with the resources given as
    # the lines of its block; and the stack the fake holds for it.
    def app_of(*resources)
      <<~RUBY
        require "ruby-cdk"
        RubyCdk::App.new do |app|
          RubyCdk::Stack.new(app, "A") do
            #{resources.join("\n    ")}
          end
        end
      RUBY
    end

    def given_deployed(template)
      @client.stack("A", status: "CREATE_COMPLETE", template: template)
    end

    # test.each([ANYCHANGE, updatedResources, 1], [ANYCHANGE, broadeningResources, 1],
    # [ANYCHANGE, deployedTemplate.Resources, 0], [BROADENING, updatedResources, 0],
    # [BROADENING, broadeningResources, 1], [NEVER, broadeningResources, 0])
    # ('--fail-on=%s exits with the expected code (case %#)')
    FAIL_ON_ROWS = [
      # [ failOn, the resources of stack A, the exit code ]
      [ "any-change", [ QUEUE_60 ], 1 ],
      [ "any-change", [ QUEUE_30, BROADENING_ROLE ], 1 ],
      [ "any-change", [ QUEUE_30 ], 0 ],
      [ "broadening", [ QUEUE_60 ], 0 ],
      [ "broadening", [ QUEUE_30, BROADENING_ROLE ], 1 ],
      [ "never", [ QUEUE_30, BROADENING_ROLE ], 0 ]
    ].freeze

    def test_fail_on_exits_with_the_expected_code
      FAIL_ON_ROWS.each_with_index do |(fail_on, resources, expected), index|
        write_app(app_of(*resources))
        given_deployed(FAIL_ON_DEPLOYED)

        result = cli("diff", "A", "--fail-on=#{fail_on}", aws: @aws)

        assert_equal expected, result.code, "case #{index}: --fail-on=#{fail_on}"
      end
    end

    def test_fail_on_broadening_still_prints_the_full_diff
      write_app(app_of(QUEUE_60, BROADENING_ROLE))
      given_deployed(FAIL_ON_DEPLOYED)

      result = cli("diff", "A", "--fail-on=broadening", aws: @aws)

      assert_includes result.err.string, "VisibilityTimeout"
      assert_includes result.err.string, "AWS::IAM::Role"
      assert_equal 1, result.code
    end

    # The origin asserts the exit code; the two lines are what this tool shows
    # for it.
    def test_fail_on_broadening_works_with_security_only
      write_app(app_of(QUEUE_30, BROADENING_ROLE))
      given_deployed(FAIL_ON_DEPLOYED)

      result = cli("diff", "A", "--security-only", "--fail-on=broadening", aws: @aws)

      assert_includes result.err.string, "IAM Statement Changes"
      assert_includes result.err.string, "This deployment will make potentially sensitive changes"
      refute_includes result.err.string, "Resources"
      assert_equal 1, result.code
    end

    def test_does_not_fail_by_default
      write_app(app_of(QUEUE_30, BROADENING_ROLE))
      given_deployed(FAIL_ON_DEPLOYED)

      result = cli("diff", "A", aws: @aws)

      assert_equal 0, result.code
    end

    # describe('--fail-on=destructive'): stack A against the origin's
    # deployedTemplate of a queue, a bucket, a topic and a retained table.

    DESTRUCTIVE_DEPLOYED = {
      "AWSTemplateFormatVersion" => "2010-09-09",
      "Resources" => {
        "Queue" => { "Type" => "AWS::SQS::Queue", "Properties" => { "VisibilityTimeout" => 30 } },
        "Bucket" => { "Type" => "AWS::S3::Bucket", "Properties" => { "BucketName" => "old-name" } },
        "Topic" => { "Type" => "AWS::SNS::Topic" },
        "Table" => { "Type" => "AWS::DynamoDB::Table", "DeletionPolicy" => "Retain", "Properties" => {} }
      }
    }.freeze
    OLD_BUCKET = 'resource("Bucket", "AWS::S3::Bucket", properties: { "BucketName" => "old-name" })'
    NEW_BUCKET = 'resource("Bucket", "AWS::S3::Bucket", properties: { "BucketName" => "new-name" })'
    TOPIC = 'resource("Topic", "AWS::SNS::Topic")'
    TABLE = 'resource("Table", "AWS::DynamoDB::Table")'

    def test_does_not_fail_when_the_diff_only_updates_resources_in_place
      write_app(app_of(QUEUE_60, OLD_BUCKET, TOPIC, TABLE, 'resource("NewTopic", "AWS::SNS::Topic")'))
      given_deployed(DESTRUCTIVE_DEPLOYED)

      result = cli("diff", "A", "--fail-on=destructive", aws: @aws)

      assert_includes result.err.string, "Number of stacks with differences: 1"
      refute_includes result.err.string, "destructive change"
      assert_equal 0, result.code
    end

    def test_fails_and_lists_replaced_destroyed_and_orphaned_resources
      write_app(app_of(QUEUE_30, NEW_BUCKET))
      given_deployed(DESTRUCTIVE_DEPLOYED)

      result = cli("diff", "A", "--fail-on=destructive", aws: @aws)

      text = result.err.string
      assert_includes text, "❌  Found 3 destructive change(s) (--fail-on=destructive):"
      assert_includes text, "A: AWS::S3::Bucket Bucket will be replaced"
      assert_includes text, "A: AWS::SNS::Topic Topic will be destroyed"
      assert_includes text, "A: AWS::DynamoDB::Table Table will be orphaned"
      assert_equal 1, result.code
    end

    # test.each([NEVER, 0], [BROADENING, 0], [ANYCHANGE, 1])('does not check
    # destructive changes with --fail-on=%s')
    def test_does_not_check_destructive_changes_with_fail_on
      [ [ "never", 0 ], [ "broadening", 0 ], [ "any-change", 1 ] ].each do |fail_on, expected|
        write_app(app_of(QUEUE_30))
        given_deployed(DESTRUCTIVE_DEPLOYED)

        result = cli("diff", "A", "--fail-on=#{fail_on}", aws: @aws)

        refute_includes result.err.string, "destructive change", "--fail-on=#{fail_on}"
        assert_equal expected, result.code, "--fail-on=#{fail_on}"
      end
    end

    def test_detects_destructive_changes_with_security_only
      write_app(app_of(QUEUE_30, OLD_BUCKET, TABLE))
      given_deployed(DESTRUCTIVE_DEPLOYED)

      result = cli("diff", "A", "--security-only", "--fail-on=destructive", aws: @aws)

      assert_includes result.err.string, "A: AWS::SNS::Topic Topic will be destroyed"
      assert_equal 1, result.code
    end

    def test_does_not_fail_when_only_cdk_metadata_is_removed
      write_app(app_of(QUEUE_30, OLD_BUCKET, TOPIC, TABLE))
      deployed = DESTRUCTIVE_DEPLOYED.dup
      resources = deployed["Resources"] = deployed["Resources"].dup
      resources["CDKMetadata"] = { "Type" => "AWS::CDK::Metadata", "Properties" => { "Analytics" => "v2" } }
      given_deployed(deployed)

      result = cli("diff", "A", "--security-only", "--fail-on=destructive", aws: @aws)

      refute_includes result.err.string, "destructive change"
      assert_equal 0, result.code
    end
  end
end

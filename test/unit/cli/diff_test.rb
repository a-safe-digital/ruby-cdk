# frozen_string_literal: true

require "test_helper"
require "support/cli_helpers"
require "ruby_cdk/deploy/fakes"

module CliTests
  # `ruby-cdk diff` (architecture section 10): the stacks it reads, the port it
  # reads them through, where the text goes, what --json answers, and the exit
  # codes. The CDK's own diff scenarios run beside these, in test/cdk/diff/.
  class DiffTest < CliHelpers::TestCase
    APP = <<~RUBY
      require "ruby-cdk"
      RubyCdk::App.new do |app|
        RubyCdk::Stack.new(app, "blog") do
          resource("Queue", "AWS::SQS::Queue")
        end
        RubyCdk::Stack.new(app, "site") do
          resource("Bucket", "AWS::S3::Bucket", properties: { "BucketName" => "the-bucket" })
        end
      end
    RUBY

    DEPLOYED = {
      "AWSTemplateFormatVersion" => "2010-09-09",
      "Resources" => { "Queue" => { "Type" => "AWS::SQS::Queue" } }
    }

    def setup
      super
      write_app(APP)
      @client = RubyCdk::Deploy::Fakes::CfnClient.new
      @aws = CliHelpers::FakeAws.new(cfn: @client)
    end

    def test_the_text_goes_to_standard_error_and_nothing_to_standard_out
      result = cli("diff", "blog", aws: @aws)

      assert_equal 0, result.code
      assert_includes result.err.string, "Stack blog"
      assert_includes result.err.string, "[+] AWS::SQS::Queue Queue"
      assert_equal "", result.out.string, "the text is for a person, and --json is how a machine reads the diff"
    end

    def test_json_answers_one_object_per_stack_on_standard_out_and_nothing_else_there
      result = cli("diff", "--all", "--json", aws: @aws)

      assert_equal 0, result.code
      records = result.records
      assert_equal %w[blog site], records.map { |record| record["name"] }
      blog = records.first
      assert_equal true, blog["has_changes"]
      assert_equal "Add", blog["resources"].first["action"]
      assert_equal [], blog["security"]["capabilities_added"], "no IAM resource in the stack, so no capability"
      assert_equal "", result.err.string, "under --json nothing is written for a person"
    end

    def test_json_security_changes_carry_the_statements
      role_app = <<~RUBY
        require "ruby-cdk"
        RubyCdk::App.new do |app|
          RubyCdk::Stack.new(app, "blog") do
            resource("Role", "AWS::IAM::Role", properties: {
              "AssumeRolePolicyDocument" => { "Statement" => { "Effect" => "Allow",
                "Principal" => { "Service" => "sns.amazonaws.com" }, "Action" => "sts:AssumeRole" } },
              "Policies" => [ { "PolicyName" => "p", "PolicyDocument" => {
                "Statement" => { "Effect" => "Allow", "Action" => "s3:*", "Resource" => "*" } } } ]
            } )
          end
        end
      RUBY
      write_app(role_app)
      result = cli("diff", "blog", "--json", aws: @aws)

      security = result.records.first["security"]
      assert_equal true, security["broadening"]
      assert_equal %w[CAPABILITY_IAM], security["capabilities_added"]
      actions = security["statements"]["additions"].flat_map { |statement| statement["actions"]["values"] }
      assert_equal %w[s3:* sts:AssumeRole], actions.sort
    end

    def test_no_changes_reads_as_the_cdk_reads_it_and_exits_0
      @client.stack("blog", status: "CREATE_COMPLETE", template: DEPLOYED)
      result = cli("diff", "blog", aws: @aws)

      assert_equal 0, result.code
      assert_includes result.err.string, "Stack blog"
      assert_includes result.err.string, "There were no differences"
      assert_includes result.err.string, "Number of stacks with differences: 0"
    end

    def test_an_empty_diff_with_json_answers_has_changes_false
      @client.stack("blog", status: "CREATE_COMPLETE", template: DEPLOYED)
      result = cli("diff", "blog", "--json", aws: @aws)

      assert_equal [ false ], result.records.map { |record| record["has_changes"] }
    end

    def test_fail_exits_1_when_a_stack_has_differences
      result = cli("diff", "blog", "--fail", aws: @aws)

      assert_equal 1, result.code
    end

    def test_fail_exits_0_when_nothing_differs
      @client.stack("blog", status: "CREATE_COMPLETE", template: DEPLOYED)
      result = cli("diff", "blog", "--fail", aws: @aws)

      assert_equal 0, result.code
    end

    def test_fail_across_stacks_exits_1_when_any_of_them_differs
      @client.stack("blog", status: "CREATE_COMPLETE", template: DEPLOYED)
      result = cli("diff", "--all", "--fail", aws: @aws)

      assert_equal 1, result.code
      assert_includes result.err.string, "Number of stacks with differences: 1"
    end

    def test_a_replacement_is_read_from_the_schema_model
      @client.stack("site", status: "CREATE_COMPLETE", template: {
        "AWSTemplateFormatVersion" => "2010-09-09",
        "Resources" => { "Bucket" => { "Type" => "AWS::S3::Bucket", "Properties" => { "BucketName" => "old-name" } } }
      })
      result = cli("diff", "site", aws: @aws)

      assert_includes result.err.string, "[~] AWS::S3::Bucket Bucket replace"
      assert_includes result.err.string, "(requires replacement)"
    end

    def test_the_deployed_template_is_read_through_the_port_and_nothing_else_is_asked
      @client.stack("blog", status: "CREATE_COMPLETE", template: DEPLOYED)
      cli("diff", "blog", aws: @aws)

      assert_equal [ :get_template ], @client.operations
    end

    def test_a_yaml_deployed_template_is_read_too
      @client.stack("blog", status: "CREATE_COMPLETE",
        template: "AWSTemplateFormatVersion: '2010-09-09'\nResources:\n  Queue:\n    Type: AWS::SQS::Queue\n")
      result = cli("diff", "blog", aws: @aws)

      assert_equal 0, result.code
      assert_includes result.err.string, "There were no differences"
    end

    def test_a_deployed_template_that_is_neither_json_nor_yaml_is_reported
      @client.on(:get_template, "{ neither")
      result = cli("diff", "blog", aws: @aws)

      assert_equal 1, result.code
      assert_includes result.err.string, "The deployed template of stack blog cannot be read"
    end

    def test_the_stacks_follow_the_deploy_selection_rules
      # One stack, none named.
      FileUtils.mkdir_p(File.join(@dir, "solo"))
      File.write(File.join(@dir, "solo", "cdk.rb"), <<~RUBY)
        require "ruby-cdk"
        RubyCdk::App.new do |app|
          RubyCdk::Stack.new(app, "only") do
            resource("Queue", "AWS::SQS::Queue")
          end
        end
      RUBY
      result = cli("diff", "--app", "solo/cdk.rb", aws: @aws)
      assert_equal 0, result.code

      # Several stacks, none named: the CDK's usage error, in its words.
      result = cli("diff", aws: @aws)
      assert_equal 1, result.code
      assert_includes result.err.string, "Since this app includes more than a single stack, specify which stacks to use"

      # --all and names together are refused, as deploy refuses them.
      result = cli("diff", "--all", "blog", aws: @aws)
      assert_equal 1, result.code
      assert_includes result.err.string, "You must either specify a list of Stacks or the `--all` argument"
    end

    def test_a_named_stack_brings_its_dependencies_and_says_so
      deps_app = <<~RUBY
        require "ruby-cdk"
        RubyCdk::App.new do |app|
          RubyCdk::Stack.new(app, "base") do
            resource("Queue", "AWS::SQS::Queue")
          end
          top = RubyCdk::Stack.new(app, "top") do
            resource("Queue", "AWS::SQS::Queue")
          end
          top.add_dependency(app.stacks.find { |stack| stack.stack_name == "base" })
        end
      RUBY
      write_app(deps_app)
      result = cli("diff", "top", aws: @aws)

      assert_equal 0, result.code
      assert_includes result.err.string, "Including dependency stacks: base"
      assert_includes result.err.string, "Stack base"
      assert_includes result.err.string, "Stack top"
    end

    def test_exclusively_leaves_the_dependencies_alone
      deps_app = <<~RUBY
        require "ruby-cdk"
        RubyCdk::App.new do |app|
          RubyCdk::Stack.new(app, "base") do
            resource("Queue", "AWS::SQS::Queue")
          end
          top = RubyCdk::Stack.new(app, "top") do
            resource("Queue", "AWS::SQS::Queue")
          end
          top.add_dependency(app.stacks.find { |stack| stack.stack_name == "base" })
        end
      RUBY
      write_app(deps_app)
      result = cli("diff", "top", "--exclusively", aws: @aws)

      assert_equal 0, result.code
      refute_includes result.err.string, "Stack base"
    end

    def test_quiet_keeps_the_stack_out_when_nothing_differs
      @client.stack("blog", status: "CREATE_COMPLETE", template: DEPLOYED)
      result = cli("diff", "blog", "--quiet", aws: @aws)

      assert_equal 0, result.code
      refute_includes result.err.string, "Stack blog"
      assert_includes result.err.string, "Number of stacks with differences: 0"
    end

    def test_security_only_shows_the_security_view_and_nothing_else
      role_app = role_app_file
      write_app(role_app)
      result = cli("diff", "blog", "--security-only", aws: @aws)

      assert_equal 0, result.code
      assert_includes result.err.string, "IAM Statement Changes"
      refute_includes result.err.string, "Resources"
    end

    def test_security_only_with_no_security_changes_says_so
      result = cli("diff", "blog", "--security-only", aws: @aws)

      assert_equal 0, result.code
      assert_includes result.err.string, "There were no security-related changes"
      assert_includes result.err.string, "Number of stacks with differences: 0"
    end

    # --- --fail-on: the kinds of change the command fails on (the CDK's diffFails)

    # The deployed template of the destructive cases, the CDK's own
    # (packages/aws-cdk/test/commands/diff.test.ts, --fail-on=destructive).
    DEPLOYED_MIX = {
      "AWSTemplateFormatVersion" => "2010-09-09",
      "Resources" => {
        "Queue" => { "Type" => "AWS::SQS::Queue", "Properties" => { "VisibilityTimeout" => 30 } },
        "Bucket" => { "Type" => "AWS::S3::Bucket", "Properties" => { "BucketName" => "old-name" } },
        "Topic" => { "Type" => "AWS::SNS::Topic" },
        "Table" => { "Type" => "AWS::DynamoDB::Table", "DeletionPolicy" => "Retain", "Properties" => {} }
      }
    }.freeze

    # Against DEPLOYED_MIX: the queue is updated in place, the bucket's name
    # replaces it, and the topic and the table are removed.
    REPLACING_APP = <<~RUBY
      require "ruby-cdk"
      RubyCdk::App.new do |app|
        RubyCdk::Stack.new(app, "blog") do
          resource("Queue", "AWS::SQS::Queue", properties: { "VisibilityTimeout" => 60 })
          resource("Bucket", "AWS::S3::Bucket", properties: { "BucketName" => "new-name" })
        end
      end
    RUBY

    def test_fail_on_any_change_is_what_fail_does
      write_app(APP)
      assert_equal 1, cli("diff", "blog", "--fail-on=any-change", aws: @aws).code

      @client.stack("blog", status: "CREATE_COMPLETE", template: DEPLOYED)
      assert_equal 0, cli("diff", "blog", "--fail-on=any-change", aws: @aws).code
    end

    def test_fail_on_never_exits_0_whatever_the_diff_holds
      write_app(REPLACING_APP)
      @client.stack("blog", status: "CREATE_COMPLETE", template: DEPLOYED_MIX)

      result = cli("diff", "blog", "--fail-on=never", aws: @aws)

      assert_equal 0, result.code
      assert_includes result.err.string, "Number of stacks with differences: 1"
      refute_includes result.err.string, "destructive change"
    end

    def test_fail_on_broadening_fails_on_broadened_permissions_and_on_nothing_else
      write_app(role_app_file)
      assert_equal 1, cli("diff", "blog", "--fail-on=broadening", aws: @aws).code

      # An ordinary change, and a destructive one, do not broaden anything.
      write_app(REPLACING_APP)
      @client.stack("blog", status: "CREATE_COMPLETE", template: DEPLOYED_MIX)
      result = cli("diff", "blog", "--fail-on=broadening", aws: @aws)

      assert_equal 0, result.code
      assert_includes result.err.string, "Number of stacks with differences: 1"
    end

    # The broadening the CDK counts beside its statements and managed policies
    # (diff/types.ts:125-127): a security group rule added, an IAM Identity
    # Center entry added.
    GROUP_DEPLOYED = {
      "AWSTemplateFormatVersion" => "2010-09-09",
      "Resources" => { "Group" => { "Type" => "AWS::EC2::SecurityGroup", "Properties" => { "GroupDescription" => "web" } } }
    }.freeze

    def group_app(with_rule)
      rule_line = if with_rule
        %q(resource("Ssh", "AWS::EC2::SecurityGroupIngress", properties: {
          "GroupId" => { "Fn::GetAtt" => [ "Group", "GroupId" ] }, "IpProtocol" => "tcp",
          "FromPort" => 22, "ToPort" => 22, "CidrIp" => "10.0.0.0/8" }))
      else
        ""
      end
      <<~RUBY
        require "ruby-cdk"
        RubyCdk::App.new do |app|
          RubyCdk::Stack.new(app, "blog") do
            resource("Group", "AWS::EC2::SecurityGroup", properties: { "GroupDescription" => "web" })
            #{rule_line}
          end
        end
      RUBY
    end

    def test_fail_on_broadening_counts_a_security_group_rule_addition
      write_app(group_app(true))
      @client.stack("blog", status: "CREATE_COMPLETE", template: GROUP_DEPLOYED)
      assert_equal 1, cli("diff", "blog", "--fail-on=broadening", aws: @aws).code

      write_app(group_app(false))
      assert_equal 0, cli("diff", "blog", "--fail-on=broadening", aws: @aws).code
    end

    def test_fail_on_broadening_counts_an_identity_center_addition
      write_app(<<~RUBY)
        require "ruby-cdk"
        RubyCdk::App.new do |app|
          RubyCdk::Stack.new(app, "blog") do
            resource("Grant", "AWS::SSO::Assignment", properties: {
              "InstanceArn" => "arn:aws:sso:::instance/ssoins-1",
              "PermissionSetArn" => "arn:aws:sso:::permissionSet/ps-1",
              "PrincipalId" => "9e4f35d1", "PrincipalType" => "USER",
              "TargetId" => "111122223333", "TargetType" => "AWS_ACCOUNT" })
          end
        end
      RUBY

      assert_equal 1, cli("diff", "blog", "--fail-on=broadening", aws: @aws).code
    end

    def test_security_only_shows_the_security_group_table_and_counts_the_stack
      write_app(group_app(true))

      result = cli("diff", "blog", "--security-only", aws: @aws)

      assert_equal 0, result.code
      assert_includes result.err.string, "Security Group Changes"
      assert_includes result.err.string, "TCP 22"
      assert_includes result.err.string, "Number of stacks with differences: 1"
      refute_includes result.err.string, "Resources"
    end

    def test_fail_on_destructive_lists_what_would_be_replaced_destroyed_and_orphaned
      write_app(REPLACING_APP)
      @client.stack("blog", status: "CREATE_COMPLETE", template: DEPLOYED_MIX)

      result = cli("diff", "blog", "--fail-on=destructive", aws: @aws)

      assert_equal 1, result.code
      text = result.err.string
      assert_includes text, "Number of stacks with differences: 1"
      assert_includes text, "❌  Found 3 destructive change(s) (--fail-on=destructive):"
      assert_includes text, "  blog: AWS::S3::Bucket Bucket will be replaced"
      assert_includes text, "  blog: AWS::SNS::Topic Topic will be destroyed"
      assert_includes text, "  blog: AWS::DynamoDB::Table Table will be orphaned"
      assert_equal "", result.out.string, "the list is for a person"
      assert_operator text.index("Number of stacks with differences"), :<, text.index("destructive change(s)"),
        "the list comes after the closing line, as in the CDK"
      refute_includes text, "Queue will be", "the in-place update is not listed"
    end

    def test_fail_on_destructive_exits_0_when_resources_only_update_in_place_or_are_added
      in_place_app = <<~RUBY
        require "ruby-cdk"
        RubyCdk::App.new do |app|
          RubyCdk::Stack.new(app, "blog") do
            resource("Queue", "AWS::SQS::Queue", properties: { "VisibilityTimeout" => 60 })
            resource("Bucket", "AWS::S3::Bucket", properties: { "BucketName" => "old-name" })
            resource("Topic", "AWS::SNS::Topic")
            resource("Table", "AWS::DynamoDB::Table")
            resource("NewTopic", "AWS::SNS::Topic")
          end
        end
      RUBY
      write_app(in_place_app)
      @client.stack("blog", status: "CREATE_COMPLETE", template: DEPLOYED_MIX)

      result = cli("diff", "blog", "--fail-on=destructive", aws: @aws)

      assert_equal 0, result.code
      assert_includes result.err.string, "Number of stacks with differences: 1"
      refute_includes result.err.string, "destructive change"
    end

    def test_the_destructive_list_is_looked_for_under_destructive_alone
      write_app(REPLACING_APP)
      @client.stack("blog", status: "CREATE_COMPLETE", template: DEPLOYED_MIX)

      { "--fail-on=never" => 0, "--fail-on=broadening" => 0, "--fail-on=any-change" => 1, "--fail" => 1 }.each do |option, code|
        result = cli("diff", "blog", option, aws: @aws)

        assert_equal code, result.code, option
        refute_includes result.err.string, "destructive change", option
      end
    end

    def test_fail_on_destructive_finds_the_changes_under_security_only_too
      keep_topic_app = <<~RUBY
        require "ruby-cdk"
        RubyCdk::App.new do |app|
          RubyCdk::Stack.new(app, "blog") do
            resource("Queue", "AWS::SQS::Queue", properties: { "VisibilityTimeout" => 30 })
            resource("Bucket", "AWS::S3::Bucket", properties: { "BucketName" => "old-name" })
            resource("Table", "AWS::DynamoDB::Table")
          end
        end
      RUBY
      write_app(keep_topic_app)
      @client.stack("blog", status: "CREATE_COMPLETE", template: DEPLOYED_MIX)

      result = cli("diff", "blog", "--security-only", "--fail-on=destructive", aws: @aws)

      assert_equal 1, result.code
      assert_includes result.err.string, "blog: AWS::SNS::Topic Topic will be destroyed"
      assert_includes result.err.string, "❌  Found 1 destructive change(s) (--fail-on=destructive):"
    end

    def test_a_resource_that_may_be_replaced_is_destructive
      machine_app = <<~RUBY
        require "ruby-cdk"
        RubyCdk::App.new do |app|
          RubyCdk::Stack.new(app, "blog") do
            resource("Machine", "AWS::EC2::Instance", properties: {
              "ImageId" => "ami-0123456789abcdef0",
              "PrivateDnsNameOptions" => { "EnableResourceNameDnsARecord" => true }
            })
          end
        end
      RUBY
      write_app(machine_app)
      @client.stack("blog", status: "CREATE_COMPLETE", template: {
        "AWSTemplateFormatVersion" => "2010-09-09",
        "Resources" => { "Machine" => { "Type" => "AWS::EC2::Instance", "Properties" => {
          "ImageId" => "ami-0123456789abcdef0", "PrivateDnsNameOptions" => { "EnableResourceNameDnsARecord" => false } } } }
      })

      result = cli("diff", "blog", "--fail-on=destructive", aws: @aws)

      assert_equal 1, result.code
      assert_includes result.err.string, "blog: AWS::EC2::Instance Machine may be replaced"
    end

    def test_a_removed_cdk_metadata_resource_is_never_destructive
      write_app(APP)
      deployed = DEPLOYED.dup
      resources = deployed["Resources"] = deployed["Resources"].dup
      resources["CDKMetadata"] = { "Type" => "AWS::CDK::Metadata", "Properties" => { "Analytics" => "v2" } }
      @client.stack("blog", status: "CREATE_COMPLETE", template: deployed)

      result = cli("diff", "blog", "--security-only", "--fail-on=destructive", aws: @aws)

      assert_equal 0, result.code
      refute_includes result.err.string, "destructive change"
    end

    def test_json_carries_the_destructive_changes_and_prints_nothing_for_a_person
      write_app(REPLACING_APP)
      @client.stack("blog", status: "CREATE_COMPLETE", template: DEPLOYED_MIX)

      result = cli("diff", "blog", "--fail-on=destructive", "--json", aws: @aws)

      assert_equal 1, result.code
      assert_equal [
        { "logical_id" => "Topic", "resource_type" => "AWS::SNS::Topic", "impact" => "destroy" },
        { "logical_id" => "Table", "resource_type" => "AWS::DynamoDB::Table", "impact" => "orphan" },
        { "logical_id" => "Bucket", "resource_type" => "AWS::S3::Bucket", "impact" => "replace" }
      ], result.records.first["destructive_changes"], "removals first, then additions, then updates"
      assert_equal "", result.err.string
    end

    def test_json_carries_an_empty_list_when_nothing_is_destructive
      write_app(APP)

      result = cli("diff", "blog", "--json", aws: @aws)

      assert_equal [], result.records.first["destructive_changes"]
    end

    # Under --security-only the CDK counts a stack, for the closing line and
    # for any-change, only when its changes broaden permissions
    # (cdk-toolkit.ts:331-336 and 401-406).
    def test_under_security_only_a_stack_counts_only_when_its_changes_broaden_permissions
      _deployed_app, deployed = role_with([ "s3", "s3:*" ], [ "sqs", "sqs:*" ])
      narrower_app, = role_with([ "s3", "s3:*" ])
      write_app(narrower_app)
      @client.stack("blog", status: "CREATE_COMPLETE", template: deployed)

      result = cli("diff", "blog", "--security-only", aws: @aws)
      assert_equal 0, result.code
      assert_includes result.err.string, "IAM Statement Changes", "the view still shows what was taken away"
      assert_includes result.err.string, "Number of stacks with differences: 0", "and the stack does not count: nothing was broadened"

      assert_equal 0, cli("diff", "blog", "--security-only", "--fail", aws: @aws).code
      assert_equal 0, cli("diff", "blog", "--security-only", "--fail-on=any-change", aws: @aws).code
    end

    def test_under_security_only_a_broadening_stack_counts_and_fails_any_change
      write_app(role_app_file)

      result = cli("diff", "blog", "--security-only", "--fail", aws: @aws)

      assert_equal 1, result.code
      assert_includes result.err.string, "Number of stacks with differences: 1"
    end

    def test_fail_and_fail_on_together_are_a_usage_error_in_the_cdk_s_words
      {
        [ "--fail", "--fail-on=any-change" ] => "--fail cannot be used with --fail-on, use --fail-on=any-change instead of --fail",
        [ "--no-fail", "--fail-on=broadening" ] => "--no-fail cannot be used with --fail-on, use --fail-on=never instead of --no-fail"
      }.each do |words, message|
        result = cli("diff", "blog", *words, aws: @aws)

        assert_equal 1, result.code, words.join(" ")
        assert_includes result.err.string, message
        assert_includes result.err.string, "Run `ruby-cdk diff` again with --fail-on alone"
        assert_empty @client.calls, "#{words.join(" ")} is read before anything is asked of CloudFormation"
      end
    end

    def test_no_fail_exits_0_whatever_the_diff_holds
      write_app(REPLACING_APP)
      @client.stack("blog", status: "CREATE_COMPLETE", template: DEPLOYED_MIX)

      assert_equal 0, cli("diff", "blog", "--no-fail", aws: @aws).code
    end

    def test_fail_on_with_a_word_outside_its_table_is_a_usage_error
      write_app(APP)

      result = cli("diff", "blog", "--fail-on=sometimes", aws: @aws)

      assert_equal 1, result.code
      assert_includes result.err.string, "Expected '--fail-on' to be one of never, any-change, broadening, destructive; got sometimes"
      assert_includes result.err.string, "Run `ruby-cdk help diff` to see what it takes."
      assert_empty @client.calls
    end

    def test_fail_on_without_a_value_is_a_usage_error
      write_app(APP)

      result = cli("diff", "blog", "--fail-on", aws: @aws)

      assert_equal 1, result.code
      assert_includes result.err.string, "--fail-on must be one of never, any-change, broadening, destructive"
      assert_empty @client.calls
    end

    def test_the_help_of_diff_names_the_table
      result = cli("help", "diff")

      assert_includes result.out.string, "Possible values: never, any-change, broadening, destructive"
    end

    def test_a_stack_in_another_region_is_read_through_that_region
      env_app = <<~RUBY
        require "ruby-cdk"
        RubyCdk::App.new do |app|
          RubyCdk::Stack.new(app, "blog", env: RubyCdk::Env.new(account: "#{CliHelpers::ACCOUNT}", region: "eu-central-1")) do
            resource("Queue", "AWS::SQS::Queue")
          end
        end
      RUBY
      write_app(env_app)
      cli("diff", "blog", aws: @aws)

      assert_equal [ [ nil, "eu-central-1" ] ], @aws.client_calls
    end

    def test_the_engine_is_never_brought_in_to_diff
      # The diff reads one template through the port; it creates no change set
      # and executes nothing, so the fake records get_template and only it.
      @client.stack("blog", status: "CREATE_COMPLETE", template: DEPLOYED)
      cli("diff", "blog", aws: @aws)

      refute_includes @client.operations, :create_change_set
      refute_includes @client.operations, :execute_change_set
    end

    private

    # An app with a role trusted by SNS and carrying the inline policies given
    # as [ name, action ] pairs, and the template this tool synthesizes for it.
    def role_with(*policies)
      properties = {
        "AssumeRolePolicyDocument" => { "Statement" => { "Effect" => "Allow",
          "Principal" => { "Service" => "sns.amazonaws.com" }, "Action" => "sts:AssumeRole" } },
        "Policies" => policies.map do |name, action|
          { "PolicyName" => name, "PolicyDocument" => { "Statement" => { "Effect" => "Allow", "Action" => action, "Resource" => "*" } } }
        end
      }
      app = <<~RUBY
        require "ruby-cdk"
        RubyCdk::App.new do |app|
          RubyCdk::Stack.new(app, "blog") do
            resource("Role", "AWS::IAM::Role", properties: #{properties.inspect})
          end
        end
      RUBY
      template = { "AWSTemplateFormatVersion" => "2010-09-09", "Resources" => { "Role" => { "Type" => "AWS::IAM::Role", "Properties" => properties } } }
      [ app, template ]
    end

    def role_app_file
      <<~RUBY
        require "ruby-cdk"
        RubyCdk::App.new do |app|
          RubyCdk::Stack.new(app, "blog") do
            resource("Role", "AWS::IAM::Role", properties: {
              "AssumeRolePolicyDocument" => { "Statement" => { "Effect" => "Allow",
                "Principal" => { "Service" => "sns.amazonaws.com" }, "Action" => "sts:AssumeRole" } },
              "Policies" => [ { "PolicyName" => "p", "PolicyDocument" => {
                "Statement" => { "Effect" => "Allow", "Action" => "s3:*", "Resource" => "*" } } } ]
            } )
          end
        end
      RUBY
    end
  end
end

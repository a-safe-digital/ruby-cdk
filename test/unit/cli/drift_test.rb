# frozen_string_literal: true

require "test_helper"
require "support/cli_helpers"
require "ruby_cdk/deploy/fakes"

module CliTests
  # `ruby-cdk drift`: stack selection, the three drift calls on CfnClient,
  # human output on stderr, --json on stdout, --verbose, --quiet, and the
  # CDK's exit-code rule (--fail).
  class DriftTest < CliHelpers::TestCase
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

    def setup
      super
      write_app(APP)
      @client = RubyCdk::Deploy::Fakes::CfnClient.new
      @aws = CliHelpers::FakeAws.new(cfn: @client)
    end

    def test_in_sync_stack_writes_to_stderr_leaves_stdout_empty_and_exits_0
      @client.drift("blog", resources: [
        { logical_id: "Queue", physical_id: "q-1", resource_type: "AWS::SQS::Queue", status: "IN_SYNC" }
      ])

      result = cli("drift", "blog", aws: @aws)

      assert_equal 0, result.code
      assert_includes result.err.string, "Stack blog"
      assert_includes result.err.string, "No drift detected"
      assert_includes result.err.string, "Number of resources with drift: 0"
      refute_includes result.err.string, "unchecked"
      assert_equal "", result.out.string
    end

    def test_drifted_stack_exits_0_without_fail_and_1_with_fail
      @client.drift("site", resources: [
        {
          logical_id: "Bucket", physical_id: "the-bucket", resource_type: "AWS::S3::Bucket", status: "MODIFIED",
          property_differences: [
            { property_path: "/BucketName", expected_value: "the-bucket", actual_value: "drifted-bucket", difference_type: "NOT_EQUAL" }
          ]
        }
      ])

      without_fail = cli("drift", "site", aws: @aws)
      assert_equal 0, without_fail.code
      assert_includes without_fail.err.string, "Modified Resources"
      assert_includes without_fail.err.string, "[~] AWS::S3::Bucket Bucket"
      assert_includes without_fail.err.string, "/BucketName"
      assert_includes without_fail.err.string, "1 resource has drifted from their expected configuration"
      assert_includes without_fail.err.string, "Number of resources with drift: 1"

      with_fail = cli("drift", "site", "--fail", aws: @aws)
      assert_equal 1, with_fail.code
    end

    def test_fail_exits_0_when_in_sync_or_only_unknown
      @client.drift("blog", resources: [
        { logical_id: "Queue", resource_type: "AWS::SQS::Queue", status: "IN_SYNC" }
      ])
      @client.drift("site", resources: [
        { logical_id: "Bucket", resource_type: "AWS::S3::Bucket", status: "UNKNOWN", status_reason: "AccessDenied" }
      ])

      result = cli("drift", "--all", "--fail", aws: @aws)

      assert_equal 0, result.code
      assert_includes result.err.string, "Number of resources with drift: 0 (1 unchecked)"
    end

    def test_fail_across_stacks_exits_1_when_any_stack_drifted
      @client.drift("blog", resources: [
        { logical_id: "Queue", resource_type: "AWS::SQS::Queue", status: "IN_SYNC" }
      ])
      @client.drift("site", resources: [
        { logical_id: "Bucket", resource_type: "AWS::S3::Bucket", status: "DELETED" }
      ])

      result = cli("drift", "--all", "--fail", aws: @aws)

      assert_equal 1, result.code
      assert_includes result.err.string, "Deleted Resources"
      assert_includes result.err.string, "[-] AWS::S3::Bucket Bucket"
      assert_includes result.err.string, "Number of resources with drift: 1"
    end

    def test_verbose_prints_in_sync_unchecked_and_progress_lines
      @client.drift("site", detection_id: "det-v", resources: [
        { logical_id: "Bucket", resource_type: "AWS::S3::Bucket", status: "UNKNOWN", status_reason: "throttled" }
      ])

      result = cli("drift", "site", "--verbose", aws: @aws)

      assert_equal 0, result.code
      assert_includes result.err.string, "Detecting drift with ID det-v for stack site..."
      assert_includes result.err.string, "Unchecked Resources"
      assert_includes result.err.string, "[ ] AWS::S3::Bucket Bucket"
    end

    def test_quiet_omits_clean_stacks_and_keeps_drifted_stacks
      @client.drift("blog", resources: [
        { logical_id: "Queue", resource_type: "AWS::SQS::Queue", status: "IN_SYNC" }
      ])
      @client.drift("site", resources: [
        { logical_id: "Bucket", resource_type: "AWS::S3::Bucket", status: "DELETED" }
      ])

      result = cli("drift", "--all", "--quiet", aws: @aws)

      assert_equal 0, result.code
      refute_includes result.err.string, "Stack blog"
      refute_includes result.err.string, "Synthesis time:"
      assert_includes result.err.string, "Stack site"
      assert_includes result.err.string, "Number of resources with drift: 1"
    end

    def test_json_prints_one_object_per_stack_on_stdout_and_nothing_on_stderr
      @client.drift("blog", detection_id: "det-b", resources: [
        { logical_id: "Queue", physical_id: "q-1", resource_type: "AWS::SQS::Queue", status: "IN_SYNC" }
      ])
      @client.drift("site", detection_id: "det-s", resources: [
        { logical_id: "Bucket", physical_id: "the-bucket", resource_type: "AWS::S3::Bucket", status: "DELETED" }
      ])

      result = cli("drift", "--all", "--json", aws: @aws)

      assert_equal 0, result.code
      assert_equal "", result.err.string
      records = result.records
      assert_equal %w[blog site], records.map { |record| record["name"] }
      assert_equal false, records.first["drifted"]
      assert_equal 0, records.first["num_resources_with_drift"]
      assert_equal true, records.last["drifted"]
      assert_equal 1, records.last["num_resources_with_drift"]
      assert_equal "Bucket", records.last["deleted"].first["logical_id"]
    end

    def test_unavailable_results_warn_and_exit_0_even_with_fail
      @client.drift("blog", resources: nil)

      result = cli("drift", "blog", "--fail", aws: @aws)

      assert_equal 0, result.code
      assert_includes result.err.string, "blog: No drift results available"
      assert_includes result.err.string, "Failed to check drift for 1 stack(s)"
    end

    def test_makes_only_the_three_drift_calls_and_no_get_template
      @client.drift("blog", resources: [
        { logical_id: "Queue", resource_type: "AWS::SQS::Queue", status: "IN_SYNC" }
      ])

      cli("drift", "blog", aws: @aws)

      assert_equal %i[detect_stack_drift describe_stack_drift_detection_status describe_stack_resource_drifts],
        @client.operations
    end

    def test_detection_failed_exits_1_with_message
      @client.drift("blog", statuses: [
        { detection_status: "DETECTION_FAILED", status_reason: "Stack is in DELETE_COMPLETE state" }
      ])

      result = cli("drift", "blog", aws: @aws)

      assert_equal 1, result.code
      assert_includes result.err.string, "Drift detection failed: Stack is in DELETE_COMPLETE state"
    end

    def test_stack_selection_matches_deploy_and_diff
      FileUtils.mkdir_p(File.join(@dir, "solo"))
      File.write(File.join(@dir, "solo", "cdk.rb"), ONE_STACK)
      @client.drift("hello", resources: [
        { logical_id: "Queue", resource_type: "AWS::SQS::Queue", status: "IN_SYNC" }
      ])

      solo = cli("drift", "--app", "solo/cdk.rb", aws: @aws)
      assert_equal 0, solo.code

      ambiguous = cli("drift", aws: @aws)
      assert_equal 1, ambiguous.code
      assert_includes ambiguous.err.string, "Since this app includes more than a single stack, specify which stacks to use"

      conflict = cli("drift", "--all", "blog", aws: @aws)
      assert_equal 1, conflict.code
      assert_includes conflict.err.string, "You must either specify a list of Stacks or the `--all` argument"
    end

    def test_named_stack_includes_dependencies_unless_exclusively
      deps_app = <<~RUBY
        require "ruby-cdk"
        RubyCdk::App.new do |app|
          base = RubyCdk::Stack.new(app, "base") { resource("Queue", "AWS::SQS::Queue") }
          top = RubyCdk::Stack.new(app, "top") { resource("Queue", "AWS::SQS::Queue") }
          top.add_dependency(base)
        end
      RUBY
      write_app(deps_app)
      @client.drift("base", resources: [ { logical_id: "Queue", resource_type: "AWS::SQS::Queue", status: "IN_SYNC" } ])
      @client.drift("top", resources: [ { logical_id: "Queue", resource_type: "AWS::SQS::Queue", status: "IN_SYNC" } ])

      included = cli("drift", "top", aws: @aws)
      assert_equal 0, included.code
      assert_includes included.err.string, "Including dependency stacks: base"
      assert_includes included.err.string, "Stack base"
      assert_includes included.err.string, "Stack top"

      exclusive = cli("drift", "top", "--exclusively", aws: @aws)
      assert_equal 0, exclusive.code
      refute_includes exclusive.err.string, "Stack base"
      assert_includes exclusive.err.string, "Stack top"
    end

    def test_help_drift_lists_its_options
      result = cli("help", "drift")

      assert_equal 0, result.code
      assert_match(/--fail/, result.out.string)
      assert_match(/--all/, result.out.string)
      assert_match(/--exclusively/, result.out.string)
    end
  end
end

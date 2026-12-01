# frozen_string_literal: true

# Ported from the AWS CDK.
#
#   Origin:  packages/@aws-cdk/toolkit-lib/test/api/drift/drift.test.ts,
#            packages/@aws-cdk/toolkit-lib/test/actions/drift.test.ts, and
#            packages/aws-cdk/test/commands/drift.test.ts,
#            in aws/aws-cdk-cli
#   Commit:  f7c9dca95f440a076c2abd61b66b984624b8548e (main, read on 2026-11-30)
#   Licence: Apache-2.0
#
# The three origins hold 35 cases between them: 27 in api/drift/drift.test.ts
# (25 single test declarations and one 2-row test.each), 6 in
# actions/drift.test.ts, and 2 in commands/drift.test.ts. Each ported case
# keeps its name as a comment above the test.
#
# Changed, with nothing else in a scenario, an input or an outcome:
#   - The SDK command tests run against RubyCdk::Deploy::Sdk::CloudFormationClient
#     on AWS SDK stub_responses (stub credentials, explicit region, D-024)
#     rather than aws-sdk-client-mock.
#   - The detectStackDrift and DriftFormatter tests run through
#     RubyCdk::Deploy::Drift.check and Drift.classify over
#     RubyCdk::Deploy::Fakes::CfnClient and Poller.instant (never sleeping).
#   - The actions/drift and commands/drift tests run `ruby-cdk drift` in
#     process over a synthesized stack with Fakes::CfnClient (and for the
#     paginated case, the stubbed CloudFormationClient adapter) and read the
#     exit code and stderr output.
#   - Plain text rather than ANSI colour (as diff in architecture section 21),
#     and logical IDs without construct-path prefixes (D-004).
#
# Not ported, with the reason, case by case:
#
#   - api/drift/drift.test.ts > CloudFormation drift commands >
#     detectStackResourceDrift sends the correct command: `cdk drift` never
#     calls DetectStackResourceDrift (only the three stack-level drift APIs);
#     the CfnClient port carries the operations the engine calls.
#   - api/drift/drift.test.ts > formatStackDrift >
#     formatLogicalId handles path normalization: ruby-cdk does not emit
#     `aws:cdk:logicalId` construct-path metadata (D-004); logical IDs are
#     rendered directly, matching the CDK's fallback when no path map entry
#     exists (drift-formatter.ts:227-229).
#
# Parity: 35 cases in the origin; 33 ported; 2 not ported.

require "test_helper"
require "support/cli_helpers"
require "ruby_cdk/deploy"
require "ruby_cdk/deploy/fakes"
require "ruby_cdk/deploy/sdk_adapters"

module CdkCli
  class DriftTest < CliHelpers::TestCase
    D = RubyCdk::Deploy
    S = RubyCdk::Deploy::Sdk
    STUB = Aws::Credentials.new("stub", "stub")
    STACK_ID = "arn:aws:cloudformation:eu-west-1:111122223333:stack/test-stack/id-1"

    FUNC_TEMPLATE = {
      "Resources" => {
        "Func" => {
          "Type" => "AWS::Lambda::Function",
          "Properties" => {
            "Code" => { "S3Bucket" => "BuckChuckets", "S3Key" => "some-key" },
            "Handler" => "index.handler",
            "Runtime" => "nodejs20.x",
            "Description" => "Some description"
          }
        }
      }
    }.freeze

    def setup
      super
      @cfn = S.cfn_client(region: "eu-west-1", credentials: STUB, stub_responses: true)
      @fake = D::Fakes::CfnClient.new
      @output = D::Fakes::Output.new
    end

    def template_with_metadata(resources)
      {
        "Resources" => resources.merge(
          "CDKMetadata" => {
            "Type" => "AWS::CDK::Metadata",
            "Properties" => { "Analytics" => "placeholder-string" }
          }
        )
      }
    end

    def sent(client, operation)
      client.raw.api_requests.reverse.find { |request| request[:operation_name] == operation }[:params]
    end

    # --- api/drift/drift.test.ts: CloudFormation drift commands

    # detectStackDrift sends the correct command
    def test_detect_stack_drift_sends_the_correct_command
      @cfn.raw.stub_responses(:detect_stack_drift, { stack_drift_detection_id: "drift-detection-id" })

      id = @cfn.detect_stack_drift("test-stack")

      assert_equal "drift-detection-id", id
      assert_equal({ stack_name: "test-stack" }, sent(@cfn, :detect_stack_drift))
    end

    # describeStackDriftDetectionStatus sends the correct command
    def test_describe_stack_drift_detection_status_sends_the_correct_command
      @cfn.raw.stub_responses(:describe_stack_drift_detection_status, {
        stack_id: "stack-id",
        stack_drift_detection_id: "drift-detection-id",
        detection_status: "DETECTION_COMPLETE",
        timestamp: Time.utc(2026, 1, 1)
      })

      status = @cfn.describe_stack_drift_detection_status("drift-detection-id")

      assert_equal "DETECTION_COMPLETE", status.detection_status
      assert_equal({ stack_drift_detection_id: "drift-detection-id" }, sent(@cfn, :describe_stack_drift_detection_status))
    end

    # describeStackResourceDrifts sends the correct command
    def test_describe_stack_resource_drifts_sends_the_correct_command
      @cfn.raw.stub_responses(:describe_stack_resource_drifts, {
        stack_resource_drifts: [
          {
            stack_id: "stack-id",
            logical_resource_id: "resource-id",
            physical_resource_id: "physical-id",
            resource_type: "AWS::S3::Bucket",
            expected_properties: "{}",
            actual_properties: "{}",
            property_differences: [],
            stack_resource_drift_status: "IN_SYNC",
            timestamp: Time.utc(2026, 1, 1)
          }
        ]
      })

      drifts = @cfn.describe_stack_resource_drifts("test-stack")

      assert_equal({ stack_name: "test-stack" }, sent(@cfn, :describe_stack_resource_drifts))
      assert_equal 1, drifts.length
      assert_equal "IN_SYNC", drifts.first.status
    end

    # --- api/drift/drift.test.ts: detectStackDrift

    # successfully detects drift and returns results
    def test_successfully_detects_drift_and_returns_results
      @fake.drift("test-stack", detection_id: "drift-detection-id",
        statuses: [ { detection_status: "DETECTION_COMPLETE", stack_drift_status: "IN_SYNC" } ],
        resources: [])

      result = D::Drift.check(@fake, "test-stack", template: { "Resources" => {} }, poller: D::Poller.instant, output: @output)

      assert_equal [ "test-stack" ], @fake.calls_to(:detect_stack_drift).first.args
      assert_equal [ "drift-detection-id" ], @fake.calls_to(:describe_stack_drift_detection_status).first.args
      assert_equal [ "test-stack" ], @fake.calls_to(:describe_stack_resource_drifts).first.args
      assert result.available?
      assert_equal 0, result.num_resources_with_drift
      assert @output.announcements.any? { |line| line.include?("Detecting drift") }
    end

    # follows continuation tokens through empty pages ([])
    def test_follows_continuation_tokens_through_empty_array_pages
      now = Time.utc(2026, 1, 1)
      in_sync = {
        stack_id: STACK_ID, logical_resource_id: "InSync", resource_type: "AWS::SSM::Parameter",
        stack_resource_drift_status: "IN_SYNC", timestamp: now
      }
      deleted = in_sync.merge(logical_resource_id: "Deleted", stack_resource_drift_status: "DELETED")
      unknown = in_sync.merge(logical_resource_id: "Unknown", stack_resource_drift_status: "UNKNOWN", drift_status_reason: "access denied")

      @cfn.raw.stub_responses(:detect_stack_drift, { stack_drift_detection_id: "detection-id" })
      @cfn.raw.stub_responses(:describe_stack_drift_detection_status, {
        stack_id: STACK_ID, stack_drift_detection_id: "detection-id", detection_status: "DETECTION_COMPLETE", timestamp: now
      })
      @cfn.raw.stub_responses(:describe_stack_resource_drifts, [
        { stack_resource_drifts: Array.new(100, in_sync), next_token: "page-2" },
        { stack_resource_drifts: [], next_token: "page-3" },
        { stack_resource_drifts: [ deleted, unknown ] }
      ])

      result = D::Drift.check(@cfn, "test-stack", template: { "Resources" => {} }, poller: D::Poller.instant, output: @output)

      assert_equal 100, result.in_sync.length
      assert_equal [ "Deleted" ], result.deleted_resources.map(&:logical_id)
      requests = @cfn.raw.api_requests.select { |request| request[:operation_name] == :describe_stack_resource_drifts }
      assert_equal [
        { stack_name: "test-stack" },
        { stack_name: "test-stack", next_token: "page-2" },
        { stack_name: "test-stack", next_token: "page-3" }
      ], requests.map { |request| request[:params] }
      assert @output.announcements.any? { |line| line.include?("Unknown: access denied") }
    end

    # follows continuation tokens through empty pages (undefined)
    def test_follows_continuation_tokens_through_nil_pages
      now = Time.utc(2026, 1, 1)
      in_sync = {
        stack_id: STACK_ID, logical_resource_id: "InSync", resource_type: "AWS::SSM::Parameter",
        stack_resource_drift_status: "IN_SYNC", timestamp: now
      }
      deleted = in_sync.merge(logical_resource_id: "Deleted", stack_resource_drift_status: "DELETED")
      unknown = in_sync.merge(logical_resource_id: "Unknown", stack_resource_drift_status: "UNKNOWN", drift_status_reason: "access denied")
      omitted_page = {
        status_code: 200,
        headers: {},
        body: "<DescribeStackResourceDriftsResponse><DescribeStackResourceDriftsResult>" \
          "<NextToken>page-3</NextToken></DescribeStackResourceDriftsResult></DescribeStackResourceDriftsResponse>"
      }

      @cfn.raw.stub_responses(:detect_stack_drift, { stack_drift_detection_id: "detection-id" })
      @cfn.raw.stub_responses(:describe_stack_drift_detection_status, {
        stack_id: STACK_ID, stack_drift_detection_id: "detection-id", detection_status: "DETECTION_COMPLETE", timestamp: now
      })
      @cfn.raw.stub_responses(:describe_stack_resource_drifts, [
        { stack_resource_drifts: Array.new(100, in_sync), next_token: "page-2" },
        omitted_page,
        { stack_resource_drifts: [ deleted, unknown ] }
      ])

      result = D::Drift.check(@cfn, "test-stack", template: { "Resources" => {} }, poller: D::Poller.instant, output: @output)

      assert_equal 100, result.in_sync.length
      assert_equal [ "Deleted" ], result.deleted_resources.map(&:logical_id)
      assert @output.announcements.any? { |line| line.include?("Unknown: access denied") }
    end

    # propagates errors from later drift result pages
    def test_propagates_errors_from_later_drift_result_pages
      now = Time.utc(2026, 1, 1)
      @cfn.raw.stub_responses(:detect_stack_drift, { stack_drift_detection_id: "detection-id" })
      @cfn.raw.stub_responses(:describe_stack_drift_detection_status, {
        stack_id: STACK_ID, stack_drift_detection_id: "detection-id", detection_status: "DETECTION_COMPLETE", timestamp: now
      })
      @cfn.raw.stub_responses(:describe_stack_resource_drifts, [
        { stack_resource_drifts: [], next_token: "page-2" },
        Aws::CloudFormation::Errors::ValidationError.new(nil, "pagination failed")
      ])

      error = assert_raises(RubyCdk::PreconditionError) do
        D::Drift.check(@cfn, "test-stack", template: { "Resources" => {} }, poller: D::Poller.instant, output: @output)
      end
      assert_includes error.message, "pagination failed"
    end

    # throws error when drift detection takes too long
    def test_throws_error_when_drift_detection_takes_too_long
      @fake.drift("test-stack", detection_id: "drift-detection-id",
        statuses: [ { detection_status: "DETECTION_IN_PROGRESS" } ])
      poller = D::Poller.new(interval: 1, factor: 1, max_interval: 1, limit: 2, sleep: ->(_s) { })

      error = assert_raises(D::DriftDetectionFailed) do
        D::Drift.check(@fake, "test-stack", template: { "Resources" => {} }, poller: poller, output: @output)
      end

      assert_includes error.message, "Timed out after 2 seconds"
      assert @output.announcements.any? { |line| line.include?("Detecting drift") }
    end

    # sends periodic check-in notifications during long-running drift detection
    def test_sends_periodic_check_in_notifications_during_long_running_drift_detection
      @fake.drift("test-stack", detection_id: "drift-detection-id", statuses: [
        { detection_status: "DETECTION_IN_PROGRESS" },
        { detection_status: "DETECTION_IN_PROGRESS" },
        { detection_status: "DETECTION_IN_PROGRESS" },
        { detection_status: "DETECTION_COMPLETE", stack_drift_status: "IN_SYNC" }
      ], resources: [])

      D::Drift.check(@fake, "test-stack", template: { "Resources" => {} }, poller: D::Poller.instant, output: @output)

      assert @output.announcements.any? { |line| line.include?("Detecting drift") }
      assert @output.announcements.any? { |line| line.include?("Waiting for drift detection to complete...") }
    end

    # throws error when detection status is DETECTION_FAILED
    def test_throws_error_when_detection_status_is_detection_failed
      @fake.drift("test-stack", detection_id: "drift-detection-id",
        statuses: [ { detection_status: "DETECTION_FAILED", status_reason: "Something went wrong" } ])

      error = assert_raises(D::DriftDetectionFailed) do
        D::Drift.check(@fake, "test-stack", template: { "Resources" => {} }, poller: D::Poller.instant, output: @output)
      end

      assert_equal "Drift detection failed: Something went wrong", error.message
      assert @output.announcements.any? { |line| line.include?("Detecting drift") }
    end

    # throws error when detection fails
    def test_throws_error_when_detection_fails
      @fake.drift("test-stack", detection_id: "test-detection-id",
        statuses: [ { detection_status: "DETECTION_FAILED", status_reason: "Some failure reason" } ])

      error = assert_raises(D::DriftDetectionFailed) do
        D::Drift.check(@fake, "test-stack", template: { "Resources" => {} }, poller: D::Poller.instant, output: @output)
      end

      assert_equal "Drift detection failed: Some failure reason", error.message
      assert @output.announcements.any? { |line| line.include?("Detecting drift") }
    end

    # handles UNKNOWN stack drift status
    def test_handles_unknown_stack_drift_status
      @fake.drift("test-stack", detection_id: "test-detection-id",
        statuses: [ { detection_status: "DETECTION_COMPLETE", stack_drift_status: "UNKNOWN",
          status_reason: "Unable to check drift for some resources" } ],
        resources: [])

      D::Drift.check(@fake, "test-stack", template: { "Resources" => {} }, poller: D::Poller.instant, output: @output)

      assert @output.announcements.any? { |line| line.include?("Stack drift status is UNKNOWN") }
      assert @output.announcements.any? { |line| line.include?("Unable to check drift for some resources") }
    end

    # handles resources with UNKNOWN drift status
    def test_handles_resources_with_unknown_drift_status
      @fake.drift("test-stack", detection_id: "test-detection-id",
        statuses: [ { detection_status: "DETECTION_COMPLETE", stack_drift_status: "UNKNOWN" } ],
        resources: [
          { logical_id: "MyResource1", resource_type: "AWS::S3::Bucket", status: "UNKNOWN",
            status_reason: "Insufficient permissions to check drift" }
        ])

      D::Drift.check(@fake, "test-stack", template: { "Resources" => {} }, poller: D::Poller.instant, output: @output)

      assert @output.announcements.any? { |line| line.include?("Some resources have UNKNOWN drift status") }
      assert @output.announcements.any? { |line| line.include?("MyResource1") }
      assert @output.announcements.any? { |line| line.include?("Insufficient permissions to check drift") }
    end

    # sends periodic check-in message during drift detection wait
    def test_sends_periodic_check_in_message_during_drift_detection_wait
      @fake.drift("test-stack", detection_id: "drift-detection-id", statuses: [
        { detection_status: "DETECTION_IN_PROGRESS" },
        { detection_status: "DETECTION_COMPLETE", stack_drift_status: "IN_SYNC" }
      ], resources: [])

      D::Drift.check(@fake, "test-stack", template: { "Resources" => {} }, poller: D::Poller.instant, output: @output)

      assert @output.announcements.any? { |line| line.include?("Waiting for drift detection to complete...") }
    end

    # --- api/drift/drift.test.ts: formatStackDrift

    # detects drift
    def test_detects_drift
      drifts = [
        D::ResourceDrift.new(
          logical_id: "GiveUpTheFunc", physical_id: "gotta-have-that-func",
          resource_type: "AWS::Lambda::Function", status: "MODIFIED",
          property_differences: [
            D::PropertyDifference.new(property_path: "/Description", expected_value: "Some description",
              actual_value: "Tear the Roof Off the Sucker", difference_type: "NOT_EQUAL")
          ]
        )
      ]

      result = D::Drift.classify("test-stack", FUNC_TEMPLATE, drifts)

      assert_equal 1, result.num_resources_with_drift
      [ "Modified Resources", "AWS::Lambda::Function", "GiveUpTheFunc", "Description", "Some description",
        "Tear the Roof Off the Sucker" ].each do |expected|
        assert_includes result.modified, expected
      end
      assert_includes result.summary, "1 resource has drifted"
    end

    # detects multiple drifts
    def test_detects_multiple_drifts
      drifts = [
        D::ResourceDrift.new(
          logical_id: "MyVpc", physical_id: "MyVpc", resource_type: "AWS::EC2::VPC", status: "MODIFIED",
          property_differences: [
            D::PropertyDifference.new(property_path: "/CidrBlock", expected_value: "10.0.0.0/16",
              actual_value: "10.0.0.1/16", difference_type: "NOT_EQUAL")
          ]
        ),
        D::ResourceDrift.new(logical_id: "SomeRoute", physical_id: "SomeRoute",
          resource_type: "AWS::EC2::Route", status: "DELETED")
      ]

      result = D::Drift.classify("test-stack", FUNC_TEMPLATE, drifts)

      assert_equal 2, result.num_resources_with_drift
      [ "Modified Resources", "AWS::EC2::VPC", "MyVpc", "CidrBlock", "10.0.0.0/16", "10.0.0.1/16" ].each do |expected|
        assert_includes result.modified, expected
      end
      assert_includes result.deleted, "AWS::EC2::Route"
      assert_includes result.deleted, "SomeRoute"
      assert_includes result.summary, "2 resources have drifted"
    end

    # no drift detected
    def test_no_drift_detected
      result = D::Drift.classify("test-stack", FUNC_TEMPLATE, [])

      assert_equal 0, result.num_resources_with_drift
      assert_includes result.summary, "No drift detected"
    end

    # formatting with verbose should show unchecked resources
    def test_formatting_with_verbose_should_show_unchecked_resources
      template = {
        "Resources" => {
          "SomeID" => { "Type" => "AWS::Lambda::Function" },
          "AnotherID" => { "Type" => "AWS::Lambda::Function" },
          "OneMoreID" => { "Type" => "AWS::Lambda::Function" }
        }
      }
      drifts = [
        D::ResourceDrift.new(
          logical_id: "SomeID", resource_type: "AWS::Lambda::Function", status: "MODIFIED",
          property_differences: [
            D::PropertyDifference.new(property_path: "/Description", expected_value: "Understand Understand",
              actual_value: "The Concept of Love", difference_type: "NOT_EQUAL")
          ]
        ),
        D::ResourceDrift.new(logical_id: "OneMoreID", resource_type: "AWS::Lambda::Function", status: "IN_SYNC")
      ]

      result = D::Drift.classify("test-stack", template, drifts)

      assert_equal 1, result.num_resources_with_drift
      assert_includes result.summary, "1 resource has drifted"
      assert_includes result.unchanged, "Resources In Sync"
      assert_includes result.unchecked, "Unchecked Resources"
    end

    # formatting with different drift statuses
    def test_formatting_with_different_drift_statuses
      drifts = [
        D::ResourceDrift.new(
          logical_id: "Resource1", physical_id: "physical-id-1", resource_type: "AWS::S3::Bucket", status: "MODIFIED",
          property_differences: [
            D::PropertyDifference.new(property_path: "/BucketName", expected_value: "expected-name",
              actual_value: "actual-name", difference_type: "NOT_EQUAL")
          ]
        ),
        D::ResourceDrift.new(logical_id: "Resource2", physical_id: "physical-id-2", resource_type: "AWS::IAM::Role", status: "DELETED"),
        D::ResourceDrift.new(logical_id: "Resource3", physical_id: "physical-id-3", resource_type: "AWS::Lambda::Function", status: "IN_SYNC"),
        D::ResourceDrift.new(logical_id: "Resource4", physical_id: "physical-id-4", resource_type: "AWS::DynamoDB::Table", status: "NOT_CHECKED")
      ]

      result = D::Drift.classify("test-stack", FUNC_TEMPLATE, drifts)

      assert_equal 2, result.num_resources_with_drift
      assert_includes result.modified, "Modified Resources"
      assert_includes result.modified, "AWS::S3::Bucket"
      assert_includes result.modified, "Resource1"
      assert_includes result.deleted, "Deleted Resources"
      assert_includes result.deleted, "AWS::IAM::Role"
      assert_includes result.deleted, "Resource2"
      assert_includes result.summary, "2 resources have drifted"
    end

    # formatting with UNKNOWN drift status
    def test_formatting_with_unknown_drift_status
      template = {
        "Resources" => {
          "Resource1" => { "Type" => "AWS::S3::Bucket" },
          "Resource2" => { "Type" => "AWS::IAM::Role" },
          "Resource3" => { "Type" => "AWS::Lambda::Function" }
        }
      }
      drifts = [
        D::ResourceDrift.new(
          logical_id: "Resource1", physical_id: "physical-id-1", resource_type: "AWS::S3::Bucket", status: "MODIFIED",
          property_differences: [
            D::PropertyDifference.new(property_path: "/BucketName", expected_value: "expected-name",
              actual_value: "actual-name", difference_type: "NOT_EQUAL")
          ]
        ),
        D::ResourceDrift.new(logical_id: "Resource2", physical_id: "physical-id-2", resource_type: "AWS::IAM::Role", status: "UNKNOWN"),
        D::ResourceDrift.new(logical_id: "Resource3", physical_id: "physical-id-3", resource_type: "AWS::Lambda::Function", status: "IN_SYNC")
      ]

      result = D::Drift.classify("test-stack", template, drifts)

      assert_equal 1, result.num_resources_with_drift
      assert_includes result.modified, "Modified Resources"
      assert_includes result.modified, "AWS::S3::Bucket"
      assert_includes result.modified, "Resource1"
      assert_includes result.summary, "1 resource has drifted"
      assert_includes result.unchecked, "AWS::IAM::Role"
      assert_includes result.unchecked, "Resource2"
      assert_equal 1, result.num_resources_unchecked
    end

    # formatting with only UNKNOWN drift status
    def test_formatting_with_only_unknown_drift_status
      template = {
        "Resources" => {
          "Resource1" => { "Type" => "AWS::S3::Bucket" },
          "Resource2" => { "Type" => "AWS::IAM::Role" }
        }
      }
      drifts = [
        D::ResourceDrift.new(logical_id: "Resource1", physical_id: "physical-id-1", resource_type: "AWS::S3::Bucket", status: "UNKNOWN"),
        D::ResourceDrift.new(logical_id: "Resource2", physical_id: "physical-id-2", resource_type: "AWS::IAM::Role", status: "UNKNOWN")
      ]

      result = D::Drift.classify("test-stack", template, drifts)

      assert_equal 0, result.num_resources_with_drift
      assert_includes result.summary, "No drift detected"
      assert result.unchecked
      assert_includes result.unchecked, "AWS::S3::Bucket"
      assert_includes result.unchecked, "Resource1"
      assert_includes result.unchecked, "AWS::IAM::Role"
      assert_includes result.unchecked, "Resource2"
      assert_equal 2, result.num_resources_unchecked
    end

    # filters out AWS::CDK::Metadata resources from drift count
    def test_filters_out_aws_cdk_metadata_resources_from_drift_count
      template = template_with_metadata("MyBucket" => { "Type" => "AWS::S3::Bucket" })
      drifts = [
        D::ResourceDrift.new(
          logical_id: "MyBucket", physical_id: "physical-bucket-id", resource_type: "AWS::S3::Bucket", status: "MODIFIED",
          property_differences: [
            D::PropertyDifference.new(property_path: "/BucketName", expected_value: "test-bucket",
              actual_value: "actual-bucket-name", difference_type: "NOT_EQUAL")
          ]
        ),
        D::ResourceDrift.new(
          logical_id: "CDKMetadata", physical_id: "physical-metadata-id", resource_type: "AWS::CDK::Metadata", status: "MODIFIED",
          property_differences: [
            D::PropertyDifference.new(property_path: "/Analytics", expected_value: "placeholder-string",
              actual_value: "different-analytics-value", difference_type: "NOT_EQUAL")
          ]
        )
      ]

      result = D::Drift.classify("test-stack", template, drifts)

      assert_equal 1, result.num_resources_with_drift
      assert_includes result.summary, "1 resource has drifted"
      assert_includes result.modified, "AWS::S3::Bucket"
      assert_includes result.modified, "MyBucket"
      refute_includes result.modified, "AWS::CDK::Metadata"
      refute_includes result.modified, "CDKMetadata"
    end

    # filters out AWS::CDK::Metadata resources from deleted resources section
    def test_filters_out_aws_cdk_metadata_resources_from_deleted_resources_section
      template = template_with_metadata("MyRole" => { "Type" => "AWS::IAM::Role" })
      drifts = [
        D::ResourceDrift.new(logical_id: "MyRole", physical_id: "physical-role-id", resource_type: "AWS::IAM::Role", status: "DELETED"),
        D::ResourceDrift.new(logical_id: "CDKMetadata", physical_id: "physical-metadata-id", resource_type: "AWS::CDK::Metadata", status: "DELETED")
      ]

      result = D::Drift.classify("test-stack", template, drifts)

      assert_equal 1, result.num_resources_with_drift
      assert_includes result.summary, "1 resource has drifted"
      assert_includes result.deleted, "AWS::IAM::Role"
      assert_includes result.deleted, "MyRole"
      refute_includes result.deleted, "AWS::CDK::Metadata"
      refute_includes result.deleted, "CDKMetadata"
    end

    # handles empty resource drift results
    def test_handles_empty_resource_drift_results
      template = { "Resources" => { "MyBucket" => { "Type" => "AWS::S3::Bucket" } } }

      result = D::Drift.classify("test-stack", template, [])

      assert_equal 0, result.num_resources_with_drift
      assert_includes result.summary, "No drift detected"
      assert_equal 1, result.num_resources_unchecked
    end

    # formatTreeDiff handles ADDITION and REMOVAL differences
    def test_format_tree_diff_handles_addition_and_removal_differences
      template = { "Resources" => { "MyResource" => { "Type" => "AWS::S3::Bucket" } } }
      drifts = [
        D::ResourceDrift.new(
          logical_id: "MyResource", physical_id: "physical-id", resource_type: "AWS::S3::Bucket", status: "MODIFIED",
          property_differences: [
            D::PropertyDifference.new(property_path: "/AddedProperty", expected_value: nil, actual_value: "new-value", difference_type: "ADD"),
            D::PropertyDifference.new(property_path: "/RemovedProperty", expected_value: "old-value", actual_value: nil, difference_type: "REMOVE")
          ]
        )
      ]

      result = D::Drift.classify("test-stack", template, drifts)

      assert_equal 1, result.num_resources_with_drift
      assert result.modified
      assert_includes result.modified, "AddedProperty"
      assert_includes result.modified, "RemovedProperty"
    end

    # --- actions/drift.test.ts

    STACK_WITH_BUCKET = <<~RUBY
      require "ruby-cdk"
      RubyCdk::App.new do |app|
        RubyCdk::Stack.new(app, "Stack1") do
          resource("MyBucket", "AWS::S3::Bucket")
        end
      end
    RUBY

    # reports drift from later pages instead of marking the resource unchecked
    def test_reports_drift_from_later_pages_instead_of_marking_the_resource_unchecked
      write_app(STACK_WITH_BUCKET)
      now = Time.utc(2026, 1, 1)
      @cfn.raw.stub_responses(:detect_stack_drift, { stack_drift_detection_id: "12345" })
      @cfn.raw.stub_responses(:describe_stack_drift_detection_status, {
        stack_id: STACK_ID, stack_drift_detection_id: "12345", detection_status: "DETECTION_COMPLETE", timestamp: now
      })
      @cfn.raw.stub_responses(:describe_stack_resource_drifts, [
        { stack_resource_drifts: [], next_token: "page-2" },
        {
          stack_resource_drifts: [
            {
              stack_id: STACK_ID, logical_resource_id: "MyBucket", physical_resource_id: "physical-id-1",
              resource_type: "AWS::S3::Bucket", stack_resource_drift_status: "DELETED", timestamp: now
            }
          ]
        }
      ])

      result = cli("drift", "--all", aws: CliHelpers::FakeAws.new(cfn: @cfn))

      assert_equal 0, result.code
      assert_includes result.err.string, "Deleted Resources"
      assert_includes result.err.string, "Number of resources with drift: 1"
      refute_includes result.err.string, "unchecked"
      assert_equal({ stack_name: "Stack1", next_token: "page-2" }, sent(@cfn, :describe_stack_resource_drifts))
    end

    # if no drift is returned, warn user
    def test_if_no_drift_is_returned_warn_user
      write_app(STACK_WITH_BUCKET)
      @fake.drift("Stack1", detection_id: "12345", resources: nil)

      result = cli("drift", "--all", aws: CliHelpers::FakeAws.new(cfn: @fake))

      assert_equal 0, result.code
      assert_includes result.err.string, "No drift results available"
    end

    # returns stack drift and ignores metadata resource
    def test_returns_stack_drift_and_ignores_metadata_resource
      write_app(STACK_WITH_BUCKET)
      @fake.drift("Stack1", detection_id: "12345", resources: [
        {
          logical_id: "MyBucket", physical_id: "physical-id-1", resource_type: "AWS::S3::Bucket", status: "MODIFIED",
          property_differences: [
            { property_path: "/BucketName", expected_value: "expected-name", actual_value: "actual-name", difference_type: "NOT_EQUAL" }
          ]
        }
      ])

      result = cli("drift", "--all", aws: CliHelpers::FakeAws.new(cfn: @fake))

      assert_equal 0, result.code
      assert_includes result.err.string, "Modified Resources"
      assert_includes result.err.string, "[~] AWS::S3::Bucket MyBucket"
      assert_includes result.err.string, "Number of resources with drift: 1"
      refute_includes result.err.string, "unchecked"
    end

    # can invoke drift action without options
    def test_can_invoke_drift_action_without_options
      write_app(STACK_WITH_BUCKET)
      @fake.drift("Stack1", detection_id: "12345", resources: nil)

      result = cli("drift", aws: CliHelpers::FakeAws.new(cfn: @fake))

      assert_equal 0, result.code
      assert_includes result.err.string, "No drift results available"
    end

    # resources without a drift record are reported as unchecked in the summary
    def test_resources_without_a_drift_record_are_reported_as_unchecked_in_the_summary
      write_app(STACK_WITH_BUCKET)
      @fake.drift("Stack1", detection_id: "12345", resources: [])

      result = cli("drift", "--all", aws: CliHelpers::FakeAws.new(cfn: @fake))

      assert_equal 0, result.code
      assert_includes result.err.string, "Number of resources with drift: 0 (1 unchecked)"
    end

    # summary has no unchecked suffix when all resources were checked
    def test_summary_has_no_unchecked_suffix_when_all_resources_were_checked
      write_app(STACK_WITH_BUCKET)
      @fake.drift("Stack1", detection_id: "12345", resources: [
        { logical_id: "MyBucket", physical_id: "physical-id-1", resource_type: "AWS::S3::Bucket", status: "IN_SYNC" }
      ])

      result = cli("drift", "--all", aws: CliHelpers::FakeAws.new(cfn: @fake))

      assert_equal 0, result.code
      assert_includes result.err.string, "Number of resources with drift: 0"
      refute_includes result.err.string, "unchecked"
    end

    # --- commands/drift.test.ts

    TWO_STACKS = <<~RUBY
      require "ruby-cdk"
      RubyCdk::App.new do |app|
        RubyCdk::Stack.new(app, "Stack1") do
          resource("HelloWorldFunction", "AWS::Lambda::Function", properties: {
            "Code" => { "ZipFile" => "def handler(event:, context:); end" },
            "Handler" => "index.handler",
            "Role" => "arn:aws:iam::111122223333:role/r",
            "Runtime" => "ruby4.0"
          })
        end
        RubyCdk::Stack.new(app, "Stack2") do
          resource("HelloWorldFunction", "AWS::Lambda::Function", properties: {
            "Code" => { "ZipFile" => "def handler(event:, context:); end" },
            "Handler" => "index.handler",
            "Role" => "arn:aws:iam::111122223333:role/r",
            "Runtime" => "ruby4.0"
          })
        end
      end
    RUBY

    # exits with code 1 when drift is detected and fail flag is set
    def test_exits_with_code_1_when_drift_is_detected_and_fail_flag_is_set
      write_app(TWO_STACKS)
      @fake.drift("Stack1", resources: [
        {
          logical_id: "HelloWorldFunction", resource_type: "AWS::Lambda::Function", status: "MODIFIED",
          property_differences: [
            { property_path: "/Description", expected_value: "A simple hello world Lambda function",
              actual_value: "A simple, drifted hello world Lambda function", difference_type: "NOT_EQUAL" }
          ]
        }
      ])

      result = cli("drift", "Stack1", "--fail", aws: CliHelpers::FakeAws.new(cfn: @fake))

      assert_equal 1, result.code
    end

    # exits with code 0 when no drift is detected and fail flag is set
    def test_exits_with_code_0_when_no_drift_is_detected_and_fail_flag_is_set
      write_app(TWO_STACKS)
      @fake.drift("Stack2", resources: [
        { logical_id: "HelloWorldFunction", resource_type: "AWS::Lambda::Function", status: "IN_SYNC" }
      ])

      result = cli("drift", "Stack2", "--fail", aws: CliHelpers::FakeAws.new(cfn: @fake))

      assert_equal 0, result.code
    end
  end
end

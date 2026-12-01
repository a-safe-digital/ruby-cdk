# frozen_string_literal: true

require "test_helper"
require "json"
require "ruby_cdk/deploy"
require "ruby_cdk/deploy/fakes"

class DriftEngineTest < Minitest::Test
  D = RubyCdk::Deploy

  TEMPLATE = {
    "AWSTemplateFormatVersion" => "2010-09-09",
    "Resources" => {
      "Bucket" => { "Type" => "AWS::S3::Bucket", "Properties" => { "BucketName" => "expected-bucket" } },
      "Queue" => { "Type" => "AWS::SQS::Queue", "Properties" => { "VisibilityTimeout" => 30 } },
      "Role" => { "Type" => "AWS::IAM::Role", "Properties" => { "RoleName" => "app-role" } }
    }
  }.freeze

  def setup
    @client = D::Fakes::CfnClient.new
    @output = D::Fakes::Output.new
  end

  def test_runs_the_three_phases_in_order_and_returns_in_sync_result
    @client.drift("blog", detection_id: "det-1", resources: [
      { logical_id: "Bucket", physical_id: "expected-bucket", resource_type: "AWS::S3::Bucket", status: "IN_SYNC" },
      { logical_id: "Queue", physical_id: "queue-url", resource_type: "AWS::SQS::Queue", status: "IN_SYNC" },
      { logical_id: "Role", physical_id: "app-role", resource_type: "AWS::IAM::Role", status: "IN_SYNC" }
    ])

    result = D::Drift.check(@client, "blog", template: TEMPLATE, poller: D::Poller.instant, output: @output)

    assert_equal %i[detect_stack_drift describe_stack_drift_detection_status describe_stack_resource_drifts],
      @client.operations
    assert_equal [ "det-1" ], @client.calls_to(:describe_stack_drift_detection_status).first.args
    assert result.available?
    refute result.drifted?
    assert_equal 0, result.num_resources_with_drift
    assert_equal 0, result.num_resources_unchecked
    assert_equal 3, result.in_sync.length
    assert_equal "No drift detected", result.summary
    assert_nil result.modified
    assert_nil result.deleted
    assert_nil result.unchecked
    assert_nil result.unchanged
    assert @output.announcements.any? { |line| line.include?("Detecting drift with ID det-1 for stack blog...") }
  end

  def test_polls_until_detection_complete_and_announces_waiting
    @client.drift("blog", detection_id: "det-2", statuses: [
      { detection_status: "DETECTION_IN_PROGRESS" },
      { detection_status: "DETECTION_IN_PROGRESS" },
      { detection_status: "DETECTION_COMPLETE", stack_drift_status: "IN_SYNC" }
    ], resources: [
      { logical_id: "Bucket", resource_type: "AWS::S3::Bucket", status: "IN_SYNC" },
      { logical_id: "Queue", resource_type: "AWS::SQS::Queue", status: "IN_SYNC" },
      { logical_id: "Role", resource_type: "AWS::IAM::Role", status: "IN_SYNC" }
    ])

    result = D::Drift.check(@client, "blog", template: JSON.generate(TEMPLATE), poller: D::Poller.instant, output: @output)

    assert_equal 3, @client.calls_to(:describe_stack_drift_detection_status).length
    assert_equal 2, @output.announcements.count { |line| line == "Waiting for drift detection to complete..." }
    refute result.drifted?
  end

  def test_detection_failed_raises_with_reason_or_default_reason
    @client.drift("blog", detection_id: "det-fail", statuses: [
      { detection_status: "DETECTION_FAILED", status_reason: "AccessDenied" }
    ])

    error = assert_raises(D::DriftDetectionFailed) do
      D::Drift.check(@client, "blog", template: TEMPLATE, poller: D::Poller.instant, output: @output)
    end
    assert_equal "Drift detection failed: AccessDenied", error.message

    @client.drift("empty-reason", detection_id: "det-fail-2", statuses: [
      { detection_status: "DETECTION_FAILED", status_reason: "   " }
    ])
    fallback = assert_raises(D::DriftDetectionFailed) do
      D::Drift.check(@client, "empty-reason", template: TEMPLATE, poller: D::Poller.instant)
    end
    assert_equal "Drift detection failed: No reason provided", fallback.message
  end

  def test_timeout_raises_drift_detection_failed_with_limit
    @client.drift("blog", detection_id: "det-slow", statuses: [
      { detection_status: "DETECTION_IN_PROGRESS" }
    ])
    poller = D::Poller.new(interval: 1, factor: 1, max_interval: 1, limit: 3, sleep: ->(_s) { })

    error = assert_raises(D::DriftDetectionFailed) do
      D::Drift.check(@client, "blog", template: TEMPLATE, poller: poller)
    end
    assert_equal "Drift detection failed: Timed out after 3 seconds.", error.message
  end

  def test_announces_unknown_stack_and_resource_status_reasons
    @client.drift("blog", detection_id: "det-unk", statuses: [
      { detection_status: "DETECTION_COMPLETE", stack_drift_status: "UNKNOWN", status_reason: "Some resources failed" }
    ], resources: [
      { logical_id: "Bucket", resource_type: "AWS::S3::Bucket", status: "UNKNOWN", status_reason: "No permission" },
      { logical_id: "Queue", resource_type: "AWS::SQS::Queue", status: "IN_SYNC" }
    ])

    result = D::Drift.check(@client, "blog", template: TEMPLATE, poller: D::Poller.instant, output: @output)

    refute result.drifted?
    assert_equal 2, result.num_resources_unchecked, "Bucket (UNKNOWN) and Role (no record) are both unchecked"
    assert @output.announcements.any? { |line| line.include?("Stack drift status is UNKNOWN") && line.include?("Some resources failed") }
    assert @output.announcements.any? { |line| line.include?("Some resources have UNKNOWN drift status") && line.include?("Bucket: No permission") }
  end

  def test_classifies_modified_deleted_in_sync_unknown_not_checked_and_missing
    drifts = [
      D::ResourceDrift.new(
        logical_id: "Bucket", physical_id: "b1", resource_type: "AWS::S3::Bucket", status: "MODIFIED",
        property_differences: [
          D::PropertyDifference.new(property_path: "/BucketName", expected_value: "old", actual_value: "new", difference_type: "NOT_EQUAL"),
          D::PropertyDifference.new(property_path: "/AddedProp", expected_value: nil, actual_value: "v", difference_type: "ADD"),
          D::PropertyDifference.new(property_path: "/RemovedProp", expected_value: "gone", actual_value: nil, difference_type: "REMOVE")
        ]
      ),
      D::ResourceDrift.new(logical_id: "Queue", physical_id: "q1", resource_type: "AWS::SQS::Queue", status: "DELETED"),
      D::ResourceDrift.new(logical_id: "Role", physical_id: "r1", resource_type: "AWS::IAM::Role", status: "UNKNOWN", status_reason: "throttled"),
      D::ResourceDrift.new(logical_id: "Extra", physical_id: "e1", resource_type: "AWS::SNS::Topic", status: "IN_SYNC"),
      D::ResourceDrift.new(logical_id: "Skipped", physical_id: "s1", resource_type: "AWS::DynamoDB::Table", status: "NOT_CHECKED")
    ]

    result = D::Drift.classify("blog", TEMPLATE, drifts, detection_id: "det-3", stack_drift_status: "DRIFTED")

    assert result.drifted?
    assert_equal 2, result.num_resources_with_drift
    assert_equal 1, result.num_resources_unchecked
    assert_equal %w[Bucket], result.modified_resources.map(&:logical_id)
    assert_equal %w[Queue], result.deleted_resources.map(&:logical_id)
    assert_equal %w[Extra], result.in_sync.map(&:logical_id)
    assert_equal %w[Role], result.unchecked_resources.map(&:logical_id)
    assert_equal %w[Skipped], result.not_checked_resources.map(&:logical_id)

    assert_includes result.modified, "Modified Resources\n[~] AWS::S3::Bucket Bucket\n"
    assert_includes result.modified, " ├─ [~] /BucketName\n     ├─ [-] old\n     └─ [+] new\n"
    assert_includes result.modified, " ├─ [+] /AddedProp\n"
    assert_includes result.modified, " └─ [-] /RemovedProp\n"
    assert_includes result.deleted, "Deleted Resources\n[-] AWS::SQS::Queue Queue\n"
    assert_includes result.unchanged, "Resources In Sync\n[ ] AWS::SNS::Topic Extra\n"
    assert_includes result.unchecked, "Unchecked Resources\n[ ] AWS::IAM::Role Role\n"
    assert_equal "2 resources have drifted from their expected configuration", result.summary
  end

  def test_difference_kind_falls_back_to_expected_and_actual_when_difference_type_nil
    drifts = [
      D::ResourceDrift.new(
        logical_id: "Bucket", resource_type: "AWS::S3::Bucket", status: "MODIFIED",
        property_differences: [
          D::PropertyDifference.new(property_path: "/Added", expected_value: nil, actual_value: "a"),
          D::PropertyDifference.new(property_path: "/Removed", expected_value: "r", actual_value: nil),
          D::PropertyDifference.new(property_path: "/Changed", expected_value: "x", actual_value: "y")
        ]
      )
    ]

    result = D::Drift.classify("blog", nil, drifts)

    assert_includes result.modified, " ├─ [+] /Added\n"
    assert_includes result.modified, " ├─ [-] /Removed\n"
    assert_includes result.modified, " └─ [~] /Changed\n     ├─ [-] x\n     └─ [+] y\n"
    assert_equal "1 resource has drifted from their expected configuration", result.summary
  end

  def test_ignores_cdk_metadata_resources_everywhere
    template = {
      "Resources" => {
        "Bucket" => { "Type" => "AWS::S3::Bucket" },
        "CDKMetadata" => { "Type" => "AWS::CDK::Metadata" }
      }
    }
    drifts = [
      D::ResourceDrift.new(logical_id: "Bucket", resource_type: "AWS::S3::Bucket", status: "IN_SYNC"),
      D::ResourceDrift.new(logical_id: "CDKMetadata", resource_type: "AWS::CDK::Metadata", status: "MODIFIED",
        property_differences: [ D::PropertyDifference.new(property_path: "/Analytics", expected_value: "a", actual_value: "b",
          difference_type: "NOT_EQUAL") ])
    ]

    result = D::Drift.classify("blog", template, drifts)

    refute result.drifted?
    assert_equal 0, result.num_resources_with_drift
    assert_equal 0, result.num_resources_unchecked
    assert_nil result.modified
  end

  def test_unavailable_results_when_client_returns_nil
    @client.drift("blog", detection_id: "det-nil", resources: nil)

    result = D::Drift.check(@client, "blog", template: TEMPLATE, poller: D::Poller.instant)

    refute result.available?
    refute result.drifted?
    assert_equal "blog: No drift results available", result.summary
    assert_equal "blog: No drift results available", D::Drift.render(result)
    assert_equal "✨  Number of resources with drift: 0", D::Drift.summary([ result ])
    assert_equal "⚠️  Failed to check drift for 1 stack(s). Check log for more details.",
      D::Drift.unavailable_warning([ result ])
    assert_equal false, result.to_h["available"]
  end

  def test_render_respects_verbose_and_quiet_and_summary_formats_unchecked_suffix
    drifts = [
      D::ResourceDrift.new(logical_id: "Bucket", resource_type: "AWS::S3::Bucket", status: "MODIFIED",
        property_differences: [ D::PropertyDifference.new(property_path: "/Tags", expected_value: "a", actual_value: "b",
          difference_type: "NOT_EQUAL") ]),
      D::ResourceDrift.new(logical_id: "Queue", resource_type: "AWS::SQS::Queue", status: "IN_SYNC")
    ]
    drifted = D::Drift.classify("blog", TEMPLATE, drifts)
    clean = D::Drift.classify("site", { "Resources" => { "Q" => { "Type" => "AWS::SQS::Queue" } } },
      [ D::ResourceDrift.new(logical_id: "Q", resource_type: "AWS::SQS::Queue", status: "IN_SYNC") ])

    plain = D::Drift.render(drifted)
    assert_includes plain, "Stack blog"
    assert_includes plain, "Modified Resources"
    refute_includes plain, "Resources In Sync"
    refute_includes plain, "Unchecked Resources"

    verbose = D::Drift.render(drifted, verbose: true)
    assert_includes verbose, "Resources In Sync"
    assert_includes verbose, "Unchecked Resources"

    assert_equal "", D::Drift.render(clean, quiet: true)
    assert_includes D::Drift.render(drifted, quiet: true), "Stack blog"
    assert_equal "✨  Number of resources with drift: 1 (1 unchecked)", D::Drift.summary([ drifted, clean ])
    assert_equal "✨  Number of resources with drift: 0", D::Drift.summary([ clean ])
    assert_nil D::Drift.unavailable_warning([ drifted, clean ])
  end

  def test_to_h_carries_structured_machine_contract
    drifts = [
      D::ResourceDrift.new(logical_id: "Bucket", physical_id: "b1", resource_type: "AWS::S3::Bucket", status: "MODIFIED",
        property_differences: [ D::PropertyDifference.new(property_path: "/BucketName", expected_value: "a", actual_value: "b",
          difference_type: "NOT_EQUAL") ]),
      D::ResourceDrift.new(logical_id: "Role", physical_id: "r1", resource_type: "AWS::IAM::Role", status: "UNKNOWN",
        status_reason: "AccessDenied")
    ]
    result = D::Drift.classify("blog", TEMPLATE, drifts, detection_id: "det-9", stack_drift_status: "DRIFTED")
    hash = result.to_h

    assert_equal "blog", hash["name"]
    assert_equal "det-9", hash["detection_id"]
    assert_equal "DRIFTED", hash["stack_drift_status"]
    assert_equal true, hash["available"]
    assert_equal true, hash["drifted"]
    assert_equal 1, hash["num_resources_with_drift"]
    assert_equal 2, hash["num_resources_unchecked"]
    assert_equal "/BucketName", hash["modified"].first["property_differences"].first["property_path"]
    assert_equal "AccessDenied", hash["unchecked"].find { |r| r["logical_id"] == "Role" }["status_reason"]
  end

  def test_poller_drift_uses_cdk_interval_and_limit
    poller = D::Poller.drift

    assert_equal 300, poller.limit
  end
end

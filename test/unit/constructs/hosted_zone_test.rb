# frozen_string_literal: true

require "test_helper"
require "ruby_cdk/constructs"
require "ruby_cdk/test"
require "support/core_helpers"

# This tool's own tests of the hosted zone and its record sets, what no CDK
# case reaches here (docs/07-testing.md section 10): the option checks before
# any template exists, the construct used twice in one stack, the accessors,
# a private zone against a created Vpc, and the refusals of the pieces this
# wave does not carry.
class ConstructsHostedZoneTest < CoreHelpers::TestCase
  def test_a_zone_used_twice_names_its_resources_after_their_ids
    app = build_app(env: TEST_ENV)
    stack = RubyCdk::Stack.new(app, "stack") do
      a = RubyCdk::Route53::HostedZone.new(self, "ZoneA", zone_name: "a.example.com")
      b = RubyCdk::Route53::HostedZone.new(self, "ZoneB", zone_name: "b.example.com")
      RubyCdk::Route53::ARecord.new(a, "Basic", values: [ "1.2.3.4" ])
      RubyCdk::Route53::ARecord.new(b, "Basic", values: [ "5.6.7.8" ])
    end
    template = RubyCdk::Test.template(stack)

    template.resource_count_is("AWS::Route53::HostedZone", 2)
    template.resource_count_is("AWS::Route53::RecordSet", 2)
    assert_equal "AWS::Route53::HostedZone", template.get("Resources.ZoneAResource.Type").as_string
    assert_equal "AWS::Route53::HostedZone", template.get("Resources.ZoneBResource.Type").as_string
    assert_equal({ "Ref" => "ZoneAResource" },
      template.get([ "Resources", "ZoneABasicResource", "Properties", "HostedZoneId" ]).as_object)
    assert_equal({ "Ref" => "ZoneBResource" },
      template.get([ "Resources", "ZoneBBasicResource", "Properties", "HostedZoneId" ]).as_object)
  end

  def test_the_accessors_answer_the_resource
    zone = nil
    build_stack do
      zone = RubyCdk::Route53::HostedZone.new(self, "Zone", zone_name: "example.com")
    end

    assert_equal({ "Ref" => "ZoneResource" }, zone.zone_id)
    assert_equal "ZoneResource", zone.logical_id
    assert_equal({ "Fn::GetAtt" => [ "ZoneResource", "NameServers" ] }, zone.hosted_zone_name_servers)
    assert_equal(
      {
        "Fn::Sub" => [
          "arn:${AWS::Partition}:route53:::hostedzone/${ZoneId}",
          { "ZoneId" => { "Ref" => "ZoneResource" } }
        ]
      },
      zone.zone_arn
    )
    # The CDK's zoneName answers the name as given, without the dot the
    # template carries (hosted-zone.ts:269).
    assert_equal "example.com", zone.zone_name
    assert_equal "example.com", zone.name
  end

  def test_a_private_zone_against_a_created_vpc
    built = nil
    build_stack do
      net = RubyCdk::EC2::Vpc.new(self, "Net")
      RubyCdk::Route53::HostedZone.new(self, "Zone", zone_name: "example.internal", vpcs: [ net ])
      built = self
    end

    RubyCdk::Test.template(built).has_resource_properties("AWS::Route53::HostedZone", {
      "Name" => "example.internal.",
      "VPCs" => [
        { "VPCId" => { "Ref" => "NetResource" }, "VPCRegion" => TEST_ENV.region }
      ]
    })
  end

  def test_add_vpc_after_the_zone_is_built_writes_the_pair
    built = nil
    build_stack do
      zone = RubyCdk::Route53::HostedZone.new(self, "Zone", zone_name: "example.internal")
      net = RubyCdk::EC2::Vpc.new(self, "Net")
      zone.add_vpc(net)
      zone.add_vpc({ vpc_id: "vpc-1234", region: "us-east-1" })
      built = self
    end

    RubyCdk::Test.template(built).has_resource_properties("AWS::Route53::HostedZone", {
      "VPCs" => [
        { "VPCId" => { "Ref" => "NetResource" }, "VPCRegion" => TEST_ENV.region },
        { "VPCId" => "vpc-1234", "VPCRegion" => "us-east-1" }
      ]
    })
  end

  def test_a_zone_without_a_stack_env_writes_the_region_reference
    app = RubyCdk::App.new(out_dir: File.join(dir, "out"))
    built = RubyCdk::Stack.new(app, "stack") do
      RubyCdk::Route53::HostedZone.new(self, "Zone", zone_name: "example.internal",
        vpcs: [ { vpc_id: "vpc-1" }, "vpc-2" ])
    end

    RubyCdk::Test.template(built).has_resource_properties("AWS::Route53::HostedZone", {
      "VPCs" => [
        { "VPCId" => "vpc-1", "VPCRegion" => { "Ref" => "AWS::Region" } },
        { "VPCId" => "vpc-2", "VPCRegion" => { "Ref" => "AWS::Region" } }
      ]
    })
  end

  def test_comment_and_query_logging_are_written_only_when_given
    built = nil
    build_stack do
      RubyCdk::Route53::HostedZone.new(self, "Zone", zone_name: "example.com",
        comment: "a comment", query_logs_log_group_arn: "arn:aws:logs:eu-west-1:123456789012:log-group:query")
      built = self
    end
    RubyCdk::Test.template(built).has_resource_properties("AWS::Route53::HostedZone", {
      "HostedZoneConfig" => { "Comment" => "a comment" },
      "QueryLoggingConfig" => { "CloudWatchLogsLogGroupArn" => "arn:aws:logs:eu-west-1:123456789012:log-group:query" }
    })

    # An empty string counts as not given, as JavaScript's falsy check does
    # in the CDK (hosted-zone.ts:262-263).
    empty = nil
    build_stack do
      RubyCdk::Route53::HostedZone.new(self, "Zone", zone_name: "example.com",
        comment: "", query_logs_log_group_arn: "")
      empty = self
    end
    RubyCdk::Test.template(empty).has_resource_properties("AWS::Route53::HostedZone", {
      "Name" => "example.com.",
      "HostedZoneConfig" => RubyCdk::Test::Match.absent,
      "QueryLoggingConfig" => RubyCdk::Test::Match.absent
    })
  end

  def test_the_zone_name_checks_are_the_cdk_s
    assert_raises(RubyCdk::UsageError) { zone_of_name("#{'a' * 256}") }
    assert_raises(RubyCdk::UsageError) { zone_of_name("#{'a' * 64}.com") }
    error = assert_raises(RubyCdk::UsageError) { zone_of_name("bad zone!") }

    assert_match(/zone names can only contain/, error.message)
    error = assert_raises(RubyCdk::UsageError) { zone_of_name(123) }

    assert_match(/zone_name takes a String, got 123/, error.message)
  end

  def test_add_trailing_dot_takes_true_or_false
    assert_raises(RubyCdk::UsageError) { zone_of_name("example.com", add_trailing_dot: "yes") }
  end

  def test_the_vpc_entries_are_checked
    zone = a_private_zone

    [
      [ 12345, /a VPC entry is a Vpc/ ],
      [ { region: "us-east-1" }, /takes vpc_id: and/ ],
      [ { vpc_id: "" }, /non-empty vpc_id String/ ],
      [ { vpc_id: "vpc-1", region: "" }, /non-empty region String/ ],
      [ { vpc_id: "vpc-1", extra: 1 }, /takes vpc_id: and/ ],
      [ [ "vpc-1" ], /a VPC entry is a Vpc/ ]
    ].each do |entry, message|
      error = assert_raises(RubyCdk::UsageError) { zone.add_vpc(entry) }

      assert_match(message, error.message)
    end
  end

  def test_vpcs_takes_an_array
    error = assert_raises(RubyCdk::UsageError) do
      build_stack do
        RubyCdk::Route53::HostedZone.new(self, "Zone", zone_name: "example.com", vpcs: "vpc-1")
      end
    end

    assert_match(/vpcs takes an Array of VPC entries, got "vpc-1"/, error.message)
  end

  def test_the_import_answers_literals_and_builds_nothing
    imported = nil
    built = nil
    build_stack do
      imported = RubyCdk::Route53::HostedZone.from_hosted_zone_attributes(self, "Zone",
        zone_id: "Z123456789", zone_name: "imported.example.com")
      built = self
    end

    assert_equal "Z123456789", imported.zone_id
    assert_equal "imported.example.com", imported.zone_name
    assert_equal "imported.example.com", imported.name
    assert_equal(
      {
        "Fn::Sub" => [
          "arn:${AWS::Partition}:route53:::hostedzone/${ZoneId}",
          { "ZoneId" => "Z123456789" }
        ]
      },
      imported.zone_arn
    )
    RubyCdk::Test.template(built).resource_count_is("AWS::Route53::HostedZone", 0)

    assert_raises(RubyCdk::UsageError) { imported.hosted_zone_name_servers }
    assert_raises(RubyCdk::UsageError) { imported.logical_id }
    assert_raises(RubyCdk::UsageError) { imported.add_vpc("vpc-1") }
  end

  def test_the_import_refuses_blank_attributes
    assert_raises(RubyCdk::UsageError) do
      build_stack do
        RubyCdk::Route53::HostedZone.from_hosted_zone_attributes(self, "Zone", zone_id: "", zone_name: "a.com")
      end
    end
    error = assert_raises(RubyCdk::UsageError) do
      build_stack do
        RubyCdk::Route53::HostedZone.from_hosted_zone_attributes(self, "Zone", zone_id: "Z123", zone_name: nil)
      end
    end

    assert_match(/zone_name takes a non-empty String, got nil/, error.message)
  end

  def test_grant_delegation_names_the_statements_it_refuses
    zone = nil
    build_stack do
      zone = RubyCdk::Route53::HostedZone.new(self, "Zone", zone_name: "example.com")
    end
    error = assert_raises(RubyCdk::UsageError) { zone.grant_delegation("arn:aws:iam::123456789012:role/x") }

    assert_match(/ForAllValues:StringEquals/, error.message)
    assert_match(/IAM::PolicyStatement/, error.message)

    imported = nil
    build_stack do
      imported = RubyCdk::Route53::HostedZone.from_hosted_zone_attributes(self, "Zone",
        zone_id: "Z123", zone_name: "imported.example.com")
    end
    assert_raises(RubyCdk::UsageError) { imported.grant_delegation("arn:aws:iam::123456789012:role/x") }
  end

  def test_the_record_options_are_checked
    zone = nil
    build_stack do
      zone = RubyCdk::Route53::HostedZone.new(self, "Zone", zone_name: "example.com")
    end

    error = assert_raises(RubyCdk::UsageError) do
      RubyCdk::Route53::RecordSet.new(zone.stack, "First", record_type: :a, values: [ "1.2.3.4" ])
    end
    assert_match(/the scope of a record is its zone/, error.message)

    assert_raises(RubyCdk::UsageError) do
      RubyCdk::Route53::RecordSet.new(zone, "Second", record_type: :zzz, values: [ "x" ])
    end
    assert_raises(RubyCdk::UsageError) do
      RubyCdk::Route53::RecordSet.new(zone, "Third", record_type: :a, values: [])
    end
    assert_raises(RubyCdk::UsageError) do
      RubyCdk::Route53::RecordSet.new(zone, "Fourth", record_type: :a, values: [ 1 ])
    end
    error = assert_raises(RubyCdk::UsageError) do
      RubyCdk::Route53::RecordSet.new(zone, "Fifth", record_type: :a, values: [ "1.2.3.4" ], ttl: -1)
    end

    assert_match(/ttl takes a whole number of seconds, got -1/, error.message)
    assert_raises(RubyCdk::UsageError) do
      RubyCdk::Route53::RecordSet.new(zone, "Sixth", record_type: :a, values: [ "1.2.3.4" ], comment: 1)
    end
  end

  def test_the_composite_record_values_are_checked
    zone = nil
    build_stack do
      zone = RubyCdk::Route53::HostedZone.new(self, "Zone", zone_name: "example.com")
    end

    assert_raises(RubyCdk::UsageError) do
      RubyCdk::Route53::SrvRecord.new(zone, "SRV", values: [ { priority: 1, weight: 2, port: 3 } ])
    end
    assert_raises(RubyCdk::UsageError) do
      RubyCdk::Route53::SrvRecord.new(zone, "SRV", values: [ { priority: 1, weight: 2, port: "3", host_name: "h" } ])
    end
    error = assert_raises(RubyCdk::UsageError) do
      RubyCdk::Route53::CaaRecord.new(zone, "CAA", values: [ { flag: 0, tag: :signed, value: "ssl.com" } ])
    end

    assert_match(/the CAA tag takes :issue, :issuewild, :iodef/, error.message)
    assert_raises(RubyCdk::UsageError) do
      RubyCdk::Route53::CaaRecord.new(zone, "CAA", values: [ { flag: "0", tag: :issue, value: "ssl.com" } ])
    end
    assert_raises(RubyCdk::UsageError) do
      RubyCdk::Route53::MxRecord.new(zone, "MX", values: [ { priority: "10", host_name: "mx.example.com" } ])
    end
    assert_raises(RubyCdk::UsageError) do
      RubyCdk::Route53::TxtRecord.new(zone, "TXT", values: [ 42 ])
    end
  end

  def test_a_record_against_the_import_writes_the_literals
    app = build_app(env: TEST_ENV)
    stack = RubyCdk::Stack.new(app, "stack") do
      imported = RubyCdk::Route53::HostedZone.from_hosted_zone_attributes(self, "Zone",
        zone_id: "Z123456789", zone_name: "imported.example.com")
      RubyCdk::Route53::ARecord.new(imported, "A", record_name: "www", values: [ "1.2.3.4" ])
    end

    RubyCdk::Test.template(stack).has_resource_properties("AWS::Route53::RecordSet", {
      "HostedZoneId" => "Z123456789",
      "Name" => "www.imported.example.com.",
      "Type" => "A"
    })
  end

  def test_record_set_accessors_structured_value_validations_and_stackless_vpc
    zone = a_private_zone
    rec = RubyCdk::Route53::ARecord.new(zone, "Web", record_name: "www", values: [ "1.2.3.4" ])
    assert_equal "ZoneWebResource", rec.logical_id
    assert_equal({ "Ref" => "ZoneWebResource" }, rec.domain_name)

    assert_raises(RubyCdk::UsageError) do
      RubyCdk::Route53::SrvRecord.new(zone, "BadSrvHost", values: [ { priority: 1, weight: 1, port: 80, host_name: "" } ])
    end
    assert_raises(RubyCdk::UsageError) do
      RubyCdk::Route53::CaaRecord.new(zone, "BadCaaShape", values: [ "not-a-hash" ])
    end
    assert_raises(RubyCdk::UsageError) do
      RubyCdk::Route53::CaaRecord.new(zone, "BadCaaVal", values: [ { flag: 0, tag: :issue, value: "" } ])
    end
    assert_raises(RubyCdk::UsageError) do
      RubyCdk::Route53::MxRecord.new(zone, "BadMxShape", values: [ "not-a-hash" ])
    end
    assert_raises(RubyCdk::UsageError) do
      RubyCdk::Route53::MxRecord.new(zone, "BadMxHost", values: [ { priority: 10, host_name: "" } ])
    end

    stackless = Struct.new(:vpc_id).new("vpc-123")
    error = assert_raises(RubyCdk::UsageError) { zone.add_vpc(stackless) }
    assert_includes error.message, "a VPC entry is built in a Stack"
  end

  private

  def zone_of_name(name, **options)
    build_stack { RubyCdk::Route53::HostedZone.new(self, "Zone", zone_name: name, **options) }
  end

  # A private zone, for the add_vpc checks: the entry is refused before any
  # template is asked for.
  def a_private_zone
    zone = nil
    build_stack do
      zone = RubyCdk::Route53::HostedZone.new(self, "Zone", zone_name: "example.internal")
    end

    zone
  end
end

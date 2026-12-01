# frozen_string_literal: true

# Ported from the AWS CDK.
#
#   Origin:  packages/aws-cdk-lib/aws-route53/test/hosted-zone.test.ts and
#            packages/aws-cdk-lib/aws-route53/test/record-set.test.ts,
#            in aws/aws-cdk
#   Commit:  c070afb54b9e4dbddd52a85a21077fe970354985 (main, read on 2026-11-30)
#   Licence: Apache-2.0. The AWS CDK's test scenarios; this file's wording is this repository's.
#
# This file ports the zone's defaults - the ARN, the trailing dot of the
# zone name, the VPCs of a private zone, the fromHostedZoneAttributes
# import - and the record cases: the ttl and the zone root, and the A,
# AAAA, CNAME, TXT, SRV, CAA, Amazon CAA, MX and NS shapes. hosted-zone.test.ts
# has 23 test declarations and one test.each table of three rows
# (acceleratedRecoveryEnabled): 26 cases. record-set.test.ts has 59
# declarations and three test.each tables of 2, 8 and 2 rows: 71 cases. 97
# between them. Each ported one keeps its name, as a comment above the
# test, and what it expects. What changed to get there:
#
#   - The origin's `new cdk.Stack()` is `stack` here, `Template.fromStack` is
#     `template`; the logical ID is the ids above the resource joined, never
#     hashed (D-004, D-029): HostedZoneDB99F866 is HostedZoneResource, and a
#     record set built under the zone with id Basic is ZoneBasicResource.
#   - The records are the CDK's standalone classes, built with the zone as
#     their scope: `new route53.RecordSet(stack, 'Basic', { zone, ... })` is
#     `RubyCdk::Route53::RecordSet.new(zone, "Basic", ...)` (the brief of
#     this wave names addARecord-style methods on HostedZone; the CDK has
#     none - the records are their own constructs in record-set.ts, and the
#     source wins). The CDK's RecordTarget.fromValues and fromIpAddresses
#     are the values: list here; the alias side of RecordTarget is a row of
#     absence (record_set.rb's header).
#   - `Duration.seconds(N)` is the whole number of seconds N: this tool has
#     no Duration. The default ttl is the CDK's thirty minutes, 1800.
#   - The ARN assertions are one Fn::Sub over the pseudo parameters, where
#     the origin's is an Fn::Join over the same parts (the same five
#     strings and references, one shape here, as the SSM parameter ARN).
#   - The zone_name accessor answers the name as given, without the dot
#     (hosted-zone.ts:269); the dot the CDK adds sits on the Name property.
#   - "different region in vpc and hosted zone": the origin's
#     `ec2.Vpc.fromVpcAttributes` result is the { vpc_id:, region: } Hash
#     here - the shape an entry of vpcs: takes when the VPC's id and region
#     are given by hand, and the same pair the CDK's IVpc feeds the VPCs
#     property with.
#
# Not ported, with the reason:
#
#   Not ported because this tool does not have the feature, the option
#   being a row of architecture section 21 and not carried:
#   - Supports tags. This tool has no tag aspect and writes no
#     HostedZoneTags.
#   - with crossAccountZoneDelegationPrincipal, and the throws-if-name-
#     without-principal case beside it. The delegation role of
#     PublicHostedZone (hosted-zone.ts:482-507) is not carried; this tool
#     carries no PublicHostedZone and grants to identities only.
#   - fromHostedZoneId throws error when zoneName is referenced. The
#     import that cannot answer a name is not carried: attributes carry
#     the name, so from_hosted_zone_attributes is the import here.
#   - fromLookup throws error when domainName is undefined. The
#     hosted-zone lookup rides the context machinery (D-022) and is its
#     own later increment.
#   - grantDelegation, on L1s, on imported zones, on public imported
#     zones, on private imported zones, and supports grantDelegation (six).
#     The delegation grant carries the ForAllValues:StringEquals condition
#     of util.ts:131-157, and the Grant here carries actions and ARNs
#     only; the refusals that say so are pinned under test/unit/constructs.
#   - enabling works via method, enabling sets KSK name correctly,
#     attempting to enable DNSSEC twice fails. DNSSEC and the
#     KeySigningKey are not carried.
#   - acceleratedRecoveryEnabled=%p creates HostedZoneFeatures=%p (3, the
#     test.each rows). HostedZoneFeatures is a PublicHostedZone prop, and
#     neither is carried.
#   From record-set.test.ts, the same rule:
#   - the alias cases (A record with alias, with alias health check, with
#     imported alias, AAAA alias on zone root, and the ttl-ignored warning
#     beside them). Alias targets need an IAliasRecordTarget class per
#     target kind; the aws-route53-targets classes are not carried.
#   - A record with health check, A record with imported health check. No
#     HealthCheck construct here.
#   - DS record, Zone delegation record. The two classes are not carried.
#   - the five GeoLocation routing cases, with weight, with weight of 0,
#     with weight provided by CfnParameter, the invalid-weight test.each
#     (2), the invalid and unset setIdentifier refusals, the
#     simultaneous-routing test.each (8), with multiValueAnswer, the
#     multiValueAnswer-on-alias refusal, and the seven failover cases: the
#     routing policies and their validations (record-set.ts:406-443) are
#     not carried.
#   - the six Cross account zone delegation cases. The
#     CrossAccountZoneDelegationRecord is a Lambda custom resource; this
#     tool has no custom resources.
#   - the nine SVCB and HTTPS cases. The two classes are not carried.
#   - Delete existing record. deleteExisting is deprecated in the CDK and
#     writes a custom resource.
#   - recordSetRef exposes the %s record type (2, the test.each rows). The
#     recordSetRef interface arrives with the constructs that read it.
#
# Parity: 97 cases in the origin; 24 ported; 73 not ported; 24 tests.

require "json"
require "test_helper"
require "support/cdk_constructs"

class CdkConstructsRoute53HostedZoneTest < CdkConstructs::TestCase
  # Hosted Zone constructs the ARN
  def test_hosted_zone_constructs_the_arn
    zone = nil
    built = stack do
      zone = RubyCdk::Route53::HostedZone.new(self, "HostedZone", zone_name: "testZone")
    end

    assert_equal(
      {
        "Fn::Sub" => [
          "arn:${AWS::Partition}:route53:::hostedzone/${ZoneId}",
          { "ZoneId" => { "Ref" => "HostedZoneResource" } }
        ]
      },
      zone.zone_arn
    )
    template(built).has_resource_properties("AWS::Route53::HostedZone", {
      "Name" => "testZone."
    })
  end

  # different region in vpc and hosted zone
  def test_different_region_in_vpc_and_hosted_zone
    built = stack do
      RubyCdk::Route53::HostedZone.new(self, "HostedZone", zone_name: "SomeZone",
        vpcs: [ { vpc_id: "1234", region: "region-12345" } ])
    end

    template(built).has_resource_properties("AWS::Route53::HostedZone", {
      "VPCs" => [
        { "VPCId" => "1234", "VPCRegion" => "region-12345" }
      ]
    })
  end

  # can import private hosted zone with both id and name
  def test_can_import_hosted_zone_with_both_id_and_name
    imported = nil
    stack do
      imported = RubyCdk::Route53::HostedZone.from_hosted_zone_attributes(self, "PrivateZone",
        zone_id: "private-hosted-id", zone_name: "example.local")
    end

    assert_equal "private-hosted-id", imported.zone_id
    assert_equal "example.local", imported.zone_name
  end

  # provides access to both hostedZoneId and zoneName
  def test_provides_access_to_both_zone_id_and_zone_name
    imported = nil
    stack do
      imported = RubyCdk::Route53::HostedZone.from_hosted_zone_attributes(self, "PrivateZone",
        zone_id: "Z123456789", zone_name: "private.example.com")
    end

    assert_equal "Z123456789", imported.zone_id
    # Should not throw error when accessing zone_name (unlike the id-only import)
    assert_equal "private.example.com", imported.zone_name
  end

  # constructs correct ARN
  def test_the_import_constructs_correct_arn
    imported = nil
    stack do
      imported = RubyCdk::Route53::HostedZone.from_hosted_zone_attributes(self, "PrivateZone",
        zone_id: "Z123456789", zone_name: "private.example.com")
    end

    assert_equal(
      {
        "Fn::Sub" => [
          "arn:${AWS::Partition}:route53:::hostedzone/${ZoneId}",
          { "ZoneId" => "Z123456789" }
        ]
      },
      imported.zone_arn
    )
  end

  # Hosted Zone constructs without trailing dot by default
  def test_hosted_zone_constructs_without_trailing_dot_by_default
    built = stack do
      RubyCdk::Route53::HostedZone.new(self, "HostedZone", zone_name: "testZone")
    end

    template(built).has_resource_properties("AWS::Route53::HostedZone", {
      "Name" => "testZone."
    })
  end

  # Hosted Zone constructs with trailing dot when addTrailingDot is set to false
  def test_hosted_zone_constructs_with_trailing_dot_when_add_trailing_dot_is_set_to_false
    built = stack do
      RubyCdk::Route53::HostedZone.new(self, "HostedZone", zone_name: "testZone", add_trailing_dot: false)
    end

    template(built).has_resource_properties("AWS::Route53::HostedZone", {
      "Name" => "testZone"
    })
  end

  # Hosted Zone constructs without trailing dot by default with dot
  def test_hosted_zone_constructs_without_trailing_dot_by_default_with_dot
    built = stack do
      RubyCdk::Route53::HostedZone.new(self, "HostedZone", zone_name: "testZone.")
    end

    template(built).has_resource_properties("AWS::Route53::HostedZone", {
      "Name" => "testZone."
    })
  end

  # Hosted Zone constructs with trailing dot when addTrailingDot is set to
  # false by default with dot
  def test_hosted_zone_constructs_with_trailing_dot_when_add_trailing_dot_is_set_to_false_by_default_with_dot
    built = stack do
      RubyCdk::Route53::HostedZone.new(self, "HostedZone", zone_name: "testZone.", add_trailing_dot: false)
    end

    template(built).has_resource_properties("AWS::Route53::HostedZone", {
      "Name" => "testZone."
    })
  end

  # with default ttl
  def test_with_default_ttl
    built = zone_with_record do |zone|
      RubyCdk::Route53::RecordSet.new(zone, "Basic", record_type: :cname, record_name: "www", values: [ "zzz" ])
    end

    template(built).has_resource_properties("AWS::Route53::RecordSet", {
      "Name" => "www.myzone.",
      "Type" => "CNAME",
      "HostedZoneId" => { "Ref" => "HostedZoneResource" },
      "ResourceRecords" => [ "zzz" ],
      "TTL" => "1800"
    })
  end

  # with custom ttl
  def test_with_custom_ttl
    built = zone_with_record do |zone|
      RubyCdk::Route53::RecordSet.new(zone, "Basic", record_type: :cname, record_name: "aa", values: [ "bbb" ],
        ttl: 6077)
    end

    template(built).has_resource_properties("AWS::Route53::RecordSet", {
      "Name" => "aa.myzone.",
      "Type" => "CNAME",
      "HostedZoneId" => { "Ref" => "HostedZoneResource" },
      "ResourceRecords" => [ "bbb" ],
      "TTL" => "6077"
    })
  end

  # with ttl of 0
  def test_with_ttl_of_0
    built = zone_with_record do |zone|
      RubyCdk::Route53::RecordSet.new(zone, "Basic", record_type: :cname, record_name: "aa", values: [ "bbb" ],
        ttl: 0)
    end

    template(built).has_resource_properties("AWS::Route53::RecordSet", {
      "TTL" => "0"
    })
  end

  # defaults to zone root
  def test_defaults_to_zone_root
    built = zone_with_record do |zone|
      RubyCdk::Route53::RecordSet.new(zone, "Basic", record_type: :a, values: [ "1.2.3.4" ])
    end

    template(built).has_resource_properties("AWS::Route53::RecordSet", {
      "Name" => "myzone.",
      "Type" => "A",
      "HostedZoneId" => { "Ref" => "HostedZoneResource" },
      "ResourceRecords" => [ "1.2.3.4" ]
    })
  end

  # A record with ip addresses
  def test_a_record_with_ip_addresses
    built = zone_with_record do |zone|
      RubyCdk::Route53::ARecord.new(zone, "A", record_name: "www", values: [ "1.2.3.4", "5.6.7.8" ])
    end

    template(built).has_resource_properties("AWS::Route53::RecordSet", {
      "Name" => "www.myzone.",
      "Type" => "A",
      "HostedZoneId" => { "Ref" => "HostedZoneResource" },
      "ResourceRecords" => [ "1.2.3.4", "5.6.7.8" ],
      "TTL" => "1800"
    })
  end

  # AAAA record with ip addresses
  def test_aaaa_record_with_ip_addresses
    built = zone_with_record do |zone|
      address = "2001:0db8:85a3:0000:0000:8a2e:0370:7334"
      RubyCdk::Route53::AaaaRecord.new(zone, "AAAA", record_name: "www", values: [ address ])
    end

    template(built).has_resource_properties("AWS::Route53::RecordSet", {
      "Name" => "www.myzone.",
      "Type" => "AAAA",
      "HostedZoneId" => { "Ref" => "HostedZoneResource" },
      "ResourceRecords" => [ "2001:0db8:85a3:0000:0000:8a2e:0370:7334" ],
      "TTL" => "1800"
    })
  end

  # CNAME record
  def test_cname_record
    built = zone_with_record do |zone|
      RubyCdk::Route53::CnameRecord.new(zone, "CNAME", record_name: "www", domain_name: "hello")
    end

    template(built).has_resource_properties("AWS::Route53::RecordSet", {
      "Name" => "www.myzone.",
      "Type" => "CNAME",
      "HostedZoneId" => { "Ref" => "HostedZoneResource" },
      "ResourceRecords" => [ "hello" ],
      "TTL" => "1800"
    })
  end

  # TXT record
  def test_txt_record
    built = zone_with_record do |zone|
      RubyCdk::Route53::TxtRecord.new(zone, "TXT", record_name: "www",
        values: [ "should be enclosed with double quotes" ])
    end

    template(built).has_resource_properties("AWS::Route53::RecordSet", {
      "Name" => "www.myzone.",
      "Type" => "TXT",
      "HostedZoneId" => { "Ref" => "HostedZoneResource" },
      "ResourceRecords" => [ '"should be enclosed with double quotes"' ],
      "TTL" => "1800"
    })
  end

  # TXT record with value longer than 255 chars
  def test_txt_record_with_value_longer_than_255_chars
    built = zone_with_record do |zone|
      RubyCdk::Route53::TxtRecord.new(zone, "TXT", record_name: "www", values: [ "hello" * 52 ])
    end

    quoted_chunks = "#{JSON.generate("hello" * 51)}#{JSON.generate("hello")}"
    template(built).has_resource_properties("AWS::Route53::RecordSet", {
      "Name" => "www.myzone.",
      "Type" => "TXT",
      "HostedZoneId" => { "Ref" => "HostedZoneResource" },
      "ResourceRecords" => [ quoted_chunks ],
      "TTL" => "1800"
    })
  end

  # SRV record
  def test_srv_record
    built = zone_with_record do |zone|
      RubyCdk::Route53::SrvRecord.new(zone, "SRV", record_name: "www",
        values: [ { priority: 10, weight: 5, port: 8080, host_name: "aws.com" } ])
    end

    template(built).has_resource_properties("AWS::Route53::RecordSet", {
      "Name" => "www.myzone.",
      "Type" => "SRV",
      "HostedZoneId" => { "Ref" => "HostedZoneResource" },
      "ResourceRecords" => [ "10 5 8080 aws.com" ],
      "TTL" => "1800"
    })
  end

  # CAA record
  def test_caa_record
    built = zone_with_record do |zone|
      RubyCdk::Route53::CaaRecord.new(zone, "CAA", record_name: "www",
        values: [ { flag: 0, tag: :issue, value: "ssl.com" } ])
    end

    template(built).has_resource_properties("AWS::Route53::RecordSet", {
      "Name" => "www.myzone.",
      "Type" => "CAA",
      "HostedZoneId" => { "Ref" => "HostedZoneResource" },
      "ResourceRecords" => [ '0 issue "ssl.com"' ],
      "TTL" => "1800"
    })
  end

  # CAA Amazon record
  def test_caa_amazon_record
    built = zone_with_record do |zone|
      RubyCdk::Route53::CaaAmazonRecord.new(zone, "CAAAmazon")
    end

    template(built).has_resource_properties("AWS::Route53::RecordSet", {
      "Name" => "myzone.",
      "Type" => "CAA",
      "HostedZoneId" => { "Ref" => "HostedZoneResource" },
      "ResourceRecords" => [ '0 issue "amazon.com"' ],
      "TTL" => "1800"
    })
  end

  # CAA Amazon record with record name
  def test_caa_amazon_record_with_record_name
    built = zone_with_record do |zone|
      RubyCdk::Route53::CaaAmazonRecord.new(zone, "CAAAmazon", record_name: "www")
    end

    template(built).has_resource_properties("AWS::Route53::RecordSet", {
      "Name" => "www.myzone.",
      "Type" => "CAA",
      "HostedZoneId" => { "Ref" => "HostedZoneResource" },
      "ResourceRecords" => [ '0 issue "amazon.com"' ],
      "TTL" => "1800"
    })
  end

  # MX record
  def test_mx_record
    built = zone_with_record do |zone|
      RubyCdk::Route53::MxRecord.new(zone, "MX", record_name: "mail",
        values: [ { priority: 10, host_name: "workmail.aws" } ])
    end

    template(built).has_resource_properties("AWS::Route53::RecordSet", {
      "Name" => "mail.myzone.",
      "Type" => "MX",
      "HostedZoneId" => { "Ref" => "HostedZoneResource" },
      "ResourceRecords" => [ "10 workmail.aws" ],
      "TTL" => "1800"
    })
  end

  # NS record
  def test_ns_record
    built = zone_with_record do |zone|
      RubyCdk::Route53::NsRecord.new(zone, "NS", record_name: "www",
        values: [ "ns-1.awsdns.co.uk.", "ns-2.awsdns.com." ])
    end

    template(built).has_resource_properties("AWS::Route53::RecordSet", {
      "Name" => "www.myzone.",
      "Type" => "NS",
      "HostedZoneId" => { "Ref" => "HostedZoneResource" },
      "ResourceRecords" => [ "ns-1.awsdns.co.uk.", "ns-2.awsdns.com." ],
      "TTL" => "1800"
    })
  end

  private

  # The origin's zone and its record in one stack; the block builds the
  # record against the zone, as the origin's given HostedZone does.
  def zone_with_record
    built = stack do
      zone = RubyCdk::Route53::HostedZone.new(self, "HostedZone", zone_name: "myzone")
      yield zone
    end

    built
  end
end

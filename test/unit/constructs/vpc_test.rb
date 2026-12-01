# frozen_string_literal: true

require "test_helper"
require "ruby_cdk/constructs"
require "ruby_cdk/test"
require "support/core_helpers"

# This tool's own tests of the Vpc, what no CDK case reaches here
# (docs/07-testing.md section 10): the option checks before any template
# exists, the construct used twice in one stack, the accessors, and the
# CIDR carving the defaults stand on.
class ConstructsVpcTest < CoreHelpers::TestCase
  AZS = RubyCdk::EC2::Vpc::AZ_DUMMY_NAMES

  def test_a_vpc_used_twice_composes_two_whole_vpcs
    app = build_app(env: TEST_ENV)
    stack = RubyCdk::Stack.new(app, "stack") do
      RubyCdk::EC2::Vpc.new(self, "Vpc", max_azs: 1)
      RubyCdk::EC2::Vpc.new(self, "Vpc2", max_azs: 1)
    end
    template = RubyCdk::Test.template(stack)

    template.resource_count_is("AWS::EC2::VPC", 2)
    template.resource_count_is("AWS::EC2::Subnet", 4)
    template.resource_count_is("AWS::EC2::NatGateway", 2)
    assert_equal "AWS::EC2::VPC", template.get("Resources.VpcResource.Type").as_string
    assert_equal "AWS::EC2::VPC", template.get("Resources.Vpc2Resource.Type").as_string
    assert_equal "AWS::EC2::Subnet", template.get("Resources.VpcPublicSubnet1Subnet.Type").as_string
    assert_equal "AWS::EC2::Subnet", template.get("Resources.Vpc2PrivateSubnet1Subnet.Type").as_string
  end

  def test_the_accessors_answer_refs_and_lists
    vpc = nil
    build_stack do
      vpc = RubyCdk::EC2::Vpc.new(self, "Net")
    end

    assert_equal({ "Ref" => "NetResource" }, vpc.vpc_id)
    assert_equal AZS, vpc.azs
    assert_equal AZS.length, vpc.public_subnet_ids.length
    assert_equal AZS.length, vpc.private_subnet_ids.length
    assert_empty vpc.isolated_subnet_ids
    assert_equal({ "Ref" => "NetIGW" }, vpc.internet_gateway_id)
    assert_equal({ "Ref" => "NetPublicSubnet1Subnet" }, vpc.public_subnet_ids.first)
    assert_equal({ "Ref" => "NetPrivateSubnet3Subnet" }, vpc.private_subnet_ids.last)
    assert_equal true, vpc.dns_support_enabled
    assert_equal true, vpc.dns_hostnames_enabled
  end

  def test_an_isolated_vpc_has_no_internet_gateway_id
    vpc = nil
    build_stack do
      vpc = RubyCdk::EC2::Vpc.new(self, "Net", subnet_configuration: [
        { name: "rds", subnet_type: :private_isolated }
      ])
    end

    assert_nil vpc.internet_gateway_id
    assert_equal AZS.length, vpc.isolated_subnet_ids.length
    assert_empty vpc.public_subnet_ids
    assert_empty vpc.private_subnet_ids
  end

  def test_negative_max_azs_and_nat_gateways_are_refused
    assert_raises(RubyCdk::UsageError) do
      build_stack { RubyCdk::EC2::Vpc.new(self, "Net", max_azs: -1) }
    end
    error = assert_raises(RubyCdk::UsageError) do
      build_stack { RubyCdk::EC2::Vpc.new(self, "Net", nat_gateways: -1) }
    end

    assert_equal "App/blog/Net: nat_gateways takes a whole number of gateways, got -1", error.message
  end

  def test_zone_and_gateway_counts_take_whole_numbers
    error = assert_raises(RubyCdk::UsageError) do
      build_stack { RubyCdk::EC2::Vpc.new(self, "Net", max_azs: "2") }
    end
    assert_equal "App/blog/Net: max_azs takes a whole number of zones, got \"2\"", error.message

    error = assert_raises(RubyCdk::UsageError) do
      build_stack { RubyCdk::EC2::Vpc.new(self, "Net", nat_gateways: 1.5) }
    end
    assert_equal "App/blog/Net: nat_gateways takes a whole number of gateways, got 1.5", error.message
  end

  def test_availability_zones_takes_zone_names
    error = assert_raises(RubyCdk::UsageError) do
      build_stack { RubyCdk::EC2::Vpc.new(self, "Net", availability_zones: [ "eu-west-1a", 2 ]) }
    end
    assert_equal "App/blog/Net: availability_zones takes non-empty String zone names, " \
      "got [\"eu-west-1a\", 2]", error.message
  end

  def test_subnet_configuration_entries_are_checked
    error = assert_raises(RubyCdk::UsageError) do
      build_stack do
        RubyCdk::EC2::Vpc.new(self, "Net", subnet_configuration: [ { subnet_type: :public } ])
      end
    end
    assert_equal "App/blog/Net: each subnet_configuration entry takes a name String, got nil", error.message

    error = assert_raises(RubyCdk::UsageError) do
      build_stack do
        RubyCdk::EC2::Vpc.new(self, "Net", subnet_configuration: [ { name: "a", subnet_type: :egress } ])
      end
    end
    assert_equal "App/blog/Net: each subnet_configuration entry takes a subnet_type of public, " \
      "private_with_egress, private_isolated, private, private_with_nat, isolated, got :egress", error.message

    error = assert_raises(RubyCdk::UsageError) do
      build_stack do
        RubyCdk::EC2::Vpc.new(self, "Net", subnet_configuration: [ { name: "a", subnet_type: :public, cidr_mask: 29 } ])
      end
    end
    assert_equal "App/blog/Net: \"a\": x.x.x.x/29 is not a valid VPC CIDR range. VPCs must be between /16 and /28 " \
      "and the minimum subnet size is /28.", error.message

    error = assert_raises(RubyCdk::UsageError) do
      build_stack do
        RubyCdk::EC2::Vpc.new(self, "Net", subnet_configuration: [ { name: "a", subnet_type: :public, reserved: "yes" } ])
      end
    end
    assert_equal "App/blog/Net: the reserved of \"a\" takes true or false, got \"yes\"", error.message

    error = assert_raises(RubyCdk::UsageError) do
      build_stack do
        RubyCdk::EC2::Vpc.new(self, "Net", subnet_configuration: "Public")
      end
    end
    assert_equal "App/blog/Net: subnet_configuration takes a non-empty Array of Hashes, got \"Public\"", error.message
  end

  def test_default_instance_tenancy_takes_the_two_names
    built = build_stack { RubyCdk::EC2::Vpc.new(self, "Net", default_instance_tenancy: "dedicated") }
    RubyCdk::Test.template(built).has_resource_properties("AWS::EC2::VPC", { "InstanceTenancy" => "dedicated" })

    error = assert_raises(RubyCdk::UsageError) do
      build_stack { RubyCdk::EC2::Vpc.new(self, "Net", default_instance_tenancy: :host) }
    end
    assert_equal "App/blog/Net: default_instance_tenancy takes :default or :dedicated, got :host", error.message
  end

  def test_restrict_default_security_group_true_is_refused_and_false_changes_nothing
    error = assert_raises(RubyCdk::UsageError) do
      build_stack { RubyCdk::EC2::Vpc.new(self, "Net", restrict_default_security_group: true) }
    end
    assert_match(/restrict_default_security_group takes false; true writes the CDK's Custom::VpcRestrictDefaultSG /,
      error.message)

    built = build_stack { RubyCdk::EC2::Vpc.new(self, "Net", restrict_default_security_group: false) }
    RubyCdk::Test.template(built).resource_count_is("AWS::EC2::SecurityGroup", 0)
  end

  def test_the_cidr_must_be_a_concrete_string
    error = assert_raises(RubyCdk::UsageError) do
      build_stack { RubyCdk::EC2::Vpc.new(self, "Net", cidr: 42) }
    end
    assert_equal "App/blog/Net: 'cidr' property must be a concrete CIDR string, got 42 " \
      "(we need to parse it for automatic subdivision)", error.message

    error = assert_raises(RubyCdk::UsageError) do
      build_stack { RubyCdk::EC2::Vpc.new(self, "Net", cidr: "10.0.0.0") }
    end
    # The refusal comes from the CIDR parsing, as the CDK's does from its
    # own: there is no netmask after the slash to carve with.
    assert_equal "10.0.0.0 is not a valid VPC CIDR range. VPCs must be between /16 and /28 " \
      "and the minimum subnet size is /28.", error.message
  end

  def test_subnets_that_do_not_fit_are_refused
    error = assert_raises(RubyCdk::UsageError) do
      build_stack { RubyCdk::EC2::Vpc.new(self, "Net", cidr: "10.0.0.0/28") }
    end

    # The default configuration's six subnets divide a /28's sixteen
    # addresses into twos, a /31, which is no subnet size.
    assert_equal "x.x.x.x/31 is not a valid VPC CIDR range. VPCs must be between /16 and /28 " \
      "and the minimum subnet size is /28.", error.message
  end

  def test_the_private_routes_prefer_the_gateway_of_their_own_zone
    built = build_stack do
      RubyCdk::EC2::Vpc.new(self, "Net", max_azs: 3, nat_gateways: 2)
    end
    template = RubyCdk::Test.template(built)

    # The first two private subnets route to the gateway of their own zone;
    # the third falls back to the first gateway, the PrefSet's round-robin.
    assert_equal({ "Ref" => "NetPublicSubnet1NATGateway" },
      template.get("Resources.NetPrivateSubnet1DefaultRoute.Properties.NatGatewayId").as_object)
    assert_equal({ "Ref" => "NetPublicSubnet2NATGateway" },
      template.get("Resources.NetPrivateSubnet2DefaultRoute.Properties.NatGatewayId").as_object)
    assert_equal({ "Ref" => "NetPublicSubnet1NATGateway" },
      template.get("Resources.NetPrivateSubnet3DefaultRoute.Properties.NatGatewayId").as_object)
  end

  def test_the_network_builder_carves_from_the_front
    builder = RubyCdk::EC2::NetworkBuilder.new("10.0.0.0/16")

    assert_equal "10.0.0.0/24", builder.add_subnet(24)
    assert_equal "10.0.1.0/24", builder.add_subnet(24)
    assert_equal [ "10.0.2.0/24", "10.0.3.0/24", "10.0.4.0/24" ], builder.add_subnets(24, 3)
    assert_equal 19, builder.mask_for_remaining_subnets(6)
    assert_nil builder.mask_for_remaining_subnets(0)
  end

  def test_the_builder_refuses_masks_that_do_not_fit
    builder = RubyCdk::EC2::NetworkBuilder.new("10.0.0.0/16")

    error = assert_raises(RubyCdk::UsageError) { builder.add_subnet(15) }
    assert_equal "x.x.x.x/15 is not a valid VPC CIDR range. VPCs must be between /16 and /28 " \
      "and the minimum subnet size is /28.", error.message

    error = assert_raises(RubyCdk::UsageError) { builder.add_subnets(16, 2) }
    assert_equal "2 of /16 exceeds remaining space of 10.0.0.0/16", error.message
  end

  def test_a_cidr_block_is_the_next_block_when_the_address_is_past_its_start
    # The CDK's constructor (network-util.ts:296-306): an address past the
    # block's start is rounded into the next block, which its own doc states
    # with 10.0.3.1/28 giving 10.0.3.16/28.
    assert_equal "10.0.3.16/28", RubyCdk::EC2::CidrBlock.new("10.0.3.1/28").cidr
    assert_equal "10.0.0.0/16", RubyCdk::EC2::CidrBlock.new("10.0.0.0/16").cidr
    assert_equal "10.0.255.255", RubyCdk::EC2::CidrBlock.new("10.0.0.0/16").max_ip

    error = assert_raises(RubyCdk::UsageError) { RubyCdk::EC2::CidrBlock.new("10.0.0.256/16") }
    assert_equal "10.0.0.256 is not valid", error.message

    mask_error = assert_raises(RubyCdk::UsageError) { RubyCdk::EC2::CidrBlock.new("10.0.0.0/abc") }
    assert_match(/netmask after the slash must be a number/, mask_error.message)
  end

  def test_vpc_accessors_and_option_validations
    vpc = nil
    build_stack do
      vpc = RubyCdk::EC2::Vpc.new(self, "Net", max_azs: 2)
    end

    assert_equal "NetResource", vpc.logical_id
    assert_equal({ "Fn::GetAtt" => [ "NetResource", "DefaultNetworkAcl" ] }, vpc.vpc_default_network_acl)
    assert_equal({ "Fn::GetAtt" => [ "NetResource", "DefaultSecurityGroup" ] }, vpc.vpc_default_security_group)

    assert_raises(RubyCdk::UsageError) do
      build_stack { RubyCdk::EC2::Vpc.new(self, "Net", dns_support: "yes") }
    end
    assert_raises(RubyCdk::UsageError) do
      build_stack { RubyCdk::EC2::Vpc.new(self, "Net", subnet_configuration: [ "not-a-hash" ]) }
    end
    assert_raises(RubyCdk::UsageError) do
      build_stack { RubyCdk::EC2::Vpc.new(self, "Net", nat_gateway_subnets: { name: "Public", subnet_type: :public }) }
    end
    assert_raises(RubyCdk::UsageError) do
      build_stack { RubyCdk::EC2::Vpc.new(self, "Net", nat_gateway_subnets: { name: "Private" }) }
    end
    assert_raises(RubyCdk::UsageError) do
      build_stack { RubyCdk::EC2::Vpc.new(self, "Net", nat_gateway_subnets: { subnet_type: :private }) }
    end
  end
end

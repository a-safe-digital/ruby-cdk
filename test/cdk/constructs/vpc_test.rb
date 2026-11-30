# frozen_string_literal: true

# Ported from the AWS CDK.
#
#   Origin:  packages/aws-cdk-lib/aws-ec2/test/vpc.test.ts, in aws/aws-cdk
#   Commit:  c070afb54b9e4dbddd52a85a21077fe970354985 (main, read on 2026-11-30)
#   Licence: Apache-2.0. The AWS CDK's test scenarios; this file's wording is this repository's.
#
# This file ports the defaults and the subnetting of the Vpc: the origin's
# first describe ("When creating a VPC") and its neighbours. The origin has
# 180 test declarations and seven test.each tables, of 2, 2, 3, 2, 6, 2 and
# 2 rows: 199 cases. Each ported one keeps its name, as a comment above the
# test, and what it expects. What changed to get there:
#
#   - The origin's `new Stack()` is `stack` here, `Template.fromStack` is
#     `template`; the logical ID is the ids above the resource joined, never
#     hashed (D-004, D-029): TheVPC92636AB0 is TheVPCResource,
#     TheVPCIGWFA25CC08 is TheVPCIGW, and a subnet's AWS::EC2::Subnet is
#     TheVPCPublicSubnet1Subnet under the subnet construct the CDK names
#     PublicSubnet1.
#   - The origin's stack has an env (getTestStack, account 123456789012,
#     region us-east-1); the zone names here are the three the CDK's
#     synthesis resolves to without a context cache - dummy1a, dummy1b,
#     dummy1c (core/lib/stack.ts:950) - which this tool has no provider to
#     fill (D-022). `ipAddresses: IpAddresses.cidr(...)` is `cidr:`.
#   - A subnet type is a Symbol (:public, :private_with_egress,
#     :private_isolated), a subnet configuration a Hash with the CDK's
#     SubnetConfiguration fields, and the NAT placement a Hash of name: or
#     subnet_type:, the CDK's natGatewaySubnets. The refusals quote the Ruby
#     option names where the origin's quote its props.
#
# Changed expectations, stated next to the test:
#
#   - "vpc.vpcArn returns a token to the VPC ID": the ARN is one Fn::Sub over
#     the pseudo parameters, where the origin's is an Fn::Join with the env's
#     literals.
#   - "verify the Default VPC name": the tag assertion is dropped; this tool
#     has no tag aspect and writes no Name tag.
#   - "with natGateway subnets defined": the origin asserts the
#     aws-cdk:subnet-name tags of the egress subnets; here the NAT gateways'
#     SubnetId references are asserted to be the egress subnets'.
#   - "natGateway = 0 defaults with ISOLATED subnet", "unspecified
#     natGateways constructs with PRIVATE subnet" and "natGateways = 0
#     allows RESERVED PRIVATE subnets": the origin asserts the
#     aws-cdk:subnet-type and aws-cdk:subnet-name tags; here the subnet lists
#     and the resources behind them are asserted instead.
#   - "warns when no availability zones are available without rejecting the
#     VPC": the annotation is not asserted; constructs here write none. The
#     resource counts are.
#
# Not ported, with the reason:
#
#   Not ported because this tool has no annotations, no tag aspect, no
#   context providers (D-022) or no custom resources, or because the option
#   they exercise is a section 21 row and not carried:
#   - does not warn for available zones %p (2), does not warn for an
#     intentionally subnetless VPC %p (2), and does not treat a tokenized AZ
#     list as an empty list. Annotations fromStack assertions, and a token,
#     which no option here takes.
#   - the Name tag is defaulted to path, verify the assigned VPC name passing
#     the "vpcName" prop, VPC propagated tags will be on subnet, IGW,
#     routetables, NATGW, Subnet Name will propagate to route tables and
#     NATGW, and Tags can be added after the Vpc is created. Tags.
#   - with createInternetGateway: false, the VPC should not have an IGW nor
#     NAT Gateways. The prop is not carried.
#   - with private subnets and custom networkAcl., by default uses default
#     ACL reference, if ACL is replaced new ACL reference is returned, and
#     with networkAclName, adds Name tag with the name. The NetworkAcl
#     constructs are not carried.
#   - with isolated and public subnet, should be able to use the internet
#     gateway to define routes, and Can add an IPv6 route, Can add an IPv4
#     route, tests router types. Subnet#addRoute is not carried.
#   - with availabilityZones set to zones different from stack. Sets stack
#     context; there are no context providers here (D-022).
#   - with a vpn gateway, with a vpn gateway and route propagation on
#     isolated subnets, with a vpn gateway and route propagation on private
#     and isolated subnets, route propagation defaults to isolated subnets
#     when there are no private subnets, route propagation defaults to public
#     subnets when there are no private/isolated subnets, fails when
#     specifying vpnConnections with vpnGateway set to false, and fails when
#     specifying vpnGatewayAsn with vpnGateway set to false. The VPN options
#     are not carried.
#   - Subnets have a defaultChild. There is no defaultChild here.
#   - Default NAT gateway provider, Default NAT gateway provider can be
#     instantiated directly with new, NAT gateway provider with EIP
#     allocations, NAT gateway provider with insufficient EIP allocations,
#     NAT gateway provider with token EIP allocations, NAT gateway provider
#     with maxDrainDuration, NAT gateway provider throws when
#     maxDrainDuration is less than 1 second / greater than 4000 seconds /
#     not a whole number of seconds / does not validate maxDrainDuration when
#     it is an unresolved token, PublicSubnet.addNatGateway forwards
#     maxDrainDuration to the NAT gateway, EIP passed with NAT gateway does
#     not create duplicate EIP, and warns and creates no NAT gateway when
#     natGateways is an unresolved token. The NatProvider classes, their
#     EIP allocation ids and durations, and tokens, are not carried.
#   - the regional NAT gateway describe (33 cases from "creates a single
#     regional NAT gateway" to "does not check Availability Zone coverage
#     when the subnet Availability Zones are unresolved tokens").
#     NatProvider.regionalGateway is not carried.
#   - the NAT instance describe (15 from "Can configure NAT instances instead
#     of NAT gateways" to the associatePublicIpAddress table). NatProvider
#     instanceV2 is not carried.
#   - can restrict access to the default security group, will not restrict
#     access to the default security group when feature flag is false, and
#     can disable restrict access to the default security group when feature
#     flag is true. The CDK writes a Lambda custom resource;
#     restrict_default_security_group: true is refused here.
#   - passes region correctly, passes subnet IPv4 CIDR blocks correctly,
#     throws on incorrect number of subnet names / route table ids / subnet
#     IPv4 CIDR blocks. ImportSubnetGroup, the imported-subnet surface
#     (D-022).
#   - the subnet selection describe (13 from "selecting default subnets
#     returns the private ones" to "select subnets with az restriction"),
#     Can select subnets by type and AZ, SubnetSelection filtered on az uses
#     default subnetType when no subnet type specified, and SubnetSelection
#     doesnt throw error when selecting imported subnets. selectSubnets and
#     SubnetSelection on the Vpc are not carried.
#   - fromVpcAttributes using unknown-length list tokens, fromVpcAttributes
#     using fixed-length list tokens, select explicitly defined subnets,
#     subnet created from subnetId, Referencing AZ throws error when subnet
#     created from subnetId, Referencing AZ throws error when subnet created
#     from attributes without az, and AZ have value when subnet created from
#     attributes with az. The imports are not carried (D-022).
#   - can filter by single IP address, can filter by multiple IP addresses,
#     can filter by Subnet Ids, can filter by Subnet Ids via selectSubnets,
#     can filter by Cidr Netmask, can filter by CIDR Range, and can filter by
#     CIDR Range if CIDR is associated with VPC. The SubnetFilter classes are
#     not carried.
#   - can reference an actual string list across stacks. The endpoint DNS
#     entries of a VPC endpoint; endpoints are not carried.
#   - dual-stack default, dual-stack IPv6 default route has DependsOn
#     VPCGatewayAttachment, the four EgressOnlyIGW cases, error should occur
#     if IPv6 properties are provided for a non-dual-stack VPC, and the
#     ipv6AssignAddressOnCreation table (3). IPv6 is not carried.
#   - subnet with a concrete cidrBlock renders CidrBlock and no IPAM
#     properties, subnet allocated from an IPAM pool renders Ipv4IpamPoolId
#     and Ipv4NetmaskLength instead of CidrBlock, subnet allocated from an
#     IPAM pool defined in the same stack references that pool, ipv4CidrBlock
#     of an IPAM-allocated subnet is the CidrBlock attribute of the subnet,
#     PublicSubnet and PrivateSubnet accept ipv4IpamAllocation, a token
#     netmaskLength is passed through without validation, fails when both
#     cidrBlock and ipv4IpamAllocation are specified, fails when neither
#     cidrBlock nor ipv4IpamAllocation is specified, and the two
#     netmaskLength bounds tables (2 + 2). The standalone Subnet construct
#     and IPAM are not carried.
#   - the reserved-azs table (6, "subnets should remain the same going from
#     %p to %p"). reservedAzs is not carried.
#
# Parity: 199 cases in the origin; 45 ported; 154 not ported; 45 tests.

require "test_helper"
require "support/cdk_constructs"

class CdkConstructsVpcTest < CdkConstructs::TestCase
  AZS = RubyCdk::EC2::Vpc::AZ_DUMMY_NAMES

  # vpc.vpcId returns a token to the VPC ID
  def test_vpc_vpc_id_returns_a_ref_to_the_vpc_id
    vpc = nil
    built = stack do
      vpc = RubyCdk::EC2::Vpc.new(self, "TheVPC")
    end

    assert_equal({ "Ref" => "TheVPCResource" }, vpc.vpc_id)
    template(built).has_resource_properties("AWS::EC2::VPC", {
      "CidrBlock" => "10.0.0.0/16"
    })
  end

  # vpc.vpcArn returns a token to the VPC ID
  def test_vpc_vpc_arn_is_a_sub_over_the_pseudo_parameters
    # Changed: one Fn::Sub over the pseudo parameters, not the env's literals
    # in an Fn::Join (see the header).
    vpc = nil
    stack do
      vpc = RubyCdk::EC2::Vpc.new(self, "TheVPC")
    end

    assert_equal(
      {
        "Fn::Sub" => [
          "arn:${AWS::Partition}:ec2:${AWS::Region}:${AWS::AccountId}:vpc/${VpcId}",
          { "VpcId" => { "Ref" => "TheVPCResource" } }
        ]
      },
      vpc.vpc_arn
    )
  end

  # it uses the correct network range
  def test_it_uses_the_correct_network_range
    built = stack { RubyCdk::EC2::Vpc.new(self, "TheVPC") }

    template(built).has_resource_properties("AWS::EC2::VPC", {
      "CidrBlock" => RubyCdk::EC2::Vpc::DEFAULT_CIDR_RANGE,
      "EnableDnsHostnames" => true,
      "EnableDnsSupport" => true,
      "InstanceTenancy" => "default"
    })
  end

  # with all of the properties set, it successfully sets the correct VPC properties
  def test_with_all_of_the_properties_set_it_sets_the_correct_vpc_properties
    built = stack do
      RubyCdk::EC2::Vpc.new(self, "TheVPC",
        cidr: "192.168.0.0/16",
        dns_hostnames: false,
        dns_support: false,
        default_instance_tenancy: :dedicated)
    end

    template(built).has_resource_properties("AWS::EC2::VPC", {
      "CidrBlock" => "192.168.0.0/16",
      "EnableDnsHostnames" => false,
      "EnableDnsSupport" => false,
      "InstanceTenancy" => "dedicated"
    })
  end

  # [dnsSupport=...,dnsHostnames=...]: the origin's three inputs.
  def test_dns_getters_correspond_to_the_cfn_properties
    [
      { dns_support: false, dns_hostnames: false },
      { dns_support: true, dns_hostnames: false },
      { dns_support: true, dns_hostnames: true }
    ].each do |input|
      vpc = nil
      built = stack do
        vpc = RubyCdk::EC2::Vpc.new(self, "TheVPC",
          cidr: "192.168.0.0/16",
          dns_hostnames: input[:dns_hostnames],
          dns_support: input[:dns_support],
          default_instance_tenancy: :dedicated)
      end

      template(built).has_resource_properties("AWS::EC2::VPC", {
        "CidrBlock" => "192.168.0.0/16",
        "EnableDnsHostnames" => input[:dns_hostnames],
        "EnableDnsSupport" => input[:dns_support],
        "InstanceTenancy" => "dedicated"
      })
      assert_equal input[:dns_support], vpc.dns_support_enabled
      assert_equal input[:dns_hostnames], vpc.dns_hostnames_enabled
    end
  end

  # contains the correct number of subnets
  def test_contains_the_correct_number_of_subnets
    vpc = nil
    built = stack do
      vpc = RubyCdk::EC2::Vpc.new(self, "TheVPC")
    end
    zones = AZS.length

    assert_equal zones, vpc.public_subnet_ids.length
    assert_equal zones, vpc.private_subnet_ids.length
    assert_equal({ "Ref" => "TheVPCResource" }, vpc.vpc_id)
  end

  # can refer to the internet gateway
  def test_can_refer_to_the_internet_gateway
    vpc = nil
    stack do
      vpc = RubyCdk::EC2::Vpc.new(self, "TheVPC")
    end

    assert_equal({ "Ref" => "TheVPCIGW" }, vpc.internet_gateway_id)
  end

  # vpc.vpcCidrBlock is the correct network range
  def test_vpc_cidr_block_is_the_correct_network_range
    vpc = nil
    stack do
      vpc = RubyCdk::EC2::Vpc.new(self, "TheVPC")
    end

    assert_equal({ "Fn::GetAtt" => [ "TheVPCResource", "CidrBlock" ] }, vpc.vpc_cidr_block)
  end

  # with only isolated subnets, the VPC should not contain an IGW or NAT Gateways
  def test_with_only_isolated_subnets_there_is_no_igw_or_nat_gateways
    built = stack do
      RubyCdk::EC2::Vpc.new(self, "TheVPC", subnet_configuration: [
        { subnet_type: :private_isolated, name: "Isolated" }
      ])
    end

    template(built).resource_count_is("AWS::EC2::InternetGateway", 0)
    template(built).resource_count_is("AWS::EC2::NatGateway", 0)
    template(built).has_resource_properties("AWS::EC2::Subnet", {
      "MapPublicIpOnLaunch" => false
    })
  end

  # with no private subnets, the VPC should have an IGW but no NAT Gateways
  def test_with_no_private_subnets_igw_but_no_nat_gateways
    built = stack do
      RubyCdk::EC2::Vpc.new(self, "TheVPC", subnet_configuration: [
        { subnet_type: :public, name: "Public" },
        { subnet_type: :private_isolated, name: "Isolated" }
      ])
    end

    template(built).resource_count_is("AWS::EC2::InternetGateway", 1)
    template(built).resource_count_is("AWS::EC2::NatGateway", 0)
  end

  # with no subnets defined, the VPC should have an IGW, and a NAT Gateway per AZ
  def test_with_no_subnets_defined_igw_and_a_nat_gateway_per_az
    built = stack { RubyCdk::EC2::Vpc.new(self, "TheVPC") }

    template(built).resource_count_is("AWS::EC2::InternetGateway", 1)
    template(built).resource_count_is("AWS::EC2::NatGateway", AZS.length)
  end

  # with only reserved subnets as public subnets, should not create the
  # internet gateway
  def test_with_only_reserved_public_subnets_no_internet_gateway
    built = stack do
      RubyCdk::EC2::Vpc.new(self, "TheVPC", subnet_configuration: [
        { subnet_type: :private_isolated, name: "isolated" },
        { subnet_type: :public, name: "public", reserved: true }
      ])
    end

    template(built).resource_count_is("AWS::EC2::InternetGateway", 0)
    template(built).resource_count_is("AWS::EC2::VPCGatewayAttachment", 0)
  end

  # with only reserved subnets as private subnets with egress, should not
  # create the internet gateway
  def test_with_only_reserved_private_egress_subnets_no_internet_gateway
    built = stack do
      RubyCdk::EC2::Vpc.new(self, "TheVPC", subnet_configuration: [
        { subnet_type: :private_isolated, name: "isolated" },
        { subnet_type: :private_with_egress, name: "egress", reserved: true }
      ])
    end

    template(built).resource_count_is("AWS::EC2::InternetGateway", 0)
    template(built).resource_count_is("AWS::EC2::VPCGatewayAttachment", 0)
  end

  # with no public subnets and natGateways > 0, should throw an error
  def test_with_no_public_subnets_and_nat_gateways_throws
    error = assert_raises(RubyCdk::UsageError) do
      stack do
        RubyCdk::EC2::Vpc.new(self, "TheVPC",
          subnet_configuration: [
            { subnet_type: :private_with_egress, name: "egress" }
          ],
          nat_gateways: 1)
      end
    end

    assert_equal "App/Stack/TheVPC: If you configure PRIVATE subnets in 'subnetConfiguration', you must also " \
      "configure PUBLIC subnets to put the NAT gateways into (got [{\"subnetType\":\"Private\",\"name\":\"egress\"}]).",
      error.message
  end

  # with only reserved subnets as public subnets and natGateways > 0, should
  # throw an error
  def test_with_only_reserved_public_subnets_and_nat_gateways_throws
    error = assert_raises(RubyCdk::UsageError) do
      stack do
        RubyCdk::EC2::Vpc.new(self, "TheVPC",
          subnet_configuration: [
            { subnet_type: :public, name: "public", reserved: true },
            { subnet_type: :private_with_egress, name: "egress" }
          ],
          nat_gateways: 1)
      end
    end

    assert_equal "App/Stack/TheVPC: If you configure PRIVATE subnets in 'subnetConfiguration', you must also " \
      "configure PUBLIC subnets to put the NAT gateways into (got " \
      "[{\"subnetType\":\"Public\",\"name\":\"public\",\"reserved\":true},{\"subnetType\":\"Private\",\"name\":\"egress\"}]).",
      error.message
  end

  # with subnets and reserved subnets defined, VPC subnet count should not
  # contain reserved subnets
  def test_reserved_subnets_are_not_created
    built = stack do
      RubyCdk::EC2::Vpc.new(self, "TheVPC",
        cidr: "10.0.0.0/16",
        subnet_configuration: [
          { cidr_mask: 24, subnet_type: :public, name: "Public" },
          { cidr_mask: 24, name: "reserved", subnet_type: :private_with_egress, reserved: true },
          { cidr_mask: 28, name: "rds", subnet_type: :private_isolated }
        ],
        max_azs: 3)
    end

    template(built).resource_count_is("AWS::EC2::Subnet", 6)
  end

  # with reserved subnets, any other subnets should not have cidrBlock from
  # within reserved space
  def test_reserved_space_is_not_used_by_other_subnets
    built = stack do
      RubyCdk::EC2::Vpc.new(self, "TheVPC",
        cidr: "10.0.0.0/16",
        subnet_configuration: [
          { cidr_mask: 24, name: "ingress", subnet_type: :public },
          { cidr_mask: 24, name: "reserved", subnet_type: :private_with_egress, reserved: true },
          { cidr_mask: 24, name: "rds", subnet_type: :private_with_egress }
        ],
        max_azs: 3)
    end

    view = template(built)
    3.times do |i|
      view.has_resource_properties("AWS::EC2::Subnet", { "CidrBlock" => "10.0.#{i}.0/24" })
    end
    3.upto(5) do |i|
      assert_empty view.find_resources("AWS::EC2::Subnet", { "CidrBlock" => "10.0.#{i}.0/24" })
    end
    6.upto(8) do |i|
      view.has_resource_properties("AWS::EC2::Subnet", { "CidrBlock" => "10.0.#{i}.0/24" })
    end
  end

  # with custom subnets, the VPC should have the right number of subnets, an
  # IGW, and a NAT Gateway per AZ
  def test_with_custom_subnets_the_right_counts_igw_and_nat_per_az
    built = stack do
      RubyCdk::EC2::Vpc.new(self, "TheVPC",
        cidr: "10.0.0.0/21",
        subnet_configuration: [
          { cidr_mask: 24, name: "ingress", subnet_type: :public },
          { cidr_mask: 24, name: "application", subnet_type: :private_with_egress },
          { cidr_mask: 28, name: "rds", subnet_type: :private_isolated }
        ],
        max_azs: 3)
    end

    template(built).resource_count_is("AWS::EC2::InternetGateway", 1)
    template(built).resource_count_is("AWS::EC2::NatGateway", AZS.length)
    template(built).resource_count_is("AWS::EC2::Subnet", 9)
    6.times do |i|
      template(built).has_resource_properties("AWS::EC2::Subnet", { "CidrBlock" => "10.0.#{i}.0/24" })
    end
    3.times do |i|
      template(built).has_resource_properties("AWS::EC2::Subnet", { "CidrBlock" => "10.0.6.#{i * 16}/28" })
    end
  end

  # with custom subnets and natGateways = 2 there should be only two NATGW
  def test_with_custom_subnets_and_nat_gateways_2_only_two_natgw
    built = stack do
      RubyCdk::EC2::Vpc.new(self, "TheVPC",
        cidr: "10.0.0.0/21",
        nat_gateways: 2,
        subnet_configuration: [
          { cidr_mask: 24, name: "ingress", subnet_type: :public },
          { cidr_mask: 24, name: "application", subnet_type: :private_with_egress },
          { cidr_mask: 28, name: "rds", subnet_type: :private_isolated }
        ],
        max_azs: 3)
    end

    template(built).resource_count_is("AWS::EC2::InternetGateway", 1)
    template(built).resource_count_is("AWS::EC2::NatGateway", 2)
    template(built).resource_count_is("AWS::EC2::Subnet", 9)
    6.times do |i|
      template(built).has_resource_properties("AWS::EC2::Subnet", { "CidrBlock" => "10.0.#{i}.0/24" })
    end
    3.times do |i|
      template(built).has_resource_properties("AWS::EC2::Subnet", { "CidrBlock" => "10.0.6.#{i * 16}/28" })
    end
  end

  # with enableDnsHostnames enabled but enableDnsSupport disabled, should
  # throw an Error
  def test_dns_hostnames_with_dns_support_disabled_throws
    error = assert_raises(RubyCdk::UsageError) do
      stack { RubyCdk::EC2::Vpc.new(self, "TheVPC", dns_hostnames: true, dns_support: false) }
    end

    assert_equal "App/Stack/TheVPC: To use DNS Hostnames, DNS Support must be enabled, " \
      "however, it was explicitly disabled.", error.message
  end

  # with public subnets MapPublicIpOnLaunch is true
  def test_public_subnets_map_public_ip_on_launch_is_true
    built = stack do
      RubyCdk::EC2::Vpc.new(self, "VPC",
        max_azs: 1,
        subnet_configuration: [
          { cidr_mask: 24, name: "ingress", subnet_type: :public }
        ])
    end

    template(built).resource_count_is("AWS::EC2::Subnet", 1)
    template(built).resource_count_is("AWS::EC2::NatGateway", 0)
    template(built).has_resource_properties("AWS::EC2::Subnet", {
      "MapPublicIpOnLaunch" => true
    })
  end

  # with public subnets MapPublicIpOnLaunch is true if parameter
  # mapPublicIpOnLaunch is true
  def test_map_public_ip_on_launch_is_true_when_given_true
    built = stack do
      RubyCdk::EC2::Vpc.new(self, "VPC",
        max_azs: 1,
        subnet_configuration: [
          { cidr_mask: 24, name: "ingress", subnet_type: :public, map_public_ip_on_launch: true }
        ])
    end

    template(built).resource_count_is("AWS::EC2::Subnet", 1)
    template(built).resource_count_is("AWS::EC2::NatGateway", 0)
    template(built).has_resource_properties("AWS::EC2::Subnet", {
      "MapPublicIpOnLaunch" => true
    })
  end

  # with public subnets MapPublicIpOnLaunch is false if parameter
  # mapPublicIpOnLaunch is false
  def test_map_public_ip_on_launch_is_false_when_given_false
    built = stack do
      RubyCdk::EC2::Vpc.new(self, "VPC",
        max_azs: 1,
        subnet_configuration: [
          { cidr_mask: 24, name: "ingress", subnet_type: :public, map_public_ip_on_launch: false }
        ])
    end

    template(built).resource_count_is("AWS::EC2::Subnet", 1)
    template(built).resource_count_is("AWS::EC2::NatGateway", 0)
    template(built).has_resource_properties("AWS::EC2::Subnet", {
      "MapPublicIpOnLaunch" => false
    })
  end

  # with private subnets throw exception if parameter mapPublicIpOnLaunch is
  # defined
  def test_private_subnets_refuse_map_public_ip_on_launch
    error = assert_raises(RubyCdk::UsageError) do
      stack do
        RubyCdk::EC2::Vpc.new(self, "VPC",
          max_azs: 1,
          subnet_configuration: [
            { name: "public", subnet_type: :public },
            { name: "private", subnet_type: :private_with_egress, map_public_ip_on_launch: true }
          ])
      end
    end

    assert_equal "App/Stack/VPC: Private subnet cannot include map_public_ip_on_launch parameter", error.message
  end

  # with isolated subnets throw exception if parameter mapPublicIpOnLaunch
  # is defined
  def test_isolated_subnets_refuse_map_public_ip_on_launch
    error = assert_raises(RubyCdk::UsageError) do
      stack do
        RubyCdk::EC2::Vpc.new(self, "VPC",
          max_azs: 1,
          subnet_configuration: [
            { name: "public", subnet_type: :public },
            { name: "private", subnet_type: :private_isolated, map_public_ip_on_launch: true }
          ])
      end
    end

    assert_equal "App/Stack/VPC: Isolated subnet cannot include map_public_ip_on_launch parameter", error.message
  end

  # verify the Default VPC name - the tag assertion is dropped; see the
  # header.
  def test_the_default_vpc_name
    built = stack do
      RubyCdk::EC2::Vpc.new(self, "VPC",
        max_azs: 1,
        subnet_configuration: [
          { name: "public", subnet_type: :public },
          { name: "private", subnet_type: :private_with_egress }
        ])
    end

    template(built).resource_count_is("AWS::EC2::Subnet", 2)
    template(built).has_resource("AWS::EC2::NatGateway", RubyCdk::Test.any_value)
    template(built).has_resource_properties("AWS::EC2::Subnet", {
      "MapPublicIpOnLaunch" => true
    })
  end

  # maxAZs defaults to 3 if unset
  def test_max_azs_defaults_to_3_if_unset
    built = stack { RubyCdk::EC2::Vpc.new(self, "VPC") }

    template(built).resource_count_is("AWS::EC2::Subnet", 6)
    template(built).resource_count_is("AWS::EC2::Route", 6)
    6.times do |i|
      template(built).has_resource_properties("AWS::EC2::Subnet", {
        "CidrBlock" => "10.0.#{i * 32}.0/19"
      })
    end
    template(built).has_resource_properties("AWS::EC2::Route", {
      "DestinationCidrBlock" => "0.0.0.0/0",
      "NatGatewayId" => RubyCdk::Test.any_value
    })
  end

  # with maxAZs set to 2
  def test_with_max_azs_set_to_2
    built = stack { RubyCdk::EC2::Vpc.new(self, "VPC", max_azs: 2) }

    template(built).resource_count_is("AWS::EC2::Subnet", 4)
    template(built).resource_count_is("AWS::EC2::Route", 4)
    4.times do |i|
      template(built).has_resource_properties("AWS::EC2::Subnet", {
        "CidrBlock" => "10.0.#{i * 64}.0/18"
      })
    end
    template(built).has_resource_properties("AWS::EC2::Route", {
      "DestinationCidrBlock" => "0.0.0.0/0",
      "NatGatewayId" => RubyCdk::Test.any_value
    })
  end

  # throws error when both availabilityZones and maxAzs are set
  def test_throws_when_both_availability_zones_and_max_azs_are_set
    error = assert_raises(RubyCdk::UsageError) do
      stack do
        RubyCdk::EC2::Vpc.new(self, "VPC",
          availability_zones: AZS,
          max_azs: 1)
      end
    end

    assert_equal "App/Stack/VPC: Vpc supports 'availability_zones' or 'max_azs', but not both.", error.message
  end

  # with availabilityZones set correctly
  def test_with_availability_zones_set_correctly
    built = stack do
      RubyCdk::EC2::Vpc.new(self, "VPC", availability_zones: [ AZS[1] ])
    end

    template(built).resource_count_is("AWS::EC2::Subnet", 2)
    template(built).has_resource_properties("AWS::EC2::Subnet", {
      "AvailabilityZone" => AZS[1]
    })
  end

  # does not throw with availability zones set without context in
  # non-agnostic stack
  def test_availability_zones_without_env_do_not_throw
    built = stack do
      RubyCdk::EC2::Vpc.new(self, "VPC", availability_zones: [ "us-east-1a" ])
    end

    template(built).resource_count_is("AWS::EC2::Subnet", 2)
  end

  # agnostic stack without context with defined vpc AZs
  def test_defined_vpc_azs_are_written
    built = stack do
      RubyCdk::EC2::Vpc.new(self, "VPC", availability_zones: [ "us-east-1a" ])
    end

    template(built).resource_count_is("AWS::EC2::Subnet", 2)
    template(built).has_resource_properties("AWS::EC2::Subnet", {
      "AvailabilityZone" => "us-east-1a"
    })
  end

  # with natGateway set to 1
  def test_with_nat_gateway_set_to_1
    built = stack { RubyCdk::EC2::Vpc.new(self, "VPC", nat_gateways: 1) }

    template(built).resource_count_is("AWS::EC2::Subnet", 6)
    template(built).resource_count_is("AWS::EC2::Route", 6)
    template(built).resource_count_is("AWS::EC2::NatGateway", 1)
    template(built).has_resource_properties("AWS::EC2::Route", {
      "DestinationCidrBlock" => "0.0.0.0/0",
      "NatGatewayId" => RubyCdk::Test.any_value
    })
  end

  # with natGateway subnets defined - the NAT gateways' SubnetId references
  # are asserted instead of the tags; see the header.
  def test_with_nat_gateway_subnets_defined
    vpc = nil
    built = stack do
      vpc = RubyCdk::EC2::Vpc.new(self, "VPC",
        subnet_configuration: [
          { cidr_mask: 24, name: "ingress", subnet_type: :public },
          { cidr_mask: 24, name: "egress", subnet_type: :public },
          { cidr_mask: 24, name: "private", subnet_type: :private_with_egress }
        ],
        nat_gateway_subnets: { name: "egress" })
    end

    view = template(built)
    view.resource_count_is("AWS::EC2::NatGateway", 3)
    # The public subnets sit grouped by configuration, zone by zone, so the
    # egress ones are the last Refs in the list.
    egress_refs = vpc.public_subnet_ids.last(AZS.length)
    view.find_resources("AWS::EC2::NatGateway").each_value do |nat_gateway|
      assert_includes egress_refs, nat_gateway.dig("Properties", "SubnetId")
    end
  end

  # natGateways = 0 throws if PRIVATE_WITH_NAT subnets configured
  def test_nat_gateways_0_throws_if_private_with_nat_subnets_configured
    error = assert_raises(RubyCdk::UsageError) do
      stack do
        RubyCdk::EC2::Vpc.new(self, "VPC",
          nat_gateways: 0,
          subnet_configuration: [
            { name: "public", subnet_type: :public },
            { name: "private", subnet_type: :private_with_nat }
          ])
      end
    end

    assert_equal "App/Stack/VPC: If you do not want NAT gateways (natGateways=0), make sure you don't configure " \
      "any PRIVATE(_WITH_NAT) subnets in 'subnetConfiguration' (make them PUBLIC or ISOLATED instead)", error.message
  end

  # natGateways = 0 succeeds if PRIVATE_WITH_EGRESS subnets configured
  def test_nat_gateways_0_succeeds_if_private_with_egress_subnets_configured
    built = stack do
      RubyCdk::EC2::Vpc.new(self, "VPC",
        nat_gateways: 0,
        subnet_configuration: [
          { name: "public", subnet_type: :public },
          { name: "private", subnet_type: :private_with_egress }
        ])
    end

    template(built).resource_count_is("AWS::EC2::InternetGateway", 1)
    template(built).resource_count_is("AWS::EC2::NatGateway", 0)
  end

  # natGateway = 0 defaults with ISOLATED subnet - the subnet lists are
  # asserted instead of the tags; see the header.
  def test_nat_gateway_0_defaults_with_isolated_subnet
    vpc = nil
    built = stack do
      vpc = RubyCdk::EC2::Vpc.new(self, "VPC", nat_gateways: 0)
    end

    assert_equal AZS.length, vpc.isolated_subnet_ids.length
    assert_empty vpc.private_subnet_ids
    template(built).resource_count_is("AWS::EC2::NatGateway", 0)
    template(built).has_resource_properties("AWS::EC2::Subnet", {
      "MapPublicIpOnLaunch" => false
    })
  end

  # unspecified natGateways constructs with PRIVATE subnet - the subnet lists
  # are asserted instead of the tags; see the header.
  def test_unspecified_nat_gateways_constructs_with_private_subnet
    vpc = nil
    built = stack do
      vpc = RubyCdk::EC2::Vpc.new(self, "VPC")
    end

    assert_equal AZS.length, vpc.private_subnet_ids.length
    assert_empty vpc.isolated_subnet_ids
    template(built).resource_count_is("AWS::EC2::NatGateway", AZS.length)
    template(built).has_resource_properties("AWS::EC2::Route", {
      "DestinationCidrBlock" => "0.0.0.0/0",
      "NatGatewayId" => RubyCdk::Test.any_value
    })
  end

  # natGateways = 0 allows RESERVED PRIVATE subnets - the resource counts are
  # asserted instead of the tags; see the header.
  def test_nat_gateways_0_allows_reserved_private_subnets
    built = stack do
      RubyCdk::EC2::Vpc.new(self, "VPC",
        cidr: "10.0.0.0/16",
        subnet_configuration: [
          { name: "ingress", subnet_type: :public },
          { name: "private", subnet_type: :private_with_egress, reserved: true }
        ],
        nat_gateways: 0)
    end

    template(built).resource_count_is("AWS::EC2::Subnet", AZS.length)
    template(built).resource_count_is("AWS::EC2::NatGateway", 0)
    template(built).has_resource_properties("AWS::EC2::Subnet", {
      "MapPublicIpOnLaunch" => true
    })
  end

  # with mis-matched nat and subnet configs it throws
  def test_with_mis_matched_nat_and_subnet_configs_it_throws
    error = assert_raises(RubyCdk::UsageError) do
      stack do
        RubyCdk::EC2::Vpc.new(self, "VPC",
          subnet_configuration: [
            { cidr_mask: 24, name: "ingress", subnet_type: :public },
            { cidr_mask: 24, name: "private", subnet_type: :private_with_egress }
          ],
          nat_gateway_subnets: { name: "notthere" })
      end
    end

    assert_equal "App/Stack/VPC: There are no subnet groups with name 'notthere' in this VPC. " \
      "Available names: ingress,private", error.message
  end

  # CIDR cannot be a Token
  def test_cidr_cannot_be_a_token
    error = assert_raises(RubyCdk::UsageError) do
      stack { RubyCdk::EC2::Vpc.new(self, "VPC", cidr: { "Ref" => "SomeParameter" }) }
    end

    assert_equal "App/Stack/VPC: 'cidr' property must be a concrete CIDR string, got a Token " \
      "(we need to parse it for automatic subdivision)", error.message
  end

  # warns when no availability zones are available without rejecting the VPC
  # - the annotation is not asserted; see the header.
  def test_no_availability_zones_does_not_reject_the_vpc
    built = stack do
      RubyCdk::EC2::Vpc.new(self, "Vpc", availability_zones: [], nat_gateways: 0)
    end

    template(built).resource_count_is("AWS::EC2::VPC", 1)
    template(built).resource_count_is("AWS::EC2::Subnet", 0)
  end

  # testDeprecated: SubnetType.PRIVATE_WITH_NAT is equivalent to
  # SubnetType.PRIVATE_WITH_EGRESS
  def test_private_with_nat_is_equivalent_to_private_with_egress
    deprecated = stack do
      RubyCdk::EC2::Vpc.new(self, "TheVPC", subnet_configuration: [
        { subnet_type: :private_with_nat, name: "subnet" },
        { subnet_type: :public, name: "public" }
      ])
    end
    replacement = stack do
      RubyCdk::EC2::Vpc.new(self, "TheVPC", subnet_configuration: [
        { subnet_type: :private_with_egress, name: "subnet" },
        { subnet_type: :public, name: "public" }
      ])
    end

    assert_equal template(deprecated).to_json, template(replacement).to_json
  end

  # testDeprecated: SubnetType.PRIVATE is equivalent to
  # SubnetType.PRIVATE_WITH_NAT
  def test_private_is_equivalent_to_private_with_nat
    deprecated = stack do
      RubyCdk::EC2::Vpc.new(self, "TheVPC", subnet_configuration: [
        { subnet_type: :private, name: "subnet" },
        { subnet_type: :public, name: "public" }
      ])
    end
    replacement = stack do
      RubyCdk::EC2::Vpc.new(self, "TheVPC", subnet_configuration: [
        { subnet_type: :private_with_nat, name: "subnet" },
        { subnet_type: :public, name: "public" }
      ])
    end

    assert_equal template(deprecated).to_json, template(replacement).to_json
  end

  # testDeprecated: SubnetType.ISOLATED is equivalent to
  # SubnetType.PRIVATE_ISOLATED
  def test_isolated_is_equivalent_to_private_isolated
    deprecated = stack do
      RubyCdk::EC2::Vpc.new(self, "TheVPC", subnet_configuration: [
        { subnet_type: :isolated, name: "subnet" }
      ])
    end
    replacement = stack do
      RubyCdk::EC2::Vpc.new(self, "TheVPC", subnet_configuration: [
        { subnet_type: :private_isolated, name: "subnet" }
      ])
    end

    assert_equal template(deprecated).to_json, template(replacement).to_json
  end
end

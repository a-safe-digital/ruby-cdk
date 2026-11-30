# frozen_string_literal: true

require "test_helper"
require "ruby_cdk/deploy/ec2_adapter"

# The EC2 client behind the lookups of D-022, on stub_responses, with stub
# credentials and an explicit region (D-024), as the other adapters are
# tested. Nothing here reaches AWS: every request is answered by a stub. The
# classification of the subnets and the sorting of the answer are what the
# cache holds, so they are pinned here; this is the tool's own feature, not a
# port of the CDK's, so the file has no CDK origin.
class Ec2AdapterTest < Minitest::Test
  S = RubyCdk::Deploy::Sdk
  ACCOUNT = "111122223333"
  STUB = Aws::Credentials.new("stub", "stub")
  REGION = "eu-west-1"

  def ec2
    @ec2 ||= S.ec2_client(region: REGION, credentials: STUB, stub_responses: true)
  end

  def stub_identity(account: ACCOUNT)
    ec2.sts.stub_responses(:get_caller_identity, { account: account, arn: "arn:aws:iam::#{account}:user/deployer", user_id: "AIDAEXAMPLE" })
  end

  def vpc_shape(id: "vpc-0abc1234", cidr: "10.0.0.0/16")
    { vpc_id: id, cidr_block: cidr, owner_id: ACCOUNT, state: "available", is_default: false }
  end

  def subnet_shape(id:, az:, cidr:)
    { subnet_id: id, availability_zone: az, cidr_block: cidr, vpc_id: "vpc-0abc1234", state: "available" }
  end

  def table_shape(id:, routes:, associations:)
    { route_table_id: id,
      routes: routes.map { |route| { destination_cidr_block: "0.0.0.0/0", **route } },
      associations: associations.map { |assoc| { subnet_id: assoc[:subnet_id], main: !!assoc[:main] } },
      vpc_id: "vpc-0abc1234" }
  end

  def stub_world(subnets:, tables:)
    ec2.raw.stub_responses(:describe_vpcs, { vpcs: [ vpc_shape ] })
    ec2.raw.stub_responses(:describe_subnets, { subnets: subnets })
    ec2.raw.stub_responses(:describe_route_tables, { route_tables: tables })
  end

  def sent(operation)
    ec2.raw.api_requests.reverse.find { |request| request[:operation_name] == operation }[:params]
  end

  # --- the account

  def test_the_account_is_asked_of_sts
    stub_identity

    assert_equal ACCOUNT, ec2.account
  end

  # --- one query, answered

  def test_the_answer_names_the_vpc_and_every_subnet_grouped_by_reachability
    stub_identity
    stub_world(
      subnets: [
        subnet_shape(id: "subnet-public-b", az: "eu-west-1b", cidr: "10.0.0.32/19"),
        subnet_shape(id: "subnet-public-a", az: "eu-west-1a", cidr: "10.0.0.0/19"),
        subnet_shape(id: "subnet-private-a", az: "eu-west-1a", cidr: "10.0.0.64/19"),
        subnet_shape(id: "subnet-isolated-a", az: "eu-west-1a", cidr: "10.0.0.128/19")
      ],
      tables: [
        table_shape(id: "rtb-public-a", routes: [ { gateway_id: "igw-1" } ], associations: [ { subnet_id: "subnet-public-a" } ]),
        table_shape(id: "rtb-public-b", routes: [ { gateway_id: "igw-2" } ], associations: [ { subnet_id: "subnet-public-b" } ]),
        table_shape(id: "rtb-private-a", routes: [ { gateway_id: "nat-1" } ], associations: [ { subnet_id: "subnet-private-a" } ]),
        # No explicit association: the main route table answers, and a table
        # without an internet or NAT route leaves the subnet isolated.
        table_shape(id: "rtb-main", routes: [ { destination_cidr_block: "10.0.0.0/16", gateway_id: "local" } ], associations: [ { main: true } ])
      ]
    )

    answer = ec2.lookup_vpc(vpc_id: "vpc-0abc1234")

    assert_equal({ "vpc_id" => "vpc-0abc1234", "cidr" => "10.0.0.0/16", "owner_account_id" => ACCOUNT, "region" => REGION }, answer.except("availability_zones", "subnet_groups"))
    assert_equal %w[eu-west-1a eu-west-1b], answer.fetch("availability_zones"), "the zones are sorted and without duplicates"
    groups = answer.fetch("subnet_groups")
    assert_equal [ "public", "private", "isolated" ], groups.map { |group| group.fetch("type") }
    assert_equal [ "Public", "Private", "Isolated" ], groups.map { |group| group.fetch("name") }
    assert_equal %w[subnet-public-a subnet-public-b], groups[0].fetch("subnets").map { |s| s.fetch("subnet_id") },
      "the subnets of a group are sorted by zone and id"
    assert_equal({ "availability_zone" => "eu-west-1a", "subnet_id" => "subnet-public-a", "route_table_id" => "rtb-public-a", "cidr" => "10.0.0.0/19" },
      groups[0].fetch("subnets").first)
    assert_equal "rtb-main", groups[2].fetch("subnets").first.fetch("route_table_id"),
      "the main route table answers for a subnet without its own association"
  end

  def test_a_route_table_with_no_default_route_leaves_its_subnet_isolated
    stub_identity
    stub_world(
      subnets: [ subnet_shape(id: "subnet-1", az: "eu-west-1a", cidr: "10.0.0.0/19") ],
      tables: [ table_shape(id: "rtb-1", routes: [], associations: [ { subnet_id: "subnet-1" } ]) ]
    )

    answer = ec2.lookup_vpc(vpc_id: "vpc-0abc1234")

    assert_equal [ { "name" => "Isolated", "type" => "isolated", "subnets" => [
      { "availability_zone" => "eu-west-1a", "subnet_id" => "subnet-1", "route_table_id" => "rtb-1", "cidr" => "10.0.0.0/19" }
    ] } ], answer.fetch("subnet_groups"), "an empty group is not written"
  end

  # --- the query that goes over the wire

  def test_the_vpc_id_and_the_tags_travel_as_ec2_filters_sorted
    stub_identity
    stub_world(subnets: [], tables: [])

    ec2.lookup_vpc(vpc_id: "vpc-0abc1234", tags: { "Name" => "main", "a:z" => "1" })

    assert_equal [
      { name: "vpc-id", values: [ "vpc-0abc1234" ] },
      { name: "tag:Name", values: [ "main" ] },
      { name: "tag:a:z", values: [ "1" ] }
    ], sent(:describe_vpcs).fetch(:filters), "AWS combines the tag filters with AND"
  end

  def test_a_second_page_is_asked_with_the_first_one_s_token
    stub_identity
    stub_world(subnets: [], tables: [])
    ec2.raw.stub_responses(:describe_subnets,
      { subnets: [ subnet_shape(id: "subnet-1", az: "eu-west-1a", cidr: "10.0.0.0/19") ], next_token: "more" },
      { subnets: [ subnet_shape(id: "subnet-2", az: "eu-west-1b", cidr: "10.0.0.32/19") ] })

    answer = ec2.lookup_vpc(vpc_id: "vpc-0abc1234")

    requests = ec2.raw.api_requests.select { |request| request[:operation_name] == :describe_subnets }
    assert_equal 2, requests.length, "every page was read"
    assert_equal({ name: "vpc-id", values: [ "vpc-0abc1234" ] }, requests.first[:params][:filters].first)
    assert_equal "more", requests.last[:params][:next_token]
    assert_equal %w[subnet-1 subnet-2], answer.fetch("subnet_groups").first.fetch("subnets").map { |s| s.fetch("subnet_id") }
  end

  # --- the refusals

  def test_a_query_nothing_matches_is_refused_with_what_would_disambiguate
    stub_identity
    ec2.raw.stub_responses(:describe_vpcs, { vpcs: [] })

    error = assert_raises(RubyCdk::PreconditionError) { ec2.lookup_vpc(vpc_id: "vpc-none") }

    assert_includes error.message, "No VPC matches this query in #{REGION}"
    assert_includes error.message, "vpc-id vpc-none"
    assert_includes error.message, "--profile"
  end

  def test_a_query_matching_several_vpcs_is_refused_naming_them
    stub_identity
    ec2.raw.stub_responses(:describe_vpcs, { vpcs: [ vpc_shape, vpc_shape(id: "vpc-second") ] })

    error = assert_raises(RubyCdk::PreconditionError) { ec2.lookup_vpc(tags: { "Name" => "shared" }) }

    assert_includes error.message, "matches 2 VPCs"
    assert_includes error.message, "vpc-0abc1234, vpc-second"
    assert_includes error.message, "tag Name=shared"
  end

  def test_an_aws_failure_is_translated_by_the_shared_error_shaping
    stub_identity
    ec2.raw.stub_responses(:describe_vpcs, Aws::EC2::Errors::UnauthorizedOperation.new(nil, "not authorized"))

    error = assert_raises(S::RequestFailed) { ec2.lookup_vpc(vpc_id: "vpc-0abc1234") }

    assert_equal "UnauthorizedOperation", error.code
  end
end

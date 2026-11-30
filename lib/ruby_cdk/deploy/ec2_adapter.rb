# frozen_string_literal: true

require "aws-sdk-ec2"
require_relative "../errors"
require_relative "sdk_adapters"

module RubyCdk
  module Deploy
    # The EC2 client behind the lookups of D-022, beside the CloudFormation
    # and object-store clients of the engine in the adapters component. Only
    # the lookup command loads this file (through the command line's client
    # seam), so `synth` never loads the AWS SDK and a deploy never loads the
    # EC2 gem.
    module Sdk
      # The lookup client of one region, built like every client: the region
      # is passed explicitly, the profile selects credentials.
      def self.ec2_client(region:, profile: nil, credentials: nil, stub_responses: false)
        Ec2Client.new(region: region, profile: profile, credentials: credentials, stub_responses: stub_responses)
      end

      # The VPC lookups. What a query reads is shaped here, so that the
      # construct that reads the cache and this client agree on one answer
      # (the shape is written out in EC2::Vpc.from_lookup, and the file is
      # the contract):
      #
      #   "vpc_id"             the VPC's id
      #   "cidr"               its primary IPv4 CIDR
      #   "owner_account_id"   the account that owns it
      #   "region"             where it lives
      #   "availability_zones" the zones of its subnets, without duplicates,
      #                        sorted
      #   "subnet_groups"      one per non-empty reachability type, in the
      #                        order public, private, isolated: the group's
      #                        name (the CDK's default subnet name), its
      #                        type, and its subnets sorted by zone and id,
      #                        each with its subnet_id, route_table_id, cidr
      #                        and availability_zone
      #
      # Every list is sorted here, so that the same VPC answers the same
      # bytes on two machines and the committed cache does not churn.
      class Ec2Client
        # The group names a looked-up VPC answers with, the CDK's default
        # subnet names in its type order (vpc.ts:1351-1376). Named here and
        # not read from the construct: the adapters do not depend on the
        # curated constructs, and the two lists are two halves of one file
        # contract (the cache), not one shared table.
        LOOKUP_TYPES = {
          "public" => "Public",
          "private" => "Private",
          "isolated" => "Isolated"
        }.freeze

        # The classification of a subnet by the destination of its default
        # route, as the CDK's lookup provider classifies it (aws-cdk-cli,
        # the VPC context provider): a route whose gateway is an internet
        # gateway is public, one whose gateway is a NAT gateway is private,
        # anything else is isolated.
        PUBLIC_TARGET = /\Aigw-/
        PRIVATE_TARGET = /\Anat-/

        attr_reader :raw

        def initialize(region:, profile: nil, credentials: nil, stub_responses: false)
          @profile = profile
          @credentials = credentials
          @stub_responses = stub_responses
          @raw = Aws::EC2::Client.new(**Sdk.options_for(region: region, profile: profile,
            credentials: credentials, stub_responses: stub_responses))
        end

        # The account the credentials are for, asked of STS with the same
        # region and profile as the client, as the CloudFormation client asks
        # it. The lookup command refuses a query whose env names another.
        def account
          Sdk.request { sts.get_caller_identity }.account
        end

        # The STS client, built on first use with the options the main
        # client was built with, so that a test stubs it the same way.
        def sts
          @sts ||= Aws::STS::Client.new(**Sdk.options_for(region: region, profile: @profile,
            credentials: @credentials, stub_responses: @stub_responses))
        end

        # The answer for one VPC query: the VPC named by vpc_id (when given),
        # which must carry every tag. With neither the query matches every
        # VPC of the region. One match answers; none or several refuse, in
        # words that name what would disambiguate.
        def lookup_vpc(vpc_id: nil, tags: {})
          filters = filters_of(vpc_id, tags)
          params = filters.empty? ? {} : { filters: filters }
          vpcs = each_page(:describe_vpcs, params).flat_map(&:vpcs)
          if vpcs.empty?
            raise PreconditionError, "No VPC matches this query in #{region}: #{describe_query(vpc_id, tags)}. " \
              "Nothing was cached. Check the query, and the profile and region it runs against " \
              "(--profile NAME, --region NAME), then run `ruby-cdk lookup` again."
          end
          if vpcs.length > 1
            raise PreconditionError, "The query matches #{vpcs.length} VPCs in #{region} " \
              "(#{vpcs.map(&:vpc_id).sort.join(", ")}), so no single answer can be cached: " \
              "#{describe_query(vpc_id, tags)}. Nothing was cached. Name the VPC with vpc_id:, or carry the " \
              "query further with tags:, then run `ruby-cdk lookup` again."
          end

          answer(vpcs.first)
        end

        private

        def region
          @raw.config.region
        end

        # The EC2 filters of one query: the id, then one tag: filter per tag,
        # which AWS combines with AND.
        def filters_of(vpc_id, tags)
          filters = []
          filters << { name: "vpc-id", values: [ vpc_id ] } if vpc_id
          tags.sort.each do |name, value|
            filters << { name: "tag:#{name}", values: [ value ] }
          end
          filters
        end

        def describe_query(vpc_id, tags)
          parts = []
          parts << "vpc-id #{vpc_id}" if vpc_id
          tags.sort.each { |name, value| parts << "tag #{name}=#{value}" }
          parts.empty? ? "no filter at all" : parts.join(", ")
        end

        # Every page of one call, yielded one response at a time. The pages
        # are collected first and handed to the caller's block explicitly: a
        # bare yield inside a loop's or each's block yields to that block,
        # not to the caller of each_page.
        def each_page(operation, params, &block)
          response = Sdk.request { @raw.send(operation, **params) }
          pages = [ response ]
          while response.next_token
            response = Sdk.request { @raw.send(operation, **params, next_token: response.next_token) }
            pages << response
          end
          pages.each(&block)
        end

        # The answer of one VPC: the VPC itself, every subnet of it, and
        # every route table of it, the subnets classified by their routes.
        def answer(vpc)
          id = vpc.vpc_id
          subnets = each_page(:describe_subnets, filters: [ { name: "vpc-id", values: [ id ] } ])
            .flat_map(&:subnets)
            .sort_by { |subnet| [ subnet.availability_zone, subnet.subnet_id ] }
          tables = each_page(:describe_route_tables, filters: [ { name: "vpc-id", values: [ id ] } ])
            .flat_map(&:route_tables)
          routes_of = tables_of(tables)

          {
            "vpc_id" => id,
            "cidr" => vpc.cidr_block,
            "owner_account_id" => vpc.owner_id,
            "region" => region,
            "availability_zones" => subnets.map(&:availability_zone).uniq.sort,
            "subnet_groups" => LOOKUP_TYPES.filter_map do |type, name|
              group = subnets.select { |subnet| group_type(subnet, routes_of) == type }
              next if group.empty?

              {
                "name" => name,
                "type" => type,
                "subnets" => group.map do |subnet|
                  # A subnet without an explicit association routes through
                  # the main table, and that is the table its answer names.
                  table = routes_of[subnet.subnet_id] || routes_of[:main]
                  {
                    "availability_zone" => subnet.availability_zone,
                    "subnet_id" => subnet.subnet_id,
                    "route_table_id" => table&.fetch(:table_id),
                    "cidr" => subnet.cidr_block
                  }
                end
              }
            end
          }
        end

        # Which route table answers for each subnet: its own association,
        # else the VPC's main one, as EC2 routes a subnet without an
        # explicit association through the main table.
        def tables_of(route_tables)
          tables = {}
          route_tables.each do |table|
            entry = { table_id: table.route_table_id, routes: table.routes }
            table.associations.each do |association|
              tables[association.subnet_id] = entry if association.subnet_id
            end
            tables[:main] = entry if table.associations.any?(&:main)
          end
          tables
        end

        # public, private or isolated, by the default routes of the subnet's
        # table (its own, else the main one).
        def group_type(subnet, tables)
          routes = (tables[subnet.subnet_id] || tables[:main] || {})[:routes] || []
          targets = routes.filter_map(&:gateway_id)
          return "public" if targets.any? { |target| target.match?(PUBLIC_TARGET) }
          return "private" if targets.any? { |target| target.match?(PRIVATE_TARGET) }

          "isolated"
        end
      end
    end
  end
end

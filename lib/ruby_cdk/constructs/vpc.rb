# frozen_string_literal: true

require "json"
require_relative "../errors"
require_relative "../fn"
require_relative "../core/context"
require_relative "vpc_network"

module RubyCdk
  module EC2
    # A VPC: the port of the CDK's Vpc (aws-ec2/lib/vpc.ts), read at commit
    # c070afb54b9e4dbddd52a85a21077fe970354985, Apache-2.0. This is the
    # defaults slice: the VPC itself, the Internet Gateway and its attachment,
    # the subnets across availability zones with their route tables and
    # routes, and the NAT gateways of the CDK's default behaviour.
    #
    #   RubyCdk::EC2::Vpc.new(stack, "Vpc")
    #   RubyCdk::EC2::Vpc.new(stack, "Vpc",
    #     max_azs: 2, subnet_configuration: [
    #       { name: "ingress", subnet_type: :public, cidr_mask: 24 },
    #       { name: "application", subnet_type: :private_with_egress, cidr_mask: 24 }
    #     ])
    #
    # The defaults are the CDK's (vpc.ts:1588-1829): the CIDR is
    # DEFAULT_CIDR_RANGE, 10.0.0.0/16 (vpc.ts:1344), DNS support and DNS
    # hostnames are on (vpc.ts:1630-1631) and the instance tenancy "default"
    # (vpc.ts:1632); the AWS::EC2::VPC is written with all four stated
    # (vpc.ts:1638-1645). The subnet configuration defaults to one public and
    # one private subnet per availability zone (vpc.ts:1351-1360), evenly
    # split across the CIDR (ip-addresses.ts:391-414: the subnets without a
    # cidrMask share what is left, which for the default is /19 each), and to
    # one public and one isolated subnet per zone when nat_gateways is 0
    # (vpc.ts:1363-1376). An Internet Gateway and its attachment are created
    # when any subnet can reach the internet (vpc.ts:1735-1750), each public
    # subnet takes a 0.0.0.0/0 route to the gateway, dependent on the
    # attachment (vpc.ts:2348-2359), and a NAT Gateway plus its EIP is built
    # in every public subnet - one per zone, unless nat_gateways: lowers the
    # count - with every private subnet routed to the gateway of its own zone
    # when there is one, and to the gateways in turn otherwise
    # (nat.ts:413-445, the PrefSet's round-robin at nat.ts:710-735). Each
    # subnet carries its own route table and its SubnetRouteTableAssociation
    # (vpc.ts:2325-2334). Reserved subnet configurations hold their CIDR
    # space but build nothing (vpc.ts:1977-1988).
    #
    # The availability zones are the ones given in availability_zones:, or
    # the first max_azs of the three names the CDK's synthesis resolves to
    # when its context cache is empty - "dummy1a", "dummy1b", "dummy1c"
    # (core/lib/stack.ts:937-950, availabilityZones' dummyValue). The created
    # path reads no context (D-022): pass availability_zones: with real zone
    # names to write them into the subnets, or take the lookups of
    # from_lookup below. max_azs defaults to 3 (vpc.ts:1665); both options
    # together are refused, as the CDK refuses them (vpc.ts:1600-1601). A
    # negative max_azs or nat_gateways is refused: the CDK's slice would read
    # it as a count from the end, which is the language's answer, not a rule.
    #
    # Where this tool differs from the CDK (architecture section 7 wins; the
    # rows are in section 21):
    #
    #   - restrict_default_security_group: false is accepted and changes
    #     nothing: this VPC is built without the restriction, which is what
    #     the option asks for. true is refused: the CDK writes a
    #     Lambda-backed Custom::VpcRestrictDefaultSG custom resource that
    #     revokes the default security group's rules at deploy time
    #     (vpc.ts:2039-2068), and this tool has no custom resources and ships
    #     no process. The CDK's feature flag defaults to on
    #     (cx-api/lib/features.ts:864-875, recommendedValue true), so a CDK
    #     Vpc carries that resource by default and a Vpc here does not.
    #   - The Name tag of the VPC and the Name and
    #     aws-cdk:subnet-name/aws-cdk:subnet-type tags of the subnets
    #     (vpc.ts:1653, 2034-2035) are not written: this tool has no tag
    #     aspect.
    #
    # Options carried: cidr:, max_azs:, availability_zones:, dns_support:,
    # dns_hostnames:, default_instance_tenancy:, subnet_configuration: (the
    # CDK's SubnetConfiguration: name, subnet_type, cidr_mask, reserved,
    # map_public_ip_on_launch - the deprecated subnet type names :private,
    # :private_with_nat and :isolated behave as their replacements, as the
    # CDK's aliases do), nat_gateways: and nat_gateway_subnets: (a placement
    # by group name, name:, or by type, subnet_type:, the CDK's
    # SubnetSelection; the default places the gateways in the public subnets,
    # vpc.ts:1687). The types are :public, :private_with_egress and
    # :private_isolated; a public subnet takes map_public_ip_on_launch,
    # defaulting to true (vpc.ts:1964-1968), and a private or isolated one
    # refuses it, as the CDK refuses it (vpc.ts:1970-1972) - unless the
    # configuration is reserved, which the CDK skips before the check runs
    # (vpc.ts:1981-1984).
    #
    # Not carried, each a row for section 21: VPC endpoints, flow logs, the
    # VPN gateway and connections, IPAM (ipAddresses: and the ipv4 fields),
    # the IPv6 protocol and its fields, reserved_azs:,
    # create_internet_gateway:, vpc_name: (the Name tag behind it), the NAT
    # providers beyond the gateway one (natGatewayProvider: instances,
    # regional gateways and given EIP allocation ids), the standalone
    # PublicSubnet/PrivateSubnet constructs, addRoute/addNatGateway on
    # subnets, the lookup options beyond vpc_id: and tags: (vpcName,
    # isDefault, ownerAccountId, region, returnVpnGateways,
    # subnetGroupNameTag), and fromVpcAttributes: an import whose values are
    # given by hand is written as the literals they already are.
    #
    #   Net = RubyCdk::EC2::Vpc.from_lookup(stack, "Net", vpc_id: "vpc-0abc1234")
    #
    # from_lookup is the CDK's fromLookup (vpc.ts:1410-1452) as decision
    # D-022 shapes it: the answer is read from the context cache
    # cdk.context.json beside the app file, which `ruby-cdk lookup` writes
    # and synth only reads. A looked-up VPC synthesizes no resources (the
    # CDK's LookedUpVpc, vpc.ts:2745-2820): the VPC, its subnets and their
    # route tables already exist, and creating them again would not be an
    # import. What the construct answers are the literals the cache holds -
    # the vpc id, its CIDR, the zone names, the subnet ids grouped by
    # reachability type - so a consumer of the VPC synthesizes the same
    # resources it would with a created one, with no Fn::GetAtt and no
    # Fn::ImportValue anywhere. On a cache miss from_lookup raises the error
    # that names `ruby-cdk lookup`; it never calls AWS. The query needs the
    # stack's concrete env, as the CDK needs a concrete account and region
    # for a context lookup (context-provider.ts:167-172): the cache key
    # carries them, and an answer is never read for the wrong environment.
    class Vpc < Construct
      # The default CIDR range (vpc.ts:1344).
      DEFAULT_CIDR_RANGE = "10.0.0.0/16"

      # The default availability-zone count (vpc.ts:1665), and the three
      # zone names the CDK's synthesis resolves to without context
      # (core/lib/stack.ts:950, availabilityZones' dummyValue).
      DEFAULT_MAX_AZS = 3
      AZ_DUMMY_NAMES = %w[ dummy1a dummy1b dummy1c ].freeze

      # The default subnet configuration, and the one nat_gateways: 0 picks
      # (vpc.ts:1351-1376). The names are the CDK's defaultSubnetName
      # (util.ts:19-30), and they name the subnet groups a NAT placement
      # selects by.
      DEFAULT_SUBNETS = [
        { name: "Public", subnet_type: :public },
        { name: "Private", subnet_type: :private_with_egress }
      ].freeze
      DEFAULT_SUBNETS_NO_NAT = [
        { name: "Public", subnet_type: :public },
        { name: "Isolated", subnet_type: :private_isolated }
      ].freeze

      # The CDK's SubnetType (vpc.ts:252-348): the name each value carries,
      # and the value each deprecated alias stands for. The name is what the
      # refusals quote.
      SUBNET_TYPE_NAMES = {
        public: "Public",
        private_with_egress: "Private",
        private_isolated: "Isolated",
        private: "Private",
        private_with_nat: "Private",
        isolated: "Isolated"
      }.freeze

      # The types that route through a NAT gateway and the ones that do not,
      # as determineNatGatewayCount counts them (vpc.ts:2960-2963).
      PRIVATE_TYPES = %i[private_with_egress private private_with_nat].freeze
      PUBLIC_TYPES = %i[public].freeze
      ISOLATED_TYPES = %i[private_isolated isolated].freeze

      # The instance tenancies (vpc.ts:1632, the DefaultInstanceTenancy
      # values).
      INSTANCE_TENANCIES = %w[default dedicated].freeze

      # The destination of the default routes (vpc.ts:2351, 2452).
      DEFAULT_ROUTE_CIDR = "0.0.0.0/0"

      # The provider name in the context cache (the CDK's VPC_PROVIDER,
      # cxschema.ContextProvider.VPC_PROVIDER). The key of one answer is
      # "vpc:account=...:region=...:..." (Core::Context.key).
      PROVIDER = "vpc"

      attr_reader :azs, :dns_support_enabled, :dns_hostnames_enabled

      def initialize(scope, id, cidr: nil, max_azs: nil, availability_zones: nil, nat_gateways: nil,
        nat_gateway_subnets: nil, subnet_configuration: nil, default_instance_tenancy: nil,
        restrict_default_security_group: nil, dns_support: nil, dns_hostnames: nil)
        super(scope, id)
        if dns_hostnames == true && dns_support == false
          raise UsageError, "#{path}: To use DNS Hostnames, DNS Support must be enabled, " \
            "however, it was explicitly disabled."
        end
        if availability_zones && max_azs
          raise UsageError, "#{path}: Vpc supports 'availability_zones' or 'max_azs', but not both."
        end

        @cidr = cidr || DEFAULT_CIDR_RANGE
        raise_cidr_concrete unless @cidr.is_a?(String)
        @dns_hostnames_enabled = dns_hostnames.nil? ? true : flag(dns_hostnames, "dns_hostnames")
        @dns_support_enabled = dns_support.nil? ? true : flag(dns_support, "dns_support")
        @tenancy = tenancy(default_instance_tenancy)
        @azs = resolve_azs(availability_zones, max_azs)
        restrict(restrict_default_security_group)

        # The VPC itself (vpc.ts:1638-1645).
        @resource = resource("Resource", "AWS::EC2::VPC",
          CidrBlock: @cidr,
          EnableDnsHostnames: @dns_hostnames_enabled,
          EnableDnsSupport: @dns_support_enabled,
          InstanceTenancy: @tenancy)

        @configs = subnet_configuration(subnet_configuration, nat_gateways)
        @nat_count = nat_gateway_count(nat_gateways)
        @public_subnets = []
        @private_subnets = []
        @isolated_subnets = []

        create_subnets
        return unless outbound?

        # The gateway and its attachment (vpc.ts:1740-1750). The CDK's
        # createInternetGateway: false turns these off; the option is a
        # section 21 row, not carried.
        @igw = resource("IGW", "AWS::EC2::InternetGateway")
        @attachment = resource("VPCGW", "AWS::EC2::VPCGatewayAttachment",
          InternetGatewayId: Fn.ref(@igw),
          VpcId: Fn.ref(@resource))
        @public_subnets.each { |subnet| default_internet_route(subnet) }
        create_nat_gateways(nat_gateway_subnets)
      end

      # The logical ID of the AWS::EC2::VPC under this construct, so that the
      # VPC can sit in another resource's depends_on:.
      def logical_id
        @resource.logical_id
      end

      # The ID of the VPC: the Ref of the resource (vpc.ts:1677).
      def vpc_id
        Fn.ref(@resource)
      end

      # The VPC's ARN, over the pseudo parameters, as the CDK's Arn.format of
      # the Ref (vpc.ts:1678-1682) renders in a stack without a concrete env.
      def vpc_arn
        Fn.sub("arn:${AWS::Partition}:ec2:${AWS::Region}:${AWS::AccountId}:vpc/${VpcId}",
          "VpcId" => vpc_id)
      end

      # The VPC's IPv4 CIDR: the Fn::GetAtt of the resource (vpc.ts:1649).
      def vpc_cidr_block
        Fn.get_att(@resource, "CidrBlock")
      end

      # The ID of the default network ACL (vpc.ts:1647) and of the default
      # security group (vpc.ts:1650), the two attributes the constructs that
      # reference a VPC read.
      def vpc_default_network_acl
        Fn.get_att(@resource, "DefaultNetworkAcl")
      end

      def vpc_default_security_group
        Fn.get_att(@resource, "DefaultSecurityGroup")
      end

      # The ID of the Internet Gateway, or nil when no subnet reaches the
      # internet and none was built (vpc.ts:1517-1520).
      def internet_gateway_id
        @igw && Fn.ref(@igw)
      end

      # The subnet IDs, each the Ref of its AWS::EC2::Subnet, in zone order:
      # the CDK's publicSubnets, privateSubnets and isolatedSubnets
      # (vpc.ts:1499-1509).
      def public_subnet_ids
        @public_subnets.map { |subnet| Fn.ref(subnet[:resource]) }
      end

      def private_subnet_ids
        @private_subnets.map { |subnet| Fn.ref(subnet[:resource]) }
      end

      def isolated_subnet_ids
        @isolated_subnets.map { |subnet| Fn.ref(subnet[:resource]) }
      end

      # Imports an existing VPC whose answer the context cache beside the
      # app file already holds. The query is vpc_id: (a concrete id, or nil)
      # plus tags: (which the VPC must all carry); with neither, the account
      # and region must hold exactly one VPC. All arguments must be
      # concrete: the CDK refuses tokens here
      # ("All arguments to Vpc.fromLookup() must be concrete (no Tokens)",
      # vpc.ts:1414-1416), and this tool has no tokens to write anyway. The
      # stack needs a concrete env: the answer is cached per account and
      # region, so a lookup without one could not name its cache entry - the
      # CDK's refusal at context-provider.ts:167-172. A miss raises the
      # error that names `ruby-cdk lookup`; this path never calls AWS.
      def self.from_lookup(scope, id, vpc_id: nil, tags: nil)
        LookedUp.import(scope, id, vpc_id: vpc_id, tags: tags)
      end

      private

      def flag(value, what)
        return value if value == true || value == false

        raise UsageError, "#{path}: #{what} takes true or false, got #{value.inspect}"
      end

      # vpc.ts:1605-1607: the subdivision parses the CIDR, so it has to be
      # concrete.
      def raise_cidr_concrete
        what = @cidr.is_a?(Hash) ? "a Token" : @cidr.inspect
        raise UsageError, "#{path}: 'cidr' property must be a concrete CIDR string, got #{what} " \
          "(we need to parse it for automatic subdivision)"
      end

      def tenancy(value)
        return "default" if value.nil?

        name = value.is_a?(Symbol) ? value.name : value
        return name if name.is_a?(String) && INSTANCE_TENANCIES.include?(name)

        raise UsageError, "#{path}: default_instance_tenancy takes :default or :dedicated, got #{value.inspect}"
      end

      # The availability zones: the ones given, or the first max_azs of the
      # dummy trio (vpc.ts:1655-1667; the context's dummyValue at
      # core/lib/stack.ts:950).
      def resolve_azs(zones, max_azs)
        return given_zones(zones) if zones

        AZ_DUMMY_NAMES.first(zone_count(max_azs))
      end

      def given_zones(zones)
        unless zones.is_a?(Array) && zones.all? { |zone| zone.is_a?(String) && !zone.empty? }
          raise UsageError, "#{path}: availability_zones takes non-empty String zone names, got #{zones.inspect}"
        end

        zones
      end

      def zone_count(max_azs)
        return DEFAULT_MAX_AZS if max_azs.nil?
        return max_azs if max_azs.is_a?(Integer) && max_azs >= 0

        raise UsageError, "#{path}: max_azs takes a whole number of zones, got #{max_azs.inspect}"
      end

      # The option as the CDK's flag reads it: false is the behaviour this
      # tool already has; true needs the Lambda custom resource this tool
      # cannot build.
      def restrict(value)
        return nil if value.nil?
        return false if value == false

        raise UsageError, "#{path}: restrict_default_security_group takes false; true writes the CDK's " \
          "Custom::VpcRestrictDefaultSG custom resource (vpc.ts:2039-2068), and this tool has no custom resources. " \
          "Revoke the default security group's rules outside this construct"
      end

      # The configurations as they travel: one Hash per entry, in the CDK's
      # field order, with only what was given. The default is the CDK's
      # DEFAULT_SUBNETS, or DEFAULT_SUBNETS_NO_NAT for nat_gateways: 0
      # (vpc.ts:1684-1685).
      def subnet_configuration(configuration, nat_gateways)
        entries = configuration || (nat_gateways == 0 ? DEFAULT_SUBNETS_NO_NAT : DEFAULT_SUBNETS)
        unless entries.is_a?(Array) && !entries.empty?
          raise UsageError, "#{path}: subnet_configuration takes a non-empty Array of Hashes, got #{entries.inspect}"
        end

        entries.map { |entry| valid_config(entry) }
      end

      def valid_config(entry)
        unless entry.is_a?(Hash)
          raise UsageError, "#{path}: each subnet_configuration entry is a Hash, got #{entry.inspect}"
        end

        type = valid_type(entry)
        name = entry[:name]
        unless name.is_a?(String) && !name.empty?
          raise UsageError, "#{path}: each subnet_configuration entry takes a name String, got #{name.inspect}"
        end
        mask = entry[:cidr_mask]
        if mask && !(mask.is_a?(Integer) && mask >= 16 && mask <= 28)
          raise UsageError, "#{path}: #{name.inspect}: x.x.x.x/#{mask}#{CidrBlock::INVALID_RANGE_SUFFIX}"
        end
        reserved = flag_or_nil(entry[:reserved], "reserved", name)
        on_launch = flag_or_nil(entry[:map_public_ip_on_launch], "map_public_ip_on_launch", name)
        unless type == :public || on_launch.nil? || reserved == true
          raise UsageError, "#{path}: #{SUBNET_TYPE_NAMES.fetch(type)} subnet cannot include " \
            "map_public_ip_on_launch parameter"
        end

        # The fields of the CDK's SubnetConfiguration, in its order, so that
        # the refusal that quotes a configuration as JSON quotes it as the
        # CDK does (vpc.ts:2972).
        config = { subnet_type: type, name: name }
        config[:cidr_mask] = mask if mask
        config[:reserved] = reserved unless reserved.nil?
        config[:map_public_ip_on_launch] = on_launch unless on_launch.nil?
        config
      end

      def flag_or_nil(value, what, name)
        return nil if value.nil?
        return value if value == true || value == false

        raise UsageError, "#{path}: the #{what} of #{name.inspect} takes true or false, got #{value.inspect}"
      end

      def valid_type(entry)
        type = entry[:subnet_type]
        return type if type.is_a?(Symbol) && SUBNET_TYPE_NAMES.key?(type)

        raise UsageError, "#{path}: each subnet_configuration entry takes a subnet_type of " \
          "#{SUBNET_TYPE_NAMES.keys.uniq.join(", ")}, got #{type.inspect}"
      end

      # The port of determineNatGatewayCount (vpc.ts:2946-2976): the count
      # given, at most one per zone; without one, one per zone when a private
      # subnet is configured and none otherwise. Zero gateways over a private
      # subnet that is not a PRIVATE_WITH_EGRESS one is refused, as is a
      # gateway count over a configuration with no public subnet - both in
      # the CDK's words (vpc.ts:2967-2973).
      def nat_gateway_count(requested)
        if requested && !(requested.is_a?(Integer) && requested >= 0)
          raise UsageError, "#{path}: nat_gateways takes a whole number of gateways, got #{requested.inspect}"
        end

        has_private = @configs.any? { |config| PRIVATE_TYPES.include?(config[:subnet_type]) && !config[:reserved] }
        has_egress = @configs.any? { |config| config[:subnet_type] == :private_with_egress }
        has_public = @configs.any? { |config| PUBLIC_TYPES.include?(config[:subnet_type]) && !config[:reserved] }
        count = requested || (has_private ? @azs.length : 0)

        if count.zero? && has_private && !has_egress
          raise UsageError, "#{path}: If you do not want NAT gateways (natGateways=0), make sure you don't configure " \
            "any PRIVATE(_WITH_NAT) subnets in 'subnetConfiguration' (make them PUBLIC or ISOLATED instead)"
        end
        if count.positive? && !has_public
          raise UsageError, "#{path}: If you configure PRIVATE subnets in 'subnetConfiguration', you must also " \
            "configure PUBLIC subnets to put the NAT gateways into (got #{JSON.generate(configs_as_json)})."
        end

        [ count, @azs.length ].min
      end

      # The configurations as the CDK's JSON.stringify of the props objects
      # writes them (vpc.ts:2972): the fields given, the CDK's names.
      def configs_as_json
        @configs.map do |config|
          json = { "subnetType" => SUBNET_TYPE_NAMES.fetch(config[:subnet_type]), "name" => config[:name] }
          json["cidrMask"] = config[:cidr_mask] if config[:cidr_mask]
          json["reserved"] = config[:reserved] unless config[:reserved].nil?
          json
        end
      end

      # Any subnet that can reach the internet, directly or through a NAT
      # gateway, needs the gateway and its attachment (vpc.ts:1736-1740): an
      # isolated or reserved configuration does not count.
      def outbound?
        @configs.any? do |config|
          !ISOLATED_TYPES.include?(config[:subnet_type]) && !config[:reserved]
        end
      end

      # createSubnets (vpc.ts:1890-1901): one subnet construct per
      # configuration per zone, the id the CDK's subnetId builds
      # (util.ts:44-46, "NameSubnetN"), and its CIDR from the allocation
      # (ip-addresses.ts:391-414). Reserved configurations consume their
      # CIDR and build nothing (vpc.ts:1977-1988).
      def create_subnets
        requested = @configs.flat_map { |config| @azs.each_index.map { |index| [ config, index ] } }
        cidrs = allocate(requested.length, requested.map { |config, _| config[:cidr_mask] })

        requested.each_with_index do |(config, index), i|
          next if config[:reserved]

          parent = Construct.new(self, subnet_id(config[:name], index))
          subnet = build_subnet(parent, config, cidrs[i], @azs[index])
          case config[:subnet_type]
          when :public then @public_subnets << subnet
          when *PRIVATE_TYPES then @private_subnets << subnet
          else @isolated_subnets << subnet
          end
        end
      end

      # The CDK's Cidr allocation (ip-addresses.ts:391-414): the
      # configurations with a cidrMask carve theirs first, in order, then the
      # rest share the remaining space evenly.
      def allocate(count, masks)
        builder = NetworkBuilder.new(@cidr)
        cidrs = Array.new(count)
        without = []
        masks.each_with_index do |mask, index|
          if mask
            cidrs[index] = builder.add_subnet(mask)
          else
            without << index
          end
        end
        remaining_mask = builder.mask_for_remaining_subnets(without.length)
        without.each { |index| cidrs[index] = builder.add_subnet(remaining_mask) }
        cidrs
      end

      # subnetId (util.ts:44-46): "NameSubnetN", N from one.
      def subnet_id(name, index)
        "#{name}Subnet#{index + 1}"
      end

      # The resources of one subnet (vpc.ts:2299-2334): the
      # AWS::EC2::Subnet, its route table, and the association between them.
      def build_subnet(parent, config, cidr, az)
        subnet_resource = parent.resource("Subnet", "AWS::EC2::Subnet",
          VpcId: Fn.ref(@resource),
          CidrBlock: cidr,
          AvailabilityZone: az,
          MapPublicIpOnLaunch: map_public_ip_on_launch(config))
        table = parent.resource("RouteTable", "AWS::EC2::RouteTable", VpcId: Fn.ref(@resource))
        assoc = parent.resource("RouteTableAssociation", "AWS::EC2::SubnetRouteTableAssociation",
          SubnetId: Fn.ref(subnet_resource),
          RouteTableId: Fn.ref(table))
        { config:, resource: subnet_resource, table:, assoc:, parent:, az: }
      end

      # calculateMapPublicIpOnLaunch (vpc.ts:1964-1975): true in a public
      # subnet unless the configuration says otherwise, false in any other.
      def map_public_ip_on_launch(config)
        if config[:subnet_type] == :public
          config.fetch(:map_public_ip_on_launch, true)
        else
          false
        end
      end

      # The public subnet's route to the gateway, with the dependency on the
      # attachment the CDK adds (vpc.ts:2348-2359).
      def default_internet_route(subnet)
        route = subnet[:parent].resource("DefaultRoute", "AWS::EC2::Route",
          RouteTableId: Fn.ref(subnet[:table]),
          DestinationCidrBlock: DEFAULT_ROUTE_CIDR,
          GatewayId: Fn.ref(@igw),
          depends_on: [ @attachment ])
        subnet[:route] = route
      end

      # The NAT gateways (vpc.ts:1860-1884, nat.ts:413-435): the placement
      # selects the subnets, the first @nat_count of them each take an EIP
      # and a NAT Gateway that depends on its subnet's association and route
      # (vpc.ts:2642-2653), and every private subnet takes a 0.0.0.0/0 route
      # to the gateway of its own zone, or to the gateways in turn
      # (nat.ts:437-445, PrefSet.pick's round-robin at nat.ts:722-729). With
      # no gateway there is no route: the CDK's configureNat runs only for a
      # positive count (vpc.ts:1764-1767).
      def create_nat_gateways(placement)
        return if @nat_count.zero?

        nat_subnets = placement_subnets(placement).first(@nat_count)
        gateways = []
        nat_subnets.each do |subnet|
          eip = subnet[:parent].resource("EIP", "AWS::EC2::EIP", Domain: "vpc")
          gateway = subnet[:parent].resource("NATGateway", "AWS::EC2::NatGateway",
            SubnetId: Fn.ref(subnet[:resource]),
            AllocationId: Fn.get_att(eip, "AllocationId"),
            depends_on: [ subnet[:assoc], subnet[:route] ])
          gateways << { az: subnet[:az], resource: gateway }
        end

        next_pick = 0
        @private_subnets.each do |subnet|
          gateway, used_fallback = pick_gateway(gateways, subnet[:az], next_pick)
          next_pick += 1 if used_fallback
          subnet[:parent].resource("DefaultRoute", "AWS::EC2::Route",
            RouteTableId: Fn.ref(subnet[:table]),
            DestinationCidrBlock: DEFAULT_ROUTE_CIDR,
            NatGatewayId: Fn.ref(gateway))
        end
      end

      # PrefSet.pick (nat.ts:722-729): the gateway of the zone when there is
      # one; otherwise the gateways in turn, and only a fallback pick
      # advances the rotation.
      def pick_gateway(gateways, az, fallback_index)
        own = gateways.find { |gateway| gateway[:az] == az }
        return [ own[:resource], false ] if own

        [ gateways[fallback_index % gateways.length][:resource], true ]
      end

      # The placement (vpc.ts:1687, selectSubnetObjects at vpc.ts:663-692):
      # by group name or by type, over all the VPC's subnets, the public type
      # the default. A name with no group is the CDK's refusal, in its words
      # (vpc.ts:694-705); a selected group that is not public is refused, as
      # createNatGateways refuses it (vpc.ts:1871-1876).
      def placement_subnets(placement)
        placement ||= { subnet_type: :public }
        unless placement.is_a?(Hash) && (placement.keys - %i[name subnet_type]).empty? &&
            (placement.key?(:name) ^ placement.key?(:subnet_type))
          raise UsageError, "#{path}: nat_gateway_subnets takes name: or subnet_type:, got #{placement.inspect}"
        end

        if placement[:name]
          named = (@public_subnets + @private_subnets + @isolated_subnets)
            .select { |subnet| group_of(subnet) == placement[:name] }
          if named.empty?
            names = (@public_subnets + @private_subnets + @isolated_subnets)
              .map { |subnet| group_of(subnet) }.uniq
            raise UsageError, "#{path}: There are no subnet groups with name '#{placement[:name]}' in this VPC. " \
              "Available names: #{names.join(",")}"
          end
          unless named.all? { |subnet| PUBLIC_TYPES.include?(subnet[:config][:subnet_type]) }
            raise UsageError, "#{path}: nat_gateway_subnets #{placement.inspect} contains non public subnet"
          end

          named
        else
          type = placement.fetch(:subnet_type, :public)
          unless PUBLIC_TYPES.include?(type)
            raise UsageError, "#{path}: nat_gateway_subnets takes the subnet_type :public, got #{type.inspect}"
          end

          @public_subnets
        end
      end

      # subnetGroupNameFromConstructId (util.ts:37-39): the configuration
      # name behind the subnet's construct id.
      def group_of(subnet)
        subnet[:config][:name]
      end
    end

    # The looked-up VPC (the CDK's LookedUpVpc, vpc.ts:2745-2820, reached
    # through Vpc.from_lookup): a tree node that synthesizes no resources.
    # The VPC, its subnets and their route tables already exist, and creating
    # them again would not be an import; what the construct answers are the
    # literals the cache holds, so a consumer synthesizes the same resources
    # it would with a created Vpc, with no Fn::GetAtt and no Fn::ImportValue
    # anywhere. The attributes the created Vpc reads off its own resources -
    # the logical ID, the default network ACL and security group - are
    # refused here: nothing of this stack carries them, and the CDK's lookup
    # answer does not name them either. The internet gateway id is nil, as
    # the CDK's LookedUpVpc leaves it unset, and the two dns flags are nil:
    # the answer does not say.
    class Vpc
      class LookedUp < Construct
        # The reachability types of the answer, and the group name each one
        # answers to, the CDK's default subnet names. The adapter writes
        # them (Deploy::Sdk::Ec2Client); they are named here and not read
        # from there, because the constructs do not depend on the adapters.
        LOOKUP_TYPES = {
          "public" => "Public",
          "private" => "Private",
          "isolated" => "Isolated"
        }.freeze

        # The nearest Stack carries the env the query is cached under.
        def self.import(scope, id, vpc_id: nil, tags: nil)
          stack = lookup_stack(scope, id)
          unless stack.env
            raise UsageError, "#{stack.path}: Cannot retrieve value from context provider " \
              "#{PROVIDER} since account/region are not specified at the stack level. " \
              "Configure \"env\" with an account and region when you define your stack."
          end
          query = Context::Query.new(provider: PROVIDER, account: stack.env.account, region: stack.env.region,
            args: lookup_args(id, scope, vpc_id, tags))
          cache = stack.app.context_file
          unless cache
            raise UsageError, "#{stack.path}: the App has no context cache to read: an App built from an app " \
              "file reads #{Context::FILE_NAME} from the file's directory. Run the command from the app's " \
              "directory, or build the App with App.build!."
          end

          where = "the Vpc #{id.inspect} of the stack #{stack.stack_name.inspect}"
          answer = validate_answer(Context.answer(cache, query, where: where), cache, query)
          new(scope, id, answer)
        end

        # Every attribute answers the literal of the answer.
        def initialize(scope, id, answer)
          super(scope, id)
          @answer = answer
          @azs = answer.fetch("availability_zones")
          @public_subnets = subnets_of("public")
          @private_subnets = subnets_of("private")
          @isolated_subnets = subnets_of("isolated")
        end

        # The zones of the VPC's subnets, as the answer holds them: sorted,
        # without duplicates, as the lookup provider writes them.
        attr_reader :azs

        def vpc_id
          @answer.fetch("vpc_id")
        end

        # Over the pseudo parameters, as the created Vpc answers it: the id
        # is literal, and the environment CloudFormation resolves is the one
        # the cache entry was written for.
        def vpc_arn
          Fn.sub("arn:${AWS::Partition}:ec2:${AWS::Region}:${AWS::AccountId}:vpc/${VpcId}",
            "VpcId" => vpc_id)
        end

        def vpc_cidr_block
          @answer.fetch("cidr")
        end

        # nil: the answer names the subnets' routes, not the gateway, as the
        # CDK's LookedUpVpc leaves the attribute unset.
        def internet_gateway_id
          nil
        end

        # nil both: the answer does not say. Reading them takes
        # DescribeVpcAttribute, one call per flag, which the CDK's lookup
        # provider does not make either.
        def dns_support_enabled
          nil
        end

        def dns_hostnames_enabled
          nil
        end

        def vpc_default_network_acl
          raise_lookup_has_no_resource("vpc_default_network_acl")
        end

        def vpc_default_security_group
          raise_lookup_has_no_resource("vpc_default_security_group")
        end

        # No resource to name: where a Ref of the VPC was meant, vpc_id is
        # what a consumer writes.
        def logical_id
          raise_lookup_has_no_resource("logical_id")
        end

        def public_subnet_ids
          @public_subnets
        end

        def private_subnet_ids
          @private_subnets
        end

        def isolated_subnet_ids
          @isolated_subnets
        end

        private

        # The answer this construct reads, as the lookup provider wrote it:
        # "vpc_id", "cidr", "owner_account_id", "region",
        # "availability_zones" and one "subnet_groups" entry per non-empty
        # reachability type. An entry of another shape is refused, not
        # partly read: a cache this tool did not write is a hand edit.
        def self.validate_answer(answer, cache, query)
          groups = answer["subnet_groups"]
          zones = answer["availability_zones"]
          subnets_ok = groups.is_a?(Array) && groups.all? do |group|
            group.is_a?(Hash) && LOOKUP_TYPES.key?(group["type"]) && group["name"].is_a?(String) &&
              group["subnets"].is_a?(Array) && group["subnets"].all? do |subnet|
                subnet.is_a?(Hash) && subnet["subnet_id"].is_a?(String) && subnet["route_table_id"].is_a?(String) &&
                  subnet["cidr"].is_a?(String) && subnet["availability_zone"].is_a?(String)
              end
          end
          return answer if answer["vpc_id"].is_a?(String) && !answer["vpc_id"].empty? &&
            answer["cidr"].is_a?(String) && !answer["cidr"].empty? &&
            zones.is_a?(Array) && zones.all?(String) && subnets_ok

          raise PreconditionError, "The cache #{cache} answers #{query.key} with an entry this tool did not write: " \
            "a VPC answer carries vpc_id, cidr, owner_account_id, region, availability_zones and subnet_groups, " \
            "each subnet with its subnet_id, route_table_id, cidr and availability_zone. " \
            "Remove the entry and run `ruby-cdk lookup` again."
        end

        def self.lookup_stack(scope, id)
          stack = scope.is_a?(Construct) ? scope.stack : nil
          return stack if stack

          raise UsageError, "Vpc.from_lookup is made in a Stack: Vpc.from_lookup(stack, #{id.inspect}), " \
            "got #{scope.inspect} as its scope"
        end

        # The query's arguments as flat pairs for the cache key
        # (Core::Context): "vpc-id" and one "tag.<Name>" per tag. The tags
        # travel as the tags of a Stack do (Stack#tag_hash): String or
        # Symbol, turned into strings.
        def self.lookup_args(id, scope, vpc_id, tags)
          where = "#{scope.path}: the Vpc #{id.inspect}"
          unless vpc_id.nil? || (vpc_id.is_a?(String) && !vpc_id.empty?)
            raise UsageError, "#{where}: all arguments to from_lookup must be concrete: vpc_id takes a VPC id " \
              "String, got #{vpc_id.inspect}"
          end
          unless tags.nil? || tags.is_a?(Hash)
            raise UsageError, "#{where}: tags takes a Hash, got #{tags.inspect}"
          end

          args = {}
          args["vpc-id"] = vpc_id if vpc_id
          (tags || {}).each do |name, value|
            name = name.is_a?(String) ? name : (name.is_a?(Symbol) ? name.name : nil)
            value = value.is_a?(String) ? value : (value.is_a?(Symbol) ? value.name : nil)
            unless name && !name.empty? && value
              raise UsageError, "#{where}: each tag takes a String or Symbol name and value, got " \
                "#{name.inspect} => #{value.inspect}"
            end

            args["tag.#{name}"] = value
          end
          args.freeze
        end

        def raise_lookup_has_no_resource(what)
          raise UsageError, "#{path}: a looked-up VPC synthesizes no resources, so it answers no #{what}; " \
            "the VPC, its subnets and their route tables already exist. Use #{path}.vpc_id where a Ref was meant."
        end

        # The subnet ids of one group, in the order the answer holds them
        # (the lookup provider sorts by zone and id).
        def subnets_of(type)
          group = @answer["subnet_groups"].find { |entry| entry["type"] == type }
          group ? group["subnets"].map { |subnet| subnet.fetch("subnet_id") } : []
        end
      end
    end
  end
end

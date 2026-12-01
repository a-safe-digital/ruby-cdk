# frozen_string_literal: true

require_relative "../errors"
require_relative "../fn"
require_relative "../lazy"

module RubyCdk
  module Route53
    # A Route 53 hosted zone: the port of the CDK's HostedZone
    # (aws-route53/lib/hosted-zone.ts), read at commit
    # c070afb54b9e4dbddd52a85a21077fe970354985, Apache-2.0.
    #
    #   RubyCdk::Route53::HostedZone.new(stack, "Zone", zone_name: "example.com")
    #   RubyCdk::Route53::HostedZone.new(stack, "Private",
    #     zone_name: "example.internal", vpcs: [ RubyCdk::EC2::Vpc.new(self, "Net") ])
    #
    # The zone name is validated against Route 53's rules as the CDK's
    # validateZoneName validates it (util.ts:15-25): at most 255 characters,
    # every label between the dots at most 63, and only the letters, digits
    # and characters the CDK's pattern lists. The name in the template gets
    # the trailing dot the CDK adds when it is missing
    # (hosted-zone.ts:257-258): zone_name: "example.com" writes Name
    # "example.com." and a name that already ends with a dot is kept;
    # add_trailing_dot: false writes the name as given, as the CDK's
    # addTrailingDot: false does. All four shapes are the origin's
    # "Hosted Zone with dot" cases. The zone_name accessor answers the name
    # as given, without the dot, as the CDK's answers (hosted-zone.ts:269);
    # the dotted one is what the Name property carries, and a record name
    # built against the zone strips it again (record_set.rb, the CDK's
    # determineFullyQualifiedDomainName).
    #
    # The comment travels in HostedZoneConfig.Comment when given and the
    # query-logging ARN in QueryLoggingConfig.CloudWatchLogsLogGroupArn when
    # given, each left out otherwise (hosted-zone.ts:262-263); an empty
    # string counts as not given, as JavaScript's falsy check does in the
    # CDK. query_logs_log_group_arn is the prop of the CDK's
    # queryLogsLogGroupArn, which writes the QueryLoggingConfig of the same
    # resource; there is no separate QueryLoggingConfig resource to carry.
    #
    # vpcs: makes the zone a private one: each entry becomes a VPCs pair of
    # VPCId and VPCRegion (hosted-zone.ts:287-290). An entry is a Vpc
    # construct (created or looked up; both answer vpc_id, the created one
    # as its Ref), a Hash { vpc_id:, region: } - the shape the CDK's
    # fromVpcAttributes result feeds the pair with - or a bare id String.
    # The region is the entry's own when the Hash names one, and otherwise
    # the VPC's stack's concrete region or, when that stack has no env, the
    # AWS::Region reference the CDK's Stack.of(vpc).region resolves to in a
    # template (hosted-zone.ts:289, vpc.env.region ?? Stack.of(vpc).region).
    # A Hash or a bare id has no stack of its own, so its region falls back
    # to the zone's stack. VPCs sits behind a Lazy, so add_vpc after the
    # zone is built works, as the CDK's addVpc does (hosted-zone.ts:287);
    # with no VPCs the property is left out: the public zone.
    #
    # The accessors are the CDK's: zone_id is the Ref of the resource
    # (hosted-zone.ts:267), zone_arn is one Fn::Sub over the ARN the CDK's
    # makeHostedZoneArn builds (util.ts:57-65: arn:<partition>:route53:::
    # hostedzone/<id>, where the CDK renders an Fn::Join over the same
    # parts), name is zone_name (hosted-zone.ts:119-121), and
    # hosted_zone_name_servers is the NameServers GetAtt of the resource
    # (hosted-zone.ts:268).
    #
    # Where this tool differs from the CDK (architecture section 7 wins; the
    # rows are in section 21):
    #
    #   - The record sets are the CDK's standalone classes
    #     (RubyCdk::Route53::RecordSet and the per-type records of
    #     record_set.rb), built with this zone as their scope. The brief
    #     of this wave names addARecord-style methods on HostedZone; the
    #     source has none - records are their own constructs in
    #     aws-route53 (record-set.ts), and the source wins.
    #   - grant_delegation is refused: the delegation grant carries the
    #     ForAllValues:StringEquals condition of util.ts:131-157, and the
    #     Grant here carries actions and ARNs only. Write the two
    #     statements (route53:ChangeResourceRecordSets on the zone ARN
    #     under the NS/UPSERT/DELETE condition, and
    #     route53:ListHostedZonesByName on *) with IAM::PolicyStatement on
    #     the principal's policy. The PublicHostedZone pieces around
    #     delegation - the delegation role from
    #     crossAccountZoneDelegationPrincipal, the CrossAccountZoneDelegationRecord
    #     custom resource, addDelegation and the ZoneDelegationRecord it
    #     writes - are not carried either: this tool has no custom
    #     resources, and the PublicHostedZone and PrivateHostedZone
    #     classes are not carried (HostedZone takes vpcs: directly).
    #   - enableDnssec and the KeySigningKey and DNSSEC resources it writes
    #     (hosted-zone.ts:307-322) are not carried, and neither are the
    #     PublicHostedZone-only caaAmazon and acceleratedRecoveryEnabled
    #     props, which write a CaaAmazonRecord and the HostedZoneFeatures
    #     property.
    class HostedZone < Construct
      # The characters of a zone name, the CDK's validateZoneName pattern
      # (util.ts:22).
      ZONE_NAME_PATTERN = %r{\A[a-z0-9!"#$%&'()*+,.:;<=>?@\[\\\]^_`{|}~/-]+\z}i

      attr_reader :zone_name

      # The import the future lookup fills: HostedZone.from_hosted_zone_attributes
      # is the CDK's fromHostedZoneAttributes (hosted-zone.ts:165-184), and
      # the CDK's fromLookup (hosted-zone.ts:194-225) returns exactly it -
      # the id and the name as literals, no resource of its own. Until the
      # hosted-zone lookup rides the context machinery (D-022), the
      # attributes are given by hand.
      def self.from_hosted_zone_attributes(scope, id, zone_id:, zone_name:)
        Imported.import(scope, id, zone_id: zone_id, zone_name: zone_name)
      end

      def initialize(scope, id, zone_name:, vpcs: nil, comment: nil, query_logs_log_group_arn: nil,
        add_trailing_dot: nil)
        super(scope, id)
        validate_zone_name(zone_name)
        trailing = trailing_dot(add_trailing_dot)
        @zone_name = zone_name
        normalized = trailing && !zone_name.end_with?(".") ? "#{zone_name}." : zone_name
        @vpcs = []
        @resource = resource("Resource", "AWS::Route53::HostedZone",
          Name: normalized,
          HostedZoneConfig: comment_string(comment),
          QueryLoggingConfig: query_logging(query_logs_log_group_arn),
          VPCs: Lazy.new { @vpcs.empty? ? nil : @vpcs })
        given_vpcs(vpcs)
      end

      # The logical ID of the AWS::Route53::HostedZone under this construct,
      # so that the zone can sit in another resource's depends_on:.
      def logical_id
        @resource.logical_id
      end

      # The ID of the zone: the Ref of the resource (hosted-zone.ts:267).
      def zone_id
        Fn.ref(@resource)
      end

      # The zone's ARN, over the pseudo parameters, as the CDK's
      # makeHostedZoneArn renders it in a stack without a concrete env
      # (util.ts:57-65).
      def zone_arn
        Fn.sub("arn:${AWS::Partition}:route53:::hostedzone/${ZoneId}",
          "ZoneId" => zone_id)
      end

      # The FQDN of the zone, as the CDK's name getter answers it
      # (hosted-zone.ts:119-121): the name as given.
      def name
        @zone_name
      end

      # The zone's name servers, the NameServers attribute of the resource
      # (hosted-zone.ts:268).
      def hosted_zone_name_servers
        Fn.get_att(@resource, "NameServers")
      end

      # Adds one VPC to the zone: the entry kinds of vpcs: (see the header).
      def add_vpc(vpc)
        @vpcs << vpc_entry(vpc)
        self
      end

      # The delegation grant needs a conditioned statement, which the Grant
      # here does not carry; see the header.
      def grant_delegation(_grantee, _options = nil)
        raise UsageError, "#{path}: grant_delegation is not carried: the delegation grant carries the " \
          "ForAllValues:StringEquals condition of the CDK's makeGrantDelegation (util.ts:131-157), and this " \
          "tool's grants carry actions and ARNs only. Put route53:ChangeResourceRecordSets on the zone ARN " \
          "#{zone_arn['Fn::Sub']}, under that condition, and route53:ListHostedZonesByName on *, on the " \
          "principal's policy with IAM::PolicyStatement"
      end

      private

      # The CDK's validateZoneName (util.ts:15-25), in its order and with
      # its words.
      def validate_zone_name(name)
        raise UsageError, "#{path}: zone_name takes a String, got #{name.inspect}" unless name.is_a?(String)
        raise UsageError, "#{path}: zone name cannot be more than 255 bytes long" if name.length > 255
        if name.split(".").any? { |label| label.length > 63 }
          raise UsageError, "#{path}: zone name labels cannot be more than 63 bytes long"
        end
        unless ZONE_NAME_PATTERN.match?(name)
          raise UsageError, "#{path}: zone names can only contain a-z, 0-9, -, ! \" # $ % & ' ( ) * + , " \
            "- / : ; < = > ? @ [ \\ ] ^ _ ` { | } ~ ."
        end
      end

      # addTrailingDot is true unless it is false (hosted-zone.ts:258).
      def trailing_dot(value)
        return true if value.nil?
        return value if value == true || value == false

        raise UsageError, "#{path}: add_trailing_dot takes true or false, got #{value.inspect}"
      end

      # hosted-zone.ts:262: the comment, JavaScript-falsy values included.
      def comment_string(comment)
        return nil unless comment.is_a?(String) && !comment.empty?

        { "Comment" => comment }
      end

      # hosted-zone.ts:263: the query-logging ARN, JavaScript-falsy values
      # included.
      def query_logging(arn)
        return nil unless arn.is_a?(String) && !arn.empty?

        { "CloudWatchLogsLogGroupArn" => arn }
      end

      def given_vpcs(vpcs)
        return if vpcs.nil?

        raise UsageError, "#{path}: vpcs takes an Array of VPC entries, got #{vpcs.inspect}" unless vpcs.is_a?(Array)

        vpcs.each { |entry| add_vpc(entry) }
      end

      # One VPCs pair (hosted-zone.ts:289): the id, and the region - the
      # Hash's own, the construct's stack's concrete one, or the stack's
      # AWS::Region reference.
      def vpc_entry(vpc)
        case vpc
        when Hash
          hash_entry(vpc)
        when String
          raise UsageError, "#{path}: a bare vpc_id String cannot be empty" if vpc.empty?

          { "VPCId" => vpc, "VPCRegion" => zone_region }
        else
          construct_entry(vpc)
        end
      end

      def hash_entry(vpc)
        unless (vpc.keys - %i[vpc_id region]).empty? && vpc.key?(:vpc_id)
          raise UsageError, "#{path}: a VPC entry Hash takes vpc_id: and, when the pair is not the stack's " \
            "own, region:, got #{vpc.inspect}"
        end
        unless vpc[:vpc_id].is_a?(String) && !vpc[:vpc_id].empty?
          raise UsageError, "#{path}: a VPC entry takes a non-empty vpc_id String, got #{vpc[:vpc_id].inspect}"
        end
        region = vpc[:region]
        unless region.nil? || (region.is_a?(String) && !region.empty?)
          raise UsageError, "#{path}: a VPC entry takes a non-empty region String, got #{region.inspect}"
        end

        { "VPCId" => vpc[:vpc_id], "VPCRegion" => region || zone_region }
      end

      def construct_entry(vpc)
        unless vpc.respond_to?(:vpc_id)
          raise UsageError, "#{path}: a VPC entry is a Vpc (created or looked up), a Hash { vpc_id:, region: } " \
            "or a bare id String, got #{vpc.inspect}"
        end
        stack = vpc.respond_to?(:stack) ? vpc.stack : nil
        unless stack
          raise UsageError, "#{path}: a VPC entry is built in a Stack: got #{vpc.inspect}, which has none"
        end

        { "VPCId" => vpc.vpc_id, "VPCRegion" => stack.env&.region || Fn.ref("AWS::Region") }
      end

      def zone_region
        stack.env&.region || Fn.ref("AWS::Region")
      end
    end

    # The imported zone (the CDK's Import of fromHostedZoneAttributes,
    # hosted-zone.ts:165-184): a tree node that synthesizes no resources,
    # answering the literals it was given - the id, the name, the name
    # again as the FQDN, and the ARN built over the literal id as the
    # created zone builds it over its Ref. The hosted-zone lookup the
    # context machinery will one day carry (D-022) returns this shape, as
    # the CDK's fromLookup returns fromHostedZoneAttributes' Import
    # (hosted-zone.ts:221-224).
    #
    # What it does not grant, each a refusal that says so: grant_delegation
    # (the same conditioned statement the created zone refuses; this tool
    # grants to identities only, with IAM::PolicyStatement), add_vpc (the
    # import has no VPCs of its own, as the CDK's Import has no addVpc),
    # hosted_zone_name_servers (the attributes do not name the name
    # servers) and logical_id (nothing of this stack carries it).
    class HostedZone
      class Imported < Construct
        def self.import(scope, id, zone_id:, zone_name:)
          where = "HostedZone.from_hosted_zone_attributes #{id.inspect}"
          unless zone_id.is_a?(String) && !zone_id.empty?
            raise UsageError, "#{where}: zone_id takes a non-empty String, got #{zone_id.inspect}"
          end
          unless zone_name.is_a?(String) && !zone_name.empty?
            raise UsageError, "#{where}: zone_name takes a non-empty String, got #{zone_name.inspect}"
          end

          new(scope, id, zone_id:, zone_name:)
        end

        def initialize(scope, id, zone_id:, zone_name:)
          super(scope, id)
          @zone_id = zone_id
          @zone_name = zone_name
        end

        def zone_id
          @zone_id
        end

        def zone_name
          @zone_name
        end

        def name
          @zone_name
        end

        def zone_arn
          Fn.sub("arn:${AWS::Partition}:route53:::hostedzone/${ZoneId}", "ZoneId" => @zone_id)
        end

        def grant_delegation(_grantee, _options = nil)
          raise UsageError, "#{path}: grant_delegation is not carried: the delegation grant carries the " \
            "ForAllValues:StringEquals condition of the CDK's makeGrantDelegation (util.ts:131-157), and this " \
            "tool's grants carry actions and ARNs only. Put route53:ChangeResourceRecordSets on the zone ARN " \
            "#{zone_arn['Fn::Sub']}, under that condition, and route53:ListHostedZonesByName on *, on the " \
            "principal's policy with IAM::PolicyStatement"
        end

        def add_vpc(_vpc)
          raise UsageError, "#{path}: an imported zone associates no VPCs: the zone exists, and its VPCs " \
            "belong to it. Pass vpcs: when you create a zone, or write the VPCs pair into the template directly"
        end

        def hosted_zone_name_servers
          raise UsageError, "#{path}: an imported zone answers no hosted_zone_name_servers: the attributes " \
            "carry the id and the name, and the name servers are read from the zone, not given"
        end

        def logical_id
          raise UsageError, "#{path}: an imported zone synthesizes no resources, so it answers no logical_id; " \
            "use #{path}.zone_id where a Ref was meant"
        end
      end
    end
  end
end

# frozen_string_literal: true

require "json"
require_relative "../errors"
require_relative "../fn"
require_relative "../lazy"

module RubyCdk
  module Route53
    # The record types the CDK's RecordType enum names (record-set.ts:36-170).
    RECORD_TYPES = %w[
      A AAAA CAA CNAME DS HTTPS MX NAPTR NS PTR SOA SPF SRV SSHFP SVCB TLSA TXT
    ].freeze

    # The CAA tags of the CDK's CaaTag enum (record-set.ts:830-848).
    CAA_TAGS = { issue: "issue", issuewild: "issuewild", iodef: "iodef" }.freeze

    # The CDK's determineFullyQualifiedDomainName (aws-route53/lib/util.ts:42-55),
    # the record-name domain-ification: a name ending with a dot is used
    # as-is; a name that already ends with the zone name, or is the zone
    # name, takes only the trailing dot; anything else gets the zone name
    # and the dots appended. The zone name is compared without its own
    # trailing dot.
    def self.determine_fully_qualified_domain_name(provided_name, zone)
      return provided_name if provided_name.end_with?(".")

      hosted_zone_name = zone.zone_name.sub(/\.\z/, "")
      suffix = ".#{hosted_zone_name}"
      provided_name.end_with?(suffix) || provided_name == hosted_zone_name ? "#{provided_name}." : "#{provided_name}#{suffix}."
    end

    # A record set: the port of the CDK's RecordSet (aws-route53/lib/record-set.ts),
    # read at commit c070afb54b9e4dbddd52a85a21077fe970354985, Apache-2.0.
    #
    #   RubyCdk::Route53::RecordSet.new(zone, "Basic",
    #     record_type: :cname, record_name: "www", values: ["zzz"])
    #
    # It writes one AWS::Route53::RecordSet under the zone's namespace
    # (D-029): the logical ID is the zone's path, the record's id, then
    # Resource. The zone is the scope - RecordSet.new(zone, id, ...), the
    # CDK's own props.zone - and it is anything that answers zone_id and
    # zone_name: a created, imported or looked-up HostedZone. The record
    # name is qualified
    # against the zone with determine_fully_qualified_domain_name above
    # (record-set.ts:457, the name given or the zone root), the type is one
    # of the CDK's RecordType values, and the values are the resource
    # records (record-set.ts:463). The TTL is a whole number of seconds,
    # 1800 by default, as the CDK's Duration.minutes(30) is
    # (record-set.ts:452); a given 0 is kept, as the CDK keeps it, and it
    # travels as the string the property is (record-set.ts:452). There is
    # no UPSERT anywhere to port: the CDK writes no action into the record
    # set, the resource type has no Action property (the vendored model
    # lists none), and CloudFormation upserts a record set it creates or
    # changes and deletes it with the stack; the CDK's UPSERT strings
    # belong to the delegation grant's IAM condition and to a custom
    # resource, neither of which is a record write.
    #
    # The CDK's target is a RecordTarget - values or an alias. The alias
    # side needs an IAliasRecordTarget class per target kind (the
    # aws-route53-targets package builds them), so it is not carried: this
    # wave carries the values side, which is what
    # RecordTarget.fromValues/fromIpAddresses write. An alias target arrives
    # with the target classes, and with it the AliasTarget property and the
    # ttl-ignored warning of record-set.ts:453-455.
    #
    # Where this tool differs from the CDK (architecture section 7 wins;
    # the rows are in section 21), the options not carried, each named here
    # where the reader meets them: the routing policies - weight, region,
    # geoLocation, multiValueAnswer, failover, cidrRoutingConfig,
    # setIdentifier - with the six validations they feed
    # (record-set.ts:406-443), healthCheck (no HealthCheck construct here),
    # deleteExisting (deprecated; it writes the
    # Custom::DeleteExistingRecordSet custom resource of record-set.ts:483-522),
    # and the DS, ZoneDelegation, SVCB and HTTPS record classes beside this
    # one. The comment travels in Comment when given, left out otherwise.
    #
    # The accessors are the CDK's: domain_name is the Ref of the record set
    # (record-set.ts:481, its domainName) and logical_id the resource's.
    class RecordSet < Construct
      # The default TTL (record-set.ts:452, Duration.minutes(30)).
      DEFAULT_TTL = 1800

      attr_reader :record_type

      def initialize(scope, id, record_type:, values:, record_name: nil, ttl: nil, comment: nil)
        super(scope, id)
        @zone = valid_zone(scope)
        @record_type = valid_record_type(record_type)
        @values = valid_values(values)

        @resource = resource("Resource", "AWS::Route53::RecordSet",
          HostedZoneId: @zone.zone_id,
          Name: Route53.determine_fully_qualified_domain_name(name_of(record_name), @zone),
          Type: @record_type,
          ResourceRecords: @values,
          TTL: (valid_ttl(ttl) || DEFAULT_TTL).to_s,
          Comment: valid_comment(comment))
      end

      # The logical ID of the AWS::Route53::RecordSet under the zone, so
      # that the record can sit in another resource's depends_on:.
      def logical_id
        @resource.logical_id
      end

      # The domain name of the record: the Ref of the resource
      # (record-set.ts:481).
      def domain_name
        Fn.ref(@resource)
      end

      private

      def valid_zone(zone)
        return zone if zone.respond_to?(:zone_id) && zone.respond_to?(:zone_name) && zone.zone_name.is_a?(String)

        raise UsageError, "#{path}: the scope of a record is its zone - a created, imported or looked-up " \
          "HostedZone - got #{zone.inspect}"
      end

      # A Symbol or a String of the CDK's RecordType (record-set.ts:36-170);
      # the type travels as the enum's value spells it, in capitals.
      def valid_record_type(value)
        name = value.is_a?(Symbol) ? value.name : value
        return name.upcase if name.is_a?(String) && RECORD_TYPES.include?(name.upcase)

        raise UsageError, "#{path}: record_type takes one of #{RECORD_TYPES.join(", ")}, got #{value.inspect}"
      end

      # The resource records (record-set.ts:463): a non-empty list of
      # strings or of intrinsics, as the CDK's RecordTarget.fromValues
      # takes.
      def valid_values(values)
        unless values.is_a?(Array) && !values.empty?
          raise UsageError, "#{path}: values takes a non-empty Array of records, got #{values.inspect}"
        end
        values.each do |value|
          unless value.is_a?(String) || value.is_a?(Hash) || value.is_a?(Lazy)
            raise UsageError, "#{path}: each value is a String, an intrinsic or a Lazy, got #{value.inspect}"
          end
        end

        values
      end

      # A whole number of seconds (record-set.ts:452, the CDK's
      # ttl.toSeconds()).
      def valid_ttl(value)
        return nil if value.nil?
        return value if value.is_a?(Integer) && value >= 0

        raise UsageError, "#{path}: ttl takes a whole number of seconds, got #{value.inspect}"
      end

      def valid_comment(value)
        return nil if value.nil?
        return value if value.is_a?(String)

        raise UsageError, "#{path}: comment takes a String, got #{value.inspect}"
      end

      # The record name: the one given, or the zone root, as the CDK's
      # props.recordName || props.zone.zoneName reads it
      # (record-set.ts:457), JavaScript-falsy values included.
      def name_of(record_name)
        return record_name if record_name.is_a?(String) && !record_name.empty?

        @zone.zone_name
      end
    end

    # The DNS A record: the CDK's ARecord (record-set.ts:609-639), type A,
    # the values the IP addresses of RecordTarget.fromIpAddresses.
    class ARecord < RecordSet
      def initialize(zone, id, record_name: nil, values:, ttl: nil, comment: nil)
        super(zone, id, record_type: "A", values:, record_name:, ttl:, comment:)
      end
    end

    # The DNS AAAA record: the CDK's AaaaRecord (record-set.ts:675-688).
    class AaaaRecord < RecordSet
      def initialize(zone, id, record_name: nil, values:, ttl: nil, comment: nil)
        super(zone, id, record_type: "AAAA", values:, record_name:, ttl:, comment:)
      end
    end

    # The DNS CNAME record: the CDK's CnameRecord (record-set.ts:706-719),
    # one value, the domain name the record points at.
    class CnameRecord < RecordSet
      def initialize(zone, id, domain_name:, record_name: nil, ttl: nil, comment: nil)
        super(zone, id, record_type: "CNAME", values: [ domain_name ], record_name:, ttl:, comment:)
      end
    end

    # The DNS TXT record: the CDK's TxtRecord (record-set.ts:737-750). Each
    # value is a literal string, escaped and enclosed in double quotes by
    # the CDK's formatTxt (record-set.ts:763-770), and a value longer than
    # 255 characters is split into 255-character chunks, each quoted, as
    # DNS TXT strings must be.
    class TxtRecord < RecordSet
      def initialize(zone, id, values:, record_name: nil, ttl: nil, comment: nil)
        unless values.is_a?(Array) && values.all? { |value| value.is_a?(String) }
          raise UsageError, "#{path}: values takes an Array of literal Strings - the CDK's formatTxt cuts " \
            "them into 255-character chunks where it stands (record-set.ts:763-770) - got #{values.inspect}"
        end

        super(zone, id, record_type: "TXT", values: values.map { |value| format_txt(value) },
          record_name:, ttl:, comment:)
      end

      private

      # formatTxt (record-set.ts:763-770): 255-character chunks, each
      # JSON-escaped and quoted, joined.
      def format_txt(value)
        chunks = []
        index = 0
        while index < value.length
          chunks << value[index, 255]
          index += 255
        end

        chunks.map { |chunk| JSON.generate(chunk) }.join
      end
    end

    # The DNS SRV record: the CDK's SrvRecord (record-set.ts:812-825). Each
    # value is a Hash { priority:, weight:, port:, host_name: }, rendered
    # as the four space-separated fields the record carries.
    class SrvRecord < RecordSet
      def initialize(zone, id, values:, record_name: nil, ttl: nil, comment: nil)
        super(zone, id, record_type: "SRV", values: values.map { |value| srv_value(value) },
          record_name:, ttl:, comment:)
      end

      private

      def srv_value(value)
        unless value.is_a?(Hash) && (%i[priority weight port host_name] - value.keys).empty?
          raise UsageError, "#{path}: each SRV value is a Hash { priority:, weight:, port:, host_name: }, " \
            "got #{value.inspect}"
        end
        %i[priority weight port].each do |field|
          unless value[field].is_a?(Integer)
            raise UsageError, "#{path}: the SRV #{field} is a whole number, got #{value[field].inspect}"
          end
        end
        unless value[:host_name].is_a?(String) && !value[:host_name].empty?
          raise UsageError, "#{path}: the SRV host_name is a String, got #{value[:host_name].inspect}"
        end

        "#{value[:priority]} #{value[:weight]} #{value[:port]} #{value[:host_name]}"
      end
    end

    # The DNS CAA record: the CDK's CaaRecord (record-set.ts:886-899). Each
    # value is a Hash { flag:, tag:, value: }, rendered as "flag tag
    # \"value\"", the tag one of the CaaTag values.
    class CaaRecord < RecordSet
      def initialize(zone, id, values:, record_name: nil, ttl: nil, comment: nil)
        super(zone, id, record_type: "CAA", values: values.map { |value| caa_value(value) },
          record_name:, ttl:, comment:)
      end

      private

      def caa_value(value)
        unless value.is_a?(Hash) && (%i[flag tag value] - value.keys).empty?
          raise UsageError, "#{path}: each CAA value is a Hash { flag:, tag:, value: }, got #{value.inspect}"
        end
        unless value[:flag].is_a?(Integer)
          raise UsageError, "#{path}: the CAA flag is a whole number, got #{value[:flag].inspect}"
        end
        tag = value[:tag].is_a?(Symbol) ? value[:tag].name : value[:tag]
        unless tag.is_a?(String) && CAA_TAGS.value?(tag)
          raise UsageError, "#{path}: the CAA tag takes #{CAA_TAGS.keys.map(&:inspect).join(", ")}, got #{value[:tag].inspect}"
        end
        unless value[:value].is_a?(String) && !value[:value].empty?
          raise UsageError, "#{path}: the CAA value is a String, got #{value[:value].inspect}"
        end

        "#{value[:flag]} #{tag} \"#{value[:value]}\""
      end
    end

    # The Amazon CAA record: the CDK's CaaAmazonRecord
    # (record-set.ts:915-933), a CaaRecord of the one value that restricts
    # certificate authorities for the zone to Amazon only.
    class CaaAmazonRecord < CaaRecord
      def initialize(zone, id, record_name: nil, ttl: nil, comment: nil)
        super(zone, id, values: [ { flag: 0, tag: "issue", value: "amazon.com" } ],
          record_name:, ttl:, comment:)
      end
    end

    # The DNS MX record: the CDK's MxRecord (record-set.ts:966-979). Each
    # value is a Hash { priority:, host_name: }, rendered as the two
    # space-separated fields.
    class MxRecord < RecordSet
      def initialize(zone, id, values:, record_name: nil, ttl: nil, comment: nil)
        super(zone, id, record_type: "MX", values: values.map { |value| mx_value(value) },
          record_name:, ttl:, comment:)
      end

      private

      def mx_value(value)
        unless value.is_a?(Hash) && (%i[priority host_name] - value.keys).empty?
          raise UsageError, "#{path}: each MX value is a Hash { priority:, host_name: }, got #{value.inspect}"
        end
        unless value[:priority].is_a?(Integer)
          raise UsageError, "#{path}: the MX priority is a whole number, got #{value[:priority].inspect}"
        end
        unless value[:host_name].is_a?(String) && !value[:host_name].empty?
          raise UsageError, "#{path}: the MX host_name is a String, got #{value[:host_name].inspect}"
        end

        "#{value[:priority]} #{value[:host_name]}"
      end
    end

    # The DNS NS record: the CDK's NsRecord (record-set.ts:997-1010), the
    # values the name server names.
    class NsRecord < RecordSet
      def initialize(zone, id, values:, record_name: nil, ttl: nil, comment: nil)
        super(zone, id, record_type: "NS", values:, record_name:, ttl:, comment:)
      end
    end
  end
end

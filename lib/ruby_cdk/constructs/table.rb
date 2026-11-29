# frozen_string_literal: true

require_relative "../errors"
require_relative "../fn"
require_relative "grant"
require_relative "kms_key"

module RubyCdk
  module DynamoDB
    # A DynamoDB table: the port of the CDK's Table (aws-dynamodb/lib/table.ts),
    # read at commit c070afb54b9e4dbddd52a85a21077fe970354985, Apache-2.0.
    #
    #   RubyCdk::DynamoDB::Table.new(stack, "Table",
    #     partition_key: { name: "id", type: :string },
    #     sort_key: { name: "sk", type: :number })
    #   RubyCdk::DynamoDB::Table.new(stack, "Table", partition_key: ..., encryption: :customer_managed)
    #
    # Defaults, and where they differ from the CDK (architecture section 7
    # wins; the rows are in section 21):
    #
    #   - Billing is on demand: BillingMode PAY_PER_REQUEST, the plan's default
    #     for a small project, where the CDK's default is provisioned with 5
    #     read and 5 write units (table.ts:1347). billing: :provisioned writes
    #     ProvisionedThroughput with the capacities given, 5 and 5 when none
    #     are.
    #   - Point-in-time recovery is on: PointInTimeRecoverySpecification with
    #     PointInTimeRecoveryEnabled true, the nag rule for a table without it
    #     being a medium. The CDK writes no specification at all, which leaves
    #     recovery off. point_in_time_recovery: false writes the specification
    #     with false, as the CDK's pointInTimeRecovery: false does.
    #   - The table is a retained type (architecture section 7), which the
    #     synthesis gives every AWS::DynamoDB::Table.
    #
    # Key attributes take their type as a Symbol (:string, :number, :binary)
    # or as DynamoDB's own letter ("S", "N", "B").
    #
    # Encryption is the CDK's parseEncryption (table.ts:1993-2046), its
    # TableEncryption as Symbols. Nothing given: no SSESpecification, and
    # DynamoDB's own key encrypts the table. :default writes SSEEnabled false;
    # :aws_managed SSEEnabled true, the AWS-managed key; :customer_managed
    # SSEEnabled true with SSEType KMS and the ARN of a customer-managed key in
    # KMSMasterKeyId - the one given as encryption_key (a RubyCdk::KMS::Key, a
    # key ARN or an intrinsic), or else a key created under the table, id Key,
    # described "Customer-managed key auto-created for encrypting DynamoDB
    # table at <the table's path>" and with rotation on. A key given with no
    # encryption: implies :customer_managed; with another mode it is refused,
    # as the CDK refuses it (table.ts:2012-2014). The deprecated
    # serverSideEncryption is not carried: :aws_managed is its replacement.
    #
    # The grants are the CDK's (aws-dynamodb/lib/table-grants.ts and perms.ts,
    # at the same commit): grant_read_data is the read actions and
    # DescribeTable, grant_read_write_data adds the write ones, each one
    # statement on the table's ARN - the CDK grants the same set as two
    # statements that its policy document minimizes into one, and this tool
    # writes the one. grant_full_access is dynamodb:*, and grant takes any
    # actions given. Under a customer-managed key, the three named grants also
    # grant the key's actions on the key's ARN (KEY_READ_ACTIONS, and
    # KEY_WRITE_ACTIONS beside them for the two that write; table-grants.ts:148-211),
    # in the CDK's order: before the table's statement in grant_read_data, after
    # it in the other two.
    class Table < Construct
      # The CDK's data read actions, then DescribeTable, in the order its
      # minimized statement carries (table-grants.ts, readData; its test).
      READ_DATA_ACTIONS = [
        "dynamodb:BatchGetItem", "dynamodb:GetRecords", "dynamodb:GetShardIterator",
        "dynamodb:Query", "dynamodb:GetItem", "dynamodb:Scan", "dynamodb:ConditionCheckItem",
        "dynamodb:DescribeTable"
      ].freeze

      # readWriteData: the read actions, then the write ones, then
      # DescribeTable, in the CDK's order.
      READ_WRITE_DATA_ACTIONS = [
        "dynamodb:BatchGetItem", "dynamodb:GetRecords", "dynamodb:GetShardIterator",
        "dynamodb:Query", "dynamodb:GetItem", "dynamodb:Scan", "dynamodb:ConditionCheckItem",
        "dynamodb:BatchWriteItem", "dynamodb:PutItem", "dynamodb:UpdateItem", "dynamodb:DeleteItem",
        "dynamodb:DescribeTable"
      ].freeze

      # The CDK's key actions (aws-dynamodb/lib/perms.ts, KEY_READ_ACTIONS and
      # KEY_WRITE_ACTIONS).
      KEY_READ_ACTIONS = [ "kms:Decrypt", "kms:DescribeKey" ].freeze
      KEY_WRITE_ACTIONS = [ "kms:Encrypt", "kms:ReEncrypt*", "kms:GenerateDataKey*" ].freeze

      # The two lists behind the read and write grants (table-grants.ts:172, 189, 209).
      KEY_READ_WRITE_ACTIONS = (KEY_READ_ACTIONS + KEY_WRITE_ACTIONS).freeze

      # The CDK's TableEncryption names (aws-dynamodb/lib/shared.ts:276-298),
      # as this tool's Symbols: :default is the CDK's DEFAULT, AWS_OWNED.
      ENCRYPTIONS = { default: "AWS_OWNED", aws_managed: "AWS_MANAGED", customer_managed: "CUSTOMER_MANAGED" }.freeze
      private_constant :ENCRYPTIONS

      # The CDK's AttributeType names.
      ATTRIBUTE_TYPES = { string: "S", number: "N", binary: "B" }.freeze

      # The CDK's default provisioned capacities (table.ts:1372).
      DEFAULT_CAPACITY = 5

      attr_reader :partition_key, :sort_key, :billing, :encryption, :encryption_key

      def initialize(scope, id, partition_key:, sort_key: nil, table_name: nil, billing: :on_demand,
        read_capacity: nil, write_capacity: nil, point_in_time_recovery: true, encryption: nil, encryption_key: nil)
        super(scope, id)
        @partition_key = attribute(partition_key, "partition_key")
        @sort_key = sort_key && attribute(sort_key, "sort_key")
        @table_name = table_name.nil? || table_name.is_a?(String) && !table_name.empty? ? table_name :
          raise(UsageError, "#{path}: table_name must be a non-empty String, got #{table_name.inspect}")
        @billing = billing == :on_demand || billing == :provisioned ? billing :
          raise(UsageError, "#{path}: billing takes :on_demand or :provisioned, got #{billing.inspect}")
        @pitr = point_in_time_recovery == true || point_in_time_recovery == false ? point_in_time_recovery :
          raise(UsageError, "#{path}: point_in_time_recovery takes true or false, got #{point_in_time_recovery.inspect}")
        key = encryption_key && KMS.key_reference(encryption_key, "#{path}: encryption_key")
        @encryption, @encryption_key, sse_specification = encryption_settings(encryption, key)

        # Grown with pushes rather than a literal of one, so that the key types
        # stay plain Strings for the checker.
        schema = []
        schema << { "AttributeName" => @partition_key[:name], "KeyType" => "HASH" }
        definitions = []
        definitions << { "AttributeName" => @partition_key[:name], "AttributeType" => @partition_key[:type] }
        if @sort_key
          schema << { "AttributeName" => @sort_key[:name], "KeyType" => "RANGE" }
          definitions << { "AttributeName" => @sort_key[:name], "AttributeType" => @sort_key[:type] }
        end

        @resource = resource("Resource", "AWS::DynamoDB::Table",
          TableName: @table_name,
          AttributeDefinitions: definitions,
          KeySchema: schema,
          BillingMode: @billing == :on_demand ? "PAY_PER_REQUEST" : nil,
          ProvisionedThroughput: @billing == :provisioned ?
            {
              "ReadCapacityUnits" => read_capacity || DEFAULT_CAPACITY,
              "WriteCapacityUnits" => write_capacity || DEFAULT_CAPACITY
            } : nil,
          PointInTimeRecoverySpecification: { "PointInTimeRecoveryEnabled" => @pitr },
          SSESpecification: sse_specification)
      end

      # The logical ID of the AWS::DynamoDB::Table under this construct, so
      # that the table can sit in another resource's depends_on:.
      def logical_id
        @resource.logical_id
      end

      # The table's ARN.
      def arn
        Fn.get_att(@resource, "Arn")
      end

      # The table's name: the one given, or the Ref of the resource.
      def table_name
        @table_name || Fn.ref(@resource)
      end

      # Permits all data read operations from this table: the CDK's
      # grantReadData (table-grants.ts, readData, its minimized statement). The
      # key's read actions come first under a customer-managed key, as in the
      # CDK (table-grants.ts:150).
      def grant_read_data(principal)
        KMS.grant_on_key(@encryption_key, principal, KEY_READ_ACTIONS) if @encryption_key
        Constructs::Grant.add_to_principal(principal, READ_DATA_ACTIONS, [ arn ])
      end

      # Permits all data read and write operations: the CDK's
      # grantReadWriteData (table-grants.ts, readWriteData), then the key's
      # read and write actions under a customer-managed key (table-grants.ts:189).
      def grant_read_write_data(principal)
        grant = Constructs::Grant.add_to_principal(principal, READ_WRITE_DATA_ACTIONS, [ arn ])
        KMS.grant_on_key(@encryption_key, principal, KEY_READ_WRITE_ACTIONS) if @encryption_key
        grant
      end

      # Permits every operation on the table: the CDK's grantFullAccess, then
      # the key's read and write actions under a customer-managed key
      # (table-grants.ts:209).
      def grant_full_access(principal)
        grant = Constructs::Grant.add_to_principal(principal, [ "dynamodb:*" ], [ arn ])
        KMS.grant_on_key(@encryption_key, principal, KEY_READ_WRITE_ACTIONS) if @encryption_key
        grant
      end

      # Grants the actions given, as the CDK's grant does (table-grants.ts,
      # actions): nothing is granted on the key.
      def grant(principal, *actions)
        Constructs::Grant.add_to_principal(principal, actions, [ arn ])
      end

      private

      # The port of parseEncryption (table.ts:1993-2046), without the
      # deprecated serverSideEncryption. Answers [the mode, the key, the
      # SSESpecification or nil].
      def encryption_settings(encryption, key)
        encryption = valid_encryption(encryption) || (key ? :customer_managed : nil)
        if key && encryption != :customer_managed
          raise UsageError, "#{path}: encryption_key cannot be specified unless encryption is set to " \
            "TableEncryption.CUSTOMER_MANAGED (it was set to #{ENCRYPTIONS.fetch(encryption)})"
        end

        case encryption
        when nil
          [ nil, nil, nil ]
        when :customer_managed
          key ||= KMS::Key.new(self, "Key",
            description: "Customer-managed key auto-created for encrypting DynamoDB table at #{path}",
            enable_key_rotation: true)
          [ encryption, key, { "SSEEnabled" => true, "KMSMasterKeyId" => KMS.key_arn(key), "SSEType" => "KMS" } ]
        when :aws_managed
          [ encryption, nil, { "SSEEnabled" => true } ]
        when :default
          [ encryption, nil, { "SSEEnabled" => false } ]
        end
      end

      def valid_encryption(value)
        return nil if value.nil?
        return value if ENCRYPTIONS.key?(value)

        raise UsageError, "#{path}: encryption takes :default, :aws_managed, :customer_managed or nil, got #{value.inspect}"
      end

      # { name:, type: } with the type as a Symbol or DynamoDB's letter.
      def attribute(key, what)
        unless key.is_a?(Hash) && key[:name].is_a?(String) && !key[:name].empty?
          raise UsageError, "#{path}: #{what} takes { name:, type: }, got #{key.inspect}"
        end

        type = ATTRIBUTE_TYPES[key[:type]] || key[:type]
        unless type.is_a?(String) && %w[S N B].include?(type)
          raise UsageError, "#{path}: #{what}'s type takes :string, :number, :binary, \"S\", \"N\" or \"B\", got #{key[:type].inspect}"
        end

        { name: key[:name], type: type }
      end
    end
  end
end

# frozen_string_literal: true

require "test_helper"
require "ruby_cdk/constructs"
require "ruby_cdk/test"
require "support/core_helpers"

# This tool's own tests of the DynamoDB table, what no CDK case reaches here
# (docs/07-testing.md section 10): the provisioned billing shape, the PITR
# override, twice in one stack, the refusals, and the encryption modes with
# the key statements of the grants, in their order.
class ConstructsTableTest < CoreHelpers::TestCase
  def test_a_table_used_twice_carries_two_distinct_resources
    app = build_app(env: TEST_ENV)
    stack = RubyCdk::Stack.new(app, "stack") do
      RubyCdk::DynamoDB::Table.new(self, "Table", partition_key: { name: "id", type: :string }, table_name: "one")
      RubyCdk::DynamoDB::Table.new(self, "Table2", partition_key: { name: "id", type: :string }, table_name: "two")
    end
    template = RubyCdk::Test.template(stack)

    template.resource_count_is("AWS::DynamoDB::Table", 2)
    template.has_resource_properties("AWS::DynamoDB::Table", { "TableName" => "one" })
    template.has_resource_properties("AWS::DynamoDB::Table", { "TableName" => "two" })
  end

  def test_provisioned_billing_writes_the_throughput
    built, = build_stack do
      RubyCdk::DynamoDB::Table.new(self, "Table", partition_key: { name: "id", type: :string },
        billing: :provisioned, read_capacity: 3, write_capacity: 7)
    end

    template(built).has_resource_properties("AWS::DynamoDB::Table", {
      "BillingMode" => RubyCdk::Test.absent(),
      "ProvisionedThroughput" => RubyCdk::Test.object_equals(
        "ReadCapacityUnits" => 3, "WriteCapacityUnits" => 7
      )
    })
  end

  def test_provisioned_billing_defaults_to_the_cdk_s_capacities
    built, = build_stack do
      RubyCdk::DynamoDB::Table.new(self, "Table", partition_key: { name: "id", type: :string }, billing: :provisioned)
    end

    template(built).has_resource_properties("AWS::DynamoDB::Table", {
      "ProvisionedThroughput" => RubyCdk::Test.object_equals(
        "ReadCapacityUnits" => 5, "WriteCapacityUnits" => 5
      )
    })
  end

  def test_point_in_time_recovery_can_be_turned_off
    built, = build_stack do
      RubyCdk::DynamoDB::Table.new(self, "Table", partition_key: { name: "id", type: :string },
        point_in_time_recovery: false)
    end

    template(built).has_resource_properties("AWS::DynamoDB::Table", {
      "PointInTimeRecoverySpecification" => RubyCdk::Test.object_equals("PointInTimeRecoveryEnabled" => false)
    })
  end

  def test_key_types_take_symbols_or_the_cdk_s_letters
    built, = build_stack do
      RubyCdk::DynamoDB::Table.new(self, "Table",
        partition_key: { name: "pk", type: :binary },
        sort_key: { name: "sk", type: :number })
    end

    template(built).has_resource_properties("AWS::DynamoDB::Table", {
      "AttributeDefinitions" => [
        { "AttributeName" => "pk", "AttributeType" => "B" },
        { "AttributeName" => "sk", "AttributeType" => "N" }
      ]
    })
  end

  def test_a_table_without_a_name_refers_to_its_resource
    _, table = build_stack do
      RubyCdk::DynamoDB::Table.new(self, "Table", partition_key: { name: "id", type: :string })
    end

    assert_equal({ "Ref" => "TableResource" }, table.table_name)
  end

  def test_a_bad_key_or_billing_is_refused
    assert_raises(RubyCdk::UsageError) do
      build_stack { RubyCdk::DynamoDB::Table.new(self, "Table", partition_key: { name: "id", type: :list }) }
    end
    assert_raises(RubyCdk::UsageError) do
      build_stack { RubyCdk::DynamoDB::Table.new(self, "Table", partition_key: { type: :string }) }
    end
    assert_raises(RubyCdk::UsageError) do
      build_stack { RubyCdk::DynamoDB::Table.new(self, "Table", partition_key: { name: "id", type: :string }, billing: :fixed) }
    end
    assert_raises(RubyCdk::UsageError) do
      build_stack { RubyCdk::DynamoDB::Table.new(self, "Table", partition_key: { name: "id", type: :string }, point_in_time_recovery: nil) }
    end
  end

  def test_a_grant_to_an_arn_principal_is_returned_unapplied
    stack, table = build_stack do
      RubyCdk::DynamoDB::Table.new(self, "Table", partition_key: { name: "id", type: :string })
    end

    grant = table.grant_read_data("arn:aws:iam::111122223333:user/alice")

    refute grant.applied?
    RubyCdk::Test.template(stack).resource_count_is("AWS::IAM::Policy", 0)
  end

  def test_the_encryption_modes_and_their_refusals
    key = { name: "id", type: :string }
    built, tables = build_stack do
      {
        default: RubyCdk::DynamoDB::Table.new(self, "Table", partition_key: key, encryption: :default),
        aws: RubyCdk::DynamoDB::Table.new(self, "Aws", partition_key: key, encryption: :aws_managed),
        plain: RubyCdk::DynamoDB::Table.new(self, "Plain", partition_key: key),
        managed: RubyCdk::DynamoDB::Table.new(self, "Managed", partition_key: key, encryption: :customer_managed)
      }
    end
    template = RubyCdk::Test.template(built)

    assert_equal :default, tables[:default].encryption
    assert_nil tables[:default].encryption_key
    assert_equal :customer_managed, tables[:managed].encryption
    assert_equal "ManagedKeyResource", tables[:managed].encryption_key.logical_id
    template.has_resource("AWS::DynamoDB::Table", "Properties" => RubyCdk::Test.object_like("SSESpecification" => { "SSEEnabled" => false }))
    assert_equal({ "SSEEnabled" => true },
      template.get([ "Resources", "AwsResource", "Properties", "SSESpecification" ]).as_object)
    assert_nil template.get([ "Resources", "PlainResource", "Properties" ]).as_object["SSESpecification"]
    template.has_resource_properties("AWS::KMS::Key", {
      "Description" => "Customer-managed key auto-created for encrypting DynamoDB table at App/Stack/Managed",
      "EnableKeyRotation" => true
    })

    unknown = assert_raises(RubyCdk::UsageError) do
      build_stack { RubyCdk::DynamoDB::Table.new(self, "Table", partition_key: key, encryption: "CUSTOMER_MANAGED") }
    end
    assert_match(/encryption takes :default, :aws_managed, :customer_managed or nil, got "CUSTOMER_MANAGED"/, unknown.message)

    kind = assert_raises(RubyCdk::UsageError) do
      build_stack { RubyCdk::DynamoDB::Table.new(self, "Table", partition_key: key, encryption_key: 42) }
    end
    assert_equal "App/Stack/Table: encryption_key takes a RubyCdk::KMS::Key, a key ARN or an intrinsic, got 42", kind.message
  end

  def test_a_key_given_as_an_arn_is_written_implied_and_granted_on
    arn = "arn:aws:kms:us-east-1:123456789012:key/1234abcd-12ab-34cd-56ef-1234567890ab"
    built, table = build_stack do
      RubyCdk::DynamoDB::Table.new(self, "Table", partition_key: { name: "id", type: :string }, encryption_key: arn)
        .tap do |table|
          table.grant_read_write_data(RubyCdk::IAM::Role.new(self, "Writer", assumed_by: "lambda.amazonaws.com"))
        end
    end
    template = RubyCdk::Test.template(built)

    assert_equal :customer_managed, table.encryption
    assert_equal arn, table.encryption_key
    template.resource_count_is("AWS::KMS::Key", 0)
    template.has_resource_properties("AWS::DynamoDB::Table", {
      "SSESpecification" => { "SSEEnabled" => true, "KMSMasterKeyId" => arn, "SSEType" => "KMS" }
    })
    statements = template.get("Resources.WriterDefaultPolicy.Properties.PolicyDocument.Statement").as_array
    assert_equal 2, statements.length
    assert_equal({ "Action" => RubyCdk::DynamoDB::Table::KEY_READ_WRITE_ACTIONS, "Effect" => "Allow", "Resource" => arn },
      statements.last)
  end

  def test_the_grants_of_a_customer_managed_table_carry_the_key_s_actions_in_the_cdk_s_order
    built, = build_stack do
      table = RubyCdk::DynamoDB::Table.new(self, "Table", partition_key: { name: "id", type: :string },
        encryption: :customer_managed)
      table.grant_read_data(RubyCdk::IAM::Role.new(self, "Reader", assumed_by: "lambda.amazonaws.com"))
      table.grant_read_write_data(RubyCdk::IAM::Role.new(self, "Writer", assumed_by: "lambda.amazonaws.com"))
      table.grant_full_access(RubyCdk::IAM::Role.new(self, "Admin", assumed_by: "lambda.amazonaws.com"))
      table.grant(RubyCdk::IAM::Role.new(self, "Custom", assumed_by: "lambda.amazonaws.com"), "dynamodb:DescribeTable")
    end
    template = RubyCdk::Test.template(built)
    table_arn = { "Fn::GetAtt" => [ "TableResource", "Arn" ] }
    key_arn = { "Fn::GetAtt" => [ "TableKeyResource", "Arn" ] }
    read_key = { "Action" => RubyCdk::DynamoDB::Table::KEY_READ_ACTIONS, "Effect" => "Allow", "Resource" => key_arn }
    read_write_key = { "Action" => RubyCdk::DynamoDB::Table::KEY_READ_WRITE_ACTIONS, "Effect" => "Allow", "Resource" => key_arn }
    statements = ->(role) { template.get("Resources.#{role}DefaultPolicy.Properties.PolicyDocument.Statement").as_array }

    # readData grants the key first (table-grants.ts:150); the other two, after
    # the table's statement; and grant() not at all.
    assert_equal [ read_key, { "Action" => RubyCdk::DynamoDB::Table::READ_DATA_ACTIONS, "Effect" => "Allow", "Resource" => table_arn } ],
      statements.call("Reader")
    assert_equal [
      { "Action" => RubyCdk::DynamoDB::Table::READ_WRITE_DATA_ACTIONS, "Effect" => "Allow", "Resource" => table_arn }, read_write_key
    ], statements.call("Writer")
    assert_equal [ { "Action" => "dynamodb:*", "Effect" => "Allow", "Resource" => table_arn }, read_write_key ],
      statements.call("Admin")
    assert_equal [ { "Action" => "dynamodb:DescribeTable", "Effect" => "Allow", "Resource" => table_arn } ], statements.call("Custom")
  end

  def test_two_customer_managed_tables_get_a_key_each
    built, = build_stack do
      RubyCdk::DynamoDB::Table.new(self, "Table", partition_key: { name: "id", type: :string }, encryption: :customer_managed)
      RubyCdk::DynamoDB::Table.new(self, "Table2", partition_key: { name: "id", type: :string }, encryption: :customer_managed)
    end
    template = RubyCdk::Test.template(built)

    template.resource_count_is("AWS::KMS::Key", 2)
    assert_equal({ "Fn::GetAtt" => [ "TableKeyResource", "Arn" ] },
      template.get([ "Resources", "TableResource", "Properties", "SSESpecification", "KMSMasterKeyId" ]).as_object)
    assert_equal({ "Fn::GetAtt" => [ "Table2KeyResource", "Arn" ] },
      template.get([ "Resources", "Table2Resource", "Properties", "SSESpecification", "KMSMasterKeyId" ]).as_object)
  end

  def test_table_logical_id_and_empty_table_name_refusal
    _, tbl = build_stack { RubyCdk::DynamoDB::Table.new(self, "Items", partition_key: { name: "id", type: :string }) }
    assert_equal "ItemsResource", tbl.logical_id

    assert_raises(RubyCdk::UsageError) do
      build_stack { RubyCdk::DynamoDB::Table.new(self, "Items", partition_key: { name: "id", type: :string }, table_name: "") }
    end
  end

  private

  # One stack in an App with the test env, whose build is the block. Answers
  # [stack, the block's value].
  def build_stack(&body)
    app = build_app(env: TEST_ENV)
    value = nil
    built = RubyCdk::Stack.new(app, "Stack") do
      value = instance_eval(&body)
    end
    [ built, value ]
  end

  def template(stack)
    RubyCdk::Test.template(stack)
  end
end

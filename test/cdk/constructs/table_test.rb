# frozen_string_literal: true

# Ported from the AWS CDK.
#
#   Origin:  packages/aws-cdk-lib/aws-dynamodb/test/dynamodb.test.ts, in aws/aws-cdk
#   Commit:  c070afb54b9e4dbddd52a85a21077fe970354985 (main, read on 2026-11-25)
#   Licence: Apache-2.0. The AWS CDK's test scenarios; this file's wording is this repository's.
#
# The origin has 166 test declarations, 7 testDeprecated ones and four
# test.each tables, of 2, 3, 2 and 7 rows: 187 cases. Each ported one keeps
# its name, as a comment above the test, and what it expects. What changed
# to get there:
#
#   - The origin's `new Stack()` is `stack` here, `Template.fromStack` is
#     `template`. The partition key of the origin's shared cases is
#     { name: "hashKey", type: "S" } and its sort key { name: "sortKey",
#     type: "N" }, written the same way here.
#   - The logical ID is the ids above the resource joined, never hashed
#     (D-004, D-029): mytable0324D45C is TableResource here; the origin's
#     construct id "Table A" is TableA (an id here holds letters, digits, "_"
#     and "-"), so TableAKey07CC09EC is TableAKeyResource; MyTableKey8597C7A6
#     is TableKeyResource, Key961B73FD is KeyResource.
#   - The CDK's TableEncryption is Symbols: :default (its DEFAULT, AWS_OWNED),
#     :aws_managed, :customer_managed. encryptionKey is encryption_key:, a
#     RubyCdk::KMS::Key, a key ARN or an intrinsic, and the two refusals name
#     it so. The key a table creates is described with this tool's path of
#     the table (App/Stack/Table), where the origin's names the CDK's.
#   - The grants are given to an IAM::Role, not to a User, as everywhere in
#     this directory.
#
# Changed expectations, stated next to the test:
#
#   - Billing: this tool's default is on demand - BillingMode PAY_PER_REQUEST,
#     no ProvisionedThroughput - where the CDK's default is provisioned with 5
#     and 5 (table.ts:1347). The plan fixes on-demand as the default here, the
#     nag rule prices a table without point-in-time recovery, and section 7
#     wins where the CDK differs; the row is in section 21. The cases that
#     carry the origin's ProvisionedThroughput expectation instead carry this
#     tool's BillingMode.
#   - Point-in-time recovery is on by default, where the CDK writes no
#     specification (which leaves it off): every default-table expectation here
#     carries PointInTimeRecoverySpecification with PointInTimeRecoveryEnabled
#     true. The row is in section 21.
#   - Retention: the table is a retained type here, DeletionPolicy
#     RetainExceptOnCreate and UpdateReplacePolicy Retain, where the origin's
#     carries Retain on both (section 7 wins; the row is in section 21).
#
# Not ported, with the reason:
#
#   Not ported because this tool does not have the feature:
#   - removalPolicy is DESTROY, and L1 inside L2 expects removalpolicy to have
#     been set. No removalPolicy prop on this construct; the L1 resource's
#     deletion_policy: is the way to write one, and section 7 keeps the table
#     retained.
#   - "grantWriteData" allows the principal to write data to the table, and if
#     an encryption key is included, encrypt/decrypt permissions are added to
#     the principal for grantWriteData. There is no write-only grant in this
#     wave; grant_read_write_data is the write grant, ported under its own
#     case.
#   - point-in-time-recovery-specification enabled (with recoveryPeriodInDays),
#     both point-in-time-recovery-specification and point-in-time-recovery set,
#     recoveryPeriodInDays set out of bounds, recoveryPeriodInDays set but pitr
#     disabled. The recovery period is not a prop of this wave; the
#     specification is written with PointInTimeRecoveryEnabled alone.
#   - the serverSideEncryption refusals (fails if encryption key is used with
#     serverSideEncryption, fails if both encryption and serverSideEncryption
#     is specified; both deprecated in the origin) and when specifying every
#     property (deprecated): three. The prop is deprecated and this tool takes
#     no deprecated surface; encryption: :aws_managed is its replacement.
#   - fails if both replication regions used with customer managed CMK. No
#     replicationRegions prop in this wave.
#   - the stream cases beyond "not enabled" (can specify new and old images,
#     new images only, old images only), the stream grants (the deprecated
#     grantListStreams, grantTableListStreams should fail if streaming is not
#     enabled and allows principal to list all streams for this table,
#     grantStreamRead should fail if streaming is not enabled and allows the
#     principal to read and describe the table stream, grantTableListStreams
#     across regions), the two replica-handler permission cases, create
#     replicas (two), throws when stream is set and not set to
#     NEW_AND_OLD_IMAGES, and throws with replica in same region as stack:
#     fifteen. No stream or replication props in this wave.
#   - the replica removal-policy cases (eight), the three PROVISIONED billing
#     cases (throws without auto-scaled writes, throws with auto-scaled writes
#     but without a policy, allows with a policy) and the replica timeout pair
#     (no conditions when region is known, can configure timeout): thirteen.
#     No replicas or autoscaling here; billing: :provisioned is the way to
#     write a provisioned table.
#   - "grant" allows adding arbitrary actions associated with this table
#     resource (via testGrant): the same grant as the case ported, asserted a
#     second way.
#   - grant* with ServicePrincipal throws error, with wrapped ServicePrincipal
#     (withConditions) throws error, with wrapped allowlisted ServicePrincipal
#     succeeds, the test.each table "grant* with allowlisted ServicePrincipal
#     %s succeeds" (three rows), if table has an index grant gives access to
#     the index, the four grantReadData cases on a global table (plain, a
#     global secondary index added after granting, with AccountRootPrincipal,
#     across regions), and grant read permission to service principal (L1)
#     throws error: twelve. This tool grants to identities, so a service
#     principal is simply not a grant target here; Grant.add_to_principal
#     refuses what cannot carry a statement, which the unit tests pin; and
#     there are no indexes or replicas here.
#   - the importing cases: fromTableArn, fromTableName, arnForTable created
#     with fromTableName, arnForTable output matches input ARN, report error
#     when importing an external table from an invalid arn, the two static
#     fromTableArn / fromTableName cases, grant for an imported table, the six
#     fromTableAttributes cases (throw if no tableStreamArn, the list streams
#     and stream read grants, encrypt/decrypt permissions added for
#     grantStreamRead, the two index grants), and can use
#     PhysicalName.GENERATE_IF_NEEDED as the Table name: fifteen. Lookups of
#     existing resources are not in 0.1.0 (D-022).
#   - hash + range key can also be specified in props. The props and the
#     schema are one call here.
#   - when specifying STANDARD_INFREQUENT_ACCESS table class and when
#     specifying STANDARD table class, the three capacity refusals under
#     PAY_PER_REQUEST, when specifying maximum throughput for on-demand and
#     for on-demand-indexes, the nine autoscaling cases, ttl enabled, kinesis
#     stream (Kinesis Stream - precision timestamp), contributor insights (the
#     four cases and the test.each table "when adding a global secondary index
#     with contributorInsightsEnabled %s", two rows), warm throughput (two),
#     deletion protection (the test.each table "gets passed to table", two
#     rows, and is not passed when not set), the import source cases (by
#     default ImportSource is not set, the DynamoDBJson, ION and CSV imports,
#     and the test.each table "throw error when invalid delimiter is
#     specified", seven rows): thirty-nine. Each is a prop this wave does not
#     carry; the L1 resource: remains the way to write one.
#   - the schema cases (get schema, seven; get normalized schema, six), the
#     secondary indexes (global, twelve; local, six; the multi-attribute key
#     cases, six), and attribute can be used as key attribute in one index,
#     and non-key in another: thirty-eight. No add_global_secondary_index or
#     add_local_secondary_index in this wave.
#   - the metric cases (thirteen, three of them deprecated) and System errors
#     metrics and Throttled requests metrics. No metrics here.
#   - the resource-policy cases (Resource policy test, and the three
#     addToResourcePolicy ones), and the three CfnTable-with-encryption grant
#     cases. A table has no policy of its own here, and a grant on an L1
#     resource is not a case.
#
# Parity: 187 cases in the origin; 19 ported; 168 not ported.

require "test_helper"
require "support/cdk_constructs"

class CdkConstructsTableTest < CdkConstructs::TestCase
  # The origin's shared shape, under this tool's defaults (see the header).
  DEFAULT_TABLE_PROPERTIES = {
    "AttributeDefinitions" => [
      { "AttributeName" => "hashKey", "AttributeType" => "S" },
      { "AttributeName" => "sortKey", "AttributeType" => "N" }
    ],
    "KeySchema" => [
      { "AttributeName" => "hashKey", "KeyType" => "HASH" },
      { "AttributeName" => "sortKey", "KeyType" => "RANGE" }
    ],
    "BillingMode" => "PAY_PER_REQUEST",
    "PointInTimeRecoverySpecification" => { "PointInTimeRecoveryEnabled" => true }
  }.freeze

  def test_hash_key_only
    built = stack do
      RubyCdk::DynamoDB::Table.new(self, "Table", partition_key: { name: "hashKey", type: "S" })
    end

    template(built).has_resource_properties("AWS::DynamoDB::Table", {
      "AttributeDefinitions" => [ { "AttributeName" => "hashKey", "AttributeType" => "S" } ],
      "KeySchema" => [ { "AttributeName" => "hashKey", "KeyType" => "HASH" } ],
      "BillingMode" => "PAY_PER_REQUEST",
      "PointInTimeRecoverySpecification" => { "PointInTimeRecoveryEnabled" => true }
    })

    template(built).has_resource("AWS::DynamoDB::Table", {
      "DeletionPolicy" => "RetainExceptOnCreate",
      "UpdateReplacePolicy" => "Retain"
    })
  end

  def test_table_without_indexes_omits_gsi_and_lsi_properties
    built = stack do
      RubyCdk::DynamoDB::Table.new(self, "Table", partition_key: { name: "hashKey", type: "S" })
    end

    template(built).has_resource_properties("AWS::DynamoDB::Table", {
      "GlobalSecondaryIndexes" => RubyCdk::Test.absent(),
      "LocalSecondaryIndexes" => RubyCdk::Test.absent()
    })
  end

  def test_hash_plus_range_key
    built = stack do
      RubyCdk::DynamoDB::Table.new(self, "Table",
        partition_key: { name: "hashKey", type: "S" },
        sort_key: { name: "sortKey", type: "N" })
    end

    template(built).has_resource_properties("AWS::DynamoDB::Table", DEFAULT_TABLE_PROPERTIES)
  end

  def test_point_in_time_recovery_is_not_enabled
    # Changed: here the default table carries point-in-time recovery on; the
    # case pins the rest of the default shape (see the header).
    built = stack do
      RubyCdk::DynamoDB::Table.new(self, "Table",
        partition_key: { name: "hashKey", type: "S" },
        sort_key: { name: "sortKey", type: "N" })
    end

    template(built).has_resource_properties("AWS::DynamoDB::Table", DEFAULT_TABLE_PROPERTIES)
  end

  def test_stream_is_not_enabled
    built = stack do
      RubyCdk::DynamoDB::Table.new(self, "Table",
        partition_key: { name: "hashKey", type: "S" },
        sort_key: { name: "sortKey", type: "N" })
    end

    template(built).has_resource_properties("AWS::DynamoDB::Table", {
      "StreamSpecification" => RubyCdk::Test.absent()
    })
  end

  def test_ttl_is_not_enabled
    built = stack do
      RubyCdk::DynamoDB::Table.new(self, "Table",
        partition_key: { name: "hashKey", type: "S" },
        sort_key: { name: "sortKey", type: "N" })
    end

    template(built).has_resource_properties("AWS::DynamoDB::Table", {
      "TimeToLiveSpecification" => RubyCdk::Test.absent()
    })
  end

  def test_when_specifying_no_table_class
    built = stack do
      RubyCdk::DynamoDB::Table.new(self, "Table", partition_key: { name: "hashKey", type: "S" })
    end

    template(built).has_resource_properties("AWS::DynamoDB::Table", {
      "TableClass" => RubyCdk::Test.absent()
    })
  end

  def test_when_specifying_pay_per_request_billing_mode
    built = stack do
      RubyCdk::DynamoDB::Table.new(self, "Table",
        table_name: "MyTable",
        billing: :on_demand,
        partition_key: { name: "hashKey", type: "S" })
    end

    template(built).has_resource_properties("AWS::DynamoDB::Table", {
      "KeySchema" => [ { "AttributeName" => "hashKey", "KeyType" => "HASH" } ],
      "BillingMode" => "PAY_PER_REQUEST",
      "AttributeDefinitions" => [ { "AttributeName" => "hashKey", "AttributeType" => "S" } ],
      "TableName" => "MyTable"
    })
  end

  def test_grant_allows_adding_arbitrary_actions_associated_with_this_table_resource
    built = stack do
      table = RubyCdk::DynamoDB::Table.new(self, "Table", partition_key: { name: "hashKey", type: "S" })
      user = RubyCdk::IAM::Role.new(self, "user", assumed_by: "sns.amazonaws.com")
      table.grant(user, "dynamodb:action1", "dynamodb:action2")
    end

    grant_statement(template(built), [ "dynamodb:action1", "dynamodb:action2" ])
  end

  def test_grant_read_data_allows_the_principal_to_read_data_from_the_table
    built = stack do
      table = RubyCdk::DynamoDB::Table.new(self, "Table", partition_key: { name: "hashKey", type: "S" })
      user = RubyCdk::IAM::Role.new(self, "user", assumed_by: "sns.amazonaws.com")
      table.grant_read_data(user)
    end

    grant_statement(template(built), [
      "dynamodb:BatchGetItem", "dynamodb:GetRecords", "dynamodb:GetShardIterator", "dynamodb:Query",
      "dynamodb:GetItem", "dynamodb:Scan", "dynamodb:ConditionCheckItem", "dynamodb:DescribeTable"
    ])
  end

  def test_grant_read_write_data_allows_the_principal_to_read_write_data
    built = stack do
      table = RubyCdk::DynamoDB::Table.new(self, "Table", partition_key: { name: "hashKey", type: "S" })
      user = RubyCdk::IAM::Role.new(self, "user", assumed_by: "sns.amazonaws.com")
      table.grant_read_write_data(user)
    end

    grant_statement(template(built), [
      "dynamodb:BatchGetItem", "dynamodb:GetRecords", "dynamodb:GetShardIterator", "dynamodb:Query",
      "dynamodb:GetItem", "dynamodb:Scan", "dynamodb:ConditionCheckItem",
      "dynamodb:BatchWriteItem", "dynamodb:PutItem", "dynamodb:UpdateItem", "dynamodb:DeleteItem",
      "dynamodb:DescribeTable"
    ])
  end

  def test_grant_full_access_allows_the_principal_to_perform_any_action_on_the_table
    built = stack do
      table = RubyCdk::DynamoDB::Table.new(self, "Table", partition_key: { name: "hashKey", type: "S" })
      user = RubyCdk::IAM::Role.new(self, "user", assumed_by: "sns.amazonaws.com")
      table.grant_full_access(user)
    end

    grant_statement(template(built), "dynamodb:*")
  end

  # server-side encryption is not enabled
  def test_server_side_encryption_is_not_enabled
    # Changed: here the default table carries point-in-time recovery on and
    # on-demand billing; the case pins that no SSESpecification is written
    # (see the header).
    built = stack do
      RubyCdk::DynamoDB::Table.new(self, "Table",
        partition_key: { name: "hashKey", type: "S" },
        sort_key: { name: "sortKey", type: "N" })
    end

    template(built).has_resource_properties("AWS::DynamoDB::Table", DEFAULT_TABLE_PROPERTIES)
    template(built).has_resource_properties("AWS::DynamoDB::Table", {
      "SSESpecification" => RubyCdk::Test.absent()
    })
  end

  # when specifying sse with customer managed CMK
  def test_when_specifying_sse_with_customer_managed_cmk
    built = stack do
      RubyCdk::DynamoDB::Table.new(self, "Table",
        table_name: "MyTable",
        encryption: :customer_managed,
        partition_key: { name: "hashKey", type: "S" })
    end

    template(built).has_resource_properties("AWS::DynamoDB::Table", {
      "SSESpecification" => {
        "KMSMasterKeyId" => { "Fn::GetAtt" => [ "TableKeyResource", "Arn" ] },
        "SSEEnabled" => true,
        "SSEType" => "KMS"
      }
    })
  end

  # when specifying only encryptionKey
  def test_when_specifying_only_encryption_key
    built = stack do
      encryption_key = RubyCdk::KMS::Key.new(self, "Key", enable_key_rotation: true)
      RubyCdk::DynamoDB::Table.new(self, "Table",
        table_name: "MyTable",
        encryption_key: encryption_key,
        partition_key: { name: "hashKey", type: "S" })
    end

    template(built).has_resource_properties("AWS::DynamoDB::Table", {
      "SSESpecification" => {
        "KMSMasterKeyId" => { "Fn::GetAtt" => [ "KeyResource", "Arn" ] },
        "SSEEnabled" => true,
        "SSEType" => "KMS"
      }
    })
  end

  # when specifying sse with customer managed CMK with encryptionKey provided by user
  def test_when_specifying_sse_with_customer_managed_cmk_with_encryption_key_provided_by_user
    built = stack do
      encryption_key = RubyCdk::KMS::Key.new(self, "Key", enable_key_rotation: true)
      RubyCdk::DynamoDB::Table.new(self, "Table",
        table_name: "MyTable",
        encryption: :customer_managed,
        encryption_key: encryption_key,
        partition_key: { name: "hashKey", type: "S" })
    end

    template(built).has_resource_properties("AWS::DynamoDB::Table", {
      "SSESpecification" => {
        "KMSMasterKeyId" => { "Fn::GetAtt" => [ "KeyResource", "Arn" ] },
        "SSEEnabled" => true,
        "SSEType" => "KMS"
      }
    })
  end

  # fails if encryption key is used with AWS managed CMK
  def test_fails_if_encryption_key_is_used_with_aws_managed_cmk
    error = assert_raises(RubyCdk::UsageError) do
      stack do
        encryption_key = RubyCdk::KMS::Key.new(self, "Key", enable_key_rotation: true)
        RubyCdk::DynamoDB::Table.new(self, "TableA",
          table_name: "MyTable",
          partition_key: { name: "hashKey", type: "S" },
          encryption: :aws_managed,
          encryption_key: encryption_key)
      end
    end

    assert_match(/encryption_key cannot be specified unless encryption is set to TableEncryption.CUSTOMER_MANAGED \(it was set to AWS_MANAGED\)/,
      error.message)
  end

  # fails if encryption key is used with default encryption
  def test_fails_if_encryption_key_is_used_with_default_encryption
    error = assert_raises(RubyCdk::UsageError) do
      stack do
        encryption_key = RubyCdk::KMS::Key.new(self, "Key", enable_key_rotation: true)
        RubyCdk::DynamoDB::Table.new(self, "TableA",
          table_name: "MyTable",
          partition_key: { name: "hashKey", type: "S" },
          encryption: :default,
          encryption_key: encryption_key)
      end
    end

    assert_match(/encryption_key cannot be specified unless encryption is set to TableEncryption.CUSTOMER_MANAGED \(it was set to AWS_OWNED\)/,
      error.message)
  end

  # if an encryption key is included, encrypt/decrypt permissions are added to the principal
  def test_if_an_encryption_key_is_included_encrypt_decrypt_permissions_are_added_to_the_principal
    built = stack do
      table = RubyCdk::DynamoDB::Table.new(self, "TableA",
        partition_key: { name: "hashKey", type: "S" },
        encryption: :customer_managed)
      user = RubyCdk::IAM::Role.new(self, "MyUser", assumed_by: "lambda.amazonaws.com")
      table.grant_read_write_data(user)
    end

    template(built).has_resource_properties("AWS::IAM::Policy", {
      "PolicyDocument" => {
        "Statement" => RubyCdk::Test.array_with([
          {
            "Action" => [
              "kms:Decrypt",
              "kms:DescribeKey",
              "kms:Encrypt",
              "kms:ReEncrypt*",
              "kms:GenerateDataKey*"
            ],
            "Effect" => "Allow",
            "Resource" => { "Fn::GetAtt" => [ "TableAKeyResource", "Arn" ] }
          }
        ])
      }
    })
  end

  private

  # The origin's testGrant: the statement the principal's policy carries, the
  # table ARN as its resource. One statement here, where the CDK's policy
  # document minimizes its two into this one.
  def grant_statement(template, actions)
    template.has_resource_properties("AWS::IAM::Policy", {
      "PolicyDocument" => {
        "Statement" => [ {
          "Action" => actions,
          "Effect" => "Allow",
          "Resource" => { "Fn::GetAtt" => [ "TableResource", "Arn" ] }
        } ],
        "Version" => "2012-10-17"
      },
      "Roles" => [ { "Ref" => "userResource" } ]
    })
  end
end

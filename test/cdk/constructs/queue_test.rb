# frozen_string_literal: true

# Ported from the AWS CDK.
#
#   Origin:  packages/aws-cdk-lib/aws-sqs/test/sqs.test.ts, in aws/aws-cdk
#   Commit:  c070afb54b9e4dbddd52a85a21077fe970354985 (main, read on 2026-11-25)
#   Licence: Apache-2.0. The AWS CDK's test scenarios; this file's wording is this repository's.
#
# The origin has 59 test declarations and two test.each tables, of four and
# two rows: 65 cases. Each ported one keeps its name, as a comment above
# the test, and what it expects. What changed to get there:
#
#   - The origin's `new Stack()` is `stack` here, `Template.fromStack` is
#     `template`; `Template.fromStack(...).hasResource` is has_resource, and
#     the origin's testGrant is grant_statement below, granted to a Role
#     instead of a User (no User construct in this wave; the policy carries
#     Roles where the origin's carries Users).
#   - The logical ID is the ids above the resource joined, never hashed
#     (D-004, D-029): Queue4A7E3555 is QueueResource, MyQueueE6CA6235 is
#     MyQueueResource.
#   - encryptionMasterKey is encryption_master_key:, a RubyCdk::KMS::Key, a
#     key ARN or an intrinsic, and the one refusal among them names it so. The
#     key the queue creates is described by this tool's path of the queue,
#     App/Stack/Queue, where the origin's names the CDK's, Default/Queue;
#     QueueKey39FCBAE6 is QueueKeyResource, CustomKey1E6D0D07 is
#     CustomKeyResource.
#
# Changed expectations, stated next to the test:
#
#   - "default properties": the CDK writes UpdateReplacePolicy Delete and
#     DeletionPolicy Delete on the queue; here the queue is deleted all the
#     same but nothing is written (architecture section 7: only the types the
#     CDK retains carry policies, and only under this tool's values). The
#     origin's hasResource DeletionPolicy Delete is therefore the one
#     expectation that cannot port. The same holds for the three encryption
#     cases that expect the whole queue.
#   - "encryptionType is always KMS, when an encryptionMasterKey is provided":
#     refused here. The CDK switches a queue built with another mode to KMS
#     and annotates a warning (queue.ts:469-478); constructs write no
#     annotations in this tool, so the combination is a usage error carrying
#     the CDK's advice. A key with no encryption: given still implies KMS, and
#     the case pins that half.
#
# Not ported, with the reason:
#
#   Not ported because this tool does not have the feature:
#   - with a dead letter queue, and the dead-letter-source-queue permission
#     cases: Default settings for the dead letter source queue permission,
#     explicit specification of dead letter source queues, the test.each table
#     "redrive permission can be set to %s" (two rows), and the four refusals
#     (sourceQueues missing with BY_QUEUE, sourceQueues with ALLOW_ALL, more
#     than ten, a blank array). No deadLetterQueue or redriveAllowPolicy prop
#     in this wave.
#   - the redrive-allow-policy validations (does not throw for a valid
#     policy, sourceQueues with ALLOW_ALL refused, sourceQueues missing with
#     BY_QUEUE refused, more than ten sourceQueues refused): four. Same
#     absent prop.
#   - the prop-validation cases: multiple prop validation errors are presented
#     to the user (out-of-range retentionPeriod and deliveryDelay), message
#     retention period must be between 1 minute to 14 days, the test.each
#     table "maxMessageSizeBytes validation for $size bytes" (four rows),
#     maxMessageSizeBytes works with CDK tokens, multiple validation errors
#     include maxMessageSizeBytes, and maxMessageSizeBytes synthesizes correct
#     CloudFormation. No such props here; the L1 resource: is the way to write
#     one.
#   - addToPolicy will automatically create a policy for this queue, and the
#     queue-policy validation cases (fails if no actions / no IAM principals).
#     This tool grants to identities only; the queue has no policy of its own
#     here.
#   - the importing cases: importing works correctly, fifo and standard queues
#     are detected correctly, importing with keyArn and encryptionType is set
#     correctly, the two queueArn-from-token cases, fails if fifo flag is set
#     for non fifo queue name, fails if fifo flag is false for fifo queue name,
#     importing works correctly for cross region queue, the four imported-env
#     cases, grants also work on imported queues, grant on CfnQueue with KMS
#     key grants key permissions, and grant on CfnQueue adds statement to queue
#     policy. Lookups are not in 0.1.0 (D-022), and this tool grants to
#     constructs of this stack.
#   - enforceSSL can be enabled. No enforceSSL prop here.
#   - the fifo cases beyond the suffix: test ".fifo" suffixed queues register
#     as fifo, a fifo queue is observed when the "fifo" property is specified,
#     when high throughput properties are specified, a queue throws when
#     fifoThroughputLimit is specified on a non-fifo queue, when
#     deduplicationScope is, and fifo: false is dropped from properties. Only
#     fifo: is carried in this wave.
#   - test metrics, and the three metricApproximateNumberOfMessagesOutstanding
#     cases (sums the visible and not visible message counts, applies statistic
#     and period to both, can be alarmed on). No metrics here.
#
# Parity: 65 cases in the origin; 14 ported; 51 not ported.

require "test_helper"
require "support/cdk_constructs"

class CdkConstructsQueueTest < CdkConstructs::TestCase
  def test_default_properties
    # Changed: no UpdateReplacePolicy and DeletionPolicy are written here; the
    # queue is deleted all the same (see the header).
    built = stack do
      RubyCdk::SQS::Queue.new(self, "Queue")
    end

    template(built).template_matches(with_format_version(
      "Resources" => {
        "QueueResource" => {
          "Type" => "AWS::SQS::Queue"
        }
      }
    ))
  end

  def test_message_retention_period_can_be_provided_as_a_parameter
    # Changed: this tool's parameter keeps the name the user wrote, and a
    # logical ID is letters and digits, so the name is the origin's resolved
    # one, myretentionperiod.
    built = stack do
      retention = parameter("myretentionperiod", type: "Number", default: 60)
      RubyCdk::SQS::Queue.new(self, "MyQueue", retention: Fn.ref(retention))
    end

    template(built).template_matches(with_format_version(
      "Parameters" => {
        "myretentionperiod" => {
          "Type" => "Number",
          "Default" => 60
        }
      },
      "Resources" => {
        "MyQueueResource" => {
          "Type" => "AWS::SQS::Queue",
          "Properties" => {
            "MessageRetentionPeriod" => { "Ref" => "myretentionperiod" }
          }
        }
      }
    ))
  end

  def test_grant_consume_messages
    built = stack do
      q = RubyCdk::SQS::Queue.new(self, "MyQueue")
      user = RubyCdk::IAM::Role.new(self, "User", assumed_by: "lambda.amazonaws.com")
      q.grant_consume_messages(user)
    end

    grant_statement(template(built), [
      "sqs:ReceiveMessage", "sqs:ChangeMessageVisibility", "sqs:GetQueueUrl",
      "sqs:DeleteMessage", "sqs:GetQueueAttributes"
    ])
  end

  def test_grant_send_messages
    built = stack do
      q = RubyCdk::SQS::Queue.new(self, "MyQueue")
      user = RubyCdk::IAM::Role.new(self, "User", assumed_by: "lambda.amazonaws.com")
      q.grant_send_messages(user)
    end

    grant_statement(template(built), [ "sqs:SendMessage", "sqs:GetQueueAttributes", "sqs:GetQueueUrl" ])
  end

  def test_grant_purge
    built = stack do
      q = RubyCdk::SQS::Queue.new(self, "MyQueue")
      user = RubyCdk::IAM::Role.new(self, "User", assumed_by: "lambda.amazonaws.com")
      q.grant_purge(user)
    end

    grant_statement(template(built), [ "sqs:PurgeQueue", "sqs:GetQueueAttributes", "sqs:GetQueueUrl" ])
  end

  def test_grant_is_general_purpose
    built = stack do
      q = RubyCdk::SQS::Queue.new(self, "MyQueue")
      user = RubyCdk::IAM::Role.new(self, "User", assumed_by: "lambda.amazonaws.com")
      q.grant(user, "service:hello", "service:world")
    end

    grant_statement(template(built), [ "service:hello", "service:world" ])
  end

  # encryptionMasterKey can be set to a custom KMS key
  def test_encryption_master_key_can_be_set_to_a_custom_kms_key
    key = nil
    queue = nil
    built = stack do
      key = RubyCdk::KMS::Key.new(self, "CustomKey")
      queue = RubyCdk::SQS::Queue.new(self, "Queue", encryption_master_key: key)
    end

    assert_same key, queue.encryption_master_key
    assert_equal :kms, queue.encryption_type
    template(built).has_resource_properties("AWS::SQS::Queue", {
      "KmsMasterKeyId" => { "Fn::GetAtt" => [ "CustomKeyResource", "Arn" ] }
    })
  end

  # a kms key will be allocated if encryption = kms but a master key is not specified
  def test_a_kms_key_will_be_allocated_if_encryption_is_kms_but_a_master_key_is_not_specified
    queue = nil
    built = stack do
      queue = RubyCdk::SQS::Queue.new(self, "Queue", encryption: :kms)
    end

    template(built).has_resource_properties("AWS::KMS::Key", RubyCdk::Test.any_value)
    template(built).has_resource_properties("AWS::SQS::Queue", {
      "KmsMasterKeyId" => { "Fn::GetAtt" => [ "QueueKeyResource", "Arn" ] }
    })
    assert_equal :kms, queue.encryption_type
  end

  # it is possible to use a managed kms key
  def test_it_is_possible_to_use_a_managed_kms_key
    queue = nil
    built = stack do
      queue = RubyCdk::SQS::Queue.new(self, "Queue", encryption: :kms_managed)
    end

    # Changed: no UpdateReplacePolicy and DeletionPolicy are written here (see
    # the header).
    template(built).template_matches(with_format_version(
      "Resources" => {
        "QueueResource" => {
          "Type" => "AWS::SQS::Queue",
          "Properties" => { "KmsMasterKeyId" => "alias/aws/sqs" }
        }
      }
    ))
    assert_equal :kms_managed, queue.encryption_type
  end

  # grant also affects key on encrypted queue
  def test_grant_also_affects_key_on_encrypted_queue
    built = stack do
      queue = RubyCdk::SQS::Queue.new(self, "Queue", encryption: :kms)
      role = RubyCdk::IAM::Role.new(self, "Role", assumed_by: "lambda.amazonaws.com")
      queue.grant_send_messages(role)
    end

    template(built).has_resource_properties("AWS::IAM::Policy", {
      "PolicyDocument" => {
        "Statement" => [
          {
            "Action" => [ "sqs:SendMessage", "sqs:GetQueueAttributes", "sqs:GetQueueUrl" ],
            "Effect" => "Allow",
            "Resource" => { "Fn::GetAtt" => [ "QueueResource", "Arn" ] }
          },
          {
            "Action" => [ "kms:Decrypt", "kms:Encrypt", "kms:ReEncrypt*", "kms:GenerateDataKey*" ],
            "Effect" => "Allow",
            "Resource" => { "Fn::GetAtt" => [ "QueueKeyResource", "Arn" ] }
          }
        ],
        "Version" => "2012-10-17"
      }
    })
  end

  # it is possible to use sqs managed server side encryption
  def test_it_is_possible_to_use_sqs_managed_server_side_encryption
    queue = nil
    built = stack do
      queue = RubyCdk::SQS::Queue.new(self, "Queue", encryption: :sqs_managed)
    end

    # Changed: no UpdateReplacePolicy and DeletionPolicy are written here (see
    # the header).
    template(built).template_matches(with_format_version(
      "Resources" => {
        "QueueResource" => {
          "Type" => "AWS::SQS::Queue",
          "Properties" => { "SqsManagedSseEnabled" => true }
        }
      }
    ))
    assert_equal :sqs_managed, queue.encryption_type
  end

  # it is possible to disable encryption (unencrypted)
  def test_it_is_possible_to_disable_encryption_unencrypted
    queue = nil
    built = stack do
      queue = RubyCdk::SQS::Queue.new(self, "Queue", encryption: :unencrypted)
    end

    # Changed: no UpdateReplacePolicy and DeletionPolicy are written here (see
    # the header).
    template(built).template_matches(with_format_version(
      "Resources" => {
        "QueueResource" => {
          "Type" => "AWS::SQS::Queue",
          "Properties" => { "SqsManagedSseEnabled" => false }
        }
      }
    ))
    assert_equal :unencrypted, queue.encryption_type
  end

  # encryptionMasterKey is not supported if encryption type SQS_MANAGED is used
  def test_encryption_master_key_is_not_supported_if_encryption_type_sqs_managed_is_used
    error = assert_raises(RubyCdk::UsageError) do
      stack do
        key = RubyCdk::KMS::Key.new(self, "CustomKey")
        RubyCdk::SQS::Queue.new(self, "Queue", encryption: :sqs_managed, encryption_master_key: key)
      end
    end

    assert_match(/'encryption_master_key' is not supported if encryption type 'SQS_MANAGED' is used/, error.message)
  end

  # encryptionType is always KMS, when an encryptionMasterKey is provided
  def test_encryption_type_is_always_kms_when_an_encryption_master_key_is_provided
    # Changed: a key over another mode given is refused here (see the header).
    error = assert_raises(RubyCdk::UsageError) do
      stack do
        key = RubyCdk::KMS::Key.new(self, "CustomKey")
        RubyCdk::SQS::Queue.new(self, "Queue", encryption: :kms_managed, encryption_master_key: key)
      end
    end

    assert_match(/When encryptionMasterKey is provided, always set `encryption: QueueEncryption.KMS`/, error.message)

    # A key with no encryption: given still implies KMS.
    queue = nil
    stack do
      key = RubyCdk::KMS::Key.new(self, "CustomKey")
      queue = RubyCdk::SQS::Queue.new(self, "Queue", encryption_master_key: key)
    end
    assert_equal :kms, queue.encryption_type
  end

  private

  # The origin's testGrant: the statement the principal's policy carries, the
  # queue's ARN as its resource.
  def grant_statement(template, actions)
    template.has_resource_properties("AWS::IAM::Policy", {
      "PolicyDocument" => {
        "Statement" => [ {
          "Action" => actions,
          "Effect" => "Allow",
          "Resource" => { "Fn::GetAtt" => [ "MyQueueResource", "Arn" ] }
        } ],
        "Version" => "2012-10-17"
      },
      "Roles" => [ { "Ref" => "UserResource" } ]
    })
  end
end

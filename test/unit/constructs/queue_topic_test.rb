# frozen_string_literal: true

require "test_helper"
require "ruby_cdk/constructs"
require "ruby_cdk/test"
require "support/core_helpers"

# This tool's own tests of the SQS queue and the SNS topic, what no CDK case
# reaches here (docs/07-testing.md section 10): twice in one stack, the
# unnamed resources, a fifo queue's suffix, the grants to an ARN principal,
# and the customer-managed key of each - the refusals around it, a key given
# by ARN, and the key statements of the grants, in their order.
class ConstructsQueueTopicTest < CoreHelpers::TestCase
  def test_a_queue_used_twice_carries_two_distinct_resources
    app = build_app(env: TEST_ENV)
    stack = RubyCdk::Stack.new(app, "stack") do
      RubyCdk::SQS::Queue.new(self, "Queue", queue_name: "one")
      RubyCdk::SQS::Queue.new(self, "Queue2", queue_name: "two")
    end
    template = RubyCdk::Test.template(stack)

    template.resource_count_is("AWS::SQS::Queue", 2)
    template.has_resource_properties("AWS::SQS::Queue", { "QueueName" => "one" })
    template.has_resource_properties("AWS::SQS::Queue", { "QueueName" => "two" })
  end

  def test_a_fifo_queue_carries_the_suffix_and_the_flag
    built, = build_stack do
      RubyCdk::SQS::Queue.new(self, "Queue", queue_name: "jobs", fifo: true)
    end

    template(built).has_resource_properties("AWS::SQS::Queue", {
      "QueueName" => "jobs.fifo",
      "FifoQueue" => true
    })
  end

  def test_a_queue_without_fifo_drops_the_flag
    built, = build_stack do
      RubyCdk::SQS::Queue.new(self, "Queue", queue_name: "plain", fifo: false)
    end

    template(built).has_resource_properties("AWS::SQS::Queue", {
      "FifoQueue" => RubyCdk::Test.absent()
    })
  end

  def test_a_queue_without_a_name_refers_to_its_resource
    _, queue = build_stack do
      RubyCdk::SQS::Queue.new(self, "Queue")
    end

    assert_equal({ "Ref" => "QueueResource" }, queue.queue_url)
    assert_equal({ "Fn::GetAtt" => [ "QueueResource", "Arn" ] }, queue.arn)
  end

  def test_a_topic_used_twice_carries_two_distinct_resources
    app = build_app(env: TEST_ENV)
    stack = RubyCdk::Stack.new(app, "stack") do
      RubyCdk::SNS::Topic.new(self, "Topic", topic_name: "one")
      RubyCdk::SNS::Topic.new(self, "Topic2", topic_name: "two")
    end
    template = RubyCdk::Test.template(stack)

    template.resource_count_is("AWS::SNS::Topic", 2)
    template.has_resource_properties("AWS::SNS::Topic", { "TopicName" => "one" })
    template.has_resource_properties("AWS::SNS::Topic", { "TopicName" => "two" })
  end

  def test_a_grant_to_an_arn_principal_is_returned_unapplied
    stack, queue = build_stack do
      RubyCdk::SQS::Queue.new(self, "Queue")
    end

    grant = queue.grant_send_messages("arn:aws:iam::111122223333:user/alice")

    refute grant.applied?
    assert_equal "arn:aws:iam::111122223333:user/alice", grant.principal_arn
    RubyCdk::Test.template(stack).resource_count_is("AWS::IAM::Policy", 0)
  end

  def test_bad_names_and_seconds_are_refused
    assert_raises(RubyCdk::UsageError) do
      build_stack { RubyCdk::SQS::Queue.new(self, "Queue", queue_name: 42) }
    end
    assert_raises(RubyCdk::UsageError) do
      build_stack { RubyCdk::SQS::Queue.new(self, "Queue", visibility_timeout: 0) }
    end
    assert_raises(RubyCdk::UsageError) do
      build_stack { RubyCdk::SQS::Queue.new(self, "Queue", retention: -1) }
    end
    assert_raises(RubyCdk::UsageError) do
      build_stack { RubyCdk::SNS::Topic.new(self, "Topic", topic_name: 42) }
    end
  end

  def test_the_encryption_of_a_queue_and_its_refusals
    built, queue = build_stack do
      RubyCdk::SQS::Queue.new(self, "Queue", encryption: :kms, data_key_reuse: 300)
    end

    assert_equal :kms, queue.encryption_type
    assert_equal "QueueKeyResource", queue.encryption_master_key.logical_id
    RubyCdk::Test.template(built).has_resource_properties("AWS::SQS::Queue", {
      "KmsMasterKeyId" => { "Fn::GetAtt" => [ "QueueKeyResource", "Arn" ] },
      "KmsDataKeyReusePeriodSeconds" => 300
    })
    RubyCdk::Test.template(built).has_resource_properties("AWS::KMS::Key", {
      "Description" => "Created by App/Stack/Queue",
      "EnableKeyRotation" => RubyCdk::Test.absent()
    })

    # The reuse period rides along only a KMS mode; another mode ignores it,
    # as the CDK does.
    plain, = build_stack { RubyCdk::SQS::Queue.new(self, "Queue", encryption: :sqs_managed, data_key_reuse: 300) }
    RubyCdk::Test.template(plain).has_resource_properties("AWS::SQS::Queue", {
      "KmsDataKeyReusePeriodSeconds" => RubyCdk::Test.absent(),
      "SqsManagedSseEnabled" => true
    })

    unknown = assert_raises(RubyCdk::UsageError) do
      build_stack { RubyCdk::SQS::Queue.new(self, "Queue", encryption: "KMS") }
    end
    assert_match(/encryption takes :unencrypted, :kms_managed, :kms, :sqs_managed or nil, got "KMS"/, unknown.message)

    reuse = assert_raises(RubyCdk::UsageError) do
      build_stack { RubyCdk::SQS::Queue.new(self, "Queue", encryption: :kms, data_key_reuse: 0) }
    end
    assert_match(/data_key_reuse must be a positive number of seconds or an intrinsic, got 0/, reuse.message)

    changed = assert_raises(RubyCdk::UsageError) do
      build_stack do
        key = RubyCdk::KMS::Key.new(self, "Key")
        RubyCdk::SQS::Queue.new(self, "Queue", encryption: :unencrypted, encryption_master_key: key)
      end
    end
    assert_equal "App/Stack/Queue: encryption_master_key is given with encryption: :unencrypted. " \
      "When encryptionMasterKey is provided, always set `encryption: QueueEncryption.KMS` (encryption: :kms here), " \
      "or leave encryption: out and KMS is implied", changed.message

    kind = assert_raises(RubyCdk::UsageError) do
      build_stack { RubyCdk::SQS::Queue.new(self, "Queue", encryption: :kms, encryption_master_key: 42) }
    end
    assert_equal "App/Stack/Queue: encryption_master_key takes a RubyCdk::KMS::Key, a key ARN or an intrinsic, got 42",
      kind.message
  end

  def test_the_grants_of_a_kms_queue_carry_the_key_s_actions
    built, = build_stack do
      queue = RubyCdk::SQS::Queue.new(self, "Queue", encryption: :kms)
      queue.grant_consume_messages(RubyCdk::IAM::Role.new(self, "Consumer", assumed_by: "lambda.amazonaws.com"))
      queue.grant_send_messages(RubyCdk::IAM::Role.new(self, "Producer", assumed_by: "lambda.amazonaws.com"))
      queue.grant_purge(RubyCdk::IAM::Role.new(self, "Cleaner", assumed_by: "lambda.amazonaws.com"))
    end
    template = RubyCdk::Test.template(built)
    queue_arn = { "Fn::GetAtt" => [ "QueueResource", "Arn" ] }
    key_arn = { "Fn::GetAtt" => [ "QueueKeyResource", "Arn" ] }

    assert_equal [
      { "Action" => RubyCdk::SQS::Queue::CONSUME_ACTIONS, "Effect" => "Allow", "Resource" => queue_arn },
      # One action is written as the string, as the CDK writes a one-element list.
      { "Action" => "kms:Decrypt", "Effect" => "Allow", "Resource" => key_arn }
    ], template.get("Resources.ConsumerDefaultPolicy.Properties.PolicyDocument.Statement").as_array
    assert_equal [
      { "Action" => RubyCdk::SQS::Queue::SEND_ACTIONS, "Effect" => "Allow", "Resource" => queue_arn },
      { "Action" => [ "kms:Decrypt", "kms:Encrypt", "kms:ReEncrypt*", "kms:GenerateDataKey*" ],
        "Effect" => "Allow", "Resource" => key_arn }
    ], template.get("Resources.ProducerDefaultPolicy.Properties.PolicyDocument.Statement").as_array
    # Purge touches no message: nothing is granted on the key.
    assert_equal [
      { "Action" => RubyCdk::SQS::Queue::PURGE_ACTIONS, "Effect" => "Allow", "Resource" => queue_arn }
    ], template.get("Resources.CleanerDefaultPolicy.Properties.PolicyDocument.Statement").as_array
  end

  def test_a_queue_under_the_managed_key_grants_nothing_on_a_key
    built, = build_stack do
      RubyCdk::SQS::Queue.new(self, "Queue", encryption: :kms_managed)
        .grant_send_messages(RubyCdk::IAM::Role.new(self, "Producer", assumed_by: "lambda.amazonaws.com"))
    end

    assert_equal [
      { "Action" => RubyCdk::SQS::Queue::SEND_ACTIONS, "Effect" => "Allow",
        "Resource" => { "Fn::GetAtt" => [ "QueueResource", "Arn" ] } }
    ], RubyCdk::Test.template(built).get("Resources.ProducerDefaultPolicy.Properties.PolicyDocument.Statement").as_array
  end

  def test_a_master_key_given_as_an_arn_is_written_and_granted_on
    arn = "arn:aws:kms:us-east-1:123456789012:key/1234abcd-12ab-34cd-56ef-1234567890ab"
    built, queue = build_stack do
      RubyCdk::SQS::Queue.new(self, "Queue", encryption_master_key: arn).tap do |queue|
        queue.grant_consume_messages(RubyCdk::IAM::Role.new(self, "Consumer", assumed_by: "lambda.amazonaws.com"))
      end
    end
    template = RubyCdk::Test.template(built)

    assert_equal arn, queue.encryption_master_key
    assert_equal :kms, queue.encryption_type
    template.resource_count_is("AWS::KMS::Key", 0)
    template.has_resource_properties("AWS::SQS::Queue", { "KmsMasterKeyId" => arn })
    assert_equal({ "Action" => "kms:Decrypt", "Effect" => "Allow", "Resource" => arn },
      template.get("Resources.ConsumerDefaultPolicy.Properties.PolicyDocument.Statement").as_array.last)
  end

  def test_two_kms_queues_get_a_key_each
    built, = build_stack do
      RubyCdk::SQS::Queue.new(self, "Queue", encryption: :kms)
      RubyCdk::SQS::Queue.new(self, "Queue2", encryption: :kms)
    end
    template = RubyCdk::Test.template(built)

    template.resource_count_is("AWS::KMS::Key", 2)
    template.has_resource_properties("AWS::SQS::Queue", { "KmsMasterKeyId" => { "Fn::GetAtt" => [ "QueueKeyResource", "Arn" ] } })
    template.has_resource_properties("AWS::SQS::Queue", { "KmsMasterKeyId" => { "Fn::GetAtt" => [ "Queue2KeyResource", "Arn" ] } })
  end

  def test_a_topic_with_a_master_key_writes_it_and_grants_on_it
    arn = "arn:aws:kms:us-east-1:123456789012:key/1234abcd-12ab-34cd-56ef-1234567890ab"
    built, topic = build_stack do
      RubyCdk::SNS::Topic.new(self, "Topic", master_key: arn).tap do |topic|
        topic.grant_publish(RubyCdk::IAM::Role.new(self, "Publisher", assumed_by: "lambda.amazonaws.com"))
        topic.grant_subscribe(RubyCdk::IAM::Role.new(self, "Subscriber", assumed_by: "lambda.amazonaws.com"))
      end
    end
    template = RubyCdk::Test.template(built)
    topic_arn = { "Fn::GetAtt" => [ "TopicResource", "TopicArn" ] }

    assert_equal arn, topic.master_key
    template.resource_count_is("AWS::KMS::Key", 0)
    template.has_resource_properties("AWS::SNS::Topic", { "KmsMasterKeyId" => arn })
    # publish: sns:Publish, then the key's actions; subscribe touches no
    # payload, and grants nothing on the key.
    assert_equal [
      { "Action" => "sns:Publish", "Effect" => "Allow", "Resource" => topic_arn },
      { "Action" => [ "kms:Decrypt", "kms:GenerateDataKey*" ], "Effect" => "Allow", "Resource" => arn }
    ], template.get("Resources.PublisherDefaultPolicy.Properties.PolicyDocument.Statement").as_array
    assert_equal [
      { "Action" => "sns:Subscribe", "Effect" => "Allow", "Resource" => topic_arn }
    ], template.get("Resources.SubscriberDefaultPolicy.Properties.PolicyDocument.Statement").as_array

    plain, = build_stack do
      RubyCdk::SNS::Topic.new(self, "Topic").grant_publish(RubyCdk::IAM::Role.new(self, "Publisher", assumed_by: "lambda.amazonaws.com"))
    end
    assert_equal 1, RubyCdk::Test.template(plain).get("Resources.PublisherDefaultPolicy.Properties.PolicyDocument.Statement").as_array.length

    kind = assert_raises(RubyCdk::UsageError) do
      build_stack { RubyCdk::SNS::Topic.new(self, "Topic", master_key: "arn:aws:kms:us-east-1:123456789012:key") }
    end
    assert_match(/master_key: KMS key ARN must be in the format/, kind.message)
  end

  def test_queue_and_topic_logical_ids_and_topic_name
    _, pair = build_stack do
      [ RubyCdk::SQS::Queue.new(self, "Work"), RubyCdk::SNS::Topic.new(self, "Alerts") ]
    end
    queue, topic = pair

    assert_equal "WorkResource", queue.logical_id
    assert_equal "AlertsResource", topic.logical_id
    assert_equal({ "Ref" => "AlertsResource" }, topic.topic_name)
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

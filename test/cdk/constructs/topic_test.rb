# frozen_string_literal: true

# Ported from the AWS CDK.
#
#   Origin:  packages/aws-cdk-lib/aws-sns/test/sns.test.ts, in aws/aws-cdk
#   Commit:  c070afb54b9e4dbddd52a85a21077fe970354985 (main, read on 2026-11-25)
#   Licence: Apache-2.0. The AWS CDK's test scenarios; this file's wording is this repository's.
#
# The origin has 54 test declarations and two test.each tables, of four and
# two rows: 60 cases. Each ported one keeps its name, as a comment above
# the test, and what it expects. What changed to get there:
#
#   - The origin's `new cdk.Stack()` is `stack` here, `Template.fromStack` is
#     `template`.
#   - The logical ID is the ids above the resource joined, never hashed
#     (D-004, D-029): TopicBFC7AF6E is TopicResource, MyTopicB4B3F8BB is
#     MyTopicResource, CustomKey1E6D0D07 is CustomKeyResource.
#   - masterKey is master_key:, a RubyCdk::KMS::Key, a key ARN or an
#     intrinsic.
#
# Changed expectations, stated next to the test:
#
#   - "give publishing permissions": granted to a Role instead of a User (no
#     User construct in this wave); the policy carries Roles where the origin's
#     carries Users, and the topic's ARN is the GetAtt of TopicResource. The
#     same holds for "give publishing permissions with masterKey".
#
# Not ported, with the reason:
#
#   Not ported because this tool does not have the feature:
#   - topic without logging configs omits DeliveryStatusLogging, specify
#     delivery status logging configuration through construct props, add
#     delivery status logging configuration to a topic, and the two success
#     feedback sample rate refusals (outside the range, decimal). No logging
#     configs in this wave.
#   - specify signatureVersion, throw with incorrect signatureVersion, throw
#     error when displayName is too long. No signatureVersion prop here; the
#     display name goes to the service as it is.
#   - specify message retention period in days, the test.each table "throw
#     error if message retention period is invalid value "%s"" (four rows),
#     and throw error when specify messageRetentionPeriodInDays to standard
#     topic. No messageRetentionPeriodInDays prop here.
#   - specify tracingConfig, the test.each table "set fifoThroughputScope to
#     %s" (two rows), and throw error when specify fifoThroughputScope to
#     standard topic. No such props here.
#   - Adds .fifo suffix when no topicName is passed. With no topic_name this
#     tool writes no TopicName, and CloudFormation names the topic at creation;
#     there is no generated physical name to suffix.
#   - can add a policy to the topic, can enforce ssl (two), the
#     TopicPolicy-passed-document and Add-statements cases, Create topic policy
#     and enforce ssl, topic resource policy includes unique SIDs, the two
#     policy validation cases (no actions, no IAM principals), and topic
#     policy should be set if topic as a notifications rule target. This tool
#     grants to identities only; the topic has no policy of its own here, and
#     the enforce-SSL statement arrives with the policy machinery.
#   - give publishing permissions to CfnTopic, give arbitrary set of
#     permissions to CfnTopic, give service principal permissions to publish to
#     CfnTopic (two: plain, and with encryption key). Grants on an L1 resource
#     and to a service principal are not a case here: grants go to the
#     principal's policy through a construct.
#   - give subscribing permissions. grant_subscribe is carried; the case is
#     not among those this file ports.
#   - fromTopicArn (two), the three fromTopicAttributes contentBasedDeduplication
#     cases, fromTopicAttributes keyArn, the two imported-env cases, test
#     metrics, and the two subscription scope cases. Lookups are not in 0.1.0
#     (D-022); there are no metrics or subscriptions here.
#   - Metadata contains propertyAssignment and stack trace with CDK_DEBUG=1,
#     and Metadata does not contain propertyAssignment by default. This tool's
#     templates carry no construct metadata.
#
# Parity: 60 cases in the origin; 13 ported; 47 not ported.

require "test_helper"
require "support/cdk_constructs"

class CdkConstructsTopicTest < CdkConstructs::TestCase
  def test_all_defaults
    built = stack do
      RubyCdk::SNS::Topic.new(self, "MyTopic")
    end

    template(built).resource_count_is("AWS::SNS::Topic", 1)
  end

  def test_specify_topic_name
    built = stack do
      RubyCdk::SNS::Topic.new(self, "MyTopic", topic_name: "topicName")
    end

    template(built).has_resource_properties("AWS::SNS::Topic", {
      "TopicName" => "topicName"
    })
  end

  def test_specify_display_name
    built = stack do
      RubyCdk::SNS::Topic.new(self, "MyTopic", display_name: "displayName")
    end

    template(built).has_resource_properties("AWS::SNS::Topic", {
      "DisplayName" => "displayName"
    })
  end

  def test_specify_display_name_and_topic_name
    built = stack do
      RubyCdk::SNS::Topic.new(self, "MyTopic", display_name: "displayName", topic_name: "topicName")
    end

    template(built).has_resource_properties("AWS::SNS::Topic", {
      "TopicName" => "topicName",
      "DisplayName" => "displayName"
    })
  end

  def test_specify_fifo_without_fifo_suffix_in_topic_name
    built = stack do
      RubyCdk::SNS::Topic.new(self, "MyTopic", fifo: true, topic_name: "topicName")
    end

    template(built).has_resource_properties("AWS::SNS::Topic", {
      "FifoTopic" => true,
      "TopicName" => "topicName.fifo"
    })
  end

  def test_specify_fifo_with_fifo_suffix_in_topic_name
    built = stack do
      RubyCdk::SNS::Topic.new(self, "MyTopic", fifo: true, topic_name: "topicName.fifo")
    end

    template(built).has_resource_properties("AWS::SNS::Topic", {
      "FifoTopic" => true,
      "TopicName" => "topicName.fifo"
    })
  end

  def test_specify_fifo_without_content_based_deduplication
    built = stack do
      RubyCdk::SNS::Topic.new(self, "MyTopic", fifo: true, topic_name: "topicName")
    end

    template(built).has_resource_properties("AWS::SNS::Topic", {
      "FifoTopic" => true,
      "TopicName" => "topicName.fifo"
    })
  end

  def test_specify_fifo_with_content_based_deduplication
    built = stack do
      RubyCdk::SNS::Topic.new(self, "MyTopic",
        content_based_deduplication: true, fifo: true, topic_name: "topicName")
    end

    template(built).has_resource_properties("AWS::SNS::Topic", {
      "ContentBasedDeduplication" => true,
      "FifoTopic" => true,
      "TopicName" => "topicName.fifo"
    })
  end

  def test_throw_with_content_based_deduplication_on_non_fifo_topic
    assert_raises(RubyCdk::UsageError) do
      stack do
        RubyCdk::SNS::Topic.new(self, "MyTopic", content_based_deduplication: true)
      end
    end
  end

  def test_give_publishing_permissions
    # Changed: granted to a Role instead of a User (see the header).
    built = stack do
      topic = RubyCdk::SNS::Topic.new(self, "Topic")
      user = RubyCdk::IAM::Role.new(self, "User", assumed_by: "lambda.amazonaws.com")
      topic.grant_publish(user)
    end

    template(built).has_resource_properties("AWS::IAM::Policy", {
      "PolicyDocument" => {
        "Version" => "2012-10-17",
        "Statement" => [ {
          "Action" => "sns:Publish",
          "Effect" => "Allow",
          # SNS's ARN attribute is TopicArn, not Arn.
          "Resource" => { "Fn::GetAtt" => [ "TopicResource", "TopicArn" ] }
        } ]
      },
      "Roles" => [ { "Ref" => "UserResource" } ]
    })
  end

  # specify kmsMasterKey
  def test_specify_kms_master_key
    built = stack do
      key = RubyCdk::KMS::Key.new(self, "CustomKey")
      RubyCdk::SNS::Topic.new(self, "MyTopic", master_key: key)
    end

    template(built).has_resource_properties("AWS::SNS::Topic", {
      "KmsMasterKeyId" => { "Fn::GetAtt" => [ "CustomKeyResource", "Arn" ] }
    })
  end

  # refer to masterKey
  def test_refer_to_master_key
    key = nil
    topic = nil
    stack do
      key = RubyCdk::KMS::Key.new(self, "CustomKey")
      topic = RubyCdk::SNS::Topic.new(self, "Topic", master_key: key)
    end

    assert_same key, topic.master_key
  end

  # give publishing permissions with masterKey
  def test_give_publishing_permissions_with_master_key
    # Changed: granted to a Role instead of a User (see the header).
    built = stack do
      key = RubyCdk::KMS::Key.new(self, "CustomKey")
      topic = RubyCdk::SNS::Topic.new(self, "Topic", master_key: key)
      user = RubyCdk::IAM::Role.new(self, "User", assumed_by: "lambda.amazonaws.com")
      topic.grant_publish(user)
    end

    template(built).has_resource_properties("AWS::IAM::Policy", {
      "PolicyDocument" => {
        "Version" => "2012-10-17",
        "Statement" => [
          {
            "Action" => "sns:Publish",
            "Effect" => "Allow",
            "Resource" => { "Fn::GetAtt" => [ "TopicResource", "TopicArn" ] }
          },
          {
            "Action" => [ "kms:Decrypt", "kms:GenerateDataKey*" ],
            "Effect" => "Allow",
            "Resource" => { "Fn::GetAtt" => [ "CustomKeyResource", "Arn" ] }
          }
        ]
      },
      "Roles" => [ { "Ref" => "UserResource" } ]
    })
  end
end

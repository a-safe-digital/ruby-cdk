# frozen_string_literal: true

require_relative "../errors"
require_relative "../fn"
require_relative "grant"
require_relative "kms_key"

module RubyCdk
  module SNS
    # An SNS topic: the port of the CDK's Topic (aws-sns/lib/topic.ts), read
    # at commit c070afb54b9e4dbddd52a85a21077fe970354985, Apache-2.0.
    #
    #   RubyCdk::SNS::Topic.new(stack, "Events",
    #     topic_name: "events", display_name: "Domain events")
    #   RubyCdk::SNS::Topic.new(stack, "Events", master_key: key)
    #
    # fifo: true marks the topic FIFO and names it with the .fifo suffix, as
    # the CDK's naming rule does; content_based_deduplication needs a FIFO
    # topic, and is refused on a standard one, as in the CDK. A topic is not a
    # retained type (architecture section 7).
    #
    # Encryption: master_key is the CDK's masterKey (topic.ts:47, 383) - a
    # RubyCdk::KMS::Key, the ARN of a key that exists, or an intrinsic - and
    # KmsMasterKeyId is written with its ARN, and only then. The resource has
    # no managed-SSE property: AWS encrypts a new topic at rest with an
    # SNS-managed key by default, so a topic without a key says nothing.
    #
    # The grants are the CDK's (aws-sns/grants.json and topic-base.ts, at the
    # pinned commit): publish is sns:Publish on the topic's ARN; subscribe is
    # sns:Subscribe, the API call alone, as the CDK grants it. Under a
    # customer-managed key, publish also grants kms:Decrypt and
    # kms:GenerateDataKey* on the key (grants.json, publish.keyActions), a
    # second statement on the same principal's policy; subscribe grants nothing
    # on the key.
    class Topic < Construct
      # The CDK's publish action (topic-base.ts:250).
      PUBLISH_ACTION = "sns:Publish"

      # The CDK's subscribe action (topic-base.ts, grantSubscribe).
      SUBSCRIBE_ACTION = "sns:Subscribe"

      # The key actions of publish (aws-sns/grants.json, publish.keyActions).
      PUBLISH_KEY_ACTIONS = [ "kms:Decrypt", "kms:GenerateDataKey*" ].freeze

      attr_reader :fifo, :master_key

      def initialize(scope, id, topic_name: nil, display_name: nil, fifo: false, content_based_deduplication: false, master_key: nil)
        super(scope, id)
        @fifo = fifo ? true : false
        @topic_name = topic_name.nil? || topic_name.is_a?(String) && !topic_name.empty? ? topic_name :
          raise(UsageError, "#{path}: topic_name must be a non-empty String, got #{topic_name.inspect}")
        if @topic_name && @fifo && !@topic_name.end_with?(".fifo")
          @topic_name = "#{@topic_name}.fifo"
        end
        if content_based_deduplication && !@fifo
          raise UsageError, "#{path}: content_based_deduplication needs a FIFO topic, as in the CDK " \
            "(its ContentBasedDeduplicationNotAllowedOnStandardTopic)"
        end
        @master_key = master_key && KMS.key_reference(master_key, "#{path}: master_key")

        @resource = resource("Resource", "AWS::SNS::Topic",
          TopicName: @topic_name,
          DisplayName: display_name,
          KmsMasterKeyId: @master_key && KMS.key_arn(@master_key),
          FifoTopic: @fifo || nil,
          ContentBasedDeduplication: content_based_deduplication ? true : nil)
      end

      # The logical ID of the AWS::SNS::Topic under this construct, so that the
      # topic can sit in another resource's depends_on:.
      def logical_id
        @resource.logical_id
      end

      # The topic's ARN: SNS's attribute is TopicArn, not Arn.
      def arn
        Fn.get_att(@resource, "TopicArn")
      end

      # The topic's name: the one given, or the Ref of the resource.
      def topic_name
        @topic_name || Fn.ref(@resource)
      end

      # Grants the publish action to the principal (topic-base.ts,
      # grantPublish), and the key's actions under a customer-managed key.
      def grant_publish(principal)
        grant = Constructs::Grant.add_to_principal(principal, [ PUBLISH_ACTION ], [ arn ])
        KMS.grant_on_key(@master_key, principal, PUBLISH_KEY_ACTIONS) if @master_key
        grant
      end

      # Grants the subscribe action (topic-base.ts, grantSubscribe).
      def grant_subscribe(principal)
        Constructs::Grant.add_to_principal(principal, [ SUBSCRIBE_ACTION ], [ arn ])
      end
    end
  end
end

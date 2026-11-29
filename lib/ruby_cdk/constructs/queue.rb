# frozen_string_literal: true

require_relative "../errors"
require_relative "../fn"
require_relative "grant"
require_relative "kms_key"

module RubyCdk
  module SQS
    # An SQS queue: the port of the CDK's Queue (aws-sqs/lib/queue.ts), read
    # at commit c070afb54b9e4dbddd52a85a21077fe970354985, Apache-2.0.
    #
    #   RubyCdk::SQS::Queue.new(stack, "Jobs",
    #     queue_name: "jobs", visibility_timeout: 60, retention: 3_600)
    #   RubyCdk::SQS::Queue.new(stack, "Jobs", encryption: :kms, encryption_master_key: key)
    #
    # fifo: true marks the queue FIFO - the queue name then has to end in
    # .fifo, as SQS requires, and the CDK's own naming rule appends the suffix
    # when it is missing. A queue is not a retained type (architecture
    # section 7): nothing is written where the CDK writes Delete on both
    # policies, because the queue is deleted all the same.
    #
    # Encryption is the CDK's _determineEncryptionProps (queue.ts:458-528),
    # its QueueEncryption as Symbols:
    #
    #   - nothing given: no property is written, as in the CDK, and AWS
    #     encrypts a new queue at rest with an SQS-managed key.
    #   - :unencrypted: SqsManagedSseEnabled false.
    #   - :kms_managed: KmsMasterKeyId alias/aws/sqs, the AWS-managed key.
    #   - :kms: KmsMasterKeyId a customer-managed key's ARN - the one given as
    #     encryption_master_key (a RubyCdk::KMS::Key, a key ARN or an
    #     intrinsic), or else a key created under the queue, id Key, described
    #     "Created by <the queue's path>".
    #   - :sqs_managed: SqsManagedSseEnabled true.
    #
    # data_key_reuse is the seconds of KmsDataKeyReusePeriodSeconds beside
    # either KMS mode. A master key with :sqs_managed is refused, as in the
    # CDK. A master key with no encryption: implies :kms, as in the CDK. A
    # master key with another mode given the CDK switches to KMS and annotates
    # a warning (queue.ts:469-478); constructs write no annotations here, so
    # that is refused with the CDK's advice in the message. encryption_type is
    # the mode in the end.
    #
    # The grants are the CDK's (aws-sqs/grants.json and queue-base.ts, at the
    # pinned commit): consume is ReceiveMessage, ChangeMessageVisibility,
    # GetQueueUrl, DeleteMessage and GetQueueAttributes; send is SendMessage,
    # GetQueueAttributes and GetQueueUrl; purge is PurgeQueue,
    # GetQueueAttributes and GetQueueUrl; and grant takes any actions given.
    # All on the queue's ARN, to the principal's own policy - the CDK's
    # QueuePolicy exists for principals that cannot carry a statement, which is
    # not a case here. Under a customer-managed key, consume also grants
    # kms:Decrypt on the key and send kms:Decrypt, kms:Encrypt, kms:ReEncrypt*
    # and kms:GenerateDataKey* (grants.json, keyActions), a second statement on
    # the same policy; purge grants nothing on the key.
    class Queue < Construct
      # The CDK's consume actions, in its order (queue-base.ts, its grant test).
      CONSUME_ACTIONS = [
        "sqs:ReceiveMessage", "sqs:ChangeMessageVisibility", "sqs:GetQueueUrl",
        "sqs:DeleteMessage", "sqs:GetQueueAttributes"
      ].freeze

      # The CDK's send actions, in its order.
      SEND_ACTIONS = [ "sqs:SendMessage", "sqs:GetQueueAttributes", "sqs:GetQueueUrl" ].freeze

      # The CDK's purge actions, in its order.
      PURGE_ACTIONS = [ "sqs:PurgeQueue", "sqs:GetQueueAttributes", "sqs:GetQueueUrl" ].freeze

      # The key actions of the two grants (aws-sqs/grants.json,
      # consumeMessages.keyActions and sendMessages.keyActions).
      CONSUME_KEY_ACTIONS = [ "kms:Decrypt" ].freeze
      SEND_KEY_ACTIONS = [ "kms:Decrypt", "kms:Encrypt", "kms:ReEncrypt*", "kms:GenerateDataKey*" ].freeze

      # The CDK's managed key, by its alias (queue.ts:497).
      MANAGED_KEY_ALIAS = "alias/aws/sqs"

      ENCRYPTIONS = %i[unencrypted kms_managed kms sqs_managed].freeze
      private_constant :ENCRYPTIONS

      attr_reader :fifo, :encryption_type, :encryption_master_key

      def initialize(scope, id, queue_name: nil, fifo: false, visibility_timeout: nil, retention: nil,
        encryption: nil, encryption_master_key: nil, data_key_reuse: nil)
        super(scope, id)
        @fifo = fifo ? true : false
        @queue_name = queue_name.nil? || queue_name.is_a?(String) && !queue_name.empty? ? queue_name :
          raise(UsageError, "#{path}: queue_name must be a non-empty String, got #{queue_name.inspect}")
        if @queue_name && @fifo && !@queue_name.end_with?(".fifo")
          @queue_name = "#{@queue_name}.fifo"
        end

        master_key = encryption_master_key && KMS.key_reference(encryption_master_key, "#{path}: encryption_master_key")
        @encryption_type, @encryption_master_key, encryption_props =
          encryption_settings(encryption, master_key, valid_seconds(data_key_reuse, "data_key_reuse"))

        @resource = resource("Resource", "AWS::SQS::Queue",
          QueueName: @queue_name,
          FifoQueue: @fifo || nil,
          **encryption_props,
          VisibilityTimeout: valid_seconds(visibility_timeout, "visibility_timeout"),
          MessageRetentionPeriod: valid_seconds(retention, "retention"))
      end

      # The logical ID of the AWS::SQS::Queue under this construct, so that the
      # queue can sit in another resource's depends_on:.
      def logical_id
        @resource.logical_id
      end

      # The queue's ARN.
      def arn
        Fn.get_att(@resource, "Arn")
      end

      # The queue's URL, the Ref of the resource, as the CDK's queueUrl.
      def queue_url
        Fn.ref(@resource)
      end

      # Grants the consume actions to the principal (queue-base.ts,
      # grantConsumeMessages), and the key's decrypt under a customer-managed
      # key.
      def grant_consume_messages(principal)
        grant = Constructs::Grant.add_to_principal(principal, CONSUME_ACTIONS, [ arn ])
        KMS.grant_on_key(@encryption_master_key, principal, CONSUME_KEY_ACTIONS) if @encryption_master_key
        grant
      end

      # Grants the send actions (queue-base.ts, grantSendMessages), and the
      # key's actions under a customer-managed key.
      def grant_send_messages(principal)
        grant = Constructs::Grant.add_to_principal(principal, SEND_ACTIONS, [ arn ])
        KMS.grant_on_key(@encryption_master_key, principal, SEND_KEY_ACTIONS) if @encryption_master_key
        grant
      end

      # Grants the purge actions (queue-base.ts, grantPurge).
      def grant_purge(principal)
        Constructs::Grant.add_to_principal(principal, PURGE_ACTIONS, [ arn ])
      end

      # Grants the actions given (queue-base.ts, grant).
      def grant(principal, *actions)
        Constructs::Grant.add_to_principal(principal, actions, [ arn ])
      end

      private

      # Seconds on the wire, as the CDK writes Duration.seconds there. An
      # intrinsic - Fn.ref of a parameter - passes through; only a plain value
      # is checked here.
      def valid_seconds(value, what)
        return nil if value.nil?
        return value if value.is_a?(Integer) && value.positive?
        return value if value.is_a?(Hash)

        raise UsageError, "#{path}: #{what} must be a positive number of seconds or an intrinsic, got #{value.inspect}"
      end

      def valid_encryption(value)
        return nil if value.nil?
        return value if ENCRYPTIONS.include?(value)

        raise UsageError, "#{path}: encryption takes :unencrypted, :kms_managed, :kms, :sqs_managed or nil, got #{value.inspect}"
      end

      # The port of _determineEncryptionProps (queue.ts:458-528). Answers
      # [the mode, the master key, the properties to write].
      def encryption_settings(encryption, master_key, data_key_reuse)
        encryption = valid_encryption(encryption)
        if encryption == :sqs_managed && master_key
          raise UsageError, "#{path}: 'encryption_master_key' is not supported if encryption type 'SQS_MANAGED' is used"
        end
        if encryption != :kms && master_key
          if encryption
            raise UsageError, "#{path}: encryption_master_key is given with encryption: #{encryption.inspect}. " \
              "When encryptionMasterKey is provided, always set `encryption: QueueEncryption.KMS` (encryption: :kms here), " \
              "or leave encryption: out and KMS is implied"
          end
          encryption = :kms
        end
        return [ nil, nil, {} ] unless encryption

        case encryption
        when :unencrypted
          [ encryption, nil, { "SqsManagedSseEnabled" => false } ]
        when :kms_managed
          [ encryption, nil, { "KmsMasterKeyId" => MANAGED_KEY_ALIAS, "KmsDataKeyReusePeriodSeconds" => data_key_reuse } ]
        when :kms
          master_key ||= KMS::Key.new(self, "Key", description: "Created by #{path}")
          [ encryption, master_key, { "KmsMasterKeyId" => KMS.key_arn(master_key), "KmsDataKeyReusePeriodSeconds" => data_key_reuse } ]
        when :sqs_managed
          [ encryption, nil, { "SqsManagedSseEnabled" => true } ]
        end
      end
    end
  end
end

# frozen_string_literal: true

require_relative "../errors"
require_relative "../fn"
require_relative "grant"
require_relative "kms_key"

module RubyCdk
  module S3
    # An S3 bucket: the port of the CDK's Bucket (aws-s3/lib/bucket.ts), read
    # at commit c070afb54b9e4dbddd52a85a21077fe970354985, Apache-2.0.
    #
    #   RubyCdk::S3::Bucket.new(stack, "Images",
    #     versioned: true, bucket_name: "my-images-1a2b3c4d")
    #   RubyCdk::S3::Bucket.new(stack, "Images", encryption: :kms, encryption_key: key)
    #
    # Defaults, and where they differ from the CDK (architecture section 7
    # wins; both rows are listed in section 21):
    #
    #   - Public access is blocked on all four settings, written out. The CDK
    #     writes no PublicAccessBlockConfiguration and leans on S3's
    #     account-level default (bucket.ts, setDefaultPublicAccessBlockConfig:
    #     "this is already the case as an s3 default in aws"); here the four
    #     settings travel with the template, so the bucket is private wherever
    #     it lands. public_access_block: false writes all four as false, and a
    #     Hash fills its missing keys with true, as the CDK's
    #     S3_PUBLIC_ACCESS_BLOCKED_BY_DEFAULT behaviour does.
    #   - Encryption is on: ServerSideEncryptionConfiguration with AES256
    #     (S3_MANAGED) is written out. The CDK writes no BucketEncryption,
    #     because S3 applies SSE-S3 to every bucket without a rule (bucket.ts,
    #     parseEncryption: UNENCRYPTED is its default); the written rule is the
    #     same encryption, stated. encryption: :kms_managed writes aws:kms with
    #     the AWS-managed key, as KMS_MANAGED does; encryption: nil leaves the
    #     key out entirely.
    #   - The bucket is a retained type (architecture section 7), which the
    #     synthesis gives every AWS::S3::Bucket, as the CDK's
    #     applyRemovalPolicy does.
    #
    # Customer-managed encryption is the CDK's KMS mode (bucket.ts:2873-2892,
    # parseEncryption): encryption: :kms writes aws:kms with the key's ARN in
    # KMSMasterKeyID. encryption_key is a RubyCdk::KMS::Key, the ARN of a key
    # that exists, or an intrinsic; with none given a key is created under the
    # bucket, id Key, described "Created by <the bucket's path>" and with
    # rotation on, as the CDK's. A key given with no encryption: implies :kms,
    # as in the CDK - and a key given with any other mode is refused, as the
    # CDK refuses it (EncryptionkeySpecified). bucketKeyEnabled and the DSSE
    # modes are not carried.
    #
    # The grants are the CDK's read and readWrite (aws-s3/lib/bucket-grants.ts
    # and perms.ts, at the same commit): read is s3:GetObject*, s3:GetBucket*
    # and s3:List* on the bucket ARN and on the objects' ARN; read_write adds
    # the delete and put actions. On a bucket encrypted with a customer-managed
    # key, each also grants the key's actions on the key's ARN, a second
    # statement on the same principal's policy: read adds kms:Decrypt and
    # kms:DescribeKey (KEY_READ_ACTIONS), read_write those and the write set,
    # kms:Encrypt, kms:ReEncrypt* and kms:GenerateDataKey* (KEY_WRITE_ACTIONS,
    # its kms:Decrypt already in the read set), as the CDK's grantOnKey does
    # (BucketBase#grantOnKey, bucket.ts:675-679; bucket-grants.ts:52-54 and
    # 177-183). A bucket under :kms_managed has no key to grant on: its
    # principals need aws/s3's key already.
    class Bucket < Construct
      # The four settings, all true, as the CDK's BlockPublicAccess.BLOCK_ALL.
      PUBLIC_ACCESS_BLOCK = {
        "BlockPublicAcls" => true,
        "BlockPublicPolicy" => true,
        "IgnorePublicAcls" => true,
        "RestrictPublicBuckets" => true
      }.freeze

      # The CDK's read actions for a bucket and its objects
      # (aws-s3/lib/perms.ts, BUCKET_READ_ACTIONS).
      READ_ACTIONS = [ "s3:GetObject*", "s3:GetBucket*", "s3:List*" ].freeze

      # The read plus delete and put actions of readWrite, in the CDK's order:
      # BUCKET_READ_ACTIONS, then BUCKET_DELETE_ACTIONS and the put actions of
      # S3_GRANT_WRITE_WITHOUT_ACL (perms.ts, BUCKET_PUT_ACTIONS).
      READ_WRITE_ACTIONS = [
        "s3:GetObject*", "s3:GetBucket*", "s3:List*",
        "s3:DeleteObject*",
        "s3:PutObject", "s3:PutObjectLegalHold", "s3:PutObjectRetention",
        "s3:PutObjectTagging", "s3:PutObjectVersionTagging", "s3:Abort*"
      ].freeze

      # The CDK's key actions of a KMS-encrypted bucket (perms.ts,
      # KEY_READ_ACTIONS): what read grants on the key.
      KEY_READ_ACTIONS = [ "kms:Decrypt", "kms:DescribeKey" ].freeze

      # perms.ts, KEY_WRITE_ACTIONS: the write set, with the Decrypt that
      # multipart uploads need.
      KEY_WRITE_ACTIONS = [ "kms:Encrypt", "kms:ReEncrypt*", "kms:GenerateDataKey*", "kms:Decrypt" ].freeze

      # readWrite's key actions: the two lists without a repeat, first
      # occurrences kept (bucket-grants.ts:177-183).
      KEY_READ_WRITE_ACTIONS = (KEY_READ_ACTIONS + KEY_WRITE_ACTIONS).uniq.freeze

      # What encryption: is when it is not given (bucket.ts:2827-2831 picks
      # KMS for a key and UNENCRYPTED otherwise; section 7 makes SSE-S3 the
      # written default here).
      DEFAULT_ENCRYPTION = :s3_managed

      # Stands for an encryption: that was not given, which nil is not: nil is
      # UNENCRYPTED, the rule left out.
      UNSET = Object.new.freeze
      private_constant :UNSET

      ENCRYPTION_NAMES = { nil => "UNENCRYPTED", s3_managed: "S3_MANAGED", kms_managed: "KMS_MANAGED", kms: "KMS" }.freeze
      private_constant :ENCRYPTION_NAMES

      attr_reader :encryption, :public_access_block, :encryption_key

      def initialize(scope, id, bucket_name: nil, versioned: false, encryption: UNSET, encryption_key: nil, public_access_block: nil)
        super(scope, id)
        @encryption_key = encryption_key && KMS.key_reference(encryption_key, "#{path}: encryption_key")
        @encryption, @encryption_key = parse_encryption(encryption, @encryption_key)
        @bucket_name = valid_bucket_name(bucket_name)
        @public_access_block = public_access_settings(public_access_block)

        @resource = resource("Resource", "AWS::S3::Bucket",
          BucketName: @bucket_name,
          BucketEncryption: encryption_property,
          VersioningConfiguration: versioned ? { "Status" => "Enabled" } : nil,
          PublicAccessBlockConfiguration: @public_access_block)
      end

      # The logical ID of the AWS::S3::Bucket under this construct, so that the
      # bucket can sit in another resource's depends_on:.
      def logical_id
        @resource.logical_id
      end

      # The bucket's ARN.
      def arn
        Fn.get_att(@resource, "Arn")
      end

      # The bucket's name: the one given, or the Ref of the resource.
      def bucket_name
        @bucket_name || Fn.ref(@resource)
      end

      # The ARN of the bucket's objects under key_pattern, as the CDK's
      # arnForObjects: the bucket ARN, then the pattern.
      def objects_arn(key_pattern = "*")
        unless key_pattern.is_a?(String) && !key_pattern.empty?
          raise UsageError, "#{path}: objects_arn takes a key pattern String, got #{key_pattern.inspect}"
        end

        Fn.join("", [ arn, "/#{key_pattern}" ])
      end

      # Grants read on the bucket and its contents to the principal: the CDK's
      # grantRead (bucket-grants.ts, read). An IAM::Role carries the statement
      # on its own policy; a principal named by ARN gets the Grant back
      # unapplied. Under a customer-managed key, the key's read actions are
      # granted the same way, after it.
      def grant_read(principal, objects_key_pattern: "*")
        grant = Constructs::Grant.add_to_principal(principal, READ_ACTIONS, [ arn, objects_arn(objects_key_pattern) ])
        KMS.grant_on_key(@encryption_key, principal, KEY_READ_ACTIONS) if @encryption_key
        grant
      end

      # Grants read and write: the CDK's grantReadWrite (bucket-grants.ts,
      # readWrite, with the put actions its S3_GRANT_WRITE_WITHOUT_ACL flag
      # enables). Under a customer-managed key, the key's read and write
      # actions are granted the same way, after it.
      def grant_read_write(principal, objects_key_pattern: "*")
        grant = Constructs::Grant.add_to_principal(principal, READ_WRITE_ACTIONS, [ arn, objects_arn(objects_key_pattern) ])
        KMS.grant_on_key(@encryption_key, principal, KEY_READ_WRITE_ACTIONS) if @encryption_key
        grant
      end

      private

      # The mode when encryption: was given, else nil.
      def valid_encryption(value)
        return value if value.nil? || %i[s3_managed kms_managed kms].include?(value)

        raise UsageError, "#{path}: encryption takes :s3_managed, :kms_managed, :kms or nil, got #{value.inspect}"
      end

      # The port of parseEncryption (bucket.ts:2823-2955) over the modes this
      # tool carries. Answers [the mode, the key]. The CDK's default is KMS
      # for a key and UNENCRYPTED otherwise; here a bucket built without
      # either is SSE-S3 (section 7), and a key still implies KMS.
      def parse_encryption(encryption, key)
        encryption = encryption.equal?(UNSET) ? (key ? :kms : DEFAULT_ENCRYPTION) : valid_encryption(encryption)
        if encryption != :kms && key
          raise UsageError, "#{path}: encryption_key is specified, so 'encryption' must be set to KMS or DSSE " \
            "(value: #{ENCRYPTION_NAMES.fetch(encryption)})"
        end

        key ||= KMS::Key.new(self, "Key", description: "Created by #{path}", enable_key_rotation: true) if encryption == :kms
        [ encryption, key ]
      end

      # S3's own rules for a bucket name, as the CDK validates them
      # (bucket.ts, _validateBucketName, read at the commit in the header):
      # 3 to 63 characters, lower-case letters, digits, dots and hyphens,
      # starting and ending with a letter or a digit, no period next to a dash
      # and no consecutive periods, and no name that resembles an IP address.
      def valid_bucket_name(name)
        return nil if name.nil?
        unless name.is_a?(String) && !name.empty?
          raise UsageError, "#{path}: the bucket name must be a String, got #{name.inspect}"
        end

        errors = bucket_name_errors(name)
        return name if errors.empty?

        raise UsageError, "Invalid S3 bucket name (value: #{name})#{errors.map { |error| "\n  #{error}" }.join}"
      end

      # The CDK's rule list, with its own words and offsets.
      def bucket_name_errors(name)
        errors = []
        errors << "Bucket name must be at least 3 and no more than 63 characters" if name.length < 3 || name.length > 63
        if (offset = name.index(/[^a-z0-9.-]/))
          errors << "Bucket name must only contain lowercase characters and the symbols, period (.) and dash (-) (offset: #{offset})"
        end
        errors << "Bucket name must start with a lowercase character or number (offset: 0)" unless name.match?(/\A[a-z0-9]/)
        errors << "Bucket name must end with a lowercase character or number (offset: #{name.length - 1})" unless name.match?(/[a-z0-9]\z/)
        if (offset = name.index(/\.-|-\.|\.\./))
          errors << "Bucket name must not have dash next to period, or period next to dash, or consecutive periods (offset: #{offset})"
        end
        errors << "Bucket name must not resemble an IP address" if name.match?(/\A\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}\z/)
        errors
      end

      def public_access_settings(value)
        case value
        when nil then PUBLIC_ACCESS_BLOCK.dup
        when false then PUBLIC_ACCESS_BLOCK.to_h { |key, _| [ key, false ] }
        when true then PUBLIC_ACCESS_BLOCK.dup
        when Hash
          PUBLIC_ACCESS_BLOCK.to_h { |key, default| [ key, value.key?(key) ? value[key] : default ] }
        else
          raise UsageError, "#{path}: public_access_block takes true, false or a Hash of the four settings, got #{value.inspect}"
        end
      end

      # The CDK's rendering per mode (bucket.ts, parseEncryption): SSE-S3 is
      # the AES256 algorithm, KMS_MANAGED the aws:kms one with the AWS-managed
      # key, KMS the aws:kms one with the customer-managed key's ARN beside it
      # (bucket.ts:2879-2890), and nothing is written when encryption is nil.
      def encryption_property
        return nil if @encryption.nil?

        algorithm = @encryption == :s3_managed ? "AES256" : "aws:kms"
        by_default = { "SSEAlgorithm" => algorithm }
        by_default = { "KMSMasterKeyID" => KMS.key_arn(@encryption_key), "SSEAlgorithm" => algorithm } if @encryption == :kms
        {
          "ServerSideEncryptionConfiguration" => [
            { "ServerSideEncryptionByDefault" => by_default }
          ]
        }
      end
    end
  end
end

# frozen_string_literal: true

require_relative "../errors"
require_relative "../fn"

module RubyCdk
  module KMS
    # A KMS key alias: the port of the CDK's Alias (aws-kms/lib/alias.ts), read
    # at commit c070afb54b9e4dbddd52a85a21077fe970354985, Apache-2.0.
    #
    #   key.add_alias("prod/session")
    #   RubyCdk::KMS::Alias.new(stack, "Alias", alias_name: "prod/session",
    #     target_key: "arn:aws:kms:us-east-1:123456789012:key/1234abcd-12ab-34cd-56ef-1234567890ab")
    #
    # The name follows the CDK's rules (alias.ts:341-359): "alias/" is put in
    # front when it is missing, something has to follow it, "alias/aws/" is
    # reserved, and the name is 1 to 256 characters of letters, digits, ":",
    # "/", "_" and "-". TargetKeyId is the key's ARN (alias.ts:384-387):
    # target_key is a KMS::Key, a key ARN or an intrinsic. The alias is deleted
    # with the stack, as in the CDK: AWS::KMS::Alias is not one of the types
    # the CDK retains.
    #
    # Not here: Alias.fromAliasAttributes and Alias.fromAliasName, the two
    # imports (D-022), and removalPolicy on the alias.
    class Alias < Construct
      REQUIRED_PREFIX = "alias/"

      DISALLOWED_PREFIX = "#{REQUIRED_PREFIX}aws/"

      # The CDK's /^[a-zA-Z0-9:/_-]{1,256}$/, with the strict anchor.
      NAME_PATTERN = %r{\A[a-zA-Z0-9:/_-]{1,256}\z}

      attr_reader :alias_name

      def initialize(scope, id, alias_name:, target_key:)
        super(scope, id)
        @alias_name = self.class.name_of(alias_name, path)
        @target_key = KMS.key_reference(target_key, "#{path}: target_key")

        @resource = resource("Resource", "AWS::KMS::Alias",
          AliasName: @alias_name,
          TargetKeyId: KMS.key_arn(@target_key))
      end

      # The logical ID of the AWS::KMS::Alias under this construct.
      def logical_id
        @resource.logical_id
      end

      # The ARN of the alias (alias.ts:104-110): arn:<partition>:kms:<region>:
      # <account>:<alias name>. One Fn::Sub over CloudFormation's pseudo
      # parameters, so it works in a stack with no concrete env.
      def alias_arn
        Fn.sub("arn:${AWS::Partition}:kms:${AWS::Region}:${AWS::AccountId}:${AliasName}",
          "AliasName" => @alias_name)
      end

      # The name as it is written (alias.ts:342-359): the prefix in front when
      # missing, then the three refusals, in the CDK's order and with its
      # words.
      def self.name_of(name, where)
        unless name.is_a?(String)
          raise UsageError, "#{where}: the alias name must be a String, got #{name.inspect}"
        end

        name = "#{REQUIRED_PREFIX}#{name}" unless name.start_with?(REQUIRED_PREFIX)
        if name == REQUIRED_PREFIX
          raise UsageError, "#{where}: Alias must include a value after \"#{REQUIRED_PREFIX}\": #{name}"
        end
        if name.downcase.start_with?(DISALLOWED_PREFIX)
          raise UsageError, "#{where}: Alias cannot start with #{DISALLOWED_PREFIX}: #{name}"
        end
        unless NAME_PATTERN.match?(name)
          raise UsageError, "#{where}: Alias name must be between 1 and 256 characters in a-zA-Z0-9:/_-"
        end

        name
      end

      # The construct id of an alias a key adds after its first. The CDK's is
      # "Alias" and the alias name (key.ts:172), which cannot be an id here: an
      # id holds no "/" or ":". The name behind alias/ is spelled as a logical
      # ID is spelled elsewhere in this tool, each word capitalized: alias/xoo
      # is AliasXoo, and so is a bare xoo, the same alias.
      def self.id_for(name)
        "Alias#{name.delete_prefix(REQUIRED_PREFIX).split(/[^A-Za-z0-9]+/).map(&:capitalize).join}"
      end
    end
  end
end

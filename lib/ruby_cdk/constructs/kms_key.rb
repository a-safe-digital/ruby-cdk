# frozen_string_literal: true

require_relative "../errors"
require_relative "../fn"
require_relative "../lazy"
require_relative "grant"
require_relative "policy_statement"
require_relative "kms_alias"

module RubyCdk
  module KMS
    # What the constructs take for a key - S3::Bucket's encryption_key:,
    # SQS::Queue's encryption_master_key:, SNS::Topic's master_key: and
    # DynamoDB::Table's encryption_key: - checked here once: a Key of this app,
    # the ARN of a key that exists (the CDK's Key.fromKeyArn, key.ts:606-621),
    # or an intrinsic that resolves to one. Answers the key as it was given.
    #
    # An ARN is a reference and nothing else: it enters no tree, is looked up
    # nowhere (D-022) and has no policy to write to, which is why the grants
    # below go to the principal's own policy for it, as the CDK's do for an
    # imported key (key.ts:616-619).
    module_function

    def key_reference(value, where)
      return value if value.is_a?(Key)
      return key_arn_string(value, where) if value.is_a?(String)
      return value if value.is_a?(Hash)

      Kernel.raise UsageError, "#{where} takes a RubyCdk::KMS::Key, a key ARN or an intrinsic, got #{value.inspect}"
    end

    # The ARN a key reference stands for.
    def key_arn(key)
      key.is_a?(Key) ? key.key_arn : key
    end

    # Grants the actions on the key to the principal, on the principal's own
    # policy (Grant.add_to_principal): what a construct's grant_* does with the
    # key it was given, the CDK's `key.grant(grantee, ...actions)`
    # (key-grants.ts:43-82) on a key and a principal of one account.
    def grant_on_key(key, principal, actions)
      Constructs::Grant.add_to_principal(principal, actions, [ key_arn(key) ])
    end

    # The CDK's one check on the ARN of an imported key (key.ts:606-610):
    # splitArn with a slash resource name (core/lib/arn.ts:235-308) has to
    # find a resource name behind the slash, and the partition is required
    # (arn.ts:433-435). The slash form alone is taken, the one the message
    # names: KMS issues no other.
    def key_arn_string(arn, where)
      parts = arn.split(":", 6)
      name = parts[5]&.split("/", 2)&.at(1)
      unless arn.start_with?("arn:") && parts.length == 6 && !parts[1].empty? && name && !name.empty?
        Kernel.raise UsageError, "#{where}: KMS key ARN must be in the format 'arn:<partition>:kms:<region>:<account>:key/<keyId>', " \
          "got: '#{arn}'"
      end

      arn
    end
    private_class_method :key_arn_string

    # A KMS key: the port of the CDK's Key (aws-kms/lib/key.ts), read at
    # commit c070afb54b9e4dbddd52a85a21077fe970354985, Apache-2.0.
    #
    #   RubyCdk::KMS::Key.new(stack, "Key", description: "Session secrets", enable_key_rotation: true)
    #   RubyCdk::KMS::Key.new(stack, "Key", alias_name: "prod/session")
    #   key.grant_encrypt_decrypt(role)
    #
    # The key policy is the CDK's default: one statement giving the account's
    # root kms:* on everything (addDefaultAdminPolicy, key.ts:906-912), the
    # statement the KMS API and console start a key with, through which the
    # account's IAM policies delegate access to the key. That is what the CDK
    # writes with its defaultKeyPolicies flag, the default of CDK v2
    # (cx-api/lib/features.ts:282-302); the flag and the deprecated
    # trustAccountIdentities prop behind it are not options here. policy:
    # replaces the default with the statements given; add_to_resource_policy
    # appends one later. The policy is resolved at synthesis, and a statement
    # without an action, a principal or a resource fails it with the CDK's
    # words (aws-iam/lib/policy-statement.ts:547-571).
    #
    # The root principal is written over CloudFormation's pseudo parameters,
    # Fn::Join of AWS::Partition and AWS::AccountId, as the CDK writes it in a
    # stack without a concrete env (its "default key" case); the CDK writes
    # the literal account when the stack's env names it. CloudFormation
    # resolves the same ARN in the stack's account.
    #
    # key_spec and key_usage take the CDK's KeySpec and KeyUsage names as a
    # Symbol (key_spec: :rsa_4096, key_usage: :sign_verify) or as the name
    # itself; the defaults are SYMMETRIC_DEFAULT and ENCRYPT_DECRYPT, and the
    # CDK's table of the specs each usage refuses is kept (key.ts:755-809) -
    # with the CDK's own bounds: rotation periods are checked against 90 and
    # 2560 days in a message that says 2650 (key.ts:825-826).
    #
    # alias_name is the CDK's alias prop (key.ts:882-884): the first alias of
    # the key, an AWS::KMS::Alias under it; add_alias adds more. admins are
    # roles granted the key's admin actions (key.ts:880, grantAdmin) - IAM::Role
    # alone, since a grant here goes to an identity's own policy and never to
    # the key's.
    #
    # The grants are the CDK's (key-grants.ts and private/perms.ts), each one
    # statement of the actions on the key's ARN, on the principal's own policy
    # through Grant.add_to_principal: grant_decrypt, grant_encrypt,
    # grant_encrypt_decrypt, grant_sign, grant_verify, grant_sign_verify,
    # grant_generate_mac, grant_verify_mac, grant_admin, and grant for any
    # actions. The CDK's grant writes the principal's policy when the principal
    # is of the key's account and the key's own policy otherwise
    # (Grant.addToPrincipalOrResource, key-grants.ts:72-73); here it is always
    # the principal's (architecture section 21, the grant mechanics row).
    #
    # AWS::KMS::Key is one of the retained types (architecture section 7):
    # synthesis gives it RetainExceptOnCreate and Retain, as it gives every
    # AWS::KMS::Key, and the construct writes no deletion policy of its own.
    #
    # Not here: Key.fromLookup (D-022), Key.fromCfnKey, removalPolicy (the L1
    # resource's deletion_policy: is the way to write one), the grant methods
    # of an Alias over the key it names, and the resource-policy side of a
    # grant to a principal of another account or a service.
    class Key < Construct
      # The CDK's KeySpec names (key.ts:288-410), as CloudFormation takes them.
      KEY_SPECS = %w[
        SYMMETRIC_DEFAULT
        RSA_2048
        RSA_3072
        RSA_4096
        ECC_NIST_P256
        ECC_NIST_P384
        ECC_NIST_P521
        ECC_SECG_P256K1
        HMAC_224
        HMAC_256
        HMAC_384
        HMAC_512
        SM2
        ML_DSA_44
        ML_DSA_65
        ML_DSA_87
        ECC_NIST_EDWARDS25519
      ].freeze

      # The CDK's KeyUsage names (key.ts:415-435).
      KEY_USAGES = %w[ ENCRYPT_DECRYPT SIGN_VERIFY GENERATE_VERIFY_MAC KEY_AGREEMENT ].freeze

      DEFAULT_KEY_SPEC = "SYMMETRIC_DEFAULT"
      DEFAULT_KEY_USAGE = "ENCRYPT_DECRYPT"

      # The specs each usage refuses (key.ts:755-804).
      DENIED_SPECS = {
        "ENCRYPT_DECRYPT" => %w[
          ECC_NIST_P256 ECC_NIST_P384 ECC_NIST_P521 ECC_SECG_P256K1
          HMAC_224 HMAC_256 HMAC_384 HMAC_512 ML_DSA_44 ML_DSA_65 ML_DSA_87
        ],
        "SIGN_VERIFY" => %w[ SYMMETRIC_DEFAULT HMAC_224 HMAC_256 HMAC_384 HMAC_512 ],
        "GENERATE_VERIFY_MAC" => %w[
          RSA_2048 RSA_3072 RSA_4096 ECC_NIST_P256 ECC_NIST_P384 ECC_NIST_P521 ECC_SECG_P256K1
          SYMMETRIC_DEFAULT SM2 ML_DSA_44 ML_DSA_65 ML_DSA_87
        ],
        "KEY_AGREEMENT" => %w[
          SYMMETRIC_DEFAULT RSA_2048 RSA_3072 RSA_4096 ECC_SECG_P256K1
          HMAC_224 HMAC_256 HMAC_384 HMAC_512 ML_DSA_44 ML_DSA_65 ML_DSA_87
        ]
      }.freeze

      # The CDK's action sets (aws-kms/lib/private/perms.ts).
      ADMIN_ACTIONS = %w[
        kms:Create* kms:Describe* kms:Enable* kms:List* kms:Put* kms:Update* kms:Revoke* kms:Disable*
        kms:Get* kms:Delete* kms:TagResource kms:UntagResource kms:ScheduleKeyDeletion kms:CancelKeyDeletion
      ].freeze

      ENCRYPT_ACTIONS = %w[ kms:Encrypt kms:ReEncrypt* kms:GenerateDataKey* ].freeze
      DECRYPT_ACTIONS = %w[ kms:Decrypt ].freeze
      SIGN_ACTIONS = %w[ kms:Sign ].freeze
      VERIFY_ACTIONS = %w[ kms:Verify ].freeze
      GENERATE_MAC_ACTIONS = %w[ kms:GenerateMac ].freeze
      VERIFY_MAC_ACTIONS = %w[ kms:VerifyMac ].freeze

      # The CDK's bounds (key.ts:825-826, 859).
      MIN_ROTATION_PERIOD_DAYS = 90
      MAX_ROTATION_PERIOD_DAYS = 2560
      MIN_PENDING_WINDOW_DAYS = 7
      MAX_PENDING_WINDOW_DAYS = 30

      POLICY_VERSION = "2012-10-17"

      def initialize(scope, id, description: nil, alias_name: nil, enable_key_rotation: nil, rotation_period: nil,
        enabled: nil, key_spec: nil, key_usage: nil, multi_region: nil, policy: nil, admins: [], pending_window: nil)
        super(scope, id)
        @description = text(description, "description")
        @key_spec = enum_name(key_spec, KEY_SPECS, "key_spec")
        @key_usage = enum_name(key_usage, KEY_USAGES, "key_usage")
        spec = @key_spec || DEFAULT_KEY_SPEC
        usage = @key_usage || DEFAULT_KEY_USAGE
        if DENIED_SPECS.fetch(usage).include?(spec)
          raise UsageError, "#{path}: key spec '#{spec}' is not valid with usage '#{usage}'"
        end
        if spec.start_with?("HMAC") && enable_key_rotation
          raise UsageError, "#{path}: key rotation cannot be enabled on HMAC keys"
        end
        if spec != DEFAULT_KEY_SPEC && enable_key_rotation
          raise UsageError, "#{path}: key rotation cannot be enabled on asymmetric keys"
        end

        @enable_key_rotation = flag(enable_key_rotation, "enable_key_rotation")
        @rotation_period = days(rotation_period, "rotation_period")
        if @rotation_period
          if enable_key_rotation == false
            raise UsageError, "#{path}: 'rotation_period' cannot be specified when 'enable_key_rotation' is disabled"
          end
          if @rotation_period < MIN_ROTATION_PERIOD_DAYS || @rotation_period > MAX_ROTATION_PERIOD_DAYS
            raise UsageError, "#{path}: 'rotation_period' value must between 90 and 2650 days. Received: #{@rotation_period}"
          end
          @enable_key_rotation = true if enable_key_rotation.nil?
        end

        @enabled = flag(enabled, "enabled")
        @multi_region = flag(multi_region, "multi_region")
        @pending_window = days(pending_window, "pending_window")
        if @pending_window &&
            (@pending_window < MIN_PENDING_WINDOW_DAYS || @pending_window > MAX_PENDING_WINDOW_DAYS)
          raise UsageError, "#{path}: 'pending_window' value must between 7 and 30 days. Received: #{@pending_window}"
        end

        @statements = policy.nil? ? [ default_admin_statement ] : policy_statements(policy)
        @aliases = []

        @resource = resource("Resource", "AWS::KMS::Key",
          Description: @description,
          EnableKeyRotation: @enable_key_rotation,
          Enabled: @enabled,
          KeyPolicy: Lazy.new { rendered_policy },
          KeySpec: @key_spec,
          KeyUsage: @key_usage,
          MultiRegion: @multi_region,
          PendingWindowInDays: @pending_window,
          RotationPeriodInDays: @rotation_period)

        Array(admins).each { |admin| grant_admin(identity(admin)) }
        add_alias(alias_name) if alias_name
      end

      # The logical ID of the AWS::KMS::Key under this construct.
      def logical_id
        @resource.logical_id
      end

      # The key's ARN: what a KMSMasterKeyId takes.
      def key_arn
        Fn.get_att(@resource, "Arn")
      end

      alias arn key_arn

      # The key's ID: the Ref of the resource.
      def key_id
        Fn.ref(@resource)
      end

      # Adds an alias to the key (key.ts:171-178): an AWS::KMS::Alias named by
      # alias_name, targeting the key's ARN. The first sits under the id Alias,
      # as in the CDK; each later one under Alias and its name spelled as an
      # id (Alias.id_for), since the CDK's "Alias" plus the alias name is not
      # an id here. Two names that spell the same id are refused, as two
      # constructs of one id are. Answers the KMS::Alias.
      def add_alias(alias_name)
        name = Alias.name_of(alias_name, path)
        id = @aliases.empty? ? "Alias" : Alias.id_for(name)
        created = Alias.new(self, id, alias_name: name, target_key: self)
        @aliases << created
        created
      end

      # Adds a statement to the key's policy (key.ts:187-197): an
      # IAM::PolicyStatement, with its principal, or a Hash in CloudFormation's
      # statement shape. The default statement stays; policy: is what replaces
      # it.
      def add_to_resource_policy(statement)
        @statements << as_statement(statement)
        self
      end

      # Grants the actions on this key to the principal: the CDK's grant
      # (key.ts:208-210). An IAM::Role carries the statement on its own policy;
      # a principal named by ARN gets the Grant back unapplied.
      def grant(principal, *actions)
        Constructs::Grant.add_to_principal(principal, actions, [ key_arn ])
      end

      # Grants the actions that manage the key, not use it (key.ts:896-898).
      def grant_admin(principal)
        grant(principal, *ADMIN_ACTIONS)
      end

      # Grants kms:Decrypt (key.ts:217-219).
      def grant_decrypt(principal)
        grant(principal, *DECRYPT_ACTIONS)
      end

      # Grants the encrypt actions: Encrypt, ReEncrypt* and GenerateDataKey*
      # (key.ts:226-228).
      def grant_encrypt(principal)
        grant(principal, *ENCRYPT_ACTIONS)
      end

      # Grants the decrypt action and then the encrypt actions
      # (key-grants.ts:114-116).
      def grant_encrypt_decrypt(principal)
        grant(principal, *DECRYPT_ACTIONS, *ENCRYPT_ACTIONS)
      end

      # Grants kms:Sign (key.ts:244-246).
      def grant_sign(principal)
        grant(principal, *SIGN_ACTIONS)
      end

      # Grants kms:Verify (key.ts:253-255).
      def grant_verify(principal)
        grant(principal, *VERIFY_ACTIONS)
      end

      # Grants Sign and Verify (key-grants.ts:138-140).
      def grant_sign_verify(principal)
        grant(principal, *SIGN_ACTIONS, *VERIFY_ACTIONS)
      end

      # Grants kms:GenerateMac (key.ts:271-273).
      def grant_generate_mac(principal)
        grant(principal, *GENERATE_MAC_ACTIONS)
      end

      # Grants kms:VerifyMac (key.ts:280-282).
      def grant_verify_mac(principal)
        grant(principal, *VERIFY_MAC_ACTIONS)
      end

      private

      # The default statement (addDefaultAdminPolicy, key.ts:906-912): kms:* on
      # everything to AccountRootPrincipal, the account's root ARN
      # (aws-iam/lib/principals.ts:812-820).
      def default_admin_statement
        IAM::PolicyStatement.new(
          actions: [ "kms:*" ],
          resources: [ "*" ],
          principals: { "AWS" => Fn.join("", [ "arn:", Fn.ref("AWS::Partition"), ":iam::", Fn.ref("AWS::AccountId"), ":root" ]) })
      end

      # policy: is one statement or a list of them; nil is not a policy but the
      # default, and an empty list is a policy with no statement.
      def policy_statements(policy)
        list = policy.is_a?(Array) ? policy : [ policy ]
        list.map { |statement| as_statement(statement) }
      end

      def as_statement(statement)
        return statement if statement.is_a?(IAM::PolicyStatement) || statement.is_a?(Hash)

        raise UsageError, "#{path}: a key policy statement is an IAM::PolicyStatement or a Hash in CloudFormation's shape, " \
          "got #{statement.inspect}"
      end

      # The policy as the template holds it (aws-iam/lib/policy-document.ts:310-315).
      def rendered_policy
        statements = @statements.map { |statement| statement_rendered(statement) }
        statements.each { |statement| validate_resource_statement(statement) }
        { "Statement" => statements, "Version" => POLICY_VERSION }
      end

      def statement_rendered(statement)
        return statement.to_statement if statement.is_a?(IAM::PolicyStatement)

        statement.to_h { |key, value| [ key.to_s, value ] }
      end

      # The CDK's validateForResourcePolicy (aws-iam/lib/policy-statement.ts:547-571),
      # which it reports at synthesis (key.ts:150). Here the Lazy raises, and
      # the resolver makes it an issue at the policy's place in the template.
      def validate_resource_statement(statement)
        if none?(statement, "Action", "NotAction")
          raise Error, "#{path}: A PolicyStatement must specify at least one 'action' or 'notAction'."
        end
        if none?(statement, "Principal", "NotPrincipal")
          raise Error, "#{path}: A PolicyStatement used in a resource-based policy must specify at least one IAM principal."
        end
        return unless none?(statement, "Resource", "NotResource")

        raise Error, "#{path}: A PolicyStatement used in a resource-based policy must specify at least one resource."
      end

      def none?(statement, *keys)
        keys.all? do |key|
          value = statement[key]
          value.nil? || (value.respond_to?(:empty?) && value.empty?)
        end
      end

      def identity(admin)
        return admin if admin.is_a?(IAM::Role)

        raise UsageError, "#{path}: admins takes IAM::Role identities, got #{admin.inspect}. A principal that cannot carry " \
          "a statement of its own would have to be written into the key's policy, which no grant does here: give it " \
          "through policy: instead"
      end

      def text(value, what)
        return nil if value.nil?
        return value if value.is_a?(String)

        raise UsageError, "#{path}: #{what} must be a String, got #{value.inspect}"
      end

      def flag(value, what)
        return nil if value.nil?
        return value if value == true || value == false

        raise UsageError, "#{path}: #{what} takes true or false, got #{value.inspect}"
      end

      def days(value, what)
        return nil if value.nil?
        return value if value.is_a?(Integer) && value.positive?

        raise UsageError, "#{path}: #{what} takes a whole number of days, got #{value.inspect}"
      end

      # A Symbol is read as the name whatever its case (:rsa_4096); a String
      # is the name itself. nil is not given.
      def enum_name(value, names, what)
        return nil if value.nil?

        name = value.is_a?(Symbol) ? value.name.upcase : value
        return name if name.is_a?(String) && names.include?(name)

        raise UsageError, "#{path}: #{what} takes one of #{names.join(", ")} (a Symbol or the name), got #{value.inspect}"
      end
    end
  end
end

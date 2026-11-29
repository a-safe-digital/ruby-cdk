# frozen_string_literal: true

# Ported from the AWS CDK.
#
#   Origin:  packages/aws-cdk-lib/aws-kms/test/key.test.ts, in aws/aws-cdk
#   Commit:  c070afb54b9e4dbddd52a85a21077fe970354985 (main, read on 2026-11-29)
#   Licence: Apache-2.0. The AWS CDK's test scenarios; this file's wording is this repository's.
#
# The origin has 61 test declarations and seven test.each tables, of 2, 31,
# 4, 4, 4, 3 and 3 rows: 112 cases. Each ported one keeps its name, as a
# comment above the test, and what it expects. What changed to get there:
#
#   - The origin's `new cdk.Stack()` is `stack` here, `Template.fromStack` is
#     `template`; a CfnOutput is the stack's output.
#   - The logical ID is the ids above the resource joined, never hashed
#     (D-004, D-029): MyKey6AB29FA6 is MyKeyResource, Key961B73FD is
#     KeyResource, MyKeyImportedAliasB1C5269F is MyKeyImportedAliasResource.
#   - The grants are given to an IAM::Role, not to a User: this tool ships no
#     User construct, and a Role is the IGrantable every construct's grant
#     targets here. The statements are the origin's; the policy carries Roles
#     where the origin's carries Users.
#   - KeyGrants.fromKey(key).decrypt(user) and key.grants.encrypt(user) are
#     key.grant_decrypt(role) and key.grant_encrypt(role): the KeyGrants
#     collection is the Key's own grant methods here (key.ts:208-282).
#   - The origin's alias prop is alias_name: (alias is a Ruby keyword); a
#     keySpec or keyUsage enum value is a Symbol or the name itself; a
#     Duration of days is a whole number (rotation_period:, pending_window:),
#     and the two refusals of those name them so, where the origin's name its
#     props. The bound they quote is the CDK's own: 2560 days in the check,
#     2650 in the message (key.ts:825-826).
#   - The seven test.each tables run as seven tests over the same rows, which
#     is why the line below says 36 tests.
#
# Changed expectations, stated next to the test:
#
#   - "default key": the key carries DeletionPolicy RetainExceptOnCreate and
#     UpdateReplacePolicy Retain, where the origin's carries Retain on both
#     (architecture section 7; the row is in section 21).
#   - "can run multiple addAlias": the second alias's logical ID. The CDK's
#     construct id is "Alias" and the alias name, which is not an id here
#     (key.ts:172); the name behind alias/ is spelled as words.
#   - "key with some options": the four properties are asserted, the Tags are
#     not: the origin adds them with cdk.Tags.of(key), and this tool has no
#     tag aspect.
#   - "throw an error when providing something that is not a valid key ARN"
#     and "can have aliases added to them": the origin imports the key with
#     Key.fromKeyArn, which this tool does not have (D-022). A key ARN is
#     checked where a construct takes one - here the bucket's encryption_key:
#     - and an alias to an existing key is KMS::Alias.new with the ARN as its
#     target; the imported key's keyId, which the second case also expects,
#     has no counterpart.
#
# Not ported, with the reason:
#
#   Not ported because this tool grants to identities only (a grant_* never
#   writes a resource policy; architecture section 21, the grant mechanics
#   row), or because it has no import:
#   - cross region key with iam role grant, and cross region key with iam role
#     grant when feature flag is disabled. Keys imported by ARN across stacks;
#     there are no feature flags here.
#   - decrypt L1, grant encrypt permission to service principal (L2), (L1),
#     (L1) without policy decorator, and (L1) without policy decorator throws
#     when feature flag disabled, grant multiple permissions to an L1. Grants
#     on an L1 resource and to a service principal land in the key's own
#     policy in the CDK.
#   - grant for a principal in a dependent stack works correctly, grant for a
#     principal in a different region, grant for a principal in a different
#     account, grant for an immutable role. Cross-stack and cross-account
#     grants, which write the key's policy.
#   - additional key admins can be specified (with imported/immutable
#     principal): the CDK writes the admin statement into the key's policy;
#     here policy: carries it.
#   - setting trustAccountIdentities to false will throw (when the
#     defaultKeyPolicies feature flag is enabled). The prop is deprecated and
#     this tool takes no deprecated surface; the flag's behaviour is the only
#     one here.
#   - default with no retention. No removalPolicy prop on the construct; the
#     L1 resource's deletion_policy: is the way to write one.
#   - the fromCfnKey() cases (11) and Key.fromKeyArn()'s two env cases: an L1
#     key adopted by the L2, and the env of an import.
#   - addToResourcePolicy allowNoOp and there is no policy (two): an imported
#     key has no policy to add to; add_to_resource_policy on a Key always has.
#   - grant generate mac policy for imported key, and grant verify mac policy
#     for imported key. An ARN grants nothing by itself (see the Secret
#     reference's row in section 21).
#
# Parity: 112 cases in the origin; 80 ported; 32 not ported; 36 tests.

require "test_helper"
require "support/cdk_constructs"

class CdkConstructsKMSKeyTest < CdkConstructs::TestCase
  # The origin's ADMIN_ACTIONS (aws-kms/lib/private/perms.ts).
  ADMIN_ACTIONS = [
    "kms:Create*", "kms:Describe*", "kms:Enable*", "kms:List*", "kms:Put*", "kms:Update*",
    "kms:Revoke*", "kms:Disable*", "kms:Get*", "kms:Delete*", "kms:TagResource",
    "kms:UntagResource", "kms:ScheduleKeyDeletion", "kms:CancelKeyDeletion"
  ].freeze

  # The account's root principal, as the CDK writes it in a stack without a
  # concrete env.
  ACCOUNT_ROOT = {
    "Fn::Join" => [ "", [ "arn:", { "Ref" => "AWS::Partition" }, ":iam::", { "Ref" => "AWS::AccountId" }, ":root" ] ]
  }.freeze

  # The origin's copy of the deny lists behind "invalid combinations of key
  # specs and key usages": it predates the ML-DSA specs, which the ML-DSA
  # describe covers on its own.
  ORIGIN_DENY_LISTS = {
    "ENCRYPT_DECRYPT" => %w[
      ECC_NIST_P256 ECC_NIST_P384 ECC_NIST_P521 ECC_SECG_P256K1 HMAC_224 HMAC_256 HMAC_384 HMAC_512
    ],
    "SIGN_VERIFY" => %w[ SYMMETRIC_DEFAULT HMAC_224 HMAC_256 HMAC_384 HMAC_512 ],
    "GENERATE_VERIFY_MAC" => %w[
      RSA_2048 RSA_3072 RSA_4096 ECC_NIST_P256 ECC_NIST_P384 ECC_NIST_P521 ECC_SECG_P256K1 SYMMETRIC_DEFAULT SM2
    ],
    "KEY_AGREEMENT" => %w[
      SYMMETRIC_DEFAULT RSA_2048 RSA_3072 RSA_4096 ECC_SECG_P256K1 HMAC_224 HMAC_256 HMAC_384 HMAC_512
    ]
  }.freeze

  HMAC_SPECS = %w[ HMAC_224 HMAC_256 HMAC_384 HMAC_512 ].freeze
  ML_DSA_SPECS = %w[ ML_DSA_44 ML_DSA_65 ML_DSA_87 ].freeze

  def test_default_key
    # Changed: RetainExceptOnCreate and Retain, not Retain on both (see the
    # header).
    built = stack do
      RubyCdk::KMS::Key.new(self, "MyKey")
    end

    template(built).template_matches(with_format_version(
      "Resources" => {
        "MyKeyResource" => {
          "Type" => "AWS::KMS::Key",
          "DeletionPolicy" => "RetainExceptOnCreate",
          "UpdateReplacePolicy" => "Retain",
          "Properties" => {
            "KeyPolicy" => {
              "Statement" => [
                {
                  "Action" => "kms:*",
                  "Effect" => "Allow",
                  "Principal" => { "AWS" => ACCOUNT_ROOT },
                  "Resource" => "*"
                }
              ],
              "Version" => "2012-10-17"
            }
          }
        }
      }
    ))
  end

  def test_can_specify_a_default_key_policy
    built = stack do
      statement = RubyCdk::IAM::PolicyStatement.new(
        actions: [ "kms:Put*" ], resources: [ "*" ], principals: "arn:aws:iam::111122223333:root")
      RubyCdk::KMS::Key.new(self, "MyKey", policy: [ statement ])
    end

    template(built).has_resource_properties("AWS::KMS::Key", {
      "KeyPolicy" => {
        "Statement" => [
          {
            "Action" => "kms:Put*",
            "Effect" => "Allow",
            "Principal" => { "AWS" => "arn:aws:iam::111122223333:root" },
            "Resource" => "*"
          }
        ],
        "Version" => "2012-10-17"
      }
    })
  end

  def test_can_append_to_the_default_key_policy
    built = stack do
      statement = RubyCdk::IAM::PolicyStatement.new(
        actions: [ "kms:Put*" ], resources: [ "*" ], principals: "arn:aws:iam::111122223333:root")
      key = RubyCdk::KMS::Key.new(self, "MyKey")
      key.add_to_resource_policy(statement)
    end

    template(built).has_resource_properties("AWS::KMS::Key", {
      "KeyPolicy" => {
        "Statement" => [
          {
            "Action" => "kms:*",
            "Effect" => "Allow",
            "Principal" => { "AWS" => ACCOUNT_ROOT },
            "Resource" => "*"
          },
          {
            "Action" => "kms:Put*",
            "Effect" => "Allow",
            "Principal" => { "AWS" => "arn:aws:iam::111122223333:root" },
            "Resource" => "*"
          }
        ],
        "Version" => "2012-10-17"
      }
    })
  end

  def test_decrypt
    built = stack do
      key = RubyCdk::KMS::Key.new(self, "Key")
      user = RubyCdk::IAM::Role.new(self, "User", assumed_by: "lambda.amazonaws.com")
      key.grant_decrypt(user)
    end

    # Key policy should be unmodified by the grant.
    default_key_policy(template(built))

    template(built).has_resource_properties("AWS::IAM::Policy", {
      "PolicyDocument" => {
        "Statement" => [
          {
            "Action" => "kms:Decrypt",
            "Effect" => "Allow",
            "Resource" => { "Fn::GetAtt" => [ "KeyResource", "Arn" ] }
          }
        ],
        "Version" => "2012-10-17"
      }
    })
  end

  def test_decrypt_with_trust_account_identities_false
    # Changed: the same grant as "decrypt" here. A grant always goes to the
    # principal's policy and never to the key's; there is no
    # trustAccountIdentities to turn off.
    built = stack do
      key = RubyCdk::KMS::Key.new(self, "Key")
      user = RubyCdk::IAM::Role.new(self, "User", assumed_by: "lambda.amazonaws.com")
      key.grant_decrypt(user)
    end

    # Only the principal's policy is modified by the grant.
    template(built).has_resource_properties("AWS::IAM::Policy", {
      "PolicyDocument" => {
        "Statement" => [
          {
            "Action" => "kms:Decrypt",
            "Effect" => "Allow",
            "Resource" => { "Fn::GetAtt" => [ "KeyResource", "Arn" ] }
          }
        ],
        "Version" => "2012-10-17"
      }
    })
  end

  def test_encrypt
    built = stack do
      key = RubyCdk::KMS::Key.new(self, "Key")
      user = RubyCdk::IAM::Role.new(self, "User", assumed_by: "lambda.amazonaws.com")
      key.grant_encrypt(user)
    end

    # Key policy should be unmodified by the grant.
    default_key_policy(template(built))

    template(built).has_resource_properties("AWS::IAM::Policy", {
      "PolicyDocument" => {
        "Statement" => [
          {
            "Action" => [ "kms:Encrypt", "kms:ReEncrypt*", "kms:GenerateDataKey*" ],
            "Effect" => "Allow",
            "Resource" => { "Fn::GetAtt" => [ "KeyResource", "Arn" ] }
          }
        ],
        "Version" => "2012-10-17"
      }
    })
  end

  def test_sign
    built = stack do
      key = RubyCdk::KMS::Key.new(self, "Key")
      user = RubyCdk::IAM::Role.new(self, "User", assumed_by: "lambda.amazonaws.com")
      key.grant_sign(user)
    end

    # Key policy should be unmodified by the grant.
    default_key_policy(template(built))

    template(built).has_resource_properties("AWS::IAM::Policy", {
      "PolicyDocument" => {
        "Statement" => [
          {
            "Action" => "kms:Sign",
            "Effect" => "Allow",
            "Resource" => { "Fn::GetAtt" => [ "KeyResource", "Arn" ] }
          }
        ],
        "Version" => "2012-10-17"
      }
    })
  end

  def test_verify
    built = stack do
      key = RubyCdk::KMS::Key.new(self, "Key")
      user = RubyCdk::IAM::Role.new(self, "User", assumed_by: "lambda.amazonaws.com")
      key.grant_verify(user)
    end

    # Key policy should be unmodified by the grant.
    default_key_policy(template(built))

    template(built).has_resource_properties("AWS::IAM::Policy", {
      "PolicyDocument" => {
        "Statement" => [
          {
            "Action" => "kms:Verify",
            "Effect" => "Allow",
            "Resource" => { "Fn::GetAtt" => [ "KeyResource", "Arn" ] }
          }
        ],
        "Version" => "2012-10-17"
      }
    })
  end

  def test_signverify
    built = stack do
      key = RubyCdk::KMS::Key.new(self, "Key")
      user = RubyCdk::IAM::Role.new(self, "User", assumed_by: "lambda.amazonaws.com")
      key.grant_sign_verify(user)
    end

    # Key policy should be unmodified by the grant.
    default_key_policy(template(built))

    template(built).has_resource_properties("AWS::IAM::Policy", {
      "PolicyDocument" => {
        "Statement" => [
          {
            "Action" => [ "kms:Sign", "kms:Verify" ],
            "Effect" => "Allow",
            "Resource" => { "Fn::GetAtt" => [ "KeyResource", "Arn" ] }
          }
        ],
        "Version" => "2012-10-17"
      }
    })
  end

  def test_additional_key_admins_can_be_specified_with_owned_mutable_principal
    built = stack do
      admin_role = RubyCdk::IAM::Role.new(self, "AdminRole", assumed_by: "arn:aws:iam::111122223333:root")
      RubyCdk::KMS::Key.new(self, "MyKey", admins: [ admin_role ])
    end

    template(built).has_resource_properties("AWS::KMS::Key", {
      # Unmodified - default key policy
      "KeyPolicy" => {
        "Statement" => [
          {
            "Action" => "kms:*",
            "Effect" => "Allow",
            "Principal" => { "AWS" => ACCOUNT_ROOT },
            "Resource" => "*"
          }
        ],
        "Version" => "2012-10-17"
      }
    })
    template(built).has_resource_properties("AWS::IAM::Policy", {
      "PolicyDocument" => {
        "Statement" => [
          {
            "Action" => ADMIN_ACTIONS,
            "Effect" => "Allow",
            "Resource" => { "Fn::GetAtt" => [ "MyKeyResource", "Arn" ] }
          }
        ],
        "Version" => "2012-10-17"
      }
    })
  end

  def test_key_with_some_options
    # Changed: the Tags are not asserted (see the header).
    built = stack do
      RubyCdk::KMS::Key.new(self, "MyKey",
        enable_key_rotation: true,
        enabled: false,
        pending_window: 7,
        rotation_period: 180)
    end

    template(built).has_resource_properties("AWS::KMS::Key", {
      "Enabled" => false,
      "EnableKeyRotation" => true,
      "PendingWindowInDays" => 7,
      "RotationPeriodInDays" => 180
    })
  end

  def test_set_rotation_period_without_enabling_enable_key_rotation
    built = stack do
      RubyCdk::KMS::Key.new(self, "MyKey", rotation_period: 180)
    end

    template(built).has_resource_properties("AWS::KMS::Key", {
      "EnableKeyRotation" => true,
      "RotationPeriodInDays" => 180
    })
  end

  def test_setting_pending_window_value_to_not_in_allowed_range_will_throw
    error = assert_raises(RubyCdk::UsageError) do
      stack do
        RubyCdk::KMS::Key.new(self, "MyKey", enable_key_rotation: true, pending_window: 6)
      end
    end

    assert_equal "App/Stack/MyKey: 'pending_window' value must between 7 and 30 days. Received: 6", error.message
  end

  # throw if rotationPeriod is not in allowed range (89)
  # throw if rotationPeriod is not in allowed range (2561)
  def test_throw_if_rotation_period_is_not_in_allowed_range
    [ 89, 2561 ].each do |period|
      error = assert_raises(RubyCdk::UsageError) do
        stack do
          RubyCdk::KMS::Key.new(self, "MyKey", enable_key_rotation: true, rotation_period: period)
        end
      end

      assert_equal "App/Stack/MyKey: 'rotation_period' value must between 90 and 2650 days. Received: #{period}", error.message
    end
  end

  def test_add_alias_creates_an_alias
    created = nil
    built = stack do
      key = RubyCdk::KMS::Key.new(self, "MyKey", enable_key_rotation: true, enabled: false)
      created = key.add_alias("alias/xoo")
    end
    refute_nil created.alias_name

    template(built).resource_count_is("AWS::KMS::Alias", 1)
    template(built).has_resource_properties("AWS::KMS::Alias", {
      "AliasName" => "alias/xoo",
      "TargetKeyId" => { "Fn::GetAtt" => [ "MyKeyResource", "Arn" ] }
    })
  end

  def test_can_run_multiple_add_alias
    # Changed: the second alias's logical ID is MyKeyAliasAlias2Resource (see
    # the header).
    built = stack do
      key = RubyCdk::KMS::Key.new(self, "MyKey", enable_key_rotation: true, enabled: false)
      key.add_alias("alias/alias1")
      key.add_alias("alias/alias2")
    end

    template(built).resource_count_is("AWS::KMS::Alias", 2)
    template(built).has_resource_properties("AWS::KMS::Alias", {
      "AliasName" => "alias/alias1",
      "TargetKeyId" => { "Fn::GetAtt" => [ "MyKeyResource", "Arn" ] }
    })
    template(built).has_resource_properties("AWS::KMS::Alias", {
      "AliasName" => "alias/alias2",
      "TargetKeyId" => { "Fn::GetAtt" => [ "MyKeyResource", "Arn" ] }
    })
    assert_equal "AWS::KMS::Alias", template(built).get("Resources.MyKeyAliasResource.Type").as_string
    assert_equal "AWS::KMS::Alias", template(built).get("Resources.MyKeyAliasAlias2Resource.Type").as_string
  end

  def test_key_id_resolves_to_a_ref
    built = stack do
      key = RubyCdk::KMS::Key.new(self, "MyKey")
      output("Out", value: key.key_id)
    end

    template(built).has_output("Out", {
      "Value" => { "Ref" => "MyKeyResource" }
    })
  end

  def test_fails_if_key_policy_has_no_actions
    built = stack do
      key = RubyCdk::KMS::Key.new(self, "MyKey")
      key.add_to_resource_policy(RubyCdk::IAM::PolicyStatement.new(resources: [ "*" ], principals: "arn"))
    end

    error = assert_raises(RubyCdk::ValidationError) { template(built) }
    assert_match(/A PolicyStatement must specify at least one 'action' or 'notAction'/, error.message)
  end

  def test_fails_if_key_policy_has_no_iam_principals
    built = stack do
      key = RubyCdk::KMS::Key.new(self, "MyKey")
      key.add_to_resource_policy(RubyCdk::IAM::PolicyStatement.new(resources: [ "*" ], actions: [ "kms:*" ]))
    end

    error = assert_raises(RubyCdk::ValidationError) { template(built) }
    assert_match(/A PolicyStatement used in a resource-based policy must specify at least one IAM principal/, error.message)
  end

  def test_multi_region_primary_key
    built = stack do
      RubyCdk::KMS::Key.new(self, "MyKey", multi_region: true)
    end

    template(built).has_resource_properties("AWS::KMS::Key", {
      "MultiRegion" => true
    })
  end

  # throw an error when providing something that is not a valid key ARN
  def test_throw_an_error_when_providing_something_that_is_not_a_valid_key_arn
    # Changed: the ARN is checked where a construct takes one (see the header).
    error = assert_raises(RubyCdk::UsageError) do
      stack do
        RubyCdk::S3::Bucket.new(self, "MyBucket", encryption_key: "arn:aws:kms:us-east-1:123456789012:key")
      end
    end

    message = "KMS key ARN must be in the format 'arn:<partition>:kms:<region>:<account>:key/<keyId>', " \
      "got: 'arn:aws:kms:us-east-1:123456789012:key'"
    assert_match(/#{Regexp.escape(message)}/, error.message)
  end

  # can have aliases added to them
  def test_can_have_aliases_added_to_them
    # Changed: built through KMS::Alias.new with the ARN as its target (see
    # the header).
    built = stack do
      RubyCdk::KMS::Alias.new(self, "MyKeyImportedAlias", alias_name: "alias/hello",
        target_key: "arn:aws:kms:us-east-1:123456789012:key/12345678-1234-1234-1234-123456789012")
    end

    template(built).template_matches(with_format_version(
      "Resources" => {
        "MyKeyImportedAliasResource" => {
          "Type" => "AWS::KMS::Alias",
          "Properties" => {
            "AliasName" => "alias/hello",
            "TargetKeyId" => "arn:aws:kms:us-east-1:123456789012:key/12345678-1234-1234-1234-123456789012"
          }
        }
      }
    ))
  end

  # both usage and spec are specified
  def test_both_usage_and_spec_are_specified
    built = stack do
      RubyCdk::KMS::Key.new(self, "Key", key_spec: :ecc_secg_p256k1, key_usage: :sign_verify)
    end

    template(built).has_resource_properties("AWS::KMS::Key", {
      "KeySpec" => "ECC_SECG_P256K1",
      "KeyUsage" => "SIGN_VERIFY"
    })
  end

  # only key usage is specified
  def test_only_key_usage_is_specified
    built = stack do
      RubyCdk::KMS::Key.new(self, "Key", key_usage: :encrypt_decrypt)
    end

    template(built).has_resource_properties("AWS::KMS::Key", {
      "KeyUsage" => "ENCRYPT_DECRYPT"
    })
  end

  # only key spec is specified
  def test_only_key_spec_is_specified
    built = stack do
      RubyCdk::KMS::Key.new(self, "Key", key_spec: :rsa_4096)
    end

    template(built).has_resource_properties("AWS::KMS::Key", {
      "KeySpec" => "RSA_4096"
    })
  end

  # invalid combinations of key specs and key usages (%s): the origin's 31 rows.
  def test_invalid_combinations_of_key_specs_and_key_usages
    refused = 0
    RubyCdk::KMS::Key::KEY_USAGES.each do |usage|
      RubyCdk::KMS::Key::KEY_SPECS.each do |spec|
        next unless ORIGIN_DENY_LISTS.fetch(usage).include?(spec)

        error = assert_raises(RubyCdk::UsageError) do
          stack do
            RubyCdk::KMS::Key.new(self, "Key1", key_spec: spec, key_usage: usage)
          end
        end
        assert_equal "App/Stack/Key1: key spec '#{spec}' is not valid with usage '#{usage}'", error.message
        refused += 1
      end
    end
    assert_equal 31, refused
  end

  # invalid combinations of default key spec and key usage SIGN_VERIFY
  def test_invalid_combinations_of_default_key_spec_and_key_usage_sign_verify
    error = assert_raises(RubyCdk::UsageError) do
      stack do
        RubyCdk::KMS::Key.new(self, "Key1", key_usage: :sign_verify)
      end
    end

    assert_equal "App/Stack/Key1: key spec 'SYMMETRIC_DEFAULT' is not valid with usage 'SIGN_VERIFY'", error.message
  end

  # fails if key rotation enabled on asymmetric key
  def test_fails_if_key_rotation_enabled_on_asymmetric_key
    error = assert_raises(RubyCdk::UsageError) do
      stack do
        RubyCdk::KMS::Key.new(self, "Key", enable_key_rotation: true, key_spec: :rsa_3072)
      end
    end

    assert_match(/key rotation cannot be enabled on asymmetric keys/, error.message)
  end

  # HMAC_224 is not valid for default usage (and HMAC_256, HMAC_384, HMAC_512)
  def test_hmac_is_not_valid_for_default_usage
    HMAC_SPECS.each do |spec|
      error = assert_raises(RubyCdk::UsageError) do
        stack do
          RubyCdk::KMS::Key.new(self, "Key1", key_spec: spec)
        end
      end

      assert_equal "App/Stack/Key1: key spec '#{spec}' is not valid with usage 'ENCRYPT_DECRYPT'", error.message
    end
  end

  # HMAC_224 can not be used with key rotation (and HMAC_256, HMAC_384, HMAC_512)
  def test_hmac_can_not_be_used_with_key_rotation
    HMAC_SPECS.each do |spec|
      error = assert_raises(RubyCdk::UsageError) do
        stack do
          RubyCdk::KMS::Key.new(self, "Key", key_spec: spec, key_usage: :generate_verify_mac, enable_key_rotation: true)
        end
      end

      assert_match(/key rotation cannot be enabled on HMAC keys/, error.message)
    end
  end

  # HMAC_224 can be used for KMS key creation (and HMAC_256, HMAC_384, HMAC_512)
  def test_hmac_can_be_used_for_kms_key_creation
    HMAC_SPECS.each do |expected|
      built = stack do
        RubyCdk::KMS::Key.new(self, "Key", key_spec: expected, key_usage: :generate_verify_mac)
      end

      template(built).has_resource_properties("AWS::KMS::Key", {
        "KeySpec" => expected,
        "KeyUsage" => "GENERATE_VERIFY_MAC"
      })
    end
  end

  # grant generate mac policy
  def test_grant_generate_mac_policy
    built = stack do
      key = RubyCdk::KMS::Key.new(self, "Key", key_spec: :hmac_256, key_usage: :generate_verify_mac)
      user = RubyCdk::IAM::Role.new(self, "User", assumed_by: "lambda.amazonaws.com")
      key.grant_generate_mac(user)
    end

    template(built).has_resource_properties("AWS::KMS::Key", {
      "KeyPolicy" => {
        "Statement" => [
          {
            "Action" => "kms:*",
            "Effect" => "Allow",
            "Principal" => { "AWS" => ACCOUNT_ROOT },
            "Resource" => "*"
          }
        ],
        "Version" => "2012-10-17"
      }
    })

    template(built).has_resource_properties("AWS::IAM::Policy", {
      "PolicyDocument" => {
        "Statement" => [
          {
            "Action" => "kms:GenerateMac",
            "Effect" => "Allow",
            "Resource" => { "Fn::GetAtt" => [ "KeyResource", "Arn" ] }
          }
        ],
        "Version" => "2012-10-17"
      }
    })
  end

  # grant verify mac policy
  def test_grant_verify_mac_policy
    built = stack do
      key = RubyCdk::KMS::Key.new(self, "Key", key_spec: :hmac_256, key_usage: :generate_verify_mac)
      user = RubyCdk::IAM::Role.new(self, "User", assumed_by: "lambda.amazonaws.com")
      key.grant_verify_mac(user)
    end

    template(built).has_resource_properties("AWS::KMS::Key", {
      "KeyPolicy" => {
        "Statement" => [
          {
            "Action" => "kms:*",
            "Effect" => "Allow",
            "Principal" => { "AWS" => ACCOUNT_ROOT },
            "Resource" => "*"
          }
        ],
        "Version" => "2012-10-17"
      }
    })

    template(built).has_resource_properties("AWS::IAM::Policy", {
      "PolicyDocument" => {
        "Statement" => [
          {
            "Action" => "kms:VerifyMac",
            "Effect" => "Allow",
            "Resource" => { "Fn::GetAtt" => [ "KeyResource", "Arn" ] }
          }
        ],
        "Version" => "2012-10-17"
      }
    })
  end

  # SM2: can be used for KMS key creation
  def test_sm2_can_be_used_for_kms_key_creation
    built = stack do
      RubyCdk::KMS::Key.new(self, "Key1", key_spec: :sm2)
    end

    template(built).has_resource_properties("AWS::KMS::Key", {
      "KeySpec" => "SM2"
    })
  end

  # ML_DSA_44 is not valid for default usage (and ML_DSA_65, ML_DSA_87)
  def test_ml_dsa_is_not_valid_for_default_usage
    ML_DSA_SPECS.each do |spec|
      error = assert_raises(RubyCdk::UsageError) do
        stack do
          RubyCdk::KMS::Key.new(self, "Key1", key_spec: spec)
        end
      end

      assert_equal "App/Stack/Key1: key spec '#{spec}' is not valid with usage 'ENCRYPT_DECRYPT'", error.message
    end
  end

  # ML_DSA_44 can be used for KMS key creation (and ML_DSA_65, ML_DSA_87)
  def test_ml_dsa_can_be_used_for_kms_key_creation
    ML_DSA_SPECS.each do |expected|
      built = stack do
        RubyCdk::KMS::Key.new(self, "Key", key_spec: expected, key_usage: :sign_verify)
      end

      template(built).has_resource_properties("AWS::KMS::Key", {
        "KeySpec" => expected,
        "KeyUsage" => "SIGN_VERIFY"
      })
    end
  end

  private

  # "Key policy should be unmodified by the grant": the default policy alone.
  def default_key_policy(template)
    template.has_resource_properties("AWS::KMS::Key", {
      "KeyPolicy" => {
        "Statement" => [
          {
            "Action" => "kms:*",
            "Effect" => "Allow",
            "Principal" => { "AWS" => ACCOUNT_ROOT },
            "Resource" => "*"
          }
        ],
        "Version" => "2012-10-17"
      }
    })
  end
end

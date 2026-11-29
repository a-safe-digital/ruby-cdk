# frozen_string_literal: true

require "test_helper"
require "ruby_cdk/constructs"
require "ruby_cdk/test"
require "support/core_helpers"

# This tool's own tests of the KMS key and its alias, what no CDK case reaches
# here (docs/07-testing.md section 10): twice in one stack, the ids of the
# aliases a key adds, the name rules of an alias, the ARN check on a key
# reference, the whole table of the specs each usage refuses, and the
# refusals of this tool's own option types.
class ConstructsKMSKeyTest < CoreHelpers::TestCase
  KEY_ARN = "arn:aws:kms:us-east-1:123456789012:key/1234abcd-12ab-34cd-56ef-1234567890ab"

  def test_a_key_used_twice_carries_two_distinct_resources
    app = build_app(env: TEST_ENV)
    stack = RubyCdk::Stack.new(app, "stack") do
      RubyCdk::KMS::Key.new(self, "Key", description: "one", alias_name: "alias/one")
      RubyCdk::KMS::Key.new(self, "Key2", description: "two", alias_name: "alias/two")
    end
    template = RubyCdk::Test.template(stack)

    template.resource_count_is("AWS::KMS::Key", 2)
    template.resource_count_is("AWS::KMS::Alias", 2)
    template.has_resource_properties("AWS::KMS::Key", {
      "Description" => "one",
      "KeyPolicy" => { "Statement" => RubyCdk::Test.array_with([
        RubyCdk::Test.object_like("Action" => "kms:*", "Effect" => "Allow", "Resource" => "*")
      ]) }
    })
    template.has_resource_properties("AWS::KMS::Key", { "Description" => "two" })
    assert_equal "alias/one", template.get("Resources.KeyAliasResource.Properties.AliasName").as_string
    assert_equal "alias/two", template.get("Resources.Key2AliasResource.Properties.AliasName").as_string
    assert_equal({ "Fn::GetAtt" => [ "KeyResource", "Arn" ] },
      template.get("Resources.KeyAliasResource.Properties.TargetKeyId").as_object)
    template.all_resources("AWS::KMS::Key",
      "DeletionPolicy" => "RetainExceptOnCreate", "UpdateReplacePolicy" => "Retain")
    template.all_resources("AWS::KMS::Alias", "DeletionPolicy" => RubyCdk::Test.absent())
  end

  def test_the_key_s_arn_and_id
    _, key = build_stack do
      RubyCdk::KMS::Key.new(self, "Key")
    end

    assert_equal({ "Fn::GetAtt" => [ "KeyResource", "Arn" ] }, key.key_arn)
    assert_equal key.key_arn, key.arn
    assert_equal({ "Ref" => "KeyResource" }, key.key_id)
    assert_equal "KeyResource", key.logical_id
  end

  def test_the_first_alias_sits_under_alias_and_the_later_ones_are_spelled_from_their_names
    built, key = build_stack do
      RubyCdk::KMS::Key.new(self, "Key")
    end
    first = key.add_alias("xoo")
    second = key.add_alias("alias/two-parts")
    third = key.add_alias("three/parts/here")

    assert_equal "alias/xoo", first.alias_name
    assert_equal "KeyAliasResource", first.logical_id
    assert_equal "alias/two-parts", second.alias_name
    assert_equal "KeyAliasTwoPartsResource", second.logical_id
    assert_equal "KeyAliasThreePartsHereResource", third.logical_id
    assert_equal({ "Fn::Sub" => [ "arn:${AWS::Partition}:kms:${AWS::Region}:${AWS::AccountId}:${AliasName}",
      { "AliasName" => "alias/two-parts" } ] }, second.alias_arn)
    RubyCdk::Test.template(built).resource_count_is("AWS::KMS::Alias", 3)
  end

  def test_two_aliases_that_spell_the_same_id_are_refused
    _, key = build_stack do
      RubyCdk::KMS::Key.new(self, "Key")
    end
    key.add_alias("first")
    key.add_alias("alias/a-b")

    error = assert_raises(RubyCdk::UsageError) { key.add_alias("alias/a/b") }

    assert_match(/There is already a construct with id "AliasAB" in App\/Stack\/Key/, error.message)
  end

  def test_the_alias_name_option_is_the_first_alias
    built, = build_stack do
      RubyCdk::KMS::Key.new(self, "Key", alias_name: "prod/session")
    end

    RubyCdk::Test.template(built).has_resource_properties("AWS::KMS::Alias", {
      "AliasName" => "alias/prod/session",
      "TargetKeyId" => { "Fn::GetAtt" => [ "KeyResource", "Arn" ] }
    })
  end

  def test_the_alias_name_rules
    _, key = build_stack do
      RubyCdk::KMS::Key.new(self, "Key")
    end

    blank = assert_raises(RubyCdk::UsageError) { key.add_alias("alias/") }
    assert_match(/Alias must include a value after "alias\/": alias\//, blank.message)

    reserved = assert_raises(RubyCdk::UsageError) { key.add_alias("alias/AWS/s3") }
    assert_match(/Alias cannot start with alias\/aws\/: alias\/AWS\/s3/, reserved.message)

    characters = assert_raises(RubyCdk::UsageError) { key.add_alias("alias/with spaces") }
    assert_equal "App/Stack/Key: Alias name must be between 1 and 256 characters in a-zA-Z0-9:/_-", characters.message

    not_a_string = assert_raises(RubyCdk::UsageError) { key.add_alias(42) }
    assert_match(/the alias name must be a String, got 42/, not_a_string.message)
  end

  def test_an_alias_to_an_existing_key_by_arn
    built, = build_stack do
      RubyCdk::KMS::Alias.new(self, "Alias", alias_name: "hello", target_key: KEY_ARN)
    end

    RubyCdk::Test.template(built).template_matches({
      "Resources" => {
        "AliasResource" => {
          "Type" => "AWS::KMS::Alias",
          "Properties" => { "AliasName" => "alias/hello", "TargetKeyId" => KEY_ARN }
        }
      }
    })
  end

  def test_policy_replaces_the_default_and_takes_hashes
    built, = build_stack do
      RubyCdk::KMS::Key.new(self, "Key", policy: [
        { "Action" => "kms:Encrypt", "Effect" => "Allow", "Principal" => "*", "Resource" => "*" },
        RubyCdk::IAM::PolicyStatement.new(actions: [ "kms:Decrypt" ], resources: [ "*" ], principals: "*")
      ])
    end

    RubyCdk::Test.template(built).has_resource_properties("AWS::KMS::Key", {
      "KeyPolicy" => {
        "Version" => "2012-10-17",
        "Statement" => [
          { "Action" => "kms:Encrypt", "Effect" => "Allow", "Principal" => "*", "Resource" => "*" },
          { "Action" => "kms:Decrypt", "Effect" => "Allow", "Principal" => "*", "Resource" => "*" }
        ]
      }
    })
  end

  def test_an_empty_policy_is_a_policy_with_no_statement
    built, = build_stack do
      RubyCdk::KMS::Key.new(self, "Key", policy: [])
    end

    RubyCdk::Test.template(built).has_resource_properties("AWS::KMS::Key", {
      "KeyPolicy" => { "Version" => "2012-10-17", "Statement" => [] }
    })
  end

  def test_a_statement_without_a_resource_fails_synthesis
    built, = build_stack do
      key = RubyCdk::KMS::Key.new(self, "Key", policy: [])
      key.add_to_resource_policy({ "Action" => "kms:Decrypt", "Effect" => "Allow", "Principal" => "*" })
    end

    error = assert_raises(RubyCdk::ValidationError) { RubyCdk::Test.template(built) }
    assert_match(/A PolicyStatement used in a resource-based policy must specify at least one resource\./, error.message)
  end

  def test_every_denied_spec_is_refused_and_every_other_pair_builds
    refused = 0
    built = 0
    RubyCdk::KMS::Key::DENIED_SPECS.each do |usage, specs|
      (RubyCdk::KMS::Key::KEY_SPECS - specs).each do |spec|
        stack = build_stack do
          RubyCdk::KMS::Key.new(self, "Key", key_spec: spec, key_usage: usage)
        end
        RubyCdk::Test.template(stack.first).resource_count_is("AWS::KMS::Key", 1)
        built += 1
      end
      specs.each do |spec|
        error = assert_raises(RubyCdk::UsageError) do
          build_stack { RubyCdk::KMS::Key.new(self, "Key", key_spec: spec, key_usage: usage) }
        end
        assert_equal "App/Stack/Key: key spec '#{spec}' is not valid with usage '#{usage}'", error.message
        refused += 1
      end
    end
    # 11, 5, 12 and 12 refused; the other 28 of the 68 pairs build.
    assert_equal 40, refused
    assert_equal 28, built
  end

  def test_a_spec_symbol_reads_whatever_its_case_and_a_string_is_the_name
    built, = build_stack do
      RubyCdk::KMS::Key.new(self, "Key", key_spec: :rsa_2048, key_usage: "ENCRYPT_DECRYPT")
    end

    RubyCdk::Test.template(built).has_resource_properties("AWS::KMS::Key", {
      "KeySpec" => "RSA_2048", "KeyUsage" => "ENCRYPT_DECRYPT"
    })
    error = assert_raises(RubyCdk::UsageError) do
      build_stack { RubyCdk::KMS::Key.new(self, "Key", key_spec: "rsa_2048") }
    end
    assert_match(/key_spec takes one of SYMMETRIC_DEFAULT, RSA_2048, .*\(a Symbol or the name\), got "rsa_2048"/, error.message)
  end

  def test_the_option_types_are_refused_at_construction
    [
      [ :enabled, "yes" ],
      [ :enable_key_rotation, "yes" ],
      [ :multi_region, 1 ],
      [ :key_spec, :unknown ],
      [ :key_usage, :signing ],
      [ :rotation_period, 0 ],
      [ :rotation_period, 1.5 ],
      [ :pending_window, 8.5 ],
      [ :description, 42 ],
      [ :policy, "kms:*" ]
    ].each do |option, value|
      error = assert_raises(RubyCdk::UsageError) do
        build_stack { RubyCdk::KMS::Key.new(self, "Key", **{ option => value }) }
      end

      assert_match(/\AApp\/Stack\/Key: /, error.message, "#{option}: #{value.inspect}")
    end
  end

  def test_a_rotation_period_over_a_disabled_rotation_is_refused
    error = assert_raises(RubyCdk::UsageError) do
      build_stack do
        RubyCdk::KMS::Key.new(self, "Key", enable_key_rotation: false, rotation_period: 180)
      end
    end

    assert_equal "App/Stack/Key: 'rotation_period' cannot be specified when 'enable_key_rotation' is disabled", error.message
  end

  def test_the_pending_window_takes_its_bounds
    built, = build_stack do
      RubyCdk::KMS::Key.new(self, "Key", pending_window: 7)
      RubyCdk::KMS::Key.new(self, "Key2", pending_window: 30)
    end

    RubyCdk::Test.template(built).has_resource("AWS::KMS::Key", "Properties" => RubyCdk::Test.object_like(
      "PendingWindowInDays" => 7))
    too_long = assert_raises(RubyCdk::UsageError) do
      build_stack { RubyCdk::KMS::Key.new(self, "Key", pending_window: 31) }
    end
    assert_match(/'pending_window' value must between 7 and 30 days. Received: 31/, too_long.message)
  end

  def test_admins_are_roles_and_anything_else_is_refused
    built, = build_stack do
      admin = RubyCdk::IAM::Role.new(self, "Admin", assumed_by: "lambda.amazonaws.com")
      RubyCdk::KMS::Key.new(self, "Key", admins: [ admin ])
    end

    RubyCdk::Test.template(built).has_resource_properties("AWS::IAM::Policy", {
      "PolicyDocument" => {
        "Statement" => [ {
          "Action" => RubyCdk::KMS::Key::ADMIN_ACTIONS,
          "Effect" => "Allow",
          "Resource" => { "Fn::GetAtt" => [ "KeyResource", "Arn" ] }
        } ]
      },
      "Roles" => [ { "Ref" => "AdminResource" } ]
    })

    error = assert_raises(RubyCdk::UsageError) do
      build_stack { RubyCdk::KMS::Key.new(self, "Key", admins: [ "arn:aws:iam::123456789012:role/TrustedAdmin" ]) }
    end
    assert_match(/admins takes IAM::Role identities, got "arn:aws:iam::123456789012:role\/TrustedAdmin"/, error.message)
    assert_match(/give it through policy: instead/, error.message)
  end

  def test_the_grant_action_sets_in_their_order
    app = build_app(env: TEST_ENV)
    stack = RubyCdk::Stack.new(app, "stack") do
      key = RubyCdk::KMS::Key.new(self, "Key")
      role = RubyCdk::IAM::Role.new(self, "Role", assumed_by: "lambda.amazonaws.com")
      key.grant_encrypt_decrypt(role)
      key.grant_sign_verify(role)
      key.grant(role, "kms:Custom")
    end

    statements = RubyCdk::Test.template(stack).get("Resources.RoleDefaultPolicy.Properties.PolicyDocument.Statement").as_array
    assert_equal [
      { "Action" => [ "kms:Decrypt", "kms:Encrypt", "kms:ReEncrypt*", "kms:GenerateDataKey*" ],
        "Effect" => "Allow", "Resource" => { "Fn::GetAtt" => [ "KeyResource", "Arn" ] } },
      { "Action" => [ "kms:Sign", "kms:Verify" ], "Effect" => "Allow",
        "Resource" => { "Fn::GetAtt" => [ "KeyResource", "Arn" ] } },
      { "Action" => "kms:Custom", "Effect" => "Allow", "Resource" => { "Fn::GetAtt" => [ "KeyResource", "Arn" ] } }
    ], statements
  end

  def test_a_grant_to_an_arn_principal_is_returned_unapplied
    stack, key = build_stack do
      RubyCdk::KMS::Key.new(self, "Key")
    end

    grant = key.grant_encrypt_decrypt("arn:aws:iam::111122223333:user/alice")

    refute grant.applied?
    assert_equal [ "kms:Decrypt", "kms:Encrypt", "kms:ReEncrypt*", "kms:GenerateDataKey*" ], grant.actions
    assert_equal [ { "Fn::GetAtt" => [ "KeyResource", "Arn" ] } ], grant.resource_arns
    RubyCdk::Test.template(stack).resource_count_is("AWS::IAM::Policy", 0)
  end

  def test_a_key_reference_is_a_key_an_arn_or_an_intrinsic
    _, key = build_stack do
      RubyCdk::KMS::Key.new(self, "Key")
    end

    assert_same key, RubyCdk::KMS.key_reference(key, "where")
    assert_equal KEY_ARN, RubyCdk::KMS.key_reference(KEY_ARN, "where")
    intrinsic = { "Fn::ImportValue" => "shared-key-arn" }
    assert_equal intrinsic, RubyCdk::KMS.key_reference(intrinsic, "where")
    assert_equal key.key_arn, RubyCdk::KMS.key_arn(key)
    assert_equal KEY_ARN, RubyCdk::KMS.key_arn(KEY_ARN)
  end

  def test_a_key_arn_without_a_key_id_is_refused_with_the_cdk_s_words
    [ "arn:aws:kms:us-east-1:123456789012:key", "arn:aws:kms:us-east-1:123456789012:key/",
      "arn::kms:us-east-1:123456789012:key/abc", "not-an-arn" ].each do |arn|
      error = assert_raises(RubyCdk::UsageError) { RubyCdk::KMS.key_reference(arn, "where") }

      assert_equal "where: KMS key ARN must be in the format 'arn:<partition>:kms:<region>:<account>:key/<keyId>', " \
        "got: '#{arn}'", error.message
    end
    error = assert_raises(RubyCdk::UsageError) { RubyCdk::KMS.key_reference(42, "where") }
    assert_equal "where takes a RubyCdk::KMS::Key, a key ARN or an intrinsic, got 42", error.message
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
end

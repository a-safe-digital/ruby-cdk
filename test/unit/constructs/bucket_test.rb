# frozen_string_literal: true

require "test_helper"
require "ruby_cdk/constructs"
require "ruby_cdk/test"
require "support/core_helpers"

# This tool's own tests of the S3 bucket, what no CDK case reaches here
# (docs/07-testing.md section 10).
class ConstructsBucketTest < CoreHelpers::TestCase
  def test_a_bucket_used_twice_carries_two_distinct_resources
    app = build_app(env: TEST_ENV)
    stack = RubyCdk::Stack.new(app, "stack") do
      RubyCdk::S3::Bucket.new(self, "Bucket", bucket_name: "one-two-three")
      RubyCdk::S3::Bucket.new(self, "Bucket2", bucket_name: "four-five-six")
    end
    template = RubyCdk::Test.template(stack)

    template.resource_count_is("AWS::S3::Bucket", 2)
    template.has_resource_properties("AWS::S3::Bucket", { "BucketName" => "one-two-three" })
    template.has_resource_properties("AWS::S3::Bucket", { "BucketName" => "four-five-six" })
  end

  def test_a_bucket_without_a_name_refers_to_its_resource
    built, bucket = build_stack do
      RubyCdk::S3::Bucket.new(self, "Bucket")
    end

    assert_equal({ "Ref" => "BucketResource" }, bucket.bucket_name)
    # A physical name left out stays out of the template, as the CDK's
    # physicalName does: CloudFormation names the bucket.
    template(built).has_resource_properties("AWS::S3::Bucket", {
      "BucketName" => RubyCdk::Test.absent()
    })
  end

  def test_the_objects_arn_carries_the_pattern
    _, bucket = build_stack do
      RubyCdk::S3::Bucket.new(self, "Bucket")
    end

    assert_equal(
      { "Fn::Join" => [ "", [ { "Fn::GetAtt" => [ "BucketResource", "Arn" ] }, "/home/*" ] ] },
      bucket.objects_arn("home/*")
    )
  end

  def test_public_access_block_takes_a_hash_and_false
    built, = build_stack do
      RubyCdk::S3::Bucket.new(self, "Bucket", public_access_block: { "IgnorePublicAcls" => false })
      RubyCdk::S3::Bucket.new(self, "Bucket2", public_access_block: false)
    end
    template = RubyCdk::Test.template(built)

    template.has_resource_properties("AWS::S3::Bucket", {
      "PublicAccessBlockConfiguration" => RubyCdk::Test.object_equals(
        "BlockPublicAcls" => true,
        "BlockPublicPolicy" => true,
        "IgnorePublicAcls" => false,
        "RestrictPublicBuckets" => true
      )
    })
    template.has_resource_properties("AWS::S3::Bucket", {
      "PublicAccessBlockConfiguration" => RubyCdk::Test.object_equals(
        "BlockPublicAcls" => false,
        "BlockPublicPolicy" => false,
        "IgnorePublicAcls" => false,
        "RestrictPublicBuckets" => false
      )
    })
  end

  def test_a_grant_to_an_arn_principal_is_returned_unapplied
    stack, bucket = build_stack do
      RubyCdk::S3::Bucket.new(self, "Bucket")
    end

    grant = bucket.grant_read("arn:aws:iam::111122223333:user/alice")

    assert_equal "arn:aws:iam::111122223333:user/alice", grant.principal_arn
    refute grant.applied?
    RubyCdk::Test.template(stack).resource_count_is("AWS::IAM::Policy", 0)
  end

  def test_encryption_takes_only_the_two_kinds_or_nil
    built, = build_stack do
      RubyCdk::S3::Bucket.new(self, "Bucket", encryption: nil)
    end

    RubyCdk::Test.template(built).template_matches({ "Resources" => { "BucketResource" => {
      "Type" => "AWS::S3::Bucket",
      "DeletionPolicy" => "RetainExceptOnCreate",
      "UpdateReplacePolicy" => "Retain",
      "Properties" => {
        "PublicAccessBlockConfiguration" => {
          "BlockPublicAcls" => true, "BlockPublicPolicy" => true, "IgnorePublicAcls" => true, "RestrictPublicBuckets" => true
        }
      }
    } } })
  end

  def test_an_unknown_encryption_is_refused
    error = assert_raises(RubyCdk::UsageError) do
      build_stack { RubyCdk::S3::Bucket.new(self, "Bucket", encryption: :unencrypted) }
    end

    assert_match(/encryption takes :s3_managed, :kms_managed, :kms or nil/, error.message)
  end

  def test_the_grants_of_a_kms_bucket_carry_the_key_s_actions
    built, = build_stack do
      key = RubyCdk::KMS::Key.new(self, "Key")
      bucket = RubyCdk::S3::Bucket.new(self, "Bucket", encryption: :kms, encryption_key: key)
      reader = RubyCdk::IAM::Role.new(self, "Reader", assumed_by: "lambda.amazonaws.com")
      writer = RubyCdk::IAM::Role.new(self, "Writer", assumed_by: "lambda.amazonaws.com")
      bucket.grant_read(reader, objects_key_pattern: "home/*")
      bucket.grant_read_write(writer)
    end
    template = RubyCdk::Test.template(built)

    # read: the s3 statement, then the key's read actions on the key's ARN.
    template.has_resource_properties("AWS::IAM::Policy", {
      "PolicyDocument" => {
        "Statement" => [
          {
            "Action" => [ "s3:GetObject*", "s3:GetBucket*", "s3:List*" ],
            "Effect" => "Allow",
            "Resource" => [
              { "Fn::GetAtt" => [ "BucketResource", "Arn" ] },
              { "Fn::Join" => [ "", [ { "Fn::GetAtt" => [ "BucketResource", "Arn" ] }, "/home/*" ] ] }
            ]
          },
          {
            "Action" => [ "kms:Decrypt", "kms:DescribeKey" ],
            "Effect" => "Allow",
            "Resource" => { "Fn::GetAtt" => [ "KeyResource", "Arn" ] }
          }
        ],
        "Version" => "2012-10-17"
      },
      "Roles" => [ { "Ref" => "ReaderResource" } ]
    })
    # read_write: the key's read and write actions, its Decrypt written once.
    template.has_resource_properties("AWS::IAM::Policy", {
      "PolicyDocument" => {
        "Statement" => [
          {
            "Action" => [
              "s3:GetObject*", "s3:GetBucket*", "s3:List*",
              "s3:DeleteObject*",
              "s3:PutObject", "s3:PutObjectLegalHold", "s3:PutObjectRetention",
              "s3:PutObjectTagging", "s3:PutObjectVersionTagging", "s3:Abort*"
            ],
            "Effect" => "Allow",
            "Resource" => [
              { "Fn::GetAtt" => [ "BucketResource", "Arn" ] },
              { "Fn::Join" => [ "", [ { "Fn::GetAtt" => [ "BucketResource", "Arn" ] }, "/*" ] ] }
            ]
          },
          {
            "Action" => [ "kms:Decrypt", "kms:DescribeKey", "kms:Encrypt", "kms:ReEncrypt*", "kms:GenerateDataKey*" ],
            "Effect" => "Allow",
            "Resource" => { "Fn::GetAtt" => [ "KeyResource", "Arn" ] }
          }
        ],
        "Version" => "2012-10-17"
      },
      "Roles" => [ { "Ref" => "WriterResource" } ]
    })
    template.resource_count_is("AWS::IAM::Policy", 2)
  end

  def test_a_kms_managed_bucket_grants_nothing_on_a_key
    built, = build_stack do
      bucket = RubyCdk::S3::Bucket.new(self, "Bucket", encryption: :kms_managed)
      bucket.grant_read_write(RubyCdk::IAM::Role.new(self, "Writer", assumed_by: "lambda.amazonaws.com"))
    end

    RubyCdk::Test.template(built).has_resource_properties("AWS::IAM::Policy", {
      "PolicyDocument" => {
        "Statement" => RubyCdk::Test.array_with([
          RubyCdk::Test.object_like("Effect" => "Allow", "Resource" => RubyCdk::Test.array_with([
            { "Fn::GetAtt" => [ "BucketResource", "Arn" ] }
          ]))
        ])
      }
    })
    statements = RubyCdk::Test.template(built).get("Resources.WriterDefaultPolicy.Properties.PolicyDocument.Statement").as_array
    assert_equal 1, statements.length
    refute statements.first["Action"].any? { |action| action.start_with?("kms:") }
  end

  def test_a_key_given_as_an_arn_is_written_and_granted_on
    arn = "arn:aws:kms:us-east-1:123456789012:key/1234abcd-12ab-34cd-56ef-1234567890ab"
    built, bucket = build_stack do
      RubyCdk::S3::Bucket.new(self, "Bucket", encryption: :kms, encryption_key: arn).tap do |bucket|
        bucket.grant_read(RubyCdk::IAM::Role.new(self, "Reader", assumed_by: "lambda.amazonaws.com"))
      end
    end
    template = RubyCdk::Test.template(built)

    assert_equal arn, bucket.encryption_key
    assert_equal :kms, bucket.encryption
    template.resource_count_is("AWS::KMS::Key", 0)
    template.has_resource_properties("AWS::S3::Bucket", {
      "BucketEncryption" => { "ServerSideEncryptionConfiguration" => [
        { "ServerSideEncryptionByDefault" => { "KMSMasterKeyID" => arn, "SSEAlgorithm" => "aws:kms" } }
      ] }
    })
    template.has_resource_properties("AWS::IAM::Policy", {
      "PolicyDocument" => { "Statement" => RubyCdk::Test.array_with([
        { "Action" => [ "kms:Decrypt", "kms:DescribeKey" ], "Effect" => "Allow", "Resource" => arn }
      ]) }
    })
  end

  def test_two_kms_buckets_get_a_key_each
    built, = build_stack do
      RubyCdk::S3::Bucket.new(self, "Bucket", encryption: :kms)
      RubyCdk::S3::Bucket.new(self, "Bucket2", encryption: :kms)
    end
    template = RubyCdk::Test.template(built)

    template.resource_count_is("AWS::KMS::Key", 2)
    template.has_resource_properties("AWS::KMS::Key", { "Description" => "Created by App/Stack/Bucket", "EnableKeyRotation" => true })
    template.has_resource_properties("AWS::KMS::Key", { "Description" => "Created by App/Stack/Bucket2", "EnableKeyRotation" => true })
    rule = [ "Properties", "BucketEncryption", "ServerSideEncryptionConfiguration", 0,
      "ServerSideEncryptionByDefault", "KMSMasterKeyID" ]
    assert_equal({ "Fn::GetAtt" => [ "BucketKeyResource", "Arn" ] },
      template.get([ "Resources", "BucketResource", *rule ]).as_object)
    assert_equal({ "Fn::GetAtt" => [ "Bucket2KeyResource", "Arn" ] },
      template.get([ "Resources", "Bucket2Resource", *rule ]).as_object)
  end

  def test_a_key_reference_of_the_wrong_kind_is_refused
    error = assert_raises(RubyCdk::UsageError) do
      build_stack { RubyCdk::S3::Bucket.new(self, "Bucket", encryption: :kms, encryption_key: 42) }
    end

    assert_equal "App/Stack/Bucket: encryption_key takes a RubyCdk::KMS::Key, a key ARN or an intrinsic, got 42", error.message
  end

  def test_the_name_validator_collects_every_broken_rule
    short = assert_raises(RubyCdk::UsageError) do
      build_stack { RubyCdk::S3::Bucket.new(self, "Bucket", bucket_name: "a") }
    end
    assert_match(/Invalid S3 bucket name \(value: a\)/, short.message)
    assert_match(/at least 3 and no more than 63/, short.message)

    edges = assert_raises(RubyCdk::UsageError) do
      build_stack { RubyCdk::S3::Bucket.new(self, "Bucket", bucket_name: "-x.") }
    end
    assert_match(/Invalid S3 bucket name \(value: -x\.\)/, edges.message)
    assert_match(/must start with a lowercase character or number \(offset: 0\)/, edges.message)
    assert_match(/must end with a lowercase character or number \(offset: 2\)/, edges.message)
  end

  def test_a_name_that_resembles_an_ip_address_is_refused
    error = assert_raises(RubyCdk::UsageError) do
      build_stack { RubyCdk::S3::Bucket.new(self, "Bucket", bucket_name: "1.2.3.4") }
    end

    assert_match(/must not resemble an IP address/, error.message)
  end

  def test_bucket_logical_id_public_access_true_and_additional_validations
    _, bucket = build_stack do
      RubyCdk::S3::Bucket.new(self, "Docs", public_access_block: true)
    end

    assert_equal "DocsResource", bucket.logical_id
    assert_equal RubyCdk::S3::Bucket::PUBLIC_ACCESS_BLOCK, bucket.public_access_block
    assert_raises(RubyCdk::UsageError) { bucket.objects_arn("") }

    assert_raises(RubyCdk::UsageError) { build_stack { RubyCdk::S3::Bucket.new(self, "B", bucket_name: 123) } }
    dot_dash = assert_raises(RubyCdk::UsageError) { build_stack { RubyCdk::S3::Bucket.new(self, "B", bucket_name: "abc.-def") } }
    assert_match(/dash next to period/, dot_dash.message)
    assert_raises(RubyCdk::UsageError) { build_stack { RubyCdk::S3::Bucket.new(self, "B", public_access_block: "yes") } }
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

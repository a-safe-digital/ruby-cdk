# frozen_string_literal: true

# Ported from the AWS CDK.
#
#   Origin:  packages/aws-cdk-lib/aws-s3/test/bucket.test.ts, in aws/aws-cdk
#   Commit:  c070afb54b9e4dbddd52a85a21077fe970354985 (main, read on 2026-11-25)
#   Licence: Apache-2.0. The AWS CDK's test scenarios; this file's wording is this repository's.
#
# The origin has 205 test declarations, 11 testDeprecated ones, one test.skip
# and seven test.each tables, of 7, 2, 2, 3, 2, 8 and 2 rows: 243 cases. Each
# ported one keeps its name, as a comment above the test, and what it
# expects. What changed to get there:
#
#   - The origin's `new Stack()` is `stack` here, `Template.fromStack` is
#     `template`; every whole-template expectation adds AWSTemplateFormatVersion
#     (with_format_version), which the serialization contract writes here always.
#   - The logical ID is the ids above the resource joined, never hashed
#     (D-004, D-029): MyBucketF68F3FF0 is MyBucketResource here.
#   - The grants are given to an IAM::Role, not to a User: this tool ships no
#     User construct, and a Role is the IGrantable every construct's grant
#     targets here. The statements are the origin's, the two resource ARNs
#     included; the policy carries Roles where the origin's carries Users, and
#     its PolicyName and logical ID are this tool's (no hash behind them).
#   - encryptionKey is encryption_key:, a RubyCdk::KMS::Key, a key ARN or an
#     intrinsic, and the refusals name it so. The key the bucket creates is
#     described by this tool's path of the bucket, App/Stack/MyBucket, where
#     the origin's names the CDK's, Default/MyBucket; MyBucketKeyC17130CF is
#     MyBucketKeyResource.
#   - The one test.each table with rows here, "exposes the effective
#     encryption mode for %p", runs as one test over its five rows, which is
#     why the line below says 18 tests.
#
# Changed expectations, stated next to the test:
#
#   - "default bucket": the CDK's default template carries no Properties at
#     all - it writes no PublicAccessBlockConfiguration, leaning on S3's
#     account-level default, and no BucketEncryption, because S3 applies SSE-S3
#     to every bucket without a rule. Here public access blocked on all four
#     settings and the SSE-S3 rule are written into the template, so that a
#     bucket is private and encrypted wherever it lands (architecture section 7
#     wins; the two rows are in section 21). The origin's expectation is
#     otherwise kept: nothing else is written, and the bucket is retained.
#   - "exposes the effective encryption mode for UNENCRYPTED": nil here, not
#     S3_MANAGED. A bucket built with encryption: nil has no rule, as the CDK's
#     UNENCRYPTED has none, and the mode reads as it is.
#
# Not ported, with the reason:
#
#   Not ported because this tool does not have the feature:
#   - CFN properties are type-validated during resolution (a Token made of a
#     number), and bucket validation skips tokenized values. There are no
#     tokens here: a physical name is a literal or nothing.
#   - the DSSE modes: bucket with DSSE_MANAGED encryption, fails if encryption
#     key is used with dsse managed encryption, dsse encryptionKey can specify
#     kms key, and the DSSE_MANAGED and DSSE rows of "exposes the effective
#     encryption mode for %p": five. This tool carries :s3_managed,
#     :kms_managed, :kms and nil.
#   - bucket with UNENCRYPTED encryption (deprecated in the origin). It asserts
#     a bucket with nothing written; here the default writes SSE-S3, and
#     encryption: nil is this tool's unencrypted bucket.
#   - reflects changes to the underlying encryption configuration. It edits
#     the L1 resource under the built L2.
#   - blockedEncryptionTypes, bucket with no encryption by default and
#     blockedEncryptionTypes, and bucket with default encryption and
#     blockedEncryptionTypes: five. No BlockedEncryptionTypes prop in this
#     wave.
#   - the name cases that read the CDK's own validator: fails with message on
#     invalid bucket names, the six validateBucketName cases, fails only if
#     bucket name has the consecutive symbols (..), (.-), (-.), and fails only
#     if bucket name resembles IP address: nine. Some are covered by the
#     ported name cases; the legacy-naming flag has no counterpart.
#   - the importing cases: the three a legacy-named bucket is imported with.
#     Lookups of existing resources are not in 0.1.0 (D-022).
#   - fromCfnBucket(): correctly resolves the bucketName and the bucketArn
#     property, the test.each table "reflects the 'encryption' property for
#     %s" (eight rows), reports an unknown 'encryption' when the configuration
#     is unresolved, allows setting the RemovalPolicy of the underlying
#     resource, allows overriding cross-stack reference strength, correctly
#     sets the default child, the two isWebsite cases, allows granting
#     permissions to Principals, allows granting public access by default,
#     does not allow granting public access for a Bucket that blocks it,
#     correctly fills the encryption key if the L1 references one, and allows
#     importing a BucketPolicy that references a Bucket: twenty-one. An L1
#     adopted by the L2 and resource policies: neither is a case here.
#   - enforceSSL, minimumTLSVersion, enforceSSL must be enabled for
#     minimumTLSVersion to work, and the deny-insecure-transport policy they
#     put on the bucket. The bootstrap stack writes that policy as an L1
#     (lib/ruby_cdk/bootstrap.rb); the prop joins when the policy machinery of
#     the constructs does.
#   - bucketKeyEnabled can be enabled with KMS, KMS_MANAGED, DSSE and
#     DSSE_MANAGED encryption (the two test.each tables of two rows), can be
#     enabled with SSE-S3, can not be enabled with UNENCRYPTED, and can NOT be
#     enabled with encryption undefined: seven. The prop is not carried.
#   - server access logging: logs to self and logs to separate bucket (the
#     nine the origin runs, the two deprecated UNENCRYPTED ones, and the one
#     it skips), Bucket with Server Access Logs, with Prefix, Access log
#     prefix given without bucket, Use simple prefix, Use partitioned prefix,
#     Allow Log delivery changes bucket Access Control should fail, skips
#     setting up access log ACL for an imported target, should use the
#     recommended policy when the flag is enabled, Log Delivery bucket policy
#     should properly set source bucket ARN/Account, and Log bucket has ACL
#     enabled when the feature flag is disabled: twenty-two. No logging
#     configuration prop in this wave.
#   - bucketNamePrefix and bucketNamespace (eleven), the test.each table
#     "bucket with ABAC status %s" (three), and "transitionDefaultMinimumObjectSize %s
#     can be specified" (two): sixteen. No such props here.
#   - object lock (eight). No object lock prop in this wave.
#   - public access block feature-flag cases (S3_PUBLIC_ACCESS_BLOCKED_BY_DEFAULT
#     disabled/enabled, twice over, and the BlockAcls / BLOCK_ACLS_ONLY
#     shapes), and the default and enabled block public access setting to
#     throw error msg (two). There are no feature flags here: the four
#     settings are always written, true by default, fillable from a Hash; and
#     no publicReadAccess prop.
#   - bucket with custom canned access control, ObjectOwnership is configured
#     when AccessControl is set, is not configured with AccessControl="Private",
#     Throws if ObjectOwnership and AccessControl do not match, and bucket with
#     objectOwnership set to BUCKET_OWNER_ENFORCED, BUCKET_OWNER_PREFERRED,
#     OBJECT_WRITER and undefined: eight. No ACL props here; S3's recommended
#     default (bucket owner enforced) applies as the service's own.
#   - the bucket policy cases: L2 addToResourcePolicy and L1
#     ResourceWithPolicies.of share a single bucket policy, addPermission
#     creates a bucket policy for an S3_MANAGED bucket (and the deprecated
#     UNENCRYPTED one), forBucket returns a permission statement (S3_MANAGED,
#     and the deprecated UNENCRYPTED one), arnForObjects returns a permission
#     statement (S3_MANAGED, and the deprecated UNENCRYPTED one) and accepts
#     multiple arguments (S3_MANAGED, and the deprecated UNENCRYPTED one):
#     nine. No addToResourcePolicy in this tool: grants go to the
#     principal's policy.
#   - removal policy can be used to specify behavior upon delete for an
#     S3_MANAGED bucket (and the deprecated UNENCRYPTED one). No removalPolicy
#     prop; the L1 resource's deletion_policy: is the way to write one.
#   - import/export: static import(ref) allows importing an existing bucket,
#     import does not create any resources, the test.each table "import with
#     encryption %p reports %p" (two rows), import can also be used to import
#     arbitrary ARNs, the region-suffix case, the bucketWebsiteUrl format
#     cases (four: two run, two deprecated) and import needs to specify a
#     valid bucket name: eleven (D-022).
#   - can grant read permissions to a CfnBucket, the six BucketGrants
#     cases (actionsOnObjectKeys and actionsOnBucketAndObjectKeys, three
#     each), urlForObject and s3UrlForObject: nine.
#   - the grants this tool does not have, and the grants that are not to an
#     identity: grantReadWrite's grant permissions to non-identity principal
#     and does not grant PutObjectAcl when the S3_GRANT_WRITE_WITHOUT_ACL
#     feature is enabled; grantWrite's with KMS key has appropriate
#     permissions for multipart uploads, does not grant PutObjectAcl and grant
#     only allowedActionPatterns when specified; grantPut's does not grant
#     PutObjectAcl; more grants; grantDelete, with a KMS Key; the cross-stack
#     permissions (in the same account and region, in different accounts, in
#     different accounts with a KMS Key); and grantPublicAccess (five):
#     sixteen. The grants of this tool are grant_read and grant_read_write, to
#     identities; the kms statements they add on a customer-managed key, which
#     the origin has no grantRead or grantReadWrite case for, are this tool's
#     own cases under test/unit/constructs.
#   - website configuration (nineteen, the isWebsite group included),
#     Bucket.fromBucketArn and Bucket.fromBucketName, the inventory cases
#     (three), autoDeleteObjects (three), transfer acceleration (three),
#     intelligent tiering (four), Event Bridge notification, replication
#     (eighteen), property injection (two), the deprecated azure cases, and
#     the rest of the prop surface. Each is a prop this wave does not carry;
#     the L1 resource: remains the way to write one, exactly as the CDK's
#     CfnBucket is.
#
# Parity: 243 cases in the origin; 22 ported; 221 not ported; 18 tests.

require "test_helper"
require "support/cdk_constructs"

class CdkConstructsBucketTest < CdkConstructs::TestCase
  def test_default_bucket
    # Changed: public access blocked on all four settings and the SSE-S3 rule
    # are written into the template here (see the header).
    built = stack do
      RubyCdk::S3::Bucket.new(self, "MyBucket")
    end

    template(built).template_matches(with_format_version(
      "Resources" => {
        "MyBucketResource" => {
          "Type" => "AWS::S3::Bucket",
          "DeletionPolicy" => "RetainExceptOnCreate",
          "UpdateReplacePolicy" => "Retain",
          "Properties" => {
            "BucketEncryption" => {
              "ServerSideEncryptionConfiguration" => [
                { "ServerSideEncryptionByDefault" => { "SSEAlgorithm" => "AES256" } }
              ]
            },
            "PublicAccessBlockConfiguration" => {
              "BlockPublicAcls" => true,
              "BlockPublicPolicy" => true,
              "IgnorePublicAcls" => true,
              "RestrictPublicBuckets" => true
            }
          }
        }
      }
    ))
  end

  def test_bucket_with_s3_managed_encryption
    built = stack do
      RubyCdk::S3::Bucket.new(self, "MyBucket", encryption: :s3_managed)
    end

    template(built).template_matches(with_format_version(
      "Resources" => {
        "MyBucketResource" => {
          "Type" => "AWS::S3::Bucket",
          "DeletionPolicy" => "RetainExceptOnCreate",
          "UpdateReplacePolicy" => "Retain",
          "Properties" => {
            "BucketEncryption" => {
              "ServerSideEncryptionConfiguration" => [
                { "ServerSideEncryptionByDefault" => { "SSEAlgorithm" => "AES256" } }
              ]
            },
            "PublicAccessBlockConfiguration" => {
              "BlockPublicAcls" => true,
              "BlockPublicPolicy" => true,
              "IgnorePublicAcls" => true,
              "RestrictPublicBuckets" => true
            }
          }
        }
      }
    ))
  end

  def test_bucket_with_kms_managed_encryption
    built = stack do
      RubyCdk::S3::Bucket.new(self, "MyBucket", encryption: :kms_managed)
    end

    template(built).template_matches(with_format_version(
      "Resources" => {
        "MyBucketResource" => {
          "Type" => "AWS::S3::Bucket",
          "DeletionPolicy" => "RetainExceptOnCreate",
          "UpdateReplacePolicy" => "Retain",
          "Properties" => {
            "BucketEncryption" => {
              "ServerSideEncryptionConfiguration" => [
                { "ServerSideEncryptionByDefault" => { "SSEAlgorithm" => "aws:kms" } }
              ]
            },
            "PublicAccessBlockConfiguration" => {
              "BlockPublicAcls" => true,
              "BlockPublicPolicy" => true,
              "IgnorePublicAcls" => true,
              "RestrictPublicBuckets" => true
            }
          }
        }
      }
    ))
  end

  def test_bucket_with_versioning_turned_on
    built = stack do
      RubyCdk::S3::Bucket.new(self, "MyBucket", versioned: true)
    end

    template(built).template_matches(with_format_version(
      "Resources" => {
        "MyBucketResource" => {
          "Type" => "AWS::S3::Bucket",
          "DeletionPolicy" => "RetainExceptOnCreate",
          "UpdateReplacePolicy" => "Retain",
          "Properties" => {
            "VersioningConfiguration" => { "Status" => "Enabled" },
            "BucketEncryption" => {
              "ServerSideEncryptionConfiguration" => [
                { "ServerSideEncryptionByDefault" => { "SSEAlgorithm" => "AES256" } }
              ]
            },
            "PublicAccessBlockConfiguration" => {
              "BlockPublicAcls" => true,
              "BlockPublicPolicy" => true,
              "IgnorePublicAcls" => true,
              "RestrictPublicBuckets" => true
            }
          }
        }
      }
    ))
  end

  def test_valid_bucket_names
    stack do
      RubyCdk::S3::Bucket.new(self, "MyBucket1", bucket_name: "abc.xyz-34ab")
      RubyCdk::S3::Bucket.new(self, "MyBucket2", bucket_name: "124.pp--33")
    end
  end

  def test_creating_bucket_with_underscore_in_name_throws_error
    assert_raises(RubyCdk::UsageError) do
      stack do
        RubyCdk::S3::Bucket.new(self, "TestBucket", bucket_name: "test_bucket_name")
      end
    end
  end

  def test_fails_if_bucket_name_has_less_than_3_or_more_than_63_characters
    assert_raises(RubyCdk::UsageError) do
      stack do
        RubyCdk::S3::Bucket.new(self, "MyBucket1", bucket_name: "a")
      end
    end

    assert_raises(RubyCdk::UsageError) do
      stack do
        RubyCdk::S3::Bucket.new(self, "MyBucket2", bucket_name: "x" * 64)
      end
    end
  end

  def test_fails_if_bucket_name_has_invalid_characters
    {
      "b@cket" => /offset: 1/,
      "bucKet" => /offset: 3/,
      "bučket" => /offset: 2/
    }.each do |name, expected|
      error = assert_raises(RubyCdk::UsageError) do
        stack do
          RubyCdk::S3::Bucket.new(self, "MyBucket", bucket_name: name)
        end
      end

      assert_match expected, error.message
    end
  end

  def test_fails_if_bucket_name_does_not_start_or_end_with_lowercase_character_or_number
    {
      "-ucket" => /offset: 0/,
      "bucke." => /offset: 5/
    }.each do |name, expected|
      error = assert_raises(RubyCdk::UsageError) do
        stack do
          RubyCdk::S3::Bucket.new(self, "MyBucket", bucket_name: name)
        end
      end

      assert_match expected, error.message
    end
  end

  def test_grant_read
    # Changed: granted to a Role, not to a User (see the header).
    built = stack do
      bucket = RubyCdk::S3::Bucket.new(self, "MyBucket")
      reader = RubyCdk::IAM::Role.new(self, "Reader", assumed_by: "lambda.amazonaws.com")
      bucket.grant_read(reader)
    end

    template(built).template_matches(with_format_version(
      "Resources" => {
        "ReaderDefaultPolicy" => {
          "Type" => "AWS::IAM::Policy",
          "Properties" => {
            "PolicyDocument" => {
              "Statement" => [
                {
                  "Action" => [ "s3:GetObject*", "s3:GetBucket*", "s3:List*" ],
                  "Effect" => "Allow",
                  "Resource" => [
                    { "Fn::GetAtt" => [ "MyBucketResource", "Arn" ] },
                    {
                      "Fn::Join" => [ "", [
                        { "Fn::GetAtt" => [ "MyBucketResource", "Arn" ] },
                        "/*"
                      ] ]
                    }
                  ]
                }
              ],
              "Version" => "2012-10-17"
            },
            "PolicyName" => "ReaderDefaultPolicy",
            "Roles" => [ { "Ref" => "ReaderResource" } ]
          }
        },
        "ReaderResource" => { "Type" => "AWS::IAM::Role" },
        "MyBucketResource" => { "Type" => "AWS::S3::Bucket" }
      }
    ))
  end

  def test_can_be_used_to_grant_reciprocal_permissions_to_an_identity
    # Changed: granted to a Role, not to a User (see the header); asserted on
    # the statement, the way the origin's describes block does.
    built = stack do
      bucket = RubyCdk::S3::Bucket.new(self, "MyBucket")
      user = RubyCdk::IAM::Role.new(self, "MyUser", assumed_by: "lambda.amazonaws.com")
      bucket.grant_read_write(user)
    end

    template(built).has_resource_properties("AWS::IAM::Policy", {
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
              { "Fn::GetAtt" => [ "MyBucketResource", "Arn" ] },
              {
                "Fn::Join" => [ "", [
                  { "Fn::GetAtt" => [ "MyBucketResource", "Arn" ] },
                  "/*"
                ] ]
              }
            ]
          }
        ],
        "Version" => "2012-10-17"
      },
      "Roles" => [ { "Ref" => "MyUserResource" } ]
    })
  end

  def test_fails_if_encryption_key_is_used_with_managed_encryption
    error = assert_raises(RubyCdk::UsageError) do
      stack do
        my_key = RubyCdk::KMS::Key.new(self, "MyKey")
        RubyCdk::S3::Bucket.new(self, "MyBucket", encryption: :kms_managed, encryption_key: my_key)
      end
    end

    assert_match(/encryption_key is specified, so 'encryption' must be set to KMS or DSSE/, error.message)
  end

  # fails if encryption key is used with encryption set to UNENCRYPTED
  # (testDeprecated in the origin)
  def test_fails_if_encryption_key_is_used_with_encryption_set_to_unencrypted
    error = assert_raises(RubyCdk::UsageError) do
      stack do
        my_key = RubyCdk::KMS::Key.new(self, "MyKey")
        RubyCdk::S3::Bucket.new(self, "MyBucket", encryption: nil, encryption_key: my_key)
      end
    end

    assert_match(/encryption_key is specified, so 'encryption' must be set to KMS or DSSE \(value: UNENCRYPTED\)/, error.message)
  end

  def test_fails_if_encryption_key_is_used_with_encryption_set_to_s3_managed
    error = assert_raises(RubyCdk::UsageError) do
      stack do
        my_key = RubyCdk::KMS::Key.new(self, "MyKey")
        RubyCdk::S3::Bucket.new(self, "MyBucket", encryption: :s3_managed, encryption_key: my_key)
      end
    end

    assert_match(/encryption_key is specified, so 'encryption' must be set to KMS or DSSE \(value: S3_MANAGED\)/, error.message)
  end

  def test_encryption_key_can_specify_kms_key
    built = stack do
      encryption_key = RubyCdk::KMS::Key.new(self, "MyKey", description: "hello, world")
      RubyCdk::S3::Bucket.new(self, "MyBucket", encryption_key: encryption_key, encryption: :kms)
    end

    template(built).resource_count_is("AWS::KMS::Key", 1)

    template(built).has_resource_properties("AWS::S3::Bucket", {
      "BucketEncryption" => {
        "ServerSideEncryptionConfiguration" => [
          {
            "ServerSideEncryptionByDefault" => {
              "KMSMasterKeyID" => { "Fn::GetAtt" => [ "MyKeyResource", "Arn" ] },
              "SSEAlgorithm" => "aws:kms"
            }
          }
        ]
      }
    })
  end

  def test_kms_key_is_generated_if_encryption_is_kms_and_no_encryption_key_is_specified
    built = stack do
      RubyCdk::S3::Bucket.new(self, "MyBucket", encryption: :kms)
    end

    # Changed: the description names this tool's path of the bucket (see the
    # header).
    template(built).has_resource_properties("AWS::KMS::Key", {
      "Description" => "Created by App/Stack/MyBucket",
      "EnableKeyRotation" => true
    })

    template(built).has_resource_properties("AWS::S3::Bucket", {
      "BucketEncryption" => {
        "ServerSideEncryptionConfiguration" => [
          {
            "ServerSideEncryptionByDefault" => {
              "KMSMasterKeyID" => { "Fn::GetAtt" => [ "MyBucketKeyResource", "Arn" ] },
              "SSEAlgorithm" => "aws:kms"
            }
          }
        ]
      }
    })
  end

  # exposes the effective encryption mode for %p: the five rows of the
  # origin's table that this tool's modes carry.
  def test_exposes_the_effective_encryption_mode
    effective = {}
    stack do
      effective[:none] = RubyCdk::S3::Bucket.new(self, "MyBucket").encryption
      # Changed: UNENCRYPTED reads as nil here, not S3_MANAGED (see the header).
      effective[:unencrypted] = RubyCdk::S3::Bucket.new(self, "MyBucket2", encryption: nil).encryption
      effective[:s3_managed] = RubyCdk::S3::Bucket.new(self, "MyBucket3", encryption: :s3_managed).encryption
      effective[:kms_managed] = RubyCdk::S3::Bucket.new(self, "MyBucket4", encryption: :kms_managed).encryption
      effective[:kms] = RubyCdk::S3::Bucket.new(self, "MyBucket5", encryption: :kms).encryption
    end

    assert_equal :s3_managed, effective[:none]
    assert_nil effective[:unencrypted]
    assert_equal :s3_managed, effective[:s3_managed]
    assert_equal :kms_managed, effective[:kms_managed]
    assert_equal :kms, effective[:kms]
  end

  # if a kms key is specified, it implies bucket is encrypted with kms (dah)
  def test_if_a_kms_key_is_specified_it_implies_bucket_is_encrypted_with_kms_dah
    built = stack do
      key = RubyCdk::KMS::Key.new(self, "MyKey")
      RubyCdk::S3::Bucket.new(self, "MyBucket", encryption_key: key)
    end

    template(built).has_resource_properties("AWS::S3::Bucket", {
      "BucketEncryption" => {
        "ServerSideEncryptionConfiguration" => [
          {
            "ServerSideEncryptionByDefault" => {
              "KMSMasterKeyID" => { "Fn::GetAtt" => [ "MyKeyResource", "Arn" ] },
              "SSEAlgorithm" => "aws:kms"
            }
          }
        ]
      }
    })
  end
end

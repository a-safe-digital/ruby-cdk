# frozen_string_literal: true

# Ported from the AWS CDK.
#
#   Origin:  packages/aws-cdk-lib/aws-logs/test/loggroup.test.ts, in aws/aws-cdk
#   Commit:  c070afb54b9e4dbddd52a85a21077fe970354985 (main, read on 2026-11-25)
#   Licence: Apache-2.0. The AWS CDK's test scenarios; this file's wording is this repository's.
#
# The origin holds 53 test declarations, 8 cases of which run through a
# dataDrivenTests helper (loggroup.test.ts:1604-1610, four calls of two rows
# each): 60 cases. Each ported one keeps its name, as a comment above the
# test, and what it expects. What changed to get there:
#
#   - The origin's `new Stack()` is `stack` here, `Template.fromStack` is
#     `template`; retention takes days as an Integer here and RetentionDays
#     there (ONE_WEEK is 7, TWO_YEARS is 731, INFINITE is :infinite).
#   - The logical ID is the ids above the resource joined, never hashed
#     (D-004, D-029): LogGroupF5B46931 is LogGroupResource here.
#   - The origin's LogGroupGrants collection (log-group-grants.ts) is the
#     group's own grant methods here, as the KMS port's KeyGrants are the
#     key's: grants.read is grant_read.
#
# Changed expectations, stated next to the test:
#
#   - "infinite retention/dont delete log group by default": the group is a
#     retained type here with RetainExceptOnCreate as the deletion policy and
#     Retain as the replace policy, where the CDK writes Retain on both
#     (architecture section 7 wins; the row is in section 21).
#   - "grant read" and "grants.read uses both the log group ARN and the log
#     stream ARN": the bare group ARN is written as an Fn::Sub over
#     CloudFormation's own pseudo parameters (this tool carries no partition,
#     region and account references to join), then the GetAtt Arn, so the two
#     resources of the origin's statement are here too.
#
# Not ported, with the reason:
#
#   Not ported because this tool does not have the feature:
#   - set kms key when provided, and allows an encryption key (KMS is
#     supported for DELIVERY): two. A KMS key on a group is a prop this wave
#     does not carry.
#   - infinite retention via legacy method (retention: Infinity), and
#     unresolved retention (a token as retention): two. Retention is an
#     Integer or :infinite here, and there are no tokens.
#   - the logGroupClass cases: INFREQUENT_ACCESS, STANDARD, DELIVERY (sets the
#     class and does not apply the default retention), DELIVERY with
#     RetentionDays.INFINITE refused, DELIVERY with an encryption key, DELIVERY
#     with deletion protection, DELIVERY with retention refused, DELIVERY with
#     a data protection policy refused, DELIVERY with field index policies
#     refused, STANDARD still applying the default retention, and the default
#     class: ten. No logGroupClass prop here.
#   - will delete log group if asked to, and enable deletion protection: two.
#     No removalPolicy or deletion-protection prop on this construct; the L1
#     resource's deletion_policy: is the way to write one, and section 7 keeps
#     the group retained.
#   - import from ARN (same region, different region) and import from name:
#     three. Lookups of existing resources are not in 0.1.0 (D-022).
#   - extractMetric and extractMetric with a "/" namespace: two. No metrics
#     here.
#   - the grants this tool does not have, and the grants that are not to an
#     identity of this stack: grants.read for an L1 log group, grants.actions
#     by default, grants.actions with given resource ARNs, grantRead on a
#     token ARN, grants.write on an L1 group, grantRead on an import by name,
#     grantRead to a service principal, grant with both ARN forms, grant on an
#     import by name, grant to a service principal, grant write to a service
#     principal on an L1 group, IAM users converted into account IDs, the
#     AnyPrincipal policy, imported values treated as ARNs, and the eight rows
#     of the dataDrivenTests imports (loggroups imported by name and by ARN
#     with the stream wildcard appended, twice over the grant forms): twenty-
#     two. Grants here go to constructs of this stack, and an L1 group has no
#     grant methods of its own.
#   - correctly returns physical name of the log group. The name is a Ref
#     here when none is given; the CDK returns a generated physical name.
#   - the data protection policy cases (custom name and description, a
#     string-based identifier, audit destinations, a custom identifier, mixed
#     managed and custom): five. No dataProtectionPolicy prop in this wave.
#   - the field index policy cases (four fields indexed, more than 20 indexes):
#     two. No fieldIndexPolicies prop in this wave.
#   - add subscription filter with custom name. No subscription filters here.
#   - encrypting log group with referenced alias, and create a Add Key
#     transformer against a log group: two. The KMS prop of the wave is a key
#     of the stack, not an alias or a transformer.
#
# Parity: 60 cases in the origin; 6 ported; 54 not ported.

require "test_helper"
require "support/cdk_constructs"

class CdkConstructsLogGroupTest < CdkConstructs::TestCase
  def test_fixed_retention
    built = stack do
      RubyCdk::Logs::LogGroup.new(self, "LogGroup", retention_days: 7)
    end

    template(built).has_resource_properties("AWS::Logs::LogGroup", {
      "RetentionInDays" => 7
    })
  end

  def test_default_retention
    built = stack do
      RubyCdk::Logs::LogGroup.new(self, "LogGroup")
    end

    template(built).has_resource_properties("AWS::Logs::LogGroup", {
      "RetentionInDays" => 731
    })
  end

  def test_infinite_retention_dont_delete_log_group_by_default
    # Changed: RetainExceptOnCreate as the deletion policy and Retain as the
    # replace policy, this tool's retention for the types the CDK retains
    # (see the header).
    built = stack do
      RubyCdk::Logs::LogGroup.new(self, "LogGroup", retention_days: :infinite)
    end

    template(built).template_matches(with_format_version(
      "Resources" => {
        "LogGroupResource" => {
          "Type" => "AWS::Logs::LogGroup",
          "DeletionPolicy" => "RetainExceptOnCreate",
          "UpdateReplacePolicy" => "Retain"
        }
      }
    ))
  end

  def test_grant_write
    # Changed: granted to a Role, not to a User (no User construct in this
    # wave); the policy carries Roles.
    built = stack do
      group = RubyCdk::Logs::LogGroup.new(self, "LogGroup")
      user = RubyCdk::IAM::Role.new(self, "User", assumed_by: "lambda.amazonaws.com")
      group.grant_write(user)
    end

    template(built).has_resource_properties("AWS::IAM::Policy", {
      "PolicyDocument" => {
        "Statement" => [ {
          "Action" => [ "logs:CreateLogStream", "logs:PutLogEvents" ],
          "Effect" => "Allow",
          "Resource" => { "Fn::GetAtt" => [ "LogGroupResource", "Arn" ] }
        } ],
        "Version" => "2012-10-17"
      },
      "Roles" => [ { "Ref" => "UserResource" } ]
    })
  end

  def test_grant_read
    # Changed: granted to a Role, not to a User; the bare group ARN is an
    # Fn::Sub over the pseudo parameters (see the header).
    built = stack do
      group = RubyCdk::Logs::LogGroup.new(self, "LogGroup")
      user = RubyCdk::IAM::Role.new(self, "User", assumed_by: "lambda.amazonaws.com")
      group.grant_read(user)
    end

    template(built).has_resource_properties("AWS::IAM::Policy", {
      "PolicyDocument" => {
        "Statement" => [ {
          "Action" => [ "logs:FilterLogEvents", "logs:GetLogEvents", "logs:GetLogGroupFields",
            "logs:DescribeLogGroups", "logs:DescribeLogStreams" ],
          "Effect" => "Allow",
          "Resource" => [
            {
              "Fn::Sub" => [
                "arn:${AWS::Partition}:logs:${AWS::Region}:${AWS::AccountId}:log-group:${Group}",
                { "Group" => { "Ref" => "LogGroupResource" } }
              ]
            },
            { "Fn::GetAtt" => [ "LogGroupResource", "Arn" ] }
          ]
        } ],
        "Version" => "2012-10-17"
      },
      "Roles" => [ { "Ref" => "UserResource" } ]
    })
  end

  # grants.read uses both the log group ARN and the log stream ARN
  #
  # The origin's LogGroupGrants collection is the group's own grant methods
  # here (see the header), so this is the same statement as grant read's.
  def test_grants_read_uses_both_the_log_group_arn_and_the_log_stream_arn
    built = stack do
      group = RubyCdk::Logs::LogGroup.new(self, "LogGroup")
      user = RubyCdk::IAM::Role.new(self, "User", assumed_by: "lambda.amazonaws.com")
      group.grant_read(user)
    end

    template(built).has_resource_properties("AWS::IAM::Policy", {
      "PolicyDocument" => {
        "Statement" => [ {
          "Action" => RubyCdk::Logs::LogGroup::READ_ACTIONS,
          "Effect" => "Allow",
          "Resource" => [
            {
              "Fn::Sub" => [
                "arn:${AWS::Partition}:logs:${AWS::Region}:${AWS::AccountId}:log-group:${Group}",
                { "Group" => { "Ref" => "LogGroupResource" } }
              ]
            },
            { "Fn::GetAtt" => [ "LogGroupResource", "Arn" ] }
          ]
        } ],
        "Version" => "2012-10-17"
      },
      "Roles" => [ { "Ref" => "UserResource" } ]
    })
  end
end

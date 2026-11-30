# frozen_string_literal: true

# Ported from the AWS CDK.
#
#   Origin:  packages/@aws-cdk/cloudformation-diff/test/diff-template.test.ts,
#            packages/@aws-cdk/cloudformation-diff/test/iam/broadening.test.ts
#            and packages/@aws-cdk/cloudformation-diff/test/network/
#            detect-changes.test.ts, in aws/aws-cdk-cli
#   Commit:  f7c9dca95f440a076c2abd61b66b984624b8548e (main, read on
#            2026-11-30; diff-template.test.ts first read at
#            eca1b73d682d7763955bec30ab5dd52bbc4327b6 on 2026-11-25, where it
#            holds the same 31 cases)
#   Licence: Apache-2.0
#
# The origins hold 41 cases: 31 in diff-template.test.ts (22 test
# declarations and 9 rows of two test.each tables), 8 in broadening.test.ts
# and 2 in detect-changes.test.ts. Each ported one keeps its name, as a
# comment above the test, and what it expects. The scenarios there run
# fullDiff(current, new) and read the TemplateDiff: here they run
# RubyCdk::Diff.of and read the same facts off RubyCdk::Diff::TemplateDiff --
# its change counts for the diff-template cases, and, for the broadening and
# the security group cases, diff.permissionsBroadened as the security view's
# broadening? and diff.securityGroupChanges as its rules.
#
# Changed, with nothing else in a case, an input or an outcome:
#   - jest's toBe/toEqual are asserts on the Ruby model: differenceCount is
#     change_count, resources.changes.X is resources[X], isAddition/isRemoval
#     are addition?/removal?, changeImpact is impact with the CDK's names
#     (WILL_REPLACE as :replace), propertyUpdates are the resource's
#     properties (this model carries the changed path rather than the
#     top-level property, so the assert names the path).
#   - "diffing any two arbitrary templates should not crash" runs the
#     fast-check property in the origin. The same property runs here over
#     200 template pairs drawn from a Random seeded once, so the run is
#     deterministic and still draws from shapes the origin's arbitraries
#     draw from (nesting, lists, scalars, intrinsic-looking objects).
#
# Not ported, with the reason, case by case:
#
#   The five describe('propertiesHiddenByChangeSet') cases read
#   propertiesHiddenByChangeSet, which answers which property differences a
#   described change set would hide from the template diff (its issue 2036).
#   This tool diffs the two templates through the port's get_template and
#   prices replacements from the schema model (architecture section 10); it
#   creates no change set to diff against, so there is nothing for the
#   function to answer and nothing to port. The substance the cases protect
#   -- that a value only resolved at deploy time is not reported as a change
#   because its text moved -- is a change-set fact, not a template fact.
#
# Parity: 41 cases in the origin; 36 ported; 5 not ported.

require "test_helper"
require "ruby_cdk/diff"

module CdkDiff
  class DiffTemplateTest < Minitest::Test
    POLICY_DOCUMENT = { "foo" => "Bar" }.freeze # Obviously a fake one!
    BUCKET_POLICY_RESOURCE = {
      "Type" => "AWS::S3::BucketPolicy",
      "Properties" => {
        "PolicyDocument" => POLICY_DOCUMENT,
        "Bucket" => { "Ref" => "BucketResource" }
      }
    }.freeze

    def test_when_there_is_no_difference
      bucket_name = "ShineyBucketName"
      current_template = {
        "Resources" => {
          "BucketPolicyResource" => BUCKET_POLICY_RESOURCE,
          "BucketResource" => { "Type" => "AWS::S3::Bucket", "Properties" => { "BucketName" => bucket_name } }
        }
      }
      # Making a JSON round-trip, because === is cheating!
      new_template = JSON.parse(JSON.generate(current_template))

      differences = RubyCdk::Diff.of(current_template, new_template)
      assert_equal 0, differences.change_count
    end

    def test_when_a_resource_is_created
      current_template = { "Resources" => {} }
      new_template = { "Resources" => { "BucketResource" => { "Type" => "AWS::S3::Bucket" } } }

      differences = RubyCdk::Diff.of(current_template, new_template)
      assert_equal 1, differences.change_count
      difference = differences.resources.fetch("BucketResource")
      assert_predicate difference, :addition?
      assert_equal "AWS::S3::Bucket", difference.new_type
      assert_equal :create, difference.impact
    end

    def test_when_a_resource_is_deleted_no_deletion_policy
      current_template = {
        "Resources" => {
          "BucketResource" => { "Type" => "AWS::S3::Bucket" },
          "BucketPolicyResource" => BUCKET_POLICY_RESOURCE
        }
      }
      new_template = { "Resources" => { "BucketResource" => { "Type" => "AWS::S3::Bucket" } } }

      differences = RubyCdk::Diff.of(current_template, new_template)
      assert_equal 1, differences.change_count
      difference = differences.resources.fetch("BucketPolicyResource")
      assert_predicate difference, :removal?
      assert_equal "AWS::S3::BucketPolicy", difference.old_type
      assert_equal :destroy, difference.impact
    end

    # test.each ["Retain", "RetainExceptOnCreate"]
    [ "Retain", "RetainExceptOnCreate" ].each do |deletion_policy|
      define_method("test_when_a_resource_is_deleted_deletion_policy_#{deletion_policy.downcase}") do
        current_template = {
          "Resources" => {
            "BucketResource" => { "Type" => "AWS::S3::Bucket" },
            "BucketPolicyResource" => {
              "Type" => "AWS::S3::BucketPolicy",
              "DeletionPolicy" => deletion_policy,
              "Properties" => {
                "PolicyDocument" => POLICY_DOCUMENT,
                "Bucket" => { "Ref" => "BucketResource" }
              }
            }
          }
        }
        new_template = { "Resources" => { "BucketResource" => { "Type" => "AWS::S3::Bucket" } } }

        differences = RubyCdk::Diff.of(current_template, new_template)
        assert_equal 1, differences.change_count
        difference = differences.resources.fetch("BucketPolicyResource")
        assert_predicate difference, :removal?
        assert_equal "AWS::S3::BucketPolicy", difference.old_type
        assert_equal :orphan, difference.impact
      end
    end

    def test_when_a_property_changes
      bucket_name = "ShineyBucketName"
      current_template = {
        "Resources" => {
          "QueueResource" => { "Type" => "AWS::SQS::Queue" },
          "BucketResource" => { "Type" => "AWS::S3::Bucket", "Properties" => { "BucketName" => bucket_name } }
        }
      }
      new_bucket_name = "#{bucket_name}-v2"
      new_template = {
        "Resources" => {
          "QueueResource" => { "Type" => "AWS::SQS::Queue" },
          "BucketResource" => { "Type" => "AWS::S3::Bucket", "Properties" => { "BucketName" => new_bucket_name } }
        }
      }

      differences = RubyCdk::Diff.of(current_template, new_template)
      assert_equal 1, differences.change_count
      difference = differences.resources.fetch("BucketResource")
      assert_equal "AWS::S3::Bucket", difference.old_type
      property = difference.properties.find { |candidate| candidate.name == "BucketName" }
      assert_equal bucket_name, property.old_value
      assert_equal new_bucket_name, property.new_value
      assert_equal :replace, property.impact
    end

    def test_change_in_dependencies_counts_as_a_simple_update
      # GIVEN
      current_template = {
        "Resources" => {
          "BucketResource" => { "Type" => "AWS::S3::Bucket", "DependsOn" => [ "SomeResource" ] }
        }
      }

      # WHEN
      new_template = {
        "Resources" => {
          "BucketResource" => { "Type" => "AWS::S3::Bucket", "DependsOn" => %w[SomeResource SomeOtherResource] }
        }
      }
      differences = RubyCdk::Diff.of(current_template, new_template)

      # THEN
      assert_equal 1, differences.change_count
      assert_equal :update, differences.resources.fetch("BucketResource").impact
    end

    def test_when_a_property_is_deleted
      bucket_name = "ShineyBucketName"
      current_template = {
        "Resources" => {
          "QueueResource" => { "Type" => "AWS::SQS::Queue" },
          "BucketResource" => { "Type" => "AWS::S3::Bucket", "Properties" => { "BucketName" => bucket_name } }
        }
      }
      new_template = {
        "Resources" => {
          "QueueResource" => { "Type" => "AWS::SQS::Queue" },
          "BucketResource" => { "Type" => "AWS::S3::Bucket" }
        }
      }

      differences = RubyCdk::Diff.of(current_template, new_template)
      assert_equal 1, differences.change_count
      difference = differences.resources.fetch("BucketResource")
      assert_equal "AWS::S3::Bucket", difference.old_type
      property = difference.properties.find { |candidate| candidate.name == "BucketName" }
      assert_equal bucket_name, property.old_value
      assert_nil property.new_value
      assert_equal :replace, property.impact
    end

    def test_when_a_property_is_added
      bucket_name = "ShineyBucketName"
      current_template = {
        "Resources" => {
          "QueueResource" => { "Type" => "AWS::SQS::Queue" },
          "BucketResource" => { "Type" => "AWS::S3::Bucket" }
        }
      }
      new_template = {
        "Resources" => {
          "QueueResource" => { "Type" => "AWS::SQS::Queue" },
          "BucketResource" => { "Type" => "AWS::S3::Bucket", "Properties" => { "BucketName" => bucket_name } }
        }
      }

      differences = RubyCdk::Diff.of(current_template, new_template)
      assert_equal 1, differences.change_count
      difference = differences.resources.fetch("BucketResource")
      assert_equal "AWS::S3::Bucket", difference.old_type
      property = difference.properties.find { |candidate| candidate.name == "BucketName" }
      assert_nil property.old_value
      assert_equal bucket_name, property.new_value
      assert_equal :replace, property.impact
    end

    def test_when_a_resource_type_changed
      current_template = {
        "Resources" => {
          "BucketResource" => { "Type" => "AWS::IAM::Policy", "Properties" => { "PolicyName" => "PolicyName" } }
        }
      }
      new_template = {
        "Resources" => {
          "BucketResource" => { "Type" => "AWS::S3::Bucket", "Properties" => { "BucketName" => "BucketName" } }
        }
      }

      differences = RubyCdk::Diff.of(current_template, new_template)
      assert_equal 1, differences.change_count
      difference = differences.resources.fetch("BucketResource")
      refute_nil difference
      assert_equal "AWS::IAM::Policy", difference.old_type
      assert_equal "AWS::S3::Bucket", difference.new_type
      assert_equal :replace, difference.impact
    end

    def test_resource_replacement_is_tracked_through_references
      # If a resource is replaced, then that change shows that references are
      # going to change. This may lead to replacement of downstream resources
      # if the reference is used in an immutable property, and so on.

      # GIVEN
      current_template = {
        "Resources" => {
          "Bucket" => { "Type" => "AWS::S3::Bucket", "Properties" => { "BucketName" => "Name1" } },
          "Queue" => { "Type" => "AWS::SQS::Queue", "Properties" => { "QueueName" => { "Ref" => "Bucket" } } },
          "Topic" => { "Type" => "AWS::SNS::Topic", "Properties" => { "TopicName" => { "Ref" => "Queue" } } }
        }
      }

      # WHEN
      new_template = {
        "Resources" => {
          "Bucket" => { "Type" => "AWS::S3::Bucket", "Properties" => { "BucketName" => "Name2" } },
          "Queue" => { "Type" => "AWS::SQS::Queue", "Properties" => { "QueueName" => { "Ref" => "Bucket" } } },
          "Topic" => { "Type" => "AWS::SNS::Topic", "Properties" => { "TopicName" => { "Ref" => "Queue" } } }
        }
      }
      differences = RubyCdk::Diff.of(current_template, new_template)

      # THEN
      assert_equal 3, differences.changes.length
    end

    def test_adding_and_removing_quotes_from_a_numeric_property_causes_no_changes
      cors_rules = ->(max_age) do
        { "CorsConfiguration" => { "CorsRules" => [ { "AllowedMethods" => [ "GET" ], "AllowedOrigins" => [ "*" ], "MaxAge" => max_age } ] } }
      end
      current_template = { "Resources" => { "Bucket" => { "Type" => "AWS::S3::Bucket", "Properties" => cors_rules.call(10) } } }
      new_template = { "Resources" => { "Bucket" => { "Type" => "AWS::S3::Bucket", "Properties" => cors_rules.call("10") } } }

      differences = RubyCdk::Diff.of(current_template, new_template)
      assert_equal 0, differences.changes.length

      differences = RubyCdk::Diff.of(new_template, current_template)
      assert_equal 0, differences.changes.length
    end

    def test_versions_are_correctly_detected_as_not_numbers
      current_template = {
        "Resources" => {
          "ImageBuilderComponent" => { "Type" => "AWS::ImageBuilder::Component", "Properties" => { "Platform" => "Linux", "Version" => "0.0.1" } }
        }
      }
      new_template = {
        "Resources" => {
          "ImageBuilderComponent" => { "Type" => "AWS::ImageBuilder::Component", "Properties" => { "Platform" => "Linux", "Version" => "0.0.2" } }
        }
      }

      differences = RubyCdk::Diff.of(current_template, new_template)
      assert_equal 1, differences.changes.length
    end

    def test_boolean_properties_are_considered_equal_with_their_stringified_counterparts
      # GIVEN
      current_template = {
        "Resources" => {
          "Bucket" => { "Type" => "AWS::S3::Bucket", "Properties" => { "PublicAccessBlockConfiguration" => { "BlockPublicAcls" => "true" } } }
        }
      }
      new_template = {
        "Resources" => {
          "Bucket" => { "Type" => "AWS::S3::Bucket", "Properties" => { "PublicAccessBlockConfiguration" => { "BlockPublicAcls" => true } } }
        }
      }

      # WHEN
      differences = RubyCdk::Diff.of(current_template, new_template)

      # THEN
      assert_equal 0, differences.change_count
    end

    def test_when_a_property_changes_including_equivalent_dependson
      # GIVEN
      bucket_name = "ShineyBucketName"
      current_template = {
        "Resources" => {
          "BucketResource" => { "Type" => "AWS::S3::Bucket", "DependsOn" => [ "SomeResource" ], "BucketName" => bucket_name }
        }
      }

      # WHEN
      new_bucket_name = "#{bucket_name}-v2"
      new_template = {
        "Resources" => {
          "BucketResource" => { "Type" => "AWS::S3::Bucket", "DependsOn" => [ "SomeResource" ], "BucketName" => new_bucket_name }
        }
      }

      # THEN
      differences = RubyCdk::Diff.of(current_template, new_template)
      assert_equal 1, differences.changes.length

      differences = RubyCdk::Diff.of(new_template, current_template)
      assert_equal 1, differences.changes.length
    end

    # test.each of the seven number-like formats
    [
      [ "0.31.1-prod", "0.31.2-prod" ],
      [ "8.0.5.5.4-identifier", "8.0.5.5.5-identifier" ],
      [ "1.1.1.1", "1.1.1.2" ],
      [ "1.2.3", "1.2.4" ],
      [ "2.2.2.2", "2.2.3.2" ],
      [ "3.3.3.3", "3.4.3.3" ],
      [ "2021-10-23T06:07:08.000Z", "2021-10-23T09:10:11.123Z" ]
    ].each_with_index do |(old_value, new_value), index|
      define_method("test_reports_a_change_when_a_string_property_with_a_number_like_format_changes_from_old_to_new_#{index}") do
        # GIVEN
        current_template = {
          "Resources" => {
            "BucketResource" => { "Type" => "AWS::S3::Bucket", "Properties" => { "Tags" => [ old_value ] } }
          }
        }
        new_template = {
          "Resources" => {
            "BucketResource" => { "Type" => "AWS::S3::Bucket", "Properties" => { "Tags" => [ new_value ] } }
          }
        }
        # WHEN
        differences = RubyCdk::Diff.of(current_template, new_template)

        # THEN
        assert_equal 1, differences.change_count
        difference = differences.resources.fetch("BucketResource")
        assert_equal "AWS::S3::Bucket", difference.old_type
        # The changed path is Tags[0], and this model carries the values of the
        # path rather than the whole list around it.
        property = difference.properties.find { |candidate| candidate.path == [ "Tags", 0 ] }
        assert_equal old_value, property.old_value
        assert_equal new_value, property.new_value
        assert_equal :update, property.impact
      end
    end

    def test_when_a_property_with_a_number_like_format_doesnt_change
      tags = [ "0.31.1-prod", "8.0.5.5.4-identifier", "1.1.1.1", "1.2.3" ]
      current_template = { "Resources" => { "BucketResource" => { "Type" => "AWS::S3::Bucket", "Properties" => { "Tags" => tags } } } }
      new_template = { "Resources" => { "BucketResource" => { "Type" => "AWS::S3::Bucket", "Properties" => { "Tags" => tags } } } }

      differences = RubyCdk::Diff.of(current_template, new_template)
      assert_equal 0, differences.change_count
      assert_empty differences.changes
    end

    def test_handles_a_resource_changing_its_type
      current_template = {
        "Resources" => {
          "FunctionApi" => { "Type" => "AWS::Serverless::Api", "Properties" => { "StageName" => "prod" } }
        }
      }
      new_template = {
        "Resources" => {
          "FunctionApi" => { "Type" => "AWS::ApiGateway::RestApi" }
        }
      }

      differences = RubyCdk::Diff.of(current_template, new_template)
      assert_equal 1, differences.change_count
      difference = differences.resources.fetch("FunctionApi")
      refute_predicate difference, :addition?
      refute_predicate difference, :removal?
      assert_equal "AWS::Serverless::Api", difference.old_type
      assert_equal "AWS::ApiGateway::RestApi", difference.new_type
      assert_empty difference.properties
      assert_equal({ "Type" => "AWS::ApiGateway::RestApi" }, difference.new_value)
      assert_equal({ "Properties" => { "StageName" => "prod" }, "Type" => "AWS::Serverless::Api" }, difference.old_value)
    end

    def test_diffing_any_two_arbitrary_templates_should_not_crash
      # We're not interested in making sure we find the right differences here
      # -- just that we're not crashing. The origin runs this property with
      # fast-check; here it runs over 200 pairs from a Random seeded once, so
      # the run is deterministic.
      random = Random.new(20_261_125)
      200.times do
        RubyCdk::Diff.of(arbitrary_template(random), arbitrary_template(random))
      end
    end

    # --- packages/@aws-cdk/cloudformation-diff/test/iam/broadening.test.ts

    # test('broadening is > adding of positive statements')
    def test_broadening_is_adding_of_positive_statements
      diff = RubyCdk::Diff.of({}, template("QueuePolicy" => queue_policy(%w[MyQueue], queue_statement("sqs:SendMessage"))))

      assert_predicate diff.security, :broadening?
    end

    # test('broadening is > permissions diff can be printed'): the origin
    # prints the security tables alone and expects no raise; here the same
    # view is rendered, and the statement table is what it shows.
    def test_broadening_permissions_diff_can_be_printed
      diff = RubyCdk::Diff.of({}, template("QueuePolicy" => queue_policy(%w[MyQueue], queue_statement("sqs:SendMessage"))))

      text = RubyCdk::Diff.render(diff, security_only: true)

      assert_includes text, "IAM Statement Changes"
      assert_includes text, "sqs:SendMessage"
    end

    # test('broadening is > adding of positive statements to an existing policy')
    def test_broadening_is_adding_of_positive_statements_to_an_existing_policy
      old = template("QueuePolicy" => queue_policy(%w[MyQueue], queue_statement("sqs:SendMessage")))
      new = template("QueuePolicy" => queue_policy(%w[MyQueue], queue_statement("sqs:SendMessage"), queue_statement("sqs:LookAtMessage")))

      assert_predicate RubyCdk::Diff.of(old, new).security, :broadening?
    end

    # test('broadening is > removal of not-statements')
    def test_broadening_is_removal_of_not_statements
      old = template("QueuePolicy" => resource("AWS::SQS::QueuePolicy", {
        "Queues" => [ { "Ref" => "MyQueue" } ],
        "PolicyDocument" => poldoc({ "Effect" => "Allow", "Action" => "sqs:SendMessage", "Resource" => "*",
          "NotPrincipal" => { "Service" => "sns.amazonaws.com" } })
      }))

      assert_predicate RubyCdk::Diff.of(old, {}).security, :broadening?
    end

    # test('broadening is > changing of resource target')
    def test_broadening_is_changing_of_resource_target
      old = template("QueuePolicy" => queue_policy(%w[MyQueue], queue_statement("sqs:SendMessage")))
      new = template("QueuePolicy" => queue_policy(%w[MyOtherQueue], queue_statement("sqs:SendMessage")))

      assert_predicate RubyCdk::Diff.of(old, new).security, :broadening?
    end

    # test('broadening is > addition of ingress rules')
    def test_broadening_is_addition_of_ingress_rules
      new = template("SG" => resource("AWS::EC2::SecurityGroup", {
        "SecurityGroupIngress" => [ { "CidrIp" => "1.2.3.4/8", "FromPort" => 80, "ToPort" => 80, "IpProtocol" => "tcp" } ]
      }))

      assert_predicate RubyCdk::Diff.of({}, new).security, :broadening?
    end

    # test('broadening is > addition of egress rules')
    def test_broadening_is_addition_of_egress_rules
      new = template("SG" => resource("AWS::EC2::SecurityGroup", {
        "SecurityGroupEgress" => [ {
          "DestinationSecurityGroupId" => { "Fn::GetAtt" => [ "ThatOtherGroup", "GroupId" ] },
          "FromPort" => 80, "ToPort" => 80, "IpProtocol" => "tcp"
        } ]
      }))

      assert_predicate RubyCdk::Diff.of({}, new).security, :broadening?
    end

    # test('broadening is not > removal of positive statements from an existing policy')
    def test_broadening_is_not_removal_of_positive_statements_from_an_existing_policy
      old = template("QueuePolicy" => queue_policy(%w[MyQueue], queue_statement("sqs:SendMessage"), queue_statement("sqs:LookAtMessage")))
      new = template("QueuePolicy" => queue_policy(%w[MyQueue], queue_statement("sqs:SendMessage")))

      refute_predicate RubyCdk::Diff.of(old, new).security, :broadening?
    end

    # --- packages/@aws-cdk/cloudformation-diff/test/network/detect-changes.test.ts

    # test('detect addition of all types of rules'): the inline lists of a
    # group and the rule resources of their own, read into one set of
    # additions with the group, the protocol, the ports and the peer the
    # origin's toJson carries.
    def test_detect_addition_of_all_types_of_rules
      new = template(
        "SG" => resource("AWS::EC2::SecurityGroup", {
          "SecurityGroupIngress" => [ { "CidrIp" => "1.2.3.4/8", "FromPort" => 80, "ToPort" => 80, "IpProtocol" => "tcp" } ],
          "SecurityGroupEgress" => [ {
            "DestinationSecurityGroupId" => { "Fn::GetAtt" => [ "ThatOtherGroup", "GroupId" ] },
            "FromPort" => 80, "ToPort" => 80, "IpProtocol" => "tcp"
          } ]
        }),
        "InRule" => resource("AWS::EC2::SecurityGroupIngress", {
          "GroupId" => { "Fn::GetAtt" => [ "SG", "GroupId" ] },
          "FromPort" => -1, "ToPort" => -1, "IpProtocol" => "icmp", "SourcePrefixListId" => "pl-1234"
        }),
        "OutRule" => resource("AWS::EC2::SecurityGroupEgress", {
          "GroupId" => { "Fn::GetAtt" => [ "SG", "GroupId" ] },
          "FromPort" => -1, "ToPort" => -1, "IpProtocol" => "udp", "CidrIp" => "7.8.9.0/24"
        })
      )

      rules = RubyCdk::Diff.of({}, new).security

      assert_equal [
        { "direction" => "ingress", "group_id" => "${SG.GroupId}", "ip_protocol" => "tcp", "from_port" => 80, "to_port" => 80,
          "peer" => { "kind" => "cidr-ip", "ip" => "1.2.3.4/8" } },
        { "direction" => "ingress", "group_id" => "${SG.GroupId}", "ip_protocol" => "icmp", "from_port" => -1, "to_port" => -1,
          "peer" => { "kind" => "prefix-list", "prefix_list_id" => "pl-1234" } }
      ], rules.rule_additions.select { |rule| rule.direction == :ingress }.map(&:to_h)
      assert_equal [
        { "direction" => "egress", "group_id" => "${SG.GroupId}", "ip_protocol" => "tcp", "from_port" => 80, "to_port" => 80,
          "peer" => { "kind" => "security-group", "security_group_id" => "${ThatOtherGroup.GroupId}" } },
        { "direction" => "egress", "group_id" => "${SG.GroupId}", "ip_protocol" => "udp", "from_port" => -1, "to_port" => -1,
          "peer" => { "kind" => "cidr-ip", "ip" => "7.8.9.0/24" } }
      ], rules.rule_additions.select { |rule| rule.direction == :egress }.map(&:to_h)
      assert_empty rules.rule_removals
    end

    # test('detect a rule moving from one security group to a different one'):
    # the same rule shape on another group is a removal and an addition, not
    # an unchanged rule.
    def test_detect_a_rule_moving_from_one_security_group_to_a_different_one
      old = template(
        "WebSG" => resource("AWS::EC2::SecurityGroup", {
          "SecurityGroupIngress" => [ { "CidrIp" => "10.0.0.0/24", "FromPort" => 22, "ToPort" => 22, "IpProtocol" => "tcp" } ]
        }),
        "DbSG" => resource("AWS::EC2::SecurityGroup", {})
      )
      new = template(
        "WebSG" => resource("AWS::EC2::SecurityGroup", {}),
        "DbSG" => resource("AWS::EC2::SecurityGroup", {
          "SecurityGroupIngress" => [ { "CidrIp" => "10.0.0.0/24", "FromPort" => 22, "ToPort" => 22, "IpProtocol" => "tcp" } ]
        })
      )

      rules = RubyCdk::Diff.of(old, new).security

      assert_equal [ "${DbSG.GroupId}" ], rules.rule_additions.map(&:group_id)
      assert_equal [ "${WebSG.GroupId}" ], rules.rule_removals.map(&:group_id)
    end

    def test_metadata_changes_are_rendered_in_the_diff
      # GIVEN
      current_template = {
        "Resources" => {
          "BucketResource" => {
            "Type" => "AWS::S3::Bucket",
            "BucketName" => "magic-bucket",
            "Metadata" => { "aws:cdk:path" => "/foo/BucketResource" }
          }
        }
      }

      # WHEN
      new_template = {
        "Resources" => {
          "BucketResource" => {
            "Type" => "AWS::S3::Bucket",
            "BucketName" => "magic-bucket",
            "Metadata" => { "aws:cdk:path" => "/bar/BucketResource" }
          }
        }
      }

      # THEN
      differences = RubyCdk::Diff.of(current_template, new_template)
      assert_equal 1, differences.change_count

      differences = RubyCdk::Diff.of(new_template, current_template)
      assert_equal 1, differences.changes.length
    end

    private

    # The origin's util.template, util.resource and util.poldoc, which its
    # scenarios build their fixtures with.
    def template(resources)
      { "Resources" => resources }
    end

    def resource(type, properties)
      { "Type" => type, "Properties" => properties }
    end

    def poldoc(*statements)
      { "Version" => "2012-10-17", "Statement" => statements }
    end

    # The queue policy resource of the broadening cases: the queues the policy
    # attaches to, and the statements of its document.
    def queue_policy(queues, *statements)
      resource("AWS::SQS::QueuePolicy", { "Queues" => queues.map { |name| { "Ref" => name } }, "PolicyDocument" => poldoc(*statements) })
    end

    def queue_statement(action)
      { "Effect" => "Allow", "Action" => action, "Resource" => "*", "Principal" => { "Service" => "sns.amazonaws.com" } }
    end

    # Shapes the origin's arbitraryTemplate draws from: keys with template-ish
    # names, values that are scalars, lists, or one-key intrinsic objects.
    def arbitrary_template(random)
      resources = 3.times.to_h do |index|
        [ "Resource#{index}", { "Type" => pick(random, TYPES), "Properties" => arbitrary_value(random, 2) } ]
      end
      { "Resources" => resources }
    end

    TYPES = %w[AWS::S3::Bucket AWS::SQS::Queue AWS::SNS::Topic AWS::IAM::Role AWS::CloudFormation::Stack].freeze
    SCALARS = [ "text", 42, true, nil, "0.31.1-prod", "" ].freeze
    INTRINSICS = [ { "Ref" => "Resource0" }, { "Fn::GetAtt" => [ "Resource0", "Arn" ] }, { "Fn::Join" => [ "", [ "a", "b" ] ] } ].freeze

    def pick(random, list)
      list[random.rand(list.length)]
    end

    def arbitrary_value(random, depth)
      shape = random.rand(depth.positive? ? 4 : 2)
      case shape
      when 0 then pick(random, SCALARS)
      when 1 then Array.new(random.rand(3)) { arbitrary_value(random, 0) }
      when 2 then pick(random, INTRINSICS)
      else (random.rand(3) + 1).times.to_h { |index| [ "Key#{index}", arbitrary_value(random, depth - 1) ] }
      end
    end
  end
end

# frozen_string_literal: true

require "test_helper"
require "ruby_cdk/diff"

module DiffTests
  # The security view (architecture section 10): the statements a template
  # carries, found exact by resource type and by the property names AWS
  # publishes policy documents in, and the capabilities the new template asks
  # of CloudFormation that the deployed one did not. The CDK's broadening and
  # statement cases are ported beside these, in test/cdk/diff/.
  class SecurityTest < Minitest::Test
    def test_the_statements_of_an_added_role_policy_are_found
      diff = diff_with(role("Readers", policies: [ statement_policy("Read", "s3:ListBucket") ]))

      assert_equal 1, diff.security.statement_additions.length
      rendered = diff.security.statement_additions.first.render
      assert_equal "Allow", rendered[:effect]
      assert_equal "s3:ListBucket", rendered[:action]
      # An identity's inline policy applies to the identity: its principal is
      # the resource (the CDK's readIdentityPolicies).
      assert_equal "AWS:${Readers}", rendered[:principal]
    end

    def test_a_statement_that_was_already_deployed_reports_nothing
      policy = [ statement_policy("Read", "s3:ListBucket") ]
      diff = RubyCdk::Diff.of({ "Resources" => role("Readers", policies: policy) },
        { "Resources" => role("Readers", policies: policy) })

      refute_predicate diff.security, :has_changes?
    end

    def test_a_removed_statement_is_a_removal
      old = { "Resources" => role("Readers", policies: [ statement_policy("Read", "s3:ListBucket") ]) }
      new = { "Resources" => role("Readers", policies: []) }

      assert_equal 1, RubyCdk::Diff.of(old, new).security.statement_removals.length
    end

    def test_a_changed_statement_is_a_removal_and_an_addition
      old = { "Resources" => role("Readers", policies: [ statement_policy("Read", "s3:ListBucket") ]) }
      new = { "Resources" => role("Readers", policies: [ statement_policy("Read", "s3:GetObject") ]) }
      security = RubyCdk::Diff.of(old, new).security

      assert_equal 1, security.statement_additions.length
      assert_equal 1, security.statement_removals.length
      assert_predicate security, :broadening?
    end

    def test_the_trust_policy_of_a_role_is_read_wherever_it_sits
      trust = { "Statement" => { "Effect" => "Allow", "Principal" => { "Service" => "sns.amazonaws.com" }, "Action" => "sts:AssumeRole" } }
      old = { "Resources" => role("Assumed") }
      new = { "Resources" => role("Assumed", assume: trust) }

      assert_equal 1, RubyCdk::Diff.of(old, new).security.statement_additions.length
    end

    def test_a_resource_policy_applies_to_the_resource_it_is_attached_to
      queue_policy = { "Type" => "AWS::SQS::QueuePolicy", "Properties" => {
        "Queues" => [ { "Ref" => "TheQueue" } ],
        "PolicyDocument" => { "Statement" => { "Effect" => "Allow", "Action" => "sqs:SendMessage", "Resource" => "*",
          "Principal" => { "Service" => "sns.amazonaws.com" } } }
      } }
      diff = RubyCdk::Diff.of({ "Resources" => {} }, { "Resources" => { "Policy" => queue_policy } })

      rendered = diff.security.statement_additions.first.render
      # The statement's resource is the queue the policy attaches to (the
      # CDK's readResourcePolicyResource); where the statement already names
      # "*", the CDK replaces the star with it.
      assert_equal "${TheQueue}", rendered[:resource]
    end

    def test_an_iam_policy_resource_reads_one_statement_set_per_principal
      policy = { "Type" => "AWS::IAM::Policy", "Properties" => {
        "Roles" => [ { "Ref" => "TheRole" } ],
        "Users" => [ { "Ref" => "TheUser" } ],
        "PolicyDocument" => { "Statement" => { "Effect" => "Allow", "Action" => "s3:*", "Resource" => "*" } }
      } }
      diff = RubyCdk::Diff.of({ "Resources" => {} }, { "Resources" => { "Policy" => policy } })

      principals = diff.security.statement_additions.map { |statement| statement.render[:principal] }
      assert_equal %w[AWS:${TheRole} AWS:${TheUser}], principals.sort
    end

    def test_a_lambda_permission_reads_as_the_statement_lambda_writes
      permission = { "Type" => "AWS::Lambda::Permission", "Properties" => {
        "Action" => "lambda:InvokeFunction", "FunctionName" => { "Ref" => "Fn" },
        "Principal" => "111122223333", "SourceArn" => "arn:aws:sns:eu-west-1:111122223333:topic"
      } }
      diff = RubyCdk::Diff.of({ "Resources" => {} }, { "Resources" => { "Invoke" => permission } })

      rendered = diff.security.statement_additions.first.render
      assert_equal "Allow", rendered[:effect]
      assert_equal "${Fn}", rendered[:resource]
      # The account principal reads as the CDK renders an object principal:
      # "key:value" of the one entry.
      assert_equal "AWS:arn:aws:iam::111122223333:root", rendered[:principal]
      assert_includes rendered[:condition], "AWS:SourceArn"
    end

    def test_policies_are_found_inside_types_the_cdk_cannot_scrutinize
      # A KMS key policy: the CDK's service metadata may not say this property
      # carries statements; ours reads every property name AWS publishes one in.
      key = { "Type" => "AWS::KMS::Key", "Properties" => {
        "KeyPolicy" => { "Statement" => { "Effect" => "Allow", "Action" => "kms:*", "Resource" => "*", "Principal" => { "AWS" => "arn:aws:iam::111122223333:root" } } }
      } }
      diff = RubyCdk::Diff.of({ "Resources" => {} }, { "Resources" => { "Key" => key } })

      assert_equal 1, diff.security.statement_additions.length
    end

    def test_managed_policy_attachments_are_their_own_table
      old = { "Resources" => role("Operator") }
      new = { "Resources" => role("Operator", managed_policy_arns: [ "arn:aws:iam::aws:policy/ReadOnlyAccess" ]) }
      security = RubyCdk::Diff.of(old, new).security

      assert_equal 1, security.managed_policy_additions.length
      assert_equal "${Operator}", security.managed_policy_additions.first.identity
      assert_equal "arn:aws:iam::aws:policy/ReadOnlyAccess", security.managed_policy_additions.first.arn
      assert_predicate security, :broadening?
    end

    def test_a_deny_added_does_not_broaden_but_a_deny_taken_away_does
      deny = { "Effect" => "Deny", "Action" => "s3:*", "Resource" => "*", "Principal" => "*" }
      allow = { "Effect" => "Allow", "Action" => "s3:GetObject", "Resource" => "*", "Principal" => "*" }

      # A Deny that appears narrows what the deployed template may do, so it is
      # not a broadening; the CDK's isNegativeStatement says which side counts.
      refute_predicate security_after(allow, deny).security, :broadening?
      assert_predicate security_after(deny, allow).security, :broadening?
    end

    def test_a_capability_affects_a_change_only_when_the_type_or_its_policies_change
      plain = RubyCdk::Diff.of({ "Resources" => queue_with("QueueName" => "a") }, { "Resources" => queue_with("QueueName" => "b") })
      refute plain.security.security_change?(plain.changes.first)

      role_change = RubyCdk::Diff.of({ "Resources" => role("R") }, { "Resources" => {} })
      assert role_change.security.security_change?(role_change.changes.first)
    end

    def test_a_capability_the_new_template_needs_is_reported_once
      old = { "Resources" => queue_with("QueueName" => "a") }
      resources = queue_with("QueueName" => "b")
      resources.merge!(role("NewRole"))
      new = { "Resources" => resources }

      assert_equal %w[CAPABILITY_IAM], RubyCdk::Diff.of(old, new).security.capabilities_added
    end

    def test_an_explicitly_named_iam_resource_needs_the_named_capability
      old = { "Resources" => queue_with("QueueName" => "a") }
      named = role("Named")
      named["Named"]["Properties"] = { "RoleName" => "explicit-name" }
      new = { "Resources" => named }

      assert_equal %w[CAPABILITY_IAM CAPABILITY_NAMED_IAM], RubyCdk::Diff.of(old, new).security.capabilities_added
    end

    def test_capabilities_already_deployed_are_not_reported_again
      template = { "Resources" => role("Steady") }

      assert_empty RubyCdk::Diff.of(template, template).security.capabilities_added
    end

    def test_the_machine_object_carries_the_view
      diff = diff_with(role("Readers", policies: [ statement_policy("Read", "s3:ListBucket") ]))
      object = diff.security.to_h

      assert_equal true, object["broadening"]
      assert_equal %w[CAPABILITY_IAM], object["capabilities_added"]
      assert_equal 1, object["statements"]["additions"].length
      assert_equal "s3:ListBucket", object["statements"]["additions"].first["actions"]["values"].first
      assert_equal({ "not" => false, "values" => [ "AWS:${Readers}" ] }, object["statements"]["additions"].first["principals"])
    end

    # --- security group rules and IAM Identity Center entries, which the CDK
    # --- counts too (its permissionsBroadened, iam-changes.ts:75-82, with its
    # --- rulesAdded beside it, diff/types.ts:125-127)

    def test_a_rule_resource_addition_broadens
      ingress = { "Type" => "AWS::EC2::SecurityGroupIngress", "Properties" => {
        "GroupId" => { "Ref" => "Group" }, "IpProtocol" => "tcp", "FromPort" => 22, "ToPort" => 22, "CidrIp" => "10.0.0.0/8" } }
      security = RubyCdk::Diff.of({ "Resources" => {} }, { "Resources" => { "Ssh" => ingress } }).security

      assert_equal 1, security.rule_additions.length
      rule = security.rule_additions.first
      assert_equal :ingress, rule.direction
      assert_equal "${Group}", rule.group_id
      assert_equal "tcp", rule.ip_protocol
      assert_equal 22, rule.from_port
      assert_equal({ "kind" => "cidr-ip", "ip" => "10.0.0.0/8" }, rule.peer)
      assert_predicate security, :broadening?
    end

    def test_an_inline_rule_added_to_a_group_broadens_and_a_rule_taken_away_does_not
      rules = ->(*cidrs) { cidrs.map { |cidr| { "CidrIp" => cidr, "FromPort" => 443, "ToPort" => 443, "IpProtocol" => "tcp" } } }
      deployed = { "Resources" => { "Web" => group({ "SecurityGroupIngress" => rules.call("10.0.0.0/8") }) } }
      opened = { "Resources" => { "Web" => group({ "SecurityGroupIngress" => rules.call("10.0.0.0/8", "0.0.0.0/0") }) } }
      closed = { "Resources" => { "Web" => group({ "SecurityGroupIngress" => [] }) } }

      opened_security = RubyCdk::Diff.of(deployed, opened).security
      assert_equal 1, opened_security.rule_additions.length
      assert_equal "${Web.GroupId}", opened_security.rule_additions.first.group_id
      assert_equal "Everyone (IPv4)", opened_security.rule_additions.first.describe_peer
      assert_predicate opened_security, :broadening?

      closed_security = RubyCdk::Diff.of(deployed, closed).security
      assert_equal 1, closed_security.rule_removals.length
      assert_empty closed_security.rule_additions
      assert_predicate closed_security, :has_changes?
      refute_predicate closed_security, :broadening?, "a hole closed is not a broadening"
    end

    def test_an_identity_center_addition_broadens_and_its_removal_does_not
      assignment = { "Type" => "AWS::SSO::Assignment", "Properties" => {
        "InstanceArn" => "arn:aws:sso:::instance/ssoins-1", "PermissionSetArn" => "arn:aws:sso:::permissionSet/p",
        "PrincipalId" => "pid", "PrincipalType" => "USER", "TargetId" => "111122223333", "TargetType" => "AWS_ACCOUNT" } }
      added = RubyCdk::Diff.of({ "Resources" => {} }, { "Resources" => { "Grant" => assignment } }).security
      assert_equal 1, added.sso_assignment_additions.length
      assert_equal "USER", added.sso_assignment_additions.first.principal_type
      assert_predicate added, :broadening?

      removed = RubyCdk::Diff.of({ "Resources" => { "Grant" => assignment } }, { "Resources" => {} }).security
      assert_equal 1, removed.sso_assignment_removals.length
      assert_predicate removed, :has_changes?
      refute_predicate removed, :broadening?
    end

    def test_the_permission_set_and_the_instance_configuration_broaden_when_added_or_changed
      named = ->(name) { { "Resources" => { "Set" => { "Type" => "AWS::SSO::PermissionSet", "Properties" => {
        "Name" => name, "InstanceArn" => "arn:aws:sso:::instance/ssoins-1" } } } } }
      configured = { "Resources" => { "Attrs" => { "Type" => "AWS::SSO::InstanceAccessControlAttributeConfiguration", "Properties" => {
        "InstanceArn" => "arn:aws:sso:::instance/ssoins-1",
        "AccessControlAttributes" => [ { "Key" => "dept", "Value" => { "Source" => [ "finance" ] } } ] } } } }

      both = named.call("readers")
      both["Resources"].merge!(configured["Resources"])
      added = RubyCdk::Diff.of({ "Resources" => {} }, both).security
      assert_equal 1, added.sso_permission_set_additions.length
      assert_equal 1, added.sso_instance_config_additions.length
      assert_predicate added, :broadening?

      renamed = RubyCdk::Diff.of(named.call("readers"), named.call("writers")).security
      assert_equal 1, renamed.sso_permission_set_additions.length
      assert_equal 1, renamed.sso_permission_set_removals.length
      assert_predicate renamed, :broadening?
    end

    def test_rules_and_identity_center_resources_are_security_changes_and_a_plain_group_is_not
      ruled = RubyCdk::Diff.of({ "Resources" => {} }, { "Resources" => { "Web" => group({ "SecurityGroupEgress" => [] }) } })
      assert ruled.security.security_change?(ruled.changes.first)

      plain = RubyCdk::Diff.of({ "Resources" => {} }, { "Resources" => { "Web" => group({}) } })
      refute plain.security.security_change?(plain.changes.first), "a group without rules is not one the view owns"

      permission_set = RubyCdk::Diff.of({ "Resources" => {} }, { "Resources" => { "Set" => {
        "Type" => "AWS::SSO::PermissionSet", "Properties" => { "Name" => "n", "InstanceArn" => "arn:aws:sso:::instance/i" } } } })
      assert permission_set.security.security_change?(permission_set.changes.first)
    end

    def test_the_machine_object_carries_the_rules_and_the_identity_center_entries
      resources = { "Web" => group({ "SecurityGroupIngress" => [ { "CidrIp" => "10.0.0.0/8", "FromPort" => 22, "ToPort" => 22, "IpProtocol" => "tcp" } ] }) }
      resources.merge!("Grant" => { "Type" => "AWS::SSO::Assignment", "Properties" => {
        "InstanceArn" => "arn:aws:sso:::instance/i", "PermissionSetArn" => "arn:aws:sso:::permissionSet/p",
        "PrincipalId" => "pid", "PrincipalType" => "USER", "TargetId" => "111122223333", "TargetType" => "AWS_ACCOUNT" } })
      object = RubyCdk::Diff.of({ "Resources" => {} }, { "Resources" => resources }).security.to_h

      assert_equal 1, object["security_group_rules"]["additions"].length
      assert_equal [ "ingress", "${Web.GroupId}", "tcp" ],
        object["security_group_rules"]["additions"].first.values_at("direction", "group_id", "ip_protocol")
      assert_equal 1, object["identity_center"]["assignments"]["additions"].length
      assert_equal "pid", object["identity_center"]["assignments"]["additions"].first["principal_id"]
    end

    def test_lambda_permission_renders_wildcard_and_service_principals
      wild = { "Type" => "AWS::Lambda::Permission", "Properties" => {
        "Action" => "lambda:InvokeFunction", "FunctionName" => "fn", "Principal" => "*"
      } }
      svc = { "Type" => "AWS::Lambda::Permission", "Properties" => {
        "Action" => "lambda:InvokeFunction", "FunctionName" => "fn", "Principal" => "s3.amazonaws.com"
      } }
      security = RubyCdk::Diff.of({ "Resources" => {} }, { "Resources" => { "Wild" => wild, "Svc" => svc } }).security
      principals = security.statement_additions.map { |statement| statement.render[:principal] }.sort

      assert_equal [ "*", "Service:s3.amazonaws.com" ], principals
    end

    def test_statements_render_intrinsics_arrays_scalars_and_serialized_expressions
      role_res = role("R", policies: [
        { "PolicyName" => "joined", "PolicyDocument" => { "Statement" => [
          { "Effect" => "Allow",
            "Action" => [ "s3:GetObject", 42 ],
            "Resource" => [
              { "Fn::Join" => [ "", [ "arn:", { "Ref" => "AWS::Partition" }, ":s3:::b" ] ] },
              { "Fn::Join" => "malformed" },
              { "Fn::Sub" => "arn:${AWS::AccountId}:s3:::c" }
            ] },
          { "Ref" => "DynamicStatement" }
        ] } }
      ])
      empty_policy = { "Empty" => { "Type" => "AWS::IAM::Policy", "Properties" => {
        "Roles" => [ "R" ], "PolicyDocument" => { "Statement" => nil }
      } } }
      security = RubyCdk::Diff.of({ "Resources" => {} }, { "Resources" => role_res.merge(empty_policy) }).security

      assert_equal 2, security.statement_additions.length
      normal = security.statement_additions.find { |s| s.serialized.nil? }
      serialized = security.statement_additions.find(&:serialized)

      assert_equal "42\ns3:GetObject", normal.render[:action]
      assert_includes normal.render[:resource], "arn:${AWS::Partition}:s3:::b"
      assert_includes normal.render[:resource], '{"Fn::Join":"malformed"}'
      assert_includes normal.render[:resource], '{"Fn::Sub":"arn:${AWS::AccountId}:s3:::c"}'
      assert_equal "${DynamicStatement}", serialized.serialized
      assert_equal({ "serialized" => "${DynamicStatement}" }, serialized.to_h)
      assert_equal "${DynamicStatement}", serialized.render[:resource]
    end

    def test_security_group_rule_describes_port_ranges_group_peers_prefix_lists_and_missing_peers
      rules = [
        { "IpProtocol" => "tcp", "FromPort" => 8000, "ToPort" => 8080, "SourceSecurityGroupId" => "sg-123" },
        { "IpProtocol" => "tcp", "FromPort" => 443, "ToPort" => 443, "SourcePrefixListId" => "pl-456" },
        { "IpProtocol" => "-1" }
      ]
      security = RubyCdk::Diff.of({ "Resources" => {} }, { "Resources" => { "Web" => group({ "SecurityGroupIngress" => rules }) } }).security

      protocols = security.rule_additions.map(&:describe_protocol).sort
      peers = security.rule_additions.map(&:describe_peer).sort
      assert_equal [ "Everything", "TCP 443", "TCP 8000-8080" ], protocols
      assert_equal [ "?", "pl-456", "sg-123" ], peers
    end

    def test_unchanged_managed_policies_and_identity_center_entries_match_and_serialize
      kept_arn = "arn:aws:iam::aws:policy/ReadOnlyAccess"
      added_arn = "arn:aws:iam::aws:policy/PowerUserAccess"
      assignment = { "Type" => "AWS::SSO::Assignment", "Properties" => {
        "InstanceArn" => "arn:aws:sso:::instance/i", "PermissionSetArn" => "arn:aws:sso:::permissionSet/p",
        "PrincipalId" => "pid", "PrincipalType" => "USER", "TargetId" => "111122223333", "TargetType" => "AWS_ACCOUNT"
      } }
      attrs = { "Type" => "AWS::SSO::InstanceAccessControlAttributeConfiguration", "Properties" => {
        "InstanceArn" => "arn:aws:sso:::instance/i",
        "AccessControlAttributes" => [ { "Key" => "dept", "Value" => { "Source" => [ "eng" ] } } ]
      } }
      pset = { "Type" => "AWS::SSO::PermissionSet", "Properties" => {
        "Name" => "ops", "InstanceArn" => "arn:aws:sso:::instance/i"
      } }
      old = { "Resources" => role("Op", managed_policy_arns: [ kept_arn ]).merge("Grant" => assignment, "Attrs" => attrs) }
      new = { "Resources" => role("Op", managed_policy_arns: [ kept_arn, added_arn ]).merge(
        "Grant" => assignment, "Attrs" => attrs, "NewAttrs" => attrs, "PSet" => pset
      ) }
      security = RubyCdk::Diff.of(old, new).security

      assert_equal [ added_arn ], security.managed_policy_additions.map(&:arn)
      assert_empty security.managed_policy_removals
      assert_empty security.sso_assignment_additions
      assert_equal 1, security.sso_instance_config_additions.length

      serialized = security.to_h
      assert_equal [ { "identity" => "${Op}", "arn" => added_arn } ], serialized["managed_policies"]["additions"]
      assert_equal "ops", serialized["identity_center"]["permission_sets"]["additions"].first["name"]
      assert_equal "${NewAttrs}", serialized["identity_center"]["instance_configs"]["additions"].first["logical_id"]
    end

    private

    # The AWS::EC2::SecurityGroup resource definition, its properties as
    # given.
    def group(properties)
      resource = { "Type" => "AWS::EC2::SecurityGroup" }
      resource["Properties"] = properties unless properties.empty?
      resource
    end

    def diff_with(resource)
      RubyCdk::Diff.of({ "Resources" => {} }, { "Resources" => resource })
    end

    # The security view after a role's one policy statement changed from the
    # first document to the second.
    def security_after(before, after)
      old_policy = { "PolicyName" => "p", "PolicyDocument" => { "Statement" => before } }
      new_policy = { "PolicyName" => "p", "PolicyDocument" => { "Statement" => after } }
      RubyCdk::Diff.of({ "Resources" => role("P", policies: [ old_policy ]) }, { "Resources" => role("P", policies: [ new_policy ]) })
    end

    def queue_with(properties)
      { "Queue" => { "Type" => "AWS::SQS::Queue", "Properties" => properties } }
    end

    def role(logical_id, policies: [], assume: nil, managed_policy_arns: nil)
      properties = { "AssumeRolePolicyDocument" => assume }.compact
      properties["Policies"] = policies unless policies.empty?
      properties["ManagedPolicyArns"] = managed_policy_arns if managed_policy_arns
      resource = { "Type" => "AWS::IAM::Role" }
      resource["Properties"] = properties unless properties.empty?
      { logical_id => resource }
    end

    def statement_policy(name, action)
      { "PolicyName" => name, "PolicyDocument" => { "Statement" => { "Effect" => "Allow", "Action" => action, "Resource" => "*" } } }
    end
  end
end

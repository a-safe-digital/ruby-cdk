# frozen_string_literal: true

require_relative "statement"
require_relative "security_group"
require_relative "identity_center"

module RubyCdk
  module Diff
    # The security view of a diff (architecture section 10): the IAM
    # statements a deployment adds or takes away, and the managed policies it
    # attaches, in a table of their own, with the capabilities the new
    # template needs that the deployed one did not. Beside them, the security
    # group rules it opens and closes and the IAM Identity Center entries it
    # adds or takes away, which the CDK's permissionsBroadened counts too
    # (diff/types.ts:125-127, iam-changes.ts:75-82,
    # security-group-changes.ts:95-98, all at f7c9dca95f440a076c2abd61b66b984624b8548e).
    #
    # The CDK's view is a heuristic: it reads a property only where AWS's
    # service metadata says the property may carry a policy, and warns for it
    # ("There may be security-related changes not in this list", its issue
    # 1299). Ours is exact by resource type and by the statements the template
    # carries: every resource of both templates is walked for the property
    # names that carry policy documents anywhere AWS publishes one, so a
    # statement cannot hide in a type the metadata does not mention. That is
    # the one line the command's help says it with. The rules and the Identity
    # Center entries are exact the other way round, as the CDK's are: named
    # resource types and the rule properties of a group.
    class Security
      # The property names that carry an IAM policy document, wherever AWS
      # publishes one: identity policies, resource policies, trust policies,
      # key policies, repository and domain access policies alike.
      POLICY_PROPERTIES = %w[PolicyDocument AssumeRolePolicyDocument KeyPolicy RepositoryPolicyText AccessPolicies].freeze

      # The identities whose inline Policies carry statements that apply to
      # the identity itself.
      IDENTITY_TYPES = %w[
        AWS::IAM::Role
        AWS::IAM::User
        AWS::IAM::Group
      ].freeze

      # The resource types whose one job is a policy attached to another
      # resource: the statement's resource is the sibling property that names
      # it.
      ATTACHED_POLICY_TYPES = %w[
        AWS::S3::BucketPolicy
        AWS::SQS::QueuePolicy
        AWS::SNS::TopicPolicy
      ].freeze

      # The types CloudFormation refuses a change set without a capability
      # for, and the properties that name an IAM resource explicitly. The same
      # eight types and five names deploy reads (deploy/capabilities.rb, both
      # from CloudFormation's change-set reference): the diff component reads a
      # table of its own, because the engine is not among its dependencies.
      CAPABILITY_TYPES = %w[
        AWS::IAM::AccessKey
        AWS::IAM::Group
        AWS::IAM::InstanceProfile
        AWS::IAM::ManagedPolicy
        AWS::IAM::Policy
        AWS::IAM::Role
        AWS::IAM::User
        AWS::IAM::UserToGroupAddition
      ].freeze
      NAME_PROPERTIES = %w[RoleName ManagedPolicyName UserName GroupName InstanceProfileName].freeze

      # The rule properties of a group, and the resources whose one job is a
      # rule on one: what the CDK scrutinizes as IngressRules and EgressRules,
      # and as IngressRuleResource and EgressRuleResource.
      RULE_PROPERTIES = %w[SecurityGroupIngress SecurityGroupEgress].freeze
      RULE_RESOURCE_TYPES = %w[
        AWS::EC2::SecurityGroupIngress
        AWS::EC2::SecurityGroupEgress
      ].freeze
      GROUP_TYPE = "AWS::EC2::SecurityGroup"

      # The IAM Identity Center resources whose additions the view counts, as
      # the CDK scrutinizes them (iam-changes.ts:30-37).
      IDENTITY_CENTER_TYPES = %w[
        AWS::SSO::PermissionSet
        AWS::SSO::Assignment
        AWS::SSO::InstanceAccessControlAttributeConfiguration
      ].freeze

      # One managed policy attachment: an identity, and the ARN attached to it.
      Attachment = Data.define(:identity, :arn) do
        def equal?(other)
          identity == other.identity && arn == other.arn
        end

        def to_h
          { "identity" => identity, "arn" => arn }
        end
      end

      # The statements of each side of the diff: additions are the ones the new
      # template carries that the deployed one does not, removals the reverse.
      # Managed policies the same, as attachments of an identity to an ARN.
      # Security group rules and IAM Identity Center entries the same, matched
      # one entry to one entry by what they say.
      attr_reader :statement_additions, :statement_removals, :managed_policy_additions, :managed_policy_removals
      attr_reader :rule_additions, :rule_removals
      attr_reader :sso_permission_set_additions, :sso_permission_set_removals
      attr_reader :sso_assignment_additions, :sso_assignment_removals
      attr_reader :sso_instance_config_additions, :sso_instance_config_removals
      attr_reader :capabilities_added

      def self.build(diff)
        statements_old = []
        statements_new = []
        policies_old = []
        policies_new = []
        rules_old = []
        rules_new = []
        permission_sets_old = []
        permission_sets_new = []
        assignments_old = []
        assignments_new = []
        instance_configs_old = []
        instance_configs_new = []

        diff.resources.each_value do |change|
          statements_old.concat(change_statements(change, :old))
          statements_new.concat(change_statements(change, :new))
          policies_old.concat(managed_policies(change, :old))
          policies_new.concat(managed_policies(change, :new))
          rules_old.concat(change_rules(change, :old))
          rules_new.concat(change_rules(change, :new))
          permission_sets_old.concat(change_sso_permission_sets(change, :old))
          permission_sets_new.concat(change_sso_permission_sets(change, :new))
          assignments_old.concat(change_sso_assignments(change, :old))
          assignments_new.concat(change_sso_assignments(change, :new))
          instance_configs_old.concat(change_sso_instance_configs(change, :old))
          instance_configs_new.concat(change_sso_instance_configs(change, :new))
        end

        capabilities = capability_set(diff_resources(diff, :new)) - capability_set(diff_resources(diff, :old))
        new(statement_additions: added(statements_new, statements_old), statement_removals: added(statements_old, statements_new),
          managed_policy_additions: added(policies_new, policies_old), managed_policy_removals: added(policies_old, policies_new),
          rule_additions: added(rules_new, rules_old), rule_removals: added(rules_old, rules_new),
          sso_permission_set_additions: added(permission_sets_new, permission_sets_old),
          sso_permission_set_removals: added(permission_sets_old, permission_sets_new),
          sso_assignment_additions: added(assignments_new, assignments_old),
          sso_assignment_removals: added(assignments_old, assignments_new),
          sso_instance_config_additions: added(instance_configs_new, instance_configs_old),
          sso_instance_config_removals: added(instance_configs_old, instance_configs_new),
          capabilities_added: capabilities)
      end

      def initialize(statement_additions:, statement_removals:, managed_policy_additions:, managed_policy_removals:,
        rule_additions:, rule_removals:, sso_permission_set_additions:, sso_permission_set_removals:,
        sso_assignment_additions:, sso_assignment_removals:, sso_instance_config_additions:, sso_instance_config_removals:,
        capabilities_added:)
        @statement_additions = statement_additions.freeze
        @statement_removals = statement_removals.freeze
        @managed_policy_additions = managed_policy_additions.freeze
        @managed_policy_removals = managed_policy_removals.freeze
        @rule_additions = rule_additions.freeze
        @rule_removals = rule_removals.freeze
        @sso_permission_set_additions = sso_permission_set_additions.freeze
        @sso_permission_set_removals = sso_permission_set_removals.freeze
        @sso_assignment_additions = sso_assignment_additions.freeze
        @sso_assignment_removals = sso_assignment_removals.freeze
        @sso_instance_config_additions = sso_instance_config_additions.freeze
        @sso_instance_config_removals = sso_instance_config_removals.freeze
        @capabilities_added = capabilities_added.freeze
      end

      def has_changes?
        statement_additions.any? || statement_removals.any? || managed_policy_additions.any? ||
          managed_policy_removals.any? || rule_additions.any? || rule_removals.any? ||
          sso_permission_set_additions.any? || sso_permission_set_removals.any? ||
          sso_assignment_additions.any? || sso_assignment_removals.any? ||
          sso_instance_config_additions.any? || sso_instance_config_removals.any? || capabilities_added.any?
      end

      # True when the deployment widens what the deployed template may do, the
      # CDK's permissionsBroadened (iam-changes.ts:75-82): a positive statement
      # granted, a negative one taken away, a managed policy attached, an IAM
      # Identity Center permission set, assignment or access-control attribute
      # configuration added -- or a security group rule added, the CDK's
      # rulesAdded (security-group-changes.ts:95-98), which its
      # permissionsBroadened counts with the IAM half (diff/types.ts:125-127).
      def broadening?
        statement_additions.any? { |statement| !statement.negative? } ||
          statement_removals.any?(&:negative?) ||
          managed_policy_additions.any? ||
          rule_additions.any? ||
          sso_permission_set_additions.any? || sso_assignment_additions.any? || sso_instance_config_additions.any?
      end

      # True when the change of this resource is one the security view owns: a
      # capability-affecting type, a policy document it carries, or a managed
      # policy it attaches, on either side of the diff; a rule of a group, a
      # rule resource of its own, or an IAM Identity Center resource.
      def security_change?(change)
        types = [ change.old_type, change.new_type ].compact
        types.any? { |type| CAPABILITY_TYPES.include?(type) || RULE_RESOURCE_TYPES.include?(type) || IDENTITY_CENTER_TYPES.include?(type) } ||
          change.old_type == "AWS::Lambda::Permission" || change.new_type == "AWS::Lambda::Permission" ||
          self.class.properties_of(change, :old)&.key?("ManagedPolicyArns") ||
          self.class.properties_of(change, :new)&.key?("ManagedPolicyArns") ||
          self.class.group_rule_change?(change) ||
          self.class.watched_property?(self.class.properties_of(change, :old)) ||
          self.class.watched_property?(self.class.properties_of(change, :new))
      end

      # The whole view for --json.
      def to_h
        {
          "broadening" => broadening?,
          "has_changes" => has_changes?,
          "capabilities_added" => capabilities_added,
          "statements" => {
            "additions" => statement_additions.map(&:to_h),
            "removals" => statement_removals.map(&:to_h)
          },
          "managed_policies" => {
            "additions" => managed_policy_additions.map(&:to_h),
            "removals" => managed_policy_removals.map(&:to_h)
          },
          "security_group_rules" => {
            "additions" => rule_additions.map(&:to_h),
            "removals" => rule_removals.map(&:to_h)
          },
          "identity_center" => {
            "permission_sets" => { "additions" => sso_permission_set_additions.map(&:to_h), "removals" => sso_permission_set_removals.map(&:to_h) },
            "assignments" => { "additions" => sso_assignment_additions.map(&:to_h), "removals" => sso_assignment_removals.map(&:to_h) },
            "instance_configs" => { "additions" => sso_instance_config_additions.map(&:to_h), "removals" => sso_instance_config_removals.map(&:to_h) }
          }
        }
      end

      # --- the walk that finds what a template carries

      # The statements of one side of one resource's change.
      def self.change_statements(change, side)
        type = side == :old ? change.old_type : change.new_type
        properties = properties_of(change, side)
        return [] if type.nil? || !properties.is_a?(Hash)

        read_statements(type, properties, change.logical_id)
      end

      def self.managed_policies(change, side)
        properties = properties_of(change, side)
        return [] unless properties.is_a?(Hash) && properties.key?("ManagedPolicyArns")

        arns = RenderIntrinsics.call(properties["ManagedPolicyArns"])
        Array(arns).map { |arn| Attachment.new(identity: "${#{change.logical_id}}", arn: arn) }
      end

      # The security group rules one side of one resource carries: the inline
      # lists of a group itself, and the rule resources of their own. This is
      # the CDK's IngressRules and EgressRules scrutiny beside its
      # IngressRuleResource and EgressRuleResource scrutiny
      # (security-group-changes.ts:23-46).
      def self.change_rules(change, side)
        type = side == :old ? change.old_type : change.new_type
        properties = properties_of(change, side)
        return [] if type.nil? || !properties.is_a?(Hash)

        case type
        when GROUP_TYPE
          inline_rules(properties["SecurityGroupIngress"], :ingress, change.logical_id) +
            inline_rules(properties["SecurityGroupEgress"], :egress, change.logical_id)
        when "AWS::EC2::SecurityGroupIngress"
          [ SecurityGroupRule.read(RenderIntrinsics.call(properties), :ingress) ]
        when "AWS::EC2::SecurityGroupEgress"
          [ SecurityGroupRule.read(RenderIntrinsics.call(properties), :egress) ]
        else []
        end
      end

      # The inline rules of one group: the list its SecurityGroupIngress or
      # SecurityGroupEgress property holds, each rule's group defaulted to the
      # group itself (the CDK's readInlineRules, whose ref is
      # "${LogicalId.GroupId}").
      def self.inline_rules(rules, direction, logical_id)
        return [] unless rules.is_a?(Array)

        group_ref = "${#{logical_id}.GroupId}"
        rules.filter_map do |rule|
          rendered = RenderIntrinsics.call(rule)
          SecurityGroupRule.read(rendered, direction, group_ref: group_ref) if rendered.is_a?(Hash)
        end
      end

      # The IAM Identity Center entries one side of one resource carries, read
      # after the intrinsics are rendered, under the resource's logical ID (the
      # CDK's readSsoPermissionSet, readSsoAssignments and
      # readSsoInstanceACAConfigs, iam-changes.ts:375-421).
      def self.change_sso_permission_sets(change, side)
        read_sso(change, side, "AWS::SSO::PermissionSet") do |rendered, logical_id|
          SsoPermissionSet.new(
            logical_id: "${#{logical_id}}",
            name: rendered["Name"],
            instance_arn: rendered["InstanceArn"],
            permissions_boundary: rendered["PermissionsBoundary"],
            customer_managed_policy_references: rendered["CustomerManagedPolicyReferences"]
          )
        end
      end

      def self.change_sso_assignments(change, side)
        read_sso(change, side, "AWS::SSO::Assignment") do |rendered, logical_id|
          SsoAssignment.new(
            logical_id: "${#{logical_id}}",
            instance_arn: rendered["InstanceArn"],
            permission_set_arn: rendered["PermissionSetArn"],
            principal_id: rendered["PrincipalId"],
            principal_type: rendered["PrincipalType"],
            target_id: rendered["TargetId"],
            target_type: rendered["TargetType"]
          )
        end
      end

      def self.change_sso_instance_configs(change, side)
        read_sso(change, side, "AWS::SSO::InstanceAccessControlAttributeConfiguration") do |rendered, logical_id|
          SsoInstanceAcaConfig.new(
            logical_id: "${#{logical_id}}",
            instance_arn: rendered["InstanceArn"],
            access_control_attributes: rendered["AccessControlAttributes"]
          )
        end
      end

      # The entries of one Identity Center type on one side: none, or the one
      # resource of that type rendered.
      def self.read_sso(change, side, type)
        properties = properties_of(change, side)
        return [] if (side == :old ? change.old_type : change.new_type) != type || !properties.is_a?(Hash)

        [ yield(RenderIntrinsics.call(properties), change.logical_id) ]
      end

      # True when either side of the change is a group that carries a rule
      # property: the change is one the rule table owns.
      def self.group_rule_change?(change)
        types = [ change.old_type, change.new_type ].compact
        return false unless types.include?(GROUP_TYPE)

        [ properties_of(change, :old), properties_of(change, :new) ].any? do |properties|
          properties.is_a?(Hash) && RULE_PROPERTIES.any? { |property| properties.key?(property) }
        end
      end

      def self.properties_of(change, side)
        value = side == :old ? change.old_value : change.new_value
        value.is_a?(Hash) ? value["Properties"] : nil
      end

      # The resource definitions of one side, for the capability table.
      def self.diff_resources(diff, side)
        diff.resources.each_value.filter_map do |change|
          value = side == :old ? change.old_value : change.new_value
          value if value.is_a?(Hash)
        end
      end

      # Multiset difference: what one side carries that the other does not,
      # matched one entry to one entry by what it says.
      def self.added(entries, against)
        unmatched = against.dup
        entries.reject do |entry|
          at = unmatched.find_index { |candidate| candidate.equal?(entry) }
          if at.nil?
            false
          else
            unmatched.delete_at(at)
            true
          end
        end
      end

      # True when any of the properties is one this view reads.
      def self.watched_property?(properties)
        return false unless properties.is_a?(Hash)

        walk(properties).any?
      end

      # The statements one resource's properties carry, exact by resource type.
      def self.read_statements(type, properties, logical_id)
        rendered = RenderIntrinsics.call(properties)

        return [ Statement.from_lambda_permission(rendered) ] if type == "AWS::Lambda::Permission"
        return identity_policy_resource(rendered, logical_id) if type == "AWS::IAM::Policy"
        return attached_policy_resource(rendered) if ATTACHED_POLICY_TYPES.include?(type)

        statements = []
        walk(rendered) { |path, value| statements.concat(policy_statements(type, path, value, logical_id)) }
        statements
      end

      # The walk: every property whose name carries a policy document, at any
      # depth of the resource's properties. This is what makes the view exact:
      # nothing the template carries as a statement can walk past it. Without
      # a block it answers the enumerator of the hits.
      def self.walk(value, path = [], &block)
        return enum_for(:walk, value, path) unless block

        case value
        when Hash
          value.each do |key, entry|
            here = path + [ key ]
            if POLICY_PROPERTIES.include?(key)
              block.call(here, entry)
            else
              walk(entry, here, &block)
            end
          end
        when Array
          value.each_with_index { |entry, index| walk(entry, path + [ index ], &block) }
        end
      end

      # The statements of one policy document found at one path, with the
      # defaults the place gives them:
      #
      # - the inline Policies of a Role, User or Group apply to the identity
      #   itself: their principal is the resource (the CDK's
      #   readIdentityPolicies);
      # - every other policy document applies to the resource that carries it,
      #   where the statement does not name one (the CDK's
      #   readResourceStatements).
      def self.policy_statements(type, path, value, logical_id)
        document = value.is_a?(Hash) && value["Statement"] ? value : nil
        return [] unless document

        statements = parse_statements(document["Statement"])
        if IDENTITY_TYPES.include?(type) && path.include?("Policies")
          statements.each { |statement| statement.principals.replace_empty_or_star("AWS:${#{logical_id}}") }
        else
          statements.each { |statement| statement.resources.replace_empty_or_star("${#{logical_id}.Arn}") }
        end
        statements
      end

      # AWS::IAM::Policy: one statement set per principal the policy attaches
      # to, each "AWS:" plus what the Roles, Users and Groups name (the CDK's
      # readIdentityPolicyResource).
      def self.identity_policy_resource(properties, logical_id)
        principals = Array(properties["Groups"]) + Array(properties["Users"]) + Array(properties["Roles"])
        document = properties["PolicyDocument"]
        return [] unless document.is_a?(Hash)

        principals.flat_map do |principal|
          statements = parse_statements(document["Statement"])
          statements.each { |statement| statement.principals.replace_empty_or_star("AWS:#{principal}") }
        end
      end

      # The policies attached to a resource of their own (a bucket policy, a
      # queue policy, a topic policy): the statement's resource is the
      # property that names the resource, the one key that is neither a policy
      # nor a name (the CDK's readResourcePolicyResource).
      def self.attached_policy_resource(properties)
        policy_keys = properties.keys.select { |key| key.include?("Policy") }
        resource_keys = properties.keys.select { |key| !policy_keys.include?(key) && !key.end_with?("Name") }
        resources = resource_keys.length == 1 ? properties[resource_keys.first] : "???"
        policy_key = policy_keys.first
        return [] if policy_key.nil? || !properties[policy_key].is_a?(Hash)

        Array(resources).flat_map do |resource|
          statements = parse_statements(properties[policy_key]["Statement"])
          statements.each { |statement| statement.resources.replace_empty_or_star(resource) }
        end
      end

      # parseStatements: one statement or a list of them. A Hash is one
      # statement, never a list of pairs.
      def self.parse_statements(value)
        statements = if value.nil?
          []
        elsif value.is_a?(Array)
          value
        else
          [ value ]
        end
        statements.map { |statement| Statement.new(statement) }
      end

      # The capabilities a template's resources ask of CloudFormation:
      # CAPABILITY_IAM for any of the eight types, CAPABILITY_NAMED_IAM with it
      # when one of them is named explicitly. The answer deploy computes for
      # the change set, computed here for the view.
      def self.capability_set(resources)
        iam = resources.select { |resource| CAPABILITY_TYPES.include?(resource["Type"]) }
        return [] if iam.empty?

        named = iam.any? do |resource|
          properties = resource["Properties"]
          properties.is_a?(Hash) && NAME_PROPERTIES.any? { |property| !properties[property].nil? }
        end
        named ? %w[CAPABILITY_IAM CAPABILITY_NAMED_IAM] : %w[CAPABILITY_IAM]
      end

      private_class_method :change_statements, :managed_policies, :change_rules, :inline_rules,
        :change_sso_permission_sets, :change_sso_assignments, :change_sso_instance_configs, :read_sso,
        :diff_resources, :added,
        :read_statements, :walk, :policy_statements, :identity_policy_resource,
        :attached_policy_resource, :parse_statements, :capability_set
    end
  end
end

# frozen_string_literal: true

module RubyCdk
  module Diff
    # The three IAM Identity Center resources the security view reads, the
    # CDK's SsoPermissionSet, SsoAssignment and SsoInstanceACAConfig
    # (cloudformation-diff, lib/iam/iam-identity-center.ts at
    # f7c9dca95f440a076c2abd61b66b984624b8548e): what the resource says,
    # rendered, under the names its summary tables print. An entry added is
    # what the CDK's hasAdditions answers on and what its
    # permissionsBroadened counts (iam-changes.ts:79-81); two entries are the
    # same when everything they say is the same, the CDK's deepEqual.
    SsoPermissionSet = Data.define(:logical_id, :name, :instance_arn, :permissions_boundary,
      :customer_managed_policy_references) do
      def equal?(other)
        other.is_a?(SsoPermissionSet) && self == other
      end

      def to_h
        {
          "logical_id" => logical_id,
          "name" => name,
          "instance_arn" => instance_arn,
          "permissions_boundary" => permissions_boundary,
          "customer_managed_policy_references" => customer_managed_policy_references
        }
      end
    end

    SsoAssignment = Data.define(:logical_id, :instance_arn, :permission_set_arn, :principal_id,
      :principal_type, :target_id, :target_type) do
      def equal?(other)
        other.is_a?(SsoAssignment) && self == other
      end

      def to_h
        {
          "logical_id" => logical_id,
          "instance_arn" => instance_arn,
          "permission_set_arn" => permission_set_arn,
          "principal_id" => principal_id,
          "principal_type" => principal_type,
          "target_id" => target_id,
          "target_type" => target_type
        }
      end
    end

    # AWS::SSO::InstanceAccessControlAttributeConfiguration
    SsoInstanceAcaConfig = Data.define(:logical_id, :instance_arn, :access_control_attributes) do
      def equal?(other)
        other.is_a?(SsoInstanceAcaConfig) && self == other
      end

      def to_h
        {
          "logical_id" => logical_id,
          "instance_arn" => instance_arn,
          "access_control_attributes" => access_control_attributes
        }
      end
    end
  end
end

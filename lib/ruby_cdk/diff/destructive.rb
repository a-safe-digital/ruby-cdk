# frozen_string_literal: true

module RubyCdk
  module Diff
    # The changes of a diff that replace, destroy or orphan an existing physical
    # resource: what `diff --fail-on=destructive` fails on and lists (the CDK's
    # findDestructiveChanges, lib/api/diff/destructive-changes.ts at
    # f7c9dca95f440a076c2abd61b66b984624b8548e, in aws/aws-cdk-cli).
    #
    # A changed resource counts when the impact of its change is one of the
    # four below. The impact is ResourceChange#impact: a removal is a destroy,
    # or an orphan when the deployed resource's DeletionPolicy retains it, and a
    # change of the Type, or of a create-only property, is a replacement.
    #
    # A resource of a type that is not a physical resource is never destructive
    # to remove. The CDK's set holds AWS::CDK::Metadata, and so does this one:
    # this tool synthesizes none, but a template the CDK deployed carries one.
    module Destructive
      # The impacts that make a change destructive (DESTRUCTIVE_IMPACTS).
      IMPACTS = %i[replace may_replace destroy orphan].freeze

      # Resource types that are not physical resources (IGNORED_RESOURCE_TYPES).
      IGNORED_TYPES = %w[AWS::CDK::Metadata].freeze

      # What an impact reads as, for a person (describeDestructiveImpact).
      WORDS = {
        replace: "will be replaced",
        may_replace: "may be replaced",
        destroy: "will be destroyed",
        orphan: "will be orphaned"
      }.freeze

      # One destructive change: the resource, its type and the impact. The
      # CDK's DestructiveChange without the stack, which the object belongs to,
      # and without a construct path, which this tool synthesizes none of.
      Change = Data.define(:logical_id, :resource_type, :impact) do
        # The machine object (--json).
        def to_h
          { "logical_id" => logical_id, "resource_type" => resource_type, "impact" => impact.to_s }
        end

        # The CDK's formatDestructiveChange, without the stack's name in front:
        # the type, the logical ID and the impact in a few words.
        def line
          [ resource_type, logical_id, Destructive.describe(impact) ].compact.join(" ")
        end
      end

      module_function

      # The destructive changes of one diff, in the diff's order: removals,
      # then additions, then updates. Only the resources that change are read.
      def of(diff)
        diff.changes.filter_map do |change|
          type = change.old_type || change.new_type
          next if IGNORED_TYPES.include?(type)

          Change.new(logical_id: change.logical_id, resource_type: type, impact: change.impact) if IMPACTS.include?(change.impact)
        end
      end

      # The impact in a few words.
      def describe(impact)
        WORDS.fetch(impact, impact.to_s)
      end
    end
  end
end

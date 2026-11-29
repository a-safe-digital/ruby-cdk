# frozen_string_literal: true

require_relative "errors"

module RubyCdk
  module Deploy
    # The parameter values a deploy sends, and whether they differ from the
    # ones deployed. The rule is the CDK's (ParameterValues in
    # lib/api/deployments/cfn-api.ts at f7c9dca95f440a076c2abd61b66b984624b8548e,
    # in aws/aws-cdk-cli): a value that is given wins, then the value the stack
    # was last deployed with, then the template's default; a parameter that has
    # none of the three is an error; a value for a parameter the template does
    # not declare is passed on, and CloudFormation reports the typo.
    #
    # Which values the stack has is the caller's decision, as it is the CDK's
    # (deploy-stack.ts:299-301 at the commit above): deployed is what
    # --previous-parameters hands over, and nil without it.
    class Parameters
      # CloudFormation resolves these at deploy time, so they can change with no local sign of it.
      SSM_TYPE_PREFIX = "AWS::SSM::Parameter::"

      # { parameter key => value }: what the stack will use, defaults included.
      attr_reader :values
      # What goes to create_change_set: an Array of
      # { parameter_key:, parameter_value: } and of
      # { parameter_key:, use_previous_value: true }. A parameter left to its
      # default is in neither.
      attr_reader :api

      # template is parsed; overrides is { key => value }; deployed is
      # { key => value } as the stack last had it, when the stack exists and
      # its values are to be used.
      def initialize(template, overrides = {}, deployed: nil)
        section = template["Parameters"]
        declared = section.is_a?(Hash) ? section : {}
        given = overrides.to_h.transform_keys(&:to_s)

        @values = {}
        @api = []
        missing = []
        declared.each do |key, spec|
          if given.key?(key)
            add(key, given[key])
          elsif deployed && deployed.key?(key)
            # Not given again: keep what the stack has, as the CDK sends it
            # (UsePreviousValue). A NoEcho value comes back masked and is sent
            # back masked, so a deploy with nothing new is recognised as such.
            @values[key] = text(deployed[key])
            @api << { parameter_key: key, use_previous_value: true }
          elsif spec.is_a?(Hash) && !spec["Default"].nil?
            @values[key] = text(spec["Default"])
          else
            missing << key
          end
        end
        if missing.any?
          raise ParametersMissing, "The following CloudFormation parameters are missing a value: #{missing.join(", ")}.\n" \
            "Run the command again with --parameters #{missing.map { |key| "#{key}=<value>" }.join(" ")}."
        end

        given.each { |key, value| add(key, value) unless declared.key?(key) || text(value).empty? }
        @resolved_by_cloud_formation = declared.values.any? do |spec|
          spec.is_a?(Hash) && spec["Type"].to_s.start_with?(SSM_TYPE_PREFIX)
        end
      end

      # True when a parameter's value is only known after CloudFormation resolved it.
      def resolved_by_cloud_formation?
        @resolved_by_cloud_formation
      end

      # deployed is { key => value } as the stack was last deployed.
      def changes?(deployed)
        return true if resolved_by_cloud_formation?

        current = deployed || {}
        current.any? { |key, value| !@values.key?(key) || text(value) != @values[key] } ||
          @values.any? { |key, _| !current.key?(key) }
      end

      private

      def add(key, value)
        @values[key] = text(value)
        @api << { parameter_key: key, parameter_value: @values[key] }
      end

      # A list parameter arrives as an Array; CloudFormation takes it as one comma-separated string.
      def text(value)
        value.is_a?(Array) ? value.map { |item| text(item) }.join(",") : value.to_s
      end
    end
  end
end

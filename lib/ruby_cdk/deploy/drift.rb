# frozen_string_literal: true

require "json"
require_relative "errors"
require_relative "poller"
require_relative "ports"

module RubyCdk
  module Deploy
    # What CloudFormation holds against what a stack should hold. The CDK's
    # drift action, read at f7c9dca95f440a076c2abd61b66b984624b8548e: detection
    # is started (DetectStackDrift, api/drift/drift.ts:22), followed to its end
    # (DescribeStackDriftDetectionStatus, drift.ts:76-112), and the per-resource
    # results are read whole (DescribeStackResourceDrifts, drift.ts:42-54).
    # The words are the CDK's: IN_SYNC reads "Resources In Sync"; UNKNOWN and
    # the resources CloudFormation says nothing about read "Unchecked
    # Resources", because they were not checked (drift-formatter.ts:101-107);
    # MODIFIED reads "Modified Resources" with its property differences;
    # DELETED reads "Deleted Resources". Only MODIFIED and DELETED count as
    # drift (drift-formatter.ts:116-118), and AWS::CDK::Metadata never does,
    # wherever it turns up (drift-formatter.ts:88-90, 191, 214).
    #
    # This is a read, not an operation: it changes nothing in AWS, so it sits
    # beside the deployer rather than inside it. It is in the deploy component
    # because it speaks to CloudFormation through the deploy ports and follows
    # a CloudFormation-side operation with the engine's poller.
    #
    # The CDK's drift does not compare the deployed template with the
    # synthesized one: its action makes no get_template request
    # (toolkit.ts:465-535), and that comparison is `cdk diff` there and `diff`
    # here. The synthesized template is read for one thing only: which
    # resources the stack should hold, so that the ones CloudFormation says
    # nothing about are reported as unchecked (drift-formatter.ts:84-93).
    module Drift
      # The drift words CloudFormation answers a resource with.
      IN_SYNC = "IN_SYNC"
      MODIFIED = "MODIFIED"
      DELETED = "DELETED"
      UNKNOWN = "UNKNOWN"
      NOT_CHECKED = "NOT_CHECKED"

      # The detection words, and the ones a property difference carries.
      DETECTION_COMPLETE = "DETECTION_COMPLETE"
      DETECTION_FAILED = "DETECTION_FAILED"
      ADD = "ADD"
      REMOVE = "REMOVE"
      NOT_EQUAL = "NOT_EQUAL"

      # The markers of the sections, as the CDK renders them plain
      # (drift-formatter.ts:277-280): in sync and unchecked carry no mark of
      # their own, modified is [~], deleted is [-], and a property difference
      # is [+] added, [-] removed or [~] changed.
      CONTEXT = "[ ]"
      UPDATE = "[~]"
      REMOVAL = "[-]"
      ADDITION = "[+]"

      # The CDK's metadata resource: never counted, never rendered as drift.
      METADATA = "AWS::CDK::Metadata"

      # One resource from the synthesized template that CloudFormation did not
      # check: either absent from DescribeStackResourceDrifts (status nil) or
      # returned with status UNKNOWN (drift-formatter.ts:101-107).
      UncheckedResource = Struct.new(:logical_id, :resource_type, :status, :status_reason, keyword_init: true) do
        def to_h
          hash = { "logical_id" => logical_id, "resource_type" => resource_type, "status" => status }
          hash["status_reason"] = status_reason if status_reason
          hash
        end
      end

      # The drift of one stack, carrying both the structured resource lists
      # (for --json) and the CDK's formatted sections (actions/drift/index.ts:47-67).
      # available is false when CloudFormation holds no drift results for the
      # stack (toolkit.ts:481-486).
      Result = Struct.new(:stack_name, :detection_id, :stack_drift_status, :available, :num_resources_with_drift,
        :num_resources_unchecked, :in_sync, :unchecked_resources, :modified_resources, :deleted_resources,
        :not_checked_resources, :unchanged, :unchecked, :modified, :deleted, :summary, keyword_init: true) do
        def available?
          available != false
        end

        def drifted?
          num_resources_with_drift > 0
        end

        def to_h
          {
            "name" => stack_name,
            "detection_id" => detection_id,
            "stack_drift_status" => stack_drift_status,
            "available" => available?,
            "drifted" => drifted?,
            "num_resources_with_drift" => num_resources_with_drift,
            "num_resources_unchecked" => num_resources_unchecked,
            "modified" => (modified_resources || []).map { |drift| Drift.resource_hash(drift) },
            "deleted" => (deleted_resources || []).map { |drift| Drift.resource_hash(drift) },
            "in_sync" => (in_sync || []).map { |drift| Drift.resource_hash(drift) },
            "unchecked" => (unchecked_resources || []).map(&:to_h),
            "not_checked" => (not_checked_resources || []).map { |drift| Drift.resource_hash(drift) }
          }
        end
      end

      module_function

      # The drift of one stack: detection started, followed, read, classified.
      # template is the stack's synthesized template, as bytes or as a Hash.
      # output is the engine's output port (or any object responding to
      # #announce); the progress lines go through it and nothing else does.
      # When CloudFormation holds no drift results (describe_stack_resource_drifts
      # answers nil), returns a Result with available: false.
      def check(client, name, template:, poller: Poller.drift, output: nil)
        detection_id = client.detect_stack_drift(name)
        announce(output, "Detecting drift with ID #{detection_id} for stack #{name}...")

        status = follow(client, detection_id, poller, output)
        if status.stack_drift_status == UNKNOWN
          announce(output, "Stack drift status is UNKNOWN. This may occur when CloudFormation is unable to detect drift " \
            "for at least one resource and all other resources are IN_SYNC.\nReason: #{reason(status.status_reason)}")
        end

        drifts = client.describe_stack_resource_drifts(name)
        if drifts.nil?
          return Result.new(
            stack_name: name,
            detection_id: detection_id,
            stack_drift_status: status.stack_drift_status,
            available: false,
            num_resources_with_drift: 0,
            num_resources_unchecked: 0,
            in_sync: [],
            unchecked_resources: [],
            modified_resources: [],
            deleted_resources: [],
            not_checked_resources: [],
            summary: "#{name}: No drift results available"
          )
        end

        announce_unknown(output, drifts)
        classify(name, template, drifts, detection_id: detection_id, stack_drift_status: status.stack_drift_status)
      end

      # Polls the detection until it completes. DETECTION_FAILED ends it here,
      # with the CDK's words (drift.ts:96-98); so does the limit, with the
      # CDK's timeout message (drift.ts:100-101).
      def follow(client, detection_id, poller, output)
        poller.run do
          status = client.describe_stack_drift_detection_status(detection_id)
          case status.detection_status
          when DETECTION_COMPLETE
            status
          when DETECTION_FAILED
            Kernel.raise DriftDetectionFailed, "Drift detection failed: #{reason(status.status_reason)}"
          else
            announce(output, "Waiting for drift detection to complete...")
            nil
          end
        end
      rescue WaitTimedOut
        Kernel.raise DriftDetectionFailed, "Drift detection failed: Timed out after #{poller.limit} seconds."
      end

      # The drift of a stack, sorted into the CDK's sections. expected is the
      # map of the resources the template says the stack holds; a resource
      # with no drift record, or one that reads UNKNOWN, was not checked.
      def classify(name, template, drifts, detection_id: nil, stack_drift_status: nil)
        expected = expected_resources(template)
        in_sync = drifts.select { |drift| drift.status == IN_SYNC }
        modified_list = drifts.select { |drift| drift.status == MODIFIED && drift.resource_type != METADATA }
        deleted_list = drifts.select { |drift| drift.status == DELETED && drift.resource_type != METADATA }
        not_checked_list = drifts.select { |drift| drift.status == NOT_CHECKED && drift.resource_type != METADATA }
        counted = modified_list.length + deleted_list.length

        unchecked_list = expected.filter_map do |logical_id, resource_type|
          record = drifts.find { |drift| drift.logical_id == logical_id }
          next unless record.nil? || record.status == UNKNOWN

          UncheckedResource.new(
            logical_id: logical_id,
            resource_type: resource_type,
            status: record&.status,
            status_reason: record&.status_reason
          )
        end

        # Match CDK's DriftFormatter (drift-formatter.ts:123-156): when no
        # drift records were returned, no detail sections are built (though
        # num_resources_unchecked still counts every template resource); when
        # no drift is detected, unchanged is omitted from the formatted output.
        if drifts.empty?
          unchanged_text = nil
          unchecked_text = nil
          modified_text = nil
          deleted_text = nil
        else
          unchecked_text = section("Unchecked Resources", unchecked_list.map do |resource|
            "#{CONTEXT} #{resource.resource_type} #{resource.logical_id}"
          end)
          modified_text = section("Modified Resources", modified_rows(modified_list))
          deleted_text = section("Deleted Resources", deleted_list.filter_map do |drift|
            marked_line(REMOVAL, drift) if drift.logical_id && drift.resource_type
          end)
          unchanged_text = if counted > 0
            section("Resources In Sync", in_sync.filter_map do |drift|
              marked_line(CONTEXT, drift) if drift.logical_id && drift.resource_type
            end)
          end
        end

        Result.new(
          stack_name: name,
          detection_id: detection_id,
          stack_drift_status: stack_drift_status,
          available: true,
          num_resources_with_drift: counted,
          num_resources_unchecked: unchecked_list.length,
          in_sync: in_sync,
          unchecked_resources: unchecked_list,
          modified_resources: modified_list,
          deleted_resources: deleted_list,
          not_checked_resources: not_checked_list,
          unchanged: unchanged_text,
          unchecked: unchecked_text,
          modified: modified_text,
          deleted: deleted_text,
          summary: summary_of(counted)
        )
      end

      # One stack's drift as plain text, in the CDK's layout (toolkit.ts:503-523):
      # header, then under --verbose the in-sync and unchecked sections, then
      # modified and deleted, then the per-stack summary line. Under --quiet, a
      # clean stack prints nothing (like `diff --quiet`).
      def render(result, verbose: false, quiet: false)
        return result.summary unless result.available?
        return "" if quiet && !result.drifted?

        parts = [ "Stack #{result.stack_name}\n" ]
        if verbose
          parts << result.unchanged if result.unchanged
          parts << result.unchecked if result.unchecked
        end
        parts << result.modified if result.modified
        parts << result.deleted if result.deleted
        parts << result.summary
        parts.join("\n").chomp
      end

      # The overall closing line across stacks (toolkit.ts:527-529).
      def summary(results)
        available = results.select(&:available?)
        total_drifts = available.sum(&:num_resources_with_drift)
        total_unchecked = available.sum(&:num_resources_unchecked)
        suffix = total_unchecked > 0 ? " (#{total_unchecked} unchecked)" : ""
        "✨  Number of resources with drift: #{total_drifts}#{suffix}"
      end

      # The closing warning when CloudFormation returned no drift results for
      # one or more stacks (toolkit.ts:530-532), or nil when every stack answered.
      def unavailable_warning(results)
        count = results.count { |result| !result.available? }
        return nil if count.zero?

        "⚠️  Failed to check drift for #{count} stack(s). Check log for more details."
      end

      # The JSON representation of one ResourceDrift.
      def resource_hash(drift)
        hash = {
          "logical_id" => drift.logical_id,
          "physical_id" => drift.physical_id,
          "resource_type" => drift.resource_type,
          "status" => drift.status
        }
        differences = drift.property_differences || []
        unless differences.empty?
          hash["property_differences"] = differences.map do |difference|
            {
              "property_path" => difference.property_path,
              "expected_value" => difference.expected_value,
              "actual_value" => difference.actual_value,
              "difference_type" => difference.difference_type
            }
          end
        end
        hash["status_reason"] = drift.status_reason if drift.status_reason
        hash
      end

      # The resources the stack should hold, as logical ID => type, from the
      # synthesized template (drift-formatter.ts:84-93).
      def expected_resources(template)
        return {} if template.nil?

        body = template.is_a?(Hash) ? template : JSON.parse(template.to_s)
        (body["Resources"] || {}).filter_map do |logical_id, resource|
          next if resource.is_a?(Hash) && resource["Type"] == METADATA

          [ logical_id, resource.is_a?(Hash) ? resource["Type"] : nil ]
        end.to_h
      end

      # The modified section's rows: one per resource, then its property
      # differences under it (drift-formatter.ts:189-209).
      def modified_rows(drifts)
        drifts.flat_map do |drift|
          next [] unless drift.logical_id && drift.resource_type

          differences = (drift.property_differences || []).select(&:property_path)
          [ "#{UPDATE} #{drift.resource_type} #{drift.logical_id}" ] + differences.each_with_index.flat_map do |difference, index|
            difference_lines(difference, index == differences.length - 1)
          end
        end
      end

      # The lines of one property difference: the path with the mark of what
      # happened to it, and, for a changed value, the values on both sides
      # (drift-formatter.ts:262-274).
      def difference_lines(difference, last)
        kind = difference_kind(difference)
        marker = case kind
        when ADD then ADDITION
        when REMOVE then REMOVAL
        else UPDATE
        end
        lines = [ " #{last ? "└" : "├"}─ #{marker} #{difference.property_path}" ]
        return lines unless kind == NOT_EQUAL

        lines + [ "     ├─ #{REMOVAL} #{difference.expected_value}", "     └─ #{ADDITION} #{difference.actual_value}" ]
      end

      def difference_kind(difference)
        return difference.difference_type if difference.difference_type
        return ADD if difference.expected_value.nil? && !difference.actual_value.nil?
        return REMOVE if !difference.expected_value.nil? && difference.actual_value.nil?

        NOT_EQUAL
      end

      # A section's text: its title, one line per row, and the CDK's blank
      # line after it (printSectionHeader and printSectionFooter,
      # drift-formatter.ts:254-260).
      def section(title, rows)
        return nil if rows.empty?

        ([ title ] + rows + [ "" ]).join("\n")
      end

      # One resource line: the section's mark, the type, the logical ID. The
      # CDK prints the construct path where it has one; this tool's manifest
      # carries none, so the logical ID stands alone, which is the CDK's own
      # reading where the map has no entry (drift-formatter.ts:227-229).
      def marked_line(marker, drift)
        "#{marker} #{drift.resource_type} #{drift.logical_id}"
      end

      # The closing line: "No drift detected", or the CDK's count
      # (drift-formatter.ts:124, 134).
      def summary_of(count)
        return "No drift detected" if count.zero?

        "#{count} resource#{count == 1 ? "" : "s"} #{count == 1 ? "has" : "have"} drifted from their expected configuration"
      end

      # The resources CloudFormation could not check, named with the CDK's
      # words and its per-resource reason (drift.ts:56-68).
      def announce_unknown(output, drifts)
        unknown = drifts.select { |drift| drift.status == UNKNOWN }
        return if unknown.empty?

        lines = unknown.map { |drift| "  - #{drift.logical_id}: #{reason(drift.status_reason)}" }
        announce(output, "Some resources have UNKNOWN drift status. This may be due to insufficient permissions " \
          "or throttling:\n#{lines.join("\n")}")
      end

      # The CDK's formatReason (util/string-manipulation.ts:50-52): a reason
      # left out reads "No reason provided".
      def reason(text)
        text.to_s.strip.empty? ? "No reason provided" : text.to_s.strip
      end

      def announce(output, text)
        output&.announce(text)
      end
    end
  end
end

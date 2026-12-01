# frozen_string_literal: true

require "json"
require_relative "failure"
require_relative "selection"

module RubyCdk
  module Cli
    # `import`: existing resources brought under the stack, the CDK's command
    # (cdk-toolkit.ts:916-1061 in aws-cdk-cli at
    # f7c9dca95f440a076c2abd61b66b984624b8548e, and its ResourceImporter,
    # packages/@aws-cdk/toolkit-lib/lib/api/resource-import/importer.ts). One
    # stack; the resources of its template that the deployed stack does not
    # hold are the candidates; each candidate is asked for the properties
    # that identify it, in the terminal or from a mapping file; the import
    # itself is the engine's, one change set of type IMPORT.
    module Import
      # names are the STACK words: one stack, as the CDK refuses more than
      # one. Answers the exit code (architecture section 14).
      def self.run(session, names)
        # The options are read, and so checked, before any client is built:
        # a bad notification ARN is a usage error and never a request.
        options = session.import_options
        mapping = mapping_of(session)
        manifest = session.manifest
        session.say_synthesis_time
        selected = Selection.choose(session.stacks, names:, all: false, command: "import")
        ambiguous(selected) if selected.length > 1

        unless mapping || session.io.interactive?
          raise Usage.new("--resource-mapping or --resource-mapping-inline is required when input is not a terminal",
            next_step: "Run `ruby-cdk import` again with --resource-mapping PATH, or in a terminal to answer the questions.")
        end

        stack = selected.first
        entry = manifest.entries.find { |candidate| candidate.name == stack.stack_name }
        region = session.region_of(stack)
        clients = session.clients(region:)
        session.io.debug("#{stack.stack_name}: region #{region}#{session.region_source(stack)}")
        identity = session.identity(clients)
        deployer = session.deployer(clients)

        template_text = session.template_of(entry)
        diff = RubyCdk::Diff.for_stack(clients.cfn, stack.stack_name, template: template_text)
        addition_ids = diff.changes.select(&:addition?).map(&:logical_id)
        has_non_additions = diff.changes.any? { |change| !change.addition? }

        # The pending updates are said, and asked about, as the CDK says and
        # asks (cdk-toolkit.ts:949-960, importer.ts:261-264): an import takes
        # them onto the stack as it is, and a deploy reconciles them after.
        # --force imports without the question.
        if has_non_additions
          if session.options.force
            session.io.say("Ignoring updated/deleted resources (--force): " \
              "#{diff.changes.reject(&:addition?).map(&:logical_id).join(", ")}")
          else
            session.io.say("The following resources have pending updates that will be reconciled with a `ruby-cdk deploy` after import:")
            session.io.say(RubyCdk::Diff.render(diff).chomp)
            unless options.yes == true || session.output.ask("Perform import?")
              raise RubyCdk::Deploy::ApprovalRequired, "Import cancelled: the template holds updates or deletes besides the additions, " \
                "and the question was not answered yes. Nothing was imported.\n" \
                "Run `ruby-cdk import #{stack.stack_name}` again with --force to import anyway."
            end
          end
        end

        if addition_ids.empty?
          session.io.say("#{stack.stack_name}: no new resources compared to the currently deployed stack, skipping import.")
          return Cli::SUCCESS
        end

        definitions = definitions_of(template_text)
        if mapping
          selected, map = from_mapping(addition_ids, mapping, session)
        else
          selected, map = from_questions(session, clients.cfn, template_text, addition_ids, definitions, options)
        end

        if selected.empty?
          session.io.say("No resources selected for import.")
          return Cli::SUCCESS
        end

        # The CDK's --record-resource-mapping (cdk-toolkit.ts:986-995): what
        # was collected is written, and no import runs.
        if session.options.record_resource_mapping
          File.write(session.options.record_resource_mapping, "#{JSON.pretty_generate(map)}\n")
          session.io.say("#{session.options.record_resource_mapping}: mapping file written.")
          return Cli::SUCCESS
        end

        # The stack's assets are in their bucket before any change set is
        # asked for, as on a deploy: an added resource can carry one.
        published = Assets.publish(stack, store: clients.store, owner: identity.account)
        session.io.debug("#{stack.stack_name}: assets #{published[:uploaded]} uploaded, #{published[:skipped]} already in the bucket")

        result = deployer.import(stack:, template: template_text, resources: selected, identity:, options:,
          change_set_name: session.options.change_set_name)
        record(session, result)
        return result.exit_code unless result.exit_code.zero?

        code = next_steps(session, stack.stack_name, addition_ids.length, selected.length, has_non_additions, options)
        code.zero? ? Cli::SUCCESS : code
      end

      # The CDK's refusal of a selection that names more than one stack
      # (cdk-toolkit.ts:926-931): an import is one stack's operation.
      def self.ambiguous(selected)
        names = selected.map(&:stack_name).join(", ")
        raise Usage.new("Stack selection is ambiguous, please choose a specific stack for import [#{names}]",
          next_step: "Run `ruby-cdk import STACK` for one of them.")
      end

      # The mapping the flags carry, the CDK's resourceMappingInline and
      # resourceMappingFile (cdk-toolkit.ts:972-975): the inline JSON wins
      # over the file, as it reads first there. A mapping is
      # { logical id => { property => value } }.
      def self.mapping_of(session)
        inline = session.options.resource_mapping_inline
        path = session.options.resource_mapping
        return parse_mapping(inline) if inline
        return parse_mapping(read_mapping(path)) if path

        nil
      end

      def self.read_mapping(path)
        File.read(path)
      rescue SystemCallError => e
        raise Usage.new("The resource mapping file could not be read: #{path} (#{e.message})",
          next_step: "Run `ruby-cdk import` again with --resource-mapping naming a file that exists.")
      end

      def self.parse_mapping(text)
        parsed = JSON.parse(text)
        return parsed if parsed.is_a?(Hash)

        raise Usage.new("Could not parse resource mapping as JSON: #{text}",
          next_step: "Run `ruby-cdk import` again with a mapping of { logical id => { property => value } }.")
      rescue JSON::ParserError, TypeError
        raise Usage.new("Could not parse resource mapping as JSON: #{text}",
          next_step: "Run `ruby-cdk import` again with a mapping of { logical id => { property => value } }.")
      end

      # The mapping form, the CDK's loadResourceIdentifiers (importer.ts
      # 152-188): the candidates the mapping names are imported, the others
      # are announced as skipped, and a mapping key that is no candidate of
      # this template is warned about. The types are not questioned here, as
      # the CDK does not question them: a mapping is explicit.
      def self.from_mapping(candidates, mapping, session)
        selected = []
        map = {}
        candidates.each do |logical_id|
          identifier = mapping[logical_id]
          if identifier
            session.io.say("#{logical_id}: importing using #{fmtdict(identifier)}")
            selected << { logical_resource_id: logical_id, resource_identifier: identifier }
            map[logical_id] = identifier
          else
            session.io.say("#{logical_id}: skipping")
          end
        end
        unknown = mapping.keys - candidates
        session.io.say("Unrecognized resource identifiers in mapping file: #{unknown.join(", ")}") unless unknown.empty?
        [ selected, map ]
      end

      # The interactive form, the CDK's askForResourceIdentifiers
      # (importer.ts:124-139): per candidate, the identifier its questions
      # collect, and a skip line for the candidate they do not.
      def self.from_questions(session, client, template_text, candidates, definitions, options)
        by_type = client.resource_identifier_summaries(template_text).to_h do |summary|
          [ summary.type, summary.identifier_sets ]
        end
        selected = []
        map = {}
        candidates.each do |logical_id|
          type = definitions.dig(logical_id, "Type")
          sets = by_type[type]
          unless sets
            session.io.say("#{logical_id}: unsupported resource type #{type}, skipping import.")
            next
          end

          given = ask_identifier(session, options, definitions[logical_id], sets, "#{logical_id} (#{type})")
          if given.nil?
            session.io.say("Skipping import of #{logical_id}")
            next
          end

          selected << { logical_resource_id: logical_id, resource_identifier: given }
          map[logical_id] = given
        end
        [ selected, map ]
      end

      # One candidate's identifier, the CDK's askForResourceIdentifier
      # (importer.ts:352-443). A set the template's literal properties
      # already satisfy is offered as a yes-or-no question, and refusing
      # every satisfied set skips the resource without a typing question.
      # Otherwise each set's properties are asked for, one line each, an
      # empty answer skipping to the next set. A type with no summary is
      # announced as unsupported and skipped by the caller, as the CDK skips
      # it. --yes answers the yes-or-no questions; it cannot type, so a
      # candidate that needs typing is skipped. nil is a skip.
      def self.ask_identifier(session, options, definition, sets, prefix)
        literals = literal_properties(definition)
        satisfied = sets.select { |set| set.all? { |prop| literals[prop] } }
        satisfied.each do |set|
          candidate = set.to_h { |prop| [ prop, literals[prop] ] }
          next unless options.yes == true || session.output.ask("#{prefix}: import with #{fmtdict(candidate)}")

          return candidate
        end
        return nil if satisfied.any?

        if sets.length > 1
          session.io.say("#{prefix}: enter one of #{sets.map { |set| set.join("+") }.join(", ")} to import (leave all empty to skip)")
        end
        sets.each do |set|
          input = ask_set(session.output, options, set, prefix)
          return input unless input.nil?
        end
        nil
      end

      # One set's properties, typed one line each. nil when the set was not
      # completed.
      def self.ask_set(output, options, set, prefix)
        input = {}
        set.each do |prop|
          answer = options.yes == true ? nil : output.request("#{prefix}: enter #{prop}")
          return nil if answer.nil? || answer.empty?

          input[prop] = answer
        end
        input
      end

      # The literal string properties of a resource definition, the only
      # ones that can satisfy an identifier set (importer.ts:367-369).
      def self.literal_properties(definition)
        properties = definition.is_a?(Hash) ? definition["Properties"] : nil
        return {} unless properties.is_a?(Hash)

        properties.select { |_, value| value.is_a?(String) }
      end

      def self.definitions_of(template_text)
        body = JSON.parse(template_text)
        resources = body["Resources"]
        resources.is_a?(Hash) ? resources : {}
      end

      def self.fmtdict(hash)
        hash.map { |key, value| "#{key}=#{value}" }.join(", ")
      end

      # What the CDK says after an import (cdk-toolkit.ts:1022-1059): the
      # skipped resources, the pending updates a deploy reconciles -- asked
      # about, and the deploy run when it is wanted -- and the drift note.
      # Answers 0, or the exit code of the deploy that followed.
      def self.next_steps(session, name, found, taken, has_non_additions, options)
        if taken < found
          session.io.say("Some resources were skipped. Run another `ruby-cdk import` or a `ruby-cdk deploy` " \
            "to bring the stack up-to-date with your CDK app definition.")
          return 0
        end

        if has_non_additions
          if options.yes != true && session.output.ask("Finish with a `ruby-cdk deploy` now?")
            code = Operation.new(session, kind: :deploy).call([ name ])
            return code unless code.zero?

            session.io.say("Import complete. The stack now matches your CDK app.")
            return 0
          end
          session.io.say("Import complete. Remember to run `ruby-cdk deploy` to update the stack to match your CDK app.")
          return 0
        end

        session.io.say("Import operation complete. We recommend you run a drift detection operation to confirm your CDK app " \
          "resource definitions are up-to-date. Read more here: " \
          "https://docs.aws.amazon.com/AWSCloudFormation/latest/UserGuide/detect-drift-stack.html")
        0
      end

      # For --json, one object on standard out (architecture section 11): the
      # shape a deploy's record carries, the import's changes among it.
      # Nothing else is written there.
      def self.record(session, result)
        return unless session.options.json

        object = {
          "name" => result.stack_name,
          "stack_id" => result.stack_id,
          "outcome" => result.outcome&.to_s,
          "exit_code" => result.exit_code,
          "changes" => result.changes.map(&:to_h),
          "outputs" => result.outputs || {}
        }
        session.io.result("#{JSON.generate(object)}\n")
      end
    end
  end
end

# frozen_string_literal: true

require "json"
require_relative "failure"
require_relative "selection"

module RubyCdk
  module Cli
    # `drift`: what CloudFormation holds against what each stack's resources
    # should hold. The CDK's drift command, read at
    # f7c9dca95f440a076c2abd61b66b984624b8548e:
    #
    # - CLI wiring: parse-command-line-arguments.ts:1036-1042 (`drift [STACKS..]`,
    #   `--fail`), cli.ts:397-402, cdk-toolkit.ts:654-661.
    # - Action: toolkit-lib toolkit.ts:465-535, api/drift/drift.ts:16-112,
    #   api/drift/drift-formatter.ts:72-280.
    #
    # The stacks are chosen the way deploy and diff choose them (module
    # Selection): the app's single stack when nothing is named, a usage error
    # otherwise, --all for every stack in dependency order, and a named stack
    # bringing its dependencies unless --exclusively.
    #
    # Output is text for a person on standard error -- where the CDK routes
    # non-result messages -- and, with --json, one machine object per stack on
    # standard output and nothing else there (architecture section 11).
    #
    # The exit code is the CDK's (cdk-toolkit.ts:659-660): 0 unless --fail is
    # given and at least one resource drifted (MODIFIED or DELETED). Unchecked
    # and UNKNOWN resources do not fail the command.
    module Drift
      # Routes engine progress lines to standard error only under --verbose,
      # matching the CDK's trace level for drift progress (api/drift/drift.ts).
      class Trace
        def initialize(io)
          @io = io
        end

        def announce(text)
          @io.debug(text)
        end
      end

      def self.run(session, names, poller: Deploy::Poller.drift)
        manifest = session.manifest
        session.say_synthesis_time
        selected = Selection.choose(session.stacks, names:, all: session.options.all, command: "drift")
        entries = Selection.ordered(manifest.entries, selected: selected.map(&:stack_name), direction: :up,
          exclusively: session.options.exclusively)
        announce_dependencies(session, selected, entries)
        session.io.debug("drift: #{entries.map(&:name).join(", ")}")

        trace = session.options.json ? nil : Trace.new(session.io)
        results = entries.map { |entry| one(session, entry, poller: poller, output: trace) }

        if session.options.json
          results.each do |result|
            session.io.result("#{JSON.generate(result.to_h)}\n")
          end
        else
          results.each do |result|
            text = Deploy::Drift.render(result, verbose: !!session.options.verbose, quiet: !!session.options.quiet)
            session.io.say(text) unless text.empty?
          end
          session.io.say(Deploy::Drift.summary(results))
          warning = Deploy::Drift.unavailable_warning(results)
          session.io.say(warning) if warning
        end

        total_drifts = results.select(&:available?).sum(&:num_resources_with_drift)
        total_drifts > 0 && session.options.fail ? 1 : Cli::SUCCESS
      end

      # One stack, from synthesis's template to its drift result.
      def self.one(session, entry, poller:, output:)
        stack = session.stack(entry.name)
        region = session.region_of(stack)
        clients = session.clients(region:)
        session.io.debug("#{entry.name}: region #{region}#{session.region_source(stack)}")
        Deploy::Drift.check(clients.cfn, entry.name, template: session.template_of(entry), poller: poller, output: output)
      end

      # The CDK brings a named stack's dependencies on deploy and diff and says
      # so; drift follows the same stack selection.
      def self.announce_dependencies(session, selected, entries)
        return if session.options.all || session.options.exclusively || session.options.json || session.options.quiet

        extra = entries.map(&:name) - selected.map(&:stack_name)
        return if extra.empty?

        session.io.say("Including dependency stacks: #{extra.join(", ")}")
      end
    end
  end
end

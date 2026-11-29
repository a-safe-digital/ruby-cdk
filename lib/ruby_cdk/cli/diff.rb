# frozen_string_literal: true

require "json"
require_relative "failure"
require_relative "selection"

module RubyCdk
  module Cli
    # `diff`: the change preview of the stacks a deploy would deploy
    # (architecture section 10).
    #
    # The stacks are chosen the way deploy chooses them (module Selection,
    # read in packages/aws-cdk/lib/cli/cli.ts:800-819 in aws-cdk-cli at
    # eca1b73d682d7763955bec30ab5dd52bbc4327b6): the app's only stack when
    # nothing is named, a usage error otherwise, --all for every stack, a
    # named stack bringing its dependencies unless --exclusively. Each stack
    # is diffed against the template CloudFormation answers `get_template`
    # with, through the port, and never through anything else: this command
    # makes no other request, so it changes nothing.
    #
    # The CDK computes its diff through a change set, which is what tells it
    # which properties replace a resource. Ours reads that from the schema
    # model instead (architecture section 10), so diff makes no write-shaped
    # request against the account at all.
    #
    # Output is text for a person on standard error -- where the CDK prints
    # it too (its io host routes everything but result and error to standard
    # error) -- and, with --json, one machine object per stack on standard
    # output and nothing else there.
    #
    # The exit code is the CDK's (cdk-toolkit.ts, `diff` and diffFails, and
    # cli.ts, both at f7c9dca95f440a076c2abd61b66b984624b8548e, in
    # aws/aws-cdk-cli): 0 whatever the diff holds, until --fail-on names a
    # kind of change it contains. any-change fails when a stack differs,
    # broadening when a stack's changes broaden permissions, destructive when
    # a change replaces, destroys or orphans a resource, never fails. --fail
    # is the CDK's alias for any-change and --no-fail for never, and neither
    # goes with --fail-on. Under --security-only the CDK counts a stack, for
    # the closing line and for any-change, only when its changes broaden
    # permissions, and so does this command.
    module Diff
      # The kinds of change --fail-on names: the CDK's choices for the option
      # (parse-command-line-arguments.ts:987-993 at the commit above).
      FAIL_ON = %w[never any-change broadening destructive].freeze

      def self.run(session, names)
        fail_on = fail_on_category(session)
        manifest = session.manifest
        session.say_synthesis_time
        selected = Selection.choose(session.stacks, names:, all: session.options.all, command: "diff")
        entries = Selection.ordered(manifest.entries, selected: selected.map(&:stack_name), direction: :up,
          exclusively: session.options.exclusively)
        announce_dependencies(session, selected, entries)
        session.io.debug("diff: #{entries.map(&:name).join(", ")}")

        security_only = !!session.options.security_only
        diffs = entries.map { |entry| one(session, entry) }

        if session.options.json
          diffs.each do |diff|
            session.io.result("#{JSON.generate(diff.to_h)}\n")
          end
        else
          diffs.each do |diff|
            text = RubyCdk::Diff.render(diff, quiet: !!session.options.quiet, security_only: security_only)
            session.io.say(text.chomp) unless text.empty?
          end
          session.io.say(summary(counted(diffs, security_only)))
          destructive(session, diffs, fail_on)
        end

        fails?(fail_on, diffs, security_only) ? 1 : Cli::SUCCESS
      end

      # What --fail, --no-fail and --fail-on asked for, as one of FAIL_ON. The
      # CDK's reading of the three (cli.ts:363-395 at the commit above):
      #
      #   - --fail is --fail-on=any-change, and --no-fail is --fail-on=never;
      #   - neither of the two goes with --fail-on: a usage error, in the CDK's
      #     words;
      #   - with none of them the answer is never. The CDK decides that one on
      #     its aws-cdk:enableDiffNoFail context flag, which is on when nothing
      #     configures it (aws-cdk-lib, cx-api/lib/features.ts:196-213 at
      #     2.260.0, the release the CLI's yarn.lock pins); this tool has no
      #     context, so the answer is the same.
      #
      # Read before the app is loaded: the CDK's parser refuses the option
      # before anything runs.
      def self.fail_on_category(session)
        fail = session.options.fail
        given = session.options.fail_on
        if !fail.nil? && !given.nil?
          raise Usage.new(
            fail ? "--fail cannot be used with --fail-on, use --fail-on=any-change instead of --fail" :
              "--no-fail cannot be used with --fail-on, use --fail-on=never instead of --no-fail",
            next_step: "Run `ruby-cdk #{session.command}` again with --fail-on alone, or with --fail or --no-fail alone."
          )
        end

        unless given.nil? || FAIL_ON.include?(given)
          raise Usage.new("--fail-on must be one of #{FAIL_ON.join(", ")}, not #{given.inspect}",
            next_step: "Run `ruby-cdk #{session.command}` again with --fail-on naming one of the four.")
        end
        return given if given

        fail ? "any-change" : "never"
      end

      # The CDK's diffFails (cdk-toolkit.ts:2745-2756): whether the diffs of
      # these stacks hold the kind of change named.
      def self.fails?(fail_on, diffs, security_only)
        case fail_on
        when "any-change" then counted(diffs, security_only).positive?
        when "broadening" then diffs.any? { |diff| diff.security.broadening? }
        when "destructive" then diffs.any? { |diff| diff.destructive_changes.any? }
        else false
        end
      end

      # The CDK's closing line (cdk-toolkit.ts, `Number of stacks with
      # differences`): how many stacks change, not how many resources.
      def self.summary(count)
        "✨ Number of stacks with differences: #{count}"
      end

      # What --fail-on=destructive prints after the closing line
      # (cdk-toolkit.ts:429-434): how many changes replace, destroy or orphan
      # a resource, then one line for each, `Stack: Type LogicalId` and the
      # impact in a few words. Only that option looks for them. Nothing under
      # --json: the stack's object carries them as destructive_changes.
      def self.destructive(session, diffs, fail_on)
        return unless fail_on == "destructive"

        lines = diffs.flat_map do |diff|
          diff.destructive_changes.map { |change| "  #{diff.stack_name}: #{change.line}" }
        end
        return if lines.empty?

        session.io.say("❌  Found #{lines.length} destructive change(s) (--fail-on=destructive):")
        session.io.say(lines.join("\n"))
        session.io.say
      end

      # One stack, from synthesis's output to its diff.
      def self.one(session, entry)
        stack = session.stack(entry.name)
        region = session.region_of(stack)
        clients = session.clients(region:)
        session.io.debug("#{entry.name}: region #{region}#{session.region_source(stack)}")
        RubyCdk::Diff.for_stack(clients.cfn, entry.name, template: session.template_of(entry))
      end

      # The CDK deploys a named stack's dependencies and says so (cli.ts:821-839,
      # expandUp); a diff reads them too, since deploying the stack would.
      def self.announce_dependencies(session, selected, entries)
        return if session.options.all || session.options.exclusively

        extra = entries.map(&:name) - selected.map(&:stack_name)
        return if extra.empty?

        session.io.say("Including dependency stacks: #{extra.join(", ")}")
      end

      # How many stacks count for the closing line and for any-change: the
      # CDK's numStacksWithChanges. Without --security-only a stack counts when
      # its diff is not empty; with it, when its changes broaden permissions
      # (cdk-toolkit.ts:331-336 and 401-406, where a broadening stack is the
      # only one counted).
      def self.counted(diffs, security_only)
        if security_only
          diffs.count { |diff| diff.security.broadening? }
        else
          diffs.count { |diff| !diff.empty? }
        end
      end
      private_class_method :counted
    end
  end
end
